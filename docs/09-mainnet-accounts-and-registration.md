# Part 8 continued: Mainnet accounts and registration

## Create the accounts, in sequence

Four roles, three keys. The owner registers and manages the service and,
in this tutorial, holds the supplier stake. The operator signs relays
and submits claims and proofs. The application pays for your test relays.
Owner and operator are different accounts, and the operator address on an
existing stake cannot be replaced, so back that key up before staking.

Keep the owner and application keys off the internet-facing host: create
and use them on your workstation and bring only their public addresses to
the host. The operator key is the one key the host needs, as the mode
0600 `supplier-keys.yaml` file. A compromised host must not be able to
transfer your service or spend the application stake.

Set the variables first, in the shell you keep for this part:

```bash
export SERVICE_ID="text-fingerprint-your-unique-suffix"
export SERVICE_NAME="Text Fingerprint"
export API_NAME="${SERVICE_ID}-api"
export COMPUTE_UNITS=500
export CARD_FILE="$PWD/build/card.json"
unset DEPLOY_DIR
export MAIN_HOME="$HOME/.pocket-provider-main"
export KEYRING_BACKEND=os
export OWNER_KEY=provider-main
export OPERATOR_KEY=supplier-operator
export APP_KEY=app-main
export RELAY_HOSTNAME="relay.your-domain.com"
```

Run that block from the repo root so `CARD_FILE` is an absolute path that
still resolves after you move into `examples/deploy`. Set
`RELAY_HOSTNAME` to a hostname you control. The shipped
`relay.example.org` and `relay.your-domain.com` placeholders are refused
by the preparation check.

Key safety is not optional with real money. The `os` backend uses your
system credential store, Keychain on macOS or libsecret on Linux. The
`file` backend is an encrypted file that asks for a password. The `pass`
backend uses the pass password manager backed by GPG. On headless Linux
`os` may be unavailable; use `file`, or set up `pass`. Never fall back to
`test`, which is unencrypted, or `memory`, which vanishes with the
process. The registration script refuses both on Mainnet.

Create each key once. If a key exists, reuse it only if its address is
the one you funded:

```bash
for KEY_NAME in "$OWNER_KEY" "$OPERATOR_KEY" "$APP_KEY"; do
  if pocketd keys show "$KEY_NAME" -a \
      --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME" \
      >/dev/null 2>&1; then
    echo "$KEY_NAME already exists, reusing it"
  else
    pocketd keys add "$KEY_NAME" \
      --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME"
  fi
done
```

Each `keys add` prints a 24-word mnemonic once. Write each one down
offline, labelled by key name. Losing a mnemonic and its keyring means
losing that account and everything it controls.

Read the addresses into variables. Every later step uses these:

```bash
export OWNER_ADDRESS="$(pocketd keys show "$OWNER_KEY" -a \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
export OPERATOR_ADDRESS="$(pocketd keys show "$OPERATOR_KEY" -a \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
export APP_ADDRESS="$(pocketd keys show "$APP_KEY" -a \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
printf 'owner    %s\noperator %s\napp      %s\n' \
  "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"
```

## Fund the accounts

Buy POKT on an exchange that supports withdrawals to a `pokt1...`
address, or receive it from a wallet you control. Confirm the withdrawal
network is Pocket Mainnet before sending. Send a small test amount to the
owner first, confirm it arrives, then send the rest:

- Owner: at least 1,002 POKT for registration plus gas, plus the 59,500
  POKT supplier stake and staking gas. Hold 60,510 POKT or more,
  re-reading the live fee and `min_stake` first.
- Operator: 10 POKT for the self-transfer and claim and proof fees. Keep
  it above a few POKT at all times. An operator that cannot pay a proof
  fee forfeits the session earnings.
- Application: at least 1,002 POKT, the 1,000 POKT stake plus gas.

Check each balance, and check the amount, not just that dust arrived:

```bash
for ADDRESS in "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"; do
  pocketd query bank balances "$ADDRESS" --network=main -o json
done
```

## Register on Mainnet, safely

