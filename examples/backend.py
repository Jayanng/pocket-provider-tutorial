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

Every HTTP response this process sends has a JSON body, except HEAD
responses, which carry headers only. The Content-Length on a HEAD response
describes the JSON body the same request with another method would have
returned. This process never sends a 100 Continue response, so a client
that sends Expect: 100-continue should send its body without waiting for
one. Error responses close the connection. That includes errors found
before the request body has been read, so unread body bytes or a pipelined
request can never be mistaken for the next request on a kept-alive
connection. Successful responses keep the connection alive unless the
client asked to close it.

Only POST /v1/fingerprint accepts a request body. A Content-Length above
zero or a Transfer-Encoding header on a GET route is refused with 400 and
the connection is closed. Other routes refuse the method or path and also
close the connection, so their unread bodies cannot desynchronise the
connection either. Duplicate Content-Length and duplicate Content-Type
headers are refused with 400 on every route. The fingerprint body must be
a JSON object with no duplicate keys at any level, and the non-standard
constants NaN, Infinity, and -Infinity are refused with 400.

Configuration is by environment variable:
    SERVICE_ID               identity returned by /v1/version and /v1/health
    HOST                     bind address, default 127.0.0.1
    PORT                     bind port, default 8080; 0 picks a free port
    MAX_BODY_BYTES           request body limit, default 1000000
    MAX_CONCURRENT_REQUESTS  in-flight request limit, default 64
    MAX_CONNECTIONS          accepted connection limit, default 128. This
                             bounds handler threads, not only in-flight
                             requests. Connections past the limit get a
                             503 JSON response and are closed.
    RATE_LIMIT_PER_MINUTE    per-client request limit, default 0 (disabled;
                             enable it or enforce it at the reverse proxy)
    SOCKET_TIMEOUT_SECONDS   per-read timeout, default 10
    REQUEST_DEADLINE_SECONDS overall deadline for one request, from the
                             request line through the body, default 30.
                             A slow-trickle client cannot hold a slot
                             past it, however often it sends a byte.

Rate limiting note: behind RelayMiner every relay arrives from the same
client address, so a per-client limit here is effectively a global limit
on the whole service, not a per-caller limit. For that reason the probe
paths /v1/health and /v1/version are exempt from the limit, so readiness
and identity checks can never fail because fingerprint traffic used up
the budget. The limit still applies to /v1/fingerprint and every other
path. Prefer a limit at RelayMiner or your reverse proxy, where the real
caller can be told apart, and treat this setting as a coarse safety cap.
Rate-limit identities expire after their window passes and the number of
tracked identities is capped, so the bookkeeping cannot grow without
bound.

