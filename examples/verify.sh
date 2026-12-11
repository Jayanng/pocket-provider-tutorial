#!/usr/bin/env bash
# Verify the backend locally and, if pocketd is on PATH, prove the service
# is live on Pocket Beta TestNet. Costs nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${PORT:-18081}"
PORT="$PORT" python3 examples/backend.py >/tmp/text-fingerprint-backend.log 2>&1 &
BACKEND_PID=$!
trap 'kill "$BACKEND_PID" 2>/dev/null || true' EXIT
sleep 1

echo "== health =="
curl -s "localhost:$PORT/v1/health"; echo

echo "== fingerprint =="
ANSWER=$(curl -s -X POST "localhost:$PORT/v1/fingerprint" \
  -H 'Content-Type: application/json' -d '{"text": "Pocket Network"}')
echo "$ANSWER"

echo "== independent cross-check with sha256sum =="
EXPECTED=$(printf 'Pocket Network' | sha256sum | cut -d' ' -f1)
echo "$EXPECTED"
echo "$ANSWER" | grep -q "$EXPECTED" && echo "MATCH: backend hash equals sha256sum"

if command -v pocketd >/dev/null 2>&1; then
  echo "== service live on Beta =="
  pocketd query service show-service text-fingerprint-v1 --network=beta -o json \
    | python3 -c 'import json,sys; s=json.load(sys.stdin)["service"]; print({k:s[k] for k in ("id","name","compute_units_per_relay","owner_address")})'
else
  echo "pocketd not on PATH, skipping the on-chain check"
fi
