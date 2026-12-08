"""Local mock of the provider APIs Parlo speaks, for testing the app by hand.

Run `python3 tools/mock_server.py` (or pass another port, as in
`python3 tools/mock_server.py 8766`), then add a provider in the app with API
key test-key and one of these base URLs:

  OpenAI Chat Completions  http://localhost:8765/v1      (Authorization: Bearer test-key)
  OpenAI Responses         http://localhost:8765/v1      (Authorization: Bearer test-key)
  Anthropic Messages       http://localhost:8765/v1      (x-api-key: test-key)
  Google Gemini            http://localhost:8765/v1beta  (x-goog-api-key: test-key)

GET  /v1/models                                   -> the mock models (either OpenAI or Anthropic auth)
GET  /v1beta/models                               -> the same models, Gemini style
POST /v1/chat/completions                         -> OpenAI Chat Completions stream
POST /v1/responses                                -> OpenAI Responses stream
POST /v1/messages                                 -> Anthropic Messages stream
POST /v1beta/models/<model>:streamGenerateContent -> Gemini stream with ?alt=sse, else a JSON array
POST /v1/images/generations                       -> `n` small PNGs as b64_json (as URLs for model
                                                     "mock-image-url" or response_format "url")
GET  /files/mock.png                              -> the small PNG, for those URLs
POST /v1/audio/speech                             -> a short silent WAV, whatever the format asked
POST /v1/audio/transcriptions                     -> multipart in, {"text": "This is a mock transcription."}

Every dialect streams a Markdown reply as server-sent events, and:
  - reasons first for model "mock-reasoner", or when the request asks for
    thinking (Anthropic `thinking`, Gemini `includeThoughts`, Responses
    `reasoning`): reasoning_content, thinking blocks with a signature,
    thought parts, or reasoning summary events in two parts
  - a message containing "fail" returns HTTP 500 with an error body in that dialect's shape
  - a message containing "slow" streams slowly, for testing Stop
  - a Responses request with `"background": true` (and `"store": true`) keeps
    generating with nobody connected. GET /v1/responses/<id>?stream=true&
    starting_after=<n> streams its events after <n>, waiting for more while it
    runs; POST /v1/responses/<id>/cancel stops it. A message containing "drop"
    closes the first connection early, as a dropped network would
  - a title request gets a short title
  - a memory extraction request gets JSON adding a memory when the exchange
    mentions Hangzhou; a memory tidy-up request gets the list without repeats
  - when the request offers tools and the last user message contains
    "use tool", calls the tool whose name the message also contains, or the
    first one offered, with sample values for its required parameters,
    streamed in two pieces (Gemini sends a call whole, as the real API does)
  - when the last message is a tool result, replies with text quoting it
  - model "mock-image" answers with a short text and a small PNG where the
    dialect can carry images: Chat Completions `images` (OpenRouter style)
    and Gemini `inlineData` with a thought signature
"""

import base64
import json
import itertools
import struct
import sys
import threading
import time
import uuid
import zlib
from dataclasses import dataclass, field
from email.parser import BytesParser
from email.policy import HTTP
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

API_KEY = "test-key"
MODELS = ["mock-chat", "mock-reasoner", "mock-image"]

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

