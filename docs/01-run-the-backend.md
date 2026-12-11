# Part 1: Run the backend

The backend is `examples/backend.py`, one Python file, no dependencies. It
binds to localhost, refuses bodies over 1,000,000 bytes before reading
them, and answers every request, including malformed ones, with a JSON
object. That last point matters: gateways grade non-JSON bodies as proxy
errors. Start it with your service ID, in a second terminal:

```bash
SERVICE_ID="$SERVICE_ID" python3 examples/backend.py
```

Expected output:

```text
text-fingerprint-your-unique-suffix backend listening on 127.0.0.1:8080
```

Your ID is in the first line. If port 8080 is taken, the backend exits
with an address-in-use error rather than quietly serving elsewhere. Pick
another port, for example `PORT=18080`, and use it in the curl commands
below. To run it in the background of one terminal instead, append `&`
and stop it later with `kill %1`.

Back in your first terminal, check the identity probe. It pins your exact
service ID, so some other server on the port cannot pass:

```bash
curl -s http://127.0.0.1:8080/v1/version
```

```json
{"service": "text-fingerprint-your-unique-suffix", "version": "0.2.0"}
```

Health is readiness plus a self-test. It reports ok only when the
fingerprint path produces the known answer:

```bash
curl -s http://127.0.0.1:8080/v1/health
```

```json
{"status": "ok", "service": "text-fingerprint-your-unique-suffix", "version": "0.2.0", "self_test": "passed"}
```

Fingerprint a text:

```bash
curl -s -X POST http://127.0.0.1:8080/v1/fingerprint \
  -H 'Content-Type: application/json' \
  -d '{"text": "Pocket Network"}'
```

```json
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

Check that hash without trusting the backend:

```bash
printf 'Pocket Network' | sha256sum
# macOS: printf 'Pocket Network' | shasum -a 256
```

```text
bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356  -
```

Bad input gets a JSON error and HTTP 400, never an HTML error page:

```bash
curl -s -w '\nHTTP %{http_code}\n' -X POST http://127.0.0.1:8080/v1/fingerprint \
  -H 'Content-Type: application/json' -d '{"text": 42}'
```

```json
{"error": "expected JSON with a text string"}
HTTP 400
```

Now run the tests. They cover the probes, exact fingerprint fields,
malformed and duplicate-key JSON, oversize and invalid Content-Length
refusal, rate limits, connection limits, and the overall request
deadline, among other edge cases:

```bash
python3 -m unittest discover -s tests -v
```

Expected: 37 tests, OK. Evidence 02 records the run, the probes above,
and an oversize body refused with HTTP 413 before the body is read.

A few production notes for Part 8. Keep the backend on localhost or a
private network behind the RelayMiner. If you put your own reverse proxy
in front, terminate TLS there and forward only the documented paths. The
limits are set with `MAX_BODY_BYTES`, `MAX_CONCURRENT_REQUESTS`,
`MAX_CONNECTIONS`, `SOCKET_TIMEOUT_SECONDS`, and
`REQUEST_DEADLINE_SECONDS` (30 seconds by default, so a slow-trickle
client cannot hold a slot forever). Think before enabling
`RATE_LIMIT_PER_MINUTE`: behind the RelayMiner every relay arrives from
one address, so a per-IP limit caps the whole service. Limit at the proxy
or RelayMiner instead, where client identity still exists. The probes are
exempt from the rate limit either way. Access logs are JSON on stderr,
method, path, status, and duration, and never record request bodies.
Inputs arrive in the JSON body because gateways drop caller headers, and
there is no caller authentication by design: relays are already signed.

---

[Previous](00-before-you-start.md) · [Tutorial home](../README.md) · [Next](02-install-pocketd.md)
