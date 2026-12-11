#!/usr/bin/env bash
# Tests for examples/register.sh, examples/verify.sh,
# examples/make-card.py, and examples/check-api-name.py. Fake pocketd
# binaries record their arguments, so no transaction is ever broadcast
# by these tests. Every fake JSON response is pretty-printed across
# multiple lines, the shape real pocketd uses for query output, so the
# suite exercises whole-document parsing, never single-line JSON.
#
# Run from the repo root:
#   bash tests/test_scripts.sh
set -uo pipefail
cd "$(dirname "$0")/.."

FAILURES=0
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export FAKE_LOG="$WORK_DIR/pocketd-args.log"
export FAKE_OWNER="pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp"
export FAKE_EXISTING_OWNER=""

cat > "$WORK_DIR/pocketd" <<'FAKEEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
emit_json() {
  python3 -c 'import json,sys; print(json.dumps(json.loads(sys.stdin.read()), indent=2))'
}
# Replace the CORRUPT marker in otherwise passing JSON with a NUL
# byte or an invalid UTF-8 byte. Shell command substitution would
# strip the NUL and turn the value back into the passing one, so
# only file capture with strict decoding refuses these.
emit_corrupt() {
  CORRUPT_KIND="$1" python3 -c '
import os
import sys

data = sys.stdin.buffer.read()
replacement = b"\x00" if os.environ["CORRUPT_KIND"] == "nul" else b"\xff"
sys.stdout.buffer.write(data.replace(b"CORRUPT", replacement))
'
}
SHOW_ID=""
ADD_SERVICE_ID=""
ADD_SERVICE_NAME=""
ADD_SERVICE_UNITS=""
PREV_ARG=""
ADD_POSITION=0
for ARG in "$@"; do
  if [ "$PREV_ARG" = "show-service" ]; then SHOW_ID="$ARG"; fi
  if [ "$ADD_POSITION" = "1" ]; then ADD_SERVICE_ID="$ARG"; fi
  if [ "$ADD_POSITION" = "2" ]; then ADD_SERVICE_NAME="$ARG"; fi
  if [ "$ADD_POSITION" = "3" ]; then ADD_SERVICE_UNITS="$ARG"; fi
  if [ "$ADD_POSITION" -gt 0 ]; then
    ADD_POSITION=$((ADD_POSITION + 1))
  fi
  if [ "$ARG" = "add-service" ]; then ADD_POSITION=1; fi
  PREV_ARG="$ARG"
done
case "$*" in
  *"tx service validate-card"*)
    echo "valid service card"
    if [ -n "${FAKE_MUTATE_CARD_FILE:-}" ]; then
      printf 'mutated after the gate REPLACE_WITH_GARBAGE\n' \
        > "$FAKE_MUTATE_CARD_FILE"
    fi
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
        printf '{"service":{"id":"%s","name":"Text Fingerprint"}}\n' "$SHOW_ID" | emit_json
        ;;
      missing-id)
        printf '{"service":{"owner_address":"%s"}}\n' "$FAKE_OWNER" | emit_json
        ;;
      wrong-id)
        printf '{"service":{"id":"someone-elses-service","owner_address":"%s"}}\n' \
          "$FAKE_OWNER" | emit_json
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
      notfound-plus-unavailable)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      notfound-plus-warning)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        echo "warning: cache is stale" >&2
        exit 1
        ;;
      warning-plus-notfound)
        echo "warning: cache is stale" >&2
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        exit 1
        ;;
      notfound-duplicate)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        exit 1
        ;;
      notfound-trailing-space)
        printf 'rpc error: code = NotFound desc = service ID not found: "%s" \n' "$SHOW_ID" >&2
        exit 1
        ;;
      notfound-trailing-text)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\" retry later" >&2
        exit 1
        ;;
      notfound-error-prefix)
        echo "Error: rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        exit 1
        ;;
      notfound-wrong-status)
        echo "rpc error: code = NotFound desc = service ID not found: \"$SHOW_ID\"" >&2
        exit 2
        ;;
      notfound-crlf)
        printf 'rpc error: code = NotFound desc = service ID not found: "%s"\r\n' "$SHOW_ID" >&2
        exit 1
        ;;
      duplicate-owner)
        printf '%s\n' '{' '  "service": {' \
          "    \"id\": \"$SHOW_ID\"," \
          '    "name": "Text Fingerprint",' \
          '    "compute_units_per_relay": "500",' \
          '    "owner_address": "pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc",' \
          "    \"owner_address\": \"$FAKE_OWNER\"" \
          '  }' '}'
        ;;
      nul|invalid-utf8)
        printf '{"service":{"id":"%s","name":"TextCORRUPTFingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
          "$SHOW_ID" "$FAKE_OWNER" | emit_corrupt "$FAKE_SHOW_MODE"
        ;;
      stderr-success)
        printf '{"service":{"id":"%s","name":"Text Fingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
          "$SHOW_ID" "$FAKE_OWNER" | emit_json
        echo "warning: cache is stale" >&2
        ;;
      notfound-no-final-newline)
        printf 'rpc error: code = NotFound desc = service ID not found: "%s"' "$SHOW_ID" >&2
        exit 1
        ;;
      *)
        if [ -n "$FAKE_EXISTING_OWNER" ]; then
          printf '{"service":{"id":"%s","name":"Text Fingerprint","compute_units_per_relay":"500","owner_address":"%s"}}\n' \
            "$SHOW_ID" "$FAKE_EXISTING_OWNER" | emit_json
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
        echo '{"params":{}}' | emit_json
        ;;
      garbage)
        echo "not json at all"
        ;;
      bad-amount)
        echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"lots"}}}' | emit_json
        ;;
      duplicate-fee-amount)
        printf '%s\n' '{' '  "params": {' '    "add_service_fee": {' \
          '      "denom": "upokt",' '      "amount": "5",' \
          '      "amount": "1000000000"' '    }' '  }' '}'
        ;;
      nul|invalid-utf8)
        printf '%s\n' '{"params":{"add_service_fee":{"denom":"upokt","amount":"1000000000CORRUPT"}}}' \
          | emit_corrupt "$FAKE_PARAMS_MODE"
        ;;
      large)
        python3 -c '
import json

doc = {
    "params": {
        "add_service_fee": {"denom": "upokt", "amount": "1000000000"},
        "padding": "x" * 300000,
    }
}
print(json.dumps(doc, indent=2))
'
        ;;
      stderr-success)
        echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"1000000000"}}}' | emit_json
        echo "warning: cache is stale" >&2
        ;;
      *)
        echo '{"params":{"add_service_fee":{"denom":"upokt","amount":"1000000000"}}}' | emit_json
        ;;
    esac
    ;;
  *"query bank balances"*)
    case "${FAKE_BALANCE_MODE:-}" in
      malformed)
        echo '{"balances":{},"pagination":{"total":"0"}}' | emit_json
        ;;
      garbage)
        echo "not json at all"
        ;;
      bad-amount)
        echo '{"balances":[{"denom":"upokt","amount":"lots"}],"pagination":{"total":"1"}}' | emit_json
        ;;
      duplicate-upokt)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"},{"denom":"upokt","amount":"5"}],"pagination":{"total":"2"}}' | emit_json
        ;;
      paginated)
        case "$*" in
          *"--page-key="*)
            echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"","total":"2"}}' | emit_json
            ;;
          *)
            echo '{"balances":[{"denom":"umact","amount":"7"}],"pagination":{"next_key":"cGFnZTI=","total":"2"}}' | emit_json
            ;;
        esac
        ;;
      malformed-next-key)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":42,"total":"1"}}' | emit_json
        ;;
      whitespace-next-key)
        echo '{"balances":[{"denom":"umact","amount":"7"}],"pagination":{"next_key":"page 2","total":"2"}}' | emit_json
        ;;
      invalid-base64-next-key)
        echo '{"balances":[{"denom":"umact","amount":"7"}],"pagination":{"next_key":"page2","total":"2"}}' | emit_json
        ;;
      missing-pagination)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}]}' | emit_json
        ;;
      missing-total)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":""}}' | emit_json
        ;;
      total-mismatch)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"","total":"2"}}' | emit_json
        ;;
      total-exceeded)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"},{"denom":"umact","amount":"7"}],"pagination":{"next_key":"","total":"1"}}' | emit_json
        ;;
      total-changes)
        case "$*" in
          *"--page-key="*)
            echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"","total":"3"}}' | emit_json
            ;;
          *)
            echo '{"balances":[{"denom":"umact","amount":"7"}],"pagination":{"next_key":"cGFnZTI=","total":"2"}}' | emit_json
            ;;
        esac
        ;;
      duplicate-total)
        printf '%s\n' '{' '  "balances": [' '    {' \
          '      "denom": "upokt",' '      "amount": "2000000000"' \
          '    }' '  ],' '  "pagination": {' \
          '    "next_key": "",' '    "total": "2",' \
          '    "total": "1"' '  }' '}'
        ;;
      duplicate-amount)
        printf '%s\n' '{' '  "balances": [' '    {' \
          '      "denom": "upokt",' '      "amount": "5",' \
          '      "amount": "2000000000"' '    }' '  ],' \
          '  "pagination": {' '    "next_key": "",' \
          '    "total": "1"' '  }' '}'
        ;;
      nul|invalid-utf8)
        printf '%s\n' '{"balances":[{"denom":"upokt","amount":"2000000000CORRUPT"}],"pagination":{"total":"1"}}' \
          | emit_corrupt "$FAKE_BALANCE_MODE"
        ;;
      stderr-success)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"total":"1"}}' | emit_json
        echo "warning: cache is stale" >&2
        ;;
      huge-numeric-total)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"","total":1234567890123456789}}' | emit_json
        ;;
      next-key-after-total)
        echo '{"balances":[{"denom":"upokt","amount":"2000000000"}],"pagination":{"next_key":"cGFnZTI=","total":"1"}}' | emit_json
        ;;
      *)
        printf '{"balances":[{"denom":"upokt","amount":"%s"}],"pagination":{"total":"1"}}\n' \
          "${FAKE_BALANCE_UPOKT:-2000000000}" | emit_json
        ;;
    esac
    ;;
  *"tx service add-service"*"--generate-only"*)
    case "${FAKE_UNSIGNED_MODE:-}" in
      wrong-service)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"someone-else","name":"%s","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" | emit_json
        ;;
      wrong-name)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"%s","name":"Wrong Name","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_UNITS" | emit_json
        ;;
      wrong-units)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"%s","name":"%s","compute_units_per_relay":"999"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" | emit_json
        ;;
      wrong-type)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgOther","service_id":"%s","name":"%s","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" | emit_json
        ;;
      empty-messages)
        echo '{"body":{"messages":[]}}' | emit_json
        ;;
      two-messages)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"%s","name":"%s","compute_units_per_relay":"%s"},{"@type":"/pocket.service.MsgAddService","service_id":"%s","name":"%s","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" | emit_json
        ;;
      duplicate-keys)
        printf '%s\n' '{' '  "body": {' '    "messages": [' '      {' \
          '        "@type": "/pocket.service.MsgAddService",' \
          '        "service_id": "someone-else",' \
          "        \"service_id\": \"$ADD_SERVICE_ID\"," \
          "        \"name\": \"$ADD_SERVICE_NAME\"," \
          "        \"compute_units_per_relay\": \"$ADD_SERVICE_UNITS\"" \
          '      }' '    ]' '  }' '}'
        ;;
      nul|invalid-utf8)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"%sCORRUPT","name":"%s","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" \
          | emit_corrupt "$FAKE_UNSIGNED_MODE"
        ;;
      fail)
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      *)
        printf '{"body":{"messages":[{"@type":"/pocket.service.MsgAddService","service_id":"%s","name":"%s","compute_units_per_relay":"%s"}]}}\n' \
          "$ADD_SERVICE_ID" "$ADD_SERVICE_NAME" "$ADD_SERVICE_UNITS" | emit_json
        ;;
    esac
    ;;
  *"tx service add-service"*)
    case "${FAKE_BROADCAST_MODE:-}" in
      malformed)
        echo 'not json at all'
        ;;
      no-txhash)
        echo '{"height":"0","code":0}' | emit_json
        ;;
      lowercase-txhash)
        echo '{"height":"0","txhash":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","code":0}' | emit_json
        ;;
      short-txhash)
        echo '{"height":"0","txhash":"ABC123","code":0}' | emit_json
        ;;
      nonhex-txhash)
        echo '{"height":"0","txhash":"GGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGGG","code":0}' | emit_json
        ;;
      numeric-txhash)
        echo '{"height":"0","txhash":42,"code":0}' | emit_json
        ;;
      duplicate-txhash)
        printf '%s\n' '{' '  "height": "0",' \
          '  "txhash": "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",' \
          '  "txhash": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",' \
          '  "code": 0' '}'
        ;;
      nul|invalid-utf8)
        printf '{"height":"0","txhash":"%sCORRUPTA","code":0}\n' \
          "$(printf '%63s' '' | tr ' ' 'A')" \
          | emit_corrupt "$FAKE_BROADCAST_MODE"
        ;;
      nonzero-code)
        echo '{"height":"0","txhash":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","code":7,"raw_log":"check failed"}' | emit_json
        ;;
      fail)
        echo "rpc error: code = Unavailable desc = connection refused" >&2
        exit 1
        ;;
      *)
        echo '{"height":"0","txhash":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","code":0}' | emit_json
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
        echo '{"height":' | emit_json
      else
        echo '{"height":"123","txhash":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","code":0}' | emit_json
      fi
    else
      FAKE_TX_MODE="${FAKE_TX_MODE:-ok}" python3 -c '
