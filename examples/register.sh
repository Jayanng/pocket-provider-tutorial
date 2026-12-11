#!/usr/bin/env bash
# Register your Text Fingerprint service, or update it if you own it.
#
# The author's Beta service ID, text-fingerprint-v1, is taken. Choose your
# own unique ID and use it everywhere: backend SERVICE_ID, card identity
# probe, registration, and verification.
#
# Beta (free, test POKT):
#   SERVICE_ID=text-fingerprint-your-unique-suffix \
#   API_NAME=text-fingerprint-your-unique-suffix-api \
#   KEY=provider-beta ./examples/register.sh beta
#
# Mainnet (REAL money: the add_service_fee, 1,000 POKT when this was
# written, plus gas). The script refuses the test and memory keyring
# backends on Mainnet, defaults to the os backend, and requires an explicit
# typed confirmation. It never passes --yes on Mainnet, so pocketd asks too:
#   SERVICE_ID=text-fingerprint-your-unique-suffix \
#   API_NAME=text-fingerprint-your-unique-suffix-api \
#   KEY=provider-main KEYRING_BACKEND=os CONFIRM_MAINNET=1 \
#     ./examples/register.sh main
#
# Environment:
#   SERVICE_ID       required, your unique service ID, 1 to 42 characters,
#                    first character a letter or digit, then letters,
#                    digits, hyphens, or underscores
#   SERVICE_NAME     default: Text Fingerprint; 1 to 169 characters using
#                    only letters, digits, hyphens, underscores, and spaces,
#                    never starting with a hyphen
#   API_NAME         default: $SERVICE_ID-api; lowercase kebab-case
#   COMPUTE_UNITS    default: 500; integer from 1 to 1048576, no leading
#                    zeros
#   KEY              keyring key name, default: provider; no leading
#                    hyphen, spaces, or other flag-like characters
#   KEYRING_BACKEND  default: test on Beta, os on Mainnet
#   CARD_FILE        default: build/card.json, generated if missing
#   DOCS_URL, SPEC_URL, OPERATOR_DOCS_URL
#                    required to generate a card; your own https URLs
#   POCKETD_BIN      default: pocketd
#   POCKETD_HOME     optional pocketd home directory
#   POCKETD_NODE     optional CometBFT RPC node override
#   GAS_PRICES       default: 1upokt, the service guide pattern
#   ALLOW_UPDATE=1   update instead of refusing when the ID exists and the
#                    signer is its owner
#   DRY_RUN=1        validate, check, and generate the unsigned transaction
#                    for review; broadcast nothing
#
# Balance gate: a brand new service that will broadcast must hold the live
# add_service_fee plus a 1 POKT (1000000 upokt) gas buffer. An owner update
# and a dry run do not pay the add_service_fee, so they require only that
# same 1 POKT gas buffer.
#
# The existing-service check fails closed. The ID counts as free only when
# show-service exits nonzero with an explicit NotFound error, and as taken
# only when it exits zero with a well formed record for this exact ID.
# Any other outcome, an RPC outage, a timeout, malformed JSON, a missing
# owner, aborts before anything is broadcast.
set -euo pipefail
cd "$(dirname "$0")/.."

NETWORK="${1:-beta}"
if [ "$NETWORK" != "beta" ] && [ "$NETWORK" != "main" ]; then
  echo "Usage: $0 [beta|main]" >&2
  exit 1
fi

SERVICE_ID="${SERVICE_ID:-}"
SERVICE_NAME="${SERVICE_NAME:-Text Fingerprint}"
API_NAME="${API_NAME:-${SERVICE_ID}-api}"
COMPUTE_UNITS="${COMPUTE_UNITS:-500}"
KEY="${KEY:-provider}"
POCKETD_BIN="${POCKETD_BIN:-pocketd}"
CARD_FILE="${CARD_FILE:-build/card.json}"
GAS_PRICES="${GAS_PRICES:-1upokt}"

# Validate every caller supplied value before any pocketd call, so a bad
# or flag-like value can never reach the transaction arguments.
if [ -z "$SERVICE_ID" ]; then
  echo "Refusing: set SERVICE_ID to your own unique service ID." >&2
  echo "The author's text-fingerprint-v1 is already registered on Beta." >&2
  exit 1
