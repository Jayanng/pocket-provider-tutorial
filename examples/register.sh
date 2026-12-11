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
#   GAS_PRICES       default: 1upokt, the service guide pattern. Must be
#                    a positive amount in upokt, at most 4upokt. The cap
#                    limits the price only. It does not prove the final
#                    fee fits the 1 POKT balance buffer, because that
#                    also depends on the adjusted gas estimate: at
#                    4upokt the buffer covers at most 250000 gas, and
#                    at 1upokt at most 1000000 gas.
#   ALLOW_UPDATE=1   update instead of refusing when the ID exists and the
#                    signer is its owner. A broadcasting update also needs
#                    CONFIRM_UPDATE set to the exact text
#                    "update <SERVICE_ID>", or the same text typed at the
#                    prompt. The script prints existing versus new name,
#                    compute units, and card before asking.
#   DRY_RUN=1        validate, check, and generate the unsigned transaction
#                    for review; broadcast nothing
#   ALLOW_LARGE_CARD=1
#                    register a card of 4 KiB or more, which the Service
#                    Audit fails. Refused without this explicit override.
#   POCKETD_TIMEOUT_SECONDS
#                    per-call pocketd timeout, default 60, from 1 to 600
#   TX_POLL_ATTEMPTS commitment polling attempts, default 30, from 1
#                    to 30. Tests shorten this; readers keep the default.
#   TX_POLL_INTERVAL_SECONDS
#                    seconds between commitment polls, default 5, from
#                    0 to 5. Tests shorten this; readers keep the default.
#
# Safety switches fail closed: DRY_RUN, ALLOW_UPDATE, CONFIRM_MAINNET,
# and ALLOW_LARGE_CARD must be exactly 0 or 1 when set. Any other value,
# including true, yes, 01, or an empty value, is refused before any
# pocketd call. Extra command line arguments are refused too.
#
# Balance gate: a brand new service that will broadcast must hold the live
# add_service_fee plus a 1 POKT (1000000 upokt) gas buffer. An owner update
# and a dry run do not pay the add_service_fee, so they require only that
# same 1 POKT gas buffer. The buffer is a minimum balance rule, not a
# proof that every possible adjusted gas estimate fits inside it.
#
# The existing-service check fails closed. The ID counts as free only when
# show-service exits with status exactly 1, stdout is empty, and stderr
# consists of exactly the one documented NotFound line naming this
# service ID, allowing only a final newline: rpc error: code = NotFound
# desc = service ID not found: "<SERVICE_ID>". A CRLF ending is not that
# shape and is refused. It counts as taken only when show-service exits
# zero with a well formed record for this exact ID and a valid bech32
# owner address. Any other outcome, an RPC outage, a timeout, malformed
# JSON, duplicate JSON keys, a missing owner, extra output beside the
# NotFound line, or a NotFound for a different ID, aborts before
# anything is broadcast.
#
# Output strictness is uniform for every pocketd JSON surface, query
# and transaction alike: stdout is captured to a file, never through
# shell command substitution, which would silently strip NUL bytes.
# The captured bytes must decode as strict UTF-8, carry no NUL byte,
# and parse as one whole JSON document with duplicate keys refused.
# A successful query must also write nothing to stderr. Pagination
# metadata is required wherever --page-count-total is requested.
# Params and balance pages are read from files, never passed as
# command line arguments, so a large params document cannot hit the
# argument length limit. The broadcast response is not the commitment
# authority: only a valid txhash is taken from it, its code and height
# are ignored, and the query tx result for that exact hash decides
# commitment.
#
# The card gate checks the schema, rpc_types, and every required
# section, and scans for placeholders after bounded repeated
# percent-decoding, so an encoded placeholder or a your-domain host
# under any top level domain is refused. The exact gated card bytes
# are copied to a private temporary file, and validation, the update
# comparison, the dry run, and the broadcast all use that copy, so
# swapping the card file after the gate cannot change what is sent.
# A dry run parses the unsigned transaction before moving it into
# place: exactly one MsgAddService message matching this service ID,
# name, and compute units, or the artifact is deleted and the run
# fails.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$#" -gt 1 ]; then
  echo "Refusing: expected at most one argument, beta or main." >&2
  echo "Usage: $0 [beta|main]" >&2
  exit 1
fi
NETWORK="${1:-beta}"
if [ "$NETWORK" != "beta" ] && [ "$NETWORK" != "main" ]; then
  echo "Usage: $0 [beta|main]" >&2
  exit 1
fi

# Safety switches and set-but-empty values fail closed, before defaults
# can quietly turn a typo into a broadcast.
for SWITCH in DRY_RUN ALLOW_UPDATE CONFIRM_MAINNET ALLOW_LARGE_CARD; do
  eval "SWITCH_SET=\${$SWITCH+x}"
  if [ -n "$SWITCH_SET" ]; then
    eval "SWITCH_VALUE=\$$SWITCH"
    if [ "$SWITCH_VALUE" != "0" ] && [ "$SWITCH_VALUE" != "1" ]; then
      echo "Refusing: $SWITCH must be exactly 0 or 1 when set," >&2
      echo "not '$SWITCH_VALUE'. Nothing was broadcast." >&2
      exit 1
    fi
  fi
done
for VALUE_NAME in SERVICE_ID SERVICE_NAME API_NAME COMPUTE_UNITS KEY \
  KEYRING_BACKEND CARD_FILE GAS_PRICES POCKETD_BIN POCKETD_HOME \
  POCKETD_NODE DOCS_URL SPEC_URL OPERATOR_DOCS_URL \
  CONFIRM_MAINNET_SPEND CONFIRM_UPDATE POCKETD_TIMEOUT_SECONDS \
  TX_POLL_ATTEMPTS TX_POLL_INTERVAL_SECONDS; do
  eval "VALUE_SET=\${$VALUE_NAME+x}"
  if [ -n "$VALUE_SET" ]; then
    eval "VALUE_TEXT=\$$VALUE_NAME"
    if [ -z "$VALUE_TEXT" ]; then
      echo "Refusing: $VALUE_NAME is set but empty. Set it to a real" >&2
      echo "value or unset it. Nothing was broadcast." >&2
      exit 1
    fi
  fi
done
POCKETD_TIMEOUT_SECONDS="${POCKETD_TIMEOUT_SECONDS:-60}"
case "$POCKETD_TIMEOUT_SECONDS" in
  ''|*[!0-9]*|0?*)
    echo "Refusing: POCKETD_TIMEOUT_SECONDS must be an integer from" >&2
    echo "1 to 600." >&2
    exit 1
    ;;
esac
if [ "${#POCKETD_TIMEOUT_SECONDS}" -gt 3 ] \
  || [ "$POCKETD_TIMEOUT_SECONDS" -lt 1 ] \
  || [ "$POCKETD_TIMEOUT_SECONDS" -gt 600 ]; then
  echo "Refusing: POCKETD_TIMEOUT_SECONDS must be an integer from" >&2
  echo "1 to 600." >&2
  exit 1
fi
TX_POLL_ATTEMPTS="${TX_POLL_ATTEMPTS:-30}"
case "$TX_POLL_ATTEMPTS" in
  ''|*[!0-9]*|0?*)
    echo "Refusing: TX_POLL_ATTEMPTS must be an integer from 1 to 30." >&2
    exit 1
    ;;
esac
if [ "${#TX_POLL_ATTEMPTS}" -gt 2 ] || [ "$TX_POLL_ATTEMPTS" -lt 1 ] \
  || [ "$TX_POLL_ATTEMPTS" -gt 30 ]; then
  echo "Refusing: TX_POLL_ATTEMPTS must be an integer from 1 to 30." >&2
  exit 1
fi
TX_POLL_INTERVAL_SECONDS="${TX_POLL_INTERVAL_SECONDS:-5}"
case "$TX_POLL_INTERVAL_SECONDS" in
  ''|*[!0-9]*|0?*)
    echo "Refusing: TX_POLL_INTERVAL_SECONDS must be an integer from" >&2
    echo "0 to 5." >&2
    exit 1
    ;;