Production note: keep this process on localhost or a private network and
put the RelayMiner in front of it. If you expose it through your own reverse
proxy instead, terminate TLS at the proxy, forward only the documented
paths, set body and rate limits there as well, and keep the JSON access log
this process writes to stderr. The log records method, path, status, and
duration for every answered request, including malformed request lines,
unsupported methods, parse errors, rate-limit and server-busy refusals,
and connection-limit 503 responses, which carry an event field. A request
that misses its overall deadline after sending some bytes, whether in the
request line, the headers, or the body, is closed with no response and
logged exactly once with status 408. A partial request ended by a client
disconnect or a per-read timeout before the deadline is closed with no
response and logged exactly once with status 499, unless sending a
response had already begun, in which case that response status is logged.
An idle connection that sent no bytes for the current request is not
logged. The log never records request bodies.
"""
import hashlib
import io
import json
import math
import os
import re
import socket
import sys
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer
from urllib.parse import urlsplit

VERSION = "0.2.0"
RATE_WINDOW_SECONDS = 60
RATE_SWEEP_INTERVAL_SECONDS = 10
MAX_RATE_IDENTITIES = 10000
PROBE_PATHS = frozenset({"/v1/health", "/v1/version"})
SERVICE_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,42}$")
INTEGER_PATTERN = re.compile(r"[+-]?[0-9]+")


def _env_int(name, default, minimum, maximum):
    raw = os.environ.get(name)
    if raw is None:
        return default
    text = raw.strip()
    if not INTEGER_PATTERN.fullmatch(text):
        raise SystemExit(
            f"{name} must be an integer from {minimum} to {maximum}"
        )
    value = int(text)
    if not minimum <= value <= maximum:
        raise SystemExit(
            f"{name} must be an integer from {minimum} to {maximum}"
        )
    return value


def _env_timeout(name, default, maximum):
    raw = os.environ.get(name)
    if raw is None:
        return default
    try:
        value = float(raw.strip())
    except ValueError:
        raise SystemExit(
            f"{name} must be a finite number above 0 and at most {maximum}"
        ) from None
    if not math.isfinite(value) or not 0 < value <= maximum:
        raise SystemExit(
            f"{name} must be a finite number above 0 and at most {maximum}"
        )
    return value


SERVICE_ID = os.environ.get("SERVICE_ID", "text-fingerprint-v1")
HOST = os.environ.get("HOST", "127.0.0.1").strip()
PORT = _env_int("PORT", 8080, 0, 65535)
MAX_BODY = _env_int("MAX_BODY_BYTES", 1000000, 0, 100000000)
MAX_CONCURRENT = _env_int("MAX_CONCURRENT_REQUESTS", 64, 1, 10000)
MAX_CONNECTIONS = _env_int("MAX_CONNECTIONS", 128, 1, 10000)
RATE_LIMIT = _env_int("RATE_LIMIT_PER_MINUTE", 0, 0, 10000000)
SOCKET_TIMEOUT = _env_timeout("SOCKET_TIMEOUT_SECONDS", 10, 3600)
REQUEST_DEADLINE = _env_timeout("REQUEST_DEADLINE_SECONDS", 30, 3600)
SELF_TEST_TEXT = "Pocket Network"
SELF_TEST_SHA256 = (
    "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356"
)

if not SERVICE_ID_PATTERN.fullmatch(SERVICE_ID):
    raise SystemExit(
        "SERVICE_ID must be 1 to 42 characters using letters, digits, "
        "hyphens, or underscores"
    )
if not HOST:
    raise SystemExit("HOST must not be empty")


def fingerprint(text):
    raw = text.encode("utf-8", errors="strict")
    return {
        "sha256": hashlib.sha256(raw).hexdigest(),
        "bytes": len(raw),
        "characters": len(text),
        "words": len(text.split()),
        "lines": text.count("\n") + 1 if text else 0,
    }


def _object_without_duplicate_keys(pairs):
    # json.loads otherwise keeps the last value for a repeated key, so
    # {"text": "a", "text": "b"} would silently fingerprint "b". A
    # duplicate key at any level is refused instead.
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _reject_json_constant(name):
    # Python json accepts NaN, Infinity, and -Infinity by default.
    # None of them is standard JSON, so refuse them like any other
    # malformed body.
    raise ValueError(f"non-standard JSON constant: {name}")


class FingerprintHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 128

    def __init__(
        self,
        server_address,
        handler_class,
        max_connections=None,
        max_concurrent=None,
        rate_limit=None,
    ):
        if max_connections is None:
            max_connections = MAX_CONNECTIONS
        if max_concurrent is None:
            max_concurrent = MAX_CONCURRENT
        if max_connections < 1 or max_concurrent < 1:
            raise ValueError("connection and request limits must be positive")
        if rate_limit is not None and rate_limit < 0:
            raise ValueError("rate limit must not be negative")
        super().__init__(server_address, handler_class)
        self.connection_slots = threading.BoundedSemaphore(max_connections)
        self.request_slots = threading.BoundedSemaphore(max_concurrent)
        # None means read the module-level RATE_LIMIT at request time, so
        # the environment value and tests that patch it both keep working.
        self.rate_limit = rate_limit
        self.rate_lock = threading.Lock()
        self.rate_windows = {}
        # Zero makes the first rate check sweep any stale identities.
        self._rate_last_sweep = 0.0

    def server_bind(self):
        # HTTPServer.server_bind calls socket.getfqdn on the bind host.
        # That reverse DNS lookup can block for longer than a readiness
        # timeout on macOS, where resolving 127.0.0.1 may wait on the
        # system resolver, so the process binds but never reaches the
        # listening message or serve_forever in time. The server name is
        # only a label here, so keep the literal bind host and never
        # resolve it.
        TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port

    def process_request(self, request, client_address):
        # Take a connection slot before any thread exists. Without this a
        # client could force one thread per accepted connection even
        # though only MAX_CONCURRENT_REQUESTS of them may do work.
        if not self.connection_slots.acquire(blocking=False):
            self._reject_connection(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.connection_slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.connection_slots.release()

    def _reject_connection(self, request):
        body = b'{"error": "server busy, retry shortly"}'
        response = (
            b"HTTP/1.1 503 Service Unavailable\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: " + str(len(body)).encode("ascii") + b"\r\n"
            b"Cache-Control: no-store\r\n"
            b"X-Content-Type-Options: nosniff\r\n"
            b"Retry-After: 1\r\n"
            b"Connection: close\r\n"
            b"\r\n" + body
        )
        started = time.monotonic()
        try:
            request.settimeout(1)
            request.sendall(response)
            request.shutdown(socket.SHUT_WR)
            # Drain bytes the client already sent so closing the socket
            # does not reset the connection and lose the response. The
            # drain is capped in both bytes and time, so a client that
            # keeps sending cannot hold the accept loop: at most 65536
            # bytes and at most a quarter of a second, whichever ends
            # first.
            drain_deadline = time.monotonic() + 0.25
            drained = 0
            while drained < 65536:
                remaining = drain_deadline - time.monotonic()
                if remaining <= 0:
                    break
                request.settimeout(min(0.05, remaining))
                try:
                    chunk = request.recv(min(65536, 65536 - drained))
                except (socket.timeout, TimeoutError):
                    break
                if not chunk:
                    break
                drained += len(chunk)
        except OSError:
            pass
        finally:
            try:
                request.close()
            except OSError:
                pass
            record = {
                "method": "",
                "path": "",
                "status": 503,
                "duration_ms": round(
                    (time.monotonic() - started) * 1000, 3
                ),
                "event": "connection_limit",
            }
            try:
                print(json.dumps(record), file=sys.stderr, flush=True)
            except Exception:
                pass

    def handle_error(self, request, client_address):
        # A client that hangs up or times out is routine, not a server
        # fault worth a traceback in the log.
        if isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            return
        super().handle_error(request, client_address)

    def _sweep_rate_windows(self, now):
        cutoff = now - RATE_WINDOW_SECONDS
        expired = [
            client
            for client, window in self.rate_windows.items()
            if not window or window[-1] <= cutoff
        ]
        for client in expired:
            del self.rate_windows[client]
        self._rate_last_sweep = now

    def rate_limited(self, client, path=None):
        if path in PROBE_PATHS:
            return False
        limit = self.rate_limit if self.rate_limit is not None else RATE_LIMIT
        now = time.monotonic()
        with self.rate_lock:
            if (
                now - self._rate_last_sweep >= RATE_SWEEP_INTERVAL_SECONDS
                or len(self.rate_windows) >= MAX_RATE_IDENTITIES
            ):
                self._sweep_rate_windows(now)
            if limit == 0:
                return False
            window = self.rate_windows.get(client)
            if window is None:
                if len(self.rate_windows) >= MAX_RATE_IDENTITIES:
                    self._sweep_rate_windows(now)
                while len(self.rate_windows) >= MAX_RATE_IDENTITIES:
                    # Still full of live identities. Evict the one whose
                    # newest request is oldest so memory stays bounded.
                    oldest = min(
                        self.rate_windows,
                        key=lambda name: (
                            self.rate_windows[name][-1]
                            if self.rate_windows[name]
                            else float("-inf")
                        ),
                    )
                    del self.rate_windows[oldest]
                window = deque()
                self.rate_windows[client] = window
            while window and window[0] <= now - RATE_WINDOW_SECONDS:
                window.popleft()
            if len(window) >= limit:
                return True
            window.append(now)
            return False


class _DeadlineReader(io.RawIOBase):
    """Socket reader that enforces the overall request deadline.

    A per-read timeout alone lets a slow-trickle client hold a slot
    forever by sending one byte just inside each timeout. Every read
    here checks the wall-clock deadline for the current request and
    caps the socket timeout at the time remaining, so the request
    line, headers, and body together must arrive inside the deadline.
    """

    def __init__(self, handler):
        self._handler = handler

    def readable(self):
        return True

    def readinto(self, buffer):
        handler = self._handler
        deadline = getattr(handler, "_request_deadline", None)
        capped_by_deadline = False
        if deadline is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                handler._deadline_expired = True
                raise TimeoutError("request deadline exceeded")
            capped_by_deadline = remaining <= SOCKET_TIMEOUT
            handler.connection.settimeout(min(SOCKET_TIMEOUT, remaining))
        try:
            data = handler.connection.recv(len(buffer))
        except socket.timeout:
            # A timeout on a deadline-capped read means the overall
            # deadline expired. A timeout on a per-read cap is an
            # ordinary read timeout. The flag is what lets the access
            # log tell a 408 deadline miss from a 499 disconnect in
            # every phase, including the request line and headers,
            # where BaseHTTPRequestHandler swallows TimeoutError.
            if capped_by_deadline:
                handler._deadline_expired = True
            else:
                handler._read_timed_out = True
            raise TimeoutError("request read timed out") from None
        handler._request_bytes_read = (
            getattr(handler, "_request_bytes_read", 0) + len(data)
        )
        buffer[:len(data)] = data
        return len(data)


class Handler(BaseHTTPRequestHandler):
    server_version = "TextFingerprint"
    sys_version = ""
    timeout = SOCKET_TIMEOUT
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self._request_deadline = None
        self._request_bytes_read = 0
        self._request_has_bytes = False
        self._deadline_expired = False
        self._read_timed_out = False
        self._logged = False
        self._request_started = time.monotonic()
        # Replace the buffered reader with the deadline-aware one. The
        # writer keeps the standard buffered file.
        self.rfile = io.BufferedReader(
            _DeadlineReader(self), buffer_size=io.DEFAULT_BUFFER_SIZE
        )

    def _log_unanswered(self):
        # Exactly one access-log record for a request that got no
        # response: 408 when the overall deadline expired, 499 for an
        # ordinary disconnect or per-read timeout. A response already
        # begun keeps its own status and its own record, and an idle
        # connection that sent no bytes for this request is not logged.
        if self._response_sent or getattr(self, "_logged", False):
            return
        if not (
            getattr(self, "_request_has_bytes", False)
            or getattr(self, "_request_bytes_read", 0) > 0
            or getattr(self, "raw_requestline", b"")
        ):
            return
        status = 408 if getattr(self, "_deadline_expired", False) else 499
        self._log_once(status, self._request_started)

    def handle_one_request(self):
        self._response_sent = False
        self._response_status = None
        self._logged = False
        self._request_bytes_read = 0
        self._request_has_bytes = False
        self._deadline_expired = False
        self._read_timed_out = False
        # Clear the previous request identity so a partial request line
        # is never logged under the method and path of the request
        # before it on a kept-alive connection.
        self.command = None
        self.path = ""
        self.raw_requestline = b""
        self._request_started = time.monotonic()
        self._request_deadline = (
            self._request_started + REQUEST_DEADLINE
        )
        try:
            # Peek for the first byte of this request. Bytes already
            # buffered from a pipelined request count as sent for this
            # request even though no socket read happens for them now,
            # and an idle connection peeks empty or times out with no
            # bytes, which is how the log tells the two apart.
            peeked = self.rfile.peek(1)
            self._request_has_bytes = bool(peeked)
            super().handle_one_request()
        except (ConnectionError, TimeoutError):
            self.close_connection = True
            self._log_unanswered()
        else:
            if self._deadline_expired or self._read_timed_out:
                # BaseHTTPRequestHandler swallows TimeoutError from the
                # request line and header reads and returns normally,
                # so a deadline miss or read timeout in those phases
                # arrives here with no response and no log record yet.
                self.close_connection = True
                self._log_unanswered()
        finally:
            if self._response_sent and (self._response_status or 0) >= 400:
                # Belt and braces: an error response is always the last
                # response on its connection, whatever path produced it.
                self.close_connection = True

    def handle_expect_100(self):
        # Never send 100 Continue. It would be a response with no JSON
        # body, and header-level refusals such as 413 are cleaner when
        # the client has not been invited to send the body yet. Returning
        # True lets parsing finish; clients send the body anyway, and a
        # refusal closes the connection.
        return True

    def _path(self):
        raw = getattr(self, "path", "") or ""
        try:
            return urlsplit(raw).path
        except ValueError:
            return raw.split("?", 1)[0].split("#", 1)[0]

    def _send(self, code, payload, extra_headers=None):
        code = int(code)
        if getattr(self, "_response_sent", False):
            # One request gets exactly one response. A second attempt
            # would concatenate two bodies on the same connection.
            self.close_connection = True
            return self._response_status
        try:
            body = json.dumps(payload, ensure_ascii=False).encode(
                "utf-8", errors="strict"
            )
        except (TypeError, ValueError, UnicodeEncodeError):
            code = 500
            body = b'{"error": "response encoding failed"}'
        if code >= 400:
            # The request body may be unread or only partly read. Closing
            # is the only way to be sure leftover bytes are never parsed
            # as the next request.
            self.close_connection = True
        if getattr(self, "request_version", None) in (None, "", "HTTP/0.9"):
            # BaseHTTPRequestHandler suppresses the status line and all
            # headers while request_version is HTTP/0.9, which is its
            # value until a valid version has been parsed. A malformed
            # request line or an invalid version would otherwise get a
            # bare JSON body with no status line. Always answer with a
            # proper HTTP/1.1 response.
            self.request_version = "HTTP/1.1"
        headers = dict(extra_headers or {})
        if self.close_connection:
            headers["Connection"] = "close"
        self._response_sent = True
        self._response_status = code
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        if getattr(self, "command", None) != "HEAD":
            self.wfile.write(body)
        self.wfile.flush()
        return code

    def send_error(self, code, message=None, explain=None):
        # BaseHTTPRequestHandler otherwise emits HTML for malformed
        # requests and unknown methods, and for parse failures it may
        # leave close_connection False, which would parse the leftover
        # headers as another request and concatenate a second body.
        # _send forces Connection: close for every error, and the guard
        # in _send keeps it to exactly one response.
        self.close_connection = True
        text = (message or "request failed").strip() or "request failed"
        try:
            self._send(int(code), {"error": text[:200]})
        except OSError:
            self.close_connection = True
        # Malformed request lines, unsupported methods, and parse
        # errors reach the access log too, exactly once per request.
        self._log_once(
            int(code),
            getattr(self, "_request_started", time.monotonic()),
        )

    def _has_duplicate_header(self, name):
        return len(self.headers.get_all(name) or []) > 1

    def _reject_unexpected_body(self):
        # GET routes take no body. Refuse one outright and close, rather
        # than consuming bytes the route never asked for.
        if self.headers.get("Transfer-Encoding"):
            return self._send(
                400, {"error": "Transfer-Encoding is not supported"}
            )
        lengths = self.headers.get_all("Content-Length") or []
        if not lengths:
            return None
        raw_length = lengths[0].strip()
        if not re.fullmatch(r"[0-9]+", raw_length):
            return self._send(
                400, {"error": "Content-Length must be a non-negative integer"}
            )
        if raw_length.strip("0"):
            return self._send(
                400, {"error": "request body is not accepted on this route"}
            )
        return None

    def _read_json_body(self):
        if self._has_duplicate_header("Content-Type"):
            return None, self._send(
                400, {"error": "duplicate Content-Type header"}
            )
        lengths = self.headers.get_all("Content-Length") or []
        if len(lengths) > 1:
            return None, self._send(
                400, {"error": "duplicate Content-Length header"}
            )
        if self.headers.get("Transfer-Encoding"):
            return None, self._send(
                400, {"error": "Transfer-Encoding is not supported"}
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
        content_type = (self.headers.get("Content-Type") or "").split(";", 1)[0]
        if content_type.strip().lower() != "application/json":
            return None, self._send(
                415, {"error": "Content-Type must be application/json"}
            )
        body = self.rfile.read(length) if length else b""
        if len(body) != length:
            return None, self._send(400, {"error": "request body ended early"})
        try:
            request = json.loads(
                body.decode("utf-8", errors="strict"),
                object_pairs_hook=_object_without_duplicate_keys,
                parse_constant=_reject_json_constant,
            )
        except (UnicodeDecodeError, ValueError, RecursionError):
            return None, self._send(
                400, {"error": "body must be valid UTF-8 JSON"}
            )
        if not isinstance(request, dict):
            return None, self._send(400, {"error": "body must be a JSON object"})
        return request, None

    def _route(self):
        path = self._path()
        if self.command == "GET" and path == "/v1/version":
            rejected = self._reject_unexpected_body()
            if rejected is not None:
                return rejected
            return self._send(200, {"service": SERVICE_ID, "version": VERSION})
        if self.command == "GET" and path == "/v1/health":
            rejected = self._reject_unexpected_body()
            if rejected is not None:
                return rejected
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
            rejected = self._reject_unexpected_body()
            if rejected is not None:
                return rejected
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
        path = self._path()
        if not self.server.request_slots.acquire(blocking=False):
            try:
                status = self._send(
                    503,
                    {"error": "server busy, retry shortly"},
                    {"Retry-After": "1"},
                )
            except OSError:
                status = 503
                self.close_connection = True
            self._log(status, started)
            return
        try:
            if self._has_duplicate_header("Content-Type"):
                status = self._send(
                    400, {"error": "duplicate Content-Type header"}
                )
            elif self._has_duplicate_header("Content-Length"):
                status = self._send(
                    400, {"error": "duplicate Content-Length header"}
                )
            elif self.server.rate_limited(self.client_address[0], path):
                status = self._send(
                    429,
                    {"error": "rate limit exceeded"},
                    {"Retry-After": "60"},
                )
            else:
                result = self._route()
                status = result if isinstance(result, int) else 400
        except (ConnectionError, TimeoutError):
            self.close_connection = True
            if self._response_sent:
                # Sending a response had already begun, so the log
                # records that response status, not a 408 or 499 for a
                # response that was in fact attempted.
                status = self._response_status
            elif getattr(self, "_deadline_expired", False):
                # The body phase of a deadline miss logs 408, matching
                # the request line and header phases.
                status = 408
            else:
                status = 499
        except Exception:
            self.close_connection = True
            if self._response_sent:
                status = self._response_status
            else:
                try:
                    status = self._send(
                        500, {"error": "internal server error"}
                    )
                except OSError:
                    status = 500
        finally:
            self.server.request_slots.release()
            self._log(status, started)

    def _log_once(self, status, started):
        if getattr(self, "_logged", False):
            return
        self._logged = True
        record = {
            "method": getattr(self, "command", None) or "",
            "path": self._path(),
            "status": status,
            "duration_ms": round((time.monotonic() - started) * 1000, 3),
        }
        try:
            print(json.dumps(record), file=sys.stderr, flush=True)
        except Exception:
            pass

    def _log(self, status, started):
        self._log_once(status, started)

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
    try:
        server = FingerprintHTTPServer((HOST, PORT), Handler)
    except OSError as error:
        raise SystemExit(
            f"cannot bind {HOST}:{PORT}: {error.strerror or error}"
        ) from None
    actual_port = server.server_address[1]
    print(f"{SERVICE_ID} backend listening on {HOST}:{actual_port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
