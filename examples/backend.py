#!/usr/bin/env python3
"""Text Fingerprint backend: deterministic SHA-256 fingerprints for text.

Standard library only. Run it, then call it:

    SERVICE_ID=text-fingerprint-your-unique-suffix python3 examples/backend.py
    curl http://127.0.0.1:8080/v1/version
    curl http://127.0.0.1:8080/v1/health
    curl -X POST http://127.0.0.1:8080/v1/fingerprint \
      -H 'Content-Type: application/json' \
      -d '{"text": "Pocket Network"}'

The fingerprint is plain SHA-256 over the UTF-8 bytes of the text, so any
caller can verify an answer independently, for example with sha256sum.

Configuration is by environment variable:
    SERVICE_ID               identity returned by /v1/version and /v1/health
    HOST                     bind address, default 127.0.0.1
    PORT                     bind port, default 8080; 0 picks a free port
    MAX_BODY_BYTES           request body limit, default 1000000
    MAX_CONCURRENT_REQUESTS  in-flight request limit, default 64
    RATE_LIMIT_PER_MINUTE    per-client request limit, default 0 (disabled;
                             enable it or enforce it at the reverse proxy)
    SOCKET_TIMEOUT_SECONDS   per-connection timeout, default 10

Production note: keep this process on localhost or a private network and
put the RelayMiner in front of it. If you expose it through your own reverse
proxy instead, terminate TLS at the proxy, forward only the documented
paths, set body and rate limits there as well, and keep the JSON access log
this process writes to stderr. The log records method, path, status, and
duration. It never records request bodies.
"""
import hashlib
import json
import os
import re
import sys
import threading
import time
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

VERSION = "0.2.0"
SERVICE_ID = os.environ.get("SERVICE_ID", "text-fingerprint-v1")
MAX_BODY = int(os.environ.get("MAX_BODY_BYTES", "1000000"))
MAX_CONCURRENT = int(os.environ.get("MAX_CONCURRENT_REQUESTS", "64"))
RATE_LIMIT = int(os.environ.get("RATE_LIMIT_PER_MINUTE", "0"))
SOCKET_TIMEOUT = float(os.environ.get("SOCKET_TIMEOUT_SECONDS", "10"))
SELF_TEST_TEXT = "Pocket Network"
SELF_TEST_SHA256 = (
    "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356"
)
SERVICE_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,42}$")

if not SERVICE_ID_PATTERN.fullmatch(SERVICE_ID):
    raise SystemExit(
        "SERVICE_ID must be 1 to 42 characters using letters, digits, "
        "hyphens, or underscores"
    )
if MAX_BODY < 0 or MAX_CONCURRENT < 1 or RATE_LIMIT < 0 or SOCKET_TIMEOUT <= 0:
    raise SystemExit("invalid backend limit configuration")


def fingerprint(text):
    raw = text.encode("utf-8", errors="strict")
    return {
        "sha256": hashlib.sha256(raw).hexdigest(),
        "bytes": len(raw),
        "characters": len(text),
        "words": len(text.split()),
        "lines": text.count("\n") + 1 if text else 0,
    }


class FingerprintHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 128

    def __init__(self, server_address, handler_class):
        super().__init__(server_address, handler_class)
        self.request_slots = threading.BoundedSemaphore(MAX_CONCURRENT)
        self.rate_lock = threading.Lock()
        self.rate_windows = defaultdict(deque)

    def rate_limited(self, client):
        if RATE_LIMIT == 0:
            return False
        now = time.monotonic()
        with self.rate_lock:
            window = self.rate_windows[client]
            while window and window[0] <= now - 60:
                window.popleft()
            if len(window) >= RATE_LIMIT:
                return True
            window.append(now)
            return False