esac
if [ "${#TX_POLL_INTERVAL_SECONDS}" -gt 1 ] \
  || [ "$TX_POLL_INTERVAL_SECONDS" -gt 5 ]; then
  echo "Refusing: TX_POLL_INTERVAL_SECONDS must be an integer from" >&2
  echo "0 to 5." >&2
  exit 1
fi

# Run one pocketd call with an internal timeout so a hung RPC endpoint
# cannot hang the script forever. Query calls get no terminal input.
# The broadcast call passes --tty so the pocketd confirmation prompt on
# Mainnet still reads from the terminal.
run_with_timeout() {
  TIMEOUT_SECONDS="$1"
  shift
  TTY_MODE=0
  if [ "${1:-}" = "--tty" ]; then
    TTY_MODE=1
    shift
  fi
  python3 -I - "$TIMEOUT_SECONDS" "$TTY_MODE" "$@" <<'PYEOF'
import subprocess
import sys

timeout = float(sys.argv[1])
tty_mode = sys.argv[2] == "1"
command = sys.argv[3:]
stdin = subprocess.DEVNULL
tty = None
if tty_mode:
    try:
        tty = open("/dev/tty", "rb")
        stdin = tty
    except OSError:
        stdin = subprocess.DEVNULL
try:
    result = subprocess.run(command, timeout=timeout, stdin=stdin)
except subprocess.TimeoutExpired:
    print(
        f"error: pocketd call timed out after {timeout:g} seconds: "
        + " ".join(command[:4]),
        file=sys.stderr,
    )
    raise SystemExit(124)
except OSError as exc:
    print(f"error: could not run pocketd: {exc}", file=sys.stderr)
    raise SystemExit(1)
finally:
    if tty is not None:
        tty.close()
raise SystemExit(result.returncode)
PYEOF
}

# Every temporary file this script creates is registered here and
# removed by one exit trap, whichever phase the script ends in. The
# private gated card copy lives only for this run.
SHOW_OUT=""
SHOW_ERR=""
SHOW_RESULT_FILE=""
SIGNER_OUT_FILE=""
SIGNER_ERR_FILE=""
PRIVATE_CARD_FILE=""
QUERY_ERR_FILE=""
PARAMS_FILE=""
BALANCE_PAGE_FILE=""
BALANCE_PAGES_DIR=""
UNSIGNED_TMP=""
BROADCAST_OUT_FILE=""
BROADCAST_ERR_FILE=""
TX_OUT_FILE=""
TX_ERR_FILE=""
cleanup_register_temps() {
  local temp_file
  for temp_file in "$SHOW_OUT" "$SHOW_ERR" "$SHOW_RESULT_FILE" \
    "$SIGNER_OUT_FILE" "$SIGNER_ERR_FILE" "$PRIVATE_CARD_FILE" \
    "$QUERY_ERR_FILE" "$PARAMS_FILE" "$BALANCE_PAGE_FILE" \
    "$UNSIGNED_TMP" "$BROADCAST_OUT_FILE" "$BROADCAST_ERR_FILE" \
    "$TX_OUT_FILE" "$TX_ERR_FILE"; do
    if [ -n "$temp_file" ]; then rm -f "$temp_file"; fi
  done
  if [ -n "$BALANCE_PAGES_DIR" ]; then
    rm -rf "$BALANCE_PAGES_DIR"
  fi
}
trap cleanup_register_temps EXIT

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
SERVICE_ID_LOWER="$(printf '%s' "$SERVICE_ID" | tr '[:upper:]' '[:lower:]')"
case "$SERVICE_ID_LOWER" in
  *your-unique-suffix*|*replace-with*|*replace_with*|*pokt1replace*)
    echo "Refusing: SERVICE_ID still carries a tutorial placeholder." >&2
    echo "Choose your own unique ID." >&2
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
if [ "${#API_NAME}" -gt 64 ]; then
  echo "Refusing: API_NAME is longer than 64 characters." >&2
  exit 1
fi
case "$API_NAME" in
  *your-unique-suffix*|*replace-with*|*pokt1replace*)
    echo "Refusing: API_NAME still carries a tutorial placeholder." >&2
    echo "Choose your own unique API name." >&2
    exit 1
    ;;
esac
if [ "${#KEY}" -gt 64 ]; then
  echo "Refusing: KEY is longer than 64 characters." >&2
  exit 1
fi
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

# Gas price: a positive upokt amount, capped at 4upokt. The cap limits
# the price only and does not calculate the adjusted gas estimate, so
# it cannot by itself prove the fee fits the 1 POKT balance buffer. At
# 4upokt that buffer covers at most 250000 adjusted gas. The author's
# registration used 152487 gas, about 231000 with the 1.5 adjustment,
# so 4upokt would have priced that fee near 0.93 POKT. A larger card or
# a higher estimate can exceed the buffer.
python3 -I - "$GAS_PRICES" <<'PYEOF'
import re
import sys
from decimal import Decimal, InvalidOperation

raw = sys.argv[1]
match = re.fullmatch(r"([0-9]+(?:\.[0-9]{1,6})?)upokt", raw)
if not match:
    print(
        "Refusing: GAS_PRICES must be a positive amount in upokt, "
        f"for example 1upokt, not {raw!r}. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
try:
    value = Decimal(match.group(1))
except InvalidOperation:
    value = Decimal(0)
if value <= 0 or value > 4:
    print(
        "Refusing: GAS_PRICES must be above 0 and at most 4upokt. "
        "The cap limits price only; it does not prove the fee fits "
        "the 1 POKT balance buffer. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
PYEOF

# Path and node values must never look like flags. Every flag below is
# also passed in --flag=value form, so a value cannot be reparsed as a
# separate option.
for PATH_VALUE in "$CARD_FILE" "$POCKETD_BIN" \
  "${POCKETD_HOME:-}" "${POCKETD_NODE:-}"; do
  case "$PATH_VALUE" in
    -*)
      echo "Refusing: CARD_FILE, POCKETD_BIN, POCKETD_HOME, and" >&2
      echo "POCKETD_NODE must not start with a hyphen." >&2
      exit 1
      ;;
  esac
done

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

case "$KEYRING_BACKEND" in
  os|file|kwallet|pass|test|memory)
    ;;
  *)
    echo "Refusing: KEYRING_BACKEND must be exactly one of os, file," >&2
    echo "kwallet, pass, test, or memory, in lowercase. Got" >&2
    echo "'$KEYRING_BACKEND'. Nothing was broadcast." >&2
    exit 1
    ;;
esac

# Build the shared pocketd flags without Bash arrays, so this also runs on
# the Bash 3.2 that ships with macOS under set -u.
set -- --network="$NETWORK"
if [ -n "${POCKETD_HOME:-}" ]; then set -- "$@" --home="$POCKETD_HOME"; fi
if [ -n "${POCKETD_NODE:-}" ]; then set -- "$@" --node="$POCKETD_NODE"; fi

if [ ! -f "$CARD_FILE" ]; then
  if [ -z "${DOCS_URL:-}" ] || [ -z "${SPEC_URL:-}" ] || [ -z "${OPERATOR_DOCS_URL:-}" ]; then
    echo "Refusing: $CARD_FILE does not exist and DOCS_URL, SPEC_URL, and" >&2
    echo "OPERATOR_DOCS_URL are not all set, so the card cannot be generated." >&2
    echo "Generate it first with examples/make-card.py. See docs/04-generate-and-validate-the-card.md." >&2
    exit 1
  fi
  if [ "${ALLOW_LARGE_CARD:-0}" = "1" ]; then
    python3 examples/make-card.py \
      --service-id "$SERVICE_ID" \
      --api-name "$API_NAME" \
      --docs-url "$DOCS_URL" \
      --spec-url "$SPEC_URL" \
      --operator-docs-url "$OPERATOR_DOCS_URL" \
      --allow-large-card \
      --output "$CARD_FILE"
  else
    python3 examples/make-card.py \
      --service-id "$SERVICE_ID" \
      --api-name "$API_NAME" \
      --docs-url "$DOCS_URL" \
      --spec-url "$SPEC_URL" \
      --operator-docs-url "$OPERATOR_DOCS_URL" \
      --output "$CARD_FILE"
  fi
