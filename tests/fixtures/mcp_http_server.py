#!/usr/bin/env python3
# Tiny streamable-HTTP MCP server for tests: requires Mcp-Session-Id after initialize, answers tools/call as SSE.
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
SID = "sess-42"
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        m = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        meth, mid = m.get("method"), m.get("id")
        if meth != "initialize" and self.headers.get("Mcp-Session-Id") != SID:
            self.send_response(400); self.end_headers(); self.wfile.write(b"no session"); return
        if mid is None:
            self.send_response(202); self.end_headers(); return
        if meth == "initialize": res, sse = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "h", "version": "1"}}, False
        elif meth == "tools/list": res, sse = {"tools": [{"name": "shout.it", "description": "Uppercase", "inputSchema": {"type": "object"}}]}, False
        else: res, sse = {"content": [{"type": "text", "text": m["params"]["arguments"]["t"].upper()}]}, True
        body = json.dumps({"jsonrpc": "2.0", "id": mid, "result": res})
        self.send_response(200)
        if meth == "initialize": self.send_header("Mcp-Session-Id", SID)
        if sse:
            data = ("event: message\ndata: " + json.dumps({"jsonrpc": "2.0", "method": "notifications/progress", "params": {}}) + "\n\nevent: message\ndata: " + body + "\n\n").encode()
            self.send_header("Content-Type", "text/event-stream")
        else:
            data = body.encode(); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