def checkerboard_png(width=256, height=256, square=32):
    """A valid PNG with a red and blue checkerboard."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = b"".join(
        b"\x00" + b"".join(b"\xff\x30\x30" if (x // square + y // square) % 2 == 0 else b"\x30\x60\xff" for x in range(width))
        for y in range(height)
    )
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)  # 8-bit RGB
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def silent_wav(seconds=0.25, rate=8000):
    """A valid mono 16-bit PCM WAV of silence."""
    samples = b"\x00\x00" * int(seconds * rate)
    fmt = struct.pack("<HHIIHH", 1, 1, rate, rate * 2, 2, 16)
    return (b"RIFF" + struct.pack("<I", 36 + len(samples)) + b"WAVE"
            + b"fmt " + struct.pack("<I", len(fmt)) + fmt + b"data" + struct.pack("<I", len(samples)) + samples)


PNG = checkerboard_png()
PNG_BASE64 = base64.b64encode(PNG).decode()
WAV = silent_wav()

REASONING = "The user wants a short trip near Shanghai. Hangzhou is close by train and has varied sights."
SIGNATURE = "mock-signature"
FAILURE = "The mock server failed on purpose."


@dataclass
class Turn:
    """What a request asks for, read from any dialect."""

    model: str = ""
    last_text: str = ""  # text of the last message when it is the user's
    tool_results: list = None  # results when the last message answers tool calls
    tools: list = field(default_factory=list)  # (name, JSON schema) of each tool offered
    thinking: bool = False


@dataclass
class Reply:
    """What to answer, before it is put into a dialect."""

    reasoning: list = field(default_factory=list)
    text: list = field(default_factory=list)
    tool_name: str = None
    tool_args: str = "{}"
    image: bool = False
    delay: float = 0.03

    @property
    def output_tokens(self):
        return len(self.reasoning) + len(self.text) + (2 if self.tool_name else 0) + (1290 if self.image else 0)


def plan_reply(turn):
    """The reply to a turn, or None when it should fail."""
    if turn.tool_results is not None:
        return Reply(text=split_keep("The tool returned: " + "; ".join(turn.tool_results)))
    last = turn.last_text
    if "Write a short title" in last:
        return Reply(text=["Weekend in Hangzhou"], delay=0.01)
    if "You maintain a short list of lasting facts" in last:
        # Learns one memory from any exchange that mentions Hangzhou.
        add = ["Is planning a weekend in Hangzhou."] if "hangzhou" in last.lower() else []
        return Reply(text=[json.dumps({"add": add, "update": [], "delete": []})], delay=0.01)
    if "Tidy up this list of facts" in last:
        facts = [line.split("] ", 1)[1] for line in last.splitlines() if line.startswith("[") and "] " in line]
        merged = list(dict.fromkeys(f.rstrip(".").lower() for f in facts))
        return Reply(text=[json.dumps({"memories": [m.capitalize() + "." for m in merged]})], delay=0.01)
    if "fail" in last.lower():
        return None
    delay = 0.25 if "slow" in last.lower() else 0.03
    reasoning = [w + " " for w in REASONING.split(" ")] if turn.thinking else []
    if turn.tools and "use tool" in last.lower():
        name, schema = next(((n, s) for n, s in turn.tools if n in last), turn.tools[0])
        return Reply(reasoning=reasoning, tool_name=name, tool_args=sample_arguments(schema), delay=delay)
    if turn.model == "mock-image":
        return Reply(reasoning=reasoning, text=split_keep("Here is a small test image."), image=True, delay=delay)
    return Reply(reasoning=reasoning, text=split_keep(REPLY), delay=delay)


def sample_arguments(schema):
    """JSON arguments with a sample value for each required parameter."""
    samples = {"string": "A lighthouse at dusk", "integer": 1, "number": 1, "boolean": True, "array": [], "object": {}}
    properties = (schema or {}).get("properties") or {}
    required = (schema or {}).get("required") or []
    arguments = {key: samples.get(str((properties.get(key) or {}).get("type", "string")).lower(), "") for key in required}
    return json.dumps(arguments, ensure_ascii=False)


def text_of(content):
    """The text of message content in any dialect: a string or a list of parts."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(
            part.get("text", "")
            for part in content
            if isinstance(part, dict) and part.get("type") in (None, "text", "input_text", "output_text")
        )
    return ""


# MARK: - Reading requests


def openai_chat_turn(body):
    messages = body.get("messages") or [{}]
    tools = body.get("tools") or []
    turn = Turn(
        model=body.get("model", ""),
        tools=[(t["function"]["name"], t["function"].get("parameters")) for t in tools],
        thinking=body.get("model") == "mock-reasoner",
    )
    if messages[-1].get("role") == "tool":
        turn.tool_results = [text_of(m.get("content")) for m in trailing(messages, lambda m: m.get("role") == "tool")]
    elif messages[-1].get("role") == "user":
        turn.last_text = text_of(messages[-1].get("content"))
    log_attachments(messages[-1].get("content"))
    return turn


