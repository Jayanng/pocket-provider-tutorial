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
#   SERVICE_NAME     default: Text Fingerprint
#   EXPECTED_OWNER   required for any service other than the author's
#   COMPUTE_UNITS    default: 500
#   NETWORK          default: beta
#   CARD_FILE        default: examples/card.json for the author's service,
#                    build/card.json for any other service
#   PORT             default: 0, the backend picks a free port
#   POCKETD_BIN      default: pocketd
#   POCKETD_NODE     optional CometBFT RPC node override
set -euo pipefail
cd "$(dirname "$0")/.."

SERVICE_ID="${SERVICE_ID:-text-fingerprint-v1}"
SERVICE_NAME="${SERVICE_NAME:-Text Fingerprint}"
COMPUTE_UNITS="${COMPUTE_UNITS:-500}"
NETWORK="${NETWORK:-beta}"
PORT="${PORT:-0}"
POCKETD_BIN="${POCKETD_BIN:-pocketd}"
AUTHOR_SERVICE_ID="text-fingerprint-v1"
AUTHOR_OWNER="pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2"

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

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    python3 -c \
      'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
      "$1"
  fi
}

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
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT="$PORT" \
  python3 -u examples/backend.py >"$BACKEND_LOG" 2>&1 &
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
IDENTITY_JSON=""
LAST_CURL_ERROR=""
ATTEMPT=0
while [ "$ATTEMPT" -lt 150 ]; do
  ATTEMPT=$((ATTEMPT + 1))
  if ! kill -0 "$BACKEND_PID" 2>/dev/null; then
    echo "FAIL: backend exited during startup" >&2
    echo "backend pid: $BACKEND_PID" >&2
    print_backend_log
    exit 1
  fi
  ACTUAL_PORT="$(sed -n 's/.*backend listening on 127.0.0.1:\([0-9][0-9]*\).*/\1/p' \
    "$BACKEND_LOG" | head -1)"
  if [ -n "$ACTUAL_PORT" ]; then
    if IDENTITY_JSON="$(curl -fsS --noproxy '*' --max-time 2 \
        "http://127.0.0.1:$ACTUAL_PORT/v1/version" \
        2>"$WORK_DIR/curl.err")"; then
      break
    fi
    IDENTITY_JSON=""
    LAST_CURL_ERROR="$(cat "$WORK_DIR/curl.err")"
  fi
  sleep 0.2
done
if [ -z "$IDENTITY_JSON" ]; then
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
printf '%s\n' "$IDENTITY_JSON"
printf '%s' "$IDENTITY_JSON" | python3 -c '
import json, sys
payload = json.load(sys.stdin)
assert payload["service"] == sys.argv[1], payload
assert payload["version"], payload
print("identity ok:", payload["service"], payload["version"])
' "$SERVICE_ID"

echo "== health =="
HEALTH_JSON="$(curl -fsS --noproxy '*' --max-time 5 "http://127.0.0.1:$ACTUAL_PORT/v1/health")"
printf '%s\n' "$HEALTH_JSON"
printf '%s' "$HEALTH_JSON" | python3 -c '
import json, sys
payload = json.load(sys.stdin)
assert payload["status"] == "ok", payload
assert payload["service"] == sys.argv[1], payload
assert payload["self_test"] == "passed", payload
print("health ok: readiness and fingerprint self-test passed")
' "$SERVICE_ID"

echo "== fingerprint =="
ANSWER_JSON="$(curl -fsS --noproxy '*' --max-time 5 -X POST \
  "http://127.0.0.1:$ACTUAL_PORT/v1/fingerprint" \
  -H 'Content-Type: application/json' \
  -d '{"text": "Pocket Network"}')"
printf '%s\n' "$ANSWER_JSON"
printf '%s' "$ANSWER_JSON" | python3 -c '
import json, sys
payload = json.load(sys.stdin)
expected = {
    "sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356",
    "bytes": 14,
    "characters": 14,
    "words": 2,
    "lines": 1,
}
assert payload == expected, payload
print("fingerprint fields ok:", payload)
'

echo "== independent cross-check =="
printf 'Pocket Network' > "$WORK_DIR/probe.txt"
EXPECTED_HASH="$(sha256_of "$WORK_DIR/probe.txt")"
echo "$EXPECTED_HASH"
if [ "$EXPECTED_HASH" != \
  "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356" ]; then
  echo "FAIL: independent SHA-256 does not match the backend answer" >&2
  exit 1
fi
echo "MATCH: backend hash equals the independent SHA-256"

echo "== bad input refused =="
BAD_STATUS="$(curl -sS --noproxy '*' --max-time 5 -o "$WORK_DIR/bad.json" -w '%{http_code}' \
  -X POST "http://127.0.0.1:$ACTUAL_PORT/v1/fingerprint" \
  -H 'Content-Type: application/json' -d '{"text": 42}')"
cat "$WORK_DIR/bad.json"; echo
if [ "$BAD_STATUS" != "400" ]; then
  echo "FAIL: bad input returned HTTP $BAD_STATUS, expected 400" >&2
  exit 1
fi
python3 -c '
import json, sys
payload = json.load(open(sys.argv[1], encoding="utf-8"))
assert "error" in payload, payload
print("bad input ok: HTTP 400 with a JSON error")
' "$WORK_DIR/bad.json"

echo "== service live on $NETWORK =="
set -- --network="$NETWORK"
if [ -n "${POCKETD_NODE:-}" ]; then set -- "$@" --node "$POCKETD_NODE"; fi
SERVICE_JSON="$("$POCKETD_BIN" query service show-service "$SERVICE_ID" \
  "$@" -o json)"
printf '%s' "$SERVICE_JSON" | python3 -c '
import json, sys
service = json.load(sys.stdin)["service"]
expected = {
    "id": sys.argv[1],
    "name": sys.argv[2],
    "compute_units_per_relay": sys.argv[3],
    "owner_address": sys.argv[4],
}
actual = {key: service[key] for key in expected}
assert actual == expected, (actual, expected)
print("on-chain record ok:", actual)
' "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" "$EXPECTED_OWNER"

echo "== raw card byte comparison =="
"$POCKETD_BIN" query service card "$SERVICE_ID" "$@" --raw \
  > "$WORK_DIR/onchain-card.json"
if ! cmp "$CARD_FILE" "$WORK_DIR/onchain-card.json"; then
  echo "FAIL: on-chain card differs from $CARD_FILE" >&2
  echo "local sha256:    $(sha256_of "$CARD_FILE")" >&2
  echo "on-chain sha256: $(sha256_of "$WORK_DIR/onchain-card.json")" >&2
  exit 1
fi
echo "cmp: $CARD_FILE and the on-chain card are byte identical"
echo "sha256: $(sha256_of "$CARD_FILE")"

echo "PASS: backend, identity, health, fingerprint, and on-chain record verified"