fi
case "$SERVICE_ID" in
  [!A-Za-z0-9]*|*[!A-Za-z0-9_-]*)
    echo "Refusing: SERVICE_ID must start with a letter or digit and may" >&2
    echo "then use only letters, digits, hyphens, and underscores." >&2
    exit 1
    ;;
esac
if [ "${#SERVICE_ID}" -gt 42 ]; then
  echo "Refusing: SERVICE_ID is longer than 42 characters." >&2
  exit 1
fi
case "$API_NAME" in
  ''|-*|*-|*--*|*[!a-z0-9-]*)
    echo "Refusing: API_NAME must be lowercase kebab-case, for example" >&2
    echo "$SERVICE_ID-api. It must not start with a hyphen." >&2
    exit 1
    ;;
esac
case "$KEY" in
  ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*)
    echo "Refusing: KEY must be a plain keyring key name starting with a" >&2
    echo "letter or digit, with no spaces or leading hyphen." >&2
    exit 1
    ;;
esac
if [ "${#SERVICE_NAME}" -lt 1 ] || [ "${#SERVICE_NAME}" -gt 169 ]; then
  echo "Refusing: SERVICE_NAME must be 1 to 169 characters." >&2
  exit 1
fi
# Check the name with its spaces removed, so the character class needs
# no literal space inside a case pattern. Control characters and
# newlines survive the removal and fail the class check.
SERVICE_NAME_NOSPACE="$(printf '%s' "$SERVICE_NAME" | tr -d ' ')"
SERVICE_NAME_BAD=0
case "$SERVICE_NAME" in
  -*|' '*|*' ') SERVICE_NAME_BAD=1 ;;
esac
case "$SERVICE_NAME_NOSPACE" in
  ''|*[!A-Za-z0-9_-]*) SERVICE_NAME_BAD=1 ;;
esac
if [ "$SERVICE_NAME_BAD" = "1" ]; then
  echo "Refusing: SERVICE_NAME may use only letters, digits, hyphens," >&2
  echo "underscores, and spaces, and must not start with a hyphen or a" >&2
  echo "space or end with a space. Flag-like names such as --yes are" >&2
  echo "refused." >&2
  exit 1
fi
case "$COMPUTE_UNITS" in
  ''|*[!0-9]*)
    echo "Refusing: COMPUTE_UNITS must be an integer from 1 to 1048576." >&2
    exit 1
    ;;
esac
# Length first: the maximum, 1048576, has 7 digits. Rejecting longer
# values here keeps huge numbers out of Bash arithmetic entirely, where
# they could overflow instead of comparing cleanly.
if [ "${#COMPUTE_UNITS}" -gt 7 ]; then
  echo "Refusing: COMPUTE_UNITS must be an integer from 1 to 1048576." >&2
  exit 1
fi
case "$COMPUTE_UNITS" in
  0?*)
    echo "Refusing: COMPUTE_UNITS must not have leading zeros." >&2
    exit 1
    ;;
esac
if [ "$COMPUTE_UNITS" -lt 1 ] || [ "$COMPUTE_UNITS" -gt 1048576 ]; then
  echo "Refusing: COMPUTE_UNITS must be an integer from 1 to 1048576." >&2
  exit 1
fi

if [ "$NETWORK" = "main" ]; then
  KEYRING_BACKEND="${KEYRING_BACKEND:-os}"
  case "$KEYRING_BACKEND" in
    test|memory)
      echo "Refusing: the $KEYRING_BACKEND keyring backend must never sign" >&2
      echo "a Mainnet transaction. Use os or file, with the mnemonic backed" >&2
      echo "up offline. Nothing was broadcast." >&2
      exit 1
      ;;
  esac
  if [ "${CONFIRM_MAINNET:-}" != "1" ]; then
    echo "Refusing: Mainnet registration costs the add_service_fee" >&2
    echo "(1,000 real POKT when this was written) plus gas." >&2
    echo "Re-run with CONFIRM_MAINNET=1 only when you mean it." >&2
    exit 1
  fi
else
  KEYRING_BACKEND="${KEYRING_BACKEND:-test}"
fi

