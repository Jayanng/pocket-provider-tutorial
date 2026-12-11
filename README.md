# Become a Pocket service provider: register your service on chain and prove it live

This tutorial takes you from an empty folder to a service registered on
Pocket. You will build a small API backend, register it on the Beta
TestNet for free, and prove the registration on chain: the record, its
owner, its price, and the metadata card stored byte for byte. Part 8 then
walks through Mainnet deployment: registration, supplier staking,
RelayMiner, a public TLS endpoint, relay testing, and the Service Audit,
with the real costs up front.

The service is Text Fingerprint. POST a text, get back its SHA-256
fingerprint and a few simple counts:

```json
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

Anyone can check that answer with `sha256sum`, without trusting the
backend. That makes it a good first service: cheap to run, easy to verify.

## Contents

- The proven example, and the one thing you must change
- How providing a service works
- Prerequisites
- Choose your identity first
- Part 1: Run the backend
- Part 2: Install pocketd
- Part 3: Read the live parameters, check your ID, set your price
- Part 4: Generate and validate the metadata card
- Part 5: Create a Beta account and fund it free
- Part 6: Register on Beta
- Part 7: Prove it is live
- Part 8: Deploy on Mainnet
- Evidence
- Sources

## The proven example, and the one thing you must change

My service, `text-fingerprint-v1`, is live on Pocket Beta TestNet, owned by
`pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2`, at 500 compute units per
relay. The registration transaction
`0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F` committed
with code 0 at Beta height 896439. Query it any time, or run
`./examples/verify.sh` to check it end to end.

That ID is taken, so you cannot register it. Pick your own unique ID and
use it everywhere: backend, card, registration, verification. This
tutorial threads one variable, `SERVICE_ID`, through every step so the
pieces cannot drift apart.

What I ran:

- On Beta, with free test POKT: the backend tests, card generation and
  validation, faucet funding, registration, and the on-chain proof. The
  captures are in `evidence/`.
- Mainnet numbers come from read-only parameter queries on 2026-12-11 (evidence
  08). Query them again before you transact, governance can change them.

## How providing a service works

Registration creates an on-chain record. Each supplier runs their own copy
of the backend behind their own RelayMiner and publishes that RelayMiner
endpoint, an https hostname, in their stake. There is no shared endpoint to
point at.

```text
Application (staked, pays per relay)
        |
        v
Gateway, for example SAGE (selects suppliers, retries, scores answers)
        |
        v
Supplier RelayMiner relayer  <-- public https endpoint in the stake,
        |                        TLS terminated at a reverse proxy
        v
