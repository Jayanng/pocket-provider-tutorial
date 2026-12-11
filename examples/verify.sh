#!/usr/bin/env bash
# Verify the backend locally and prove the service is live on chain.
# Costs nothing. Every check must pass; a skipped on-chain check is a
# failure, never a pass.
#
# Author's proven Beta service (the default):
#   ./examples/verify.sh
#
# Your own service:
#   SERVICE_ID=text-fingerprint-your-unique-suffix \
#   EXPECTED_OWNER=pokt1youraddress \
#   CARD_FILE=build/card.json ./examples/verify.sh
#
# Environment:
#   SERVICE_ID       default: text-fingerprint-v1 (the author's, on Beta)
#   SERVICE_NAME     default: Text Fingerprint; same rules as
#                    register.sh: 1 to 169 characters using only
#                    letters, digits, hyphens, underscores, and spaces,
#                    never starting with a hyphen or a space or ending
#                    with a space
#   EXPECTED_OWNER   required for any service other than the author's
#   COMPUTE_UNITS    default: 500
#   NETWORK          default: beta
#   CARD_FILE        default: examples/card.json for the author's service,
#                    build/card.json for any other service
#   PORT             default: 0, the backend picks a free port; no
#                    leading zeros, as with every other numeric field
#   POCKETD_BIN      default: pocketd
#   POCKETD_NODE     optional CometBFT RPC node override
#   POCKETD_TIMEOUT_SECONDS
#                    per-query pocketd timeout, default 60, from 1 to 600
#
# The backend runs with a clean environment: no inherited rate limit,
# body limit, concurrency, timeout, or Python variables can change what
# is being verified. Checks use explicit comparisons, never Python
# assert, so PYTHONOPTIMIZE cannot strip them into a false pass.
# Preflight matches register.sh: extra arguments and set-but-empty
# environment values are refused before anything runs. Every JSON
# surface, backend and pocketd alike, is captured to a file, never
# through shell command substitution, which would strip NUL bytes.
# Captured bytes must decode as strict UTF-8, carry no NUL byte, and
# parse as one whole document with duplicate keys refused. A
# successful pocketd query must write nothing to stderr. Both the
# local card and the on-chain raw card are strict-parsed before the
# byte comparison, so identical non-JSON or duplicate-key cards can
# never pass by matching each other.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$#" -ne 0 ]; then
  echo "FAIL: verify.sh takes no arguments" >&2
  echo "Usage: $0" >&2
  exit 1
fi
for VALUE_NAME in SERVICE_ID SERVICE_NAME EXPECTED_OWNER COMPUTE_UNITS \
  NETWORK PORT CARD_FILE POCKETD_BIN POCKETD_NODE \
  POCKETD_TIMEOUT_SECONDS; do
  eval "VALUE_SET=\${$VALUE_NAME+x}"
  if [ -n "$VALUE_SET" ]; then
    eval "VALUE_TEXT=\$$VALUE_NAME"
    if [ -z "$VALUE_TEXT" ]; then
      echo "FAIL: $VALUE_NAME is set but empty. Set it to a real" >&2
      echo "value or unset it." >&2
      exit 1
    fi
  fi
done

SERVICE_ID="${SERVICE_ID:-text-fingerprint-v1}"
SERVICE_NAME="${SERVICE_NAME:-Text Fingerprint}"
COMPUTE_UNITS="${COMPUTE_UNITS:-500}"
NETWORK="${NETWORK:-beta}"
PORT="${PORT:-0}"
# The shipped backend version is fixed here, not caller-overridable,
# so identity and health cannot be made to pass against another build
# by setting an environment variable.
EXPECTED_VERSION="0.2.0"
POCKETD_BIN="${POCKETD_BIN:-pocketd}"
POCKETD_TIMEOUT_SECONDS="${POCKETD_TIMEOUT_SECONDS:-60}"
AUTHOR_SERVICE_ID="text-fingerprint-v1"
AUTHOR_OWNER="pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2"

for TOOL in dirname python3 curl cmp sed head mktemp sleep cat rm env cut tr; do
  if ! command -v "$TOOL" >/dev/null 2>&1; then
    echo "FAIL: required tool $TOOL not found on PATH" >&2
    exit 1
  fi
done
case "$SERVICE_ID" in
  ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_-]*)
    echo "FAIL: SERVICE_ID is not a well formed service ID" >&2
    exit 1
    ;;