import json
import os
import sys

mode = os.environ["FAKE_TX_MODE"]
txhash = "A" * 64
doc = {"height": "123", "txhash": txhash, "code": 0}
if mode == "ok":
    pass
elif mode == "string-code-int-height":
    doc = {"height": 123, "txhash": txhash, "code": "0"}
elif mode == "missing-code":
    doc.pop("code")
elif mode == "null-code":
    doc["code"] = None
elif mode == "bool-code":
    doc["code"] = False
elif mode == "fractional-code":
    doc["code"] = 0.0
elif mode == "fractional-string-code":
    doc["code"] = "0.0"
elif mode == "negative-code":
    doc["code"] = -1
elif mode == "nonnumeric-code":
    doc["code"] = "zero"
elif mode == "missing-height":
    doc.pop("height")
elif mode == "null-height":
    doc["height"] = None
elif mode == "bool-height":
    doc["height"] = True
elif mode == "fractional-height":
    doc["height"] = 123.0
elif mode == "fractional-string-height":
    doc["height"] = "123.0"
elif mode == "negative-height":
    doc["height"] = -123
elif mode == "zero-height":
    doc["height"] = "0"
elif mode == "nonnumeric-height":
    doc["height"] = "soon"
elif mode == "malformed-txhash":
    doc["txhash"] = "ABC123"
elif mode == "lowercase-txhash":
    doc["txhash"] = "a" * 64
elif mode == "mismatched-txhash":
    doc["txhash"] = "B" * 64
elif mode == "missing-txhash":
    doc.pop("txhash")
elif mode == "duplicate-code":
    print(chr(10).join([
        "{",
        "  \"height\": \"123\",",
        "  \"txhash\": \"" + txhash + "\",",
        "  \"code\": 1,",
        "  \"code\": 0",
        "}",
    ]))
    raise SystemExit(0)
elif mode == "duplicate-height":
    print(chr(10).join([
        "{",
        "  \"height\": \"0\",",
        "  \"height\": \"123\",",
        "  \"txhash\": \"" + txhash + "\",",
        "  \"code\": 0",
        "}",
    ]))
    raise SystemExit(0)
elif mode == "huge-numeric-height":
    doc["height"] = 1234567890123456789
elif mode == "huge-string-height":
    doc["height"] = "1234567890123456789"
elif mode in ("nul", "invalid-utf8"):
    replacement = b"\x00" if mode == "nul" else b"\xff"
    payload = (
        b"{\"height\": \"12CORRUPT3\", \"txhash\": \""
        + txhash.encode("ascii")
        + b"\", \"code\": 0}\n"
    )
    sys.stdout.buffer.write(payload.replace(b"CORRUPT", replacement))
    raise SystemExit(0)
elif mode == "stderr-success":
    print("warning: cache is stale", file=sys.stderr)
else:
    raise SystemExit(f"unknown FAKE_TX_MODE {mode}")
print(json.dumps(doc, indent=2))
'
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
        json.dumps({"apis": apis}, indent=2).encode("utf-8")
    ).decode("ascii")


if mode in ("nul", "invalid-utf8"):
    replacement = b"\x00" if mode == "nul" else b"\xff"
    payload = (
        b'{"service": [], "pagination": {"total": "0CORRUPT", '
        b'"next_key": ""}}\n'
    )
    sys.stdout.buffer.write(payload.replace(b"CORRUPT", replacement))
    sys.exit(0)
if mode == "top-malformed":
    print(json.dumps({"service": {}}, indent=2))
    sys.exit(0)
if mode == "missing-pagination":
    print(json.dumps({"service": []}, indent=2))
    sys.exit(0)
if mode == "missing-total":
    print(
        json.dumps(
            {
                "service": [],
                "pagination": {"next_key": ""},
            },
            indent=2,
        )
    )
    sys.exit(0)
if mode == "bad-total":
    print(
        json.dumps(
            {
                "service": [],
                "pagination": {"total": "lots", "next_key": ""},
            },
            indent=2,
        )
    )
    sys.exit(0)
if mode == "duplicate-total":
    print(
        "{\n"
        '  "service": [],\n'
        '  "pagination": {\n'
        '    "next_key": "",\n'
        '    "total": "5",\n'
        '    "total": "0"\n'
        "  }\n"
        "}"
    )
    sys.exit(0)
if mode == "stderr-success":
    print("warning: cache is stale", file=sys.stderr)
    print(
        json.dumps(
            {
                "service": [],
                "pagination": {"total": "0", "next_key": ""},
            },
            indent=2,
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
                    json.dumps({"schema": "x"}, indent=2).encode("utf-8")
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
        },
        indent=2,
    )
)
FAKEEOF
chmod +x "$WORK_DIR/pocketd-pages"

# A generated card for the fake registrations.
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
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
FAKE_EXISTING_OWNER="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc"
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

# 11. The sole exact NotFound line on stderr counts as free, with or
#     without a final newline. The same line on stdout never does.
NETWORK_ARG=beta run_register env FAKE_SHOW_MODE=notfound-stdout \
  >"$WORK_DIR/exit.txt"
check "NotFound on stdout refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "NotFound on stdout broadcast nothing"
check_output_not_contains "NotFound on stdout does not announce free" \
  "service ID text-fingerprint-test-reader is free on"
NETWORK_ARG=beta run_register env FAKE_SHOW_MODE=notfound-no-final-newline \
  >"$WORK_DIR/exit.txt"
check "sole NotFound without final newline registers" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_output_contains "sole NotFound announces a free ID" "is free on beta"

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
NETWORK_ARG=beta run_register env COMPUTE_UNITS= >"$WORK_DIR/exit.txt"
check "set-but-empty COMPUTE_UNITS refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call "set-but-empty COMPUTE_UNITS refused before pocketd"
check_output_contains "set-but-empty COMPUTE_UNITS named" \
  "COMPUTE_UNITS is set but empty"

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
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses http docs URL" 2 $?
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name "Bad_API" \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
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
GOOD_SPEC="https://docs.fingerprint-docs.dev/openapi.json"
GOOD_OPERATOR="https://docs.fingerprint-docs.dev/operators"
check "make-card refuses bare https://" 2 \
  "$(make_card_exit "https://" "$GOOD_SPEC" "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a space in the URL" 2 \
  "$(make_card_exit "https://exa mple.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a quote injection URL" 2 \
  "$(make_card_exit 'https://docs.fingerprint-docs.dev/"><script>' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses localhost" 2 \
  "$(make_card_exit "https://localhost/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses URL credentials" 2 \
  "$(make_card_exit "https://user:pass@example.org/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an out of range port" 2 \
  "$(make_card_exit "https://docs.fingerprint-docs.dev:99999/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses a backslash URL" 2 \
  "$(make_card_exit 'https://docs.fingerprint-docs.dev\docs' "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-12-11")"
check "make-card refuses an impossible date" 2 \
  "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-13-40")"
check "make-card refuses a non-date updated value" 2 \
  "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "not-a-date")"
check "make-card refuses a short date format" 2 \
  "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2026-2-3")"

# 19. A generated reader card with a non-placeholder ID, API name,
#     and example public domain: expected fields, no placeholder, and
#     a size under the 4 KiB Service Audit limit. The updated date is
#     always 10 characters, so the size is the same with or without
#     --updated.
python3 examples/make-card.py \
  --service-id text-fingerprint-reader-example \
  --api-name text-fingerprint-reader-example-api \
  --docs-url https://docs.fingerprint-docs.dev/text-fingerprint/docs \
  --spec-url https://docs.fingerprint-docs.dev/text-fingerprint/openapi/v1.0.0/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/text-fingerprint/operators \
  --updated 2026-12-11 \
  --output "$WORK_DIR/readme-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card generated example succeeds" 0 $?