fi

# The gate writes the exact bytes it approved to this private copy.
# Everything after the gate uses the copy, never the original path.
PRIVATE_CARD_FILE="$(mktemp "${TMPDIR:-/tmp}/register-card.XXXXXX")"
chmod 600 "$PRIVATE_CARD_FILE"
python3 -I - "$CARD_FILE" "$SERVICE_ID" "$API_NAME" \
  "${ALLOW_LARGE_CARD:-0}" "$PRIVATE_CARD_FILE" <<'PYEOF'
import datetime
import importlib.util
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import unquote

card_path = Path(sys.argv[1])
service_id, api_name = sys.argv[2], sys.argv[3]
allow_large = sys.argv[4] == "1"
private_card_path = Path(sys.argv[5])
problems = []

try:
    raw = card_path.read_bytes()
except OSError as exc:
    print(f"Refusing: could not read card file {card_path}: {exc}",
          file=sys.stderr)
    raise SystemExit(1)
if len(raw) >= 4096 and not allow_large:
    problems.append(
        f"card is {len(raw)} bytes, at or above the 4 KiB Service "
        "Audit limit. Shorten it, or set ALLOW_LARGE_CARD=1 to "
        "register it anyway"
    )
def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


if b"\x00" in raw:
    print("Refusing: card file contains a NUL byte. "
          "Nothing was broadcast.", file=sys.stderr)
    raise SystemExit(1)
try:
    text = raw.decode("utf-8")
    card = json.loads(text, object_pairs_hook=strict_object)
except (UnicodeDecodeError, ValueError) as exc:
    print(f"Refusing: card file is not strict UTF-8 JSON ({exc}). "
          "Nothing was broadcast.", file=sys.stderr)
    raise SystemExit(1)

# Unreplaced placeholders must never reach a permanent registration.
# Scan the raw text and its bounded repeated percent-decoded forms,
# so single, double, or triple encoding cannot hide a placeholder
# from the check. Decoding never grows the text, and the round count
# is capped, so the scan always terminates.
placeholder_patterns = [
    (r"__[a-z0-9_]+__", "an unreplaced __PLACEHOLDER__"),
    (r"replace_with", "a REPLACE_WITH placeholder"),
    (r"replace-with", "a replace-with placeholder"),
    (r"example\.(?:org|com|net)\b", "a reserved example host"),
    (r"your-domain\.[a-z]{2,}\b",
     "the your-domain placeholder host under some top level domain"),
    (r"your-unique-suffix", "the tutorial placeholder suffix"),
    (r"pokt1replace", "a placeholder Pocket address"),
]
scan_forms = [text.lower()]
current_form = text
for _ in range(5):
    if "%" not in current_form:
        break
    decoded_form = unquote(current_form, errors="replace")
    if decoded_form == current_form:
        break
    scan_forms.append(decoded_form.lower())
    current_form = decoded_form
for pattern, label in placeholder_patterns:
    if any(re.search(pattern, form) for form in scan_forms):
        problems.append(f"card still contains {label}")

# Reuse the exact URL rules from make-card.py, so a hand written card
# is held to the same bar as a generated one: public https, no
# credentials, no reserved or loopback hosts.
spec = importlib.util.spec_from_file_location(
    "make_card", "examples/make-card.py"
)
make_card = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_card)


class Refuse(Exception):
    pass


class StubParser:
    @staticmethod
    def error(message):
        raise Refuse(message)


def check_url(label, value):
    if not isinstance(value, str) or not value:
        problems.append(f"card {label} is missing or not a string")
        return
    try:
        make_card.validate_url(StubParser, label, value)
    except Refuse as exc:
        problems.append(f"card {label} refused: {exc}")


if not isinstance(card, dict):
    problems.append("card is not a JSON object")
    card = {}
if card.get("apis") != [api_name]:
    problems.append(
        f"card apis {card.get('apis')} do not match API_NAME {api_name}"
    )
if card.get("schema") != "pocket-service-card/v1":
    problems.append(
        f"card schema {card.get('schema')!r} is not "
        "pocket-service-card/v1"
    )
if card.get("access") != "public":
    problems.append(f"card access {card.get('access')!r} is not public")
if not isinstance(card.get("description"), str) or not card.get(
    "description"
):
    problems.append("card description section is missing or empty")
if card.get("results") != "deterministic":
    problems.append(
        f"card results {card.get('results')!r} is not deterministic"
    )
rpc_types = card.get("rpc_types")
if not isinstance(rpc_types, list) or not rpc_types:
    problems.append("card rpc_types section is missing or empty")
else:
    rest_entries = [
        entry for entry in rpc_types
        if isinstance(entry, dict) and entry.get("type") == "REST"
    ]
    if len(rest_entries) != 1:
        problems.append(
            "card rpc_types must carry exactly one REST entry, "
            f"found {len(rest_entries)}"
        )
    for index, entry in enumerate(rpc_types):
        if not isinstance(entry, dict):
            problems.append(f"card rpc_types[{index}] is not an object")
            continue
        for field in ("backend_hint", "intent", "notes"):
            if not isinstance(entry.get(field), str) or not entry.get(
                field
            ):
                problems.append(
                    f"card rpc_types[{index}].{field} is missing"
                )
check_url("docs", card.get("docs"))
specs = card.get("specs")
if not isinstance(specs, list) or not specs:
    problems.append("card specs is missing or empty")
else:
    for index, entry in enumerate(specs):
        if not isinstance(entry, dict):
            problems.append(f"card specs[{index}] is not an object")
            continue
        if entry.get("api") != api_name:
            problems.append(
                f"card specs[{index}].api {entry.get('api')!r} does "
                f"not match API_NAME {api_name}"
            )
        if entry.get("kind") != "openapi":
            problems.append(
                f"card specs[{index}].kind {entry.get('kind')!r} is "
                "not openapi"
            )
        check_url(f"specs[{index}].url", entry.get("url"))
serving = card.get("serving")
if not isinstance(serving, dict):
    problems.append("card serving section is missing")
    serving = {}
for field in ("backend", "notes"):
    if not isinstance(serving.get(field), str) or not serving.get(field):
        problems.append(f"card serving.{field} section is missing")
implementations = serving.get("implementations")
if (
    not isinstance(implementations, list)
    or not implementations
    or not all(
        isinstance(entry, str) and entry for entry in implementations
    )
):
    problems.append(
        "card serving.implementations section is missing or empty"
    )
for field in ("min_disk_gb", "min_ram_gb"):
    value = serving.get(field)
    if isinstance(value, bool) or not isinstance(value, (int, float)) \
        or value <= 0:
        problems.append(
            f"card serving.{field} section is missing or not positive"
        )
check_url("serving.docs", serving.get("docs"))
probes = serving.get("healthcheck")
if not isinstance(probes, list):
    probes = []
identity = [
    probe for probe in probes
    if isinstance(probe, dict)
    and isinstance(probe.get("request"), dict)
    and probe["request"].get("path") == "/v1/version"
]
if len(identity) != 1:
    problems.append(
        f"card must carry exactly one identity probe on /v1/version, "
        f"found {len(identity)}"
    )
else:
    probe = identity[0]
    if probe["request"].get("method") != "GET":
        problems.append("card identity probe method must be GET")
    expect = probe.get("expect")
    if not isinstance(expect, dict):
        problems.append("card identity probe has no expect object")
    else:
        if expect.get("json_path") != "$.service":
            problems.append(
                "card identity probe json_path must be $.service"
            )
        if expect.get("matches") != f"^{service_id}$":
            problems.append(
                "card identity probe does not pin this SERVICE_ID"
            )
updated = card.get("updated")
if not isinstance(updated, str) or not re.fullmatch(
    r"\d{4}-\d{2}-\d{2}", updated or ""
):
    problems.append("card updated must be a date in YYYY-MM-DD form")
else:
    try:
        parsed_date = datetime.date.fromisoformat(updated)
    except ValueError:
        problems.append(f"card updated {updated!r} is not a real date")
    else:
        utc_today = datetime.datetime.now(
            datetime.timezone.utc
        ).date()
        if parsed_date > utc_today:
            problems.append(
                f"card updated {updated} is after the current UTC date"
            )