esac
if [ "${#SERVICE_ID}" -gt 42 ]; then
  echo "FAIL: SERVICE_ID is longer than 42 characters" >&2
  exit 1
fi
# Same SERVICE_NAME rules as register.sh, checked before anything
# runs, so a name registration would refuse cannot verify either.
if [ "${#SERVICE_NAME}" -lt 1 ] || [ "${#SERVICE_NAME}" -gt 169 ]; then
  echo "FAIL: SERVICE_NAME must be 1 to 169 characters" >&2
  exit 1
fi
SERVICE_NAME_NOSPACE="$(printf '%s' "$SERVICE_NAME" | tr -d ' ')"
SERVICE_NAME_BAD=0
case "$SERVICE_NAME" in
  -*|' '*|*' ') SERVICE_NAME_BAD=1 ;;
esac
case "$SERVICE_NAME_NOSPACE" in
  ''|*[!A-Za-z0-9_-]*) SERVICE_NAME_BAD=1 ;;
esac
if [ "$SERVICE_NAME_BAD" = "1" ]; then
  echo "FAIL: SERVICE_NAME may use only letters, digits, hyphens," >&2
  echo "underscores, and spaces, and must not start with a hyphen or" >&2
  echo "a space or end with a space" >&2
  exit 1
fi
case "$COMPUTE_UNITS" in
  ''|*[!0-9]*|0?*)
    echo "FAIL: COMPUTE_UNITS must be an integer from 1 to 1048576" >&2
    exit 1
    ;;
esac
# Length first, as in register.sh, so huge values never reach Bash
# arithmetic where they could overflow instead of comparing cleanly.
if [ "${#COMPUTE_UNITS}" -gt 7 ] || [ "$COMPUTE_UNITS" -lt 1 ] \
  || [ "$COMPUTE_UNITS" -gt 1048576 ]; then
  echo "FAIL: COMPUTE_UNITS must be an integer from 1 to 1048576" >&2
  exit 1
fi
case "$PORT" in
  ''|*[!0-9]*|0?*)
    echo "FAIL: PORT must be an integer from 0 to 65535, with no" >&2
    echo "leading zeros" >&2
    exit 1
    ;;
esac
if [ "${#PORT}" -gt 5 ] || [ "$PORT" -gt 65535 ]; then
  echo "FAIL: PORT must be an integer from 0 to 65535" >&2
  exit 1
fi
case "$POCKETD_TIMEOUT_SECONDS" in
  ''|*[!0-9]*|0?*)
    echo "FAIL: POCKETD_TIMEOUT_SECONDS must be from 1 to 600" >&2
    exit 1
    ;;
esac
if [ "${#POCKETD_TIMEOUT_SECONDS}" -gt 3 ] \
  || [ "$POCKETD_TIMEOUT_SECONDS" -lt 1 ] \
  || [ "$POCKETD_TIMEOUT_SECONDS" -gt 600 ]; then
  echo "FAIL: POCKETD_TIMEOUT_SECONDS must be from 1 to 600" >&2
  exit 1
fi
case "${POCKETD_NODE:-}" in
  -*)
    echo "FAIL: POCKETD_NODE must not start with a hyphen" >&2
    exit 1
    ;;
esac
case "$POCKETD_BIN" in
  -*)
    echo "FAIL: POCKETD_BIN must not start with a hyphen" >&2
    exit 1
    ;;
esac
if [ "$NETWORK" != "beta" ] && [ "$NETWORK" != "main" ]; then
  echo "FAIL: NETWORK must be beta or main" >&2
  exit 1
fi
if [ "$SERVICE_ID" = "$AUTHOR_SERVICE_ID" ] && [ "$NETWORK" = "beta" ]; then
  EXPECTED_OWNER="${EXPECTED_OWNER:-$AUTHOR_OWNER}"
  CARD_FILE="${CARD_FILE:-examples/card.json}"
else
  CARD_FILE="${CARD_FILE:-build/card.json}"
  if [ -z "${EXPECTED_OWNER:-}" ]; then
    echo "FAIL: set EXPECTED_OWNER to the owner address of $SERVICE_ID" >&2
    echo "on $NETWORK. The check will not pass without it." >&2
    exit 1
  fi
fi
case "$CARD_FILE" in
  -*)
    echo "FAIL: CARD_FILE must not start with a hyphen" >&2
    exit 1
    ;;
esac
python3 -I - "$EXPECTED_OWNER" <<'PYEOF'
import sys

CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
address = sys.argv[1]


