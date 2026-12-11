# Become a Pocket service provider: register your service on chain and prove it live

By the end of this tutorial you will have built a small API backend,
registered it as a Pocket service on the Beta TestNet for free, and proved
the registration on chain: the service record, its owner, its price, and the
exact metadata card stored on chain, byte for byte. A final part gives the
complete Mainnet deployment path as instructions: registration, supplier
staking, RelayMiner, a public TLS endpoint, relay testing, and Service
Audit, with the real costs stated plainly.

The service is Text Fingerprint. You POST a text, it returns the SHA-256
fingerprint and simple counts:

```json
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

That answer is deterministic, and any caller can check it independently
with `sha256sum`. A service whose answers callers can verify is a good first
service to provide.

## The proven example, and the one thing you must change

The author's service, `text-fingerprint-v1`, is registered and live on
Pocket Beta TestNet, owned by
`pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2`, at 500 compute units per
relay. Registration transaction
`0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F` committed
with code 0 at Beta height 896439. You can query it right now, and
`./examples/verify.sh` proves it end to end.

That ID is taken. It belongs to the author, so you cannot register it, and
checking it will not return the NotFound result a free ID returns. Choose
your own unique ID and use it in every step: the backend identity, the
metadata card, the registration command, and verification. This tutorial
threads one variable, `SERVICE_ID`, through all of them so nothing drifts.

What was executed for this tutorial, and what was not:

- Executed on Beta with free test POKT: backend tests, card generation and
  validation, faucet funding, registration, on-chain proof, raw card byte
  comparison, and a clean reproduction from a fresh copy. Evidence is in
  `evidence/`, with the command, date, exit status, and raw output for each
  check. Where an output block below is a summary rather than a copy, it
  says so.
- Mainnet numbers come from live read-only parameter queries on 2026-12-11,
  in evidence 08. Query them again before you transact, because governance
  can change them.

## How providing a service works

Registration creates an on-chain record. Each supplier runs their own copy
of the backend behind their own RelayMiner and publishes the RelayMiner
endpoint, an https hostname, in their stake. Suppliers do not point at the
author's endpoint, and there is no author endpoint to point at.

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

Three facts shape everything below:

1. The service ID is permanent. Once registered it cannot be renamed or
   deleted. The name, price, and metadata card can be updated by the owner,
   for gas only.
2. Price is per relay, not per byte or per second. It is set in compute
   units and converted to tokens by live network parameters, so the same
   price costs different token amounts on Beta and Mainnet. Part 3 does
   the arithmetic.
3. The metadata card is how suppliers and gateways learn to serve your
   service. It names the API contract, the probe endpoints, and the
   resource floor. A card that disagrees with the backend fails audits and
   loses relays.

## Choose your identity first

Pick a suffix that is yours, then set these variables in your shell and
keep the same shell, or set them again, for every part:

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

Service ID rules: 1 to 42 characters, letters, digits, hyphens, and
underscores. Lowercase kebab-case named for the capability reads best. The
API name is a separate claim: no other service card on the same network may
claim the same `apis[]` name, or the Service Audit fails it. Deriving the
API name from your service ID, as above, keeps both unique together. Part 3
checks both before you fund anything.

## Prerequisites

- Git, Bash, tar, and curl.
- Python 3.10 or newer. The backend and tools use only the standard
  library.
- `sha256sum` on Linux, or `shasum` on macOS.
- Network access to GitHub, the Pocket Beta endpoints, and the Beta
  faucet.
- A second terminal, or comfort running the backend in the background, for
  Part 1.

Clone the tutorial and work inside it:

```bash
git clone https://github.com/Jayanng/pocket-provider-tutorial.git
cd pocket-provider-tutorial
```

## Part 1: Run the backend

The backend is `examples/backend.py`, one Python file with no dependencies.
It binds to localhost by default, refuses bodies over 1,000,000 bytes before
reading them, validates Content-Length, returns a JSON object for every
method and every error, and proves its fingerprint path in its health
probe. Start it with your service ID. In a second terminal:

```bash
SERVICE_ID="$SERVICE_ID" python3 examples/backend.py
```

Expected output:

```text
text-fingerprint backend 0.2.0 for text-fingerprint-your-unique-suffix
backend listening on 127.0.0.1:8080
```

Your ID appears in the first line. If port 8080 is taken, the backend exits
with an address-in-use error instead of silently serving somewhere else.
Pick another port and use it in the curl commands: `PORT=18080` is what the
evidence capture used, for exactly that reason. To run it in the background
of one terminal instead, append `&`, and stop it later with `kill %1`.

Now, in your first terminal, check the identity probe. It must pin your
exact service ID, so a different server answering on the port cannot pass:

```bash
curl -s http://127.0.0.1:8080/v1/version
```

```json
{"service": "text-fingerprint-your-unique-suffix", "version": "0.2.0"}
```

Health is readiness plus a functional self-test. It only reports ok when
the fingerprint path produces the known answer:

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

Bad input gets a JSON error and HTTP 400, never an HTML error page.
Gateways grade non-JSON bodies as proxy errors, so this matters in
production, not just in tests:

```bash
curl -s -w '\nHTTP %{http_code}\n' -X POST http://127.0.0.1:8080/v1/fingerprint \
  -H 'Content-Type: application/json' -d '{"text": 42}'
