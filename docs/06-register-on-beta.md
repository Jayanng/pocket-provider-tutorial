# Part 6: Register on Beta

From the repo root, with the identity variables set. The script checks
everything before it broadcasts: your ID, name, and compute units, the
card and its placeholders, that the ID is free (or that you own it and
asked for an update), and your balance against the live fee. Any check
that fails aborts it with nothing broadcast. Then it broadcasts and polls
until the transaction commits. A broadcast response alone is not a
committed result, and the script treats `query tx` for the exact txhash
as the only proof of commitment.

```bash
SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" KEY="$KEY" \
KEYRING_BACKEND="$KEYRING_BACKEND" POCKETD_HOME="$POCKETD_HOME" \
CARD_FILE="$CARD_FILE" ./examples/register.sh beta
```

If the ID is taken, the script refuses and broadcasts nothing. That is
what happens with my ID, by design. Choose a unique suffix and run Part 3
again.

Here is the manual equivalent of the broadcast step, so you can see what
the script signs. It skips the script's checks, so prefer the script.
The fee flags follow the registration guide pattern,
`--gas auto --gas-prices 1upokt --gas-adjustment 1.5`:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$KEY" --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME" \
  --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Two notes on fees. The Accounts docs describe a fixed-fee pattern,
`--gas=auto --fees=1upokt`, and my Beta registration used it and
committed, gas wanted 154294, gas used 152487. The registration guide
warns that a card of a few kilobytes makes the transaction large and
recommends the gas-price pattern instead, which prices the same
transaction near 0.23 POKT. Both are real. This tutorial uses the guide
pattern, funds a buffer above the fee, and never combines `--fees` with
`--gas-prices`. Evidence 06 records the historical broadcast.

Before broadcasting anything that matters, review the unsigned
transaction. The dry run validates, checks, and writes it without
broadcasting:

```bash
DRY_RUN=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" KEY="$KEY" \
KEYRING_BACKEND="$KEYRING_BACKEND" POCKETD_HOME="$POCKETD_HOME" \
CARD_FILE="$CARD_FILE" ./examples/register.sh beta
```

After broadcasting, poll until commitment. This loop is bounded and
fails with the manual check command instead of waiting forever:

```bash
TXHASH="paste the txhash from the broadcast output"
ATTEMPT=0
COMMITTED=""
while [ "$ATTEMPT" -lt 30 ]; do
  ATTEMPT=$((ATTEMPT + 1))
  if TX_JSON="$(pocketd query tx "$TXHASH" --network=beta -o json \
      2>/dev/null)"; then
    TX_CODE="$(printf '%s' "$TX_JSON" | python3 -c '
import json, re, sys
def strict(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError("duplicate key")
        out[key] = value
    return out
def strict_int(value):
    if isinstance(value, bool):
        raise ValueError("bool")
    if isinstance(value, int):
        text = str(value)
    elif isinstance(value, str):
        text = value
    else:
        raise ValueError("type")
    if not re.fullmatch(r"0|[1-9][0-9]{0,17}", text):
        raise ValueError("shape")
    return int(text)
try:
    raw = sys.stdin.buffer.read()
    if b"\x00" in raw:
        raise ValueError("NUL byte")
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=strict)
    code = strict_int(doc["code"])
    height = strict_int(doc["height"])
    if height <= 0:
        raise ValueError("height")
    print(code, height)
except Exception:
    print(" ")
')"
    case "$TX_CODE" in
      "0 "*)
        printf '%s\n' "$TX_JSON"
        COMMITTED=1
        break
        ;;
      [1-9]*" "*)
        printf '%s\n' "$TX_JSON"
        echo "transaction committed with a nonzero code, read raw_log" >&2
        COMMITTED=failed
        break
        ;;
    esac
  fi
  echo "waiting for commitment"
  sleep 5
done
if [ "$COMMITTED" != "1" ]; then
  echo "transaction did not commit with code 0 in the polling window" >&2
  echo "check it manually: pocketd query tx $TXHASH --network=beta -o json" >&2
  false
fi
```

Committed means code 0 at a real height. If the code is not 0, read the
`raw_log` before retrying. Do not broadcast again blindly: if the ID now
exists and you own it, a second `add-service` is an update, not a fresh
registration.

---

[Previous](05-create-a-beta-account.md) · [Tutorial home](../README.md) · [Next](07-prove-it-is-live.md)