Validate the stack before you register. Registration spends the permanent
1,000 POKT fee, so do the preparation block, operator keys file, and
Compose validation in Install HA RelayMiner and Redis below first, on the
deployment host, with the Mainnet values. Only when both configs validate
with the exact files you will start, come back here and register. The
sections are in reading order; the spending order is validate, then
register, then stake.

The ID is permanent on Mainnet too. Check the ID and API name on Mainnet
first, as in Part 3 with `--network main`. On 2026-12-11 my ID and API
name were both unclaimed on Mainnet (evidence 08 in `../evidence/`); yours need their own
check. The script also checks and aborts on any query failure that is not
an explicit NotFound, so an RPC outage cannot be mistaken for a free ID.

Confirm the card before any Mainnet dry run. The Mainnet ID may differ
from the Beta one, and a Beta card must never land on Mainnet by
accident. The card identity must name exactly the `SERVICE_ID` and
`API_NAME` you just checked:

```bash
python3 - "$CARD_FILE" "$SERVICE_ID" "$API_NAME" <<'PYEOF'
import json
import sys

card_file, service_id, api_name = sys.argv[1:4]
def strict(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError(f"duplicate key {key!r}")
        out[key] = value
    return out

try:
    with open(card_file, "rb") as handle:
        raw = handle.read()
    if b"\x00" in raw:
        raise ValueError("NUL byte in card")
    card = json.loads(
        raw.decode("utf-8"), object_pairs_hook=strict
    )
except (OSError, ValueError) as exc:
    print(f"refusing: cannot read {card_file}: {exc}", file=sys.stderr)
    raise SystemExit(1)
identity = card.get("identity", {}) if isinstance(card, dict) else {}
if identity.get("id") != service_id:
    print(
        f"refusing: {card_file} identity id "
        f"{identity.get('id')!r} is not the Mainnet SERVICE_ID "
        f"{service_id!r}. Regenerate the card for Mainnet first.",
        file=sys.stderr,
    )
    raise SystemExit(1)
if api_name not in identity.get("apis", []):
    print(
        f"refusing: {card_file} does not claim API name "
        f"{api_name!r}. Regenerate the card first.",
        file=sys.stderr,
    )
    raise SystemExit(1)
print(f"card confirmed: {card_file} is for {service_id}")
PYEOF
```

If that refuses, regenerate the card with `examples/make-card.py` using
the Mainnet ID, API name, and your published URLs, with `--force` if the
file exists. Do not edit the identity by hand. If the Mainnet ID already
exists with you as owner, this is an update, not a registration: set
`ALLOW_UPDATE=1` only when you mean it.

Review before you sign. The dry run validates the card, checks the ID and
balance, and writes the unsigned transaction. A dry run and an update
need only the 1 POKT gas buffer; a new registration needs the live fee
plus that buffer:

```bash
DRY_RUN=1 CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY="$OWNER_KEY" KEYRING_BACKEND="$KEYRING_BACKEND" \
POCKETD_HOME="$MAIN_HOME" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

Then register. The script requires `CONFIRM_MAINNET=1` and a typed
confirmation naming your service ID, then pocketd asks again with the
fee. It never passes `--yes` on Mainnet:

```bash
CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY="$OWNER_KEY" KEYRING_BACKEND="$KEYRING_BACKEND" \
POCKETD_HOME="$MAIN_HOME" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

The manual equivalent, with the guide gas pattern and no `--yes`. It does
none of the script's checks, so prefer the script:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll `pocketd query tx` until it commits with code 0, as in Part 6, then
prove the record and raw card bytes as in Part 7 with `--network=main`.
If you are resuming and the ID already exists with you as owner, do not
register again. Set `ALLOW_UPDATE=1` only to update name, price, or card;
a broadcasting update needs `CONFIRM_UPDATE` set to `update <SERVICE_ID>`,
or `update <SERVICE_ID> on mainnet` typed at the prompt, and it costs gas
only. Re-read the live compute units first so a stale price does not
silently reprice the service.

---

[Previous](08-deploy-on-mainnet.md) · [Tutorial home](../README.md) · [Next](10-relayminer-and-production-backend.md)