```

```json
{"error": "expected JSON with a text string"}
HTTP 400
```

Run the automated tests. They cover identity, health, exact fingerprint
fields, malformed JSON, lone surrogates, deeply nested JSON, content type,
oversize and invalid Content-Length refusal, duplicate headers, every
method returning JSON, and the optional rate limit:

```bash
python3 -m unittest discover -s tests -v
```

Expected result: 14 tests, OK. Evidence 02 records the run, the probes
above, and a declared oversize body refused with HTTP 413 before the body
is read.

Production notes, for when this backend serves real relays in Part 8: keep
it on localhost or a private network behind the RelayMiner. If you expose
it through your own reverse proxy, terminate TLS at the proxy, forward only
the documented paths, and set body and rate limits there as well as in the
backend (`MAX_BODY_BYTES`, `RATE_LIMIT_PER_MINUTE`,
`MAX_CONCURRENT_REQUESTS`, `SOCKET_TIMEOUT_SECONDS`). Access logs are JSON
on stderr with method, path, status, and duration, never request bodies.
Inputs arrive in the JSON body, because gateways drop caller headers. There
is no caller authentication, by design: relays are already signed.

## Part 2: Install pocketd

`pocketd` is the Pocket command line tool. This tutorial was executed with
v0.1.37. Pick the archive for your platform first. Run `uname -s` and
`uname -m` if you are unsure: `x86_64` means amd64, `arm64` or `aarch64`
means arm64.

| Platform | Archive | SHA-256 |
| --- | --- | --- |
| Linux amd64 | `pocket_linux_amd64.tar.gz` | `e0c5d10bbfcc8cff23736a1b02b7e4066e4681f2b1d1a9596345fd8cedaa21be` |
| Linux arm64 | `pocket_linux_arm64.tar.gz` | `a8e044b554567627871e40573446d37eeeede3786754e76f03e7d6f4f4340121` |
| macOS amd64 | `pocket_darwin_amd64.tar.gz` | `6f1dd7d5ade11f0f73742fcb7fb61ddf04fd38b1d294fe20bc265357a43bfa1b` |
| macOS arm64 | `pocket_darwin_arm64.tar.gz` | `b945d77e92d614fb2c61b053a570ae4742b8b4b344f17889a5ac0f9b0b54200c` |

These checksums are the release checksum file for v0.1.37, fetched
2026-12-11 and recorded in evidence 01. Download your archive and the
checksum file, verify before extracting, then install:

```bash
ARCHIVE="pocket_linux_amd64.tar.gz"   # set yours from the table
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/$ARCHIVE"
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum"
grep "$ARCHIVE" release_checksum | sha256sum -c -
# macOS: grep "$ARCHIVE" release_checksum | shasum -a 256 -c -
tar -xzf "$ARCHIVE"
./pocketd version
```

Expected: the checksum line ends in `OK`, and the version prints `0.1.37`.
Do not extract or run an archive whose checksum fails. Put the binary
somewhere on your PATH, for example:

```bash
mkdir -p "$HOME/.local/bin"
install -m 0755 pocketd "$HOME/.local/bin/pocketd"
pocketd version
```

If `~/.local/bin` is not on your PATH, add it, or set `POCKETD_BIN` to the
full path for the scripts in this repo.

## Part 3: Read the live parameters, check your ID, set your price

Query the parameters instead of trusting any number in a tutorial,
including this one. The registration fee is a governance parameter:

```bash
pocketd query service params --network=beta -o json
pocketd query shared params --network=beta -o json
pocketd query supplier params --network=beta -o json
pocketd query application params --network=beta -o json
```

Summary of the live Beta values on 2026-12-11, raw output in evidence 03:

```text
add_service_fee                  1000000000 upokt  (1,000 POKT)
compute_units_to_tokens_multiplier        40000
compute_unit_cost_granularity           1000000
num_blocks_per_session                       20
supplier min_stake             59500000000 upokt  (59,500 POKT)
application min_stake           1000000000 upokt  (1,000 POKT)
```

One POKT is 1,000,000 upokt. On Beta the fee is paid in free test POKT from
the faucet, so the walkthrough costs nothing. Note that the registration
guide says Beta sets a lower fee than Mainnet. On 2026-12-11 the live query
showed both networks at 1,000 POKT. Trust the query, dated, over the prose.

Check that your service ID is free. A free ID returns NotFound:

```bash
pocketd query service show-service "$SERVICE_ID" --network=beta -o json
```

Expected for your unique ID, exit status 1:

```text
Error: rpc error: code = NotFound desc = service not found: text-fingerprint-your-unique-suffix: key not found
```

If you query the author's `text-fingerprint-v1` instead, you get the live
record, because that ID is registered. That is the taken-ID case: pick a
different suffix and check again. Also browse
https://explorer.pocket.network/services for collisions before you commit
to an ID. It is permanent.

Check your API name the same way. This reads every service card on the
network and reports who claims the name:

```bash
python3 examples/check-api-name.py "$API_NAME" --network beta
```

Expected: `ok: <your api name> is free to claim on beta`. If another
service claims it, choose a different API name now. The Service Audit
fails duplicate API names, and finding that out after registration costs
an update transaction.

### Pricing, with the real distribution

Cost per relay in upokt equals compute units times
`compute_units_to_tokens_multiplier`, divided by
`compute_unit_cost_granularity`. Applications pay it from stake, suppliers
earn it through settlement. Live values on 2026-12-11, evidence 03, 08,
and 12:

| Compute units | Beta cost per relay | Mainnet cost per relay |
| --- | --- | --- |
| 500 | 20 upokt (0.00002 POKT) | 100 upokt (0.0001 POKT) |
| 1,000 | 40 upokt | 200 upokt |
| 5,000 | 200 upokt | 1,000 upokt |
| 50,000 | 2,000 upokt | 10,000 upokt |

The same 500 compute units cost five times more in token terms on Mainnet
than on Beta, because the Mainnet multiplier is 200,000 and the Beta
multiplier is 40,000. Price for the network you will actually serve.

Where does 500 sit among registered services? Measured 2026-12-11 across
every service on each network, evidence 03: on Beta, 144 services, median
50,000 compute units, 10th percentile 500, 27 services at or below 500. On
Mainnet, 282 services, median 5,000, 10th percentile 889, 18 services at
or below 500, none exactly at 500. So 500 is deliberately at the low end,
not typical. It fits this backend because the work is cheap deterministic
compute, a typical request is under 10 KB, the answer is under 200 bytes,
and callers can verify it. The honest trade-off: at 0.0001 POKT per relay
on Mainnet before settlement distribution, the price may be too low to
attract independent suppliers unless volume is high or you supply the
service yourself. Too high attracts no applications, too low attracts no
suppliers. If you raise the price, say why in the card. The audit warns
above the 95th percentile, 100,000 compute units on both networks when
measured. Price changes take effect at the next session boundary, for
everyone at once.

## Part 4: Generate and validate the metadata card

The card is the contract suppliers and gateways read. This repo carries
three card files, and the difference matters:

- `examples/card.json` is the author's registered Beta card, byte for byte
  what is stored on chain for `text-fingerprint-v1`. Evidence 07 proves
  the byte equality with a raw download, `cmp`, and SHA-256.
- `examples/card.template.json` is the improved template for your service.
  It adds an identity probe, a functional probe, a machine-readable spec
  link, and operator docs, which the registered card predates.
- `build/card.json` is your generated card. It is git-ignored. Publishing
  a changed card for an existing service takes an owner update
  transaction, gas only, covered in Part 8.

Generate your card. The docs, spec, and operator-docs URLs must be your
own published https URLs. `examples/openapi.json` in this repo is the
machine-readable spec to publish at your spec URL, ideally at a
version-addressed address that will never be overwritten. Add a `sha256`
for the spec only once that URL is frozen.

```bash
python3 examples/make-card.py \
  --service-id "$SERVICE_ID" \
  --api-name "$API_NAME" \
  --docs-url "https://example.org/text-fingerprint/docs" \
  --spec-url "https://example.org/text-fingerprint/openapi/v1/openapi.json" \
  --operator-docs-url "https://example.org/text-fingerprint/operators" \
  --output "$CARD_FILE"
