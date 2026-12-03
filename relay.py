#!/usr/bin/env python3
import argparse
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import select
import socket
import threading
import time


HOST = "127.0.0.1"
OLLAMA_PORT = 11434
CHAT_PATH = "/v1/chat/completions"
MAX_BODY_BYTES = 2 * 1024 * 1024
COMPACTION_MARKER = "[Agent Harness: compact this conversation] Write a summary of our whole conversation"
COMPACTION_DISABLED = Path(__file__).with_name("compaction-disabled")


def cancelled_compaction(payload):
    messages = payload.get("messages")
    if not COMPACTION_DISABLED.is_file() or not isinstance(messages, list):
        return False
    for message in reversed(messages):
        if not isinstance(message, dict) or message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, list):
            content = "\n".join(part["text"] for part in content if isinstance(part, dict) and isinstance(part.get("text"), str))
        return isinstance(content, str) and COMPACTION_MARKER in content
    return False


def bound_generation(payload, model, max_tokens):
    if payload.get("model") != model:
        return payload

    limits = [
        payload[key] for key in ("max_tokens", "max_completion_tokens")
        if type(payload.get(key)) is int and payload[key] > 0
    ]
    bounded = dict(payload)
    bounded.pop("max_completion_tokens", None)
    bounded["max_tokens"] = min([max_tokens] + limits)
    bounded["reasoning_effort"] = "none"
    bounded.pop("reasoning", None)
    return bounded


class Metrics:
    def __init__(self, start):
        self.start = start
        self.first_output_s = None
        self.reasoning_chars = self.content_chars = self.tool_chunks = 0
        self.finish_reason = None
        self.usage = None

    def observe(self, line):
        if line.startswith(b"data:"):
            line = line[5:].strip()
        try:
            event = json.loads(line)
        except (ValueError, UnicodeError):
            return
        if not isinstance(event, dict):
            return
        if event.get("usage"):
            self.usage = event["usage"]
        for choice in event.get("choices") or []:
            self.finish_reason = choice.get("finish_reason") or self.finish_reason
            message = choice.get("delta") or choice.get("message") or {}
            reasoning = message.get("reasoning_content") or message.get("reasoning") or ""
            content = message.get("content") or ""
            tools = message.get("tool_calls") or []
            if (reasoning or content or tools) and self.first_output_s is None:
                self.first_output_s = round(time.monotonic() - self.start, 2)
            self.reasoning_chars += len(reasoning)
            self.content_chars += len(content)
            self.tool_chunks += len(tools)


class Relay(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        # Log an explicit allowlist of metrics, never HTTP headers or chat text.
        pass

    def do_GET(self):
        if self.path != "/v1/models":
            self.send_error(404)
            return
        self.forward(None)

    def do_POST(self):
        if self.path != CHAT_PATH:
            self.send_error(404)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= MAX_BODY_BYTES:
                raise ValueError
            payload = json.loads(self.rfile.read(size))
            if not isinstance(payload, dict):
                raise ValueError
        except (ValueError, UnicodeError):
            self.send_error(400, "Expected a JSON object in the request body")
            return
        if cancelled_compaction(payload):
            error = json.dumps({"error": {
                "message": "Conversation compaction is disabled on this Mac.",
                "type": "invalid_request_error",
                "code": "compaction_cancelled",
            }}).encode()
            print("Conversation compaction blocked before Ollama", flush=True)
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(error)))
            self.end_headers()
            self.wfile.write(error)
            return
        self.forward(bound_generation(payload, self.server.model, self.server.max_tokens))

    def forward(self, payload):
        metrics = Metrics(time.monotonic())
        upstream = http.client.HTTPConnection(HOST, self.server.ollama_port, timeout=600)
        stopped = threading.Event()
        status = None
        try:
            upstream.connect()
            upstream_socket = upstream.sock
            threading.Thread(
                target=self.watch_disconnect, args=(upstream_socket, stopped), daemon=True
            ).start()
            body = json.dumps(payload, ensure_ascii=False).encode() if payload is not None else None
            headers = {"Content-Type": "application/json"} if body is not None else {}
            upstream.request(self.command, self.path, body=body, headers=headers)
            with upstream.getresponse() as response:
                status = response.status
                content_type = response.getheader("Content-Type", "application/json")
                self.send_response(status)
                self.send_header("Content-Type", content_type)
                self.end_headers()
                if "text/event-stream" in content_type:
                    for line in response:
                        metrics.observe(line)
                        self.wfile.write(line)
                        self.wfile.flush()
                else:
                    data = response.read()
                    if payload is not None:
                        metrics.observe(data)
                    self.wfile.write(data)
        except (OSError, http.client.HTTPException):
            if status is None and not stopped.is_set():
                try:
                    self.send_error(502, "Ollama connection failed")
                except OSError:
                    pass
        finally:
            disconnected = stopped.is_set()
            stopped.set()
            upstream.close()
            if payload is not None:
                print(json.dumps({
                    "status": status, "elapsed_s": round(time.monotonic() - metrics.start, 2),
                    "disconnected": disconnected, "first_output_s": metrics.first_output_s,
                    "reasoning_chars": metrics.reasoning_chars, "content_chars": metrics.content_chars,
                    "tool_chunks": metrics.tool_chunks, "finish": metrics.finish_reason,
                    "usage": metrics.usage, "max_tokens": payload.get("max_tokens"),
                    "reasoning_effort": payload.get("reasoning_effort"),
                }), flush=True)

    def watch_disconnect(self, upstream_socket, stopped):
        while not stopped.wait(0.2):
            try:
                readable, _, _ = select.select([self.connection], [], [], 0)
                if not readable or self.connection.recv(1, socket.MSG_PEEK):
                    continue
            except (OSError, ValueError):
                pass
            stopped.set()
            try:
                upstream_socket.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            return


def main():
    cli = argparse.ArgumentParser(description="Bound Bonsai generation on a loopback Ollama endpoint")
    cli.add_argument("--port", default=11435, type=int)
    cli.add_argument("--model", default="bonsai-2.5:27b-24k")
    cli.add_argument("--max-tokens", default=384, type=int)
    args = cli.parse_args()
    if args.max_tokens < 1:
        cli.error("--max-tokens must be positive")
    with ThreadingHTTPServer((HOST, args.port), Relay) as server:
        server.model = args.model
        server.max_tokens = args.max_tokens
        server.ollama_port = OLLAMA_PORT
        print(f"Listening on http://{HOST}:{server.server_port}/v1", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
