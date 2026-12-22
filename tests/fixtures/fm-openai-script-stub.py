#!/usr/bin/env python3
"""Scripted stand-in for an OpenAI-compatible chat model: replay tool calls, record requests.

usage: fm-openai-script-stub.py <port-file> <script-file> <capture-file>

Binds an ephemeral loopback port and writes it to <port-file>. <script-file> is a JSON list of
steps, each {"calls": [{"name": ..., "arguments": {...}}]} or {"text": ...}; step i answers the
request that carries i assistant messages, so every tool round advances the script, and a
request offering no tools (a title or summary side call) gets plain text. Each request body is
appended to <capture-file> as one JSON line. No model is contacted, so a run costs no tokens.
"""
import http.server
import json
import sys
import time

port_file, script_file, capture_file = sys.argv[1], sys.argv[2], sys.argv[3]
with open(script_file) as handle:
    SCRIPT = json.load(handle)


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_event(self, payload):
        self.wfile.write(b"data: " + json.dumps(payload).encode() + b"\n\n")
        self.wfile.flush()

    def do_GET(self):
        reply = b'{"object":"list","data":[{"id":"stub","object":"model"}]}'
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        with open(capture_file, "a") as out:
            out.write(json.dumps(request) + "\n")
        if not request.get("tools"):
            step = {"text": "stub"}
        else:
            turn = sum(1 for m in request.get("messages", []) if m.get("role") == "assistant")
            step = SCRIPT[turn] if turn < len(SCRIPT) else {"text": "done"}
        created = int(time.time())
        base = {"id": "stub-%d" % created, "object": "chat.completion.chunk", "created": created, "model": "stub"}
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        self.send_event(dict(base, choices=[{"index": 0, "delta": {"role": "assistant"}, "finish_reason": None}]))
        if "calls" in step:
            for index, call in enumerate(step["calls"]):
                self.send_event(dict(base, choices=[{"index": 0, "finish_reason": None, "delta": {"tool_calls": [{
                    "index": index, "id": "call_%d_%d" % (created, index), "type": "function",
                    "function": {"name": call["name"], "arguments": json.dumps(call["arguments"])}}]}}]))
            finish = "tool_calls"
        else:
            self.send_event(dict(base, choices=[{"index": 0, "delta": {"content": step["text"]}, "finish_reason": None}]))
            finish = "stop"
        self.send_event(dict(base, choices=[{"index": 0, "delta": {}, "finish_reason": finish}],
                             usage={"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}))
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w") as out:
    out.write(str(server.server_address[1]))
server.serve_forever()