Supplier backend (this tutorial's backend.py, on localhost)
        |
        +--> RelayMiner miner + Redis: claims, then proofs, on chain
        |
Chain state: service record and card, supplier stake, application
stake, claims and proofs, settlement. Service owner updates the
record. Service Audit checks the live deployment against the card.
```

Three things to keep in mind:

1. The service ID is permanent. It cannot be renamed or deleted. The
   owner can update the name, price, and card later, for gas only.
2. Price is per relay, in compute units, converted to tokens by live
   network parameters. The same price costs different token amounts on
   Beta and Mainnet. Part 3 does the maths.
3. The metadata card tells suppliers and gateways how to serve your
   service: the API contract, the probe endpoints, the resource floor. If
   the card and the backend disagree, you lose relays.

## Prerequisites

- Git, Bash, tar, and curl.
- Python 3.10 or newer. The backend and tools use only the standard
  library.
- `sha256sum` on Linux, or `shasum` on macOS.
- Network access to GitHub, the Pocket Beta endpoints, and the Beta
  faucet.
- A second terminal for Part 1, or a willingness to background the
  backend.

## Choose your identity first

Pick a suffix that is yours, set these variables, and keep using the same
shell (or set them again) in every part:

```bash
export SERVICE_ID="text-fingerprint-your-unique-suffix"
export SERVICE_NAME="Text Fingerprint"
export API_NAME="${SERVICE_ID}-api"
export COMPUTE_UNITS=500
export NETWORK=beta
export KEY="provider-beta"
export KEYRING_BACKEND=test
export POCKETD_HOME="$HOME/.pocket-provider-beta"
export CARD_FILE="build/card.json"
```

The rules, briefly. Service ID: 1 to 42 characters, letters, digits,
hyphens, and underscores, starting with a letter or digit. Lowercase
kebab-case named for the capability reads best. Service name: 1 to 169
characters, letters, digits, hyphens, underscores, and spaces, never
starting with a hyphen. Compute units: an integer from 1 to 1,048,576, no
leading zeros. The registration script checks all three before it calls
pocketd.

The API name is a separate claim: lowercase kebab-case, at most 64
characters, and no other service card on the network may claim the same
`apis[]` name. Deriving it from your service ID, as above, keeps both
unique together. Part 3 checks both before you fund anything.

Clone the tutorial and work inside it:

```bash
git clone https://github.com/Jayanng/pocket-provider-tutorial.git
cd pocket-provider-tutorial
```

## Part 1: Run the backend

The backend is `examples/backend.py`, one Python file, no dependencies. It
binds to localhost, refuses bodies over 1,000,000 bytes before reading
them, and answers every request, including malformed ones, with a JSON
object. That last point matters: gateways grade non-JSON bodies as proxy
errors. Start it with your service ID, in a second terminal:

```bash
SERVICE_ID="$SERVICE_ID" python3 examples/backend.py
```

Expected output:

```text
text-fingerprint-your-unique-suffix backend listening on 127.0.0.1:8080
```

Your ID is in the first line. If port 8080 is taken, the backend exits
with an address-in-use error rather than quietly serving elsewhere. Pick
another port, for example `PORT=18080`, and use it in the curl commands
below. To run it in the background of one terminal instead, append `&`
and stop it later with `kill %1`.

Back in your first terminal, check the identity probe. It pins your exact
service ID, so some other server on the port cannot pass:

```bash
curl -s http://127.0.0.1:8080/v1/version
```

```json
{"service": "text-fingerprint-your-unique-suffix", "version": "0.2.0"}
```

Health is readiness plus a self-test. It reports ok only when the
fingerprint path produces the known answer:

```bash
curl -s http://127.0.0.1:8080/v1/health
```

```json
{"status": "ok", "service": "text-fingerprint-your-unique-suffix", "version": "0.2.0", "self_test": "passed"}
```

Fingerprint a text:

```bash
curl -s -X POST http://127.0.0.1:8080/v1/fingerprint \
  -H 'Content-Type: application/json' \
  -d '{"text": "Pocket Network"}'
```

```json
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

Check that hash without trusting the backend:

```bash
printf 'Pocket Network' | sha256sum
# macOS: printf 'Pocket Network' | shasum -a 256
```

```text
bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356  -
```

Bad input gets a JSON error and HTTP 400, never an HTML error page:

```bash
curl -s -w '\nHTTP %{http_code}\n' -X POST http://127.0.0.1:8080/v1/fingerprint \
  -H 'Content-Type: application/json' -d '{"text": 42}'
```

```json
{"error": "expected JSON with a text string"}
HTTP 400
```

Now run the tests. They cover the probes, exact fingerprint fields,
malformed and duplicate-key JSON, oversize and invalid Content-Length
refusal, rate limits, connection limits, and the overall request
deadline, among other edge cases:

```bash
python3 -m unittest discover -s tests -v
```

Expected: 37 tests, OK. Evidence 02 records the run, the probes above,
and an oversize body refused with HTTP 413 before the body is read.

A few production notes for Part 8. Keep the backend on localhost or a
private network behind the RelayMiner. If you put your own reverse proxy
in front, terminate TLS there and forward only the documented paths. The
limits are set with `MAX_BODY_BYTES`, `MAX_CONCURRENT_REQUESTS`,
`MAX_CONNECTIONS`, `SOCKET_TIMEOUT_SECONDS`, and
`REQUEST_DEADLINE_SECONDS` (30 seconds by default, so a slow-trickle
client cannot hold a slot forever). Think before enabling
`RATE_LIMIT_PER_MINUTE`: behind the RelayMiner every relay arrives from
one address, so a per-IP limit caps the whole service. Limit at the proxy
or RelayMiner instead, where client identity still exists. The probes are
exempt from the rate limit either way. Access logs are JSON on stderr,
method, path, status, and duration, and never record request bodies.
Inputs arrive in the JSON body because gateways drop caller headers, and
there is no caller authentication by design: relays are already signed.

## Part 2: Install pocketd

`pocketd` is the Pocket command line tool. I used v0.1.37. Pick the
archive for your platform (`uname -s` and `uname -m` if you are unsure;
`x86_64` means amd64, `arm64` or `aarch64` means arm64):

| Platform | Archive | SHA-256 |
| --- | --- | --- |
| Linux amd64 | `pocket_linux_amd64.tar.gz` | `e0c5d10bbfcc8cff23736a1b02b7e4066e4681f2b1d1a9596345fd8cedaa21be` |
| Linux arm64 | `pocket_linux_arm64.tar.gz` | `a8e044b554567627871e40573446d37eeeede3786754e76f03e7d6f4f4340121` |
| macOS amd64 | `pocket_darwin_amd64.tar.gz` | `6f1dd7d5ade11f0f73742fcb7fb61ddf04fd38b1d294fe20bc265357a43bfa1b` |
| macOS arm64 | `pocket_darwin_arm64.tar.gz` | `b945d77e92d614fb2c61b053a570ae4742b8b4b344f17889a5ac0f9b0b54200c` |

Those checksums are from the v0.1.37 release checksum file, fetched
2026-12-11 (evidence 01). Download your archive and the checksum file,
verify before extracting, then install:

```bash
ARCHIVE="pocket_linux_amd64.tar.gz"   # set yours from the table
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/$ARCHIVE"
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum"
grep "$ARCHIVE" release_checksum | sha256sum -c -
# macOS: grep "$ARCHIVE" release_checksum | shasum -a 256 -c -
tar -xzf "$ARCHIVE"
./pocketd version
```

Expected, with your archive name:

```text
pocket_linux_amd64.tar.gz: OK
```

Then `./pocketd version` prints `0.1.37`. Never extract or run an archive
whose checksum fails. Put the binary on your PATH:

```bash
mkdir -p "$HOME/.local/bin"
install -m 0755 pocketd "$HOME/.local/bin/pocketd"
pocketd version
```

If `~/.local/bin` is not on your PATH, add it, or set `POCKETD_BIN` to the
full path for the scripts in this repo.

## Part 3: Read the live parameters, check your ID, set your price

Stay in the repo root, in the shell where you set the identity variables.
Query the parameters instead of trusting any number in a tutorial,
including this one. The registration fee is a governance parameter:

```bash
pocketd query service params --network=beta -o json
pocketd query shared params --network=beta -o json
pocketd query supplier params --network=beta -o json
pocketd query application params --network=beta -o json
```

The live Beta values on 2026-12-11 (raw output in evidence 03):

```text
add_service_fee                  1000000000 upokt  (1,000 POKT)
compute_units_to_tokens_multiplier        40000
compute_unit_cost_granularity           1000000
num_blocks_per_session                       20
supplier min_stake             59500000000 upokt  (59,500 POKT)
application min_stake           1000000000 upokt  (1,000 POKT)
```

One POKT is 1,000,000 upokt. On Beta the fee is paid in free test POKT, so
this walkthrough costs nothing. Note that the registration guide says
Beta sets a lower fee than Mainnet; on 2026-12-11 both networks showed
1,000 POKT. Trust the dated query over the prose.

Check that your service ID is free. A free ID returns NotFound:

```bash
pocketd query service show-service "$SERVICE_ID" --network=beta -o json
```

Expected for your unique ID, on stderr, exit status 1:

```text
rpc error: code = NotFound desc = service ID not found: "text-fingerprint-your-unique-suffix"
```

That exact line, naming your ID, is the only result the registration
script counts as free. Any other error aborts it before anything is
broadcast. If you query `text-fingerprint-v1` instead you get the live
record, because that ID is taken. Pick a different suffix and check
again. It is also worth browsing https://explorer.pocket.network/services
for collisions before you commit. The ID is permanent.

Check your API name the same way. This reads every service card on the
network and reports who claims the name:

```bash
python3 examples/check-api-name.py "$API_NAME" --network beta
```

Expected, with the live counts on the day you run it:

```text
checked 144 services on beta (15 without a card); text-fingerprint-your-unique-suffix-api claimed by: nobody
ok: text-fingerprint-your-unique-suffix-api is free to claim on beta
```

The counts move as the registry grows. What matters is the shape: every
service counted, nobody claiming your name, then the ok line. If another
service claims it, choose a different API name now. Learning that
after registration costs an update transaction.

### Pricing, with the real distribution

Cost per relay in upokt is compute units times
`compute_units_to_tokens_multiplier`, divided by
`compute_unit_cost_granularity`. Applications pay it from stake,
suppliers earn it through settlement. Live values on 2026-12-11
(evidence 03, 08, and 12):

| Compute units | Beta cost per relay | Mainnet cost per relay |
| --- | --- | --- |
| 500 | 20 upokt (0.00002 POKT) | 100 upokt (0.0001 POKT) |
| 1,000 | 40 upokt | 200 upokt |
| 5,000 | 200 upokt | 1,000 upokt |
| 50,000 | 2,000 upokt | 10,000 upokt |

The same 500 compute units cost five times more on Mainnet, because the
Mainnet multiplier is 200,000 and Beta's is 40,000. Price for the network
you will actually serve. Per-relay fractions of an upokt are planning
figures only: relays are aggregated into a claim before settlement, and
integer rounding at claim level decides the whole upokt minted.

Where does 500 sit? Measured 2026-12-11 across every service (evidence
03): on Beta, 144 services, median 50,000 compute units, 10th percentile
500, 27 services at or below 500. On Mainnet, 282 services, median 5,000,
10th percentile 889, 18 at or below 500, none exactly at 500. So 500 is
deliberately at the low end. It fits here because the work is cheap, a
typical request is under 10 KB, and the answer is under 200 bytes. The
trade-off is real: at 0.0001 POKT per relay on Mainnet the price may be
too low to attract independent suppliers unless volume is high or you
supply the service yourself. Too high attracts no applications, too low
attracts no suppliers. If you raise the price, say why in the card.

Settlement does not pay the whole burned cost to the supplier. The live
tokenomics parameters on 2026-12-11, the same on Beta and Mainnet
(evidence 12), set `mint_ratio` to 0.975 and split each settled claim:
supplier 79 percent, block proposer 14 percent, DAO 4.5 percent, service
owner 2.5 percent, application 0. Those percentages apply to the minted
amount. At 500 compute units on Mainnet a relay burns 100 upokt from the
application and mints 97.5, split about 77.025 upokt to the supplier,
13.65 to the block proposer, about 4.3875 to the DAO, and about 2.4375
to the service owner, before any revenue share you configure. Query the
parameters again before you price:

```bash
pocketd query tokenomics params --network=main -o json
pocketd query tokenomics params --network=beta -o json
```

The Service Audit warns above the 95th percentile, 100,000 compute units
on both networks when measured. Price changes take effect at the next
session boundary, for everyone at once.

## Part 4: Generate and validate the metadata card

The card is the contract suppliers and gateways read. There are three
card files in this repo, and they are not interchangeable:

- `examples/card.json` is my registered Beta card, byte for byte what is
  stored on chain for `text-fingerprint-v1` (evidence 07). It is kept
  identical to the chain on purpose. Do not copy it.
- `examples/card.template.json` is the improved template your card is
  generated from, with an identity probe, a functional probe, a
  machine-readable spec link, and operator docs.
- `build/card.json` is your generated card. It is git-ignored. Changing
  a published card later takes an owner update transaction, gas only
  (Part 8).

Before generating, publish three pages at your own https URLs: human
docs, operator docs, and the machine-readable spec. `examples/openapi.json`
in this repo is the spec to publish, at a version-addressed URL you never
overwrite, for example
`https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json`.
A changed spec goes at a new version path, with the card updated to match.
Any static host works: GitHub Pages, Cloudflare Pages, Netlify, a Vercel
static deployment, or a plain server behind your domain. Then generate
the card with your real URLs in place of these:

```bash
python3 examples/make-card.py \
  --service-id "$SERVICE_ID" \
  --api-name "$API_NAME" \
  --docs-url "https://docs.your-domain.com/text-fingerprint/docs" \
  --spec-url "https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json" \
  --operator-docs-url "https://docs.your-domain.com/text-fingerprint/operators" \
  --output "$CARD_FILE"
```

The generator is strict about URLs, on purpose. It refuses anything that
is not https with a real hostname, and it refuses placeholder and
reserved hosts, including the `docs.your-domain.com` URLs above, so
replace them with your published pages. It also refuses a malformed
service ID or API name, a card of 4 KiB or more unless you pass
`--allow-large-card` (the Service Audit fails cards that size), and
overwriting an existing file unless you pass `--force`. The chain hard
limit is 256 KiB, but keep the card small and never inline the full API
specification in it.

What the generated card claims: implementation
`text-fingerprint >= 0.2.0`, maximum body 1,000,000 bytes, typical
response under 200 bytes, and three probes. Identity:
`GET /v1/version` returns your exact service ID. Readiness:
`GET /v1/health` returns ok, which the backend only does after its
self-test passes. Functional: `POST /v1/fingerprint` with the probe text
returns the known SHA-256. The 1 GB RAM and 1 GB disk figures are
conservative operator guidance for a stateless Python process, not a
measured minimum, and the typical request and response sizes describe
short text, not a benchmark. If your deployment cannot meet a claim,
change the card before registering, not after.

Validate the card:

```bash
pocketd tx service validate-card "$CARD_FILE"
```

Expected, with your byte count:

```text
✅ valid service card: pocket-service-card/v1, 3941 bytes (onchain max 262144)
```

Standalone validation catches card errors before they cost gas.
`add-service` repeats the check when you register, unless you pass
`--skip-card-validation`. Do not pass that flag. The chain stores the
card byte for byte and does not parse it, so a malformed card stays
malformed until an update replaces it. The full field reference is at
https://docs.pocket.network/services/register/.

## Part 5: Create a Beta account and fund it free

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

## Part 6: Register on Beta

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

## Part 7: Prove it is live

From the repo root, with `SERVICE_ID`, `CARD_FILE`, and `ADDRESS` set.
Query the record back and check every field:

```bash
pocketd query service show-service "$SERVICE_ID" --network=beta -o json
```

The record must show your ID, your name, your compute units, and your
address as `owner_address`. Then download the stored card raw and compare
it byte for byte with the file you registered:

```bash
pocketd query service card "$SERVICE_ID" --network=beta --raw > onchain-card.json
cmp "$CARD_FILE" onchain-card.json && echo "card bytes identical"
sha256sum "$CARD_FILE" onchain-card.json
# macOS: shasum -a 256 "$CARD_FILE" onchain-card.json
```

`--raw` prints the exact stored bytes. Without it, pocketd re-indents the
JSON, which proves the content but not the bytes. Silent `cmp` plus equal
SHA-256 hashes is the proof. `onchain-card.json` is git-ignored so it
cannot be committed by accident. For my service both hashes are
`9a2bec2b0ad33ae43b6f11abf6c7c242e619daa589aba4dff289bb4980587ee3`
(evidence 07).

Or run the whole proof as one command. It starts the backend on a free
port, checks the identity, health, and fingerprint probes, cross-checks
the hash independently, then checks the on-chain record and raw card
bytes:

```bash
SERVICE_ID="$SERVICE_ID" EXPECTED_OWNER="$ADDRESS" \
CARD_FILE="$CARD_FILE" ./examples/verify.sh
```

Expected final line:

```text
PASS: backend, identity, health, fingerprint, and on-chain record verified
```

With no variables set, `./examples/verify.sh` verifies my Beta service.
That is the fastest way to confirm this tutorial's claims before you
spend any effort (evidence 09, and evidence 11 from a fresh copy).

Serving it is Part 8.

## Part 8: Deploy on Mainnet

Do the full Beta run first, including serving relays on Beta with the
rehearsal below, before you put real money behind any of it. The reference
is the deployment guide at https://docs.pocket.network/services/deploy/.

The configuration files live in `examples/deploy/`: `miner.yaml`,
`relayer.yaml`, `redis.conf`, `docker-compose.yaml`,
`supplier_stake_config.yaml`, `app_stake_config.yaml`, `pocket-ap.yaml`,
`sage-service.yaml`, `Caddyfile.example`, `supplier-keys.example.yaml`,
and `check-placeholders.sh`. Every placeholder is a `REPLACE_WITH_...`
token or the `relay.example.org` hostname, and the preparation steps
below substitute them. I validated the miner and relayer configs on
2026-12-11 with the pocket-relay-miner v0.1.6 binary against Mainnet
endpoints (evidence 13). Run the Compose validation on your own host
before staking. Validation proves the files load; only a settled claim
proves your deployment serves relays.

### Rehearse serving on Beta first

The shipped configs are Mainnet configs. To serve relays on Beta first,
with free test POKT, copy the deployment directory and change these
values. Beta parameters were queried live on 2026-12-11 (evidence 03);
query them again before staking:

| Setting | Mainnet shipped value | Beta rehearsal value |
| --- | --- | --- |
| pocketd `--network` | `main` | `beta` on every query and transaction command |
| RelayMiner RPC | `https://sauron-rpc.infra.pocket.network` | `https://sauron-rpc.beta.infra.pocket.network` |
| RelayMiner gRPC | `sauron-grpc.infra.pocket.network:443` | `sauron-grpc.beta.infra.pocket.network:443` |
| Miner `chain_id` | `pocket` | `pocket-lego-testnet` |
| Miner `block_time_seconds` | 60 | 30 |
| pocket-ap `network` | `main` | `beta` |
| Registration fee | 1,000 POKT | 1,000 test POKT from the faucet |
| Supplier `min_stake` | 59,500 POKT | 59,500 test POKT |
| Application `min_stake` | 1,000 POKT | 1,000 test POKT |
| Keyring and home | `os` backend, `~/.pocket-provider-main` | `test` backend is acceptable, `~/.pocket-provider-beta` |
| Session | 20 blocks, about 20 minutes | 20 blocks, about 10 minutes |

Use a Beta hostname with publicly trusted TLS, or the endpoint checks
fail the rehearsal for the wrong reason. The sequence below is explicit:
every pocketd query and transaction carries `--network=beta`, and local
key commands take no network flag.

First, install and check the tools on the rehearsal host. You need Docker
with the Compose v2 plugin on Linux, at least 12 GiB of RAM and 8 vCPUs
for the compose limits, Caddy for TLS, and `pocket-ap` for relay tests:

```bash
docker compose version
caddy version
go install github.com/pokt-network/pocket-ap/cmd/pocket-ap@v0.1.3
pocket-ap version
```

Point the Beta hostname DNS A or AAAA record at the rehearsal host now,
and open TCP 80 and 443 in the firewall and any cloud security group.
Caddy needs port 80 for the ACME challenge and 443 for relays.

Copy the deployment directory to `examples/deploy-beta`. That exact
location matters: the compose file mounts `../backend.py`, which resolves
to `examples/backend.py` from both directories. The copy is git-ignored,
so substituted files and keys cannot be committed by accident:

```bash
copy_beta_deploy() {
  if [ -e examples/deploy-beta ]; then
    echo "refusing: examples/deploy-beta already exists." >&2
    echo "It may hold substituted Beta values or keys. Inspect it," >&2
    echo "move it aside yourself if it is stale, then run this" >&2
    echo "block again. Nothing was copied or changed." >&2
    return 1
  fi
  cp -R examples/deploy examples/deploy-beta || return 1
  export BETA_HOME="$HOME/.pocket-provider-beta"
  export BETA_OWNER_KEY="${KEY:-provider-beta}"
  export BETA_OPERATOR_KEY=supplier-operator-beta
  export BETA_APP_KEY=app-beta
  export BETA_RELAY_HOSTNAME="relay-beta.your-domain.com"
}
copy_beta_deploy
```

Set `BETA_RELAY_HOSTNAME` to a real Beta hostname you control, with DNS
pointing at the rehearsal host. Create the Beta operator and application
keys. The owner key is the Part 5 key that registered the service. Write
each new mnemonic down offline:

```bash
for KEY_NAME in "$BETA_OPERATOR_KEY" "$BETA_APP_KEY"; do
  if pocketd keys show "$KEY_NAME" -a \
      --keyring-backend test --home "$BETA_HOME" \
      >/dev/null 2>&1; then
    echo "$KEY_NAME already exists, reusing it"
  else
    pocketd keys add "$KEY_NAME" \
      --keyring-backend test --home "$BETA_HOME"
  fi
done
export OWNER_ADDRESS="$(pocketd keys show "$BETA_OWNER_KEY" -a \
  --keyring-backend test --home "$BETA_HOME")"
export OPERATOR_ADDRESS="$(pocketd keys show "$BETA_OPERATOR_KEY" -a \
  --keyring-backend test --home "$BETA_HOME")"
export APP_ADDRESS="$(pocketd keys show "$BETA_APP_KEY" -a \
  --keyring-backend test --home "$BETA_HOME")"
printf 'owner    %s\noperator %s\napp      %s\n' \
  "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"
```

Fund each Beta account from https://faucet.beta.pocket.network, in
repeated grants if needed: the owner needs the supplier `min_stake`,
59,500 test POKT on 2026-12-11, plus staking gas; the operator needs a
few test POKT, hold 10; the application needs the application
`min_stake`, 1,000 test POKT, plus gas. Re-read the live amounts with
`pocketd query supplier params --network=beta -o json` and
`pocketd query application params --network=beta -o json`, then check
every balance:

```bash
for ADDRESS in "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"; do
  pocketd query bank balances "$ADDRESS" --network=beta -o json
done
```

Now substitute the Beta copy. Set `RELAY_HOSTNAME` and `DEPLOY_DIR`, then
run the preparation block from Install HA RelayMiner and Redis below,
exactly as written. It refuses empty variables, placeholder IDs, and
localhost or reserved hostnames before it changes any file:

```bash
export RELAY_HOSTNAME="$BETA_RELAY_HOSTNAME"
export DEPLOY_DIR=examples/deploy-beta
```

After that block leaves you in `examples/deploy-beta`, point the copy at
Beta endpoints and the Beta chain:

```bash
convert_beta_endpoints() {
  sed -i.bak 's#https://sauron-rpc\.infra\.pocket\.network#https://sauron-rpc.beta.infra.pocket.network#g; s#sauron-grpc\.infra\.pocket\.network#sauron-grpc.beta.infra.pocket.network#g' \
    miner.yaml relayer.yaml || return 1
  sed -i.bak 's/chain_id: "pocket"/chain_id: "pocket-lego-testnet"/; s/block_time_seconds: 60/block_time_seconds: 30/' \
    miner.yaml || return 1
  sed -i.bak 's/^network: main/network: beta/' pocket-ap.yaml || return 1
  ./check-placeholders.sh || return 1
  if grep -Fq 'https://sauron-rpc.infra.pocket.network' miner.yaml relayer.yaml \
    || grep -Fq 'sauron-grpc.infra.pocket.network' miner.yaml relayer.yaml; then
    echo "refusing: a Mainnet endpoint survived in the Beta copy" >&2
    return 1
  fi
  grep -Fxq '  query_node_rpc_url: "https://sauron-rpc.beta.infra.pocket.network"' miner.yaml || { echo "refusing: miner Beta RPC not exact" >&2; return 1; }
  grep -Fxq '  query_node_grpc_url: "sauron-grpc.beta.infra.pocket.network:443"' miner.yaml || { echo "refusing: miner Beta gRPC not exact" >&2; return 1; }
  grep -Fxq '  query_node_rpc_url: "https://sauron-rpc.beta.infra.pocket.network"' relayer.yaml || { echo "refusing: relayer Beta RPC not exact" >&2; return 1; }
  grep -Fxq '  query_node_grpc_url: "sauron-grpc.beta.infra.pocket.network:443"' relayer.yaml || { echo "refusing: relayer Beta gRPC not exact" >&2; return 1; }
  grep -Fxq '  chain_id: "pocket-lego-testnet"' miner.yaml || { echo "refusing: Beta chain_id not exact" >&2; return 1; }
  grep -Fxq 'block_time_seconds: 30' miner.yaml || { echo "refusing: Beta block_time_seconds not exact" >&2; return 1; }
  grep -Fxq 'network: beta' pocket-ap.yaml || { echo "refusing: pocket-ap network is not beta" >&2; return 1; }
  rm -f *.bak
  grep -E 'sauron|chain_id|block_time' miner.yaml relayer.yaml
  grep '^network:' pocket-ap.yaml
}
convert_beta_endpoints
```

Confirm `stake_amount` in `supplier_stake_config.yaml` and
`app_stake_config.yaml` still equals the live Beta `min_stake` values,
and edit them if governance changed the amounts. Create the Beta operator
keys file on the rehearsal host only, mode 0600. The containers run as
UID 1000, so check `id -u` and hand the file to UID 1000 if your host
user is not, keeping mode 0600:

```bash
umask 077
OPERATOR_KEY_HEX="$(pocketd keys export "$BETA_OPERATOR_KEY" \
  --unarmored-hex --unsafe \
  --keyring-backend test --home "$BETA_HOME")"
printf 'keys:\n  - "%s"\n' "$OPERATOR_KEY_HEX" > supplier-keys.yaml
chmod 600 supplier-keys.yaml
unset OPERATOR_KEY_HEX
id -u
ls -l supplier-keys.yaml
```

If `id -u` did not print 1000, run
`sudo chown 1000:1000 supplier-keys.yaml` and confirm
`ls -l supplier-keys.yaml` still shows mode 0600.

Validate and start the Beta stack, then publish the endpoint through
Caddy. DNS and ports 80 and 443 must already be in place:

```bash
docker compose -f docker-compose.yaml run --rm --no-deps \
  miner miner validate --config /config/miner.yaml
docker compose -f docker-compose.yaml run --rm --no-deps \
  relayer relayer validate --config /config/relayer.yaml
SERVICE_ID="$SERVICE_ID" docker compose -f docker-compose.yaml up -d
docker compose -f docker-compose.yaml ps
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8081/ready
curl -s "http://127.0.0.1:8081/ready/$SERVICE_ID"
cp Caddyfile.example Caddyfile
caddy validate --config Caddyfile
caddy run --config Caddyfile
```

Run Caddy under your process supervisor rather than in the foreground,
and confirm `curl -I https://$BETA_RELAY_HOSTNAME/` answers with a
publicly trusted certificate before staking. Then record the Beta
operator public key on chain with a self-transfer:

```bash
pocketd tx bank send "$BETA_OPERATOR_KEY" "$OPERATOR_ADDRESS" 1upokt \
  --from "$BETA_OPERATOR_KEY" --keyring-backend test \
  --home "$BETA_HOME" --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll that transaction to commitment as in Part 6 with `--network=beta`,
then confirm the account record carries `public_key` before staking:

```bash
pocketd query auth account "$OPERATOR_ADDRESS" --network=beta -o json
```

Stake the Beta supplier, signing as the operator. Poll the stake
transaction to commitment before querying, a broadcast response is not a
committed stake. Then verify the record shows your owner, operator,
service, endpoint, and stake amount, and check the relayer's view:

```bash
pocketd tx supplier stake-supplier \
  --config ./supplier_stake_config.yaml \
  --from "$BETA_OPERATOR_KEY" --keyring-backend test \
  --home "$BETA_HOME" --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query supplier show-supplier "$OPERATOR_ADDRESS" \
  --network=beta -o json
docker compose -f docker-compose.yaml run --rm --no-deps \
  relayer relayer validate --config /config/relayer.yaml --check-stake
```

Stake the Beta application for relay tests (the stake command is the next
block), poll it to commitment, then query the application record and
confirm it lists your service and stake amount:

```bash
pocketd query application show-application "$APP_ADDRESS" \
  --network=beta -o json
```

The stake command itself:

```bash
pocketd tx application stake-application \
  --config ./app_stake_config.yaml \
  --from "$BETA_APP_KEY" --keyring-backend test \
  --home "$BETA_HOME" --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Wait for the next Beta session, about 10 minutes, then send a real relay
with `pocket-ap`. Export the application key into the environment only,
answer the export confirmation at the terminal, and unset `APP_KEY_HEX`
as soon as you are done with it, including if a call fails or you
interrupt one:

```bash
APP_KEY_HEX="$(pocketd keys export "$BETA_APP_KEY" \
  --unarmored-hex --unsafe \
  --keyring-backend test --home "$BETA_HOME")"
POCKET_APP_PRIVATE_KEY="$APP_KEY_HEX" pocket-ap call \
  --config ./pocket-ap.yaml \
  --service "$SERVICE_ID" --rpc-type rest \
  -X POST --path /v1/fingerprint \
  -d '{"text": "Pocket Network"}' -v
```

For the direct comparison, start a standalone backend copy in a second
terminal from `examples/deploy-beta` and leave it running only for the
comparison:

```bash
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT=8080 \
python3 ../backend.py
```

Then, back in the first terminal:

```bash
POCKET_APP_PRIVATE_KEY="$APP_KEY_HEX" pocket-ap call \
  --config ./pocket-ap.yaml \
  --service "$SERVICE_ID" --rpc-type rest \
  --compare http://127.0.0.1:8080 \
  -X POST --path /v1/fingerprint \
  -d '{"text": "Pocket Network"}' -v
unset APP_KEY_HEX
```

Stop the standalone backend when the comparison is done. The relayed hash
must equal the direct hash. Confirm the accounting on chain and keep
going until a claim settles, paging with `--limit` and `--offset` until
you have seen every claim:

```bash
pocketd query proof list-claims \
  --supplier-operator-address "$OPERATOR_ADDRESS" --network=beta \
  --limit 100 --offset 0 --count-total -o json
```

A claim is settled when `proof_validation_status` reads `VALIDATED`. Run
the Service Audit against Beta with your service ID and operator address:

```text
https://mcp.pocketmcp.network/api/audit?network=beta&ids=<your-service-id>&operator=<pokt1your-operator>
```

When the rehearsal passes, stop the Beta stack with
`docker compose -f docker-compose.yaml down` from `examples/deploy-beta`.
Do not reuse the Beta copy, keys, or hostname for Mainnet. The Mainnet
path starts again from the shipped `examples/deploy` files, a fresh home,
and fresh keys.

### What Mainnet deployment really costs

Live Mainnet parameters on 2026-12-11 (evidence 08). Query them again
before transacting:

| Item | Amount | Kind |
| --- | --- | --- |
| Service registration, `add_service_fee` | 1,000 POKT plus gas | Spent, once |
| Supplier stake, `min_stake` | 59,500 POKT | Locked as stake, not a fee |
| Application stake for your own relay tests | 1,000 POKT | Locked as stake; your relays burn from it |
| Operator working balance | A few POKT, hold 10 | Claim and proof transaction fees |
| Infrastructure | Your hosting bill | Backend, RelayMiner, Redis, proxy, TLS hostname |

A serving service also needs a staked supplier, and that is the large
number. If another supplier stakes on your service, they carry the stake and
run their own backend and RelayMiner. If you are the first supplier, you
carry it.

Budget a day for the deployment, plus a session or two for the network to
pick the supplier up. A session is 20 blocks, about 20 minutes on
Mainnet. Locked stake is not liquid: on 2026-12-11 the supplier unbonding
period was 1429 sessions, about 20 days, and the application unbonding
period 3 sessions, about 1 hour. Those times are planning figures from
the session length, not a chain guarantee. Your own relay tests burn
application stake at the per-relay price, so keep that balance above the
minimum.

### Create the accounts, in sequence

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

### Fund the accounts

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

### Register on Mainnet, safely

Validate the stack before you register. Registration spends the permanent
1,000 POKT fee, so do the preparation block, operator keys file, and
Compose validation in Install HA RelayMiner and Redis below first, on the
deployment host, with the Mainnet values. Only when both configs validate
with the exact files you will start, come back here and register. The
sections are in reading order; the spending order is validate, then
register, then stake.

The ID is permanent on Mainnet too. Check the ID and API name on Mainnet
first, as in Part 3 with `--network main`. On 2026-12-11 my ID and API
name were both unclaimed on Mainnet (evidence 08); yours need their own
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

### Install HA RelayMiner and Redis

Use HA RelayMiner, the recommended RelayMiner for new services. The
single-process RelayMiner in pocketd is legacy and struggles with REST.
HA RelayMiner is one binary run as two processes, relayer and miner, plus
Redis. The relayer verifies signed relays, forwards them to your backend,
signs the response, and queues the relay in Redis. The miner builds
claims from the queue and submits claim then proof in their on-chain
windows. Redis holds relays until they are claimed and proved, so it
needs a persistent volume and must never evict.

This tutorial pins pocket-relay-miner v0.1.6, current on 2026-12-11, and
Redis 8.10.1. Relayer and miner must run the same release. Check the
releases page before upgrading. The compose stack runs backend, Redis,
miner, and relayer with CPU and memory limits on every process: memory
limits sum to 10.5 GiB and CPU limits to 7 CPUs. Provision at least 12
GiB of RAM and 8 vCPUs so the host, Docker, and the reverse proxy have
headroom. A smaller host will throttle or OOM-kill a process under load,
and a killed miner misses claim and proof windows.

Mainnet endpoints, already set in the configs:

```text
RPC   https://sauron-rpc.infra.pocket.network
gRPC  sauron-grpc.infra.pocket.network:443
```

Public Sauron endpoints are fine for a first deployment. For production,
point the miner at a full node you control, because it submits the claims
and proofs that determine payment.

Prepare the files. You need `OWNER_ADDRESS`, `OPERATOR_ADDRESS`,
`SERVICE_ID`, and `RELAY_HOSTNAME` set from the account steps. The block
below validates all four before it changes any file, substitutes the
placeholders, and runs the placeholder check. Rerunning it with the same
values is safe. Rerunning with different values after a successful run
refuses before changing anything: restore the deploy files from git, or
start from a fresh copy, then run it once with the new values.
`DEPLOY_DIR` defaults to `examples/deploy`; the Beta rehearsal sets it to
`examples/deploy-beta`, and the Mainnet account steps unset it again:

```bash
prepare_deploy_files() {
  local deploy_dir="${DEPLOY_DIR:-examples/deploy}"
  python3 - <<'PYEOF' || return 1
import os
import re
import sys

values = {
    name: os.environ.get(name, "")
    for name in (
        "OWNER_ADDRESS",
        "OPERATOR_ADDRESS",
        "SERVICE_ID",
        "RELAY_HOSTNAME",
    )
}
for name, value in values.items():
    if not value:
        print(
            f"refusing: {name} is unset or empty. Set it from the "
            "account steps first. No file was changed.",
            file=sys.stderr,
        )
        raise SystemExit(1)

service_id = values["SERVICE_ID"]
if len(service_id) > 42 or not re.fullmatch(
    r"[A-Za-z0-9][A-Za-z0-9_-]*", service_id
):
    print(
        "refusing: SERVICE_ID must be 1 to 42 characters, start "
        "with a letter or digit, and then use only letters, "
        "digits, hyphens, and underscores. No file was changed.",
        file=sys.stderr,
    )
    raise SystemExit(1)
placeholder_tokens = (
    "your-unique-suffix",
    "replace-with",
    "replace_with",
    "pokt1replace",
    "example.org",
    "example.com",
    "example.net",
    "your-domain",
)
if any(
    token in service_id.lower() for token in placeholder_tokens
) or re.search(r"__[A-Za-z0-9_]+__", service_id):
    print(
        "refusing: SERVICE_ID still carries a tutorial "
        "placeholder. Choose your own unique ID. "
        "No file was changed.",
        file=sys.stderr,
    )
    raise SystemExit(1)

def bech32_ok(address):
    charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
    if not re.fullmatch(r"pokt1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{38}", address):
        return False
    data = [charset.index(char) for char in address[5:]]
    hrp = [ord(char) >> 5 for char in "pokt"] + [0] + [
        ord(char) & 31 for char in "pokt"
    ]
    check = 1
    for value in hrp + data:
        top = check >> 25
        check = ((check & 0x1FFFFFF) << 5) ^ value
        for index, generator in enumerate(
            (0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)
        ):
            if (top >> index) & 1:
                check ^= generator
    return check == 1

for name in ("OWNER_ADDRESS", "OPERATOR_ADDRESS"):
    address = values[name]
    if not bech32_ok(address) or "pokt1replace" in address.lower():
        print(
            f"refusing: {name} is not a pokt1 account address with "
            "a correct bech32 checksum. Set it from pocketd keys "
            "show first. No file was changed.",
            file=sys.stderr,
        )
        raise SystemExit(1)
if values["OWNER_ADDRESS"] == values["OPERATOR_ADDRESS"]:
    print(
        "refusing: OWNER_ADDRESS and OPERATOR_ADDRESS are the same "
        "account. Owner and operator must be different accounts. "
        "No file was changed.",
        file=sys.stderr,
    )
    raise SystemExit(1)

hostname = values["RELAY_HOSTNAME"]
host_lower = hostname.lower()
labels = host_lower.split(".")
reserved_tlds = {
    "local",
    "invalid",
    "example",
    "test",
    "onion",
    "internal",
    "localhost",
    "arpa",
    "alt",
}
reserved_hosts = (
    "example.com",
    "example.org",
    "example.net",
    "your-domain.com",
)
hostname_ok = (
    len(hostname) <= 253
    and len(labels) >= 2
    and all(
        1 <= len(label) <= 63
        and re.fullmatch(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?", label)
        for label in labels
    )
    and re.fullmatch(r"[a-z]{2,}", labels[-1]) is not None
    and labels[-1] not in reserved_tlds
    and host_lower != "localhost"
    and not host_lower.endswith(".localhost")
    and not any(
        host_lower == reserved
        or host_lower.endswith("." + reserved)
        for reserved in reserved_hosts
    )
    and "your-domain" not in labels
    and not any(
        token in host_lower for token in placeholder_tokens
    )
    and re.search(r"__[A-Za-z0-9_]+__", hostname) is None
)
if not hostname_ok:
    print(
        "refusing: RELAY_HOSTNAME must be your own public "
        "hostname, for example relay.fingerprint-docs.dev. "
        "Localhost, reserved hosts, placeholder hosts, and raw "
        "IP addresses are refused. No file was changed.",
        file=sys.stderr,
    )
    raise SystemExit(1)
PYEOF
  RELAY_HOSTNAME="$(printf '%s' "$RELAY_HOSTNAME" | tr '[:upper:]' '[:lower:]')"
  export RELAY_HOSTNAME
  cd "$deploy_dir" || return 1
  local file
  for file in miner.yaml relayer.yaml redis.conf docker-compose.yaml \
    supplier_stake_config.yaml app_stake_config.yaml pocket-ap.yaml \
    sage-service.yaml Caddyfile.example supplier-keys.example.yaml \
    check-placeholders.sh; do
    if [ ! -f "$file" ]; then
      echo "refusing: expected deployment file $file is missing" >&2
      return 1
    fi
  done
  python3 - <<'PYEOF' || return 1
import os
import sys

expected = {
    "relayer.yaml": [("REPLACE_WITH_YOUR_SERVICE_ID", os.environ["SERVICE_ID"])],
    "supplier_stake_config.yaml": [
        ("REPLACE_WITH_YOUR_SERVICE_ID", os.environ["SERVICE_ID"]),
        ("REPLACE_WITH_OWNER_ADDRESS", os.environ["OWNER_ADDRESS"]),
        ("REPLACE_WITH_OPERATOR_ADDRESS", os.environ["OPERATOR_ADDRESS"]),
        ("relay.example.org", os.environ["RELAY_HOSTNAME"]),
    ],
    "app_stake_config.yaml": [("REPLACE_WITH_YOUR_SERVICE_ID", os.environ["SERVICE_ID"])],
    "pocket-ap.yaml": [("REPLACE_WITH_YOUR_SERVICE_ID", os.environ["SERVICE_ID"])],
    "sage-service.yaml": [("REPLACE_WITH_YOUR_SERVICE_ID", os.environ["SERVICE_ID"])],
    "Caddyfile.example": [("relay.example.org", os.environ["RELAY_HOSTNAME"])],
}
for filename, pairs in expected.items():
    with open(filename, encoding="utf-8", errors="strict") as handle:
        text = handle.read()
    for placeholder, value in pairs:
        if placeholder not in text and value not in text:
            print(
                f"refusing: {filename} has neither the placeholder "
                f"{placeholder} nor the current value {value}. It was "
                "already prepared with different values, so rerunning "
                "would keep stale values. Restore the deploy files "
                "from git or start from a fresh copy, then run "
                "preparation once with the new values. No file was "
                "changed.",
                file=sys.stderr,
            )
            raise SystemExit(1)
PYEOF
  sed -i.bak "s/REPLACE_WITH_YOUR_SERVICE_ID/$SERVICE_ID/g" \
    relayer.yaml supplier_stake_config.yaml app_stake_config.yaml \
    pocket-ap.yaml sage-service.yaml || return 1
  sed -i.bak "s/REPLACE_WITH_OWNER_ADDRESS/$OWNER_ADDRESS/g" \
    supplier_stake_config.yaml || return 1
  sed -i.bak "s/REPLACE_WITH_OPERATOR_ADDRESS/$OPERATOR_ADDRESS/g" \
    supplier_stake_config.yaml || return 1
  sed -i.bak "s/relay.example.org/$RELAY_HOSTNAME/g" \
    supplier_stake_config.yaml Caddyfile.example || return 1
  local pair file value
  for pair in \
    "relayer.yaml:$SERVICE_ID" \
    "supplier_stake_config.yaml:$SERVICE_ID" \
    "supplier_stake_config.yaml:$OWNER_ADDRESS" \
    "supplier_stake_config.yaml:$OPERATOR_ADDRESS" \
    "supplier_stake_config.yaml:$RELAY_HOSTNAME" \
    "app_stake_config.yaml:$SERVICE_ID" \
    "pocket-ap.yaml:$SERVICE_ID" \
    "sage-service.yaml:$SERVICE_ID" \
    "Caddyfile.example:$RELAY_HOSTNAME"; do
    file="${pair%%:*}"
    value="${pair#*:}"
    if ! grep -Fq -- "$value" "$file"; then
      echo "refusing: $file does not contain the current value $value" >&2
      return 1
    fi
  done
  ./check-placeholders.sh || return 1
}
prepare_deploy_files
```

Any line the check prints is a placeholder that still needs your value.
Fix it and run the check again. `supplier-keys.example.yaml` is the
retained template and is not content-searched; the real
`supplier-keys.yaml` and `Caddyfile`, when they exist, are checked, so a
stale hostname cannot hide in either. Only when it prints no placeholders
left, remove the backups with `rm -f *.bak`. Stay in `examples/deploy`
for the rest of Part 8 unless a step says otherwise.

Create the operator keys file. This exports the operator private key, so
do it on the deployment host only, keep it mode 0600, and never commit
it. pocketd asks for confirmation before exporting; answer it yourself at
the terminal and do not pipe a yes in from a script:

```bash
umask 077
OPERATOR_KEY_HEX="$(pocketd keys export "$OPERATOR_KEY" \
  --unarmored-hex --unsafe \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
printf 'keys:\n  - "%s"\n' "$OPERATOR_KEY_HEX" > supplier-keys.yaml
chmod 600 supplier-keys.yaml
unset OPERATOR_KEY_HEX
```

The containers run as UID 1000. Check `id -u`; if your host user is not
1000, hand the file over with `sudo chown 1000:1000 supplier-keys.yaml`
and confirm `ls -l supplier-keys.yaml` still shows mode 0600.

What the configs set, and why:

- `miner.yaml`: same Redis as the relayer, Mainnet RPC and gRPC,
  `chain_id: pocket`, `block_time_seconds: 60`, operator keys file,
  metrics on 9092.
- `relayer.yaml`: listen 8080, same Redis and keys, your service with
  `default_backend: rest`, backend URL `http://backend:8080`,
  `max_body_size_bytes: 1000000` matching the card, health check on
  `/v1/health`, ready endpoint on 8081, metrics on 9090.
- `redis.conf`: `maxmemory 3gb` under the 4g container limit,
  `maxmemory-policy noeviction`, RDB snapshots on a persistent volume.
  Both RelayMiner processes refuse Redis older than 8.10, a `maxmemory`
  of 0, or an evicting policy. Never publish the Redis port.
- `docker-compose.yaml`: backend 512m and 1 CPU, Redis 4g and 2 CPUs,
  miner 4g and 2 CPUs, relayer 2g and 2 CPUs, with Go memory and CPU
  limits to match. The backend publishes no port. The relayer, ready,
  and metrics ports bind to loopback only.

Validate both configs with the exact files you will start, before
staking anything. From `examples/deploy`:

```bash
docker compose -f docker-compose.yaml run --rm --no-deps \
  miner miner validate --config /config/miner.yaml
docker compose -f docker-compose.yaml run --rm --no-deps \
  relayer relayer validate --config /config/relayer.yaml
```

Or install the binary and validate directly. Run the same preparation
first, and make the Redis hostname and keys file path resolve on this
host, because the shipped values name the compose network and container
mount. Download the v0.1.6 archive for your architecture, verify it
against the release `checksums.txt`, then, from `examples/deploy`:

```bash
pocket-relay-miner miner validate --config miner.yaml
pocket-relay-miner relayer validate --config relayer.yaml
```

Expected either way: `config OK: ... would start` and exit status 0 for
both. Direct-binary validation proves the files load on this host; the
Compose path also proves the mounts, container user, and loopback ports.
After staking, validate again with `--check-stake` on the relayer.

### Run the backend for production

The compose stack runs the backend for you, on the private container
network, with no published port and no per-IP rate limit. Behind the
RelayMiner every relay arrives from one address, so a per-IP limit would
cap the whole service. Enforce rate limits at the reverse proxy or in the
RelayMiner. If you run the backend outside compose, keep it on localhost
or a private network. From `examples/deploy`, the backend is one level
up:

```bash
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT=8080 \
MAX_BODY_BYTES=1000000 MAX_CONCURRENT_REQUESTS=64 \
RATE_LIMIT_PER_MINUTE=0 SOCKET_TIMEOUT_SECONDS=10 \
REQUEST_DEADLINE_SECONDS=30 \
python3 ../backend.py
```

Run it under your process supervisor so it restarts on failure. The
RelayMiner signs whatever bytes the backend returns, status and body
included, which is why every response is a JSON object and responses must
not be gzipped. Answer well inside the relay timeout: a relay that
finishes after the session plus its grace period is not paid. Keep the
JSON access log and alert on 5xx responses and health probe failures.

Start the stack from `examples/deploy`:

```bash
SERVICE_ID="$SERVICE_ID" docker compose -f docker-compose.yaml up -d
docker compose -f docker-compose.yaml ps
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8081/ready
curl -s "http://127.0.0.1:8081/ready/$SERVICE_ID"
curl -s http://127.0.0.1:9090/metrics | head
curl -s http://127.0.0.1:9092/metrics | head
```

Expected: every service healthy, `/ready` answering 200 once the relayer
can serve, and the per-service check showing your backend healthy.
`/ready` answers 503 until the miner is running, so a relayer that never
turns ready usually means the miner is not up. Scrape relayer metrics on
loopback 9090 and miner metrics on loopback 9092.

### Publish the endpoint and stake the supplier

The relayer speaks plain HTTP. Terminate TLS at a reverse proxy, Caddy,
nginx, or a cloud load balancer, on a public https hostname with a
publicly trusted certificate, and forward to the relayer loopback port.
That https hostname is the endpoint you stake. Plain HTTP and raw IP
endpoints can be refused by gateways. Do not add authentication at the
proxy: every relay is already signed.

With Caddy, from `examples/deploy`: point the hostname DNS at this host,
open TCP 80 and 443, then rename and run it:

```bash
cp Caddyfile.example Caddyfile
caddy validate --config Caddyfile
caddy run --config Caddyfile
```

Run Caddy under your process supervisor for production. Confirm the
endpoint answers over TLS with a publicly trusted certificate before
staking, for example `curl -I https://$RELAY_HOSTNAME/`.

Before staking, record the operator public key on chain with a tiny
self-transfer. Gateways reject responses from an operator whose key they
cannot look up:

```bash
pocketd tx bank send "$OPERATOR_KEY" "$OPERATOR_ADDRESS" 1upokt \
  --from "$OPERATOR_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll it to commitment as in Part 6, then confirm the account record
carries `public_key`. Do not stake before it appears:

```bash
pocketd query auth account "$OPERATOR_ADDRESS" --network=main -o json
```

Check `supplier_stake_config.yaml` after substitution: owner, operator,
the live `min_stake` as `stake_amount`, revenue share, service ID, https
endpoint, and `rpc_type: REST` matching the card. Then stake, signing as
the operator. Poll to commitment before querying, then verify the record:

```bash
pocketd tx supplier stake-supplier \
  --config ./supplier_stake_config.yaml \
  --from "$OPERATOR_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query supplier show-supplier "$OPERATOR_ADDRESS" \
  --network=main -o json
docker compose -f docker-compose.yaml run --rm --no-deps \
  relayer relayer validate --config /config/relayer.yaml --check-stake
```

The stake config lists every service the supplier serves. To add one
later, stake again with the full list, add the service to the relayer
config at the same time, and restart the relayer. The new configuration
takes effect at the next session.

### Stake an application and test real relays

Relays are paid by application stake, so end-to-end testing needs an
application staked for your service. On Mainnet the minimum is 1,000 POKT
locked as stake. `app_stake_config.yaml` carries the amount and exactly
one service ID. Stake it, poll to commitment, then confirm the record
lists your service and stake amount. Your own relays burn from this
stake:

```bash
pocketd tx application stake-application \
  --config ./app_stake_config.yaml \
  --from "$APP_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query application show-application "$APP_ADDRESS" \
  --network=main -o json
```

Wait for the next session, then send relays with `pocket-ap`, the
command-line relay client. It signs with the application key directly; no
gateway or delegation is needed. Install a pinned release if the Beta
rehearsal did not already. Building from source needs the Go version in
the pocket-ap `go.mod`, Go 1.27.3 for the release current on 2026-12-11,
so check `go version` first:

```bash
go install github.com/pokt-network/pocket-ap/cmd/pocket-ap@v0.1.3
pocket-ap version
```

Or with Homebrew. On Homebrew 6 or newer the tap must be trusted first,
and trusting the single formula is the narrower grant:

```bash
brew tap pokt-network/tap
brew trust --formula pokt-network/tap/pocket-ap
brew install pocket-ap
pocket-ap version
```

Export the application key into the environment only, answer the export
confirmation at the terminal, and never write the key to a file. Run this
from `examples/deploy`:

```bash
APP_KEY_HEX="$(pocketd keys export "$APP_KEY" \
  --unarmored-hex --unsafe \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
POCKET_APP_PRIVATE_KEY="$APP_KEY_HEX" pocket-ap call \
  --config ./pocket-ap.yaml \
  --service "$SERVICE_ID" --rpc-type rest \
  -X POST --path /v1/fingerprint \
  -d '{"text": "Pocket Network"}' -v
```

Keep `APP_KEY_HEX` set only until the comparison below finishes, then
unset it. Unset it immediately if you skip the comparison, if either call
fails, or if you interrupt one.

The answer must carry the same SHA-256 as Part 1. The `--compare` flag
sends the same request straight to a URL and diffs the answers. The
compose backend publishes no port, so run a standalone copy on loopback
8080 in a second terminal, from `examples/deploy`:

```bash
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT=8080 \
python3 ../backend.py
```

Then, back in the first terminal, compare against it:

```bash
POCKET_APP_PRIVATE_KEY="$APP_KEY_HEX" pocket-ap call \
  --config ./pocket-ap.yaml \
  --service "$SERVICE_ID" --rpc-type rest \
  --compare http://127.0.0.1:8080 \
  -X POST --path /v1/fingerprint \
  -d '{"text": "Pocket Network"}' -v
unset APP_KEY_HEX
```

The relayed hash must equal the direct hash and the independent
`sha256sum`. Stop the standalone backend when the comparison is done; the
compose backend is the one serving relays.

Confirm the accounting on chain and keep going until a claim settles.
`list-claims` pages at 100 records by default, so page with `--limit` and
`--offset` until you have seen every claim for your operator:

```bash
pocketd query proof list-claims \
  --supplier-operator-address "$OPERATOR_ADDRESS" --network=main \
  --limit 100 --offset 0 --count-total -o json
```

A claim is settled when `proof_validation_status` reads `VALIDATED`.
Settlement is not instant: the session must end, then the claim and proof
windows run, so allow at least one to two sessions after the relay
session, about 10 to 20 minutes on Beta and 20 to 40 on Mainnet. Poll
every few minutes, keep the operator balance above a few POKT so the
proof transaction can pay its fee, and do not restake or restart the
miner mid-window unless it is down.

A settled claim is the only on-chain proof that a relay went through the
protocol, reached the backend, and was paid. The Service Audit requires
one on the network you submit for.

### Gateway operators, Service Audit, and listing

Gateway operators configure services manually today. Publish the SAGE
snippet in `sage-service.yaml`, with your service ID substituted, in your
operator docs: type passthrough, `rpc_types: ["rest"]`, relay timeout
30s, and health checks mirroring the card probes. Do not add a sync check
or sync allowance. This is not a blockchain service.

Run the Service Audit against Mainnet before asking for any listing. It
checks registration, a valid card under 4 KiB, API name uniqueness, the
supplier stake, an https endpoint whose rpc type matches the card,
publicly trusted TLS, at least one settled claim, content quality
including the identity and functional probes and a machine-readable spec,
and price against the 95th percentile:

```text
https://mcp.pocketmcp.network/api/audit?network=main&ids=<your-service-id>&operator=<pokt1your-operator>
```

Registering and supplying a service needs nobody's permission. Listing on
the Agentic Portal is separate and curated by the Pocket Network
Foundation. It accepts services that are new and not substantially the
same as one already listed, that are not about Pocket itself, that serve
lawful content, and that pass the Service Audit on Mainnet including a
settled claim. A listed service with no requests for more than 30 days
may be delisted. When the Service Audit passes, request the listing by email to
directors@pokt.foundation with the service ID and network, your supplier
operator address, one line on what the service does and who it is for,
and the Service Audit result. See
https://docs.pocket.network/agent-services/list-your-service/.

### Manage the service: update, transfer, allowlist

All three commands are owner-signed and cost gas only. They run from
`examples/deploy`, and `CARD_FILE` is the absolute card path set at the
start of Part 8. Re-read the live compute units before any update,
because `add-service` replaces the name and price with what you pass. A
stale price silently reprices the service. Repeat the card identity
confirmation from Register on Mainnet, safely above, so a stale Beta card
cannot be published by an update.

Update name, price, or card. Omitting `--card-file` preserves the stored
card, and there is no way to clear a card back to empty. A price change
takes effect at the next session boundary:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll the update to commitment as in Part 6 with `--network=main`, then
verify the record and the raw stored card:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
pocketd query service card "$SERVICE_ID" --network=main --raw > onchain-card.json
cmp "$CARD_FILE" onchain-card.json && echo "card bytes identical"
```

Transfer ownership. Replace `REPLACE_WITH_NEW_OWNER_ADDRESS` with the real
new owner address first; the token is not an address and pocketd will
refuse it. The new owner immediately gains sole right to update the
service and receives the owner's share of settlements. The transfer
cannot be reversed except by the new owner transferring it back:

```bash
pocketd tx service transfer-service "$SERVICE_ID" \
  REPLACE_WITH_NEW_OWNER_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll it to commitment, then confirm `owner_address` is exactly the new
owner before treating the transfer as done:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
```

Restrict who may supply the service. Warning first: include your own
supplier owner or operator address in the very first allowlist entry.
Once the list is non-empty, unlisted suppliers are on the path to
deactivation for the service, including yours if you forgot it. Replace
the `REPLACE_WITH_SUPPLIER_ONE_ADDRESS` and
`REPLACE_WITH_SUPPLIER_TWO_ADDRESS` tokens with real addresses. Entries
are supplier owner or operator addresses in canonical lowercase bech32,
at most 100 combined across `--add` and `--remove` in one update. New
stakes by unlisted suppliers are rejected at once. Already-staked
unlisted suppliers are deactivated at the second session start after the
first entry is added to an open service, so finish the list within the
current session, and at the next session start after a later removal.
Current sessions are never affected. (Timing and cap from the pocketd
v0.1.37 `update-supplier-allowlist --help` text, checked 2026-12-11.)

```bash
pocketd tx service update-supplier-allowlist "$SERVICE_ID" \
  --add REPLACE_WITH_SUPPLIER_ONE_ADDRESS,REPLACE_WITH_SUPPLIER_TWO_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query service supplier-allowlist "$SERVICE_ID" --network=main -o json
```

Poll the allowlist transaction to commitment as in Part 6 with
`--network=main` before that query, then confirm the list contains
exactly the addresses you meant, including your own supplier. Use
`--remove` with the same shape to take suppliers off. An empty allowlist
means any supplier may serve the service, the right default for a public
service.

## Evidence

The captures in `evidence/` are the sanitized test results behind the
claims above: commands, dates, exit statuses, and raw output, with no
mnemonics or private keys anywhere.

- `evidence/01-install-and-checksum.txt`: release checksums, archive
  verification, binary version.
- `evidence/02-backend-test.txt`: backend probes and the test suite.
- `evidence/03-beta-params-and-id-check.txt`: live Beta parameters, the
  taken ID, the API name check, the compute-unit distribution.
- `evidence/04-card-validation.txt`: card generation and validation,
  placeholder refusal, card sizes.
- `evidence/05-faucet-and-balance.txt`: faucet grant and balance.
- `evidence/06-registration-broadcast.txt`: the registration broadcast.
- `evidence/07-service-live.txt`: on-chain record and raw card proof.
- `evidence/08-mainnet-params.txt`: live Mainnet parameters, read only.
- `evidence/09-verify-script-run.txt`: `verify.sh` against the live Beta
  service.
- `evidence/10-script-guard-tests.txt`: the script guard suite, run
  against a fake pocketd so nothing broadcasts.
- `evidence/11-clean-reproduction.txt`: tests and live verification from
  a fresh clone.
- `evidence/12-pricing.txt`: cost-per-relay arithmetic and the settlement
  distribution.
- `evidence/13-deploy-config-validation.txt`: miner and relayer config
  validation with the v0.1.6 binary.

Run the tests yourself:

```bash
python3 -m unittest discover -s tests -v
bash tests/test_scripts.sh
./examples/verify.sh
```

The first two need no network and no pocketd. The third queries the live
Beta service and fails, rather than skipping, if pocketd is missing. CI
runs the backend and script tests on Ubuntu and macOS across Python 3.10
and 3.12.

## Sources

- Register a Service: https://docs.pocket.network/services/register/
- Deploy a Service: https://docs.pocket.network/services/deploy/
- Service Management: https://docs.pocket.network/services/management
- Services overview: https://docs.pocket.network/services/
- List Your Service and Service Audit:
  https://docs.pocket.network/agent-services/list-your-service/
- Accounts, Keys and Fees:
  https://docs.pocket.network/pocketd/accounts-keys
- Networks: https://docs.pocket.network/get-started/networks
- Supplier Staking:
  https://docs.pocket.network/node-operators/supplier-staking/
- Application Staking:
  https://docs.pocket.network/developers/application-staking/
- Explorer services: https://explorer.pocket.network/services
- Explorer parameters: https://explorer.pocket.network/params
- Beta faucet: https://faucet.beta.pocket.network
- pocketd v0.1.37 release checksum:
  https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum
- HA RelayMiner repository and deployment runbooks:
  https://github.com/pokt-network/pocket-relay-miner

## License

MIT. See `LICENSE`.
