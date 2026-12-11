#!/usr/bin/env bash
# Tests for examples/register.sh, examples/verify.sh,
# examples/make-card.py, and examples/check-api-name.py. Fake pocketd
# binaries record their arguments, so no transaction is ever broadcast
# by these tests.
#
# Run from the repo root:
#   bash tests/test_scripts.sh
set -uo pipefail
cd "$(dirname "$0")/.."

FAILURES=0
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export FAKE_LOG="$WORK_DIR/pocketd-args.log"
export FAKE_OWNER="pokt1signeraddress0000000000000000000000000"
export FAKE_EXISTING_OWNER=""

cat > "$WORK_DIR/pocketd" <<'FAKEEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
SHOW_ID=""
PREV_ARG=""
for ARG in "$@"; do
  if [ "$PREV_ARG" = "show-service" ]; then SHOW_ID="$ARG"; fi
  PREV_ARG="$ARG"
done
case "$*" in
  *"tx service validate-card"*)
    echo "valid service card"
    ;;
  *"keys show"*)
    echo "$FAKE_OWNER"
    ;;
  *"query service show-service"*)
    case "${FAKE_SHOW_MODE:-}" in
      unavailable)
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      timeout)
        echo "rpc error: code = DeadlineExceeded desc = context deadline exceeded" >&2
        exit 1
        ;;
      malformed)
        echo '{"service":'
        ;;
      missing-owner)
        printf '{"service":{"id":"%s","name":"Text Fingerprint"}}\n' "$SHOW_ID"
        ;;
      missing-id)
        printf '{"service":{"owner_address":"%s"}}\n' "$FAKE_OWNER"
        ;;
      wrong-id)
        printf '{"service":{"id":"someone-elses-service","owner_address":"%s"}}\n' \
          "$FAKE_OWNER"
        ;;
      garbage-success)
        echo "not json at all"
        ;;
      notfound-stdout)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\""
        exit 1
        ;;
      unimplemented-phrase)
        echo "rpc error: code = Unimplemented desc = service not found: $SHOW_ID" >&2
        exit 1
        ;;
      notfound-other-id)
        echo "rpc error: code = NotFound desc = service ID not found: \"someone-elses-service\"" >&2
        exit 1
        ;;
      notfound-account)
        echo "rpc error: code = NotFound desc = account pokt1other not found" >&2
        exit 1
        ;;
      cache-warning-unavailable)
        echo "warning: cache miss for service not found: $SHOW_ID" >&2
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      *)
        if [ -n "$FAKE_EXISTING_OWNER" ]; then
          printf '{"service":{"id":"%s","name":"Text Fingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
            "$SHOW_ID" "$FAKE_EXISTING_OWNER"
        else
          echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
          exit 1
        fi
        ;;
    esac
    ;;
  *"query service params"*)
    case "${FAKE_PARAMS_MODE:-}" in
      malformed)
        echo '{"params":{}}'
        ;;
      garbage)
        echo "not json at all"
        ;;
      bad-amount)
        echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"lots"}}}'
        ;;
      *)
        echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"1000000000"}}}'
        ;;
    esac
    ;;
  *"query bank balances"*)
    case "${FAKE_BALANCE_MODE:-}" in
      malformed)
        echo '{"balances":{}}'
        ;;
      garbage)
        echo "not json at all"
        ;;
      bad-amount)
        echo '{"balances":[{"denom":"upokt","amount":"lots"}]}'
        ;;
      duplicate-upokt)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"},{"denom":"upokt","amount":"5"}]}'
        ;;
      paginated)
        case "$*" in
          *"--page-key="*)
            echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"","total":"2"}}'
            ;;
          *)
            echo '{"balances":[{"denom":"umact","amount":"7"}],"pagination":{"next_key":"page2","total":"2"}}'
            ;;
        esac
        ;;
      malformed-next-key)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":42}}'
        ;;
      *)
        printf '{"balances":[{"denom":"upokt","amount":"%s"}]}\n' \
          "${FAKE_BALANCE_UPOKT:-2000000000}"
        ;;
    esac
    ;;
  *"tx service add-service"*"--generate-only"*)
    echo '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"fake"}]}}'
    ;;
  *"tx service add-service"*)
    case "${FAKE_BROADCAST_MODE:-}" in
      malformed)
        echo 'not json at all'
        ;;
      no-txhash)
        echo '{"height":"0","code":0}'
        ;;
      fail)
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      *)
        echo '{"height":"0","txhash":"FAKETXHASH","code":0}'
        ;;
    esac
    ;;
  *"query tx"*)
    if [ "${FAKE_TX_MODE:-}" = "malformed-then-ok" ]; then
      COUNT_FILE="$FAKE_LOG.txcount"
      COUNT=0
      if [ -f "$COUNT_FILE" ]; then COUNT="$(cat "$COUNT_FILE")"; fi
      COUNT=$((COUNT + 1))
      printf '%s' "$COUNT" > "$COUNT_FILE"
      if [ "$COUNT" -lt 3 ]; then
        echo '{"height":'
      else
        echo '{"height":"123","txhash":"FAKETXHASH","code":0}'
      fi
    else
      echo '{"height":"123","txhash":"FAKETXHASH","code":0}'
    fi
    ;;
  *)
    echo "fake pocketd: unhandled arguments: $*" >&2
    exit 1
    ;;