python3 - "$WORK_DIR/readme-card.json" <<'PYEOF'
import json
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
raw = path.read_bytes()
card = json.loads(raw.decode("utf-8"))
assert 0 < len(raw) < 4096, f"card is {len(raw)} bytes"
assert card["apis"] == ["text-fingerprint-reader-example-api"]
assert card["docs"] == "https://docs.fingerprint-docs.dev/text-fingerprint/docs"
assert card["specs"][0]["api"] == "text-fingerprint-reader-example-api"
assert (
    card["specs"][0]["url"]
    == "https://docs.fingerprint-docs.dev/text-fingerprint/openapi/v1.0.0/openapi.json"
)
assert card["serving"]["docs"] == "https://docs.fingerprint-docs.dev/text-fingerprint/operators"
assert card["updated"] == "2026-12-11"
identity = [
    probe
    for probe in card["serving"]["healthcheck"]
    if probe["request"]["path"] == "/v1/version"
]
assert identity[0]["expect"]["matches"] == (
    "^text-fingerprint-reader-example$"
)
assert not re.search(rb"__[A-Za-z0-9_]+__", raw)
assert raw.endswith(b"\n")
PYEOF
check "make-card generated example fields exact and size under 4 KiB" 0 $?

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
  top-malformed bad-total missing-pagination missing-total; do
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
  cache-warning-unavailable notfound-plus-unavailable \
  notfound-plus-warning warning-plus-notfound notfound-duplicate \
  notfound-trailing-space notfound-trailing-text notfound-error-prefix \
  notfound-wrong-status; do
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
elif mode == "your-domain-docs":
    card["docs"] = "https://docs.your-domain.com/docs"
elif mode == "your-domain-spec":
    card["specs"][0]["url"] = "https://your-domain.com/openapi.json"
elif mode == "your-domain-operator":
    card["serving"]["docs"] = "https://ops.your-domain.com/operators"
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
elif mode == "encoded-placeholder":
    card["description"] += " https://docs.fingerprint-docs.dev/%79our-domain.com"
elif mode == "double-encoded-placeholder":
    card["description"] += " %252579our-domain.org"
elif mode == "triple-encoded-placeholder":
    card["description"] += " %25252579our-domain.net"
elif mode == "your-domain-org-docs":
    card["docs"] = "https://docs.your-domain.org/docs"
elif mode == "schema-missing":
    del card["schema"]
elif mode == "schema-wrong":
    card["schema"] = "pocket-service-card/v2"
elif mode == "rpc-types-missing":
    del card["rpc_types"]
elif mode == "rpc-types-empty":
    card["rpc_types"] = []
elif mode == "rpc-types-wrong":
    card["rpc_types"][0]["type"] = "GRPC"
elif mode == "description-missing":
    del card["description"]
elif mode == "access-missing":
    del card["access"]
elif mode == "results-missing":
    del card["results"]
elif mode == "serving-backend-missing":
    del card["serving"]["backend"]
elif mode == "implementations-empty":
    card["serving"]["implementations"] = []
elif mode == "min-ram-missing":
    del card["serving"]["min_ram_gb"]
elif mode == "specs-kind-wrong":
    card["specs"][0]["kind"] = "graphql"
Path(sys.argv[3]).write_text(json.dumps(card, indent=4) + "\n",
                            encoding="utf-8")
PYEOF
}
for CARD_MODE in placeholder reserved-docs your-domain-docs \
  your-domain-spec your-domain-operator localhost-spec \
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
  "https://sub.example.org/docs" "https://your-domain.com/docs" \
  "https://docs.your-domain.com/docs"; do
  check "make-card refuses $RESERVED_URL" 2 \
    "$(make_card_exit "$RESERVED_URL" "$GOOD_SPEC" \
      "$GOOD_OPERATOR" "2026-12-11")"
done
check "make-card refuses a future updated date" 2 \
  "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" "$GOOD_SPEC" \
    "$GOOD_OPERATOR" "2999-01-01")"
python3 examples/make-card.py \
  --service-id text-fingerprint-your-unique-suffix \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url "$GOOD_SPEC" \
  --operator-docs-url "$GOOD_OPERATOR" \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses placeholder service ID" 2 $?
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-your-unique-suffix-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url "$GOOD_SPEC" \
  --operator-docs-url "$GOOD_OPERATOR" \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses placeholder API name" 2 $?
python3 - <<'PYEOF'
import datetime
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "make_card", Path("examples/make-card.py")
)
make_card = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_card)


class Parser:
    @staticmethod
    def error(message):
        raise ValueError(message)


fixed_utc_today = datetime.date(2026, 12, 11)
assert make_card.validate_updated(
    Parser, "2026-12-11", today=fixed_utc_today
) == "2026-12-11"
try:
    make_card.validate_updated(
        Parser, "2026-12-12", today=fixed_utc_today
    )
except ValueError as exc:
    assert "current UTC date" in str(exc), exc
else:
    raise AssertionError("future UTC date was accepted")
print("ok: make-card future-date check is UTC explicit")
PYEOF
check "make-card UTC date check" 0 $?
mkdir -p "$WORK_DIR/real-parent"
ln -s "$WORK_DIR/real-parent" "$WORK_DIR/link-parent"
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url "$GOOD_SPEC" \
  --operator-docs-url "$GOOD_OPERATOR" \
  --force --output "$WORK_DIR/link-parent/card.json" \
  >"$WORK_DIR/out.txt" 2>&1
check "make-card documented parent symlink write succeeds" 0 $?
if [ -f "$WORK_DIR/real-parent/card.json" ]; then
  echo "ok: make-card follows a parent directory symlink as documented"
else
  echo "FAIL: make-card parent symlink target has no card"
  FAILURES=$((FAILURES + 1))
fi
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
  --output "$WORK_DIR/card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses unexpected overwrite" 1 $?
printf 'victim\n' > "$WORK_DIR/victim.txt"
ln -sf "$WORK_DIR/victim.txt" "$WORK_DIR/link-card.json"
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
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
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url https://docs.fingerprint-docs.dev/openapi.json \
  --operator-docs-url https://docs.fingerprint-docs.dev/operators \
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
if grep -q -- "--page-key=cGFnZTI=" "$FAKE_LOG"; then
  echo "ok: balance pagination followed next_key"
else
  echo "FAIL: balance pagination never followed next_key"
  FAILURES=$((FAILURES + 1))
fi
NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE=malformed-next-key \
  >"$WORK_DIR/exit.txt"
check "malformed balance next_key refused" 1 "$(cat "$WORK_DIR/exit.txt")"
for BALANCE_MODE in whitespace-next-key invalid-base64-next-key \
  missing-pagination missing-total total-mismatch total-exceeded \
  total-changes next-key-after-total; do
  NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE="$BALANCE_MODE" \
    >"$WORK_DIR/exit.txt"
  check "balance $BALANCE_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "balance $BALANCE_MODE broadcast nothing"
done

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
for BROADCAST_MODE in malformed no-txhash lowercase-txhash \
  short-txhash nonhex-txhash numeric-txhash fail; do
  NETWORK_ARG=beta run_register env FAKE_BROADCAST_MODE="$BROADCAST_MODE" \
    >"$WORK_DIR/exit.txt"
  check "broadcast $BROADCAST_MODE exits nonzero" \
    1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_contains "broadcast $BROADCAST_MODE warns against blind retry" \
    "Do not broadcast again blindly"
  if grep -q "query tx" "$FAKE_LOG"; then
    echo "FAIL: broadcast $BROADCAST_MODE still polled query tx"
    FAILURES=$((FAILURES + 1))
  else
    echo "ok: broadcast $BROADCAST_MODE never polled a malformed txhash"
  fi
done
rm -f "$FAKE_LOG.txcount"
NETWORK_ARG=beta run_register env FAKE_TX_MODE=malformed-then-ok \
  TX_POLL_INTERVAL_SECONDS=0 >"$WORK_DIR/exit.txt"
check "malformed query-tx output retried to commitment" \
  0 "$(cat "$WORK_DIR/exit.txt")"
rm -f "$FAKE_LOG.txcount"
NETWORK_ARG=beta run_register env FAKE_TX_MODE=string-code-int-height \
  >"$WORK_DIR/exit.txt"
check "strict integer string code and integer height commit" \
  0 "$(cat "$WORK_DIR/exit.txt")"
for TX_MODE in missing-code null-code bool-code fractional-code \
  fractional-string-code negative-code nonnumeric-code missing-height \
  null-height bool-height fractional-height fractional-string-height \
  negative-height zero-height nonnumeric-height malformed-txhash \
  lowercase-txhash mismatched-txhash missing-txhash; do
  NETWORK_ARG=beta run_register env FAKE_TX_MODE="$TX_MODE" \
    TX_POLL_ATTEMPTS=2 TX_POLL_INTERVAL_SECONDS=0 \
    >"$WORK_DIR/exit.txt"
  check "query tx $TX_MODE never commits" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_not_contains "query tx $TX_MODE prints no commitment" \
    "committed: code 0"
  check_output_contains "query tx $TX_MODE fails closed" \
    "Malformed query output never counts as commitment"
done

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
#     must still fail, and a matching record must pass even with
#     conflicting inherited backend environment variables.
cat > "$WORK_DIR/pocketd-verify" <<'FAKEEOF'
#!/usr/bin/env bash
case "$*" in
  *"query service show-service"*)
    if [ "${FAKE_VERIFY_MODE:-}" = "show-nul" ] \
      || [ "${FAKE_VERIFY_MODE:-}" = "show-invalid-utf8" ]; then
      CORRUPT_KIND=nul
      if [ "$FAKE_VERIFY_MODE" = "show-invalid-utf8" ]; then
        CORRUPT_KIND=invalid-utf8
      fi
      printf '%s\n' '{' '  "service": {' \
        '    "id": "text-fingerprint-v1",' \
        '    "name": "TextCORRUPTFingerprint",' \
        '    "compute_units_per_relay": "500",' \
        '    "owner_address": "pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2"' \
        '  }' '}' | CORRUPT_KIND="$CORRUPT_KIND" python3 -c '
import os
import sys

