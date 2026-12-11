#!/usr/bin/env bash
# Tests for examples/register.sh, examples/verify.sh, and
# examples/make-card.py. A fake pocketd records its arguments, so no
# transaction is ever broadcast by these tests.
#
# Run from the repo root:
#   bash tests/test_scripts.sh
set -uo pipefail
cd "$(dirname "$0")/.."

FAILURES=0
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export FAKE_LOG="$WORK_DIR/pocketd-args.log"
export FAKE_OWNER="pokt1signeraddress000000000000000000000000"
export FAKE_EXISTING_OWNER=""

cat > "$WORK_DIR/pocketd" <<'FAKEEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
case "$*" in
  *"tx service validate-card"*)
    echo "valid service card"
    ;;
  *"keys show"*)
    echo "$FAKE_OWNER"
    ;;
  *"query service show-service"*)
    if [ -n "$FAKE_EXISTING_OWNER" ]; then
      printf '{"service":{"id":"x","name":"Text Fingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
        "$FAKE_EXISTING_OWNER"
    else
      echo "rpc error: code = NotFound" >&2
      exit 1
    fi
    ;;
  *"query service params"*)
    echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"1000000000"}}}'
    ;;
  *"query bank balances"*)
    echo '{"balances":[{"denom":"upokt","amount":"2000000000"}]}'
    ;;
  *"tx service add-service"*"--generate-only"*)
    echo '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"fake"}]}}'
    ;;
  *"tx service add-service"*)
    echo '{"height":"0","txhash":"FAKETXHASH","code":0}'
    ;;
  *"query tx"*)
    echo '{"height":"123","txhash":"FAKETXHASH","code":0}'
    ;;
  *)
    echo "fake pocketd: unhandled arguments: $*" >&2
    exit 1
    ;;
esac
FAKEEOF
chmod +x "$WORK_DIR/pocketd"
export POCKETD_BIN="$WORK_DIR/pocketd"

# A generated card for the fake registrations.
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://example.org/docs \
  --spec-url https://example.org/openapi.json \
  --operator-docs-url https://example.org/operators \
  --output "$WORK_DIR/card.json" >/dev/null

check() {
  # check <name> <expected-exit> <actual-exit>
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)"
    FAILURES=$((FAILURES + 1))
  fi
}

run_register() {
  : > "$FAKE_LOG"
  SERVICE_ID=text-fingerprint-test-reader \
  API_NAME=text-fingerprint-test-reader-api \
  CARD_FILE="$WORK_DIR/card.json" \
  "$@" ./examples/register.sh "${NETWORK_ARG:-beta}" \
    >"$WORK_DIR/out.txt" 2>&1
  echo $?
}

# 1. No SERVICE_ID: refuse, never default to the author's taken ID.
: > "$FAKE_LOG"
env -u SERVICE_ID ./examples/register.sh beta >"$WORK_DIR/out.txt" 2>&1
check "missing SERVICE_ID refused" 1 $?

# 2. Mainnet with the test keyring: refuse before any pocketd call.
NETWORK_ARG=main run_register env CONFIRM_MAINNET=1 KEYRING_BACKEND=test \
  >"$WORK_DIR/exit.txt"
check "mainnet test keyring refused" 1 "$(cat "$WORK_DIR/exit.txt")"
if [ -s "$FAKE_LOG" ]; then
  echo "FAIL: mainnet test keyring refusal happened after a pocketd call"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: mainnet test keyring refused before any pocketd call"
fi

# 3. Mainnet with the memory keyring: refuse.
NETWORK_ARG=main run_register env CONFIRM_MAINNET=1 KEYRING_BACKEND=memory \
  >"$WORK_DIR/exit.txt"
check "mainnet memory keyring refused" 1 "$(cat "$WORK_DIR/exit.txt")"