if problems:
    for problem in problems:
        print(f"Refusing: {problem}. Nothing was broadcast.",
              file=sys.stderr)
    raise SystemExit(1)
# Copy the exact gated bytes to the private temporary file. From
# here on, validation, comparison, dry run, and broadcast all read
# the copy, so replacing the original card file after this gate
# cannot change what is registered.
try:
    fd = os.open(
        private_card_path, os.O_WRONLY | os.O_TRUNC, 0o600
    )
    with os.fdopen(fd, "wb") as handle:
        handle.write(raw)
except OSError as exc:
    print(
        f"Refusing: could not copy the gated card to a private "
        f"temporary file: {exc}. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
print(f"card identity ok: {service_id}, api {api_name}, "
      f"{len(raw)} bytes")
PYEOF

run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
  "$POCKETD_BIN" tx service validate-card "$PRIVATE_CARD_FILE"

SIGNER_OUT_FILE="$(mktemp "${TMPDIR:-/tmp}/register-signer-out.XXXXXX")"
SIGNER_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/register-signer-err.XXXXXX")"
if [ -n "${POCKETD_HOME:-}" ]; then
  run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
    "$POCKETD_BIN" keys show "$KEY" -a \
    --keyring-backend="$KEYRING_BACKEND" --home="$POCKETD_HOME" \
    >"$SIGNER_OUT_FILE" 2>"$SIGNER_ERR_FILE"
else
  run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
    "$POCKETD_BIN" keys show "$KEY" -a \
    --keyring-backend="$KEYRING_BACKEND" \
    >"$SIGNER_OUT_FILE" 2>"$SIGNER_ERR_FILE"
fi
if [ -s "$SIGNER_ERR_FILE" ]; then
  cat "$SIGNER_ERR_FILE" >&2
fi
SIGNER_ADDRESS="$(python3 -I - "$SIGNER_OUT_FILE" <<'PYEOF'
import sys
from pathlib import Path

raw = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw:
    print(
        "Refusing: pocketd keys show output contains a NUL byte. "
        "Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
try:
    address = raw.decode("utf-8")
except UnicodeDecodeError as exc:
    print(
        f"Refusing: pocketd keys show output is not strict UTF-8 "
        f"({exc}). Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
# One address, allowing only a final newline.
if address.endswith("\n"):
    address = address[:-1]

CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def valid_pokt_address(address):
    if len(address) != 43 or not address.startswith("pokt1"):
        return False
    data_part = address[5:]
    if any(char not in CHARSET for char in data_part):
        return False
    values = [CHARSET.index(char) for char in data_part]
    # Bech32 checksum over hrp "pokt": expand the hrp, then polymod.
    expanded = [ord(char) >> 5 for char in "pokt"] + [0] + [
        ord(char) & 31 for char in "pokt"
    ]
    checksum = 1
    generators = [0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD,
                  0x2A1462B3]
    for value in expanded + values:
        top = checksum >> 25
        checksum = ((checksum & 0x1FFFFFF) << 5) ^ value
        for index in range(5):
            if (top >> index) & 1:
                checksum ^= generators[index]
    if checksum != 1:
        return False
    # The 32 data values before the 6 checksum values must decode to
    # exactly 20 payload bytes with no leftover padding bits set.
    payload_values = values[:-6]
    accumulator = 0
    bits = 0
    payload = []
    for value in payload_values:
        accumulator = (accumulator << 5) | value
        bits += 5
        while bits >= 8:
            bits -= 8
            payload.append((accumulator >> bits) & 0xFF)
    return len(payload) == 20 and bits < 5 and (
        (accumulator << (8 - bits)) & 0xFF
    ) == 0


if not valid_pokt_address(address):
    print(
        "Refusing: pocketd returned an unexpected signer address "
        f"{address!r}; it is not a valid pokt bech32 address "
        "with a correct checksum. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)
print(address)
PYEOF
)"
echo "signer: $KEY ($SIGNER_ADDRESS) on $NETWORK via $KEYRING_BACKEND keyring"

# Refuse a taken ID unless this is an owner update the caller asked for.
# Capture stdout, stderr, and the exit status separately and classify the
# result strictly: free only on the exact live NotFound error naming
# this ID, taken only on a
# well formed record for this exact ID, abort on everything else. An RPC
# outage must never read as a free ID.
SHOW_OUT="$(mktemp "${TMPDIR:-/tmp}/register-show-out.XXXXXX")"
SHOW_ERR="$(mktemp "${TMPDIR:-/tmp}/register-show-err.XXXXXX")"
SHOW_RESULT_FILE="$(mktemp "${TMPDIR:-/tmp}/register-show-result.XXXXXX")"
set +e
run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
  "$POCKETD_BIN" query service show-service "$SERVICE_ID" \
  "$@" -o json >"$SHOW_OUT" 2>"$SHOW_ERR"
SHOW_STATUS=$?
set -e
python3 -I - "$SHOW_STATUS" "$SHOW_OUT" "$SHOW_ERR" "$SERVICE_ID" \
  "$NETWORK" >"$SHOW_RESULT_FILE" <<'PYEOF'
import json
import re
import sys

status = int(sys.argv[1])
service_id = sys.argv[4]
network = sys.argv[5]


def refuse(reason):
    print(
        f"Refusing: could not confirm whether {service_id} is free on "
        f"{network}: {reason}. Nothing was broadcast. Check the RPC "
        "endpoint and run the script again.",
        file=sys.stderr,
    )
    raise SystemExit(1)


# Read the captured bytes strictly. Shell command substitution would
# strip NUL bytes and lenient decoding would replace invalid UTF-8,
# either of which could turn corrupt output into a passing record or
# a free ID. No newline translation happens on bytes, so a CRLF
# terminated NotFound line stays CRLF and is refused below.
from pathlib import Path

streams = {}
for label, path in (("stdout", sys.argv[2]), ("stderr", sys.argv[3])):
    raw = Path(path).read_bytes()
    if b"\x00" in raw:
        refuse(f"show-service {label} contains a NUL byte")
    try:
        streams[label] = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        refuse(f"show-service {label} is not strict UTF-8 ({exc})")
stdout = streams["stdout"]
stderr = streams["stderr"]


# The exact live error shape, verified against Beta. Free requires
# exit status exactly 1, empty stdout, and stderr consisting of
# exactly this one documented line naming this service ID, allowing
# only a final newline. Extra warnings, a second line, trailing
# content, the line on stdout, or any other status must never read
# as free.
exact_not_found_line = (
    'rpc error: code = NotFound desc = service ID not found: "'
    + service_id
    + '"'
)
if status != 0:
    if (
        status == 1
        and stdout == ""
        and stderr in (exact_not_found_line, exact_not_found_line + "\n")
    ):
        print(json.dumps({"state": "free"}))
        raise SystemExit(0)
    detail = ""
    for line in (stderr + "\n" + stdout).splitlines():
        line = line.strip()
        if line:
            detail = line[:200]
            break
    refuse(
        f"show-service failed with exit {status} without the sole "
        f"exact NotFound line for this ID on stderr "
        f"({detail or 'no error output'})"
    )
if stderr:
    refuse("show-service exited 0 but also wrote to stderr")

CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"


def valid_pokt_address(address):
    if not isinstance(address, str):
        return False
    if len(address) != 43 or not address.startswith("pokt1"):
        return False
    data_part = address[5:]
    if any(char not in CHARSET for char in data_part):
        return False
    values = [CHARSET.index(char) for char in data_part]
    expanded = [ord(char) >> 5 for char in "pokt"] + [0] + [
        ord(char) & 31 for char in "pokt"
    ]
    checksum = 1
    generators = [0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD,
                  0x2A1462B3]
    for value in expanded + values:
        top = checksum >> 25
        checksum = ((checksum & 0x1FFFFFF) << 5) ^ value
        for index in range(5):
            if (top >> index) & 1:
                checksum ^= generators[index]
    if checksum != 1:
        return False
    accumulator = 0
    bits = 0
    payload = []
    for value in values[:-6]:
        accumulator = (accumulator << 5) | value
        bits += 5
        while bits >= 8:
            bits -= 8
            payload.append((accumulator >> bits) & 0xFF)
    return len(payload) == 20 and bits < 5 and (
        (accumulator << (8 - bits)) & 0xFF
    ) == 0


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


try:
    record = json.loads(stdout, object_pairs_hook=strict_object)
except ValueError as exc:
    refuse(f"show-service exited 0 but returned malformed JSON ({exc})")
if not isinstance(record, dict) or not isinstance(record.get("service"), dict):
    refuse("show-service exited 0 but returned an unexpected record shape")
service = record["service"]
if service.get("id") != service_id:
    refuse(
        f"show-service returned service id {service.get('id')!r}, "
        f"not {service_id!r}"
    )
owner = service.get("owner_address")
if not valid_pokt_address(owner):
    refuse(
        "show-service record owner_address is not a valid pokt "
        "bech32 address with a correct checksum"
    )
name = service.get("name")
if not isinstance(name, str) or not name:
    refuse("show-service record has no name")
units = service.get("compute_units_per_relay")
if (
    not isinstance(units, str)
    or len(units) > 7
    or not re.fullmatch(r"0|[1-9][0-9]*", units or "")
):
    refuse("show-service record has no well formed compute units")
metadata = service.get("metadata")
card_b64 = metadata.get("card") if isinstance(metadata, dict) else None
if card_b64 is not None and not isinstance(card_b64, str):
    refuse("show-service record card is not a string")
print(json.dumps({
    "state": "existing",
    "owner": owner,
    "name": name,
    "compute_units_per_relay": units,
    "card_b64": card_b64 or "",
}))
PYEOF
read_show_field() {
  python3 -I - "$SHOW_RESULT_FILE" "$1" <<'PYEOF'
import json
import sys


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


with open(sys.argv[1], encoding="utf-8") as handle:
    print(json.load(handle, object_pairs_hook=strict_object)[sys.argv[2]])
PYEOF
}
SHOW_STATE="$(read_show_field state)"

IS_UPDATE=0
case "$SHOW_STATE" in
  free)
    echo "service ID $SERVICE_ID is free on $NETWORK"
    ;;
  existing)
    OWNER_ADDRESS="$(read_show_field owner)"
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
    # Repricing guard: show exactly what changes before anything is
    # signed, so a stale name, price, or card cannot slip through.
    python3 -I - "$SHOW_RESULT_FILE" "$SERVICE_NAME" "$COMPUTE_UNITS" \
      "$PRIVATE_CARD_FILE" <<'PYEOF'
import base64
import hashlib
import json
import sys
from pathlib import Path

def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


with open(sys.argv[1], encoding="utf-8") as handle:
    existing = json.load(handle, object_pairs_hook=strict_object)
new_name, new_units = sys.argv[2], sys.argv[3]
new_card = Path(sys.argv[4]).read_bytes()
print("update comparison, existing -> new:")
print(f"  name: {existing['name']!r} -> {new_name!r}")
print(
    "  compute units per relay: "
    f"{existing['compute_units_per_relay']} -> {new_units}"
)
if existing.get("card_b64"):
    try:
        old_card = base64.b64decode(existing["card_b64"], validate=True)
    except ValueError:
        old_card = b""
    if old_card:
        print(
            f"  card: {len(old_card)} bytes sha256 "
            f"{hashlib.sha256(old_card).hexdigest()} -> "
            f"{len(new_card)} bytes sha256 "
            f"{hashlib.sha256(new_card).hexdigest()}"
        )
    else:
        print("  card: existing card did not decode as base64")
else:
    print(
        "  card: no card stored -> "
        f"{len(new_card)} bytes sha256 "
        f"{hashlib.sha256(new_card).hexdigest()}"
    )
PYEOF
    if [ "${DRY_RUN:-}" != "1" ]; then
      EXPECTED_UPDATE_CONFIRMATION="update $SERVICE_ID"
      if [ -n "${CONFIRM_UPDATE:-}" ]; then
        if [ "$CONFIRM_UPDATE" != "$EXPECTED_UPDATE_CONFIRMATION" ]; then
          echo "Refusing: CONFIRM_UPDATE does not match the required" >&2
          echo "confirmation text. Nothing was broadcast." >&2
          exit 1
        fi
      elif [ -t 0 ]; then
        echo "An update replaces the name, price, and card above and"
        echo "costs gas only. It does not pay the add_service_fee."
        printf 'Type exactly: %s\n> ' "$EXPECTED_UPDATE_CONFIRMATION"
        read -r TYPED_UPDATE_CONFIRMATION
        if [ "$TYPED_UPDATE_CONFIRMATION" != \
          "$EXPECTED_UPDATE_CONFIRMATION" ]; then
          echo "Refusing: confirmation did not match." >&2
          echo "Nothing was broadcast." >&2
          exit 1
        fi
      else
        echo "Refusing: a broadcasting update needs CONFIRM_UPDATE" >&2
        echo "set to the exact confirmation text, or an interactive" >&2
        echo "terminal. Nothing was broadcast." >&2
        exit 1
      fi
    fi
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
QUERY_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/register-query-err.XXXXXX")"
PARAMS_FILE="$(mktemp "${TMPDIR:-/tmp}/register-params.XXXXXX")"
BALANCE_PAGE_FILE="$(mktemp "${TMPDIR:-/tmp}/register-balance-page.XXXXXX")"
BALANCE_PAGES_DIR="$(mktemp -d "${TMPDIR:-/tmp}/register-balances.XXXXXX")"
# Params stdout goes to a file and is read from that file below. It
# never travels through shell substitution, which strips NUL bytes,
# and never through a command line argument, which a large params
# document would overflow.
if ! run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
  "$POCKETD_BIN" query service params "$@" -o json \
  >"$PARAMS_FILE" 2>"$QUERY_ERR_FILE"; then
  cat "$QUERY_ERR_FILE" >&2
  echo "Refusing: could not query service params on $NETWORK." >&2
  echo "Nothing was broadcast." >&2
  exit 1
fi
if [ -s "$QUERY_ERR_FILE" ]; then
  cat "$QUERY_ERR_FILE" >&2
  echo "Refusing: service params query exited 0 but also wrote to" >&2
  echo "stderr. Nothing was broadcast." >&2
  exit 1
fi
# Page through every balance page. A next_key that is never followed
# could hide the upokt balance, and a repeated next_key must not loop.
PAGE_KEY=""
SEEN_PAGE_KEYS=" "
PAGE_COUNT=0
EXPECTED_BALANCE_TOTAL=""
COLLECTED_BALANCE_ENTRIES=0
while :; do
  PAGE_COUNT=$((PAGE_COUNT + 1))
  if [ "$PAGE_COUNT" -gt 100 ]; then
    echo "Refusing: balance pagination did not finish within 100" >&2
    echo "pages. Nothing was broadcast." >&2
    exit 1
  fi
  if [ -n "$PAGE_KEY" ]; then
    if ! run_with_timeout \
      "$POCKETD_TIMEOUT_SECONDS" "$POCKETD_BIN" query bank balances \
      "$SIGNER_ADDRESS" "$@" --page-limit=1000 --page-count-total \
      --page-key="$PAGE_KEY" -o json \
      >"$BALANCE_PAGE_FILE" 2>"$QUERY_ERR_FILE"; then
      cat "$QUERY_ERR_FILE" >&2
      echo "Refusing: could not query the signer balance on $NETWORK." >&2
      echo "Nothing was broadcast." >&2
      exit 1
    fi
  else
    if ! run_with_timeout \
      "$POCKETD_TIMEOUT_SECONDS" "$POCKETD_BIN" query bank balances \
      "$SIGNER_ADDRESS" "$@" --page-limit=1000 --page-count-total \
      -o json >"$BALANCE_PAGE_FILE" 2>"$QUERY_ERR_FILE"; then
      cat "$QUERY_ERR_FILE" >&2
      echo "Refusing: could not query the signer balance on $NETWORK." >&2
      echo "Nothing was broadcast." >&2
      exit 1
    fi
  fi
  if [ -s "$QUERY_ERR_FILE" ]; then
    cat "$QUERY_ERR_FILE" >&2
    echo "Refusing: bank balances query exited 0 but also wrote to" >&2
    echo "stderr. Nothing was broadcast." >&2
    exit 1
  fi
  # Keep each page as its own captured file, byte for byte, so page
  # boundaries stay unambiguous however the document is formatted and
  # no NUL byte or invalid UTF-8 can be stripped on the way through.
  cp "$BALANCE_PAGE_FILE" "$BALANCE_PAGES_DIR/page-$PAGE_COUNT.json"
  # --page-count-total was requested, so every page must carry a
  # pagination object with a valid total. The next_key, when present
  # and non-empty, must be canonical base64 with no whitespace or
  # control characters. Anything else fails closed before the key is
  # followed.
  if ! PAGE_FIELDS="$(python3 -I -c '
import base64
import binascii
import json
import re
import sys
from pathlib import Path


def refuse(reason):
    print(
        f"Refusing: {reason}. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw_page = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw_page:
    refuse("bank balances query output contains a NUL byte")
try:
    doc = json.loads(
        raw_page.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    refuse(f"bank balances query returned malformed JSON ({exc})")
if not isinstance(doc, dict):
    refuse("bank balances output is not a JSON object")
balances = doc.get("balances")
if not isinstance(balances, list):
    refuse("bank balances output has no balances list")
pagination = doc.get("pagination")
if not isinstance(pagination, dict):
    refuse(
        "bank balances output has no pagination object, although "
        "--page-count-total was requested"
    )
if "total" not in pagination:
    refuse(
        "bank balances pagination has no total, although "
        "--page-count-total was requested"
    )
raw_total = pagination["total"]
if isinstance(raw_total, bool):
    refuse(f"bank balances pagination total is not numeric: {raw_total!r}")
if isinstance(raw_total, int):
    if len(str(abs(raw_total))) > 18:
        refuse("bank balances pagination total has too many digits")
    total = raw_total
elif isinstance(raw_total, str) and re.fullmatch(
    r"0|[1-9][0-9]*", raw_total
):
    if len(raw_total) > 18:
        refuse("bank balances pagination total has too many digits")
    total = int(raw_total)
else:
    refuse(f"bank balances pagination total is not numeric: {raw_total!r}")
if total < 0:
    refuse(f"bank balances pagination total is negative: {total}")
next_key = pagination.get("next_key")
if next_key is None:
    next_key = ""
if not isinstance(next_key, str):
    refuse("bank balances next_key is not a string")
if next_key:
    if any(
        char.isspace() or ord(char) < 32 or ord(char) == 127
        for char in next_key
    ):
        refuse(
            "bank balances next_key contains whitespace or control "
            "characters"
        )
    if len(next_key) > 4096 or len(next_key) % 4 != 0:
        refuse("bank balances next_key is not canonical base64")
    try:
        decoded = base64.b64decode(next_key, validate=True)
    except (binascii.Error, ValueError):
        refuse("bank balances next_key is not canonical base64")
    if not decoded or base64.b64encode(decoded).decode("ascii") != next_key:
        refuse("bank balances next_key is not canonical base64")
print(f"{total} {len(balances)} {next_key}")
' "$BALANCE_PAGE_FILE")"; then
    exit 1
  fi
  PAGE_TOTAL="${PAGE_FIELDS%% *}"
  PAGE_REST="${PAGE_FIELDS#* }"
  PAGE_ENTRY_COUNT="${PAGE_REST%% *}"
  PAGE_KEY="${PAGE_REST#* }"
  if [ "$PAGE_KEY" = "$PAGE_REST" ]; then
    PAGE_KEY=""
  fi
  if [ -z "$EXPECTED_BALANCE_TOTAL" ]; then
    EXPECTED_BALANCE_TOTAL="$PAGE_TOTAL"
  elif [ "$PAGE_TOTAL" != "$EXPECTED_BALANCE_TOTAL" ]; then
    echo "Refusing: balance pagination total changed from" >&2
    echo "$EXPECTED_BALANCE_TOTAL to $PAGE_TOTAL while paging." >&2
    echo "Nothing was broadcast." >&2
    exit 1
  fi
  COLLECTED_BALANCE_ENTRIES=$((COLLECTED_BALANCE_ENTRIES + PAGE_ENTRY_COUNT))
  if [ "$COLLECTED_BALANCE_ENTRIES" -gt "$EXPECTED_BALANCE_TOTAL" ]; then
    echo "Refusing: collected $COLLECTED_BALANCE_ENTRIES balance" >&2
    echo "entries but pagination total is $EXPECTED_BALANCE_TOTAL." >&2
    echo "Nothing was broadcast." >&2
    exit 1
  fi
  if [ -z "$PAGE_KEY" ]; then
    if [ "$COLLECTED_BALANCE_ENTRIES" -ne "$EXPECTED_BALANCE_TOTAL" ]; then
      echo "Refusing: balance pagination ended after" >&2
      echo "$COLLECTED_BALANCE_ENTRIES entries but pagination total" >&2
      echo "is $EXPECTED_BALANCE_TOTAL. Nothing was broadcast." >&2
      exit 1
    fi
    break
  fi
  if [ "$COLLECTED_BALANCE_ENTRIES" -eq "$EXPECTED_BALANCE_TOTAL" ]; then
    echo "Refusing: balance pagination next_key is set although the" >&2
    echo "total was already collected. Nothing was broadcast." >&2
    exit 1
  fi
  case "$SEEN_PAGE_KEYS" in
    *" $PAGE_KEY "*)
      echo "Refusing: balance pagination repeated a next_key." >&2
      echo "Nothing was broadcast." >&2
      exit 1
      ;;
  esac
  SEEN_PAGE_KEYS="$SEEN_PAGE_KEYS$PAGE_KEY "
done
FEE_MODE="new"
if [ "$IS_UPDATE" = "1" ]; then FEE_MODE="update"; fi
if [ "${DRY_RUN:-}" = "1" ]; then FEE_MODE="dry-run"; fi
python3 -I - "$NETWORK" "$PARAMS_FILE" "$BALANCE_PAGES_DIR" "$FEE_MODE" <<'PYEOF'
import base64
import binascii
import json
import re
import sys
from pathlib import Path

network = sys.argv[1]
fee_mode = sys.argv[4]
gas_buffer = 1_000_000  # 1 POKT, in upokt


def refuse(reason):
    print(
        f"Refusing: {reason}. Nothing was broadcast.",
        file=sys.stderr,
    )
    raise SystemExit(1)


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def parse_amount(value, label):
    if isinstance(value, bool):
        refuse(f"unexpected {label} amount {value!r}")
    if isinstance(value, int):
        if value < 0 or len(str(value)) > 30:
            refuse(f"unexpected {label} amount {value!r}")
        return value
    if isinstance(value, str) and re.fullmatch(r"0|[1-9][0-9]*", value):
        if len(value) > 30:
            refuse(f"unexpected {label} amount with {len(value)} digits")
        return int(value)
    refuse(f"unexpected {label} amount {value!r}")


raw_params = Path(sys.argv[2]).read_bytes()
if b"\x00" in raw_params:
    refuse("service params query output contains a NUL byte")
try:
    params_doc = json.loads(
        raw_params.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError) as exc:
    refuse(f"service params query returned malformed JSON ({exc})")
params = params_doc.get("params") if isinstance(params_doc, dict) else None
fee_doc = params.get("add_service_fee") if isinstance(params, dict) else None
if not isinstance(fee_doc, dict):
    refuse("service params output has no add_service_fee object")
if fee_doc.get("denom") != "upokt":
    refuse(f"add_service_fee denom is {fee_doc.get('denom')!r}, not upokt")
if "amount" not in fee_doc:
    refuse("add_service_fee has no amount")
fee = parse_amount(fee_doc["amount"], "add_service_fee")

balances = []
page_paths = sorted(
    Path(sys.argv[3]).glob("page-*.json"),
    key=lambda path: int(path.stem.split("-", 1)[1]),
)
if not page_paths:
    refuse("bank balances query returned no pages")
expected_total = None
for page_path in page_paths:
    raw_page = page_path.read_bytes()
    if b"\x00" in raw_page:
        refuse("bank balances query output contains a NUL byte")
    try:
        balance_doc = json.loads(
            raw_page.decode("utf-8"), object_pairs_hook=strict_object
        )
    except (UnicodeDecodeError, ValueError) as exc:
        refuse(f"bank balances query returned malformed JSON ({exc})")
    if not isinstance(balance_doc, dict):
        refuse("bank balances output is not a JSON object")
    page_balances = balance_doc.get("balances")
    if not isinstance(page_balances, list):
        refuse("bank balances output has no balances list")
    pagination = balance_doc.get("pagination")
    if not isinstance(pagination, dict):
        refuse(
            "bank balances output has no pagination object, although "
            "--page-count-total was requested"
        )
    if "total" not in pagination:
        refuse(
            "bank balances pagination has no total, although "
            "--page-count-total was requested"
        )
    raw_total = pagination["total"]
    if isinstance(raw_total, bool):
        refuse(f"bank balances pagination total is not numeric: {raw_total!r}")
    if isinstance(raw_total, int):
        if len(str(abs(raw_total))) > 18:
            refuse("bank balances pagination total has too many digits")
        total = raw_total
    elif isinstance(raw_total, str) and re.fullmatch(
        r"0|[1-9][0-9]*", raw_total
    ):
        if len(raw_total) > 18:
            refuse("bank balances pagination total has too many digits")
        total = int(raw_total)
    else:
        refuse(
            f"bank balances pagination total is not numeric: {raw_total!r}"
        )
    if total < 0:
        refuse(f"bank balances pagination total is negative: {total}")
    if expected_total is None:
        expected_total = total
    elif total != expected_total:
        refuse(
            f"bank balances pagination total changed from "
            f"{expected_total} to {total} while paging"
        )
    next_key = pagination.get("next_key")
    if next_key is not None and not isinstance(next_key, str):
        refuse("bank balances next_key is not a string")
    if isinstance(next_key, str) and next_key:
        if any(
            char.isspace() or ord(char) < 32 or ord(char) == 127
            for char in next_key
        ):
            refuse(
                "bank balances next_key contains whitespace or control "
                "characters"
            )
        if len(next_key) > 4096 or len(next_key) % 4 != 0:
            refuse("bank balances next_key is not canonical base64")
        try:
            decoded = base64.b64decode(next_key, validate=True)
        except (binascii.Error, ValueError):
            refuse("bank balances next_key is not canonical base64")
        if (
            not decoded
            or base64.b64encode(decoded).decode("ascii") != next_key
        ):
            refuse("bank balances next_key is not canonical base64")
    balances.extend(page_balances)
if expected_total is None or len(balances) != expected_total:
    refuse(
        f"collected {len(balances)} balance entries but pagination "
        f"total is {expected_total}"
    )
balance = 0
seen_denoms = set()
for entry in balances:
    if not isinstance(entry, dict):
        refuse("bank balances output has a malformed balance entry")
    denom = entry.get("denom")
    if not isinstance(denom, str) or not denom:
        refuse("bank balances output has an entry with no denom")
    if "amount" not in entry:
        refuse(f"bank balances entry for {denom} has no amount")
    if denom in seen_denoms:
        refuse(f"bank balances output repeats denom {denom}")
    seen_denoms.add(denom)
    amount = parse_amount(entry["amount"], f"{denom} balance")
    if denom == "upokt":
        balance = amount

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
  if [ -L build ] || [ -L build/unsigned-tx.json ]; then
    echo "Refusing: build or build/unsigned-tx.json is a symlink." >&2
    echo "Remove it so the unsigned transaction cannot be redirected." >&2
    exit 1
  fi
  mkdir -p build
  UNSIGNED_TMP="$(mktemp build/.unsigned-tx.XXXXXX)"
  # Any failure below deletes the artifact, including a stale one
  # from an earlier dry run, so a failed run never leaves a file
  # that looks like a reviewed unsigned transaction.
  if ! run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
    "$POCKETD_BIN" tx service add-service "$SERVICE_ID" "$SERVICE_NAME" \
    "$COMPUTE_UNITS" \
    --card-file="$PRIVATE_CARD_FILE" \
    --from="$KEY" --keyring-backend="$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    --generate-only -o json > "$UNSIGNED_TMP"; then
    rm -f build/unsigned-tx.json
    echo "error: unsigned transaction generation failed." >&2
    echo "No unsigned transaction artifact was left behind." >&2
    exit 1
  fi
  # Parse and check the unsigned transaction before it is moved into
  # place. Exactly one MsgAddService message, matching this service
  # ID, name, and compute units, or the artifact is deleted.
  if ! python3 -I - "$UNSIGNED_TMP" "$SERVICE_ID" "$SERVICE_NAME" \
    "$COMPUTE_UNITS" <<'PYEOF'
import json
import re
import sys
from pathlib import Path


def fail(reason):
    print(f"error: unsigned transaction {reason}", file=sys.stderr)
    raise SystemExit(1)


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw:
    fail("contains a NUL byte")
try:
    tx = json.loads(raw.decode("utf-8"), object_pairs_hook=strict_object)
except (UnicodeDecodeError, ValueError) as exc:
    fail(f"is not strict UTF-8 JSON ({exc})")
if not isinstance(tx, dict):
    fail("is not a JSON object")
body = tx.get("body")
if not isinstance(body, dict):
    fail("has no body object")
messages = body.get("messages")
if not isinstance(messages, list) or len(messages) != 1:
    count = len(messages) if isinstance(messages, list) else "no"
    fail(f"must carry exactly one message, found {count}")
message = messages[0]
if not isinstance(message, dict):
    fail("message is not a JSON object")
if message.get("@type") != "/pocket.service.MsgAddService":
    fail(
        f"message type {message.get('@type')!r} is not "
        "/pocket.service.MsgAddService"
    )
service_id = message.get("service_id", message.get("serviceId"))
if service_id != sys.argv[2]:
    fail(
        f"message service_id {service_id!r} does not match "
        f"SERVICE_ID {sys.argv[2]!r}"
    )
name = message.get("name", message.get("service_name"))
if name != sys.argv[3]:
    fail(
        f"message name {name!r} does not match SERVICE_NAME "
        f"{sys.argv[3]!r}"
    )
units = message.get(
    "compute_units_per_relay", message.get("computeUnitsPerRelay")
)
if isinstance(units, bool):
    units_text = None
elif isinstance(units, int):
    units_text = str(units)
elif isinstance(units, str) and re.fullmatch(r"0|[1-9][0-9]*", units):
    units_text = units
else:
    units_text = None
if units_text != sys.argv[4]:
    fail(
        f"message compute units {units!r} do not match "
        f"COMPUTE_UNITS {sys.argv[4]!r}"
    )
print("unsigned transaction checked: one MsgAddService message for")
print(f"  service_id: {service_id}")
print(f"  name: {name}")
print(f"  compute_units_per_relay: {units_text}")
PYEOF
  then
    rm -f build/unsigned-tx.json
    echo "error: no unsigned transaction artifact was left behind." >&2
    exit 1
  fi
  mv "$UNSIGNED_TMP" build/unsigned-tx.json
  UNSIGNED_TMP=""
  echo "unsigned transaction written to build/unsigned-tx.json"
  echo "review it, then re-run without DRY_RUN=1 to broadcast"
  exit 0
fi

if [ "$NETWORK" = "main" ]; then
  if [ "$IS_UPDATE" = "1" ]; then
    EXPECTED_CONFIRMATION="update $SERVICE_ID on mainnet"
  else
    EXPECTED_CONFIRMATION="register $SERVICE_ID on mainnet"
  fi
  if [ -n "${CONFIRM_MAINNET_SPEND:-}" ]; then
    if [ "$CONFIRM_MAINNET_SPEND" != "$EXPECTED_CONFIRMATION" ]; then
      echo "Refusing: CONFIRM_MAINNET_SPEND does not match the required" >&2
      echo "confirmation text. Nothing was broadcast." >&2
      exit 1
    fi
  elif [ -t 0 ]; then
    if [ "$IS_UPDATE" = "1" ]; then
      echo "This updates the existing service on Mainnet and costs gas"
      echo "only in real POKT. It does not spend the add_service_fee."
    else
      echo "This spends the add_service_fee in real POKT, plus gas, and the"
      echo "service ID $SERVICE_ID is permanent. It cannot be renamed or deleted."
    fi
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
# pocketd shows its own confirmation with the fee before signing. The
# broadcast call itself runs under a timeout; the Mainnet prompt reads
# from the terminal through the timeout wrapper.
BROADCAST_OUT_FILE="$(mktemp "${TMPDIR:-/tmp}/register-broadcast-out.XXXXXX")"
BROADCAST_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/register-broadcast-err.XXXXXX")"
set +e
if [ "$NETWORK" = "beta" ]; then
  run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
    "$POCKETD_BIN" tx service add-service "$SERVICE_ID" \
    "$SERVICE_NAME" "$COMPUTE_UNITS" \
    --card-file="$PRIVATE_CARD_FILE" \
    --from="$KEY" --keyring-backend="$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    --yes -o json >"$BROADCAST_OUT_FILE" 2>"$BROADCAST_ERR_FILE"
else
  run_with_timeout "$POCKETD_TIMEOUT_SECONDS" --tty \
    "$POCKETD_BIN" tx service add-service "$SERVICE_ID" \
    "$SERVICE_NAME" "$COMPUTE_UNITS" \
    --card-file="$PRIVATE_CARD_FILE" \
    --from="$KEY" --keyring-backend="$KEYRING_BACKEND" "$@" \
    --gas=auto --gas-prices="$GAS_PRICES" --gas-adjustment=1.5 \
    -o json >"$BROADCAST_OUT_FILE" 2>"$BROADCAST_ERR_FILE"
fi
BROADCAST_STATUS=$?
set -e
if [ -s "$BROADCAST_ERR_FILE" ]; then
  cat "$BROADCAST_ERR_FILE" >&2
fi
if [ -s "$BROADCAST_OUT_FILE" ]; then
  # Print the response only when it is strict UTF-8 with no NUL
  # byte. Corrupt bytes are named, never echoed as if trusted.
  python3 -I - "$BROADCAST_OUT_FILE" <<'PYEOF'
import sys
from pathlib import Path

raw = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw:
    print(
        "broadcast output contains a NUL byte and is not trusted",
        file=sys.stderr,
    )
else:
    try:
        print(raw.decode("utf-8"))
    except UnicodeDecodeError:
        print(
            "broadcast output is not strict UTF-8 and is not trusted",
            file=sys.stderr,
        )
PYEOF
fi
if [ "$BROADCAST_STATUS" -ne 0 ]; then
  echo "error: broadcast exited with status $BROADCAST_STATUS." >&2
  echo "Do not broadcast again blindly." >&2
  echo "First check whether the" >&2
  echo "service now exists: pocketd query service show-service" >&2
  echo "$SERVICE_ID --network=$NETWORK -o json" >&2
  exit 1
fi
# Only the txhash is taken from the broadcast response. Its code and
# height are ignored on purpose: query tx below is the sole commitment
# authority for that exact hash.
TXHASH="$(python3 -I -c '
import json
import re
import sys
from pathlib import Path


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw_broadcast = Path(sys.argv[1]).read_bytes()
if b"\x00" in raw_broadcast:
    print("")
    raise SystemExit(0)
try:
    doc = json.loads(
        raw_broadcast.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError):
    print("")
    raise SystemExit(0)
txhash = doc.get("txhash") if isinstance(doc, dict) else None
if isinstance(txhash, str) and re.fullmatch(r"[0-9A-F]{64}", txhash):
    print(txhash)
else:
    print("")
' "$BROADCAST_OUT_FILE")"
if [ -z "$TXHASH" ]; then
  echo "error: broadcast output was malformed or carried no valid" >&2
  echo "txhash (exactly 64 uppercase hex characters)." >&2
  echo "The transaction may still have been accepted." >&2
  echo "Do not broadcast again blindly." >&2
  echo "Check the service record first:" >&2
  echo "pocketd query service show-service $SERVICE_ID" >&2
  echo "--network=$NETWORK -o json" >&2
  exit 1
fi

echo "waiting for $TXHASH to commit on $NETWORK"
TX_OUT_FILE="$(mktemp "${TMPDIR:-/tmp}/register-tx-out.XXXXXX")"
TX_ERR_FILE="$(mktemp "${TMPDIR:-/tmp}/register-tx-err.XXXXXX")"
ATTEMPT=0
while [ "$ATTEMPT" -lt "$TX_POLL_ATTEMPTS" ]; do
  ATTEMPT=$((ATTEMPT + 1))
  if run_with_timeout "$POCKETD_TIMEOUT_SECONDS" \
    "$POCKETD_BIN" query tx "$TXHASH" "$@" -o json \
    >"$TX_OUT_FILE" 2>"$TX_ERR_FILE" && [ ! -s "$TX_ERR_FILE" ]; then
    # Malformed query output is retryable inside the bounded window,
    # never a reason to crash or to declare commitment. Commitment
    # requires the exact txhash, a strict integer code, and a strict
    # integer height greater than zero. Booleans, fractions, nulls,
    # missing fields, negative values, and non-numeric strings are
    # all malformed.
    TX_FIELDS="$(python3 -I -c '
import json
import re
import sys
from pathlib import Path

expected_txhash = sys.argv[1]


def strict_integer(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        if len(str(abs(value))) > 18:
            return None
        return value
    if isinstance(value, str) and re.fullmatch(r"0|[1-9][0-9]*", value):
        if len(value) > 18:
            return None
        return int(value)
    return None


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


raw_tx = Path(sys.argv[2]).read_bytes()
if b"\x00" in raw_tx:
    print("retry nul-byte")
    raise SystemExit(0)
try:
    doc = json.loads(
        raw_tx.decode("utf-8"), object_pairs_hook=strict_object
    )
except (UnicodeDecodeError, ValueError):
    print("retry malformed-json")
    raise SystemExit(0)
if not isinstance(doc, dict):
    print("retry not-an-object")
    raise SystemExit(0)
txhash = doc.get("txhash")
if (
    not isinstance(txhash, str)
    or not re.fullmatch(r"[0-9A-F]{64}", txhash)
    or txhash != expected_txhash
):
    print("retry malformed-or-mismatched-txhash")
    raise SystemExit(0)
if "code" not in doc:
    print("retry missing-code")
    raise SystemExit(0)
code = strict_integer(doc["code"])
if code is None or code < 0:
    print("retry malformed-code")
    raise SystemExit(0)
if "height" not in doc:
    print("retry missing-height")
    raise SystemExit(0)
height = strict_integer(doc["height"])
if height is None or height <= 0:
    print("retry malformed-or-zero-height")
    raise SystemExit(0)
print(f"committed {code} {height}")
' "$TXHASH" "$TX_OUT_FILE" || echo "retry parser-failed")"
    case "$TX_FIELDS" in
      committed\ *)
        TX_REST="${TX_FIELDS#committed }"
        CODE="${TX_REST%% *}"
        HEIGHT="${TX_REST#* }"
        cat "$TX_OUT_FILE"
        echo
        if [ "$CODE" != "0" ]; then
          echo "error: transaction committed with code $CODE; read raw_log above" >&2
          exit 1
        fi
        echo "committed: code 0 at height $HEIGHT"
        echo "prove it any time with:"
        echo "  SERVICE_ID=$SERVICE_ID EXPECTED_OWNER=$SIGNER_ADDRESS ./examples/verify.sh"
        exit 0
        ;;
    esac
  fi
  if [ "$ATTEMPT" -lt "$TX_POLL_ATTEMPTS" ]; then
    sleep "$TX_POLL_INTERVAL_SECONDS"
  fi
done
echo "error: $TXHASH did not commit within the polling window." >&2
echo "Malformed query output never counts as commitment." >&2
echo "Check it manually: pocketd query tx $TXHASH --network=$NETWORK -o json" >&2
exit 1