data = sys.stdin.buffer.read()
replacement = b"\x00" if os.environ["CORRUPT_KIND"] == "nul" else b"\xff"
sys.stdout.buffer.write(data.replace(b"CORRUPT", replacement))
'
    elif [ "${FAKE_VERIFY_MODE:-}" = "duplicate-owner" ]; then
      printf '%s\n' '{' '  "service": {' \
        '    "id": "text-fingerprint-v1",' \
        '    "name": "Text Fingerprint",' \
        '    "compute_units_per_relay": "500",' \
        '    "owner_address": "pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc",' \
        '    "owner_address": "pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2"' \
        '  }' '}'
    else
      printf '%s\n' '{' '  "service": {' \
        '    "id": "text-fingerprint-v1",' \
        '    "name": "Text Fingerprint",' \
        "    \"compute_units_per_relay\": \"${FAKE_VERIFY_UNITS:-500}\", " \
        "    \"owner_address\": \"${FAKE_VERIFY_OWNER:-pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2}\"" \
        '  }' '}'
      if [ "${FAKE_VERIFY_MODE:-}" = "show-stderr" ]; then
        echo "warning: cache is stale" >&2
      fi
    fi
    ;;
  *"query service card"*)
    case "${FAKE_VERIFY_MODE:-}" in
      card-duplicate)
        printf '%s\n' '{"schema": "pocket-service-card/v1",' \
          ' "schema": "pocket-service-card/v1"}'
        ;;
      card-not-json)
        echo "not json at all"
        ;;
      card-nul|card-invalid-utf8)
        CORRUPT_KIND=nul
        if [ "$FAKE_VERIFY_MODE" = "card-invalid-utf8" ]; then
          CORRUPT_KIND=invalid-utf8
        fi
        printf '{"schema": "pocket-service-card/v1CORRUPT"}\n' \
          | CORRUPT_KIND="$CORRUPT_KIND" python3 -c '
import os
import sys

data = sys.stdin.buffer.read()
replacement = b"\x00" if os.environ["CORRUPT_KIND"] == "nul" else b"\xff"
sys.stdout.buffer.write(data.replace(b"CORRUPT", replacement))
'
        ;;
      *)
        cat examples/card.json
        ;;
    esac
    if [ "${FAKE_VERIFY_MODE:-}" = "card-stderr" ]; then
      echo "warning: cache is stale" >&2
    fi
    ;;
  *)
    echo "fake pocketd: unhandled arguments: $*" >&2
    exit 1
    ;;
esac
FAKEEOF
chmod +x "$WORK_DIR/pocketd-verify"
PYTHONOPTIMIZE=1 FAKE_VERIFY_OWNER="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc" \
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

# 33. Bech32 checksum validation for signer and existing owner.
NETWORK_ARG=beta run_register env \
  FAKE_OWNER="pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdq" \
  >"$WORK_DIR/exit.txt"
check "signer with bad bech32 checksum refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "bad signer checksum broadcast nothing"
check_output_contains "bad signer checksum named" "correct checksum"
FAKE_EXISTING_OWNER="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cd"
export FAKE_EXISTING_OWNER
NETWORK_ARG=beta run_register env ALLOW_UPDATE=1 \
  CONFIRM_UPDATE="update text-fingerprint-test-reader" \
  >"$WORK_DIR/exit.txt"
check "existing owner with bad bech32 checksum refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "bad owner checksum broadcast nothing"
FAKE_EXISTING_OWNER=""
export FAKE_EXISTING_OWNER
SERVICE_ID=text-fingerprint-test-reader \
EXPECTED_OWNER="pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdq" \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify expected owner bad checksum fails" 1 $?
check_output_contains "verify bad owner checksum named" "correct checksum"

# 34. verify.sh service ID length and fixed backend version.
LONG_SERVICE_ID="$(printf '%43s' '' | tr ' ' 'a')"
SERVICE_ID="$LONG_SERVICE_ID" \
EXPECTED_OWNER="pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp" \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify overlong SERVICE_ID fails" 1 $?
check_output_contains "verify overlong SERVICE_ID named" \
  "SERVICE_ID is longer than 42 characters"
EXPECTED_VERSION=9.9.9 \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify ignores EXPECTED_VERSION override" 0 $?
check_output_contains "verify fixed version still passes" \
  "identity ok: text-fingerprint-v1 0.2.0"