esac
FAKEEOF
chmod +x "$WORK_DIR/pocketd"
export POCKETD_BIN="$WORK_DIR/pocketd"

# A fake pocketd for check-api-name.py that serves registry pages based
# on --page-offset and --page-limit.
export FAKE_PAGES_LOG="$WORK_DIR/pocketd-pages.log"
cat > "$WORK_DIR/pocketd-pages" <<'FAKEEOF'
#!/usr/bin/env python3
import base64
import json
import os
import sys

args = sys.argv[1:]
with open(os.environ["FAKE_PAGES_LOG"], "a", encoding="utf-8") as handle:
    handle.write(" ".join(args) + "\n")


def option(name, default):
    for index, arg in enumerate(args):
        if arg == name and index + 1 < len(args):
            return args[index + 1]
        if arg.startswith(name + "="):
            return arg.split("=", 1)[1]
    return default


limit = int(option("--page-limit", "1000"))
offset = int(option("--page-offset", "0"))
mode = os.environ.get("FAKE_API_MODE", "pages")
claim = os.environ.get(
    "FAKE_CLAIM_API", "text-fingerprint-test-reader-api"
)


def card(apis):
    return base64.b64encode(
        json.dumps({"apis": apis}).encode("utf-8")
    ).decode("ascii")


if mode == "top-malformed":
    print(json.dumps({"service": {}}))
    sys.exit(0)
if mode == "bad-total":
    print(
        json.dumps(
            {
                "service": [],
                "pagination": {"total": "lots", "next_key": ""},
            }
        )
    )
    sys.exit(0)
if mode == "apis-missing":
    services = [
        {"id": "svc-a"},
        {
            "id": "svc-b",
            "metadata": {
                "card": base64.b64encode(
                    json.dumps({"schema": "x"}).encode("utf-8")
                ).decode("ascii")
            },
        },
    ]
elif mode == "malformed-card":
    services = [{"id": "svc-a", "metadata": {"card": "!!!not-base64!!!"}}]
elif mode == "card-not-json":
    services = [
        {
            "id": "svc-a",
            "metadata": {
                "card": base64.b64encode(b"not json").decode("ascii")
            },
        }
    ]
elif mode == "apis-not-list":
    services = [{"id": "svc-a", "metadata": {"card": card(claim)}}]
elif mode == "apis-not-strings":
    services = [{"id": "svc-a", "metadata": {"card": card([42])}}]
elif mode == "missing-id":
    services = [{"metadata": {"card": card(["other-api"])}}]
else:
    services = [
        {"id": "svc-a", "metadata": {"card": card(["other-api"])}},
        {"id": "svc-b", "metadata": {}},
        {"id": "svc-c", "metadata": {"card": card([claim])}},
    ]
total = len(services)
if mode == "short-total":
    total = 5
if mode == "duplicate-page":
    page = services[:limit]
else:
    page = services[offset:offset + limit]
next_key = "more" if offset + len(page) < total else ""
print(
    json.dumps(
        {
            "service": page,
            "pagination": {"total": str(total), "next_key": next_key},
        }
    )
)
FAKEEOF
chmod +x "$WORK_DIR/pocketd-pages"

# A generated card for the fake registrations.
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.your-domain.com/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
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

check_no_broadcast() {
  # check_no_broadcast <name>: no add-service line without --generate-only
  if grep "tx service add-service" "$FAKE_LOG" 2>/dev/null \
    | grep -v -- "--generate-only" | grep -q .; then
    echo "FAIL: $1 (fake log shows a broadcast)"
    FAILURES=$((FAILURES + 1))
  else
    echo "ok: $1"
  fi
}

check_no_pocketd_call() {
  if [ -s "$FAKE_LOG" ]; then
    echo "FAIL: $1 (refusal happened after a pocketd call)"
    FAILURES=$((FAILURES + 1))
  else
    echo "ok: $1"
  fi
}

check_output_contains() {
  # check_output_contains <name> <fixed-string>
  if grep -Fq "$2" "$WORK_DIR/out.txt"; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (output does not contain: $2)"
    FAILURES=$((FAILURES + 1))
  fi
}