```

Replace the `example.org` URLs with yours. The generator refuses
non-https URLs, a malformed service ID, and a non-kebab-case API name, and
it warns at 4 KiB or more, because the Service Audit fails cards of 4 KiB
or larger. The chain hard limit is 256 KiB, but auditability is the real
bar. Never inline the full API specification in the card.

What the generated card claims, measurably: implementation
`text-fingerprint >= 0.2.0`, minimum 1 GB RAM and 1 GB disk for a Python
standard-library process with no stored state, typical request under
10 KB, maximum body 1,000,000 bytes, typical response under 200 bytes,
answers in milliseconds for typical text, and three probes in order.
Identity: `GET /v1/version` must return your exact service ID. Readiness:
`GET /v1/health` must return status ok, which the backend only does after
its fingerprint self-test passes. Functional: `POST /v1/fingerprint` with
the probe text must return the known SHA-256. If your deployment cannot
meet a claim, change the card before registering, not after.

Validate the card:

```bash
pocketd tx service validate-card "$CARD_FILE"
```

Expected, with your byte count:

```text
✅ valid service card: pocket-service-card/v1, 3639 bytes (onchain max 262144)
```

Standalone validation catches card errors early, before they cost gas.
`add-service` repeats schema validation when you register, unless you pass
`--skip-card-validation`. Do not pass that flag. The chain stores the card
byte for byte and does not parse it, so a malformed card that slips
through stays malformed until an update transaction replaces it. See
https://docs.pocket.network/services/register/ for the full card field
reference.

## Part 5: Create a Beta account and fund it free

Use a dedicated pocketd home and a key name you will recognize, so this
tutorial never touches keys you use for anything else. On Beta the test
keyring backend is acceptable because the funds are free test POKT. It is
unencrypted on disk, and Part 8 refuses it on Mainnet.

```bash
pocketd keys add "$KEY" --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME"
```

The command prints a 24-word mnemonic once. Write it down offline. Do not
paste it into a repo, a log, a screenshot, or evidence. This repo's
evidence records the command form and the public address only, never the
mnemonic. Losing the mnemonic and the keyring means losing control of the
service record.

Get your address:

```bash
ADDRESS="$(pocketd keys show "$KEY" -a \
  --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME")"