# Build the shared pocketd flags without Bash arrays, so this also runs on
# the Bash 3.2 that ships with macOS under set -u.
set -- --network="$NETWORK"
if [ -n "${POCKETD_HOME:-}" ]; then set -- "$@" --home "$POCKETD_HOME"; fi
if [ -n "${POCKETD_NODE:-}" ]; then set -- "$@" --node "$POCKETD_NODE"; fi

if [ ! -f "$CARD_FILE" ]; then
  if [ -z "${DOCS_URL:-}" ] || [ -z "${SPEC_URL:-}" ] || [ -z "${OPERATOR_DOCS_URL:-}" ]; then
    echo "Refusing: $CARD_FILE does not exist and DOCS_URL, SPEC_URL, and" >&2
    echo "OPERATOR_DOCS_URL are not all set, so the card cannot be generated." >&2
    echo "Generate it first with examples/make-card.py. See the README." >&2
    exit 1
  fi
  python3 examples/make-card.py \
    --service-id "$SERVICE_ID" \
    --api-name "$API_NAME" \
    --docs-url "$DOCS_URL" \
    --spec-url "$SPEC_URL" \
    --operator-docs-url "$OPERATOR_DOCS_URL" \
    --output "$CARD_FILE"
fi

python3 - "$CARD_FILE" "$SERVICE_ID" "$API_NAME" <<'PYEOF'
import json
import sys

card = json.load(open(sys.argv[1], encoding="utf-8"))
service_id, api_name = sys.argv[2], sys.argv[3]
problems = []
if not isinstance(card, dict):
    problems.append("card is not a JSON object")
else:
    if card.get("apis") != [api_name]:
        problems.append(f"card apis {card.get('apis')} do not match API_NAME {api_name}")
    serving = card.get("serving")
    probes = serving.get("healthcheck") if isinstance(serving, dict) else None
    if not isinstance(probes, list):
        probes = []
    identity = [
        p for p in probes
        if isinstance(p, dict)
        and isinstance(p.get("request"), dict)
        and p["request"].get("path") == "/v1/version"
    ]
    expect = identity[0].get("expect") if identity else None
    matches = expect.get("matches") if isinstance(expect, dict) else None
    if matches != f"^{service_id}$":
        problems.append("card identity probe does not pin this SERVICE_ID")
if problems:
    for problem in problems:
        print(f"Refusing: {problem}", file=sys.stderr)
    raise SystemExit(1)
print(f"card identity ok: {service_id}, api {api_name}")
PYEOF

"$POCKETD_BIN" tx service validate-card "$CARD_FILE"

if [ -n "${POCKETD_HOME:-}" ]; then
  SIGNER_ADDRESS="$("$POCKETD_BIN" keys show "$KEY" -a \
    --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME")"
else
  SIGNER_ADDRESS="$("$POCKETD_BIN" keys show "$KEY" -a \
    --keyring-backend "$KEYRING_BACKEND")"
fi
case "$SIGNER_ADDRESS" in
  ''|*[!A-Za-z0-9]*)
    echo "Refusing: pocketd returned an unexpected signer address." >&2
    echo "Nothing was broadcast." >&2
    exit 1
    ;;
esac
echo "signer: $KEY ($SIGNER_ADDRESS) on $NETWORK via $KEYRING_BACKEND keyring"

# Refuse a taken ID unless this is an owner update the caller asked for.
# Capture stdout, stderr, and the exit status separately and classify the
# result strictly: free only on an explicit NotFound, taken only on a
# well formed record for this exact ID, abort on everything else. An RPC
# outage must never read as a free ID.
SHOW_OUT=""
SHOW_ERR=""
SHOW_RESULT_FILE=""
cleanup_show_files() {
  if [ -n "$SHOW_OUT" ]; then rm -f "$SHOW_OUT"; fi
  if [ -n "$SHOW_ERR" ]; then rm -f "$SHOW_ERR"; fi
  if [ -n "$SHOW_RESULT_FILE" ]; then rm -f "$SHOW_RESULT_FILE"; fi
}
trap cleanup_show_files EXIT
SHOW_OUT="$(mktemp "${TMPDIR:-/tmp}/register-show-out.XXXXXX")"
SHOW_ERR="$(mktemp "${TMPDIR:-/tmp}/register-show-err.XXXXXX")"
SHOW_RESULT_FILE="$(mktemp "${TMPDIR:-/tmp}/register-show-result.XXXXXX")"
set +e
"$POCKETD_BIN" query service show-service "$SERVICE_ID" \
  "$@" -o json >"$SHOW_OUT" 2>"$SHOW_ERR"