def log_attachments(content):
    """Prints what the last message carried besides text, to check attachments."""
    parts = content if isinstance(content, list) else []
    images = sum(1 for p in parts if p.get("type") == "image_url")
    files = text_of(content).count("<file name=")
    if images or files:
        print(f"last message: {images} image(s), {files} file block(s)", flush=True)


def responses_turn(body):
    items = body.get("input") or []
    if isinstance(items, str):
        items = [{"role": "user", "content": items}]
    items = items or [{}]
    tools = [t for t in body.get("tools") or [] if t.get("type") == "function"]
    model = body.get("model", "")
    turn = Turn(
        model=model,
        tools=[(t["name"], t.get("parameters")) for t in tools],
        thinking="reasoner" in model or bool(body.get("reasoning")),
    )
    if items[-1].get("type") == "function_call_output":
        turn.tool_results = [str(i.get("output", "")) for i in trailing(items, lambda i: i.get("type") == "function_call_output")]
    elif items[-1].get("role") == "user":
        turn.last_text = text_of(items[-1].get("content"))
    return turn


def anthropic_turn(body):
    messages = body.get("messages") or [{}]
    tools = body.get("tools") or []
    model = body.get("model", "")
    thinking = (body.get("thinking") or {}).get("type") in ("enabled", "adaptive")
    turn = Turn(model=model, tools=[(t["name"], t.get("input_schema")) for t in tools], thinking=thinking or "reasoner" in model)
    last = messages[-1]
    content = last.get("content")
    results = [b for b in content if b.get("type") == "tool_result"] if isinstance(content, list) else []
    if results:
        turn.tool_results = [text_of(b.get("content", "")) for b in results]
    elif last.get("role") == "user":
        turn.last_text = text_of(content)
    return turn


def gemini_turn(body, model):
    contents = body.get("contents") or [{}]
    declarations = [d for t in body.get("tools") or [] for d in t.get("functionDeclarations", [])]
    thinking_config = (body.get("generationConfig") or {}).get("thinkingConfig") or {}
    turn = Turn(
        model=model,
        tools=[(d["name"], d.get("parameters")) for d in declarations],
        thinking=bool(thinking_config.get("includeThoughts")) or "reasoner" in model,
    )
    parts = contents[-1].get("parts", [])
    responses = [p["functionResponse"] for p in parts if "functionResponse" in p]
    if responses:
        turn.tool_results = [json.dumps(r.get("response"), ensure_ascii=False) for r in responses]
    elif contents[-1].get("role") == "user":
        turn.last_text = text_of(parts)
    return turn


def trailing(items, predicate):
    """The run of items at the end of a list that match a predicate, in order."""
    run = []
    for item in reversed(items):
        if not predicate(item):
            break
        run.insert(0, item)
    return run


# MARK: - Writing replies
# Each writer turns a Reply into frames: (event name or None, data, pause after).


