#!/usr/bin/env python3
"""Tests for examples/backend.py. Standard library only.

Run from the repo root:
    python3 -m unittest discover -s tests -v
"""
import http.client
import importlib.util
import json
import os
import socket
import threading
import unittest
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
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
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
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as sock:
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

    def test_rate_limit_when_enabled(self):
        original = backend.RATE_LIMIT
        backend.RATE_LIMIT = 2
        try:
            server = backend.FingerprintHTTPServer(
                ("127.0.0.1", 0), backend.Handler
            )
            # The server reads the module-level limit at request time through
            # rate_limited, so temporarily patch the method limit check.
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                statuses = []
                for _ in range(3):
                    conn = http.client.HTTPConnection(
                        "127.0.0.1", port, timeout=5
                    )
                    conn.request("GET", "/v1/health")
                    response = conn.getresponse()
                    response.read()
                    statuses.append(response.status)
                    conn.close()
                self.assertEqual(statuses, [200, 200, 429])
            finally:
                server.shutdown()
                server.server_close()
        finally:
            backend.RATE_LIMIT = original


if __name__ == "__main__":
    unittest.main()