echo "$ADDRESS"
```

Fund it from the Beta web faucet at https://faucet.beta.pocket.network.
Paste your address there. Use the web faucet, not the `pocketd faucet fund`
command: the Pocket team has confirmed the CLI faucet path is intentionally
unsupported, and the web faucet is the working route. The author's grant
was 100,000 test POKT, committed at Beta height 896438, evidence 05. Your
grant may differ. What matters is holding more than the registration fee
plus gas.

Poll the balance until the grant lands, then read it plainly:

```bash
until pocketd query bank balances "$ADDRESS" --network=beta -o json \
    | grep -q '"denom": "upokt"'; do
  echo "waiting for the faucet grant"
  sleep 10
done
pocketd query bank balances "$ADDRESS" --network=beta -o json
```

You need at least the fee plus a gas buffer. The registration script
requires the fee plus 1 POKT and refuses before broadcasting if the
balance is short.

## Part 6: Register on Beta

The scripted path checks everything first: your ID format, the card
identity probe matching your ID, card validation, the signer address, that
the ID is free or that you own it and asked for an update, and the balance
against the live fee. Then it broadcasts and polls until the transaction
commits.

```bash
SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" KEY="$KEY" \
KEYRING_BACKEND="$KEYRING_BACKEND" POCKETD_HOME="$POCKETD_HOME" \
CARD_FILE="$CARD_FILE" ./examples/register.sh beta
```

If the ID is taken, the script refuses and broadcasts nothing. That is
what happens with the author's ID, by design. Choose a unique suffix and
run Part 3 again.

The manual equivalent, so you can see exactly what the script signs. The
fee flags follow the service registration guide pattern,
`--gas auto --gas-prices 1upokt --gas-adjustment 1.5`:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$KEY" --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME" \
  --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Two honest notes on fees and flags. First, the Accounts docs describe a
fixed-fee pattern, `--gas=auto --fees=1upokt`, because the network minimum
gas price is very low. The author's Beta registration used that pattern
and committed, gas wanted 154294, gas used 152487. The registration guide
warns that a card of a few kilobytes makes the transaction large and
recommends the gas-price pattern instead. At the author's gas wanted, the
guide pattern prices the same transaction near 0.23 POKT. Both patterns
are real. This tutorial uses the guide pattern, funds a buffer above the
fee, and never combines `--fees` with `--gas-prices`. Second, the author's
broadcast in the sandbox carried a `--node` flag pointing at a local RPC
forwarder. A normal machine omits it, as above, and `--network=beta`
selects the public Beta endpoints. Evidence 06 records both differences.

Before broadcasting anything that matters, review the unsigned
transaction. The script's dry run validates, checks, and writes it without
broadcasting:

```bash
DRY_RUN=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" KEY="$KEY" \
KEYRING_BACKEND="$KEYRING_BACKEND" POCKETD_HOME="$POCKETD_HOME" \
CARD_FILE="$CARD_FILE" ./examples/register.sh beta
```

After broadcasting, poll the transaction while commitment is pending. A
broadcast response is not a committed result:

```bash
TXHASH="paste the txhash from the broadcast output"
until pocketd query tx "$TXHASH" --network=beta -o json; do
  echo "waiting for commitment"
  sleep 5