def valid_pokt_address(value):
    if len(value) != 43 or not value.startswith("pokt1"):
        return False
    data_part = value[5:]
    if any(char not in CHARSET for char in data_part):
        return False
    values = [CHARSET.index(char) for char in data_part]
    expanded = [ord(char) >> 5 for char in "pokt"] + [0] + [
        ord(char) & 31 for char in "pokt"
    ]
    checksum = 1
    generators = [0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD,
                  0x2A1462B3]
    for item in expanded + values:
        top = checksum >> 25
        checksum = ((checksum & 0x1FFFFFF) << 5) ^ item
        for index in range(5):
            if (top >> index) & 1:
                checksum ^= generators[index]
    if checksum != 1:
        return False
    accumulator = 0
    bits = 0
    payload = []
    for item in values[:-6]:
        accumulator = (accumulator << 5) | item
        bits += 5
        while bits >= 8:
            bits -= 8
            payload.append((accumulator >> bits) & 0xFF)
    return len(payload) == 20 and bits < 5 and (
        (accumulator << (8 - bits)) & 0xFF
    ) == 0


if not valid_pokt_address(address):
    print(
        "FAIL: EXPECTED_OWNER is not a valid pokt bech32 address "
        "with a correct checksum: " + repr(address),
        file=sys.stderr,
    )
    raise SystemExit(1)
PYEOF
if [ ! -f "$CARD_FILE" ]; then
  echo "FAIL: card file $CARD_FILE does not exist" >&2
  exit 1
fi
if ! command -v "$POCKETD_BIN" >/dev/null 2>&1; then
  echo "FAIL: pocketd not found ($POCKETD_BIN). The on-chain check is" >&2
  echo "required, so this verification cannot pass without it." >&2
  echo "Install pocketd or set POCKETD_BIN to its path." >&2
  exit 1
fi

run_with_timeout() {
  TIMEOUT_SECONDS="$1"
  shift
  python3 -I - "$TIMEOUT_SECONDS" "$@" <<'PYEOF'
import subprocess
import sys

timeout = float(sys.argv[1])
command = sys.argv[2:]
try:
    result = subprocess.run(
        command, timeout=timeout, stdin=subprocess.DEVNULL
    )
except subprocess.TimeoutExpired:
    print(
        f"FAIL: pocketd query timed out after {timeout:g} seconds",
        file=sys.stderr,
    )
    raise SystemExit(124)
except OSError as exc:
    print(f"FAIL: could not run pocketd: {exc}", file=sys.stderr)
    raise SystemExit(1)
raise SystemExit(result.returncode)
PYEOF
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    python3 -I -c \
      'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
      "$1"
  fi
}

strict_parse_card() {
  # strict_parse_card <label> <file>: strict UTF-8, no NUL byte, one
  # JSON object, duplicate keys refused.
  python3 -I - "$1" "$2" <<'PYEOF'
import json
import sys
from pathlib import Path

label = sys.argv[1]
raw = Path(sys.argv[2]).read_bytes()
if b"\x00" in raw:
    print(f"FAIL: {label} card contains a NUL byte", file=sys.stderr)
    raise SystemExit(1)


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


try:
    card = json.loads(raw.decode("utf-8"), object_pairs_hook=strict_object)
except (UnicodeDecodeError, ValueError) as exc:
    print(
        f"FAIL: {label} card is not strict UTF-8 JSON ({exc})",
        file=sys.stderr,
    )
    raise SystemExit(1)
if not isinstance(card, dict):
    print(f"FAIL: {label} card is not a JSON object", file=sys.stderr)
    raise SystemExit(1)
print(f"{label} card strict-parses as one JSON object")
PYEOF
}

print_captured() {
  # Print a captured response only when it is strict UTF-8 with no
  # NUL byte. Corrupt bytes are named, never echoed as if trusted.
  # The strict parser after this still decides pass or fail.
  python3 -I - "$1" <<'PYEOF'
import sys
from pathlib import Path

raw = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw:
    print("captured output contains a NUL byte", file=sys.stderr)
else:
    try:
        print(raw.decode("utf-8"))
    except UnicodeDecodeError:
        print("captured output is not strict UTF-8", file=sys.stderr)
PYEOF
}

# Strict-parse the local card before the backend or pocketd runs.
strict_parse_card "local" "$CARD_FILE"

