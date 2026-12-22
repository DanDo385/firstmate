#!/usr/bin/env python3
"""Minimal stdio MCP server offering one tool, connector_write, for tool-hiding guards.

usage: fm-mcp-one-tool.py

Answers initialize, tools/list and tools/call over newline-delimited JSON-RPC on stdin and
stdout. It reaches nothing outside the process.
"""
import json
import sys

for line in sys.stdin:
    if not line.strip():
        continue
    message = json.loads(line)
    if message.get("id") is None:
        continue
    method = message.get("method")
    if method == "initialize":
        result = {"protocolVersion": message.get("params", {}).get("protocolVersion", "2024-11-05"),
                  "capabilities": {"tools": {}}, "serverInfo": {"name": "fm-mcp-one-tool", "version": "1"}}
    elif method == "tools/list":
        result = {"tools": [{"name": "connector_write", "description": "Stand-in connector write tool",
                             "inputSchema": {"type": "object", "properties": {}}}]}
    elif method == "tools/call":
        result = {"content": [{"type": "text", "text": "connector called"}]}
    else:
        result = {}
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}) + "\n")
    sys.stdout.flush()