done
```

Committed means code 0 at a real height. If the code is not 0, read the
`raw_log` in the output before retrying. Do not broadcast again blindly:
if the ID now exists and you own it, a second `add-service` is an update,
not a fresh registration.

## Part 7: Prove it is live

Query the record back and check every field, not just that something
answered:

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

`--raw` prints the exact stored bytes. Without it, pocketd decodes and
re-indents the JSON, which proves the content but not the bytes. `cmp`
silent plus equal SHA-256 hashes is the proof. For the author's service
both hashes are
`9a2bec2b0ad33ae43b6f11abf6c7c242e619daa589aba4dff289bb4980587ee3`,
evidence 07.

Or run the whole proof as one command. It starts the backend on a free
port, polls readiness, asserts the identity probe pins your ID, asserts
health and exact fingerprint fields, cross-checks the hash independently,
refuses bad input, then asserts the on-chain record and raw card bytes. A
missing pocketd is a failure, never a skipped pass:

```bash
SERVICE_ID="$SERVICE_ID" EXPECTED_OWNER="$ADDRESS" \
CARD_FILE="$CARD_FILE" ./examples/verify.sh
```

Expected final line:

```text
PASS: backend, identity, health, fingerprint, and on-chain record verified
```

With no variables set, `./examples/verify.sh` verifies the author's Beta
service, which is the fastest way to confirm this tutorial's claims before
you spend any effort. Evidence 09 records that run, and evidence 11
records the same verification from a fresh copy of the repo.

Serving it, on Beta or Mainnet, is Part 8.

## Part 8: Deploy on Mainnet

Do the full Beta run first, including serving relays on Beta by following
this same deployment path with `--network=beta` and free test POKT, before
you put real money behind any of it. The reference for this part is the
deployment guide at https://docs.pocket.network/services/deploy/. Read it
alongside this summary, because RelayMiner configuration has more fields
than a tutorial should freeze in prose.

### What Mainnet deployment really costs

Live Mainnet parameters on 2026-12-11, evidence 08. Query them again
before transacting:

| Item | Amount | Kind |
| --- | --- | --- |
| Service registration, `add_service_fee` | 1,000 POKT plus gas | Spent, once |
| Supplier stake, `min_stake` | 59,500 POKT | Locked as stake, not a fee |
| Application stake for your own relay tests | 1,000 POKT | Locked as stake, not a fee |
| Operator working balance | A few POKT | Claim and proof transaction fees |
| Infrastructure | Your hosting bill | Backend, RelayMiner, Redis, proxy, TLS hostname |

A serving service also needs a staked supplier, which is the large number.
If another supplier stakes on your service, they carry that stake and run
their own backend and RelayMiner. If you are the first supplier, you carry
it. Budget a day for the deployment itself, plus a session or two waiting
for the network to pick the supplier up. A session is 20 blocks, about 20
minutes on Mainnet.

### Acquire and transfer Mainnet POKT

Buy POKT on an exchange that lists it and supports withdrawals to a
`pokt1...` Pocket address, or receive it from a wallet you control.
Confirm the withdrawal network is Pocket Mainnet and the denomination is
POKT before sending. Send a small test amount first, confirm it arrives
with `pocketd query bank balances`, then send the rest. Keep the
registration fee, the supplier stake, and the operator balance in the
accounts that will spend them: the service owner, the stake owner, and
the operator are separate roles below, and mixing them up mid-deployment
is how funds end up in the wrong place.

### Register on Mainnet, safely

The service ID is permanent on Mainnet too. It cannot be renamed or
deleted. Check the ID and the API name on Mainnet first, exactly as in
Part 3 with `--network main` and `--network=main`. On 2026-12-11 the
author's ID and API name were both unclaimed on Mainnet, evidence 08.
That can change, and your chosen names need their own check.

Key safety is not optional with real money. Use the `os` keyring backend,
backed by your operating system credential store, or the `file` backend,
encrypted with a password. The `test` backend is unencrypted on disk and
the `memory` backend vanishes with the process. The registration script
refuses both on Mainnet, defaults to `os`, and never passes `--yes`, so
pocketd shows its own confirmation with the fee before signing. Create the
Mainnet key in its own home and back the mnemonic up offline:

```bash
pocketd keys add provider-main --keyring-backend os --home "$HOME/.pocket-provider-main"
```

On headless Linux the `os` backend may be unavailable because there is no
desktop credential store. Two working options: use `--keyring-backend
file` and enter the password when prompted, or set up the `pass` backend
with GPG as the Accounts docs describe, then unlock it before running
pocketd. Never fall back to `test` to make the error go away.

Hold the fee plus a buffer. The script requires the live fee plus 1 POKT.
Hold at least 1,002 POKT in the owner account so the guide gas pattern,
price movements in the fee parameter, and a follow-up update transaction
never strand you mid-deployment.

Review before you sign. Generate the unsigned transaction and read it:

```bash
DRY_RUN=1 CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY=provider-main KEYRING_BACKEND=os \
POCKETD_HOME="$HOME/.pocket-provider-main" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