check_output_not_contains() {
  if grep -Fq "$2" "$WORK_DIR/out.txt"; then
    echo "FAIL: $1 (output contains: $2)"
    FAILURES=$((FAILURES + 1))
  else
    echo "ok: $1"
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
check_no_pocketd_call "mainnet test keyring refused before any pocketd call"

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
if grep -q -- "--keyring-backend=os" "$FAKE_LOG"; then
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
FAKE_EXISTING_OWNER="pokt1someoneelse000000000000000000000000000"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env >"$WORK_DIR/exit.txt"
check "taken ID refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "taken ID broadcast nothing"

# 8. Owner update with ALLOW_UPDATE=1: succeeds.
FAKE_EXISTING_OWNER="$FAKE_OWNER"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 CONFIRM_UPDATE="update text-fingerprint-test-reader" >"$WORK_DIR/exit.txt"
check "owner update succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
FAKE_EXISTING_OWNER=""
export FAKE_EXISTING_OWNER

# 9. Dry run generates the unsigned transaction and broadcasts nothing.
NETWORK_ARG=beta run_register env DRY_RUN=1 >"$WORK_DIR/exit.txt"
check "dry run succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "dry run broadcast nothing"
rm -f build/unsigned-tx.json

# 10. show-service failures fail closed. Only an explicit NotFound means
#     free; an outage, timeout, malformed JSON, a missing owner or id, a
#     record for another ID, and garbage with exit 0 all refuse, never
#     announce the ID free, and never broadcast.
for SHOW_MODE in unavailable timeout malformed missing-owner missing-id \
  wrong-id garbage-success; do
  NETWORK_ARG=beta run_register env FAKE_SHOW_MODE="$SHOW_MODE" \
    >"$WORK_DIR/exit.txt"
  check "show-service $SHOW_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "show-service $SHOW_MODE broadcast nothing"
  check_output_not_contains \
    "show-service $SHOW_MODE does not announce a free ID" \
    "service ID text-fingerprint-test-reader is free on"
done

# 11. An explicit NotFound on stdout also counts as free, and a new Beta
#     service with enough balance registers.
NETWORK_ARG=beta run_register env FAKE_SHOW_MODE=notfound-stdout \
  >"$WORK_DIR/exit.txt"
check "explicit NotFound on stdout registers" 0 "$(cat "$WORK_DIR/exit.txt")"
check_output_contains "explicit NotFound announces a free ID" "is free on beta"

# 12. Fee gate. A new service that will broadcast needs the fee plus the
#     1 POKT buffer. An owner update and a dry run need only the buffer.
NETWORK_ARG=beta run_register env FAKE_BALANCE_UPOKT=2000000 \
  >"$WORK_DIR/exit.txt"
check "new service with 2000000 upokt refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "new service short balance broadcast nothing"

FAKE_EXISTING_OWNER="$FAKE_OWNER"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 CONFIRM_UPDATE="update text-fingerprint-test-reader" FAKE_BALANCE_UPOKT=2000000 \
  >"$WORK_DIR/exit.txt"
check "owner update with 2000000 upokt succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
FAKE_EXISTING_OWNER=""
export FAKE_EXISTING_OWNER

NETWORK_ARG=beta run_register env DRY_RUN=1 FAKE_BALANCE_UPOKT=2000000 \
  >"$WORK_DIR/exit.txt"
check "dry run new service with 2000000 upokt succeeds" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "dry run small balance broadcast nothing"
if grep -q -- "--generate-only" "$FAKE_LOG"; then
  echo "ok: dry run small balance reached generate-only"
else
  echo "FAIL: dry run small balance never reached generate-only"
  FAILURES=$((FAILURES + 1))
fi
rm -f build/unsigned-tx.json

NETWORK_ARG=beta run_register env DRY_RUN=1 FAKE_BALANCE_UPOKT=500000 \
  >"$WORK_DIR/exit.txt"
check "dry run below the 1 POKT buffer refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "dry run below buffer broadcast nothing"

# 13. Malformed params or balance output fails closed.
for PARAMS_MODE in malformed garbage bad-amount; do
  NETWORK_ARG=beta run_register env FAKE_PARAMS_MODE="$PARAMS_MODE" \
    >"$WORK_DIR/exit.txt"
  check "params $PARAMS_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "params $PARAMS_MODE broadcast nothing"
done
for BALANCE_MODE in malformed garbage bad-amount; do
  NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE="$BALANCE_MODE" \
    >"$WORK_DIR/exit.txt"
  check "balance $BALANCE_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "balance $BALANCE_MODE broadcast nothing"
done

# 14. Input validation refuses before any pocketd call.
NETWORK_ARG=beta run_register env \
  COMPUTE_UNITS=99999999999999999999999 >"$WORK_DIR/exit.txt"
check "huge COMPUTE_UNITS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "huge COMPUTE_UNITS refused before any pocketd call"
check_output_not_contains "huge COMPUTE_UNITS shows no overflow error" \
  "integer expression expected"

NETWORK_ARG=beta run_register env COMPUTE_UNITS=0 >"$WORK_DIR/exit.txt"
check "zero COMPUTE_UNITS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "zero COMPUTE_UNITS refused before any pocketd call"

NETWORK_ARG=beta run_register env COMPUTE_UNITS=0500 >"$WORK_DIR/exit.txt"
check "leading zero COMPUTE_UNITS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "leading zero COMPUTE_UNITS refused before pocketd"

NETWORK_ARG=beta run_register env COMPUTE_UNITS=1048577 >"$WORK_DIR/exit.txt"
check "over maximum COMPUTE_UNITS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "over maximum COMPUTE_UNITS refused before pocketd"

NETWORK_ARG=beta run_register env SERVICE_NAME="--yes" >"$WORK_DIR/exit.txt"
check "flag-like SERVICE_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "flag-like SERVICE_NAME refused before pocketd"

LONG_NAME="$(printf '%170s' '' | tr ' ' 'a')"
NETWORK_ARG=beta run_register env SERVICE_NAME="$LONG_NAME" \
  >"$WORK_DIR/exit.txt"
check "overlong SERVICE_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "overlong SERVICE_NAME refused before pocketd"

NETWORK_ARG=beta run_register env SERVICE_NAME="Text! Fingerprint" \
  >"$WORK_DIR/exit.txt"
check "bad character SERVICE_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "bad character SERVICE_NAME refused before pocketd"

NEWLINE_NAME="$(printf 'Text\nFingerprint')"
NETWORK_ARG=beta run_register env SERVICE_NAME="$NEWLINE_NAME" \
  >"$WORK_DIR/exit.txt"
check "newline SERVICE_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "newline SERVICE_NAME refused before pocketd"

NETWORK_ARG=beta run_register env SERVICE_ID="-flag-like" \
  >"$WORK_DIR/exit.txt"
check "flag-like SERVICE_ID refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "flag-like SERVICE_ID refused before pocketd"

NETWORK_ARG=beta run_register env API_NAME="--yes" >"$WORK_DIR/exit.txt"
check "flag-like API_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "flag-like API_NAME refused before pocketd"

NETWORK_ARG=beta run_register env API_NAME="Bad_API" >"$WORK_DIR/exit.txt"
check "non kebab API_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "non kebab API_NAME refused before pocketd"

NETWORK_ARG=beta run_register env KEY="--yes" >"$WORK_DIR/exit.txt"
check "flag-like KEY refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "flag-like KEY refused before pocketd"

NETWORK_ARG=beta run_register env KEY="my key" >"$WORK_DIR/exit.txt"
check "space in KEY refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "space in KEY refused before pocketd"

# 15. verify.sh without pocketd fails; it never skips to a pass.
POCKETD_BIN=/nonexistent/pocketd ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify without pocketd fails" 1 $?

# 16. verify.sh with a custom ID but no expected owner fails.
SERVICE_ID=text-fingerprint-test-reader ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify custom ID without owner fails" 1 $?

# 17. make-card refuses a non-https docs URL and a bad API name.
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url http://example.org/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses http docs URL" 2 $?
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name "Bad_API" \
  --docs-url https://docs.your-domain.com/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses bad API name" 2 $?

# 18. make-card URL and date validation.
make_card_exit() {
  # make_card_exit <docs-url> <spec-url> <operator-url> <updated>
  python3 examples/make-card.py \
    --service-id text-fingerprint-test-reader \
    --api-name text-fingerprint-test-reader-api \
    --docs-url "$1" \
    --spec-url "$2" \
    --operator-docs-url "$3" \
    --updated "$4" --force \
    --output "$WORK_DIR/card-under-test.json" \
    >"$WORK_DIR/out.txt" 2>&1
  echo $?
}
GOOD_SPEC="https://docs.your-domain.com/openapi.json"
GOOD_OPERATOR="https://docs.your-domain.com/operators"
check "make-card refuses bare https://" 2 \
  "$(make_card_exit "https://" "$GOOD_SPEC" "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a space in the URL" 2 \
  "$(make_card_exit "https://exa mple.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a quote injection URL" 2 \
  "$(make_card_exit 'https://docs.your-domain.com/"><script>' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses localhost" 2 \
  "$(make_card_exit "https://localhost/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses URL credentials" 2 \
  "$(make_card_exit "https://user:pass@example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an out of range port" 2 \
  "$(make_card_exit "https://docs.your-domain.com:99999/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a backslash URL" 2 \
  "$(make_card_exit 'https://docs.your-domain.com\docs' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an impossible date" 2 \
  "$(make_card_exit "https://docs.your-domain.com/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-13-40")"
check "make-card refuses a non-date updated value" 2 \
  "$(make_card_exit "https://docs.your-domain.com/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "not-a-date")"
check "make-card refuses a short date format" 2 \
  "$(make_card_exit "https://docs.your-domain.com/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-2-3")"

# 19. The README example card: exact fields, no placeholder, and a size
#     under the 4 KiB audit limit. The updated date is always 10
#     characters, so the size is the same with or without --updated.
python3 examples/make-card.py \
  --service-id text-fingerprint-your-unique-suffix \
  --api-name text-fingerprint-your-unique-suffix-api \
  --docs-url https://docs.your-domain.com/text-fingerprint/docs \
  --spec-url https://docs.your-domain.com/text-fingerprint/openapi/v1/openapi.json \
  --operator-docs-url https://docs.your-domain.com/text-fingerprint/operators \
  --updated 2026-12-11 \
  --output "$WORK_DIR/readme-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card README example succeeds" 0 $?
python3 - "$WORK_DIR/readme-card.json" <<'PYEOF'
import json
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
raw = path.read_bytes()
card = json.loads(raw.decode("utf-8"))
assert 0 < len(raw) < 4096, f"card is {len(raw)} bytes"
assert card["apis"] == ["text-fingerprint-your-unique-suffix-api"]
assert card["docs"] == "https://docs.your-domain.com/text-fingerprint/docs"
assert card["specs"][0]["api"] == "text-fingerprint-your-unique-suffix-api"
assert (
    card["specs"][0]["url"]
    == "https://docs.your-domain.com/text-fingerprint/openapi/v1/openapi.json"
)
assert card["serving"]["docs"] == "https://docs.your-domain.com/text-fingerprint/operators"
assert card["updated"] == "2026-12-11"
identity = [
    probe
    for probe in card["serving"]["healthcheck"]
    if probe["request"]["path"] == "/v1/version"
]
assert identity[0]["expect"]["matches"] == (
    "^text-fingerprint-your-unique-suffix$"
)
assert not re.search(rb"__[A-Za-z0-9_]+__", raw)
assert raw.endswith(b"\n")
PYEOF
check "make-card README example fields exact and size under 4 KiB" 0 $?

# 20. check-api-name pages through the whole registry. With a page limit
#     of 2 and 3 services, the claimant sits on the second page.
: > "$FAKE_PAGES_LOG"
FAKE_API_MODE=pages \
FAKE_CLAIM_API=text-fingerprint-test-reader-api \
python3 examples/check-api-name.py text-fingerprint-test-reader-api \
  --network beta --page-limit 2 \
  --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
check "check-api-name finds claimant on second page" 1 $?
check_output_contains "check-api-name names the second page claimant" "svc-c"
if grep -q -- "--page-offset 2" "$FAKE_PAGES_LOG"; then
  echo "ok: check-api-name requested the second page by offset"
else
  echo "FAIL: check-api-name never requested page offset 2"
  FAILURES=$((FAILURES + 1))
fi

: > "$FAKE_PAGES_LOG"
FAKE_API_MODE=pages FAKE_CLAIM_API=someone-else-api \
python3 examples/check-api-name.py text-fingerprint-test-reader-api \
  --network beta --page-limit 2 \
  --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
check "check-api-name free across pages" 0 $?
check_output_contains "check-api-name reports free across pages" \
  "is free to claim on beta"
check_output_contains "check-api-name counts services without a card" \
  "1 without a card"

FAKE_API_MODE=pages \
FAKE_CLAIM_API=text-fingerprint-test-reader-api \
python3 examples/check-api-name.py text-fingerprint-test-reader-api \
  --network beta --page-limit 2 --allow-service svc-c \
  --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
check "check-api-name allows the owner's own claim" 0 $?

# A service with no metadata and a card with no apis field claim nothing,
# but the card still has to parse.
FAKE_API_MODE=apis-missing \
python3 examples/check-api-name.py text-fingerprint-test-reader-api \
  --network beta --page-limit 2 \
  --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
check "check-api-name absent metadata and missing apis claim nothing" 0 $?
check_output_contains "check-api-name counts the metadata-free service" \
  "1 without a card"

# 21. check-api-name fails closed on malformed registry data.
for API_MODE in malformed-card card-not-json apis-not-list \
  apis-not-strings missing-id short-total duplicate-page \
  top-malformed bad-total; do
  FAKE_API_MODE="$API_MODE" \
  FAKE_CLAIM_API=text-fingerprint-test-reader-api \
  python3 examples/check-api-name.py text-fingerprint-test-reader-api \
    --network beta --page-limit 2 \
    --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
  check "check-api-name $API_MODE exits 2" 2 $?
  check_output_not_contains "check-api-name $API_MODE never reports free" \
    "is free to claim"
done


# 22. Exact NotFound shape: lookalikes abort without broadcast.
for SHOW_MODE in unimplemented-phrase notfound-other-id notfound-account \
  cache-warning-unavailable; do
  NETWORK_ARG=beta run_register env FAKE_SHOW_MODE="$SHOW_MODE" \
    >"$WORK_DIR/exit.txt"
  check "show-service $SHOW_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "show-service $SHOW_MODE broadcast nothing"
  check_output_not_contains \
    "show-service $SHOW_MODE does not announce a free ID" \
    "service ID text-fingerprint-test-reader is free on"
done

# 23. Safety switches fail closed on every non 0/1 spelling, and extra
#     arguments are refused, all before any pocketd call.
for SWITCH in DRY_RUN ALLOW_UPDATE CONFIRM_MAINNET ALLOW_LARGE_CARD; do
  for VALUE in true yes 01 TRUE "1 " ""; do
    NETWORK_ARG=beta run_register env "$SWITCH=$VALUE" \
      >"$WORK_DIR/exit.txt"
    check "$SWITCH='$VALUE' refused" 1 "$(cat "$WORK_DIR/exit.txt")"
    check_no_pocketd_call "$SWITCH='$VALUE' refused before pocketd"
  done
done
: > "$FAKE_LOG"
SERVICE_ID=text-fingerprint-test-reader \
API_NAME=text-fingerprint-test-reader-api \
CARD_FILE="$WORK_DIR/card.json" \
./examples/register.sh beta extra >"$WORK_DIR/out.txt" 2>&1
check "extra CLI argument refused" 1 $?
check_no_pocketd_call "extra CLI argument refused before pocketd"
NETWORK_ARG=beta run_register env DRY_RUN=0 >"$WORK_DIR/exit.txt"
check "DRY_RUN=0 broadcasts normally" 0 "$(cat "$WORK_DIR/exit.txt")"

# 24. Keyring allowlist, gas cap, and flag-like values.
for BACKEND in TEST Os bogus --yes; do
  NETWORK_ARG=beta run_register env KEYRING_BACKEND="$BACKEND" \
    >"$WORK_DIR/exit.txt"
  check "KEYRING_BACKEND=$BACKEND refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_pocketd_call "KEYRING_BACKEND=$BACKEND refused before pocketd"
done
for GAS in 0upokt 5upokt 100upokt 1.5 1pokt -1upokt "1 upokt" upokt; do
  NETWORK_ARG=beta run_register env GAS_PRICES="$GAS" \
    >"$WORK_DIR/exit.txt"
  check "GAS_PRICES=$GAS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_pocketd_call "GAS_PRICES=$GAS refused before pocketd"
done
NETWORK_ARG=beta run_register env GAS_PRICES=4upokt >"$WORK_DIR/exit.txt"
check "GAS_PRICES=4upokt accepted" 0 "$(cat "$WORK_DIR/exit.txt")"
for FLAG_VALUE in POCKETD_HOME POCKETD_NODE CARD_FILE; do
  NETWORK_ARG=beta run_register env "$FLAG_VALUE=--yes" \
    >"$WORK_DIR/exit.txt"
  check "$FLAG_VALUE=--yes refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_pocketd_call "$FLAG_VALUE=--yes refused before pocketd"
done
LONG_KEY="$(printf '%65s' '' | tr ' ' 'k')"
NETWORK_ARG=beta run_register env KEY="$LONG_KEY" >"$WORK_DIR/exit.txt"
check "overlong KEY refused" 1 "$(cat "$WORK_DIR/exit.txt")"
LONG_API="$(printf '%65s' '' | tr ' ' 'a')"
NETWORK_ARG=beta run_register env API_NAME="$LONG_API" \
  >"$WORK_DIR/exit.txt"
check "overlong API_NAME refused" 1 "$(cat "$WORK_DIR/exit.txt")"
NETWORK_ARG=beta run_register env SERVICE_ID=text-fingerprint-your-unique-suffix \
  >"$WORK_DIR/exit.txt"
check "placeholder SERVICE_ID refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "placeholder SERVICE_ID refused before pocketd"
NETWORK_ARG=beta run_register env POCKETD_HOME="" >"$WORK_DIR/exit.txt"
check "set-but-empty POCKETD_HOME refused" 1 "$(cat "$WORK_DIR/exit.txt")"

# 25. Existing-card gate: fake validate-card passes, the gate must still
#     refuse each defect before broadcast.
make_bad_card() {
  # make_bad_card <mode> <output>
  python3 - "$WORK_DIR/card.json" "$1" "$2" <<'PYEOF'
import json
import sys
from pathlib import Path

card = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
mode = sys.argv[2]
if mode == "placeholder":
    card["description"] += " REPLACE_WITH_YOUR_TEXT"
elif mode == "reserved-docs":
    card["docs"] = "https://example.org/docs"
elif mode == "localhost-spec":
    card["specs"][0]["url"] = "https://localhost/openapi.json"
elif mode == "loopback-operator":
    card["serving"]["docs"] = "http://127.0.0.1/operators"
elif mode == "two-identity":
    card["serving"]["healthcheck"].append(
        dict(card["serving"]["healthcheck"][0])
    )
elif mode == "identity-method":
    card["serving"]["healthcheck"][0]["request"]["method"] = "POST"
elif mode == "identity-path":
    card["serving"]["healthcheck"][0]["expect"]["json_path"] = "$.version"
elif mode == "specs-api":
    card["specs"][0]["api"] = "someone-else-api"
elif mode == "future-updated":
    card["updated"] = "2999-01-01"
elif mode == "bad-updated":
    card["updated"] = "2026-13-40"
elif mode == "large":
    card["description"] += " padding" * 200
Path(sys.argv[3]).write_text(json.dumps(card, indent=4) + "\n",
                            encoding="utf-8")
PYEOF
}
for CARD_MODE in placeholder reserved-docs localhost-spec \
  loopback-operator two-identity identity-method identity-path \
  specs-api future-updated bad-updated large; do
  make_bad_card "$CARD_MODE" "$WORK_DIR/bad-$CARD_MODE.json"
  NETWORK_ARG=beta run_register env \
    CARD_FILE="$WORK_DIR/bad-$CARD_MODE.json" >"$WORK_DIR/exit.txt"
  check "card gate $CARD_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "card gate $CARD_MODE broadcast nothing"
done
make_bad_card large "$WORK_DIR/bad-large.json"
NETWORK_ARG=beta run_register env ALLOW_LARGE_CARD=1 \
  CARD_FILE="$WORK_DIR/bad-large.json" >"$WORK_DIR/exit.txt"
check "large card with explicit override registers" \
  0 "$(cat "$WORK_DIR/exit.txt")"

# 26. make-card reserved hosts, future date, size, and output safety.
for RESERVED_URL in \
  "https://foo.localhost/docs" "https://foo.local/docs" \
  "https://foo.invalid/docs" "https://foo.example/docs" \
  "https://foo.test/docs" "https://foo.onion/docs" \
  "https://foo.internal/docs" "https://example.com/docs" \
  "https://example.org/docs" "https://example.net/docs" \
  "https://sub.example.org/docs"; do
  check "make-card refuses $RESERVED_URL" 2 \
    "$(make_card_exit "$RESERVED_URL" "$GOOD_SPEC" \
      "$GOOD_OPERATOR" "2026-12-11")"
done
check "make-card refuses a future updated date" 2 \
  "$(make_card_exit "https://docs.your-domain.com/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2999-01-01")"
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.your-domain.com/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
  --output "$WORK_DIR/card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses unexpected overwrite" 1 $?
printf 'victim\n' > "$WORK_DIR/victim.txt"
ln -sf "$WORK_DIR/victim.txt" "$WORK_DIR/link-card.json"
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.your-domain.com/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
  --force --output "$WORK_DIR/link-card.json" \
  >"$WORK_DIR/out.txt" 2>&1
check "make-card force write over symlink succeeds" 0 $?
if [ "$(cat "$WORK_DIR/victim.txt")" = "victim" ] \
  && [ ! -L "$WORK_DIR/link-card.json" ]; then
  echo "ok: make-card never followed the output symlink"
else
  echo "FAIL: make-card followed the output symlink"
  FAILURES=$((FAILURES + 1))
fi
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.your-domain.com/docs \
  --spec-url https://docs.your-domain.com/openapi.json \
  --operator-docs-url https://docs.your-domain.com/operators \
  --force --output "$WORK_DIR/victim.txt/card.json" \
  >"$WORK_DIR/out.txt" 2>&1
check "make-card invalid output path is a clean error" 1 $?
check_output_not_contains "make-card invalid output shows no traceback" \
  "Traceback"

# 27. Balance pagination and duplicate denoms.
NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE=duplicate-upokt \
  >"$WORK_DIR/exit.txt"
check "duplicate upokt balance refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "duplicate upokt broadcast nothing"
NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE=paginated \
  >"$WORK_DIR/exit.txt"
check "paginated balance followed to the upokt page" \
  0 "$(cat "$WORK_DIR/exit.txt")"
if grep -q -- "--page-key=page2" "$FAKE_LOG"; then
  echo "ok: balance pagination followed next_key"
else
  echo "FAIL: balance pagination never followed next_key"
  FAILURES=$((FAILURES + 1))
fi
NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE=malformed-next-key \
  >"$WORK_DIR/exit.txt"
check "malformed balance next_key refused" 1 "$(cat "$WORK_DIR/exit.txt")"

# 28. Update repricing guard and Mainnet update wording.
FAKE_EXISTING_OWNER="$FAKE_OWNER"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 >"$WORK_DIR/exit.txt"
check "owner update without CONFIRM_UPDATE refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "unconfirmed update broadcast nothing"
check_output_contains "update comparison prints existing and new" \
  "update comparison, existing -> new:"
NETWORK_ARG=main run_register env CONFIRM_MAINNET=1 ALLOW_UPDATE=1 \
  CONFIRM_UPDATE="update text-fingerprint-test-reader" \
  CONFIRM_MAINNET_SPEND="update text-fingerprint-test-reader on mainnet" \
  >"$WORK_DIR/exit.txt"
check "mainnet owner update succeeds with update wording" \
  0 "$(cat "$WORK_DIR/exit.txt")"
FAKE_EXISTING_OWNER=""
export FAKE_EXISTING_OWNER

# 29. Broadcast and query recovery: malformed output never crashes or
#     silently succeeds; malformed query-tx output is retryable.
for BROADCAST_MODE in malformed no-txhash fail; do
  NETWORK_ARG=beta run_register env FAKE_BROADCAST_MODE="$BROADCAST_MODE" \
    >"$WORK_DIR/exit.txt"
  check "broadcast $BROADCAST_MODE exits nonzero" \
    1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_contains "broadcast $BROADCAST_MODE warns against blind retry" \
    "Do not broadcast again blindly"
done
rm -f "$FAKE_LOG.txcount"
NETWORK_ARG=beta run_register env FAKE_TX_MODE=malformed-then-ok \
  >"$WORK_DIR/exit.txt"
check "malformed query-tx output retried to commitment" \
  0 "$(cat "$WORK_DIR/exit.txt")"
rm -f "$FAKE_LOG.txcount"

# 30. Dry-run unsigned transaction never follows a planted symlink.
mkdir -p build
printf 'victim\n' > "$WORK_DIR/unsigned-victim.txt"
ln -sf "$WORK_DIR/unsigned-victim.txt" build/unsigned-tx.json
NETWORK_ARG=beta run_register env DRY_RUN=1 >"$WORK_DIR/exit.txt"
check "dry run with planted unsigned-tx symlink refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
if [ "$(cat "$WORK_DIR/unsigned-victim.txt")" = "victim" ]; then
  echo "ok: dry run never followed the unsigned-tx symlink"
else
  echo "FAIL: dry run followed the unsigned-tx symlink"
  FAILURES=$((FAILURES + 1))
fi
rm -f build/unsigned-tx.json

# 31. verify.sh under PYTHONOPTIMIZE: mismatched owner and compute units
#     must still fail, and a matching record must pass even with hostile
#     inherited backend environment variables.
cat > "$WORK_DIR/pocketd-verify" <<'FAKEEOF'
#!/usr/bin/env bash
case "$*" in
  *"query service show-service"*)
    printf '{"service":{"id":"text-fingerprint-v1","name":"Text Fingerprint","compute_units_per_relay":"%s","owner_address":"%s"}}\n' \
      "${FAKE_VERIFY_UNITS:-500}" \
      "${FAKE_VERIFY_OWNER:-pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2}"
    ;;
  *"query service card"*)
    cat examples/card.json
    ;;
  *)
    echo "fake pocketd: unhandled arguments: $*" >&2
    exit 1
    ;;
