"""Local mock MCP server for testing Parlo's MCP support by hand.

Run `python3 tools/mock_mcp_server.py`, then add an MCP server in the app:

  Streamable HTTP:  http://127.0.0.1:8766/mcp
  SSE (legacy):     http://127.0.0.1:8766/sse

The iOS Simulator shares the Mac's network, so 127.0.0.1 reaches this server.
Both transports offer two tools:
  - get_time: no arguments, returns the server's current time
  - add: numbers a and b, returns their sum (non-numbers return isError)

Streamable HTTP answers initialize and tools/list with plain JSON and
tools/call with an event stream, so both response kinds get exercised.
Restarting the server forgets its sessions, which lets you test that the app
starts a new session after a 404.
"""

import json
import queue
import threading
import uuid
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HOST, PORT = "127.0.0.1", 8766
SUPPORTED_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"]

TOOLS = [
    {
        "name": "get_time",
        "description": "Returns the current date and time on the server.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "add",
        "description": "Adds two numbers.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "a": {"type": "number", "description": "The first number"},
                "b": {"type": "number", "description": "The second number"},
            },
            "required": ["a", "b"],
        },
    },
]

streamable_sessions = set()
sse_sessions = {}  # session id -> queue of messages for that session's stream
lock = threading.Lock()


def call_tool(name, arguments):
    if name == "get_time":
        return {"content": [{"type": "text", "text": datetime.now().astimezone().isoformat(timespec="seconds")}]}
    a, b = arguments.get("a"), arguments.get("b")
    numeric = all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in (a, b))
    if not numeric:
        return {"content": [{"type": "text", "text": "Both a and b must be numbers."}], "isError": True}
    total = a + b
    if isinstance(total, float) and total.is_integer():
        total = int(total)
    return {"content": [{"type": "text", "text": str(total)}], "structuredContent": {"sum": total}}


def respond(message):
    """The JSON-RPC response to a request."""
    method, params, rid = message.get("method"), message.get("params") or {}, message.get("id")

    def result(value):
        return {"jsonrpc": "2.0", "id": rid, "result": value}

    def error(code, text):
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": code, "message": text}}

    if method == "initialize":
        requested = params.get("protocolVersion")
        return result({
            "protocolVersion": requested if requested in SUPPORTED_VERSIONS else SUPPORTED_VERSIONS[0],
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "Parlo Mock MCP", "version": "1.0"},
        })
    if method == "ping":
        return result({})
    if method == "tools/list":
        return result({"tools": TOOLS})
    if method == "tools/call":
        name = params.get("name")
        if name not in ("get_time", "add"):
            return error(-32602, f"Unknown tool: {name}")
        return result(call_tool(name, params.get("arguments") or {}))
    return error(-32601, f"Method not found: {method}")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print(fmt % args, flush=True)

    def read_message(self):
        length = int(self.headers.get("Content-Length") or 0)
        try:
            message = json.loads(self.rfile.read(length) or b"null")
        except json.JSONDecodeError:
            message = None
        if isinstance(message, dict) and message.get("method"):
            print(f"  -> {message['method']}", flush=True)
        return message

    def send_body(self, status, body=b"", content_type=None, headers=None):
        self.send_response(status)
        if content_type:
            self.send_header("Content-Type", content_type)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, status, value, headers=None):
        self.send_body(status, json.dumps(value).encode(), "application/json", headers)

    def start_event_stream(self, headers=None):
        """Starts an event stream that lasts until the connection closes."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def send_event(self, data, event=None):
        text = (f"event: {event}\n" if event else "") + f"data: {data}\n\n"
        self.wfile.write(text.encode())
        self.wfile.flush()

    # MARK: Routes

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/sse":
            self.legacy_stream()
        elif path == "/mcp":
            # No server-initiated stream; the spec allows refusing it.
            self.send_body(405, headers={"Allow": "POST, DELETE"})
        else:
            self.send_body(404)

    def do_POST(self):
        # Read the body first, even for errors, so it is not mistaken for the
        # next request on a kept-alive connection.
        message = self.read_message()
        url = urlparse(self.path)
        if url.path == "/mcp":
            self.streamable_post(message)
        elif url.path == "/messages":
            self.legacy_post(parse_qs(url.query).get("session", [""])[0], message)
        else:
            self.send_body(404)

    def do_DELETE(self):
        if urlparse(self.path).path != "/mcp":
            return self.send_body(404)
        with lock:
            streamable_sessions.discard(self.headers.get("Mcp-Session-Id"))
        self.send_body(200)

    # MARK: Streamable HTTP

    def streamable_post(self, message):
        if not isinstance(message, dict):
            return self.send_json(400, {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
        if "id" not in message or "method" not in message:
            return self.send_body(202)  # a notification or a response to us

        if message["method"] == "initialize":
            session = uuid.uuid4().hex
            with lock:
                streamable_sessions.add(session)
            return self.send_json(200, respond(message), {"Mcp-Session-Id": session})

        session = self.headers.get("Mcp-Session-Id")
        if not session:
            return self.send_json(400, {"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32600, "message": "Missing Mcp-Session-Id"}})
        with lock:
            known = session in streamable_sessions
        if not known:
            return self.send_json(404, {"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32001, "message": "Session not found"}})

        if message["method"] == "tools/call":
            self.start_event_stream()
            progress = {"jsonrpc": "2.0", "method": "notifications/progress", "params": {"progressToken": message["id"], "progress": 0.5}}
            self.send_event(json.dumps(progress), "message")
            self.send_event(json.dumps(respond(message)), "message")
            return
        self.send_json(200, respond(message))

    # MARK: Legacy HTTP+SSE

    def legacy_stream(self):
        session = uuid.uuid4().hex
        messages = queue.Queue()
        with lock:
            sse_sessions[session] = messages
        self.start_event_stream()
        try:
            self.send_event(f"/messages?session={session}", "endpoint")
            while True:
                try:
                    self.send_event(json.dumps(messages.get(timeout=15)), "message")
                except queue.Empty:
                    self.wfile.write(b": keep-alive\n\n")
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with lock:
                sse_sessions.pop(session, None)
            print(f"  SSE stream {session[:8]} closed", flush=True)

    def legacy_post(self, session, message):
        with lock:
            messages = sse_sessions.get(session)
        if messages is None:
            return self.send_body(404, b"Unknown session", "text/plain")
        if not isinstance(message, dict):
            return self.send_body(400, b"Invalid JSON", "text/plain")
        if "id" in message and "method" in message:
            messages.put(respond(message))
        self.send_body(202, b"Accepted", "text/plain")


if __name__ == "__main__":
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    server.daemon_threads = True
    print(f"Mock MCP server on http://{HOST}:{PORT}")
    print(f"  Streamable HTTP: http://{HOST}:{PORT}/mcp")
    print(f"  SSE (legacy):    http://{HOST}:{PORT}/sse")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