class Handler(BaseHTTPRequestHandler):
    server_version = "TextFingerprint"
    sys_version = ""
    timeout = SOCKET_TIMEOUT
    protocol_version = "HTTP/1.1"

    def _send(self, code, payload, extra_headers=None):
        try:
            body = json.dumps(payload, ensure_ascii=False).encode(
                "utf-8", errors="strict"
            )
        except (TypeError, ValueError, UnicodeEncodeError):
            code = 500
            body = b'{"error": "response encoding failed"}'
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for name, value in (extra_headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        return code

    def send_error(self, code, message=None, explain=None):
        # BaseHTTPRequestHandler otherwise emits HTML for malformed requests
        # and unknown methods. Gateways grade non-JSON error bodies badly,
        # so every error from this backend is a JSON object.
        try:
            self._send(code, {"error": message or "request failed"})
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def _read_json_body(self):
        lengths = self.headers.get_all("Content-Length") or []
        if len(lengths) > 1:
            return None, self._send(
                400, {"error": "duplicate Content-Length header"}
            )
        raw_length = lengths[0].strip() if lengths else "0"
        if not re.fullmatch(r"[0-9]+", raw_length):
            return None, self._send(
                400, {"error": "Content-Length must be a non-negative integer"}
            )
        if len(raw_length) > 12:
            return None, self._send(
                413, {"error": "body too large", "max_bytes": MAX_BODY}
            )
        length = int(raw_length)
        if length > MAX_BODY:
            return None, self._send(
                413, {"error": "body too large", "max_bytes": MAX_BODY}
            )
        if self.headers.get("Transfer-Encoding"):
            return None, self._send(
                400, {"error": "Transfer-Encoding is not supported"}
            )
        content_type = (self.headers.get("Content-Type") or "").split(";", 1)[0]
        if content_type.strip().lower() != "application/json":
            return None, self._send(
                415, {"error": "Content-Type must be application/json"}
            )
        body = self.rfile.read(length) if length else b""
        if len(body) != length:
            return None, self._send(400, {"error": "request body ended early"})
        try:
            request = json.loads(body.decode("utf-8", errors="strict"))
        except (UnicodeDecodeError, ValueError, RecursionError):
            return None, self._send(
                400, {"error": "body must be valid UTF-8 JSON"}
            )
        if not isinstance(request, dict):
            return None, self._send(400, {"error": "body must be a JSON object"})
        return request, None

    def _route(self):
        path = urlsplit(self.path).path
        if self.command == "GET" and path == "/v1/version":
            return self._send(200, {"service": SERVICE_ID, "version": VERSION})
        if self.command == "GET" and path == "/v1/health":
            # Readiness plus a functional self-test: health only reports ok
            # when the fingerprint path produces the known answer.
            if fingerprint(SELF_TEST_TEXT)["sha256"] != SELF_TEST_SHA256:
                return self._send(
                    503,
                    {
                        "status": "error",
                        "service": SERVICE_ID,
                        "version": VERSION,
                        "self_test": "failed",
                    },
                )
            return self._send(
                200,
                {
                    "status": "ok",
                    "service": SERVICE_ID,
                    "version": VERSION,
                    "self_test": "passed",
                },
            )
        if self.command == "GET" and path == "/":
            return self._send(
                200,
                {
                    "service": SERVICE_ID,
                    "version": VERSION,
                    "endpoints": [
                        "GET /v1/version",
                        "GET /v1/health",
                        "POST /v1/fingerprint",
                    ],
                },
            )
        if path == "/v1/fingerprint":
            if self.command != "POST":
                return self._send(
                    405,
                    {"error": "method not allowed", "path": path},
                    {"Allow": "POST"},
                )
            request, error_status = self._read_json_body()
            if request is None:
                return error_status
            text = request.get("text")
            if not isinstance(text, str):
                return self._send(
                    400, {"error": "expected JSON with a text string"}
                )
            try:
                result = fingerprint(text)
            except UnicodeEncodeError:
                return self._send(
                    400, {"error": "text must be encodable as UTF-8"}
                )
            return self._send(200, result)
        if path in ("/", "/v1/version", "/v1/health"):
            return self._send(
                405,
                {"error": "method not allowed", "path": path},
                {"Allow": "GET"},
            )
        return self._send(404, {"error": "not found", "path": path})

    def _handle(self):
        started = time.monotonic()
        status = 500
        if not self.server.request_slots.acquire(blocking=False):
            status = self._send(503, {"error": "server busy, retry shortly"})
            self._log(status, started)
            return
        try:
            if self.server.rate_limited(self.client_address[0]):
                status = self._send(
                    429,
                    {"error": "rate limit exceeded"},
                    {"Retry-After": "60"},
                )
            else:
                result = self._route()
                status = result if isinstance(result, int) else 400
        except (BrokenPipeError, ConnectionResetError):
            status = 499
        except Exception:
            try:
                status = self._send(500, {"error": "internal server error"})
            except (BrokenPipeError, ConnectionResetError, OSError):
                status = 500
        finally:
            self.server.request_slots.release()
            self._log(status, started)

    def _log(self, status, started):
        record = {
            "method": self.command,
            "path": urlsplit(self.path).path,
            "status": status,
            "duration_ms": round((time.monotonic() - started) * 1000, 3),
        }
        print(json.dumps(record), file=sys.stderr, flush=True)

    do_GET = _handle
    do_POST = _handle
    do_PUT = _handle
    do_PATCH = _handle
    do_DELETE = _handle
    do_HEAD = _handle
    do_OPTIONS = _handle
    do_TRACE = _handle

    def log_message(self, *args):
        pass


def main():
    host = os.environ.get("HOST", "127.0.0.1")
    try:
        port = int(os.environ.get("PORT", "8080"))
    except ValueError:
        raise SystemExit("PORT must be an integer from 0 to 65535")
    if not 0 <= port <= 65535:
        raise SystemExit("PORT must be an integer from 0 to 65535")
    server = FingerprintHTTPServer((host, port), Handler)
    actual_port = server.server_address[1]
    print(f"{SERVICE_ID} backend listening on {host}:{actual_port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