esac
FAKEEOF
chmod +x "$WORK_DIR/pocketd-verify"
PYTHONOPTIMIZE=1 FAKE_VERIFY_OWNER="pokt1someoneelse000000000000000000000000000" \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify PYTHONOPTIMIZE mismatched owner fails" 1 $?
PYTHONOPTIMIZE=1 FAKE_VERIFY_UNITS=999 \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify PYTHONOPTIMIZE mismatched compute units fails" 1 $?
PYTHONOPTIMIZE=1 RATE_LIMIT_PER_MINUTE=1 MAX_BODY_BYTES=1 \
MAX_CONCURRENT_REQUESTS=1 SOCKET_TIMEOUT_SECONDS=1 \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify clean backend environment passes" 0 $?
check_output_contains "verify clean environment reached PASS" \
  "PASS: backend, identity, health, fingerprint, and on-chain record verified"

# 32. check-api-name asks for the pagination total.
: > "$FAKE_PAGES_LOG"
FAKE_API_MODE=pages FAKE_CLAIM_API=someone-else-api \
python3 examples/check-api-name.py text-fingerprint-test-reader-api \
  --network beta --page-limit 2 \
  --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
check "check-api-name page-count-total run succeeds" 0 $?
if grep -q -- "--page-count-total" "$FAKE_PAGES_LOG"; then
  echo "ok: check-api-name passes --page-count-total"
else
  echo "FAIL: check-api-name never passes --page-count-total"
  FAILURES=$((FAILURES + 1))
fi

if [ "$FAILURES" -ne 0 ]; then
  echo "FAIL: $FAILURES script test(s) failed"
  exit 1
fi
echo "PASS: all script tests passed"
