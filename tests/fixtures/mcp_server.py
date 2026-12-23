#!/usr/bin/env python3
# Tiny MCP stdio server for tests: tools echo, add (paged tools/list), a failing call.
import json, sys
TOOLS = [
    {"name": "echo", "description": "Echo text back", "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]}},
    {"name": "add", "description": "Add two numbers", "inputSchema": {"type": "object", "properties": {"a": {"type": "number"}, "b": {"type": "number"}}}},
]
def send(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    m = json.loads(line); mid = m.get("id"); meth = m.get("method")
    if mid is None: continue
    if meth == "initialize":
        send({"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info", "data": "hi"}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "fx", "version": "1"}}})
    elif meth == "tools/list":
        cur = (m.get("params") or {}).get("cursor")
        if cur is None: send({"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS[:1], "nextCursor": "p2"}})
        else: send({"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS[1:]}})
    elif meth == "tools/call":
        p = m["params"]; a = p.get("arguments") or {}
        if p["name"] == "echo" and a.get("text") == "DIE-NOW": sys.exit(3)   # dies in the middle of a call
        elif p["name"] == "echo" and a.get("text") == "DIE-AFTER":           # answers, then dies
            send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": "bye"}]}}); sys.exit(0)
        elif p["name"] == "echo":
            send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": "echo: " + a.get("text", "")}, {"type": "image", "data": "AA==", "mimeType": "image/png"}]}})
        elif p["name"] == "add":
            if "a" not in a: send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": "missing a"}], "isError": True}})
            else: send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": str(a["a"] + a["b"])}]}})
        else: send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "unknown tool"}})
    else: send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "nope"}})
