#!/usr/bin/env python3
"""Tests for examples/backend.py. Standard library only.

Run from the repo root:
    python3 -m unittest discover -s tests -v
"""
import http.client
import importlib.util
import json
import os
import select
import socket
import subprocess
import sys
import threading
import time
import unittest
from collections import deque
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.environ["SERVICE_ID"] = "text-fingerprint-test"
spec = importlib.util.spec_from_file_location(
    "backend", ROOT / "examples" / "backend.py"
)
backend = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backend)

EXPECTED_SHA256 = (
    "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356"
)


class BackendTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler
        )
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(
            target=cls.server.serve_forever, daemon=True
        )
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def request(self, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=15)
        conn.request(method, path, body=body, headers=headers or {})
        response = conn.getresponse()
        raw = response.read()
        conn.close()
        return response.status, response.getheaders(), raw

    def json_request(self, method, path, payload=None, headers=None):
        body = None if payload is None else json.dumps(payload)
        merged = {"Content-Type": "application/json"}
        merged.update(headers or {})
        status, response_headers, raw = self.request(
            method, path, body=body, headers=merged
        )
        return status, dict(response_headers), json.loads(raw)

    def raw_request(self, request_bytes):
        with socket.create_connection(("127.0.0.1", self.port), timeout=15) as sock:
            sock.sendall(request_bytes)
            chunks = []
            while True:
                chunk = sock.recv(65536)
                if not chunk:
                    break
                chunks.append(chunk)
                data = b"".join(chunks)
                head, sep, body = data.partition(b"\r\n\r\n")
                if sep:
                    for line in head.split(b"\r\n")[1:]:
                        if line.lower().startswith(b"content-length:"):
                            if len(body) >= int(line.split(b":", 1)[1]):
                                return data
            return b"".join(chunks)

    def raw_until_close(self, request_bytes, port=None):
        # Read until the server closes. A reset also counts as closed, but
        # a timeout does not: it means the connection was left open.
        data = b""
        closed = False
        with socket.create_connection(
            ("127.0.0.1", port or self.port), timeout=15
        ) as sock:
            sock.sendall(request_bytes)
            sock.settimeout(15)
            try:
                while True:
                    chunk = sock.recv(65536)
                    if not chunk:
                        closed = True
                        break
                    data += chunk
            except ConnectionResetError:
                closed = True
        return data, closed

    def assert_single_json_response(self, data, closed, status):
        self.assertTrue(closed, data)
        head, sep, body = data.partition(b"\r\n\r\n")
        self.assertTrue(sep, data)
        lines = head.split(b"\r\n")
        self.assertTrue(
            lines[0].startswith(b"HTTP/1.1 " + str(status).encode() + b" "),
            data,
        )
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(b":")
            headers[name.strip().lower()] = value.strip()
        self.assertEqual(headers.get(b"connection"), b"close", data)
        self.assertEqual(int(headers[b"content-length"]), len(body), data)
        payload = json.loads(body)
        self.assertIsInstance(payload, dict, data)
        return payload

    def test_server_bind_never_reverse_resolves_the_bind_host(self):
        # Regression test for the macOS CI failure: HTTPServer.server_bind
        # calls socket.getfqdn on the bind host, and that reverse lookup
        # can block past a readiness timeout on macOS. Startup must not
        # resolve anything.
        original = socket.getfqdn

        def forbidden(host=""):
            raise AssertionError(f"getfqdn called during bind for {host!r}")

        socket.getfqdn = forbidden
        try:
            server = backend.FingerprintHTTPServer(
                ("127.0.0.1", 0), backend.Handler
            )
        finally:
            socket.getfqdn = original
        try:
            self.assertEqual(server.server_name, "127.0.0.1")
            self.assertEqual(server.server_port, server.server_address[1])
            self.assertGreater(server.server_port, 0)
        finally:
            server.server_close()

    def test_identity_probe_pins_service_id(self):
        status, _, payload = self.json_request("GET", "/v1/version")
        self.assertEqual(status, 200)
        self.assertEqual(payload["service"], "text-fingerprint-test")
        self.assertEqual(payload["version"], backend.VERSION)

    def test_health_proves_fingerprint_path(self):
        status, _, payload = self.json_request("GET", "/v1/health")
        self.assertEqual(status, 200)
        self.assertEqual(payload["status"], "ok")
        self.assertEqual(payload["service"], "text-fingerprint-test")
        self.assertEqual(payload["self_test"], "passed")

    def test_fingerprint_exact_fields(self):
        status, headers, payload = self.json_request(
            "POST", "/v1/fingerprint", {"text": "Pocket Network"}
        )
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "application/json")
        self.assertEqual(
            payload,
            {
                "sha256": EXPECTED_SHA256,
                "bytes": 14,
                "characters": 14,
                "words": 2,
                "lines": 1,
            },
        )

    def test_empty_and_unicode_text(self):
        status, _, payload = self.json_request(
            "POST", "/v1/fingerprint", {"text": ""}
        )
        self.assertEqual(status, 200)
        self.assertEqual(payload["lines"], 0)
        status, _, payload = self.json_request(
            "POST", "/v1/fingerprint", {"text": "héllo\nworld"}
        )
        self.assertEqual(status, 200)
        self.assertEqual(payload["characters"], 11)
        self.assertEqual(payload["bytes"], 12)
        self.assertEqual(payload["lines"], 2)

    def test_bad_input_is_json_400(self):
        for payload in ({"text": 42}, {}, ["text"], "text"):
            status, _, body = self.json_request(
                "POST", "/v1/fingerprint", payload
            )
            self.assertEqual(status, 400, payload)
            self.assertIn("error", body)

    def test_malformed_json_and_surrogate_are_json_400(self):
        for raw in (b"{not json", b'{"text": "\\ud800"}', b'{"text": "\xff"}'):
            status, _, body = self.request(
                "POST",
                "/v1/fingerprint",
                body=raw,
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(status, 400, raw)
            self.assertIn("error", json.loads(body))

    def test_duplicate_json_keys_and_nonstandard_constants_refused(self):
        # Duplicate keys at any level and the non-standard constants
        # NaN, Infinity, and -Infinity are refused, even in an extra
        # property the backend would otherwise ignore and even when
        # the last duplicate value would have been a valid text.
        cases = (
            b'{"text": "first", "text": "second"}',
            b'{"text": "second", "text": "first"}',
            b'{"text": "x", "extra": {"a": 1, "a": 2}}',
            b'{"text": "x", "extra": [{"a": 1, "a": 2}]}',
            b'{"text": "x", "extra": NaN}',
            b'{"text": "x", "extra": Infinity}',
            b'{"text": "x", "extra": -Infinity}',
            b'{"text": NaN}',
            b'{"text": Infinity}',
            b'{"text": -Infinity}',
        )
        for raw in cases:
            with self.subTest(raw=raw):
                status, _, body = self.request(
                    "POST",
                    "/v1/fingerprint",
                    body=raw,
                    headers={"Content-Type": "application/json"},
                )
                self.assertEqual(status, 400, raw)
                self.assertIn("error", json.loads(body))

    def test_deeply_nested_json_is_json_400(self):
        raw = b'{"text": ' + b"[" * 5000 + b"]" * 5000 + b"}"
        status, _, body = self.request(
            "POST",
            "/v1/fingerprint",
            body=raw,
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 400)
        self.assertIn("error", json.loads(body))

    def test_content_type_required(self):
        status, _, body = self.request(
            "POST",
            "/v1/fingerprint",
            body=b'{"text": "x"}',
            headers={"Content-Type": "text/plain"},
        )
        self.assertEqual(status, 415)
        self.assertIn("error", json.loads(body))

    def test_declared_oversize_body_refused_before_read(self):
        response = self.raw_request(
            b"POST /v1/fingerprint HTTP/1.1\r\n"
            b"Host: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: 1000001\r\n"
            b"Connection: close\r\n\r\n"
        )
        self.assertIn(b" 413 ", response)
        self.assertIn(b'"max_bytes": 1000000', response)

    def test_negative_and_invalid_content_length_refused(self):
        for value in (b"-1", b"abc", b"1.5", b"+12"):
            response = self.raw_request(
                b"POST /v1/fingerprint HTTP/1.1\r\n"
                b"Host: 127.0.0.1\r\n"
                b"Content-Type: application/json\r\n"
                b"Content-Length: " + value + b"\r\n"
                b"Connection: close\r\n\r\n"
            )
            self.assertIn(b" 400 ", response, value)
            self.assertIn(b'"error"', response)

    def test_duplicate_content_length_refused(self):
        response = self.raw_request(
            b"POST /v1/fingerprint HTTP/1.1\r\n"
            b"Host: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: 2\r\n"
            b"Content-Length: 2\r\n"
            b"Connection: close\r\n\r\n{}"
        )
        self.assertIn(b" 400 ", response)
        self.assertIn(b"duplicate Content-Length", response)

    def test_every_method_and_error_is_json(self):
        for method in ("PUT", "PATCH", "DELETE", "OPTIONS", "TRACE"):
            status, _, body = self.request(method, "/v1/fingerprint")
            self.assertEqual(status, 405, method)
            self.assertIn("error", json.loads(body))
        status, _, body = self.request("GET", "/nope")
        self.assertEqual(status, 404)
        self.assertIn("error", json.loads(body))
        response = self.raw_request(
            b"BREW /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Connection: close\r\n\r\n"
        )
        self.assertIn(b" 501 ", response)
        self.assertIn(b'"error"', response)
        self.assertNotIn(b"<html", response.lower())

    def test_head_has_headers_and_no_body(self):
        status, headers, body = self.request("HEAD", "/v1/health")
        self.assertEqual(status, 405)
        self.assertEqual(body, b"")
        self.assertGreater(int(dict(headers)["Content-Length"]), 0)

    def test_response_headers_match_openapi_declaration(self):
        # Server and Date ride on every handler response. Connection
        # is absent on a kept-alive success and close on every error.
        status, headers, _ = self.request("GET", "/v1/health")
        self.assertEqual(status, 200)
        header_map = dict(headers)
        self.assertEqual(header_map["Server"].strip(), "TextFingerprint")
        self.assertIn("Date", header_map)
        self.assertNotIn("Connection", header_map)
        status, headers, _ = self.request("GET", "/nope")
        self.assertEqual(status, 404)
        header_map = dict(headers)
        self.assertEqual(header_map["Server"].strip(), "TextFingerprint")
        self.assertIn("Date", header_map)
        self.assertEqual(header_map["Connection"], "close")

    def test_malformed_request_line_single_json_error_then_close(self):
        pipelined = (
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Connection: close\r\n\r\n"
        )
        for first in (
            b"GARBAGE\r\nHost: 127.0.0.1\r\n\r\n",
            b"FOO BAR BAZ HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            b"GET /v1/health XYZ\r\nHost: 127.0.0.1\r\n\r\n",
            b"GET /v1/health HTTP/abc\r\nHost: 127.0.0.1\r\n\r\n",
        ):
            data, closed = self.raw_until_close(first + pipelined)
            payload = self.assert_single_json_response(data, closed, 400)
            self.assertIn("error", payload)

    def test_invalid_http_version_single_json_error_then_close(self):
        data, closed = self.raw_until_close(
            b"GET /v1/health HTTP/9.9\r\nHost: 127.0.0.1\r\n\r\n"
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Connection: close\r\n\r\n"
        )
        payload = self.assert_single_json_response(data, closed, 505)
        self.assertIn("error", payload)

    def test_unknown_method_with_body_single_json_error_then_close(self):
        data, closed = self.raw_until_close(
            b"BREW /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Length: 2\r\n\r\n{}"
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        self.assert_single_json_response(data, closed, 501)

    def test_oversize_body_and_pipeline_do_not_desync(self):
        data, closed = self.raw_until_close(
            b"POST /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: 1000001\r\n\r\n"
            b'{"text": "x"}'
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        )
        payload = self.assert_single_json_response(data, closed, 413)
        self.assertEqual(payload["max_bytes"], 1000000)

    def test_early_errors_with_body_and_pipeline_do_not_desync(self):
        pipelined = b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        cases = [
            (
                400,
                b"POST /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                b"Content-Type: application/json\r\n"
                b"Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}",
            ),
            (
                415,
                b"POST /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                b"Content-Type: text/plain\r\n"
                b"Content-Length: 2\r\n\r\n{}",
            ),
            (
                404,
                b"POST /nope HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                b"Content-Type: application/json\r\n"
                b"Content-Length: 2\r\n\r\n{}",
            ),
            (
                405,
                b"PUT /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                b"Content-Length: 2\r\n\r\n{}",
            ),
        ]
        for status, first in cases:
            data, closed = self.raw_until_close(first + pipelined)
            self.assert_single_json_response(data, closed, status)

    def test_get_with_body_refused_and_pipeline_does_not_desync(self):
        pipelined = b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        for first in (
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Length: 2\r\n\r\n{}",
            b"GET /v1/version HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Transfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n",
            b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Length: 999999999999\r\n\r\n{}",
        ):
            data, closed = self.raw_until_close(first + pipelined)
            payload = self.assert_single_json_response(data, closed, 400)
            self.assertIn("error", payload)

    def test_duplicate_content_type_refused(self):
        pipelined = b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        for first in (
            b"POST /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: 2\r\n\r\n{}",
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Type: text/plain\r\n\r\n",
        ):
            data, closed = self.raw_until_close(first + pipelined)
            payload = self.assert_single_json_response(data, closed, 400)
            self.assertIn("duplicate Content-Type", payload["error"])

    def test_successful_pipelined_requests_still_work(self):
        data, closed = self.raw_until_close(
            b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
            b"GET /v1/version HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Connection: close\r\n\r\n"
        )
        self.assertTrue(closed, data)
        self.assertEqual(data.count(b"HTTP/1.1 200 "), 2, data)
        self.assertIn(b'"self_test": "passed"', data)
        self.assertIn(b'"service": "text-fingerprint-test"', data)

    def test_expect_100_continue_gets_no_interim_response(self):
        body = b'{"text": "Pocket Network"}'
        data, closed = self.raw_until_close(
            b"POST /v1/fingerprint HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            b"Content-Type: application/json\r\n"
            b"Expect: 100-continue\r\n"
            b"Content-Length: " + str(len(body)).encode() + b"\r\n"
            b"Connection: close\r\n\r\n" + body
        )
        self.assertTrue(closed, data)
        self.assertTrue(data.startswith(b"HTTP/1.1 200 "), data)
        self.assertNotIn(b"100 Continue", data)
        self.assertIn(EXPECTED_SHA256.encode(), data)

    def test_root_endpoint(self):
        status, _, payload = self.json_request("GET", "/")
        self.assertEqual(status, 200)
        self.assertEqual(payload["service"], "text-fingerprint-test")
        self.assertIn("POST /v1/fingerprint", payload["endpoints"])

    def test_invalid_config_exits_cleanly(self):
        bad_values = [
            ("SOCKET_TIMEOUT_SECONDS", "nan"),
            ("SOCKET_TIMEOUT_SECONDS", "inf"),
            ("SOCKET_TIMEOUT_SECONDS", "-inf"),
            ("SOCKET_TIMEOUT_SECONDS", "0"),
            ("SOCKET_TIMEOUT_SECONDS", "3601"),
            ("SOCKET_TIMEOUT_SECONDS", "abc"),
            ("MAX_BODY_BYTES", "-1"),
            ("MAX_BODY_BYTES", "100000001"),
            ("MAX_BODY_BYTES", "1.5"),
            ("MAX_BODY_BYTES", "abc"),
            ("MAX_CONCURRENT_REQUESTS", "0"),
            ("MAX_CONCURRENT_REQUESTS", "10001"),
            ("MAX_CONCURRENT_REQUESTS", "xyz"),
            ("MAX_CONNECTIONS", "0"),
            ("MAX_CONNECTIONS", "xyz"),
            ("RATE_LIMIT_PER_MINUTE", "-1"),
            ("RATE_LIMIT_PER_MINUTE", "xyz"),
            ("PORT", "-1"),
            ("PORT", "65536"),
            ("PORT", "abc"),
        ]
        config_names = {name for name, _ in bad_values}
        for name, value in bad_values:
            env = {
                key: val
                for key, val in os.environ.items()
                if key not in config_names
            }
            env["SERVICE_ID"] = "text-fingerprint-test"
            env[name] = value
            result = subprocess.run(
                [sys.executable, str(ROOT / "examples" / "backend.py")],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
            self.assertNotEqual(result.returncode, 0, (name, value))
            self.assertIn(name, result.stderr, (name, value, result.stderr))
            self.assertNotIn("Traceback", result.stderr, (name, value))

    def test_connection_slots_refuse_without_a_thread(self):
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, max_connections=1
        )
        try:
            self.assertTrue(server.connection_slots.acquire(blocking=False))
            threads_before = threading.active_count()
            client, accepted = socket.socketpair()
            try:
                client.sendall(
                    b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                )
                server.process_request(accepted, ("127.0.0.1", 12345))
                data = b""
                client.settimeout(15)
                try:
                    while True:
                        chunk = client.recv(65536)
                        if not chunk:
                            break
                        data += chunk
                except ConnectionResetError:
                    pass
            finally:
                client.close()
                server.connection_slots.release()
            self.assert_single_json_response(data, True, 503)
            # The connection-limit response carries no Server or Date
            # header, unlike every response the handler itself sends.
            head = data.split(b"\r\n\r\n", 1)[0].lower()
            self.assertNotIn(b"\r\nserver:", head, data)
            self.assertNotIn(b"\r\ndate:", head, data)
            # Poll bounded instead of demanding exact equality at one
            # instant: handler threads from earlier tests may still be
            # finishing, which is not a thread spawned by the refusal.
            deadline = time.monotonic() + 15
            while threading.active_count() > threads_before:
                self.assertLess(
                    time.monotonic(),
                    deadline,
                    "thread count stayed above its pre-refusal value "
                    "for 15 seconds; the refusal may have spawned a "
                    "thread",
                )
                time.sleep(0.01)
            self.assertLessEqual(threading.active_count(), threads_before)
        finally:
            server.server_close()

    def test_connection_limit_with_slow_client_then_release(self):
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, max_connections=1
        )
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        slow = socket.create_connection(("127.0.0.1", port), timeout=15)
        try:
            # Partial headers: the handler thread blocks reading the rest,
            # holding the only connection slot.
            slow.sendall(b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n")
            deadline = time.monotonic() + 15
            while server.connection_slots._value != 0:
                self.assertLess(
                    time.monotonic(),
                    deadline,
                    "slow client never took the only connection slot "
                    "within 15 seconds",
                )
                time.sleep(0.01)
            data, closed = self.raw_until_close(
                b"GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
                port=port,
            )
            self.assert_single_json_response(data, closed, 503)
            slow.close()
            # The slot is released when the slow handler finishes, and the
            # next client is served normally.
            deadline = time.monotonic() + 15
            while True:
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
                conn.request("GET", "/v1/health")
                response = conn.getresponse()
                response.read()
                conn.close()
                if response.status == 200:
                    break
                self.assertLess(
                    time.monotonic(),
                    deadline,
                    "connection slot was not released and reused "
                    "within 15 seconds after the slow client closed",
                )
                time.sleep(0.05)
        finally:
            slow.close()
            server.shutdown()
            server.server_close()

    def test_rate_limit_identities_expire(self):
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, rate_limit=5
        )
        try:
            old = time.monotonic() - 3600
            for index in range(200):
                server.rate_windows[f"client-{index}"] = deque([old])
            self.assertFalse(
                server.rate_limited("fresh-client", "/v1/fingerprint")
            )
            self.assertEqual(list(server.rate_windows), ["fresh-client"])
        finally:
            server.server_close()

    def test_rate_limit_identities_are_capped(self):
        original = backend.MAX_RATE_IDENTITIES
        backend.MAX_RATE_IDENTITIES = 3
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, rate_limit=100
        )
        try:
            for index in range(10):
                self.assertFalse(
                    server.rate_limited(f"client-{index}", "/v1/fingerprint")
                )
                self.assertLessEqual(len(server.rate_windows), 3)
            self.assertIn("client-9", server.rate_windows)
            self.assertNotIn("client-0", server.rate_windows)
        finally:
            server.server_close()
            backend.MAX_RATE_IDENTITIES = original

    def test_rate_limit_when_enabled_and_probes_exempt(self):
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, rate_limit=2
        )
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            def call(method, path, payload=None):
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
                body = None if payload is None else json.dumps(payload)
                conn.request(
                    method,
                    path,
                    body=body,
                    headers={"Content-Type": "application/json"},
                )
                response = conn.getresponse()
                response.read()
                conn.close()
                return response.status

            statuses = [
                call("POST", "/v1/fingerprint", {"text": "x"})
                for _ in range(3)
            ]
            self.assertEqual(statuses, [200, 200, 429])
            # Probes stay available even with the budget spent, because
            # behind RelayMiner every relay shares one client address.
            for _ in range(5):
                self.assertEqual(call("GET", "/v1/health"), 200)
                self.assertEqual(call("GET", "/v1/version"), 200)
        finally:
            server.shutdown()
            server.server_close()

    def test_openapi_matches_backend(self):
        spec = json.loads(
            (ROOT / "examples" / "openapi.json").read_text(encoding="utf-8")
        )
        self.assertEqual(spec["info"]["version"], backend.VERSION)
        paths = spec["paths"]
        correct = {
            "/": "get",
            "/v1/version": "get",
            "/v1/health": "get",
            "/v1/fingerprint": "post",
        }
        for path, method in correct.items():
            self.assertEqual(set(paths[path]), {method}, path)
            for name, operation in paths[path].items():
                responses = operation["responses"]
                # No operation on a known path can return 404, and every
                # operation declares the parser-level default response.
                self.assertNotIn("404", responses, (path, name))
                self.assertIn("default", responses, (path, name))
                default_description = responses["default"]["description"]
                for code in ("400", "405", "414", "431", "501", "505"):
                    self.assertIn(code, default_description, (path, name))
                for code, response in responses.items():
                    headers = response.get("headers", {})
                    self.assertIn("Cache-Control", headers, (path, name))
                    self.assertIn(
                        "X-Content-Type-Options", headers, (path, name)
                    )
                    # Server, Date, and Connection are declared where
                    # sent, with their conditions stated.
                    for header in ("Server", "Date", "Connection"):
                        self.assertIn(
                            header, headers, (path, name, code)
                        )
                    self.assertEqual(
                        headers["Server"]["schema"]["enum"],
                        ["TextFingerprint"],
                        (path, name, code),
                    )
                    self.assertEqual(
                        headers["Connection"]["schema"]["enum"],
                        ["close"],
                        (path, name, code),
                    )
                    if code == "200":
                        self.assertIn(
                            "absent when the connection is kept alive",
                            headers["Connection"]["description"],
                            (path, name, code),
                        )
                    if code == "503":
                        self.assertIn(
                            "accepted-connection-limit form",
                            headers["Server"]["description"],
                            (path, name, code),
                        )
                        self.assertIn(
                            "accepted-connection-limit form",
                            headers["Date"]["description"],
                            (path, name, code),
                        )
                self.assertIn(
                    "Allow", responses["default"]["headers"], (path, name)
                )
            self.assertIn("200", paths[path][method]["responses"], path)
            self.assertNotIn("405", paths[path][method]["responses"], path)
        fingerprint_responses = paths["/v1/fingerprint"]["post"]["responses"]
        for status in ("200", "400", "413", "415", "429", "500", "503"):
            self.assertIn(status, fingerprint_responses)
        self.assertIn(
            "Retry-After", fingerprint_responses["429"]["headers"]
        )
        self.assertIn(
            "Retry-After", fingerprint_responses["503"]["headers"]
        )
        for probe in ("/v1/health", "/v1/version"):
            for operation in paths[probe].values():
                self.assertNotIn("429", operation["responses"], probe)
        health_503 = paths["/v1/health"]["get"]["responses"]["503"]
        schemas = health_503["content"]["application/json"]["schema"]["oneOf"]
        self.assertIn(
            {"$ref": "#/components/schemas/HealthError"}, schemas
        )
        self.assertIn({"$ref": "#/components/schemas/Error"}, schemas)
        self.assertIn("Retry-After", health_503["headers"])
        self.assertIn("self-test", health_503["description"])
        health_error = spec["components"]["schemas"]["HealthError"]
        self.assertEqual(
            health_error["properties"]["status"]["enum"], ["error"]
        )
        self.assertEqual(
            health_error["properties"]["self_test"]["enum"], ["failed"]
        )
        error_properties = spec["components"]["schemas"]["Error"]["properties"]
        self.assertIn("max_bytes", error_properties)
        self.assertIn("path", error_properties)
        fingerprint_post = paths["/v1/fingerprint"]["post"]
        self.assertIn(
            "requestBody",
            fingerprint_post,
            "POST /v1/fingerprint must declare its request body",
        )
        request_body = fingerprint_post["requestBody"]
        self.assertIs(request_body.get("required"), True)
        request_schema = request_body["content"]["application/json"][
            "schema"
        ]
        self.assertEqual(
            request_schema,
            {"$ref": "#/components/schemas/FingerprintRequest"},
        )
        bad_request = fingerprint_responses["400"]["description"]
        self.assertNotIn("route that takes none", bad_request)
        self.assertIn("missing a text string", bad_request)
        schemas = spec["components"]["schemas"]
        for response_schema in (
            "Error",
            "Fingerprint",
            "Health",
            "HealthError",
            "Root",
            "Version",
        ):
            self.assertIs(
                schemas[response_schema].get("additionalProperties"),
                False,
                response_schema,
            )
        # The backend ignores extra request properties, so the request
        # schema must not claim additionalProperties false.
        self.assertIsNot(
            schemas["FingerprintRequest"].get("additionalProperties"),
            False,
        )
        self.assertEqual(
            schemas["FingerprintRequest"]["required"], ["text"]
        )
        # Exact where the backend is exact: fixed version, service ID
        # pattern, and the root endpoint list. Deployment-specific
        # values stay in the safe direction, and the spec says so.
        for name in ("Health", "HealthError", "Root", "Version"):
            properties = schemas[name]["properties"]
            self.assertEqual(
                properties["version"]["enum"], [backend.VERSION], name
            )
            self.assertEqual(
                properties["service"]["pattern"],
                r"^[A-Za-z0-9_-]{1,42}$",
                name,
            )
        endpoints = schemas["Root"]["properties"]["endpoints"]
        self.assertEqual(
            [item["const"] for item in endpoints["prefixItems"]],
            [
                "GET /v1/version",
                "GET /v1/health",
                "POST /v1/fingerprint",
            ],
        )
        self.assertIs(endpoints["items"], False)
        self.assertEqual(endpoints["minItems"], 3)
        self.assertEqual(endpoints["maxItems"], 3)
        self.assertEqual(
            schemas["Error"]["properties"]["max_bytes"]["maximum"],
            100000000,
        )
        self.assertIn(
            "Exactness scope:", spec["info"]["description"]
        )
        self.assertIn(
            "response object shapes and the status codes are exact",
            spec["info"]["description"],
        )
        self.assertIn(
            "version-addressed URL", spec["info"]["description"]
        )
        # Request-form leniency is documented, not claimed refused,
        # and 408 and 499 are log statuses only.
        for phrase in (
            "query string is ignored",
            "absolute-form target is routed by its path",
            "charset, are ignored",
            "Expect header is ignored",
            "no 100 response is ever sent",
            "HTTP/1.0 and HTTP/1.1 requests are accepted",
            "HTTP/2.0 and above are refused with 505",
            "408 and 499 are access-log statuses only",
        ):
            self.assertIn(phrase, spec["info"]["description"], phrase)
        self.assertIn("duplicate JSON keys at any level", bad_request)
        self.assertIn("NaN, Infinity, or -Infinity", bad_request)

    def test_reject_drain_is_capped_with_continuous_sender(self):
        server = backend.FingerprintHTTPServer(
            ("127.0.0.1", 0), backend.Handler, max_connections=1
        )
        try:
            self.assertTrue(server.connection_slots.acquire(blocking=False))
            client, accepted = socket.socketpair()
            stop = threading.Event()

            def flood():
                chunk = b"x" * 65536
                while not stop.is_set():
                    try:
                        client.sendall(chunk)
                    except OSError:
                        return

            sender = threading.Thread(target=flood, daemon=True)
            sender.start()
            try:
                started = time.monotonic()
                server.process_request(accepted, ("127.0.0.1", 12345))
                elapsed = time.monotonic() - started
            finally:
                stop.set()
                client.close()
                server.connection_slots.release()
            # The accept path must return promptly however much the
            # rejected client keeps sending. The bound is generous
            # for a loaded CI host and still far below any hang.
            self.assertLess(
                elapsed,
                10,
                f"reject drain took {elapsed:.2f} seconds against a "
                "continuous sender; the cap is not bounding it",
            )
        finally:
            server.server_close()

    def test_slow_trickle_hits_overall_request_deadline(self):
        original = backend.REQUEST_DEADLINE
        backend.REQUEST_DEADLINE = 1.5
        try:
            with socket.create_connection(
                ("127.0.0.1", self.port), timeout=15
            ) as sock:
                sock.sendall(b"GET /v1/health HTTP/1.1\r\nHost: x\r\n")
                started = time.monotonic()
                closed = False
                sock.settimeout(15)
                try:
                    while time.monotonic() - started < 10:
                        # One byte well inside every per-read timeout.
                        # Only the overall deadline can end this.
                        try:
                            sock.sendall(b"X")
                        except OSError:
                            closed = True
                            break
                        sock.settimeout(0.15)
                        try:
                            data = sock.recv(65536)
                            if not data:
                                closed = True
                                break
                        except socket.timeout:
                            continue
                        except ConnectionResetError:
                            closed = True
                            break
                finally:
                    elapsed = time.monotonic() - started
                self.assertTrue(
                    closed,
                    "slow-trickle connection was still open after "
                    f"{elapsed:.2f} seconds; the overall request "
                    "deadline did not end it",
                )
                self.assertLess(
                    elapsed,
                    8,
                    f"slow-trickle connection took {elapsed:.2f} "
                    "seconds to close against a 1.5 second deadline",
                )
        finally:
            backend.REQUEST_DEADLINE = original

    def deadline_probe(self, payload):
        # One fresh backend subprocess with a short overall deadline
        # and a long per-read timeout, so only the deadline can end
        # the partial request. Returns the bytes the client received
        # and the parsed access-log records.
        env = dict(os.environ)
        env.update(
            {
                "SERVICE_ID": "text-fingerprint-test",
                "HOST": "127.0.0.1",
                "PORT": "0",
                "REQUEST_DEADLINE_SECONDS": "0.6",
                "SOCKET_TIMEOUT_SECONDS": "10",
            }
        )
        process = subprocess.Popen(
            [sys.executable, str(ROOT / "examples" / "backend.py")],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        received = b""
        try:
            ready, _, _ = select.select([process.stdout], [], [], 15)
            self.assertTrue(
                ready,
                "backend subprocess printed no listening line "
                "within 15 seconds",
            )
            port = int(process.stdout.readline().rsplit(":", 1)[1])
            with socket.create_connection(
                ("127.0.0.1", port), timeout=15
            ) as sock:
                sock.sendall(payload)
                sock.settimeout(15)
                try:
                    while True:
                        chunk = sock.recv(65536)
                        if not chunk:
                            break
                        received += chunk
                except ConnectionResetError:
                    pass
        finally:
            process.terminate()
            _, stderr = process.communicate(timeout=30)
        records = []
        for raw_line in stderr.splitlines():
            try:
                records.append(json.loads(raw_line))
            except ValueError:
                continue
        return received, records

    def test_deadline_miss_logs_one_408_in_each_phase(self):
        # A partial request line, partial headers, and a partial body
        # each miss the overall deadline, get no response, and log
        # exactly one 408 record.
        cases = (
            ("partial request line", b"GET /v1/heal", "", ""),
            (
                "partial headers",
                b"GET /v1/health HTTP/1.1\r\nHost: x\r\n",
                "GET",
                "/v1/health",
            ),
            (
                "partial body",
                b"POST /v1/fingerprint HTTP/1.1\r\nHost: x\r\n"
                b"Content-Type: application/json\r\n"
                b"Content-Length: 20\r\n\r\n"
                b'{"text": "x"',
                "POST",
                "/v1/fingerprint",
            ),
        )
        for name, payload, method, path in cases:
            with self.subTest(phase=name):
                received, records = self.deadline_probe(payload)
                self.assertEqual(received, b"", name)
                self.assertEqual(
                    [record.get("status") for record in records],
                    [408],
                    (name, records),
                )
                self.assertEqual(records[0].get("method"), method, name)
                self.assertEqual(records[0].get("path"), path, name)

    def test_access_log_covers_parse_errors_and_connection_limit(self):
        env = dict(os.environ)
        env.update(
            {
                "SERVICE_ID": "text-fingerprint-test",
                "HOST": "127.0.0.1",
                "PORT": "0",
                "MAX_CONNECTIONS": "1",
            }
        )
        process = subprocess.Popen(
            [sys.executable, str(ROOT / "examples" / "backend.py")],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        stderr_chunks = []
        try:
            # Bounded waits throughout: a loaded CI host gets room,
            # and every timeout names the step that stalled.
            ready, _, _ = select.select([process.stdout], [], [], 15)
            self.assertTrue(
                ready,
                "backend subprocess printed no listening line "
                "within 15 seconds",
            )
            line = process.stdout.readline()
            port = int(line.rsplit(":", 1)[1])
            # Hold the only connection slot with partial headers, then
            # poll until a second connection gets the logged 503
            # refusal. Polling replaces a fixed sleep: under load the
            # slow handler may take longer to take the slot.
            slow = socket.create_connection(("127.0.0.1", port), timeout=15)
            try:
                slow.sendall(b"GET /v1/health HTTP/1.1\r\nHost: x\r\n")
                deadline = time.monotonic() + 15
                while True:
                    data, closed = self.raw_until_close(
                        b"GET /v1/health HTTP/1.1\r\nHost: x\r\n\r\n",
                        port=port,
                    )
                    if b" 503 " in data.split(b"\r\n", 1)[0]:
                        break
                    self.assertLess(
                        time.monotonic(),
                        deadline,
                        "second connection never got the 503 "
                        "connection-limit refusal within 15 seconds",
                    )
                    time.sleep(0.05)
                self.assert_single_json_response(data, closed, 503)
            finally:
                slow.close()
            # Wait for the slot to free before the parse-error probes,
            # again by polling rather than sleeping a fixed interval.
            deadline = time.monotonic() + 15
            while True:
                conn = http.client.HTTPConnection(
                    "127.0.0.1", port, timeout=15
                )
                conn.request("GET", "/v1/health")
                response = conn.getresponse()
                response.read()
                conn.close()
                if response.status == 200:
                    break
                self.assertLess(
                    time.monotonic(),
                    deadline,
                    "backend never served health again within 15 "
                    "seconds after the slow client closed",
                )
                time.sleep(0.05)
            # Malformed request line and unknown method, each logged.
            # Poll each probe: the health response above can return a
            # moment before its connection slot is released, and a
            # probe in that gap correctly gets a 503 instead.
            for probe, expected_status in (
                (b"GARBAGE\r\n\r\n", 400),
                (b"FOO / HTTP/1.1\r\nHost: x\r\n\r\n", 501),
            ):
                deadline = time.monotonic() + 15
                while True:
                    data, closed = self.raw_until_close(probe, port=port)
                    status_line = data.split(b"\r\n", 1)[0]
                    if (
                        b" " + str(expected_status).encode() + b" "
                        in status_line
                    ):
                        break
                    self.assertLess(
                        time.monotonic(),
                        deadline,
                        f"probe never got HTTP {expected_status} "
                        f"within 15 seconds; last status line was "
                        f"{status_line!r}",
                    )
                    time.sleep(0.05)
                self.assert_single_json_response(
                    data, closed, expected_status
                )
            # Poll stderr until all three log records have arrived,
            # bounded, instead of sleeping and hoping they flushed.
            deadline = time.monotonic() + 15
            buffer = b""
            seen_statuses = set()
            while not {503, 400, 501}.issubset(seen_statuses):
                remaining = deadline - time.monotonic()
                self.assertGreater(
                    remaining,
                    0,
                    "access log records for 503, 400, and 501 did "
                    f"not all arrive within 15 seconds; saw "
                    f"{sorted(seen_statuses)}",
                )
                ready, _, _ = select.select(
                    [process.stderr], [], [], min(1.0, remaining)
                )
                if not ready:
                    continue
                chunk = os.read(process.stderr.fileno(), 65536)
                if not chunk:
                    break
                stderr_chunks.append(chunk)
                buffer += chunk
                while b"\n" in buffer:
                    raw_line, buffer = buffer.split(b"\n", 1)
                    try:
                        record = json.loads(raw_line)
                    except ValueError:
                        continue
                    if isinstance(record.get("status"), int):
                        seen_statuses.add(record["status"])
        finally:
            process.terminate()
            _, stderr_rest = process.communicate(timeout=30)
        stderr = b"".join(stderr_chunks).decode(
            "utf-8", errors="replace"
        ) + stderr_rest
        records = []
        for raw_line in stderr.splitlines():
            try:
                records.append(json.loads(raw_line))
            except ValueError:
                continue
        statuses = [record.get("status") for record in records]
        self.assertIn(503, statuses, stderr)
        self.assertIn(400, statuses, stderr)
        self.assertIn(501, statuses, stderr)
        self.assertTrue(
            any(
                record.get("event") == "connection_limit"
                for record in records
            ),
            stderr,
        )


if __name__ == "__main__":
    unittest.main()