def halves(text):
    """A string in two pieces, as streamed tool arguments arrive."""
    middle = max(1, len(text) // 2)
    return [text[:middle], text[middle:]]


def openai_chat_frames(reply):
    def chunk(delta, finish=None):
        return {"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}

    frames = [(None, chunk({"reasoning_content": p}), reply.delay) for p in reply.reasoning]
    frames += [(None, chunk({"content": p}), reply.delay) for p in reply.text]
    if reply.image:
        image = {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{PNG_BASE64}"}}
        frames.append((None, chunk({"images": [image]}), reply.delay))
    if reply.tool_name:
        call = {"index": 0, "id": "call_mock1", "type": "function", "function": {"name": reply.tool_name, "arguments": ""}}
        frames.append((None, chunk({"tool_calls": [call]}), reply.delay))
        for piece in halves(reply.tool_args):
            frames.append((None, chunk({"tool_calls": [{"index": 0, "function": {"arguments": piece}}]}), reply.delay))
    frames.append((None, chunk({}, "tool_calls" if reply.tool_name else "stop"), 0))
    usage = {"prompt_tokens": 20, "completion_tokens": reply.output_tokens}
    frames.append((None, {"choices": [], "usage": usage}, 0))
    frames.append((None, "[DONE]", 0))
    return frames


def responses_frames(reply, model, response_id="resp_mock", background=False):
    frames, output = [], []

    def add(kind, pause=0, **fields):
        frames.append((kind, {"type": kind, "sequence_number": len(frames), **fields}, pause))

    response = {"id": response_id, "object": "response", "model": model, "status": "in_progress", "output": [],
                "usage": None, "background": background}
    add("response.created", response=response)
    add("response.in_progress", response=response)

    if reply.reasoning:
        index, item = len(output), {"id": "rs_mock", "type": "reasoning", "summary": []}
        add("response.output_item.added", output_index=index, item=item)
        half = len(reply.reasoning) // 2
        for summary_index, pieces in enumerate([reply.reasoning[:half], reply.reasoning[half:]]):
            ids = {"item_id": "rs_mock", "output_index": index, "summary_index": summary_index}
            add("response.reasoning_summary_part.added", part={"type": "summary_text", "text": ""}, **ids)
            for piece in pieces:
                add("response.reasoning_summary_text.delta", reply.delay, delta=piece, **ids)
            text = "".join(pieces)
            add("response.reasoning_summary_text.done", text=text, **ids)
            add("response.reasoning_summary_part.done", part={"type": "summary_text", "text": text}, **ids)
            item["summary"].append({"type": "summary_text", "text": text})
        add("response.output_item.done", output_index=index, item=item)
        output.append(item)

    if reply.text:
        index = len(output)
        ids = {"item_id": "msg_mock", "output_index": index, "content_index": 0}
        add("response.output_item.added", output_index=index,
            item={"id": "msg_mock", "type": "message", "status": "in_progress", "content": [], "role": "assistant"})
        add("response.content_part.added", part={"type": "output_text", "annotations": [], "text": ""}, **ids)
        for piece in reply.text:
            add("response.output_text.delta", reply.delay, delta=piece, logprobs=[], **ids)
        part = {"type": "output_text", "annotations": [], "text": "".join(reply.text)}
        add("response.output_text.done", text=part["text"], logprobs=[], **ids)
        add("response.content_part.done", part=part, **ids)
        item = {"id": "msg_mock", "type": "message", "status": "completed", "content": [part], "role": "assistant"}
        add("response.output_item.done", output_index=index, item=item)
        output.append(item)

    if reply.tool_name:
        index = len(output)
        item = {"id": "fc_mock", "type": "function_call", "status": "in_progress", "arguments": "",
                "call_id": "call_mock1", "name": reply.tool_name}
        add("response.output_item.added", output_index=index, item=item)
        for piece in halves(reply.tool_args):
            add("response.function_call_arguments.delta", reply.delay, item_id="fc_mock", output_index=index, delta=piece)
        add("response.function_call_arguments.done", item_id="fc_mock", output_index=index, name=reply.tool_name,
            arguments=reply.tool_args)
        item = {**item, "status": "completed", "arguments": reply.tool_args}
        add("response.output_item.done", output_index=index, item=item)
        output.append(item)

    usage = {
        "input_tokens": 20,
        "input_tokens_details": {"cached_tokens": 0},
        "output_tokens": reply.output_tokens,
        "output_tokens_details": {"reasoning_tokens": len(reply.reasoning)},
        "total_tokens": 20 + reply.output_tokens,
    }
    add("response.completed", response={**response, "status": "completed", "output": output, "usage": usage, "error": None})
    return frames


def anthropic_frames(reply, model):
    frames = []

    def add(kind, pause=0, **fields):
        frames.append((kind, {"type": kind, **fields}, pause))

    add("message_start", message={
        "id": "msg_mock", "type": "message", "role": "assistant", "model": model, "content": [],
        "stop_reason": None, "stop_sequence": None,
        "usage": {"input_tokens": 20, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 1},
    })
    add("ping")
    index = 0
    if reply.reasoning:
        add("content_block_start", index=index, content_block={"type": "thinking", "thinking": "", "signature": ""})
        for piece in reply.reasoning:
            add("content_block_delta", reply.delay, index=index, delta={"type": "thinking_delta", "thinking": piece})
        add("content_block_delta", index=index, delta={"type": "signature_delta", "signature": SIGNATURE})
        add("content_block_stop", index=index)
        index += 1
    if reply.text:
        add("content_block_start", index=index, content_block={"type": "text", "text": ""})
        for piece in reply.text:
            add("content_block_delta", reply.delay, index=index, delta={"type": "text_delta", "text": piece})
        add("content_block_stop", index=index)
        index += 1
    if reply.tool_name:
        add("content_block_start", index=index,
            content_block={"type": "tool_use", "id": "toolu_mock1", "name": reply.tool_name, "input": {}})
        for piece in [""] + halves(reply.tool_args):
            add("content_block_delta", reply.delay, index=index, delta={"type": "input_json_delta", "partial_json": piece})
        add("content_block_stop", index=index)
    add("message_delta", delta={"stop_reason": "tool_use" if reply.tool_name else "end_turn", "stop_sequence": None},
        usage={"output_tokens": reply.output_tokens})
    add("message_stop")
    return frames


def gemini_frames(reply, model):
    def chunk(parts, final=False):
        payload = {
            "candidates": [{"content": {"parts": parts, "role": "model"}, "index": 0}],
            "usageMetadata": {"promptTokenCount": 20, "totalTokenCount": 20},
            "modelVersion": model,
            "responseId": "mock-response",
        }
        if final:
            payload["candidates"][0]["finishReason"] = "STOP"
            thoughts = len(reply.reasoning)
            candidates = reply.output_tokens - thoughts
            payload["usageMetadata"] = {
                "promptTokenCount": 20,
                "candidatesTokenCount": candidates,
                "thoughtsTokenCount": thoughts,
                "totalTokenCount": 20 + candidates + thoughts,
            }
        return payload

    frames = [(None, chunk([{"text": p, "thought": True}]), reply.delay) for p in reply.reasoning]
    frames += [(None, chunk([{"text": p}]), reply.delay) for p in reply.text]
    final_parts = []
    if reply.image:
        final_parts.append({"inlineData": {"mimeType": "image/png", "data": PNG_BASE64}, "thoughtSignature": SIGNATURE})
    if reply.tool_name:
        final_parts.append({"functionCall": {"id": "mock-call-1", "name": reply.tool_name, "args": json.loads(reply.tool_args)},
                            "thoughtSignature": SIGNATURE})
    frames.append((None, chunk(final_parts, final=True), 0))
    return frames


# MARK: - Server


class BackgroundResponse:
    """A Responses background response, generated on its own thread whether
    or not anyone is connected, as the real server does."""

    responses = {}
    lock = threading.Lock()

    def __init__(self, frames):
        self.frames = []
        self.status = "in_progress"
        self.changed = threading.Condition()
        threading.Thread(target=self.generate, args=(frames,), daemon=True).start()

    def generate(self, frames):
        for event, data, pause in frames:
            with self.changed:
                if self.status == "cancelled":
                    return
                self.frames.append((event, data, 0))
                self.changed.notify_all()
            if pause:
                time.sleep(pause)
        with self.changed:
            self.status = "completed"
            self.changed.notify_all()

    def cancel(self):
        with self.changed:
            if self.status == "in_progress":
                self.status = "cancelled"
            self.changed.notify_all()

    def follow(self, after):
        """The events numbered above `after`, waiting for new ones until the response ends."""
        index = 0
        while True:
            with self.changed:
                while index >= len(self.frames) and self.status == "in_progress":
                    self.changed.wait(timeout=1)
                if index >= len(self.frames):
                    return
                frame = self.frames[index]
            index += 1
            if frame[1]["sequence_number"] > after:
                yield frame

    @classmethod
    def start(cls, reply, model):
        response_id = f"resp_{uuid.uuid4().hex[:12]}"
        response = cls(responses_frames(reply, model, response_id, background=True))
        with cls.lock:
            cls.responses[response_id] = response
        print(f"background response {response_id}", flush=True)
        return response_id, response

    @classmethod
    def find(cls, response_id):
        with cls.lock:
            return cls.responses.get(response_id)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print(fmt % args, flush=True)

    # Auth and errors, in each dialect's shape.

    def openai_authorized(self):
        if self.headers.get("Authorization") == f"Bearer {API_KEY}":
            return True
        self.send_json(401, {"error": {"message": "Invalid API key", "type": "invalid_request_error"}})
        return False

    def anthropic_authorized(self):
        if self.headers.get("x-api-key") == API_KEY:
            return True
        self.send_json(401, {"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}})
        return False

    def gemini_authorized(self, query):
        if self.headers.get("x-goog-api-key") == API_KEY or query.get("key") == [API_KEY]:
            return True
        self.send_json(400, {"error": {"code": 400, "message": "API key not valid. Please pass a valid API key.",
                                       "status": "INVALID_ARGUMENT"}})
        return False

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if status >= 400:
            # The request body may be unread, so the connection cannot be reused.
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(data)

    def send_bytes(self, status, data, content_type):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def read_raw(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def read_body(self):
        return json.loads(self.read_raw() or b"{}")

    def read_form(self):
        """The fields of a multipart/form-data body: name -> (filename, content type, bytes)."""
        raw = self.read_raw()
        head = f"Content-Type: {self.headers.get('Content-Type', '')}\r\n\r\n".encode()
        message = BytesParser(policy=HTTP).parsebytes(head + raw)
        if not message.is_multipart():
            return {}
        return {
            part.get_param("name", header="content-disposition"):
                (part.get_filename(), part.get_content_type(), part.get_payload(decode=True) or b"")
            for part in message.iter_parts()
        }

    def do_GET(self):
        url = urlparse(self.path)
        path = url.path.rstrip("/")
        if path == "/v1/models":
            # The OpenAI dialects and Anthropic share this endpoint.
            if self.headers.get("x-api-key") is not None:
                authorized = self.anthropic_authorized()
            else:
                authorized = self.openai_authorized()
            if authorized:
                self.send_json(200, {"object": "list", "data": [{"id": m, "type": "model"} for m in MODELS]})
        elif path.startswith("/v1/responses/"):
            if not self.openai_authorized():
                return
            response_id = path.removeprefix("/v1/responses/")
            response = BackgroundResponse.find(response_id)
            if response is None:
                return self.send_json(404, {"error": {"message": f"Response with id '{response_id}' not found.",
                                                      "type": "invalid_request_error"}})
            query = parse_qs(url.query)
            if query.get("stream") == ["true"]:
                after = int(query.get("starting_after", ["-1"])[0])
                print(f"resuming {response_id} after {after}", flush=True)
                self.stream(response.follow(after))
            else:
                self.send_json(200, {"id": response_id, "object": "response", "status": response.status, "background": True})
        elif path == "/files/mock.png":
            self.send_bytes(200, PNG, "image/png")
        elif path == "/v1beta/models":
            if self.gemini_authorized(parse_qs(url.query)):
                models = [{"name": f"models/{m}", "supportedGenerationMethods": ["generateContent", "countTokens"]}
                          for m in MODELS]
                models.append({"name": "models/mock-embedding", "supportedGenerationMethods": ["embedContent"]})
                self.send_json(200, {"models": models})
        else:
            self.send_json(404, {"error": {"message": "Not found"}})

    def do_POST(self):
        url = urlparse(self.path)
        path = url.path.rstrip("/")
        query = parse_qs(url.query)
        gemini_prefix, gemini_suffix = "/v1beta/models/", ":streamGenerateContent"

        if path == "/v1/chat/completions":
            if not self.openai_authorized():
                return
            reply = plan_reply(openai_chat_turn(self.read_body()))
            if reply is None:
                return self.send_json(500, {"error": {"message": FAILURE, "type": "server_error"}})
            self.stream(openai_chat_frames(reply))
        elif path == "/v1/responses":
            if not self.openai_authorized():
                return
            body = self.read_body()
            turn = responses_turn(body)
            reply = plan_reply(turn)
            if reply is None:
                return self.send_json(500, {"error": {"message": FAILURE, "type": "server_error"}})
            if body.get("background"):
                if body.get("store") is False:
                    return self.send_json(400, {"error": {"message": "Background mode requires store=true.",
                                                          "type": "invalid_request_error"}})
                _, response = BackgroundResponse.start(reply, turn.model)
                frames = response.follow(-1)
                if "drop" in turn.last_text.lower():
                    frames = itertools.islice(frames, 12)
                self.stream(frames)
            else:
                self.stream(responses_frames(reply, turn.model))
        elif path.startswith("/v1/responses/") and path.endswith("/cancel"):
            if not self.openai_authorized():
                return
            response_id = path.removeprefix("/v1/responses/").removesuffix("/cancel")
            response = BackgroundResponse.find(response_id)
            if response is None:
                return self.send_json(404, {"error": {"message": f"Response with id '{response_id}' not found."}})
            response.cancel()
            print(f"cancelled {response_id}", flush=True)
            self.send_json(200, {"id": response_id, "object": "response", "status": response.status, "background": True})
        elif path == "/v1/messages":
            if not self.anthropic_authorized():
                return
            turn = anthropic_turn(self.read_body())
            reply = plan_reply(turn)
            if reply is None:
                return self.send_json(500, {"type": "error", "error": {"type": "api_error", "message": FAILURE}})
            self.stream(anthropic_frames(reply, turn.model))
        elif path == "/v1/images/generations":
            if not self.openai_authorized():
                return
            body = self.read_body()
            if "fail" in str(body.get("prompt", "")).lower():
                return self.send_json(500, {"error": {"message": FAILURE, "type": "server_error"}})
            count = max(1, min(int(body.get("n") or 1), 4))
            as_url = body.get("model") == "mock-image-url" or body.get("response_format") == "url"
            host = self.headers.get("Host", "127.0.0.1:8765")
            item = {"url": f"http://{host}/files/mock.png"} if as_url else {"b64_json": PNG_BASE64}
            self.send_json(200, {"created": int(time.time()), "data": [item] * count, "output_format": "png",
                                 "usage": {"input_tokens": 10, "output_tokens": 272 * count, "total_tokens": 10 + 272 * count}})
        elif path == "/v1/audio/speech":
            if not self.openai_authorized():
                return
            body = self.read_body()
            if not body.get("input") or not body.get("voice"):
                return self.send_json(400, {"error": {"message": "input and voice are required", "type": "invalid_request_error"}})
            self.send_bytes(200, WAV, "audio/wav")
        elif path == "/v1/audio/transcriptions":
            if not self.openai_authorized():
                return
            form = self.read_form()
            if "file" not in form or "model" not in form:
                return self.send_json(400, {"error": {"message": "file and model are required", "type": "invalid_request_error"}})
            filename, content_type, data = form["file"]
            print(f"transcribing {filename} ({content_type}, {len(data)} bytes)", flush=True)
            self.send_json(200, {"text": "This is a mock transcription.", "usage": {"type": "duration", "seconds": 1}})
        elif path.startswith(gemini_prefix) and path.endswith(gemini_suffix):
            if not self.gemini_authorized(query):
                return
            model = path[len(gemini_prefix):-len(gemini_suffix)]
            reply = plan_reply(gemini_turn(self.read_body(), model))
            if reply is None:
                return self.send_json(500, {"error": {"code": 500, "message": FAILURE, "status": "INTERNAL"}})
            frames = gemini_frames(reply, model)
            if query.get("alt") == ["sse"]:
                self.stream(frames, separator="\r\n\r\n")
            else:
                # Without alt=sse, streamGenerateContent answers with a JSON array.
                self.send_json(200, [data for _, data, _ in frames])
        else:
            self.send_json(404, {"error": {"message": "Not found"}})

    def stream(self, frames, separator="\n\n"):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            for event, data, pause in frames:
                text = data if isinstance(data, str) else json.dumps(data, ensure_ascii=False)
                line = f"event: {event}\ndata: {text}" if event else f"data: {text}"
                self.wfile.write((line + separator).encode())
                self.wfile.flush()
                if pause:
                    time.sleep(pause)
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
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    print(f"listening on http://127.0.0.1:{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
