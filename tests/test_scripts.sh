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
export FAKE_OWNER="pokt1signeraddress000000000000000000000000"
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
        echo "Error: rpc error: code = NotFound desc = service not found: $SHOW_ID"
        exit 1
        ;;
      *)
        if [ -n "$FAKE_EXISTING_OWNER" ]; then
          printf '{"service":{"id":"%s","name":"Text Fingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
            "$SHOW_ID" "$FAKE_EXISTING_OWNER"
        else
          echo "rpc error: code = NotFound desc = service not found: $SHOW_ID" >&2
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
check_no_broadcast "taken ID broadcast nothing"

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
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 FAKE_BALANCE_UPOKT=2000000 \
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

# 18. make-card URL and date validation.
make_card_exit() {
  # make_card_exit <docs-url> <spec-url> <operator-url> <updated>
  python3 examples/make-card.py \
    --service-id text-fingerprint-test-reader \
    --api-name text-fingerprint-test-reader-api \
    --docs-url "$1" \
    --spec-url "$2" \
    --operator-docs-url "$3" \
    --updated "$4" \
    --output "$WORK_DIR/card-under-test.json" \
    >"$WORK_DIR/out.txt" 2>&1
  echo $?
}
GOOD_SPEC="https://example.org/openapi.json"
GOOD_OPERATOR="https://example.org/operators"
check "make-card refuses bare https://" 2 \
  "$(make_card_exit "https://" "$GOOD_SPEC" "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a space in the URL" 2 \
  "$(make_card_exit "https://exa mple.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a quote injection URL" 2 \
  "$(make_card_exit 'https://example.org/"><script>' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses localhost" 2 \
  "$(make_card_exit "https://localhost/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses URL credentials" 2 \
  "$(make_card_exit "https://user:pass@example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an out of range port" 2 \
  "$(make_card_exit "https://example.org:99999/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a backslash URL" 2 \
  "$(make_card_exit 'https://example.org\docs' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an impossible date" 2 \
  "$(make_card_exit "https://example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-13-40")"
check "make-card refuses a non-date updated value" 2 \
  "$(make_card_exit "https://example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "not-a-date")"
check "make-card refuses a short date format" 2 \
  "$(make_card_exit "https://example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-2-3")"

# 19. The README example card: exact fields, no placeholder, and a size
#     under the 4 KiB audit limit. The updated date is always 10
#     characters, so the size is the same with or without --updated.
python3 examples/make-card.py \
  --service-id text-fingerprint-your-unique-suffix \
  --api-name text-fingerprint-your-unique-suffix-api \
  --docs-url https://example.org/text-fingerprint/docs \
  --spec-url https://example.org/text-fingerprint/openapi/v1/openapi.json \
  --operator-docs-url https://example.org/text-fingerprint/operators \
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
assert card["docs"] == "https://example.org/text-fingerprint/docs"
assert card["specs"][0]["api"] == "text-fingerprint-your-unique-suffix-api"
assert (
    card["specs"][0]["url"]
    == "https://example.org/text-fingerprint/openapi/v1/openapi.json"
)
assert card["serving"]["docs"] == "https://example.org/text-fingerprint/operators"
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

if [ "$FAILURES" -ne 0 ]; then
  echo "FAIL: $FAILURES script test(s) failed"
  exit 1
fi
echo "PASS: all script tests passed"