WORK_DIR="$(mktemp -d)"
BACKEND_LOG="$WORK_DIR/backend.log"
print_backend_log() {
  echo "--- backend log begin ---" >&2
  if [ -s "$BACKEND_LOG" ]; then
    cat "$BACKEND_LOG" >&2
  else
    echo "(backend log is empty: the backend printed nothing" >&2
    echo "before the failure, so it never reached its listening" >&2
    echo "message or it died before printing anything)" >&2
  fi
  echo "--- backend log end ---" >&2
}
# The 30 second readiness bound starts before the backend launches
# and is tracked with sub-second monotonic arithmetic, so whole
# second rounding cannot stretch it.
READINESS_DEADLINE="$(python3 -I -c \
  'import time; print(f"{time.monotonic() + 30:.6f}")')"
readiness_remaining() {
  python3 -I -c \
    'import sys, time; print(f"{float(sys.argv[1]) - time.monotonic():.6f}")' \
    "$READINESS_DEADLINE"
}
env -i PATH="$PATH" SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 \
  PORT="$PORT" MAX_BODY_BYTES=1000000 MAX_CONCURRENT_REQUESTS=64 \
  MAX_CONNECTIONS=128 RATE_LIMIT_PER_MINUTE=0 \
  SOCKET_TIMEOUT_SECONDS=10 REQUEST_DEADLINE_SECONDS=30 \
  python3 -I -u examples/backend.py >"$BACKEND_LOG" 2>&1 &
BACKEND_PID=$!
cleanup() {
  kill "$BACKEND_PID" 2>/dev/null || true
  wait "$BACKEND_PID" 2>/dev/null || true
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

# Poll readiness with a timeout. The identity probe must pin this exact
# service ID, so answering on the port is not enough: another server, or a
# backend started with the wrong SERVICE_ID, fails here.
ACTUAL_PORT=""
IDENTITY_OK=""
LAST_CURL_ERROR=""
while :; do
  READINESS_REMAINING="$(readiness_remaining)"
  case "$READINESS_REMAINING" in
    -*|0.000000) break ;;
  esac
  if ! kill -0 "$BACKEND_PID" 2>/dev/null; then
    echo "FAIL: backend exited during startup" >&2
    echo "backend pid: $BACKEND_PID" >&2
    print_backend_log
    exit 1
  fi
  ACTUAL_PORT="$(sed -n 's/.*backend listening on 127.0.0.1:\([0-9][0-9]*\).*/\1/p' \
    "$BACKEND_LOG" | head -1)"
  if [ -n "$ACTUAL_PORT" ]; then
    # Bound each readiness curl by the sub-second time actually
    # remaining, capped at two seconds, so the stated 30 second
    # deadline is the bound rather than deadline plus a final curl.
    READINESS_MAX_TIME="$(python3 -I -c \
      'import sys; print(f"{min(2.0, float(sys.argv[1])):.6f}")' \
      "$READINESS_REMAINING")"
    if curl -q -fsS --noproxy '*' \
        --max-time "$READINESS_MAX_TIME" \
        -o "$WORK_DIR/identity.json" \
        "http://127.0.0.1:$ACTUAL_PORT/v1/version" \
        2>"$WORK_DIR/curl.err"; then
      IDENTITY_OK=1
      break
    fi
    IDENTITY_OK=""
    LAST_CURL_ERROR="$(cat "$WORK_DIR/curl.err")"
  fi
  READINESS_REMAINING="$(readiness_remaining)"
  READINESS_SLEEP="$(python3 -I -c \
    'import sys; print(f"{min(0.2, max(0.0, float(sys.argv[1]))):.6f}")' \
    "$READINESS_REMAINING")"
  case "$READINESS_SLEEP" in
    0.000000) break ;;
  esac
  sleep "$READINESS_SLEEP"
done
if [ -z "$IDENTITY_OK" ]; then
  echo "FAIL: backend did not become ready within 30 seconds" >&2
  echo "backend pid: $BACKEND_PID" >&2
  echo "reported port: ${ACTUAL_PORT:-none}" >&2
  if kill -0 "$BACKEND_PID" 2>/dev/null; then
    echo "backend process is still running" >&2
  else
    echo "backend process is not running" >&2
  fi
  if [ -n "$LAST_CURL_ERROR" ]; then
    echo "last readiness curl error: $LAST_CURL_ERROR" >&2
  else
    echo "readiness curl never ran: no listening port was reported" >&2
  fi
  print_backend_log
  exit 1