# 4. Mainnet without CONFIRM_MAINNET: refuse.
NETWORK_ARG=main run_register env KEYRING_BACKEND=os >"$WORK_DIR/exit.txt"
check "mainnet without confirmation refused" 1 "$(cat "$WORK_DIR/exit.txt")"

# 5. Mainnet happy path against the fake: defaults to os, never passes
#    --yes, uses the guide gas pattern, polls commitment.
NETWORK_ARG=main run_register env CONFIRM_MAINNET=1 \
  CONFIRM_MAINNET_SPEND="register text-fingerprint-test-reader on mainnet" \
  >"$WORK_DIR/exit.txt"
check "mainnet fake registration succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
if grep -q -- "--keyring-backend os" "$FAKE_LOG"; then
  echo "ok: mainnet defaults to the os keyring"
else
  echo "FAIL: mainnet did not default to the os keyring"
  FAILURES=$((FAILURES + 1))
fi
if grep "tx service add-service" "$FAKE_LOG" | grep -q -- "--yes"; then
  echo "FAIL: mainnet broadcast passed --yes"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: mainnet broadcast never passes --yes"
fi
if grep -q -- "--gas-prices=1upokt" "$FAKE_LOG" \
  && grep -q -- "--gas-adjustment=1.5" "$FAKE_LOG"; then
  echo "ok: guide gas pattern used"
else
  echo "FAIL: guide gas pattern missing"
  FAILURES=$((FAILURES + 1))
fi

# 6. Mainnet with a wrong typed confirmation: refuse, no broadcast.
NETWORK_ARG=main run_register env CONFIRM_MAINNET=1 \
  CONFIRM_MAINNET_SPEND="yes" >"$WORK_DIR/exit.txt"
check "mainnet wrong confirmation refused" 1 "$(cat "$WORK_DIR/exit.txt")"
if grep -q "tx service add-service" "$FAKE_LOG"; then
  echo "FAIL: broadcast attempted after a wrong confirmation"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: no broadcast after a wrong confirmation"
fi

# 7. Taken ID without ALLOW_UPDATE: refuse.
FAKE_EXISTING_OWNER="pokt1someoneelse00000000000000000000000000"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env >"$WORK_DIR/exit.txt"
check "taken ID refused" 1 "$(cat "$WORK_DIR/exit.txt")"

# 8. Owner update with ALLOW_UPDATE=1: succeeds.
FAKE_EXISTING_OWNER="$FAKE_OWNER"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 >"$WORK_DIR/exit.txt"
check "owner update succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
FAKE_EXISTING_OWNER=""
export FAKE_EXISTING_OWNER

# 9. Dry run generates the unsigned transaction and broadcasts nothing.
NETWORK_ARG=beta run_register env DRY_RUN=1 >"$WORK_DIR/exit.txt"
check "dry run succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
if grep "tx service add-service" "$FAKE_LOG" | grep -qv -- "--generate-only"; then
  echo "FAIL: dry run broadcast a transaction"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: dry run broadcast nothing"
fi
rm -f build/unsigned-tx.json

# 10. verify.sh without pocketd fails; it never skips to a pass.
POCKETD_BIN=/nonexistent/pocketd ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify without pocketd fails" 1 $?

# 11. verify.sh with a custom ID but no expected owner fails.
SERVICE_ID=text-fingerprint-test-reader ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify custom ID without owner fails" 1 $?

# 12. make-card refuses a non-https docs URL and a bad API name.
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url http://example.org/docs \
  --spec-url https://example.org/openapi.json \
  --operator-docs-url https://example.org/operators \
  --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses http docs URL" 2 $?
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name "Bad_API" \
  --docs-url https://example.org/docs \
  --spec-url https://example.org/openapi.json \
  --operator-docs-url https://example.org/operators \
  --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses bad API name" 2 $?

if [ "$FAILURES" -ne 0 ]; then
  echo "FAIL: $FAILURES script test(s) failed"
  exit 1
fi
echo "PASS: all script tests passed"