SHOW_STATUS=$?
set -e
python3 - "$SHOW_STATUS" "$SHOW_OUT" "$SHOW_ERR" "$SERVICE_ID" \
  "$NETWORK" >"$SHOW_RESULT_FILE" <<'PYEOF'
import json
import re
import sys

status = int(sys.argv[1])
with open(sys.argv[2], encoding="utf-8", errors="replace") as handle:
    stdout = handle.read()
with open(sys.argv[3], encoding="utf-8", errors="replace") as handle:
    stderr = handle.read()
service_id = sys.argv[4]
network = sys.argv[5]
combined = stdout + "\n" + stderr


def refuse(reason):
    print(
        f"Refusing: could not confirm whether {service_id} is free on "
        f"{network}: {reason}. Nothing was broadcast. Check the RPC "
        "endpoint and run the script again.",
        file=sys.stderr,
    )
    raise SystemExit(1)


not_found = re.search(
    r"code\s*=\s*NotFound\b"
    r"|service(?:\s+ID)?\s+not\s+found\b",
    combined,
    re.IGNORECASE,
)
if status != 0:
    if not_found and '"owner_address"' not in combined:
        print("free")
        raise SystemExit(0)
    detail = ""
    for line in (stderr + "\n" + stdout).splitlines():
        line = line.strip()
        if line:
            detail = line[:200]
            break
    refuse(
        f"show-service failed with exit {status} without an explicit "
        f"NotFound error ({detail or 'no error output'})"
    )

try:
    record = json.loads(stdout)
except ValueError:
    refuse("show-service exited 0 but returned malformed JSON")
if not isinstance(record, dict) or not isinstance(record.get("service"), dict):
    refuse("show-service exited 0 but returned an unexpected record shape")
service = record["service"]
if service.get("id") != service_id:
    refuse(
        f"show-service returned service id {service.get('id')!r}, "
        f"not {service_id!r}"
    )
owner = service.get("owner_address")
if not isinstance(owner, str) or not owner.strip():
    refuse("show-service record has no owner_address")
if any(char.isspace() or ord(char) < 32 for char in owner):
    refuse("show-service record has a malformed owner_address")
print(f"existing {owner}")
PYEOF
SHOW_RESULT="$(cat "$SHOW_RESULT_FILE")"
cleanup_show_files
SHOW_OUT=""
SHOW_ERR=""
SHOW_RESULT_FILE=""
trap - EXIT

IS_UPDATE=0
case "$SHOW_RESULT" in
  free)
    echo "service ID $SERVICE_ID is free on $NETWORK"
    ;;
  existing\ *)
    OWNER_ADDRESS="${SHOW_RESULT#existing }"
    if [ "${ALLOW_UPDATE:-}" != "1" ]; then
      echo "Refusing: $SERVICE_ID already exists on $NETWORK, owned by" >&2
      echo "$OWNER_ADDRESS. Choose a unique ID, or set ALLOW_UPDATE=1 to" >&2
      echo "update a service you own. Nothing was broadcast." >&2
      exit 1
    fi
    if [ "$OWNER_ADDRESS" != "$SIGNER_ADDRESS" ]; then
      echo "Refusing: $SERVICE_ID is owned by $OWNER_ADDRESS, not by the" >&2
      echo "signer $SIGNER_ADDRESS. Only the owner can update it." >&2
      exit 1
    fi
    IS_UPDATE=1
    echo "updating existing service $SERVICE_ID as its owner"
    ;;
  *)
    echo "Refusing: unexpected result from the existing-service check." >&2
    echo "Nothing was broadcast." >&2
    exit 1
    ;;
esac

# Balance check against the live fee. Only a brand new service that will
# broadcast pays the add_service_fee. An owner update and a dry run
# require only the documented 1 POKT gas buffer. Malformed params or
# balance output fails closed.
if ! PARAMS_JSON="$("$POCKETD_BIN" query service params "$@" -o json)"; then
  echo "Refusing: could not query service params on $NETWORK." >&2
  echo "Nothing was broadcast." >&2
  exit 1