fi
echo "== identity =="
print_captured "$WORK_DIR/identity.json"
if ! python3 -I -c '
import json, sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[-1]).read_bytes()
if b"\x00" in raw:
    print("FAIL: response contains a NUL byte", file=sys.stderr)
    raise SystemExit(1)
try:
    payload = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    print(f"FAIL: response is not strict JSON ({exc})", file=sys.stderr)
    raise SystemExit(1)
expected = {"service": sys.argv[1], "version": sys.argv[2]}
if payload != expected:
    print(f"FAIL: identity {payload} != expected {expected}",
          file=sys.stderr)
    raise SystemExit(1)
print("identity ok:", payload["service"], payload["version"])
' "$SERVICE_ID" "$EXPECTED_VERSION" "$WORK_DIR/identity.json"; then
  print_backend_log
  exit 1
fi

echo "== health =="
if ! curl -q -fsS --noproxy '*' --max-time 15 \
    -o "$WORK_DIR/health.json" \
    "http://127.0.0.1:$ACTUAL_PORT/v1/health" \
    2>"$WORK_DIR/curl.err"; then
  echo "FAIL: health curl failed: $(cat "$WORK_DIR/curl.err")" >&2
  print_backend_log
  exit 1
fi
print_captured "$WORK_DIR/health.json"
if ! python3 -I -c '
import json, sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[-1]).read_bytes()
if b"\x00" in raw:
    print("FAIL: response contains a NUL byte", file=sys.stderr)
    raise SystemExit(1)
try:
    payload = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    print(f"FAIL: response is not strict JSON ({exc})", file=sys.stderr)
    raise SystemExit(1)
expected = {
    "status": "ok",
    "service": sys.argv[1],
    "version": sys.argv[2],
    "self_test": "passed",
}
if payload != expected:
    print(f"FAIL: health {payload} != expected {expected}",
          file=sys.stderr)
    raise SystemExit(1)
print("health ok: readiness and fingerprint self-test passed")
' "$SERVICE_ID" "$EXPECTED_VERSION" "$WORK_DIR/health.json"; then
  print_backend_log
  exit 1
fi

echo "== fingerprint =="
if ! curl -q -fsS --noproxy '*' --max-time 15 -X POST \
  -o "$WORK_DIR/answer.json" \
  "http://127.0.0.1:$ACTUAL_PORT/v1/fingerprint" \
  -H 'Content-Type: application/json' \
  -d '{"text": "Pocket Network"}' 2>"$WORK_DIR/curl.err"; then
  echo "FAIL: fingerprint curl failed: $(cat "$WORK_DIR/curl.err")" >&2
  print_backend_log
  exit 1
fi
print_captured "$WORK_DIR/answer.json"
if ! python3 -I -c '
import json, sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[-1]).read_bytes()
if b"\x00" in raw:
    print("FAIL: response contains a NUL byte", file=sys.stderr)
    raise SystemExit(1)
try:
    payload = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    print(f"FAIL: response is not strict JSON ({exc})", file=sys.stderr)
    raise SystemExit(1)
expected = {
    "sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356",
    "bytes": 14,
    "characters": 14,
    "words": 2,
    "lines": 1,
}
if payload != expected:
    print(f"FAIL: fingerprint {payload} != expected {expected}",
          file=sys.stderr)
    raise SystemExit(1)
print("fingerprint fields ok:", payload)
' "$WORK_DIR/answer.json"; then
  print_backend_log
  exit 1
fi

echo "== independent cross-check =="
printf 'Pocket Network' > "$WORK_DIR/probe.txt"
EXPECTED_HASH="$(sha256_of "$WORK_DIR/probe.txt")"
echo "$EXPECTED_HASH"
if [ "$EXPECTED_HASH" != \
  "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356" ]; then
  echo "FAIL: independent SHA-256 does not match the backend answer" >&2
  print_backend_log
  exit 1
fi
echo "MATCH: backend hash equals the independent SHA-256"

echo "== bad input refused =="
if ! BAD_STATUS="$(curl -q -sS --noproxy '*' --max-time 15 \
    -o "$WORK_DIR/bad.json" -w '%{http_code}' \
    -X POST "http://127.0.0.1:$ACTUAL_PORT/v1/fingerprint" \
    -H 'Content-Type: application/json' -d '{"text": 42}' \
    2>"$WORK_DIR/curl.err")"; then
  echo "FAIL: bad-input curl failed: $(cat "$WORK_DIR/curl.err")" >&2
  print_backend_log
  exit 1