# 35. Deploy placeholder check: Caddyfile.example is searched, a
#     your-domain hostname cannot pass, missing files fail, grep
#     errors fail, and a fully substituted copy passes.
DEPLOY_TEST_DIR="$WORK_DIR/deploy-check"
mkdir -p "$DEPLOY_TEST_DIR"
cp examples/deploy/* "$DEPLOY_TEST_DIR/"
python3 - "$DEPLOY_TEST_DIR" <<'PYEOF'
import sys
from pathlib import Path

root = Path(sys.argv[1])
replacements = {
    "REPLACE_WITH_YOUR_SERVICE_ID": "text-fingerprint-reader-example",
    "REPLACE_WITH_OWNER_ADDRESS": (
        "pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp"
    ),
    "REPLACE_WITH_OPERATOR_ADDRESS": (
        "pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc"
    ),
    "relay.example.org": "relay.your-domain.com",
}
for path in root.iterdir():
    if path.name == "supplier-keys.example.yaml":
        continue
    text = path.read_text(encoding="utf-8")
    for old, new in replacements.items():
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")
PYEOF
"$DEPLOY_TEST_DIR/check-placeholders.sh" >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses relay.your-domain.com in Caddyfile" 1 $?
check_output_contains "deploy check names Caddyfile.example" \
  "Caddyfile.example"
check_output_not_contains "deploy check never passes your-domain" \
  "no placeholders left"
python3 - "$DEPLOY_TEST_DIR" <<'PYEOF'
import sys
from pathlib import Path

root = Path(sys.argv[1])
for path in root.iterdir():
    if path.name == "supplier-keys.example.yaml":
        continue
    text = path.read_text(encoding="utf-8")
    path.write_text(
        text.replace(
            "relay.your-domain.com", "relay.fingerprint-docs.dev"
        ),
        encoding="utf-8",
    )
PYEOF
"$DEPLOY_TEST_DIR/check-placeholders.sh" >"$WORK_DIR/out.txt" 2>&1
check "deploy check passes substituted files" 0 $?
check_output_contains "deploy check prints no placeholders left" \
  "no placeholders left"
rm "$DEPLOY_TEST_DIR/Caddyfile.example"
"$DEPLOY_TEST_DIR/check-placeholders.sh" >"$WORK_DIR/out.txt" 2>&1
check "deploy check missing Caddyfile.example fails" 2 $?
check_output_contains "deploy check missing file named" \
  "expected deployment file Caddyfile.example is missing"
cp examples/deploy/Caddyfile.example "$DEPLOY_TEST_DIR/Caddyfile.example"
python3 - "$DEPLOY_TEST_DIR/Caddyfile.example" <<'PYEOF'
import sys
from pathlib import Path

path = Path(sys.argv[1])
path.write_text(
    path.read_text(encoding="utf-8").replace(
        "relay.example.org", "relay.fingerprint-docs.dev"
    ),
    encoding="utf-8",
)
PYEOF
mkdir -p "$WORK_DIR/fake-grep-bin"
cat > "$WORK_DIR/fake-grep-bin/grep" <<'FAKEEOF'
#!/usr/bin/env bash
echo "fake grep: simulated read error" >&2
exit 2
FAKEEOF
chmod +x "$WORK_DIR/fake-grep-bin/grep"
PATH="$WORK_DIR/fake-grep-bin:$PATH" \
  "$DEPLOY_TEST_DIR/check-placeholders.sh" >"$WORK_DIR/out.txt" 2>&1
check "deploy check grep error fails closed" 2 $?
check_output_contains "deploy grep error is named as a check failure" \
  "placeholder check failed with grep exit 2"
check_output_not_contains "deploy grep error never passes" \
  "no placeholders left"

# 36. Pretty-printed pocketd output. Real pocketd pretty-prints query
#     JSON across many lines. The fake does the same for every
#     response, so a passing registration here exercises
#     whole-document parsing.
#     First prove the fake shape itself is multi-line.
FAKE_BALANCE_LINES="$("$POCKETD_BIN" query bank balances \
  "$FAKE_OWNER" --network=beta -o json | wc -l | tr -d ' ')"
if [ "$FAKE_BALANCE_LINES" -gt 1 ]; then
  echo "ok: fake pocketd balance output is pretty-printed multi-line JSON"
else
  echo "FAIL: fake pocketd balance output collapsed to one line"
  FAILURES=$((FAILURES + 1))
fi
NETWORK_ARG=beta run_register env >"$WORK_DIR/exit.txt"
check "pretty-printed balance registration succeeds" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_output_contains "pretty balance announced before broadcast" \
  "signer balance 2000000000 upokt"
NETWORK_ARG=beta run_register env DRY_RUN=1 FAKE_BALANCE_MODE=paginated \
  >"$WORK_DIR/exit.txt"
check "pretty-printed paginated balance dry run succeeds" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "pretty paginated dry run broadcast nothing"
rm -f build/unsigned-tx.json

# Duplicate JSON keys fail closed on every surface. The second value is
# the one a lenient parser would keep, and it is the passing value, so
# only strict duplicate rejection refuses these.
NETWORK_ARG=beta run_register env FAKE_SHOW_MODE=duplicate-owner \
  >"$WORK_DIR/exit.txt"
check "duplicate show-service owner refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "duplicate show-service owner broadcast nothing"
check_output_not_contains "duplicate owner does not announce a free ID" \
  "service ID text-fingerprint-test-reader is free on"
for BALANCE_MODE in duplicate-total duplicate-amount huge-numeric-total; do
  NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE="$BALANCE_MODE" \
    >"$WORK_DIR/exit.txt"
  check "balance $BALANCE_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "balance $BALANCE_MODE broadcast nothing"
done
NETWORK_ARG=beta run_register env FAKE_PARAMS_MODE=duplicate-fee-amount \
  >"$WORK_DIR/exit.txt"
check "duplicate add_service_fee amount refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "duplicate fee amount broadcast nothing"
NETWORK_ARG=beta run_register env FAKE_BROADCAST_MODE=duplicate-txhash \
  >"$WORK_DIR/exit.txt"
check "duplicate broadcast txhash refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_output_contains "duplicate txhash warns against blind retry" \
  "Do not broadcast again blindly"
if grep -q "query tx" "$FAKE_LOG"; then
  echo "FAIL: duplicate broadcast txhash still polled query tx"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: duplicate broadcast txhash never polled query tx"
fi
for TX_MODE in duplicate-code duplicate-height huge-numeric-height \
  huge-string-height stderr-success; do
  NETWORK_ARG=beta run_register env FAKE_TX_MODE="$TX_MODE" \
    TX_POLL_ATTEMPTS=2 TX_POLL_INTERVAL_SECONDS=0 \
    >"$WORK_DIR/exit.txt"
  check "query tx $TX_MODE never commits" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_not_contains "query tx $TX_MODE prints no commitment" \
    "committed: code 0"
done
for API_MODE in duplicate-total stderr-success; do
  FAKE_API_MODE="$API_MODE" \
  python3 examples/check-api-name.py text-fingerprint-test-reader-api \
    --network beta --page-limit 2 \
    --pocketd "$WORK_DIR/pocketd-pages" >"$WORK_DIR/out.txt" 2>&1
  check "check-api-name $API_MODE exits 2" 2 $?
  check_output_not_contains "check-api-name $API_MODE never reports free" \
    "is free to claim"
done
FAKE_VERIFY_MODE=duplicate-owner \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify duplicate owner fails" 1 $?
check_output_not_contains "verify duplicate owner never reaches PASS" \
  "PASS: backend"

# Stderr on a successful pocketd query fails closed everywhere.
NETWORK_ARG=beta run_register env FAKE_PARAMS_MODE=stderr-success \
  >"$WORK_DIR/exit.txt"
check "params stderr on success refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "params stderr broadcast nothing"
NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE=stderr-success \
  >"$WORK_DIR/exit.txt"
check "balance stderr on success refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "balance stderr broadcast nothing"
for VERIFY_MODE in show-stderr card-stderr; do
  FAKE_VERIFY_MODE="$VERIFY_MODE" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify $VERIFY_MODE fails" 1 $?
  check_output_not_contains "verify $VERIFY_MODE never reaches PASS" \
    "PASS: backend"
done

# A CRLF-terminated NotFound line is refused, never read as free.
NETWORK_ARG=beta run_register env FAKE_SHOW_MODE=notfound-crlf \
  >"$WORK_DIR/exit.txt"
check "CRLF NotFound refused" 1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "CRLF NotFound broadcast nothing"
check_output_not_contains "CRLF NotFound does not announce a free ID" \
  "service ID text-fingerprint-test-reader is free on"

# Broadcast code is ignored; query tx is the sole commitment authority.
NETWORK_ARG=beta run_register env FAKE_BROADCAST_MODE=nonzero-code \
  >"$WORK_DIR/exit.txt"
check "nonzero broadcast code commits only through query tx" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_output_contains "query tx commitment printed" "committed: code 0"

# verify.sh preflight follows the register.sh rules.
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh extra \
  >"$WORK_DIR/out.txt" 2>&1
check "verify extra CLI argument refused" 1 $?
check_output_contains "verify extra argument named" \
  "verify.sh takes no arguments"
for EMPTY_VAR in SERVICE_ID SERVICE_NAME EXPECTED_OWNER COMPUTE_UNITS \
  NETWORK PORT CARD_FILE POCKETD_BIN POCKETD_NODE \
  POCKETD_TIMEOUT_SECONDS; do
  env POCKETD_BIN="$WORK_DIR/pocketd-verify" "$EMPTY_VAR=" \
    ./examples/verify.sh >"$WORK_DIR/out.txt" 2>&1
  check "verify set-but-empty $EMPTY_VAR refused" 1 $?
  check_output_contains "verify set-but-empty $EMPTY_VAR named" \
    "$EMPTY_VAR is set but empty"
done
for BAD_UNITS in 0 1048577 99999999999999999999999; do
  COMPUTE_UNITS="$BAD_UNITS" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify COMPUTE_UNITS=$BAD_UNITS refused" 1 $?
  check_output_contains "verify COMPUTE_UNITS=$BAD_UNITS range named" \
    "COMPUTE_UNITS must be an integer from 1 to 1048576"
done

# Shared rules across tools: one API name length, one placeholder rule
# set, including case variants and URL path content.
LONG_API_65="$(printf '%65s' '' | tr ' ' 'a')"
python3 examples/make-card.py \
  --service-id text-fingerprint-test-reader \
  --api-name "$LONG_API_65" \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url "$GOOD_SPEC" \
  --operator-docs-url "$GOOD_OPERATOR" \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses 65 character API name" 2 $?
FAKE_API_MODE=pages FAKE_CLAIM_API=someone-else-api \
python3 examples/check-api-name.py "$LONG_API_65" \
  --network beta --pocketd "$WORK_DIR/pocketd-pages" \
  >"$WORK_DIR/out.txt" 2>&1
check "check-api-name refuses 65 character API name" 2 $?
check_output_not_contains "check-api-name overlong name never free" \
  "is free to claim"
FAKE_API_MODE=pages FAKE_CLAIM_API=someone-else-api \
python3 examples/check-api-name.py \
  text-fingerprint-your-unique-suffix-api \
  --network beta --pocketd "$WORK_DIR/pocketd-pages" \
  >"$WORK_DIR/out.txt" 2>&1
check "check-api-name refuses placeholder API name" 2 $?
check_output_not_contains "check-api-name placeholder name never free" \
  "is free to claim"
python3 examples/make-card.py \
  --service-id text-fingerprint-Your-Unique-Suffix \
  --api-name text-fingerprint-test-reader-api \
  --docs-url https://docs.fingerprint-docs.dev/docs \
  --spec-url "$GOOD_SPEC" \
  --operator-docs-url "$GOOD_OPERATOR" \
  --force --output "$WORK_DIR/bad-card.json" >"$WORK_DIR/out.txt" 2>&1
check "make-card refuses mixed-case placeholder service ID" 2 $?
NETWORK_ARG=beta run_register env \
  SERVICE_ID=text-fingerprint-Your-Unique-Suffix \
  >"$WORK_DIR/exit.txt"
check "register refuses mixed-case placeholder service ID" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_pocketd_call \
  "mixed-case placeholder refused before any pocketd call"
for PLACEHOLDER_URL in \
  "https://docs.fingerprint-docs.dev/replace-with-your-text" \
  "https://docs.fingerprint-docs.dev/example.org/docs" \
  "https://docs.fingerprint-docs.dev/your-domain.com/docs" \
  "https://docs.fingerprint-docs.dev/Your-Unique-Suffix/docs" \
  "https://docs.fingerprint-docs.dev/docs?next=replace-with-yours"; do
  check "make-card refuses placeholder in URL path $PLACEHOLDER_URL" 2 \
    "$(make_card_exit "$PLACEHOLDER_URL" "$GOOD_SPEC" \
      "$GOOD_OPERATOR" "2026-12-11")"
  check "make-card refuses placeholder in spec URL $PLACEHOLDER_URL" 2 \
    "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" \
      "$PLACEHOLDER_URL" "$GOOD_OPERATOR" "2026-12-11")"
  check "make-card refuses placeholder in operator URL $PLACEHOLDER_URL" 2 \
    "$(make_card_exit "https://docs.fingerprint-docs.dev/docs" \
      "$GOOD_SPEC" "$PLACEHOLDER_URL" "2026-12-11")"
done

# The exact docs/10 preparation block, pasted without set -e:
# unset variables refuse and change nothing, localhost refuses and
# changes nothing, valid variables substitute and pass.
python3 - "$WORK_DIR/readme-prepare.sh" <<'PYEOF'
import re
import sys
from pathlib import Path

readme = Path("docs/10-relayminer-and-production-backend.md").read_text(encoding="utf-8")
blocks = re.findall(r"```bash\n(.*?)```", readme, re.DOTALL)
prepare = [block for block in blocks if "prepare_deploy_files" in block]
assert len(prepare) == 1, f"found {len(prepare)} preparation blocks"
Path(sys.argv[1]).write_text(prepare[0], encoding="utf-8")
PYEOF
check "Tutorial preparation block extracted exactly" 0 $?
PREPARE_TEST_DIR="$WORK_DIR/prepare-check"
mkdir -p "$PREPARE_TEST_DIR/examples"
cp -R examples/deploy "$PREPARE_TEST_DIR/examples/deploy"
cp "$PREPARE_TEST_DIR/examples/deploy/supplier_stake_config.yaml" \
  "$WORK_DIR/supplier-stake-before.yaml"
cp "$PREPARE_TEST_DIR/examples/deploy/Caddyfile.example" \
  "$WORK_DIR/caddyfile-before"
(
  cd "$PREPARE_TEST_DIR" || exit 99
  env -u OWNER_ADDRESS -u OPERATOR_ADDRESS -u SERVICE_ID \
    -u RELAY_HOSTNAME -u DEPLOY_DIR \
    bash --noprofile --norc "$WORK_DIR/readme-prepare.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Tutorial preparation block refuses unset variables" 1 $?
check_output_contains "preparation refusal names the empty variable" \
  "is unset or empty"
check_output_not_contains "preparation refusal prints no success line" \
  "no placeholders left"
if cmp -s "$WORK_DIR/supplier-stake-before.yaml" \
    "$PREPARE_TEST_DIR/examples/deploy/supplier_stake_config.yaml" \
  && cmp -s "$WORK_DIR/caddyfile-before" \
    "$PREPARE_TEST_DIR/examples/deploy/Caddyfile.example"; then
  echo "ok: preparation refusal changed no deployment file"
else
  echo "FAIL: preparation refusal still changed a deployment file"
  FAILURES=$((FAILURES + 1))
fi
(
  cd "$PREPARE_TEST_DIR" || exit 99
  OWNER_ADDRESS="$FAKE_OWNER" \
  OPERATOR_ADDRESS="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc" \
  SERVICE_ID=text-fingerprint-reader-example \
  RELAY_HOSTNAME=localhost \
  bash --noprofile --norc "$WORK_DIR/readme-prepare.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Tutorial preparation block refuses localhost" 1 $?
check_output_not_contains "localhost refusal prints no success line" \
  "no placeholders left"
if cmp -s "$WORK_DIR/supplier-stake-before.yaml" \
    "$PREPARE_TEST_DIR/examples/deploy/supplier_stake_config.yaml" \
  && cmp -s "$WORK_DIR/caddyfile-before" \
    "$PREPARE_TEST_DIR/examples/deploy/Caddyfile.example"; then
  echo "ok: localhost refusal changed no deployment file"
else
  echo "FAIL: localhost refusal still changed a deployment file"
  FAILURES=$((FAILURES + 1))
fi
(
  cd "$PREPARE_TEST_DIR" || exit 99
  OWNER_ADDRESS="$FAKE_OWNER" \
  OPERATOR_ADDRESS="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc" \
  SERVICE_ID=text-fingerprint-reader-example \
  RELAY_HOSTNAME=relay.fingerprint-docs.dev \
  bash --noprofile --norc "$WORK_DIR/readme-prepare.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Tutorial preparation block accepts valid variables" 0 $?
check_output_contains "valid preparation prints no placeholders left" \
  "no placeholders left"
if grep -Fq "relay.fingerprint-docs.dev" \
    "$PREPARE_TEST_DIR/examples/deploy/Caddyfile.example" \
  && grep -Fq "text-fingerprint-reader-example" \
    "$PREPARE_TEST_DIR/examples/deploy/relayer.yaml"; then
  echo "ok: valid preparation substituted hostname and service ID"
else
  echo "FAIL: valid preparation did not substitute values"
  FAILURES=$((FAILURES + 1))
fi

# Tutorial block checks: preparation rerun, validation, Beta
# conversion, copy guard, and embedded parsers.
run_prepare() {
  (
    cd "$PREPARE_TEST_DIR" || exit 99
    OWNER_ADDRESS="$1" OPERATOR_ADDRESS="$2" SERVICE_ID="$3" \
    RELAY_HOSTNAME="$4" \
    bash --noprofile --norc "$WORK_DIR/readme-prepare.sh"
  ) >"$WORK_DIR/out.txt" 2>&1
}
OPERATOR_OK="pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc"
run_prepare "$FAKE_OWNER" "$OPERATOR_OK" \
  text-fingerprint-reader-example relay.fingerprint-docs.dev
check "preparation rerun with same values succeeds" 0 $?
check_output_contains "same-value rerun prints success" \
  "no placeholders left"
cp "$PREPARE_TEST_DIR/examples/deploy/supplier_stake_config.yaml" \
  "$WORK_DIR/supplier-stake-prepared.yaml"
run_prepare "$FAKE_OWNER" "$OPERATOR_OK" \
  text-fingerprint-other-reader relay.other-docs.dev
check "preparation rerun with changed values refuses" 1 $?
check_output_contains "changed rerun names stale values" "stale values"
check_output_not_contains "changed rerun prints no success line" \
  "no placeholders left"
if cmp -s "$WORK_DIR/supplier-stake-prepared.yaml" \
    "$PREPARE_TEST_DIR/examples/deploy/supplier_stake_config.yaml"; then
  echo "ok: changed rerun changed no deployment file"
else
  echo "FAIL: changed rerun mutated a deployment file"
  FAILURES=$((FAILURES + 1))
fi
rm -rf "$PREPARE_TEST_DIR/examples/deploy"
cp -R examples/deploy "$PREPARE_TEST_DIR/examples/deploy"
run_prepare "$FAKE_OWNER" "$OPERATOR_OK" replacement-reader \
  RELAY.REPLACEMENT.DEV
check "preparation accepts replacement values and uppercase host" 0 $?
if grep -Fq "relay.replacement.dev" \
    "$PREPARE_TEST_DIR/examples/deploy/Caddyfile.example" \
  && grep -Fq "replacement-reader" \
    "$PREPARE_TEST_DIR/examples/deploy/relayer.yaml"; then
  echo "ok: hostname lowercased and replacement values substituted"
else
  echo "FAIL: replacement preparation did not substitute as claimed"
  FAILURES=$((FAILURES + 1))
fi
for BAD_PREPARE in bad-checksum owner-equals-operator arpa alt; do
  rm -rf "$PREPARE_TEST_DIR/examples/deploy"
  cp -R examples/deploy "$PREPARE_TEST_DIR/examples/deploy"
  case "$BAD_PREPARE" in
    bad-checksum)
      run_prepare "pokt1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq" \
        "$OPERATOR_OK" text-fingerprint-reader-example \
        relay.fingerprint-docs.dev ;;
    owner-equals-operator)
      run_prepare "$FAKE_OWNER" "$FAKE_OWNER" \
        text-fingerprint-reader-example relay.fingerprint-docs.dev ;;
    arpa)
      run_prepare "$FAKE_OWNER" "$OPERATOR_OK" \
        text-fingerprint-reader-example relay.home.arpa ;;
    alt)
      run_prepare "$FAKE_OWNER" "$OPERATOR_OK" \
        text-fingerprint-reader-example relay.foo.alt ;;
  esac
  check "preparation refuses $BAD_PREPARE" 1 $?
  check_output_not_contains "preparation $BAD_PREPARE no success" \
    "no placeholders left"
done

# Exact Beta conversion and copy guard blocks from docs/08.
python3 - "$WORK_DIR/readme-beta-convert.sh" \
  "$WORK_DIR/readme-beta-copy.sh" <<'PYEOF'
import re
import sys
from pathlib import Path

readme = Path("docs/08-deploy-on-mainnet.md").read_text(encoding="utf-8")
blocks = re.findall(r"```bash\n(.*?)```", readme, re.DOTALL)
for marker, target in (
    ("convert_beta_endpoints", sys.argv[1]),
    ("copy_beta_deploy", sys.argv[2]),
):
    found = [block for block in blocks if marker in block]
    assert len(found) == 1, f"found {len(found)} {marker} blocks"
    Path(target).write_text(found[0], encoding="utf-8")
PYEOF
check "Tutorial Beta blocks extracted exactly" 0 $?
BETA_TEST_DIR="$WORK_DIR/beta-check"
mkdir -p "$BETA_TEST_DIR/examples"
cp -R examples/deploy "$BETA_TEST_DIR/examples/deploy"
(
  cd "$BETA_TEST_DIR" || exit 99
  bash --noprofile --norc "$WORK_DIR/readme-beta-copy.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Beta copy guard copies when absent" 0 $?
(
  cd "$BETA_TEST_DIR" || exit 99
  bash --noprofile --norc "$WORK_DIR/readme-beta-copy.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Beta copy guard refuses existing copy" 1 $?
check_output_contains "Beta copy refusal names existing directory" \
  "already exists"
if [ ! -e "$BETA_TEST_DIR/examples/deploy-beta/deploy" ]; then
  echo "ok: Beta copy guard never nested a second deploy directory"
else
  echo "FAIL: Beta copy guard nested a second deploy directory"
  FAILURES=$((FAILURES + 1))
fi
(
  cd "$BETA_TEST_DIR/examples/deploy" || exit 99
  OWNER_ADDRESS="$FAKE_OWNER" OPERATOR_ADDRESS="$OPERATOR_OK" \
  SERVICE_ID=text-fingerprint-reader-example \
  RELAY_HOSTNAME=relay-beta.fingerprint-docs.dev \
  DEPLOY_DIR=. bash --noprofile --norc "$WORK_DIR/readme-prepare.sh" \
    >/dev/null 2>&1
  bash --noprofile --norc "$WORK_DIR/readme-beta-convert.sh"
) >"$WORK_DIR/out.txt" 2>&1
check "Beta conversion succeeds on prepared files" 0 $?
check_output_contains "Beta conversion shows beta network" "network: beta"
for DRIFT in placeholder chain-spacing block-spacing; do
  rm -rf "$BETA_TEST_DIR/examples/deploy"
  cp -R examples/deploy "$BETA_TEST_DIR/examples/deploy"
  (
    cd "$BETA_TEST_DIR/examples/deploy" || exit 99
    OWNER_ADDRESS="$FAKE_OWNER" OPERATOR_ADDRESS="$OPERATOR_OK" \
    SERVICE_ID=text-fingerprint-reader-example \
    RELAY_HOSTNAME=relay-beta.fingerprint-docs.dev \
    DEPLOY_DIR=. bash --noprofile --norc "$WORK_DIR/readme-prepare.sh" \
      >/dev/null 2>&1
    case "$DRIFT" in
      placeholder)
        printf '\n# REPLACE_WITH_YOUR_SERVICE_ID\n' >> relayer.yaml ;;
      chain-spacing)
        sed -i.bak 's/chain_id: "pocket"/chain_id:  "pocket"/' miner.yaml ;;
      block-spacing)
        sed -i.bak 's/block_time_seconds: 60/block_time_seconds:  60/' \
          miner.yaml ;;
    esac
    rm -f *.bak
    bash --noprofile --norc "$WORK_DIR/readme-beta-convert.sh"
  ) >"$WORK_DIR/out.txt" 2>&1
  check "Beta conversion refuses $DRIFT drift" 1 $?
done

# Exact tutorial embedded parsers refuse duplicate keys. Extract the
# python3 -c programs from the Part 5 and Part 6 blocks and the
# heredoc from the docs/09 card confirmation, then feed duplicates.
python3 - "$WORK_DIR" <<'PYEOF'
import re
import subprocess
import sys
from pathlib import Path

work = Path(sys.argv[1])
readme = "\n".join(Path(f).read_text(encoding="utf-8") for f in ("docs/05-create-a-beta-account.md", "docs/06-register-on-beta.md", "docs/09-mainnet-accounts-and-registration.md"))
programs = re.findall(r"python3 -c '\n(.*?)'\)\"", readme, re.DOTALL)
assert len(programs) == 2, f"found {len(programs)} embedded parsers"
balance, tx = programs
cases = [
    (balance, b'{"balances": [], "balances": [{"denom": "upokt",'
              b' "amount": "2000000000"}],'
              b' "pagination": {"total": "1", "next_key": null}}', "0"),
    (balance, b'{"balances": [{"denom": "upokt",'
              b' "amount": "2000000000"}],'
              b' "pagination": {"total": "2", "next_key": null}}', "0"),
    (balance, b'{"balances": [{"denom": "upokt",'
              b' "amount": "2000000000"}],'
              b' "pagination": {"total": "1", "next_key": "abc"}}', "0"),
    (tx, b'{"code": 9, "code": 0, "height": 123}', ""),
    (tx, b'{"code": 0, "height": "0123"}', ""),
    (tx, b'{"code": true, "height": 123}', ""),
    (tx, b'{"code": 0, "height": 123}', "0 123"),
]
for index, (program, payload, expected) in enumerate(cases):
    result = subprocess.run(
        [sys.executable, "-c", program], input=payload,
        capture_output=True, check=False,
    )
    got = result.stdout.decode().strip()
    assert got == expected, f"parser case {index}: {got!r} != {expected!r}"
heredocs = re.findall(
    r"python3 - \"\$CARD_FILE\".*?<<'PYEOF'\n(.*?)PYEOF", readme, re.DOTALL
)
assert len(heredocs) == 1, f"found {len(heredocs)} card confirmations"
card = work / "dup-identity-card.json"
card.write_text(
    '{"identity": {"id": "other", "apis": []},'
    ' "identity": {"id": "svc", "apis": ["svc-api"]}}',
    encoding="utf-8",
)
result = subprocess.run(
    [sys.executable, "-", str(card), "svc", "svc-api"],
    input=heredocs[0], capture_output=True, text=True, check=False,
)
assert result.returncode == 1, result.stdout + result.stderr
assert "duplicate key" in result.stderr, result.stderr
print("tutorial parsers strict")
PYEOF
check "Tutorial embedded parsers refuse duplicate keys" 0 $?

# 37. Malformed pocketd output and related checks.
#
# NUL and invalid UTF-8 bytes in pocketd JSON refuse everywhere. The corrupt marker sits inside an otherwise passing
# value, so shell command substitution stripping the NUL would have
# turned it back into a passing run.
for CORRUPT in nul invalid-utf8; do
  FAKE_EXISTING_OWNER="$FAKE_OWNER"
  export FAKE_EXISTING_OWNER
  NETWORK_ARG=beta run_register env FAKE_SHOW_MODE="$CORRUPT" \
    ALLOW_UPDATE=1 \
    CONFIRM_UPDATE="update text-fingerprint-test-reader" \
    >"$WORK_DIR/exit.txt"
  check "show-service $CORRUPT refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "show-service $CORRUPT broadcast nothing"
  FAKE_EXISTING_OWNER=""
  export FAKE_EXISTING_OWNER
  NETWORK_ARG=beta run_register env FAKE_PARAMS_MODE="$CORRUPT" \
    >"$WORK_DIR/exit.txt"
  check "params $CORRUPT refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "params $CORRUPT broadcast nothing"
  NETWORK_ARG=beta run_register env FAKE_BALANCE_MODE="$CORRUPT" \
    >"$WORK_DIR/exit.txt"
  check "balance $CORRUPT refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "balance $CORRUPT broadcast nothing"
  mkdir -p build
  printf 'stale artifact\n' > build/unsigned-tx.json
  NETWORK_ARG=beta run_register env DRY_RUN=1 \
    FAKE_UNSIGNED_MODE="$CORRUPT" >"$WORK_DIR/exit.txt"
  check "unsigned tx $CORRUPT refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "unsigned tx $CORRUPT broadcast nothing"
  if [ ! -e build/unsigned-tx.json ]; then
    echo "ok: unsigned tx $CORRUPT deleted the artifact"
  else
    echo "FAIL: unsigned tx $CORRUPT left an artifact"
    FAILURES=$((FAILURES + 1))
  fi
  NETWORK_ARG=beta run_register env FAKE_BROADCAST_MODE="$CORRUPT" \
    >"$WORK_DIR/exit.txt"
  check "broadcast $CORRUPT refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_contains "broadcast $CORRUPT warns against blind retry" \
    "Do not broadcast again blindly"
  if grep -q "query tx" "$FAKE_LOG"; then
    echo "FAIL: broadcast $CORRUPT still polled query tx"
    FAILURES=$((FAILURES + 1))
  else
    echo "ok: broadcast $CORRUPT never polled query tx"
  fi
  NETWORK_ARG=beta run_register env FAKE_TX_MODE="$CORRUPT" \
    TX_POLL_ATTEMPTS=2 TX_POLL_INTERVAL_SECONDS=0 \
    >"$WORK_DIR/exit.txt"
  check "query tx $CORRUPT never commits" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_output_not_contains "query tx $CORRUPT prints no commitment" \
    "committed: code 0"
  FAKE_API_MODE="$CORRUPT" \
  python3 examples/check-api-name.py text-fingerprint-test-reader-api \
    --network beta --pocketd "$WORK_DIR/pocketd-pages" \
    >"$WORK_DIR/out.txt" 2>&1
  check "check-api-name $CORRUPT exits 2" 2 $?
  check_output_not_contains "check-api-name $CORRUPT shows no traceback" \
    "Traceback"
  check_output_not_contains "check-api-name $CORRUPT never reports free" \
    "is free to claim"
  FAKE_VERIFY_MODE="show-$CORRUPT" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify show-service $CORRUPT fails" 1 $?
  check_output_not_contains "verify show-service $CORRUPT never passes" \
    "PASS: backend"
  FAKE_VERIFY_MODE="card-$CORRUPT" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify on-chain card $CORRUPT fails" 1 $?
  check_output_not_contains "verify on-chain card $CORRUPT never passes" \
    "PASS: backend"
done

# verify.sh strict-parses both cards before cmp. Identical bad cards
# cannot pass by matching, and a bad local card fails before the
# backend or pocketd runs.
printf '%s\n' '{"schema": "pocket-service-card/v1",' \
  ' "schema": "pocket-service-card/v1"}' > "$WORK_DIR/dup-card.json"
printf 'not json at all\n' > "$WORK_DIR/not-json-card.json"
python3 - "$WORK_DIR/nul-card.json" "$WORK_DIR/invalid-card.json" <<'PYEOF'
import sys
from pathlib import Path

Path(sys.argv[1]).write_bytes(b'{"schema": "x\x00"}\n')
Path(sys.argv[2]).write_bytes(b'{"schema": "x\xff"}\n')
PYEOF
for BAD_CARD in dup-card not-json-card nul-card invalid-card; do
  CARD_FILE="$WORK_DIR/$BAD_CARD.json" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify local $BAD_CARD fails" 1 $?
  check_output_contains "verify local $BAD_CARD named as local card" \
    "local card"
  check_output_not_contains "verify local $BAD_CARD never passes" \
    "PASS: backend"
done
for VERIFY_MODE in card-duplicate card-not-json; do
  FAKE_VERIFY_MODE="$VERIFY_MODE" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify $VERIFY_MODE fails" 1 $?
  check_output_contains "verify $VERIFY_MODE named as on-chain card" \
    "on-chain card"
  check_output_not_contains "verify $VERIFY_MODE never passes" \
    "PASS: backend"
done

# verify.sh SERVICE_NAME follows the register rules, and PORT
# refuses leading zeros like every other numeric field.
for BAD_NAME in "-Text Fingerprint" " Text Fingerprint" \
  "Text Fingerprint " "Text Fingerprint!"; do
  SERVICE_NAME="$BAD_NAME" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify SERVICE_NAME '$BAD_NAME' fails" 1 $?
  check_output_contains "verify bad SERVICE_NAME named" "SERVICE_NAME"
done
LONG_NAME="$(printf '%170s' '' | tr ' ' 'a')"
SERVICE_NAME="$LONG_NAME" \
POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
  >"$WORK_DIR/out.txt" 2>&1
check "verify overlong SERVICE_NAME fails" 1 $?
for BAD_PORT in 00 01 08080; do
  PORT="$BAD_PORT" \
  POCKETD_BIN="$WORK_DIR/pocketd-verify" ./examples/verify.sh \
    >"$WORK_DIR/out.txt" 2>&1
  check "verify PORT=$BAD_PORT fails" 1 $?
  check_output_contains "verify PORT=$BAD_PORT leading zeros named" \
    "leading zeros"
done

# Dry-run unsigned transaction: exactly one matching MsgAddService,
# checked before the artifact is moved into place, and every failure
# deletes the artifact, stale ones included.
for UNSIGNED_MODE in wrong-service wrong-name wrong-units wrong-type \
  empty-messages two-messages duplicate-keys fail; do
  mkdir -p build
  printf 'stale artifact\n' > build/unsigned-tx.json
  NETWORK_ARG=beta run_register env DRY_RUN=1 \
    FAKE_UNSIGNED_MODE="$UNSIGNED_MODE" >"$WORK_DIR/exit.txt"
  check "dry run unsigned $UNSIGNED_MODE refused" \
    1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "dry run unsigned $UNSIGNED_MODE broadcast nothing"
  if [ ! -e build/unsigned-tx.json ]; then
    echo "ok: dry run unsigned $UNSIGNED_MODE deleted the artifact"
  else
    echo "FAIL: dry run unsigned $UNSIGNED_MODE left an artifact"
    FAILURES=$((FAILURES + 1))
  fi
done
NETWORK_ARG=beta run_register env DRY_RUN=1 >"$WORK_DIR/exit.txt"
check "dry run unsigned matching message succeeds" \
  0 "$(cat "$WORK_DIR/exit.txt")"
if grep -Fq '"service_id": "text-fingerprint-test-reader"' \
    build/unsigned-tx.json \
  && grep -Fq '"name": "Text Fingerprint"' build/unsigned-tx.json \
  && grep -Fq '"compute_units_per_relay": "500"' \
    build/unsigned-tx.json; then
  echo "ok: dry run artifact carries the matching message"
else
  echo "FAIL: dry run artifact does not carry the matching message"
  FAILURES=$((FAILURES + 1))
fi
rm -f build/unsigned-tx.json

# Percent-encoded placeholders and your-domain under any top level
# domain refuse in make-card and in the register card gate.
for ENCODED_URL in \
  "https://docs.fingerprint-docs.dev/%79our-domain.com/docs" \
  "https://docs.fingerprint-docs.dev/%2579our-domain.org/docs" \
  "https://docs.fingerprint-docs.dev/%252579our-domain.net/docs" \
  "https://docs.fingerprint-docs.dev/replace%2dwith-yours" \
  "https://docs.your-domain.org/docs" \
  "https://docs.your-domain.io/docs" \
  "https://your-domain.dev/docs"; do
  check "make-card refuses encoded or your-domain URL $ENCODED_URL" 2 \
    "$(make_card_exit "$ENCODED_URL" "$GOOD_SPEC" \
      "$GOOD_OPERATOR" "2026-12-11")"
done
for CARD_MODE in encoded-placeholder double-encoded-placeholder \
  triple-encoded-placeholder your-domain-org-docs schema-missing \
  schema-wrong rpc-types-missing rpc-types-empty rpc-types-wrong \
  description-missing access-missing results-missing \
  serving-backend-missing implementations-empty min-ram-missing \
  specs-kind-wrong; do
  make_bad_card "$CARD_MODE" "$WORK_DIR/bad-$CARD_MODE.json"
  NETWORK_ARG=beta run_register env \
    CARD_FILE="$WORK_DIR/bad-$CARD_MODE.json" >"$WORK_DIR/exit.txt"
  check "card gate $CARD_MODE refused" 1 "$(cat "$WORK_DIR/exit.txt")"
  check_no_broadcast "card gate $CARD_MODE broadcast nothing"
done

# Large params travel by file, not argv. Long URLs generate a large
# card only when ALLOW_LARGE_CARD=1 is forwarded to make-card.
NETWORK_ARG=beta run_register env FAKE_PARAMS_MODE=large \
  >"$WORK_DIR/exit.txt"
check "large params registration succeeds" 0 "$(cat "$WORK_DIR/exit.txt")"
LONG_PATH="$(python3 -c 'print("a" * 1500)')"
NETWORK_ARG=beta run_register env DRY_RUN=1 ALLOW_LARGE_CARD=1 \
  CARD_FILE="$WORK_DIR/long-card.json" \
  DOCS_URL="https://docs.fingerprint-docs.dev/$LONG_PATH" \
  SPEC_URL="https://docs.fingerprint-docs.dev/$LONG_PATH/openapi.json" \
  OPERATOR_DOCS_URL="https://docs.fingerprint-docs.dev/$LONG_PATH/operators" \
  >"$WORK_DIR/exit.txt"
check "long URLs with ALLOW_LARGE_CARD generate and dry run" \
  0 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "long URL dry run broadcast nothing"
rm -f build/unsigned-tx.json
NETWORK_ARG=beta run_register env DRY_RUN=1 \
  CARD_FILE="$WORK_DIR/long-card-refused.json" \
  DOCS_URL="https://docs.fingerprint-docs.dev/$LONG_PATH" \
  SPEC_URL="https://docs.fingerprint-docs.dev/$LONG_PATH/openapi.json" \
  OPERATOR_DOCS_URL="https://docs.fingerprint-docs.dev/$LONG_PATH/operators" \
  >"$WORK_DIR/exit.txt"
check "long URLs without ALLOW_LARGE_CARD refused" \
  1 "$(cat "$WORK_DIR/exit.txt")"
check_no_broadcast "long URL refusal broadcast nothing"

# The gated card is copied to a private temporary file. Mutating the
# original after validation cannot change what is broadcast.
cp "$WORK_DIR/card.json" "$WORK_DIR/mutate-card.json"
NETWORK_ARG=beta run_register env \
  CARD_FILE="$WORK_DIR/mutate-card.json" \
  FAKE_MUTATE_CARD_FILE="$WORK_DIR/mutate-card.json" \
  >"$WORK_DIR/exit.txt"
check "card mutated after the gate still registers the gated copy" \
  0 "$(cat "$WORK_DIR/exit.txt")"
if grep -q -- "--card-file=$WORK_DIR/mutate-card.json" "$FAKE_LOG"; then
  echo "FAIL: broadcast used the original card path, not the gated copy"
  FAILURES=$((FAILURES + 1))
else
  echo "ok: broadcast used the private gated card copy"
fi
if grep -Fq "mutated after the gate" "$WORK_DIR/mutate-card.json"; then
  echo "ok: mutation really happened after the gate"
else
  echo "FAIL: mutation hook never ran"
  FAILURES=$((FAILURES + 1))
fi

# Deploy placeholder check: actual tokens only, public endpoints
# only, supplier-keys validated, stale environment values refused.
make_substituted_deploy() {
  # make_substituted_deploy <dir> <service-id> <hostname>
  mkdir -p "$1"
  cp examples/deploy/* "$1/"
  python3 - "$1" "$2" "$3" <<'PYEOF'
import sys
from pathlib import Path

root = Path(sys.argv[1])
replacements = {
    "REPLACE_WITH_YOUR_SERVICE_ID": sys.argv[2],
    "REPLACE_WITH_OWNER_ADDRESS": (
        "pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp"
    ),
    "REPLACE_WITH_OPERATOR_ADDRESS": (
        "pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc"
    ),
    "relay.example.org": sys.argv[3],
}
for path in root.iterdir():
    if path.name == "supplier-keys.example.yaml":
        continue
    text = path.read_text(encoding="utf-8")
    for old, new in replacements.items():
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")
PYEOF
}
run_deploy_check() {
  # run_deploy_check <dir> [env assignments...]
  DEPLOY_CHECK_DIR="$1"
  shift
  env -u SERVICE_ID -u OWNER_ADDRESS -u OPERATOR_ADDRESS \
    -u RELAY_HOSTNAME "$@" "$DEPLOY_CHECK_DIR/check-placeholders.sh"
}
DEPLOY2_DIR="$WORK_DIR/deploy-check-2"
make_substituted_deploy "$DEPLOY2_DIR" replacement-reader \
  relay.replacement.dev
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check passes replacement-reader and relay.replacement.dev" \
  0 $?
check_output_contains "deploy replacement values print no placeholders" \
  "no placeholders left"
run_deploy_check "$DEPLOY2_DIR" SERVICE_ID=replacement-reader \
  OWNER_ADDRESS=pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp \
  OPERATOR_ADDRESS=pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc \
  RELAY_HOSTNAME=relay.replacement.dev >"$WORK_DIR/out.txt" 2>&1
check "deploy check passes matching environment values" 0 $?
for STALE_ASSIGNMENT in SERVICE_ID=other-service \
  OWNER_ADDRESS=pokt1zs23v9ccrydpk8qarc0jqgfzyvjz2f38zx47cc \
  OPERATOR_ADDRESS=pokt1qqqsyqcyq5rqwzqfpg9scrgwpugpzysn7swwdp \
  RELAY_HOSTNAME=relay.other.dev; do
  run_deploy_check "$DEPLOY2_DIR" "$STALE_ASSIGNMENT" \
    >"$WORK_DIR/out.txt" 2>&1
  check "deploy check refuses stale $STALE_ASSIGNMENT" 1 $?
  check_output_contains "deploy stale refusal names the stale value" \
    "stale value"
done
for BAD_HOST in localhost relay.localhost relay.foo.arpa \
  relay.foo.alt relay.foo.internal relay.foo.local 127.0.0.1 \
  relay.your-domain.org; do
  make_substituted_deploy "$DEPLOY2_DIR" replacement-reader "$BAD_HOST"
  run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
  check "deploy check refuses endpoint $BAD_HOST" 1 $?
  check_output_not_contains "deploy endpoint $BAD_HOST never passes" \
    "no placeholders left"
done
make_substituted_deploy "$DEPLOY2_DIR" replacement-reader \
  relay.replacement.dev
printf 'keys:\n  - "%s"\n' \
  "$(printf '%64s' '' | tr ' ' 'a')" > "$DEPLOY2_DIR/supplier-keys.yaml"
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check passes a valid supplier-keys.yaml" 0 $?
printf 'keys:\n  - "REPLACE_WITH_OPERATOR_PRIVATE_KEY_64_HEX"\n' \
  > "$DEPLOY2_DIR/supplier-keys.yaml"
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses placeholder supplier key" 1 $?
printf 'keys:\n  - "not-a-key"\n' > "$DEPLOY2_DIR/supplier-keys.yaml"
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses malformed supplier key" 1 $?
check_output_contains "deploy malformed supplier key named" \
  "supplier-keys.yaml"
printf 'keys: []\n' > "$DEPLOY2_DIR/supplier-keys.yaml"
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses empty supplier keys" 1 $?
rm -f "$DEPLOY2_DIR/supplier-keys.yaml"
cp "$DEPLOY2_DIR/Caddyfile.example" "$DEPLOY2_DIR/Caddyfile"
run_deploy_check "$DEPLOY2_DIR" \
  RELAY_HOSTNAME=relay.replacement.dev >"$WORK_DIR/out.txt" 2>&1
check "deploy check passes a matching real Caddyfile" 0 $?
python3 - "$DEPLOY2_DIR/Caddyfile" <<'PYEOF'
import sys
from pathlib import Path

path = Path(sys.argv[1])
path.write_text(
    path.read_text(encoding="utf-8").replace(
        "relay.replacement.dev", "relay.stale.dev"
    ),
    encoding="utf-8",
)
PYEOF
run_deploy_check "$DEPLOY2_DIR" \
  RELAY_HOSTNAME=relay.replacement.dev >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses stale hostname in real Caddyfile" 1 $?
check_output_contains "deploy stale Caddyfile named" "Caddyfile"
python3 - "$DEPLOY2_DIR/Caddyfile" <<'PYEOF'
import sys
from pathlib import Path

path = Path(sys.argv[1])
path.write_text(
    path.read_text(encoding="utf-8").replace(
        "relay.stale.dev", "relay.example.org"
    ),
    encoding="utf-8",
)
PYEOF
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check refuses placeholder in real Caddyfile" 1 $?
rm -f "$DEPLOY2_DIR/Caddyfile"
python3 - "$DEPLOY2_DIR/redis.conf" <<'PYEOF'
import sys
from pathlib import Path

path = Path(sys.argv[1])
path.write_bytes(path.read_bytes() + b"\xff\n")
PYEOF
run_deploy_check "$DEPLOY2_DIR" >"$WORK_DIR/out.txt" 2>&1
check "deploy check invalid UTF-8 fails closed" 2 $?
check_output_contains "deploy invalid UTF-8 named" "not strict UTF-8"

# Every deploy header points at the Part 8 preparation and the exact
# start directory. Stake headers cover both networks.
for DEPLOY_FILE in Caddyfile.example app_stake_config.yaml \
  docker-compose.yaml miner.yaml pocket-ap.yaml redis.conf \
  relayer.yaml sage-service.yaml supplier-keys.example.yaml \
  supplier_stake_config.yaml; do
  if grep -Fq "docs/10-relayminer-and-production-backend.md preparation" \
      "examples/deploy/$DEPLOY_FILE" \
    && grep -Fq "OWNER_ADDRESS" "examples/deploy/$DEPLOY_FILE" \
    && grep -Fq "OPERATOR_ADDRESS" "examples/deploy/$DEPLOY_FILE" \
    && grep -Fq "RELAY_HOSTNAME" "examples/deploy/$DEPLOY_FILE" \
    && grep -Fq "examples/deploy" "examples/deploy/$DEPLOY_FILE"; then
    echo "ok: deploy header $DEPLOY_FILE points at Part 8 preparation"
  else
    echo "FAIL: deploy header $DEPLOY_FILE misses Part 8 preparation"
    FAILURES=$((FAILURES + 1))
  fi
done
if grep -Fq "placeholder check" examples/deploy/docker-compose.yaml \
  && grep -Fq "Start from examples/deploy exactly" \
    examples/deploy/docker-compose.yaml; then
  echo "ok: compose header covers placeholder check and start directory"
else
  echo "FAIL: compose header misses placeholder check or start directory"
  FAILURES=$((FAILURES + 1))
fi
for STAKE_FILE in app_stake_config.yaml supplier_stake_config.yaml; do
  if grep -Fq -- "--network=beta" "examples/deploy/$STAKE_FILE" \
    && grep -Fq -- "--network=main" "examples/deploy/$STAKE_FILE"; then
    echo "ok: stake header $STAKE_FILE covers both networks"
  else
    echo "FAIL: stake header $STAKE_FILE is not network-neutral"
    FAILURES=$((FAILURES + 1))
  fi
done

if [ "$FAILURES" -ne 0 ]; then
  echo "FAIL: $FAILURES script test(s) failed"
  exit 1
fi
echo "PASS: all script tests passed"
