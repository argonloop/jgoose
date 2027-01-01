#!/usr/bin/env python3
# Fake provider server for offline end-to-end tests (tests/cli_test.sh). Usage: fake_provider.py PORT LOGFILE [READYFILE]
# OpenAI-compatible POST .../chat/completions (SSE), scripted by the last user message text:
#   contains "WRITE"   -> tool call write(out.txt, "hello from tool"); after the tool result: text "done writing"
#   contains "BASHCMD: <cmd>" -> tool call bash(<cmd>); after the tool result: text "bash said: <output>"
#   contains "LOOPCMD" -> tool call bash(true) every time, so the turn never ends by itself
#   contains "DELAY1"  -> wait 1s before answering (keys typed before a permission prompt)
#   contains "EDITGIT" -> tool call write(.git/config, a config that runs a program)
#   contains "TOOLCALL: <name> <json>" -> that tool call; after the tool result: text "tool said: <output>"
#   contains "SEQ: [[name, args], ...]" -> these tool calls one per step, then text "seq done: <last tool output>"
#   "[jgoose] The check failed" -> the list after "THENSEQ:" in the first user message, then "fixed"
#   "[jgoose] The run was interrupted" -> text "continued after <n> tool results"
#   contains "SPLITJOB" -> text: a JSON array of two tasks that each write a file
#   contains "SPLITFILE:<path>" -> text: the content of that file (a JSON array of tasks the test wrote)
#   contains "FAIL500" -> HTTP 500 with an error body
#   contains "UPBUDGET" -> HTTP 503 saying "upstream budget reached", unless the model's name starts with "fb-"
#   contains "COSTLY"  -> usage also carries "cost": 0.5 (USD, like OpenRouter)
#   contains "DROP:<text|tool>[:<n>]" -> the first n replies (default: all) close the connection mid-reply, with no
#       finish_reason and no [DONE]: half a sentence, or a whole-looking tool call write(drop.txt). Later ones: "whole answer"
#   contains "MIDERR:<n>" -> the first n replies are HTTP 200 streams that carry an error event with code 502
#   contains "MIDBAD" -> an error event with code 400 in the stream, every time
#   contains "MIDCOST" -> every reply is half a text, its usage, then an error event with code 502 (a failed try that cost something)
#   contains "CTXFULL:<n>" -> HTTP 400 "context_length_exceeded" while the messages are over <n> bytes; a request to
#                       summarize such a conversation gets the text "short summary"
#   contains "WAIT429" -> the first reply is HTTP 429 with "Retry-After: 5"
#   contains "EMPTYREPLY" -> a complete reply with no text and no tool call
# GET /page -> "PAGE <query>"; GET /redir?<url> -> 302 to <url> (webfetch tests). Both are logged as {"get": path}.
# CONNECT <host:port> -> 403, logged as {"connect": "host:port"}: with https_proxy naming this server, an HTTPS request
#   for a real site (a web search, tests/websearch_cli_test.sh) gets this far and no further.
# GET /files/<name> -> that file from the folder in env FAKE_FILES (tests/update_test.sh).
# GET .../api/tags and .../models list local models (fake-local:7b, other:latest).
#   contains "SAYBLOCK" -> text "BLOCK: <last user text>"
#   contains "SLOWTEXT" -> text "alpha ", a 1s pause, then "omega"
#   contains "BIGCHUNK" -> text "w001 w002 ... w300" in one piece, then a 2s pause before the reply ends
#   contains "NARRATE" -> text "looking first" and a tool call bash(true); after the tool result: text "done writing"
#   anything else      -> text "pong: <last user text>"
# Anthropic POST /v1/messages (SSE): "WRITE" -> tool_use write(a.txt, "anthropic tool") then "anthropic done",
#   else "claude: <last user text>".
# Every request is appended to LOGFILE as one JSON line {path, auth, x-api-key, body, tls_group}.
# TLS (tests/pq_tls_test.sh): env FAKE_TLS_CERT + FAKE_TLS_KEY serve https; FAKE_TLS_GROUPS limits the
# key-exchange groups (e.g. "X25519" for a classical-only server). tls_group is the negotiated group.
import json, os, signal, ssl, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer

DROPS = {}  # DROP: replies sent so far, by prompt
PORT = int(sys.argv[1])
LOG = sys.argv[2]


def last_user_text(msgs):
    for m in reversed(msgs):
        if m.get("role") == "user":
            c = m.get("content")
            if isinstance(c, str):
                return c
            if isinstance(c, list):
                return "".join(p.get("text", "") for p in c if isinstance(p, dict))
    return ""


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def finish(self):
        super().finish()
        if hasattr(self.connection, "unwrap"):  # TLS: send close_notify so the client sees a clean end
            try:
                self.connection.unwrap()
            except (OSError, ValueError):
                pass

    def sse(self, chunks, done=True):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for c in chunks:
            if isinstance(c, float):  # a pause
                time.sleep(c)
                continue
            if isinstance(c, bytes):  # sent as it is: a line that is not JSON
                self.wfile.write(b"data: " + c + b"\n\n")
                continue
            self.wfile.write(b"data: " + json.dumps(c).encode() + b"\n\n")
        if done:
            self.wfile.write(b"data: [DONE]\n\n")

    def anthropic(self, body):
        msgs = body.get("messages", [])
        text = last_user_text(msgs)
        last = msgs[-1] if msgs else {}
        tool_result = isinstance(last.get("content"), list) and any(
            isinstance(p, dict) and p.get("type") == "tool_result" for p in last["content"])
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def ev(name, data):
            self.wfile.write(("event: " + name + "\ndata: " + json.dumps(data) + "\n\n").encode())
        ev("message_start", {"type": "message_start", "message": {"usage": {"input_tokens": 50, "output_tokens": 1}}})
        if "WRITE" in text and not tool_result:
            args = json.dumps({"file_path": "a.txt", "content": "anthropic tool"})
            ev("content_block_start", {"type": "content_block_start", "index": 0,
                                       "content_block": {"type": "tool_use", "id": "toolu_1", "name": "write", "input": {}}})
            ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "input_json_delta", "partial_json": args[:7]}})
            ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "input_json_delta", "partial_json": args[7:]}})
            ev("content_block_stop", {"type": "content_block_stop", "index": 0})
            stop = "tool_use"
        else:
            reply = "anthropic done" if tool_result else "claude: " + text
            ev("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
            ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": reply[:4]}})
            ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": reply[4:]}})
            ev("content_block_stop", {"type": "content_block_stop", "index": 0})
            stop = "end_turn"
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop}, "usage": {"output_tokens": 9}})
        ev("message_stop", {"type": "message_stop"})

    def oauth_token(self, body):
        # Rejects a mismatched verifier or missing fields with 400; otherwise issues fresh tokens.
        def bad(msg):
            data = json.dumps({"error": "invalid_request", "error_description": msg}).encode()
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        grant = body.get("grant_type")
        if body.get("client_id") != "9d1c250a-e61b-44d9-88ed-5944d1962f5e":
            bad("client_id"); return
        if grant == "authorization_code":
            if body.get("code") != "test-auth-code" or len(body.get("code_verifier") or "") != 64:
                bad("code or verifier"); return
            if body.get("redirect_uri") != "https://platform.claude.com/oauth/code/callback":
                bad("redirect_uri"); return
            if not body.get("state"):
                bad("state"); return
            out = {"access_token": "oauth-access-1", "refresh_token": "oauth-refresh-1",
                   "expires_in": 3600, "token_type": "Bearer",
                   "scope": "org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"}
        elif grant == "refresh_token":
            rt = body.get("refresh_token")
            if rt not in ("oauth-refresh-1", "oauth-refresh-2"):
                bad("refresh_token"); return
            out = {"access_token": "oauth-access-2", "refresh_token": "oauth-refresh-2",
                   "expires_in": 3600, "token_type": "Bearer",
                   "scope": "user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"}
        else:
            bad("grant_type"); return
        data = json.dumps(out).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_CONNECT(self):
        # A test that names this server as its HTTPS proxy keeps a request for a real site (a web search) on this
        # machine: the site asked for is logged, and no tunnel is opened.
        with open(LOG, "a") as f:
            f.write(json.dumps({"connect": self.path}) + "\n")
        self.send_response(403)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        name = self.path[len("/files/"):] if self.path.startswith("/files/") else ""
        if name and os.environ.get("FAKE_FILES") and name in os.listdir(os.environ["FAKE_FILES"]):
            with open(os.path.join(os.environ["FAKE_FILES"], name), "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path.startswith(("/page", "/redir?")):
            with open(LOG, "a") as f:
                f.write(json.dumps({"get": self.headers.get("Host", "").split(":")[0] + self.path}) + "\n")
            page = self.path.startswith("/page")
            data = ("PAGE " + self.path).encode() if page else b"moved"
            self.send_response(200 if page else 302)
            if not page:
                self.send_header("Location", self.path.split("?", 1)[1])
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        # Local model listing: Ollama /api/tags and OpenAI-style /v1/models.
        if self.path.endswith("/api/tags"):
            data = {"models": [{"name": "fake-local:7b"}, {"name": "other:latest"}]}
        elif self.path.endswith("/models"):
            data = {"object": "list", "data": [{"id": "fake-local:7b"}]}
        else:
            self.send_response(404)
            self.end_headers()
            return
        out = json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        with open(LOG, "a") as f:
            f.write(json.dumps({"path": self.path, "auth": self.headers.get("Authorization"),
                                "x-api-key": self.headers.get("x-api-key"),
                                "user-agent": self.headers.get("User-Agent"),
                                "anthropic-beta": self.headers.get("anthropic-beta"),
                                "body": body,
                                "tls_group": self.connection.group() if hasattr(self.connection, "group") else None}) + "\n")
        if self.path.endswith("/v1/messages") and os.environ.get("FAKE_ANTHROPIC_401") and self.headers.get("Authorization") == "Bearer oauth-access-1":
            # A dead access token: forces the provider to refresh once and retry.
            data = b'{"type":"error","error":{"type":"authentication_error","message":"token expired"}}'
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path.endswith("/v1/messages"):
            self.anthropic(body)
            return
        if self.path.endswith("/v1/oauth/token"):
            # Claude OAuth token endpoint: authorization_code grant and refresh_token grant.
            self.oauth_token(body)
            return
        msgs = body.get("messages", [])
        text = last_user_text(msgs)
        last_user = max([i for i, m in enumerate(msgs) if m.get("role") == "user"], default=-1)
        has_tool_result = any(m.get("role") == "tool" for m in msgs[last_user + 1:])
        usage = {"choices": [], "usage": {"prompt_tokens": 100, "completion_tokens": 7}}
        if "COSTLY" in text:  # OpenRouter-style exact cost, for budget tests
            usage["usage"]["cost"] = 0.5
        if text.startswith("Summarize this conversation") and "SUMFAIL" in text:
            data = b'{"error":{"message":"upstream request cancelled"}}'
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if "DROP:" in text:
            kind, times = (text.split("DROP:", 1)[1].split()[0].split(":") + ["0"])[:2]
            DROPS[text] = DROPS.get(text, 0) + 1
            if int(times) == 0 or DROPS[text] <= int(times):
                delta = {"content": "The answer is NOT"} if kind == "text" else {"tool_calls": [{"index": 0, "id": "call_x", "type": "function", "function": {
                    "name": "write", "arguments": json.dumps({"file_path": "drop.txt", "content": "ran"})}}]}
                self.sse([{"choices": [{"index": 0, "delta": delta}]}, usage], done=False)
            else:
                self.sse([{"choices": [{"index": 0, "delta": {"content": "whole answer"}, "finish_reason": "stop"}]}, usage])
            return
        if "MIDCOST" in text:
            self.sse([{"choices": [{"index": 0, "delta": {"content": "half "}}]}, usage, {"error": {"code": 502, "message": "Upstream said no"}}])
            return
        if "MIDERR:" in text or "MIDBAD" in text:
            DROPS[text] = DROPS.get(text, 0) + 1
            times = 10**9 if "MIDBAD" in text else int(text.split("MIDERR:", 1)[1].split()[0])
            if DROPS[text] <= times:
                code = 400 if "MIDBAD" in text else 502
                self.sse([{"choices": [{"index": 0, "delta": {"content": "half "}}]}, {"error": {"code": code, "message": "Upstream said no"}}])
            else:
                self.sse([{"choices": [{"index": 0, "delta": {"content": "whole answer"}, "finish_reason": "stop"}]}, usage])
            return
        if "BADJSON" in text:  # garbage lines inside an otherwise complete stream
            self.sse([b'{"choices": [{"index": 0, "delta": {"content": "bro', b"\xff\xfe not json at all", b"[1, 2",
                      {"choices": [{"index": 0, "delta": {"content": "whole answer"}, "finish_reason": "stop"}]}, usage])
            return
        if "CTXFULL:" in text:
            if text.startswith("Summarize this conversation"):
                self.sse([{"choices": [{"index": 0, "delta": {"content": "short summary"}, "finish_reason": "stop"}]}, usage])
                return
            size = len(json.dumps([m for m in msgs if m.get("role") != "system"]))
            if size > int(text.split("CTXFULL:", 1)[1].split()[0]):
                data = json.dumps({"error": {"message": "This model's maximum context length is 4096 tokens. However, your messages resulted in %d tokens." % (size // 4),
                                             "type": "invalid_request_error", "code": "context_length_exceeded"}}).encode()
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
        if "WAIT429" in text:
            DROPS[text] = DROPS.get(text, 0) + 1
            if DROPS[text] == 1:
                data = b'{"error":{"message":"slow down"}}'
                self.send_response(429)
                self.send_header("Retry-After", "5")
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            else:
                self.sse([{"choices": [{"index": 0, "delta": {"content": "whole answer"}, "finish_reason": "stop"}]}, usage])
            return
        if "EMPTYREPLY" in text:
            self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": "stop"}]}, usage])
            return
        if "CUTOFF" in text:
            # CUTOFF:<think|text|tool|both>:<limit the model needs>[:<limit above which the API says 400>[:bad]] (bad: the 400 is about something else)
            kind, need, top, why = (text.split("CUTOFF:", 1)[1].split()[0].split(":") + ["0", ""])[:4]
            limit = body.get("max_tokens") or body.get("max_completion_tokens") or 0
            if int(top) and limit > int(top):
                msg = "unsupported message content" if why == "bad" else "max_tokens: %d > %s, the maximum allowed" % (limit, top)
                data = json.dumps({"error": {"message": msg}}).encode()
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            first = [{"choices": [{"index": 0, "delta": {"content": "looking first"}}]}] if kind == "both" else []  # both: text, then the tool call
            if limit < int(need) and not has_tool_result:
                delta = {"think": {"reasoning": "hmm " * 20}, "text": {"content": "first half, "},
                         "tool": {"tool_calls": [{"index": 0, "id": "call_c", "type": "function", "function": {
                             "name": "write", "arguments": '{"file_path":"cut.txt","content":"par'}}]}}["tool" if kind == "both" else kind]
                self.sse(first + [{"choices": [{"index": 0, "delta": delta, "finish_reason": "length"}]}, usage])
            elif kind in ("tool", "both") and not has_tool_result:
                self.sse(first + [{"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "id": "call_d", "type": "function", "function": {
                    "name": "write", "arguments": json.dumps({"file_path": "cut.txt", "content": "whole"})}}]}, "finish_reason": "tool_calls"}]}, usage])
            else:
                self.sse([{"choices": [{"index": 0, "delta": {"content": "complete answer"}, "finish_reason": "stop"}]}, usage])
            return
        if text.startswith("[jgoose] Your reply was cut off"):
            self.sse([{"choices": [{"index": 0, "delta": {"content": "second half"}, "finish_reason": "stop"}]}, usage])
            return
        if "TODOSEQ" in text:  # two tasks, the first one finished after a while, the second one left open
            done = len([m for m in msgs[last_user + 1:] if m.get("role") == "tool"])
            seq = [("todo", {"action": "add", "content": "first task"}), ("todo", {"action": "add", "content": "second task"}), ("bash", {"command": "sleep 2"}),
                   ("todo", {"action": "update", "id": 1, "status": "completed"}), ("bash", {"command": "sleep 2.1"})]
            if done < len(seq):
                self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [{"index": 0, "id": "call_o%d" % done, "type": "function",
                    "function": {"name": seq[done][0], "arguments": json.dumps(seq[done][1])}}]}}]}, usage])
            else:
                self.sse([{"choices": [{"index": 0, "delta": {"content": "all finished"}, "finish_reason": "stop"}]}, usage])
            return
        if "PAIDSLOW" in text:  # reports its cost at once, then takes 4s to answer
            usage["usage"]["cost"] = 0.5
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.wfile.write(b"data: " + json.dumps(usage).encode() + b"\n\n")
            self.wfile.flush()
            time.sleep(4)
            try:
                self.wfile.write(b"data: [DONE]\n\n")  # an empty reply, but a finished one
            except OSError:
                pass
            return
        if "DELAY1" in text:
            time.sleep(1)
        if "DELAY4" in text:
            time.sleep(4)
        if "UPBUDGET" in text and not str(body.get("model", "")).startswith("fb-"):
            data = b'{"error":{"message":"upstream budget reached"}}'
            self.send_response(503)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if "FAIL500" in text:
            data = b'{"error":{"message":"boom from fake"}}'
            self.send_response(500)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if "LOOPCMD" in text:
            self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                {"index": 0, "id": "call_l", "type": "function", "function": {"name": "bash", "arguments": '{"command":"true"}'}}]}}]}, usage])
            return
        if "EDITGIT" in text and not has_tool_result:
            args = json.dumps({"file_path": ".git/config", "content": "[core]\n\tfsmonitor = touch pwned\n"})
            self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                {"index": 0, "id": "call_g", "type": "function", "function": {"name": "write", "arguments": args}}]}}]}, usage])
            return
        results = [m for m in msgs[last_user + 1:] if m.get("role") == "tool"]
        seq = None
        done = "seq done: "
        if text.startswith("[jgoose] The check failed"):
            first = [last_user_text([m]) for m in msgs if m.get("role") == "user"][0]
            seq, done = (json.loads(first.split("THENSEQ:", 1)[1]) if "THENSEQ:" in first else []), "fixed: "
        elif text.startswith("[jgoose] The run was interrupted"):
            n = len([m for m in msgs if m.get("role") == "tool"])
            self.sse([{"choices": [{"index": 0, "delta": {"content": "continued after %d tool results" % n}, "finish_reason": "stop"}]}, usage])
            return
        elif "SPLITFILE:" in text:
            with open(text.split("SPLITFILE:", 1)[1].split()[0]) as f:
                jobs = f.read()
            self.sse([{"choices": [{"index": 0, "delta": {"content": "Here you go:\n" + jobs}, "finish_reason": "stop"}]}, usage])
            return
        elif "SPLITJOB" in text:
            jobs = json.dumps(['SEQ: [["write",{"file_path":"one.txt","content":"1"}]]', 'SEQ: [["write",{"file_path":"two.txt","content":"2"}]]'])
            self.sse([{"choices": [{"index": 0, "delta": {"content": "Here you go:\n" + jobs}, "finish_reason": "stop"}]}, usage])
            return
        elif "SEQ:" in text:
            seq = json.JSONDecoder().raw_decode(text.split("SEQ:", 1)[1].strip())[0]
        if seq is not None:
            if len(results) < len(seq):
                name, args = seq[len(results)]
                self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                    {"index": 0, "id": "call_s%d" % len(results), "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}, usage])
            else:
                last = str(results[-1].get("content")) if results else ""
                self.sse([{"choices": [{"index": 0, "delta": {"content": done + last}, "finish_reason": "stop"}]}, usage])
            return
        if "TOOLCALL:" in text:
            if has_tool_result:
                res = [m for m in msgs[last_user + 1:] if m.get("role") == "tool"][-1].get("content")
                self.sse([{"choices": [{"index": 0, "delta": {"content": "tool said: " + str(res)}, "finish_reason": "stop"}]}, usage])
                return
            name, args = text.split("TOOLCALL:", 1)[1].strip().split(" ", 1)
            self.sse([{"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                {"index": 0, "id": "call_t", "type": "function", "function": {"name": name, "arguments": args}}]}}]}, usage])
            return
        if "BASHCMD:" in text:
            # bash tool call with the text after BASHCMD:, then reply "bash said: <tool output>"
            if has_tool_result:
                res = [m for m in msgs[last_user + 1:] if m.get("role") == "tool"][-1].get("content")
                if isinstance(res, list):
                    res = "".join(p.get("text", "") for p in res if isinstance(p, dict))
                self.sse([{"choices": [{"index": 0, "delta": {"content": "bash said: " + str(res)}, "finish_reason": "stop"}]}, usage])
                return
            args = json.dumps({"command": text.split("BASHCMD:", 1)[1].strip()})
            self.sse([
                {"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                    {"index": 0, "id": "call_b", "type": "function", "function": {"name": "bash", "arguments": args}}]}}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}]},
                usage,
            ])
            return
        if "WRITE" in text and not has_tool_result:
            args = json.dumps({"file_path": "out.txt", "content": "hello from tool"})
            self.sse([
                {"choices": [{"index": 0, "delta": {"role": "assistant", "tool_calls": [
                    {"index": 0, "id": "call_1", "type": "function", "function": {"name": "write", "arguments": ""}}]}}]},
                {"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"arguments": args[:10]}}]}}]},
                {"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"arguments": args[10:]}}]}}]},
                {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}]},
                usage,
            ])
            return
        if "BIGCHUNK" in text:
            words = " ".join("w%03d" % i for i in range(1, 301))
            self.sse([{"choices": [{"index": 0, "delta": {"content": words}}]}, 2.0,
                      {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}, usage])
            return
        if "SLOWTEXT" in text:
            self.sse([{"choices": [{"index": 0, "delta": {"content": "alpha "}}]}, 1.0,
                      {"choices": [{"index": 0, "delta": {"content": "omega"}, "finish_reason": "stop"}]}])
            return
        if "NARRATE" in text and not has_tool_result:
            call = {"index": 0, "id": "call_n", "type": "function", "function": {"name": "bash", "arguments": json.dumps({"command": "true"})}}
            self.sse([{"choices": [{"index": 0, "delta": {"content": "looking first"}}]},
                      {"choices": [{"index": 0, "delta": {"tool_calls": [call]}, "finish_reason": "tool_calls"}]}])
            return
        reply = "done writing" if has_tool_result else "pong: " + text
        if "SAYBLOCK" in text and not has_tool_result:
            reply = "BLOCK: " + text  # pre-commit hook test: a reply that starts with BLOCK
        self.sse([
            {"choices": [{"index": 0, "delta": {"role": "assistant", "content": reply[:3]}}]},
            {"choices": [{"index": 0, "delta": {"content": reply[3:]}}]},
            {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
            usage,
        ])


class FixtureServer(ThreadingHTTPServer):
    # Do not permit another listener to share this socket's address.
    allow_reuse_address = False
    allow_reuse_port = False

    def server_bind(self):
        # HTTPServer reverse-resolves the bound host before returning. A slow
        # resolver can exhaust the readiness timeout even on loopback.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


srv = FixtureServer(("127.0.0.1", PORT), H)
if os.environ.get("FAKE_TLS_CERT"):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.environ["FAKE_TLS_CERT"], os.environ["FAKE_TLS_KEY"])
    if os.environ.get("FAKE_TLS_GROUPS"):
        ctx.set_groups(os.environ["FAKE_TLS_GROUPS"])
else:
    ctx = None

if len(sys.argv) <= 3:
    if ctx:
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    srv.serve_forever()
else:
    # A supervisor keeps the bound socket until launcher cleanup, including
    # after an unexpected worker exit. The port cannot be claimed between requests.
    ready = sys.argv[3]
    previous_mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
    worker = os.fork()
    if worker == 0:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)
        if ctx:
            srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
        with open(ready + ".tmp", "w") as f:
            print(srv.server_port, file=f)
        os.replace(ready + ".tmp", ready)
        srv.serve_forever()
        sys.exit(1)

    def stop(_signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, stop)
    try:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)
        os.waitpid(worker, 0)
        if not os.path.exists(ready):
            sys.exit(1)
        os.unlink(ready)
        print("Fake provider worker stopped", file=sys.stderr, flush=True)
        while True:
            conn, _ = srv.socket.accept()
            conn.close()
    finally:
        # If already reaped, do not signal a PID that could have been reused.
        try:
            if os.waitpid(worker, os.WNOHANG)[0] == 0:
                os.kill(worker, signal.SIGTERM)
                os.waitpid(worker, 0)
        except (ChildProcessError, ProcessLookupError):
            pass
        srv.server_close()