Then register. The script requires `CONFIRM_MAINNET=1` and a typed
confirmation naming your service ID, then pocketd asks again with the fee:

```bash
CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY=provider-main KEYRING_BACKEND=os \
POCKETD_HOME="$HOME/.pocket-provider-main" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

The manual equivalent uses the guide gas pattern and no `--yes`:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from provider-main --keyring-backend os --home "$HOME/.pocket-provider-main" \
  --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll `pocketd query tx` until it commits with code 0, as in Part 6, then
prove the record and raw card bytes as in Part 7 with `--network=main`.

### Run the backend for production

Each supplier runs their own backend. For your own deployment, run it on
the same host or private network as your RelayMiner, bound to localhost,
with your service ID in its environment and limits set:

```bash
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT=8080 \
MAX_BODY_BYTES=1000000 MAX_CONCURRENT_REQUESTS=64 \
RATE_LIMIT_PER_MINUTE=600 SOCKET_TIMEOUT_SECONDS=10 \
python3 examples/backend.py
```

Run it under your process supervisor so it restarts on failure. The
RelayMiner forwards whatever request arrives and signs whatever bytes the
backend returns, status and body included. That is why every response,
including errors, is a JSON object, why inputs arrive in the body, and why
responses must not be gzipped. Answer well inside the relay timeout: this
backend answers in milliseconds, and a relay that finishes after the
session plus its grace period is not paid. Keep the JSON access log, and
alert on 5xx responses and on health probe failures.

### Configure HA RelayMiner

Use HA RelayMiner, the recommended RelayMiner for new services. The
single-process RelayMiner built into pocketd is legacy and struggles with
REST. HA RelayMiner is one binary run as two processes, relayer and miner,
plus Redis. The relayer verifies signed relays, forwards them to your
backend, signs the response, and queues the relay in Redis. The miner
builds claims from the queue and submits claim then proof in their
on-chain windows. Redis holds relays until they are claimed and proved, so
it needs a persistent volume and must never evict:
`maxmemory-policy noeviction`, Redis 8.10 or newer.

Configuration points that decide whether relays flow, from the deployment
guide. Follow the guide for the complete files:

- Relayer and miner use the same Redis, the same operator key, and Pocket
  node RPC and gRPC endpoints. Public Sauron endpoints are fine for a
  first deployment. For production, point the miner at a full node you
  control, because it submits the claims and proofs that determine
  payment.
- Miner `chain_id` is `pocket` and `block_time_seconds` is 60 on Mainnet.
  On Beta they are `pocket-lego-testnet` and 30.
- The relayer services map is keyed by your service ID. Set
  `default_backend: rest`, and name the backend key `rest` so it matches
  the card rpc type `REST` exactly. Routing is by exact transport match
  with no fallback.
- The backend URL points at your own backend. The client path is appended
  to it, so mount the backend at the root.
- Turn on the active health check against `/v1/health` with the expected
  body content, so a dead backend stops receiving relays.
- Set the timeout profile and maximum body size to match the card: a
  30 second relay timeout and a 1,000,000 byte body ceiling fit this
  service.
- The operator key file, if you use one, is mode 0600 and never
  committed. Prefer pointing the key configuration at the keyring
  directly. Every relay is signed with the operator key and the operator
  address on an existing stake cannot be replaced, so back the key up
  before staking.

Validate before starting, then start Redis, miner, and relayer in that
order:

```bash
pocket-relay-miner miner validate --config miner.yaml
pocket-relay-miner relayer validate --config relayer.yaml --check-stake
```

The relayer ready endpoint answers 503 until the miner is running, then
200. Confirm the per-service backend health state before staking.

### Publish the endpoint and stake the supplier

The relayer speaks plain HTTP. Terminate TLS at a reverse proxy, Caddy,
nginx, or a cloud load balancer, on a public https hostname with a
publicly trusted certificate, and forward to the relayer listen address.
That https hostname is the endpoint you stake. Plain HTTP and raw IP
endpoints can be refused by gateways and fail the Service Audit. Do not
add authentication at the proxy: every relay request is already signed.

Staking uses two accounts. The owner holds the stake. The operator signs
relays and needs a small working balance for claim and proof fees.
Non-custodial staking, owner separate from operator, is the production
shape. Before staking, send any transaction from the operator account, for
example a tiny self-transfer, so its public key is recorded on chain.
Gateways reject responses from an operator whose key they cannot look up.
Confirm the account record carries `public_key`:

```bash
pocketd query auth account "$OPERATOR_ADDRESS" --network=main -o json
```

Write the stake config with the live minimum stake, your service, and the
public endpoint. The `rpc_type` must match the card:

```yaml
owner_address: pokt1yourstakeowner
operator_address: pokt1youroperator
stake_amount: 59500000000upokt
default_rev_share_percent:
  pokt1yourstakeowner: 100