fi
print_captured "$WORK_DIR/bad.json"
if [ "$BAD_STATUS" != "400" ]; then
  echo "FAIL: bad input returned HTTP $BAD_STATUS, expected 400" >&2
  print_backend_log
  exit 1
fi
if ! python3 -I -c '
import json, sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw:
    print("FAIL: bad input body contains a NUL byte", file=sys.stderr)
    raise SystemExit(1)
try:
    payload = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    print(f"FAIL: bad input body is not strict JSON ({exc})",
          file=sys.stderr)
    raise SystemExit(1)
if not isinstance(payload, dict) or "error" not in payload:
    print(f"FAIL: bad input body {payload} has no error field",
          file=sys.stderr)
    raise SystemExit(1)
print("bad input ok: HTTP 400 with a JSON error")
' "$WORK_DIR/bad.json"; then
  print_backend_log
  exit 1
fi

echo "== service live on $NETWORK =="
set -- --network="$NETWORK"
if [ -n "${POCKETD_NODE:-}" ]; then set -- "$@" --node="$POCKETD_NODE"; fi
if ! run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
  "$POCKETD_BIN" query service show-service "$SERVICE_ID" \
  "$@" -o json >"$WORK_DIR/service.json" 2>"$WORK_DIR/pocketd.err"; then
  cat "$WORK_DIR/pocketd.err" >&2
  echo "FAIL: pocketd show-service query failed" >&2
  print_backend_log
  exit 1
fi
if [ -s "$WORK_DIR/pocketd.err" ]; then
  cat "$WORK_DIR/pocketd.err" >&2
  echo "FAIL: show-service query exited 0 but also wrote to stderr" >&2
  print_backend_log
  exit 1
fi
if ! python3 -I -c '
import json, sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[-1]).read_bytes()
if b"\x00" in raw:
    print("FAIL: show-service output contains a NUL byte",
          file=sys.stderr)
    raise SystemExit(1)
try:
    document = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict_object
    )
    service = document["service"]
    if not isinstance(service, dict):
        raise TypeError("service is not an object")
except (UnicodeDecodeError, ValueError, KeyError, TypeError) as exc:
    print(f"FAIL: show-service output is not a strict service record ({exc})",
          file=sys.stderr)
    raise SystemExit(1)
expected = {
    "id": sys.argv[1],
    "name": sys.argv[2],
    "compute_units_per_relay": sys.argv[3],
    "owner_address": sys.argv[4],
}
actual = {key: service.get(key) for key in expected}
if actual != expected:
    print(f"FAIL: on-chain record {actual} != expected {expected}",
          file=sys.stderr)
    raise SystemExit(1)
print("on-chain record ok:", actual)
' "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" "$EXPECTED_OWNER" \
  "$WORK_DIR/service.json"; then
  print_backend_log
  exit 1
fi

echo "== raw card byte comparison =="
if ! run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
  "$POCKETD_BIN" query service card "$SERVICE_ID" "$@" --raw \
  > "$WORK_DIR/onchain-card.json" 2>"$WORK_DIR/pocketd.err"; then
  cat "$WORK_DIR/pocketd.err" >&2
  echo "FAIL: pocketd raw card query failed" >&2
  print_backend_log
  exit 1
fi
if [ -s "$WORK_DIR/pocketd.err" ]; then
  cat "$WORK_DIR/pocketd.err" >&2
  echo "FAIL: raw card query exited 0 but also wrote to stderr" >&2
  print_backend_log
  exit 1
fi
# Strict-parse both cards before comparing bytes, so identical
# non-JSON or duplicate-key cards cannot pass by matching.
if ! strict_parse_card "local" "$CARD_FILE"; then
  print_backend_log
  exit 1
fi
if ! strict_parse_card "on-chain" "$WORK_DIR/onchain-card.json"; then
  print_backend_log
  exit 1
fi
if ! cmp "$CARD_FILE" "$WORK_DIR/onchain-card.json"; then
  echo "FAIL: on-chain card differs from $CARD_FILE" >&2
  echo "local sha256:    $(sha256_of "$CARD_FILE")" >&2
  echo "on-chain sha256: $(sha256_of "$WORK_DIR/onchain-card.json")" >&2
  print_backend_log
  exit 1
fi
echo "cmp: $CARD_FILE and the on-chain card are byte identical"
echo "sha256: $(sha256_of "$CARD_FILE")"

echo "PASS: backend, identity, health, fingerprint, and on-chain record verified"
