#!/usr/bin/env python3
"""Text Fingerprint backend: deterministic SHA-256 fingerprints for text.

Standard library only. Run it, then call it:

    python3 examples/backend.py            # listens on port 8080
    curl localhost:8080/v1/health
    curl -X POST localhost:8080/v1/fingerprint \
      -H 'Content-Type: application/json' \
      -d '{"text": "Pocket Network"}'

The fingerprint is plain SHA-256 over the UTF-8 bytes of the text, so any
caller can verify an answer independently, for example with sha256sum.
Set PORT to listen on a different port.
"""
import hashlib
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 1_000_000  # bytes; refuse anything larger


def fingerprint(text):
    raw = text.encode("utf-8")
    return {
        "sha256": hashlib.sha256(raw).hexdigest(),
        "bytes": len(raw),
        "characters": len(text),
        "words": len(text.split()),
        "lines": text.count("\n") + 1 if text else 0,
    }


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/v1/health":
            self._send(200, {"status": "ok", "service": "text-fingerprint-v1"})
        elif self.path == "/":
            self._send(200, {
                "service": "text-fingerprint-v1",
                "endpoints": ["GET /v1/health", "POST /v1/fingerprint"],
            })
        else:
            self._send(404, {"error": "not found", "path": self.path})

    def do_POST(self):
        if self.path != "/v1/fingerprint":
            self._send(404, {"error": "not found", "path": self.path})
            return
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY:
            self._send(413, {"error": "body too large", "max_bytes": MAX_BODY})
            return
        try:
            request = json.loads(self.rfile.read(length) or b"{}")
            text = request["text"]
            if not isinstance(text, str):
                raise TypeError("text must be a string")
        except (ValueError, KeyError, TypeError) as exc:
            self._send(400, {"error": f"expected JSON with a text string: {exc}"})
            return
        self._send(200, fingerprint(text))

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8080"))
    print(f"text-fingerprint-v1 backend listening on port {port}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