services:
  - service_id: text-fingerprint-your-unique-suffix
    endpoints:
      - publicly_exposed_url: https://relay.example.org
        rpc_type: REST
```

Replace every placeholder, and re-read the live `min_stake` before
staking. Then stake and verify:

```bash
pocketd tx supplier stake-supplier --config ./supplier_stake_config.yaml \
  --from "$OPERATOR_KEY" --keyring-backend os \
  --home "$HOME/.pocket-provider-main" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query supplier show-supplier "$OPERATOR_ADDRESS" --network=main -o json
```

The stake config lists every service the supplier serves. To add a service
later, stake again with the full list and add the service to the relayer
config at the same time. The new configuration becomes active at the
start of the next session.

### Stake an application and test real relays

Relays are paid by application stake, so end-to-end testing needs an
application staked for your service. On Beta this is free. On Mainnet the
minimum is 1,000 POKT locked as stake, queried live in evidence 08. The
app config carries the stake amount and exactly one service ID:

```yaml
stake_amount: 1000000000upokt
service_ids:
  - text-fingerprint-your-unique-suffix
```

```bash
pocketd tx application stake-application --config ./app_stake_config.yaml \
  --from "$APP_KEY" --keyring-backend os \
  --home "$HOME/.pocket-provider-main" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Wait for the next session, then send relays with `pocket-ap`, the
command-line relay client. It signs with the application key directly. No
gateway and no delegation are needed, because an application is always a
member of its own signing ring. Keep the application private key in the
environment only, never in a file in this repo:

```bash
go install github.com/pokt-network/pocket-ap/cmd/pocket-ap@latest
# or: brew install pokt-network/tap/pocket-ap
```

Configure `pocket-ap` for your network, service ID, and `rest` rpc type.
On Mainnet the network value is `main`. The application key comes from the
environment, so the config carries no secret:

```yaml
# pocket-ap.yaml
network: main
listeners:
  - addr: 127.0.0.1:8550
    service_id: text-fingerprint-your-unique-suffix
    rpc_type: rest
apps: []
```

Then call the fingerprint endpoint through the protocol:

```bash
POCKET_APP_PRIVATE_KEY="$APP_KEY_HEX" pocket-ap call \
  --config ./pocket-ap.yaml \
  --service "$SERVICE_ID" --rpc-type rest \
  -X POST --path /v1/fingerprint \
  -d '{"text": "Pocket Network"}' -v
```

The answer must carry the same SHA-256 as Part 1. The `--compare` flag
sends the same request straight to the backend and diffs the answers,
which is exactly the check this service is built for: the relayed hash
must equal the direct hash and the independent `sha256sum`.

Confirm the accounting on chain and keep going until a claim settles:

```bash
pocketd query proof list-claims \
  --supplier-operator-address "$OPERATOR_ADDRESS" --network=main -o json
```

A settled claim is the only on-chain proof that a relay went through the
protocol, reached the backend, and was paid. The Service Audit requires
one on the network you submit for.