fi
if ! BALANCE_JSON="$("$POCKETD_BIN" query bank balances \
  "$SIGNER_ADDRESS" "$@" -o json)"; then
  echo "Refusing: could not query the signer balance on $NETWORK." >&2
  echo "Nothing was broadcast." >&2
  exit 1
fi
FEE_MODE="new"
if [ "$IS_UPDATE" = "1" ]; then FEE_MODE="update"; fi
if [ "${DRY_RUN:-}" = "1" ]; then FEE_MODE="dry-run"; fi
python3 - "$NETWORK" "$PARAMS_JSON" "$BALANCE_JSON" "$FEE_MODE" <<'PYEOF'
import json
import re
import sys

network = sys.argv[1]
fee_mode = sys.argv[4]
gas_buffer = 1_000_000  # 1 POKT, in upokt


def refuse(reason):
    print(
        f"Refusing: {reason}. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)


def parse_amount(value, label):
    if isinstance(value, bool):
        refuse(f"unexpected {label} amount {value!r}")
    if isinstance(value, int):
        if value < 0:
            refuse(f"unexpected {label} amount {value!r}")
        return value
    if isinstance(value, str) and re.fullmatch(r"0|[1-9][0-9]*", value):
        if len(value) > 30:
            refuse(f"unexpected {label} amount with {len(value)} digits")
        return int(value)
    refuse(f"unexpected {label} amount {value!r}")


try:
    params_doc = json.loads(sys.argv[2])
except ValueError:
    refuse("service params query returned malformed JSON")
params = params_doc.get("params") if isinstance(params_doc, dict) else None
fee_doc = params.get("add_service_fee") if isinstance(params, dict) else None
if not isinstance(fee_doc, dict):
    refuse("service params output has no add_service_fee object")
if fee_doc.get("denom") != "upokt":
    refuse(f"add_service_fee denom is {fee_doc.get('denom')!r}, not upokt")
if "amount" not in fee_doc:
    refuse("add_service_fee has no amount")
fee = parse_amount(fee_doc["amount"], "add_service_fee")

try:
    balance_doc = json.loads(sys.argv[3])
except ValueError:
    refuse("bank balances query returned malformed JSON")
balances = balance_doc.get("balances") if isinstance(balance_doc, dict) else None
if not isinstance(balances, list):
    refuse("bank balances output has no balances list")
balance = 0
for entry in balances:
    if not isinstance(entry, dict):
        refuse("bank balances output has a malformed balance entry")
    denom = entry.get("denom")
    if not isinstance(denom, str) or not denom:
        refuse("bank balances output has an entry with no denom")
    if "amount" not in entry:
        refuse(f"bank balances entry for {denom} has no amount")
    amount = parse_amount(entry["amount"], f"{denom} balance")
    if denom == "upokt":
        balance += amount

if fee_mode == "new":
    required = fee + gas_buffer
    requirement = (
        f"the add_service_fee plus a 1 POKT gas buffer ({required} upokt)"
    )
elif fee_mode == "update":
    required = gas_buffer
    requirement = (
        "a 1 POKT gas buffer (1000000 upokt); an owner update does not "
        "pay the add_service_fee"
    )
else:
    required = gas_buffer
    requirement = (
        "a 1 POKT gas buffer (1000000 upokt); a dry run broadcasts "
        "nothing and does not pay the add_service_fee"
    )
print(
    f"add_service_fee {fee} upokt ({fee / 1_000_000:g} POKT); "
    f"signer balance {balance} upokt ({balance / 1_000_000:g} POKT); "
    f"required for this run: {requirement}"
)
if balance < required:
    refuse(
        f"signer holds {balance} upokt on {network}, below {requirement}. "
        "Fund the account and check the balance again"
    )
PYEOF

if [ "${DRY_RUN:-}" = "1" ]; then
  echo "dry run: generating the unsigned transaction for review"
  mkdir -p build
  "$POCKETD_BIN" tx service add-service "$SERVICE_ID" "$SERVICE_NAME" \
    "$COMPUTE_UNITS" \
    --card-file "$CARD_FILE" \
    --from "$KEY" --keyring-backend "$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    --generate-only -o json > build/unsigned-tx.json
  python3 - build/unsigned-tx.json "$SERVICE_ID" <<'PYEOF'
import json
import sys

tx = json.load(open(sys.argv[1], encoding="utf-8"))
body = tx.get("body") or {}
messages = body.get("messages") or []
print(f"unsigned transaction written to {sys.argv[1]}")
print(f"messages: {len(messages)}")
for message in messages:
    print(
        " ",
        message.get("@type"),
        message.get("service_id") or message.get("serviceId"),
    )
print("review it, then re-run without DRY_RUN=1 to broadcast")
PYEOF
  exit 0
fi

if [ "$NETWORK" = "main" ]; then
  EXPECTED_CONFIRMATION="register $SERVICE_ID on mainnet"
  if [ -n "${CONFIRM_MAINNET_SPEND:-}" ]; then
    if [ "$CONFIRM_MAINNET_SPEND" != "$EXPECTED_CONFIRMATION" ]; then
      echo "Refusing: CONFIRM_MAINNET_SPEND does not match the required" >&2
      echo "confirmation text. Nothing was broadcast." >&2
      exit 1
    fi
  elif [ -t 0 ]; then
    echo "This spends the add_service_fee in real POKT, plus gas, and the"
    echo "service ID $SERVICE_ID is permanent. It cannot be renamed or deleted."
    printf 'Type exactly: %s\n> ' "$EXPECTED_CONFIRMATION"
    read -r TYPED_CONFIRMATION
    if [ "$TYPED_CONFIRMATION" != "$EXPECTED_CONFIRMATION" ]; then
      echo "Refusing: confirmation did not match. Nothing was broadcast." >&2
      exit 1
    fi
  else
    echo "Refusing: Mainnet needs an interactive typed confirmation, or" >&2
    echo "CONFIRM_MAINNET_SPEND set to the exact confirmation text." >&2
    echo "Nothing was broadcast." >&2
    exit 1
  fi
fi

# Beta may skip the prompt. Mainnet never gets --yes from this script, so
# pocketd shows its own confirmation with the fee before signing.
if [ "$NETWORK" = "beta" ]; then
  BROADCAST_JSON="$("$POCKETD_BIN" tx service add-service "$SERVICE_ID" \
    "$SERVICE_NAME" "$COMPUTE_UNITS" \
    --card-file "$CARD_FILE" \
    --from "$KEY" --keyring-backend "$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    --yes -o json)"
