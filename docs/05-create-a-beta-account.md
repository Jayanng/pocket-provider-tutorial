# Part 5: Create a Beta account and fund it free

Use a dedicated pocketd home and a key name you will recognize, so this
tutorial never touches keys you use for anything else. On Beta the test
keyring backend is fine, the funds are free test POKT. It is unencrypted
on disk, and Part 8 refuses it on Mainnet.

```bash
if pocketd keys show "$KEY" -a \
    --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME" \
    >/dev/null 2>&1; then
  echo "$KEY already exists in $POCKETD_HOME, reusing it"
else
  pocketd keys add "$KEY" \
    --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME"
fi
```

If the key already exists you are resuming a partial setup, and it is
reused. Only reuse it if its address is the one you funded. A different
address is a different account, and registering from it makes that
account the service owner.

The command prints a 24-word mnemonic once. Write it down offline. Never
paste it into a repo, a log, or a screenshot. Losing the mnemonic and the
keyring means losing control of the service record. I know this first
hand: my Beta signer's mnemonic was discarded at key creation and never
written down, so control of `text-fingerprint-v1` depends entirely on
keeping that keyring. Do not repeat that.

Get your address:

```bash
ADDRESS="$(pocketd keys show "$KEY" -a \
  --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME")"
echo "$ADDRESS"
```

Fund it from the Beta web faucet at https://faucet.beta.pocket.network.
Use the web faucet, not `pocketd faucet fund`: the Pocket team has
confirmed the CLI faucet path is intentionally unsupported. My grant was
100,000 test POKT at Beta height 896438 (evidence 05). Yours may differ.
What matters is holding more than the fee plus gas.

Poll the balance until it is sufficient, not just until some dust
arrives. This loop waits for the live fee plus a 1 POKT gas buffer, 1,001
POKT at the parameters queried on 2026-12-11, and gives up after about
five minutes with a clear message. Adjust `REQUIRED_UPOKT` if the fee has
changed:

```bash
REQUIRED_UPOKT=1001000000
BALANCE_UPOKT=0
ATTEMPT=0
while [ "$ATTEMPT" -lt 30 ]; do
  ATTEMPT=$((ATTEMPT + 1))
  if BALANCE_JSON="$(pocketd query bank balances "$ADDRESS" \
      --network=beta --page-limit=1000 --page-count-total -o json \
      2>/dev/null)"; then
    BALANCE_UPOKT="$(printf '%s' "$BALANCE_JSON" | python3 -c '
import json, re, sys
def strict(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError("duplicate key")
        out[key] = value
    return out
try:
    raw = sys.stdin.buffer.read()
    if b"\x00" in raw:
        raise ValueError("NUL byte")
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=strict)
    balances = doc["balances"]
    pagination = doc["pagination"]
    total = pagination["total"]
    if not isinstance(balances, list) or not isinstance(total, str) \
            or not re.fullmatch(r"0|[1-9][0-9]{0,17}", total) \
            or int(total) != len(balances) \
            or pagination.get("next_key") not in (None, ""):
        raise ValueError("pagination")
    amounts = []
    for balance in balances:
        amount = balance["amount"]
        if balance.get("denom") == "upokt":
            if not isinstance(amount, str) or not re.fullmatch(
                    r"0|[1-9][0-9]{0,29}", amount):
                raise ValueError("amount")
            amounts.append(int(amount))
    print(amounts[0] if len(amounts) == 1 else 0)
except Exception:
    print(0)
')"
  else
    echo "balance query failed, retrying"
    BALANCE_UPOKT=0
  fi
  echo "balance: $BALANCE_UPOKT upokt, need $REQUIRED_UPOKT"
  if [ "$BALANCE_UPOKT" -ge "$REQUIRED_UPOKT" ]; then
    break
  fi
  sleep 10
done
if [ "$BALANCE_UPOKT" -lt "$REQUIRED_UPOKT" ]; then
  echo "faucet grant did not reach $REQUIRED_UPOKT upokt in time" >&2
  echo "check the faucet claim and the address, then poll again" >&2
  false
else
  pocketd query bank balances "$ADDRESS" --network=beta -o json
fi
```

For a new service the registration script requires the live fee plus 1
POKT and refuses before broadcasting if you are short. An owner update
and a dry run need only the 1 POKT buffer. That buffer is a minimum
balance rule, not a promise that every gas estimate fits inside it: the
script caps the gas price at 4upokt, so 1 POKT covers at most 250000
adjusted gas at that price, and 1000000 at the default 1upokt.

---

[Previous](04-generate-and-validate-the-card.md) · [Tutorial home](../README.md) · [Next](06-register-on-beta.md)
