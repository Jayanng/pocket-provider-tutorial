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
#   SERVICE_ID       required, your unique service ID
#   SERVICE_NAME     default: Text Fingerprint
#   API_NAME         default: $SERVICE_ID-api
#   COMPUTE_UNITS    default: 500
#   KEY              keyring key name, default: provider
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

if [ -z "$SERVICE_ID" ]; then
  echo "Refusing: set SERVICE_ID to your own unique service ID." >&2
  echo "The author's text-fingerprint-v1 is already registered on Beta." >&2
  exit 1
fi
case "$SERVICE_ID" in
  *[!A-Za-z0-9_-]*)
    echo "Refusing: SERVICE_ID may use only letters, digits, hyphens, underscores." >&2
    exit 1
    ;;
esac
if [ "${#SERVICE_ID}" -gt 42 ]; then
  echo "Refusing: SERVICE_ID is longer than 42 characters." >&2
  exit 1
fi
case "$COMPUTE_UNITS" in
  ''|*[!0-9]*)
    echo "Refusing: COMPUTE_UNITS must be an integer from 1 to 1048576." >&2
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
if card.get("apis") != [api_name]:
    problems.append(f"card apis {card.get('apis')} do not match API_NAME {api_name}")
probes = (card.get("serving") or {}).get("healthcheck") or []
identity = [
    p for p in probes
    if (p.get("request") or {}).get("path") == "/v1/version"
]
if not identity or (identity[0].get("expect") or {}).get("matches") != f"^{service_id}$":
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
echo "signer: $KEY ($SIGNER_ADDRESS) on $NETWORK via $KEYRING_BACKEND keyring"

# Refuse a taken ID unless this is an owner update the caller asked for.
EXISTING_JSON="$("$POCKETD_BIN" query service show-service "$SERVICE_ID" \
  "$@" -o json 2>/dev/null || true)"
if printf '%s' "$EXISTING_JSON" | grep -q '"owner_address"'; then
  OWNER_ADDRESS="$(printf '%s' "$EXISTING_JSON" | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["service"]["owner_address"])')"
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
  echo "updating existing service $SERVICE_ID as its owner"
else
  echo "service ID $SERVICE_ID is free on $NETWORK"
fi

# Balance check against the live fee, with a gas buffer on Mainnet.
PARAMS_JSON="$("$POCKETD_BIN" query service params "$@" -o json)"
BALANCE_JSON="$("$POCKETD_BIN" query bank balances "$SIGNER_ADDRESS" "$@" -o json)"
python3 - "$NETWORK" "$PARAMS_JSON" "$BALANCE_JSON" <<'PYEOF'
import json
import sys

network = sys.argv[1]
fee = int(json.loads(sys.argv[2])["params"]["add_service_fee"]["amount"])
balances = json.loads(sys.argv[3]).get("balances") or []
balance = sum(
    int(b["amount"]) for b in balances if b.get("denom") == "upokt"
)
# One POKT of buffer above the fee covers the guide gas pattern many times
# over at current prices and keeps the account usable afterwards.
required = fee + 1_000_000
print(
    f"add_service_fee {fee} upokt ({fee / 1_000_000:g} POKT); "
    f"signer balance {balance} upokt ({balance / 1_000_000:g} POKT)"
)
if balance < required:
    print(
        f"Refusing: signer holds {balance} upokt on {network}, below the "
        f"fee plus a 1 POKT gas buffer ({required} upokt). Fund the "
        "account and check the balance again. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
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
