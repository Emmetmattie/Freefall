import json, sys, os
def send(m): sys.stdout.write(json.dumps(m) + "\n"); sys.stdout.flush()
for line in sys.stdin:
    m = json.loads(line)
    meth, i = m.get("method"), m.get("id")
    if meth == "initialize":
        send({"jsonrpc": "2.0", "id": i, "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake"}}})
    elif meth == "tools/list":
        if not (m.get("params") or {}).get("cursor"):
            send({"jsonrpc": "2.0", "id": i, "result": {"tools": [{"name": "echo", "description": "Echo", "inputSchema": {"$schema": "x", "type": "object", "properties": {"text": {"type": "string"}}}, "annotations": {"readOnlyHint": True}}], "nextCursor": "p2"}})
        else:
            send({"jsonrpc": "2.0", "id": i, "result": {"tools": [{"name": "send.mail", "description": "Send", "inputSchema": {"type": "object"}}]}})
    elif meth == "tools/call":
        a = m["params"]["arguments"]
        send({"jsonrpc": "2.0", "id": i, "result": {"content": [{"type": "text", "text": "echo:" + a.get("text", "") + ":" + os.environ.get("FAKE_TOKEN", "")}]}})
    elif i is not None:
        send({"jsonrpc": "2.0", "id": i, "error": {"code": -32601, "message": "nope"}})