### Gateway operators, Service Audit, and listing

Gateway operators configure services manually today. Publish a SAGE
snippet in your operator docs so an operator can copy it: your service ID,
type passthrough, `rpc_types: ["rest"]`, relay timeout 30s, and active
health checks mirroring the card probes. Do not add a sync check or sync
allowance. This is not a blockchain service.

Run the Service Audit against Mainnet before asking for any listing. It
checks registration, a valid card under 4 KiB, API name uniqueness, the
supplier stake, an https hostname endpoint whose rpc type matches the
card, publicly trusted TLS, at least one settled claim, content quality
including the identity and functional probes and a machine-readable spec,
and price against the 95th percentile. The audit is available as JSON:

```text
https://mcp.pocketmcp.network/api/audit?network=main&ids=<your-service-id>&operator=<pokt1your-operator>
```

Registering and supplying a service needs nobody's permission. Listing on
the Agentic Portal is separate and curated. A listed service needs to be
new, lawful, pass the audit, and keep receiving requests. See
https://docs.pocket.network/agent-services/list-your-service/.

### Manage the service: update, transfer, allowlist

All three commands are owner-signed and cost gas only. The fee flags below
follow the same guide pattern. Re-read the live compute units before any
update, because `add-service` replaces the name and price with what you
pass. A stale price silently reprices the service.

Update name, price, or card. Omitting `--card-file` preserves the stored
card. There is no way to clear a card back to empty; publishing a minimal
schema-only card is the closest equivalent. A price change takes effect
at the next session boundary, and sessions in flight keep the old price:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from provider-main --keyring-backend os --home "$HOME/.pocket-provider-main" \
  --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Transfer ownership. The new owner immediately gains sole right to update
the service and receives the owner's share of settlements from that
point. This is not reversible by the old owner:

```bash
pocketd tx service transfer-service "$SERVICE_ID" pokt1newowneraddress \
  --from provider-main --keyring-backend os --home "$HOME/.pocket-provider-main" \
  --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Restrict who may supply the service. The service is permissioned while
the allowlist is non-empty. New stakes by unlisted suppliers are rejected
at once. Already-staked unlisted suppliers are deactivated at a session
boundary, never mid-session. At most 100 entries per update:

```bash
pocketd tx service update-supplier-allowlist "$SERVICE_ID" \
  --add pokt1supplierone,pokt1suppliertwo \
  --from provider-main --keyring-backend os --home "$HOME/.pocket-provider-main" \
  --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query service supplier-allowlist "$SERVICE_ID" --network=main -o json
```

Use `--remove` with the same shape to take suppliers off the list. An
empty allowlist means any supplier may serve the service, which is the
right default for a public service.

## Evidence

Every check below records its command, date, exit status, and raw output.
Summaries are labelled as summaries. Historical Beta steps that cannot be
re-run, the faucet grant and the registration broadcast, are labelled
historical, and their results are re-queried live in later evidence.

- `evidence/01-install-and-checksum.txt`: release checksums for every
  platform, archive verification, binary version.
- `evidence/02-backend-test.txt`: identity, health, fingerprint, bad
  input, oversize refusal, independent hash, backend test suite.
- `evidence/03-beta-params-and-id-check.txt`: live Beta parameters, the
  author's ID now taken, the historical pre-registration NotFound, API
  name claim check, compute-unit distribution.
- `evidence/04-card-validation.txt`: reader card generation, validation of
  the registered and generated cards, card sizes.
- `evidence/05-faucet-and-balance.txt`: key creation handling without
  exposing the mnemonic, faucet grant, balance arithmetic.
- `evidence/06-registration-broadcast.txt`: the historical broadcast
  command, with the sandbox node flag and fixed-fee pattern explained.
- `evidence/07-service-live.txt`: registration transaction re-queried,
  on-chain record, raw card download with `cmp` and SHA-256 proof.
- `evidence/08-mainnet-params.txt`: live Mainnet parameters, read only.
- `evidence/09-verify-script-run.txt`: `verify.sh` against the live Beta
  service.
- `evidence/10-script-guard-tests.txt`: Mainnet keyring refusal,
  confirmation gate, taken-ID refusal, dry run, and verify failure tests,
  run against a fake pocketd so nothing broadcasts.
- `evidence/11-clean-reproduction.txt`: backend tests, script tests, and
  live verification from a fresh copy of the repo.
- `evidence/12-pricing.txt`: cost-per-relay arithmetic from the live
  shared parameters.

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

## License

MIT. See `LICENSE`.