else
  BROADCAST_JSON="$("$POCKETD_BIN" tx service add-service "$SERVICE_ID" \
    "$SERVICE_NAME" "$COMPUTE_UNITS" \
    --card-file "$CARD_FILE" \
    --from "$KEY" --keyring-backend "$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    -o json)"
fi
printf '%s\n' "$BROADCAST_JSON"
TXHASH="$(printf '%s' "$BROADCAST_JSON" | python3 -c \
  'import json,sys; print(json.load(sys.stdin).get("txhash", ""))')"
if [ -z "$TXHASH" ]; then
  echo "error: broadcast output carried no txhash" >&2
  exit 1
fi

echo "waiting for $TXHASH to commit on $NETWORK"
ATTEMPT=0
while [ "$ATTEMPT" -lt 30 ]; do
  ATTEMPT=$((ATTEMPT + 1))
  if TX_JSON="$("$POCKETD_BIN" query tx "$TXHASH" "$@" -o json 2>/dev/null)"; then
    CODE="$(printf '%s' "$TX_JSON" | python3 -c \
      'import json,sys; print(json.load(sys.stdin).get("code", ""))')"
    HEIGHT="$(printf '%s' "$TX_JSON" | python3 -c \
      'import json,sys; print(json.load(sys.stdin).get("height", ""))')"
    if [ -n "$CODE" ] && [ "$HEIGHT" != "0" ]; then
      printf '%s\n' "$TX_JSON"
      if [ "$CODE" != "0" ]; then
        echo "error: transaction committed with code $CODE; read raw_log above" >&2
        exit 1
      fi
      echo "committed: code 0 at height $HEIGHT"
      echo "prove it any time with:"
      echo "  SERVICE_ID=$SERVICE_ID EXPECTED_OWNER=$SIGNER_ADDRESS ./examples/verify.sh"
      exit 0
    fi
  fi
  sleep 5
done
echo "error: $TXHASH did not commit within the polling window." >&2
echo "Check it manually: pocketd query tx $TXHASH --network=$NETWORK -o json" >&2
exit 1
