"""Local mock of an OpenAI-compatible server for testing Parlo by hand.

Run `python3 tools/mock_server.py`, then add a provider in the app with
Base URL http://localhost:8765/v1 and API key test-key.

GET  /v1/models            -> two models
POST /v1/chat/completions  -> streams a Markdown reply as server-sent events
  - model "mock-reasoner" streams reasoning_content first
  - a message containing "fail" returns HTTP 500 with an error body
  - a message containing "slow" streams slowly, for testing Stop
  - a title request gets a short title
Requires "Authorization: Bearer test-key".
"""

import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

API_KEY = "test-key"

REPLY = """## Hangzhou for a weekend

Hangzhou is **45 minutes** from Shanghai by high-speed train.

1. West Lake at sunrise
2. Tea fields in *Longjing* village
3. Dinner on Hefang Street

| Day | Plan |
| --- | --- |
| Sat | West Lake, Lingyin Temple |
| Sun | Longjing tea fields |

```python
def budget(days, per_day=600):
    return days * per_day
```

A two-day trip costs about $2 \\times 600 = 1200$ yuan.
"""

REASONING = "The user wants a short trip near Shanghai. Hangzhou is close by train and has varied sights."


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print(fmt % args, flush=True)

    def authorized(self):
        if self.headers.get("Authorization") == f"Bearer {API_KEY}":
            return True
        self.send_json(401, {"error": {"message": "Invalid API key", "type": "invalid_request_error"}})
        return False

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/") != "/v1/models":
            return self.send_json(404, {"error": {"message": "Not found"}})
        if self.authorized():
            self.send_json(200, {"object": "list", "data": [{"id": "mock-chat"}, {"id": "mock-reasoner"}]})

    def do_POST(self):
        if self.path.rstrip("/") != "/v1/chat/completions":
            return self.send_json(404, {"error": {"message": "Not found"}})
        if not self.authorized():
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        messages = body.get("messages", [])
        last = messages[-1]["content"] if messages else ""

        if "Write a short title" in last:
            return self.stream([("content", "Weekend in Hangzhou")], delay=0.01)
        if "fail" in last.lower():
            return self.send_json(500, {"error": {"message": "The mock server failed on purpose."}})

        delay = 0.25 if "slow" in last.lower() else 0.03
        pieces = []
        if body.get("model") == "mock-reasoner":
            pieces += [("reasoning_content", w + " ") for w in REASONING.split(" ")]
        pieces += [("content", w) for w in split_keep(REPLY)]
        self.stream(pieces, delay)

    def stream(self, pieces, delay):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            for field, text in pieces:
                chunk = {"choices": [{"index": 0, "delta": {field: text}, "finish_reason": None}]}
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
                self.wfile.flush()
                time.sleep(delay)
            usage = {"choices": [], "usage": {"prompt_tokens": 20, "completion_tokens": len(pieces)}}
            self.wfile.write(f"data: {json.dumps(usage)}\n\ndata: [DONE]\n\n".encode())
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            print("client disconnected", flush=True)
        self.close_connection = True


def split_keep(text):
    """Split into words while keeping the spaces and newlines attached."""
    out, word = [], ""
    for ch in text:
        word += ch
        if ch in " \n":
            out.append(word)
            word = ""
    if word:
        out.append(word)
    return out


if __name__ == "__main__":
    print("listening on http://127.0.0.1:8765", flush=True)
    ThreadingHTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
