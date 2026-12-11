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
  `evidence/`. Captured command blocks record the command, date, working
  directory, environment, exit status, and raw output. Historical
  summaries label the fields that were not captured instead of inventing
  them. Where an output block below is a summary rather than a copy, it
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
underscores, starting with a letter or digit. Lowercase kebab-case named
for the capability reads best. Service name rules: 1 to 169 characters,
letters, digits, hyphens, underscores, and spaces, never starting with a
hyphen, so a name can never be mistaken for a flag. Compute units: an
integer from 1 to 1,048,576, no leading zeros. The registration script
enforces all three before it calls pocketd. The
API name rules: lowercase kebab-case, at most 64 characters, and no
tutorial placeholder token. It is a separate claim: no other service card
on the same network may claim the same `apis[]` name, or the Service Audit
fails it. Deriving the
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
reading them, validates Content-Length, and proves its fingerprint path in
its health probe. Every HTTP response it sends is a JSON object, including
parse-level errors for malformed request lines and invalid HTTP versions.
HEAD responses carry headers only, as HTTP requires. Any error closes the
connection, so unread body bytes can never desynchronise keepalive. Start it with your service ID. In a second terminal:

```bash
SERVICE_ID="$SERVICE_ID" python3 examples/backend.py
```

Expected output:

```text
text-fingerprint-your-unique-suffix backend listening on 127.0.0.1:8080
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
fields, malformed JSON, duplicate JSON keys at any level, NaN and Infinity constants, lone surrogates, deeply nested JSON, content type,
oversize and invalid Content-Length refusal, duplicate Content-Length and
Content-Type refusal, malformed request lines and invalid HTTP versions
returning one well-formed JSON error, early errors closing the connection
so pipelined bytes cannot desynchronise it, GET bodies refused, every
method returning JSON, bounded connection acceptance, rate-limit identity
expiry, probe exemption from the rate limit, startup that never
reverse-resolves the bind host so macOS readiness cannot stall on DNS,
connection-limit rejection that stays bounded against a client that keeps
sending, an overall request deadline that ends slow-trickle clients, access
logging for malformed request lines, unknown methods, connection-limit
refusals, and exactly one 408 record for a deadline miss in the request
line, header, or body phase, and clean configuration errors for invalid limits:

```bash
python3 -m unittest discover -s tests -v
```

Expected result: 37 tests, OK. Evidence 02 records the run, the probes
above, and a declared oversize body refused with HTTP 413 before the body
is read.

Production notes, for when this backend serves real relays in Part 8: keep
it on localhost or a private network behind the RelayMiner. If you expose
it through your own reverse proxy, terminate TLS at the proxy and forward
only the documented paths. Set body limits in the backend
(`MAX_BODY_BYTES`, `MAX_CONCURRENT_REQUESTS`, `MAX_CONNECTIONS`,
`SOCKET_TIMEOUT_SECONDS`, and `REQUEST_DEADLINE_SECONDS`, the overall
deadline for one request from request line through body, 30 seconds by
default, so a slow-trickle client cannot hold a slot indefinitely). Think before enabling
`RATE_LIMIT_PER_MINUTE`: behind the RelayMiner every relay arrives from
one client address, so a per-IP limit caps the whole service. The
identity and health probes are exempt so readiness never fails because of
it, but relay traffic is not. Limit at the reverse proxy or RelayMiner,
where client identity still exists. Access logs are JSON
on stderr with method, path, status, and duration for every answered
request, including malformed request lines, unsupported methods, parse
errors, and connection-limit 503 responses, which carry an event field.
A request that misses its overall deadline after sending some bytes is
logged with status 408 and no response. The log never records request
bodies.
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

Expected output, with your archive name:

```text
pocket_linux_amd64.tar.gz: OK
```

Then `./pocketd version` prints `0.1.37`.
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

Stay in the repo root, in the shell where you set the identity variables.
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

Expected for your unique ID, on stderr, exit status 1, verified live
against Beta on 2026-12-11:

```text
rpc error: code = NotFound desc = service ID not found: "text-fingerprint-your-unique-suffix"
```

That exact shape, naming your ID, is the only result the registration
script counts as free. A NotFound for a different ID or account, or any
other error, aborts the script before anything is broadcast.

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

Expected output, with the live counts on the day you run it:

```text
checked 144 services on beta (15 without a card); text-fingerprint-your-unique-suffix-api claimed by: nobody
ok: text-fingerprint-your-unique-suffix-api is free to claim on beta
```

The counts move as the registry grows. The shape is the check: every
service counted, nobody claiming your name, then the ok line. The checker pages through
the full registry, however large, and fails closed with exit status 2 on
any malformed service record or undecodable card, so it never reports a
name free without proving it across every service. If another
service claims it, choose a different API name now. The Service Audit
fails duplicate API names, and finding that out after registration costs
an update transaction.

### Pricing, with the real distribution

Cost per relay in upokt equals compute units times
`compute_units_to_tokens_multiplier`, divided by
`compute_unit_cost_granularity`. That quotient can be fractional for
some compute-unit values. A fractional upokt is an arithmetic
equivalent for planning, not a payable coin amount: relays are
aggregated into a claim before settlement, and integer rounding at
claim level decides the whole upokt actually minted and split, so a
per-relay fraction is never guaranteed relay by relay. Applications
pay it from stake, suppliers earn it through settlement. Live values on 2026-12-11, evidence 03, 08,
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
suppliers. If you raise the price, say why in the card.

Settlement does not mint the whole burned relay cost, and it does not
pay the whole minted amount to the supplier. The live tokenomics
parameters on 2026-12-11, the same distribution and mint ratio on Beta
and Mainnet, evidence 12, set `mint_ratio` to 0.975 and split each
settled claim under `mint_equals_burn_claim_distribution`: supplier 79
percent, block proposer 14 percent, DAO 4.5 percent, service owner
(source owner) 2.5 percent, application 0. Those percentages apply to
the minted amount, not directly to the burn. At 500 compute units on
Mainnet, a relay costs the application 100 upokt burned. Settlement
mints 97.5 upokt, split about 77.025 upokt to the supplier, 13.65
upokt to the block proposer, about 4.3875 upokt to the DAO, and about
2.4375 upokt to the service owner, before any supplier revenue share
you configure in the stake. Those fractional upokt figures are
arithmetic equivalents before claim aggregation and integer rounding,
not amounts paid per relay. Query them again before you price, because
governance can change them:

```bash
pocketd query tokenomics params --network=main -o json
pocketd query tokenomics params --network=beta -o json
```

The audit warns
above the 95th percentile, 100,000 compute units on both networks when
measured. Price changes take effect at the next session boundary, for
everyone at once.

## Part 4: Generate and validate the metadata card

The card is the contract suppliers and gateways read. This repo carries
three card files, and the difference matters:

- `examples/card.json` is the author's registered Beta card, byte for byte
  what is stored on chain for `text-fingerprint-v1`. Evidence 07 proves
  the byte equality with a raw download, `cmp`, and SHA-256. It predates
  the template improvements: it claims implementation
  `text-fingerprint >= 0.1.0`, carries only the readiness healthcheck, and
  its notes say every response is a JSON object without the HEAD
  exception. It is kept byte identical to the chain on purpose. Your
  generated card is the one to copy, not this file.
- `examples/card.template.json` is the improved template for your service.
  It adds an identity probe, a functional probe, a machine-readable spec
  link, and operator docs, which the registered card predates.
- `build/card.json` is your generated card. It is git-ignored. Publishing
  a changed card for an existing service takes an owner update
  transaction, gas only, covered in Part 8.

Generate your card. The docs, spec, and operator-docs URLs must be your
own published https URLs. `examples/openapi.json` in this repo is the
machine-readable spec to publish at your spec URL, at a
version-addressed address that will never be overwritten. Add a `sha256`
for the spec only once that URL is frozen. Its schema exactness scope is
stated in the file: response object shapes and status codes for the
documented operations are exact, Server, Date, and Connection headers
are declared with their conditions, and request-form leniency is
documented precisely, including
`additionalProperties: false`, the fixed version, and the root endpoint
list, while deployment-specific values are represented in the safe
direction only, the configured service ID by its pattern, the configured
body limit by its allowed range, and parser-level error text as a string
because that text comes from the Python standard library and can vary by
Python version.

Publishing the three pages needs no special infrastructure. Any static
host with a hostname you control works: GitHub Pages, Cloudflare Pages,
Netlify, a Vercel static deployment, or a plain web server or object
storage bucket behind your own domain. Put the human docs at a stable
path such as `https://docs.your-domain.com/text-fingerprint/docs`, the
operator docs at `https://docs.your-domain.com/text-fingerprint/operators`,
and the spec at a version-addressed path such as
`https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json`.
The version lives in the path, that URL is never overwritten, and a
changed spec is published at a new version path, for example
`openapi/v1.0.1/openapi.json`, with the card updated to match. Publish
the three pages first, then generate the card with your real URLs in
place of the ones shown:

```bash
python3 examples/make-card.py \
  --service-id "$SERVICE_ID" \
  --api-name "$API_NAME" \
  --docs-url "https://docs.your-domain.com/text-fingerprint/docs" \
  --spec-url "https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json" \
  --operator-docs-url "https://docs.your-domain.com/text-fingerprint/operators" \
  --output "$CARD_FILE"
```

The generator parses and
validates each URL: https scheme, a real hostname, no whitespace, control
characters, credentials, or quote and JSON syntax characters. It refuses
a bare `https://`, reserved and placeholder hosts including the
localhost, local, invalid, example, test, onion, and internal top level
domains and example.com, example.org, example.net, and the your-domain
label under any top level domain, each with any subdomain. Placeholder
tokens are also refused after repeated percent-decoding, so an encoded
placeholder cannot slip past, so the `docs.your-domain.com` URLs above must be
replaced with your own published pages. It also refuses a malformed
service ID, a non-kebab-case or over-64-character API name, any service
ID or API name still containing a tutorial placeholder token in any
letter case, any placeholder token anywhere in a URL including its path
and query, and an invalid `--updated` date or one
after the current UTC date. It builds the card by assigning parsed JSON
fields, so a URL can never inject card fields. It refuses a card of
4 KiB or more unless you pass `--allow-large-card`, because the Service
Audit fails cards of 4 KiB or larger, and it refuses to overwrite an
existing output file unless you pass `--force`. The write is atomic and
never follows a symlink at the output path. A symlinked parent
directory is followed deliberately, so only write through a parent
directory you trust. The chain
hard limit is 256 KiB, but auditability is the real bar. Never inline the
full API specification in the card.

What the generated card claims: implementation
`text-fingerprint >= 0.2.0`, maximum body 1,000,000 bytes enforced by the
backend, typical response under 200 bytes, and three probes in order.
The 1 GB RAM and 1 GB disk figures are conservative operator guidance for
a Python standard-library process with no stored state, not a measured
minimum. The backend itself needs far less. The typical request under
10 KB and quick for short text lines are guidance for typical short
text, not a benchmark guarantee. A 1,000,000 byte body takes longer to
hash and return than a short text. Size your deployment for the bodies
you actually expect, and change the card if your deployment cannot meet
a claim.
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
✅ valid service card: pocket-service-card/v1, 3941 bytes (onchain max 262144)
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
if pocketd keys show "$KEY" -a \
    --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME" \
    >/dev/null 2>&1; then
  echo "$KEY already exists in $POCKETD_HOME, reusing it"
else
  pocketd keys add "$KEY" \
    --keyring-backend "$KEYRING_BACKEND" --home "$POCKETD_HOME"
fi
```

If you are resuming a partial setup, the existing key is reused and no
new key is created. Reuse it only if its address is the one you funded.
A different address means a different account, and registering from it
creates a service owned by that account.

The command prints a 24-word mnemonic once. Write it down offline. Do not
paste it into a repo, a log, a screenshot, or evidence. This repo's
evidence records the command form and the public address only, never the
mnemonic. Losing the mnemonic and the keyring means losing control of the
service record. The author's own Beta signer is the cautionary example:
its key name is `provider`, and its mnemonic was discarded at key
creation and never captured or written down. There is no mnemonic backup.
Control of the author's Beta service depends entirely on retaining the
existing keyring. Do not repeat that. Write yours down.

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

Stay in the repo root, in the shell where you set the Part 3 variables.
The balance parser below is strict like the scripts: duplicate JSON
keys, NUL or invalid UTF-8 bytes, missing pagination, a total that does
not match the page, or a next page key all read as zero and keep
polling, never as a sufficient balance. Poll the balance until it is sufficient, not merely until some dust
arrives. The loop below is bounded: it checks for at least the live fee
plus the 1 POKT gas buffer, 1,001 POKT at the parameters queried on
2026-12-11, and fails with a clear message after about five minutes
instead of waiting forever. Re-read the live fee in Part 3 and adjust
`REQUIRED_UPOKT` if governance changed it:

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

You need at least the fee plus a gas buffer. For a new service the
registration script requires the live fee plus 1 POKT and refuses before
broadcasting if the balance is short. An owner update and a dry run
require only the 1 POKT gas buffer, because no creation fee is charged.
That buffer is a minimum balance rule, not a proof that every adjusted
gas estimate fits inside it. The script caps the gas price at 4upokt,
which limits price only: at 4upokt, 1 POKT covers at most 250000
adjusted gas, and at the default 1upokt it covers at most 1000000.

## Part 6: Register on Beta

From the repo root, with `SERVICE_ID`, `API_NAME`, `KEY`,
`KEYRING_BACKEND`, `POCKETD_HOME`, and `CARD_FILE` set as in Choose your
identity first. The scripted path checks everything first: your ID, name, and compute
units against the Pocket rules, safety switches that must be exactly 0
or 1, a keyring backend allowlist, a gas price capped at 4upokt as a
price limit only, the card itself for unreplaced placeholders including
your-domain hosts under any top level domain, percent-encoded
placeholders, reserved or loopback URLs, the card schema, rpc types,
and required sections, exactly one identity
probe with the right method and JSON path, spec API name, a valid
`updated` date not after the current UTC date, and the 4 KiB audit
size, then card validation, the signer address as valid pokt bech32
with a correct checksum, that the ID is free or that you own it and
asked for an update, and the balance across every balance page against
the live fee, with pagination total and page-key shape validated. The
ID check is fail-closed: the ID counts as free only when show-service
exits with status exactly 1, stdout is empty, and stderr is exactly the
one documented NotFound line naming your ID, allowing only a final
newline, as shown in Part 3. A CRLF ending is refused, not normalised.
An RPC outage, a timeout, a NotFound for a different ID, extra output
beside the line, or malformed output aborts the script before anything
is broadcast. Pocketd JSON query output is held to one standard across
the tutorial tools: stdout is parsed as one whole document however it
is formatted, duplicate JSON keys are refused, a successful query must
write nothing to stderr, and pagination metadata is required wherever
the total was requested. Transaction, key, and card-validation calls
may print prompts or warnings on stderr, and any JSON they print is
still parsed strictly. Every pocketd call runs under an internal
timeout. Then it broadcasts and polls, with a bounded window, until the
transaction commits. Only the txhash is taken from the broadcast
response; its code and height are ignored, and `query tx` for that exact
hash is the sole commitment authority. Commitment requires the exact
64-character uppercase hex txhash, a strict integer code, and a strict
integer height greater than zero, with numeric and string forms held to
the same digit limits. Malformed broadcast output and malformed query
output never crash the script or read as success.

```bash
SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" KEY="$KEY" \
KEYRING_BACKEND="$KEYRING_BACKEND" POCKETD_HOME="$POCKETD_HOME" \
CARD_FILE="$CARD_FILE" ./examples/register.sh beta
```

If the ID is taken, the script refuses and broadcasts nothing. That is
what happens with the author's ID, by design. Choose a unique suffix and
run Part 3 again.

The manual equivalent of the broadcast step, so you can see exactly what
the script signs. It is not the whole script: it skips the ID, name, and
compute-unit validation, the card identity check, the fail-closed ID
availability check, the balance gate, and the commitment polling. The fee
flags follow the service registration guide pattern,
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
broadcast response is not a committed result. The loop is bounded and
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

The polling parser is strict like the script: duplicate keys, NUL or
invalid UTF-8 bytes, and code or height values that are booleans,
fractions, leading-zero, signed, space-padded, or over 18 digits never
read as committed. Committed means code 0 at a real height. If the code is not 0, read the
`raw_log` in the output before retrying. Do not broadcast again blindly:
if the ID now exists and you own it, a second `add-service` is an update,
not a fresh registration.

## Part 7: Prove it is live

From the repo root, with `SERVICE_ID`, `CARD_FILE`, and `ADDRESS` set.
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
silent plus equal SHA-256 hashes is the proof. The downloaded
`onchain-card.json` is git-ignored, so the proof file cannot be
committed by accident. For the author's service
both hashes are
`9a2bec2b0ad33ae43b6f11abf6c7c242e619daa589aba4dff289bb4980587ee3`,
evidence 07.

Or run the whole proof as one command, from the repo root. It starts the
backend on a free port with a clean environment, so inherited rate-limit,
body-limit, concurrency, timeout, or Python variables cannot change what
is verified, refuses extra arguments and set-but-empty environment
values before anything runs, polls readiness against a 30 second
wall-clock deadline tracked with sub-second arithmetic from before the
backend launches,
checks the identity probe pins your ID and the exact backend version,
checks health and exact fingerprint fields, cross-checks the hash
independently, refuses bad input, then checks the on-chain record and
raw card bytes. The checks are explicit comparisons, never Python
assert, so `PYTHONOPTIMIZE=1` cannot strip them into a false pass. A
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
this same deployment path with Beta endpoints and free test POKT, before you
put real money behind any of it. The reference for this part is the
deployment guide at https://docs.pocket.network/services/deploy/. The
complete sanitized configuration files this part uses live in
`examples/deploy/` in this repo: `miner.yaml`, `relayer.yaml`, `redis.conf`,
`docker-compose.yaml`, `supplier_stake_config.yaml`,
`app_stake_config.yaml`, `pocket-ap.yaml`, `sage-service.yaml`,
`Caddyfile.example`, `supplier-keys.example.yaml`, and
`check-placeholders.sh`. Every placeholder in them is a `REPLACE_WITH_...`
token or the `relay.example.org` hostname. The placeholder check searches
every substituted file plus `Caddyfile` when it exists, validates
`supplier-keys.yaml` when it exists, and refuses localhost, reserved, and
raw IP endpoints. Substitute each one before use, with the preparation steps
below. The miner and relayer configs were validated on 2026-12-11 with the
pocket-relay-miner v0.1.6 binary against Mainnet endpoints, with a throwaway
key, using copies of the shipped files with three substitutions for local
validation only: the service ID placeholder replaced with
`text-fingerprint-v1`, the keys file path pointed at a throwaway key file
outside the repo, and the compose service hostnames `redis` and `backend`
replaced with `127.0.0.1`. That was binary-copy validation, exactly as
evidence 13 records. It was not Docker Compose validation of the exact
shipped files, and the compose file gained the loopback miner metrics port
after that validation, among other compose-only changes including the
backend `REQUEST_DEADLINE_SECONDS` environment setting. Run the Compose
validation below on your host before staking. Validation proves the files
load. It does not prove your deployment serves relays. Only a settled claim
proves that.

### Rehearse serving on Beta first

The shipped configs are Mainnet configs. To serve relays on Beta first,
with free test POKT, copy the deployment directory and change exactly
these values. Beta parameters below were queried live on 2026-12-11,
evidence 03. Query them again before staking:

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

Use a Beta hostname with publicly trusted TLS for the endpoint, or the
audit endpoint and TLS rules will fail the rehearsal for the wrong
reason. Fund the Beta supplier stake from the faucet in repeated grants
if one grant is not enough, and check the live stake amounts first.
The explicit Beta sequence follows. Every pocketd query and transaction
command in it carries `--network=beta`. Local key commands (`keys show`,
`keys add`, `keys export`) take no network flag. No step is left as a
translation exercise.

Before the rehearsal, install and check every tool it uses, on the
rehearsal host. You need Docker with the Compose v2 plugin on Linux,
sized as in Install HA RelayMiner and Redis below: at least 12 GiB of
RAM and 8 vCPUs for the compose limits. You need Caddy for TLS, and
`pocket-ap` for relay tests. Install Caddy from your operating system
package or the Caddy download page, then check `caddy version`. Install
pocket-ap pinned, as in Stake an application and test real relays
below, then check `pocket-ap version`:

```bash
docker compose version
caddy version
go install github.com/pokt-network/pocket-ap/cmd/pocket-ap@v0.1.3
pocket-ap version
```

Point the Beta hostname DNS A or AAAA record at the rehearsal host
before you start, and open TCP 80 and 443 in the host firewall and any
cloud security group. Caddy needs port 80 for the ACME challenge and
443 for relays, in the rehearsal exactly as on Mainnet.

Copy the deployment directory to `examples/deploy-beta`. That exact
location matters: the compose file mounts `../backend.py`, which
resolves to `examples/backend.py` from both `examples/deploy` and
`examples/deploy-beta`. The copy is git-ignored, so substituted Beta
files and the Beta operator keys file cannot be committed by accident:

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
pointing at the rehearsal host. Create the Beta operator and
application keys in the Beta home with the test backend. The owner key
is the Part 5 key that registered the service. Write each new mnemonic
down offline, exactly as in Part 5:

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

Fund each Beta account from the web faucet at
https://faucet.beta.pocket.network, in repeated grants if one grant is
not enough: the owner needs the live supplier `min_stake`, 59,500 test
POKT on 2026-12-11, plus staking gas, on top of whatever registration
already spent; the operator needs a few test POKT, hold 10; the
application needs the live application `min_stake`, 1,000 test POKT on
2026-12-11, plus gas. Re-read the live amounts first with
`pocketd query supplier params --network=beta -o json` and
`pocketd query application params --network=beta -o json`, then check
every balance on Beta:

```bash
for ADDRESS in "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"; do
  pocketd query bank balances "$ADDRESS" --network=beta -o json
done
```

Substitute the Beta copy. Set `RELAY_HOSTNAME` to the Beta hostname and
`DEPLOY_DIR` to the Beta copy, then run the preparation block from
Install HA RelayMiner and Redis below exactly as written. It refuses
empty variables, placeholder IDs, and localhost or reserved hostnames
before it changes any file:

```bash
export RELAY_HOSTNAME="$BETA_RELAY_HOSTNAME"
export DEPLOY_DIR=examples/deploy-beta
```

After that block leaves you in `examples/deploy-beta`, point the copy
at Beta endpoints and the Beta chain. The conversion is one function:
any failed substitution, placeholder check, surviving Mainnet
endpoint, or inexact Beta value returns nonzero and stops the block,
even pasted without `set -e`. It asserts the exact Beta RPC, gRPC,
`chain_id`, `block_time_seconds`, and pocket-ap `network: beta` lines:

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
`app_stake_config.yaml` still equals the live Beta `min_stake` values
you just queried, and edit them if governance changed the amounts.
Create the Beta operator keys file on the rehearsal host only, mode
0600. The containers run as UID 1000, so check `id -u` and hand the
file to UID 1000 when your host user is not, keeping mode 0600:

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
`sudo chown 1000:1000 supplier-keys.yaml`, then confirm
`ls -l supplier-keys.yaml` still shows mode 0600.

Validate and start the Beta stack from `examples/deploy-beta`, then
publish the Beta endpoint through Caddy with the Beta hostname. The
DNS record and TCP 80 and 443 from the rehearsal prerequisites must
already be in place, because Caddy needs port 80 for the ACME
challenge and 443 for relays:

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

Run Caddy under your process supervisor instead of the foreground
command, and confirm `curl -I https://$BETA_RELAY_HOSTNAME/` answers
with a publicly trusted certificate before staking. Then record the
Beta operator public key with the self-transfer, on Beta:

```bash
pocketd tx bank send "$BETA_OPERATOR_KEY" "$OPERATOR_ADDRESS" 1upokt \
  --from "$BETA_OPERATOR_KEY" --keyring-backend test \
  --home "$BETA_HOME" --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll that transaction to commitment as in Part 6 with
`--network=beta`, then confirm the account record carries `public_key`
before staking:

```bash
pocketd query auth account "$OPERATOR_ADDRESS" --network=beta -o json
```

Stake the Beta supplier, signing as the Beta operator. Poll the stake
transaction to commitment as in Part 6 with `--network=beta` before
querying: a broadcast response is not a committed stake. Then verify
the stake record shows your owner, operator, service, endpoint, and
stake amount, and check the relayer view of it:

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

Stake the Beta application for relay tests, poll that transaction to
commitment as in Part 6 with `--network=beta`, then query the
application record and confirm it lists your service and stake amount
before sending relays:

```bash
pocketd query application show-application "$APP_ADDRESS" \
  --network=beta -o json
```

The stake command itself is:

```bash
pocketd tx application stake-application \
  --config ./app_stake_config.yaml \
  --from "$BETA_APP_KEY" --keyring-backend test \
  --home "$BETA_HOME" --network=beta \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Wait for the next Beta session, about 10 minutes, then send a real
Beta relay with `pocket-ap`. Export the Beta application key into the
environment only, answer the export confirmation at the terminal, and
unset `APP_KEY_HEX` immediately if you skip the comparison, if either
call fails, or if you interrupt either call:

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
terminal from `examples/deploy-beta`, where the backend is one level
up, and leave it running only for the comparison:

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

Stop the standalone backend copy in the second terminal when the
comparison is done. The relayed hash must equal the direct hash.
Confirm Beta accounting on chain and keep going until a claim settles,
paging with `--limit` and `--offset` until every claim is seen:

```bash
pocketd query proof list-claims \
  --supplier-operator-address "$OPERATOR_ADDRESS" --network=beta \
  --limit 100 --offset 0 --count-total -o json
```

A Beta claim is settled when `proof_validation_status` reads
`VALIDATED`. Run the Service Audit against Beta with your service ID
and Beta operator address:

```text
https://mcp.pocketmcp.network/api/audit?network=beta&ids=<your-service-id>&operator=<pokt1your-operator>
```

When the Beta rehearsal passes, stop the Beta stack with
`docker compose -f docker-compose.yaml down` from
`examples/deploy-beta`. Do not reuse the Beta copy, Beta keys, or Beta
hostname for Mainnet. The Mainnet path below starts again from the
shipped `examples/deploy` files, a fresh Mainnet home, and Mainnet
keys.

### What Mainnet deployment really costs

Live Mainnet parameters on 2026-12-11, evidence 08. Query them again
before transacting:

| Item | Amount | Kind |
| --- | --- | --- |
| Service registration, `add_service_fee` | 1,000 POKT plus gas | Spent, once |
| Supplier stake, `min_stake` | 59,500 POKT | Locked as stake, not a fee |
| Application stake for your own relay tests | 1,000 POKT | Locked as stake, not a fee; your own relays burn from it |
| Operator working balance | A few POKT, hold 10 | Claim and proof transaction fees |
| Infrastructure | Your hosting bill | Backend, RelayMiner, Redis, proxy, TLS hostname |

A serving service also needs a staked supplier, which is the large number.
If another supplier stakes on your service, they carry that stake and run
their own backend and RelayMiner. If you are the first supplier, you carry
it. Budget a day for the deployment itself, plus a session or two waiting
for the network to pick the supplier up. A session is 20 blocks, about 20
minutes on Mainnet. Locked stake is not liquid: the live shared parameters
on 2026-12-11, evidence 08, set the supplier unbonding period to 1429
sessions and the application unbonding period to 3 sessions. At 20 blocks
per session that is 28,580 blocks for a supplier and 60 blocks for an
application. At about 20 minutes per Mainnet session, the planning
equivalents are about 20 days for a supplier and about 1 hour for an
application. Those times are approximate, from the session length above, not
a chain guarantee. Query the shared parameters again before staking. Your
own relay tests also burn application stake at the per-relay price, so the
application balance falls as you test and must stay above the minimum stake.

### Create the accounts, in sequence

Four roles, three keys. The service owner registers and manages the
service and, in this tutorial, also holds the supplier stake. The
operator signs every relay and submits claims and proofs. The application
pays for your own test relays. Owner and operator are different accounts:
that non-custodial shape is the production shape, and the operator address
on an existing stake cannot be replaced, so back the operator key up
before staking.

Key placement by machine matters. Keep the owner key and the
application key off the internet-facing deployment host: create and
use them on your own workstation, and bring only their public
addresses to the host. The operator key is the one key the deployment
host needs, as the mode 0600 `supplier-keys.yaml` file. A compromised
deployment host must not be able to transfer your service, update its
card, or spend the application stake.

Set the variables first, in the same shell you keep for this part:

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

Run that variable block from the repo root, so `CARD_FILE` becomes an
absolute path and still resolves after Part 8 moves into
`examples/deploy`. Set `RELAY_HOSTNAME` to a hostname you control, with
DNS you can point at the deployment host. The shipped
`relay.example.org` placeholder and `relay.your-domain.com` are both
refused by the preparation check below.

Key safety is not optional with real money. The `os` backend uses your
operating system credential store, Keychain on macOS or libsecret on
Linux, protected by your system login. The `file` backend is an encrypted
file that asks for a password on each access. The `pass` backend stores
keys in the pass password manager backed by GPG. On headless Linux the
`os` backend may be unavailable because there is no desktop credential
store. Use `file`, or set up `pass` with GPG, or integrate the `os`
backend with pass and GPG as the Accounts docs describe for password-less
Linux use. Never fall back to `test`, which is unencrypted on disk, or
`memory`, which vanishes with the process. The registration script
refuses both on Mainnet.

Create each key once. If a key already exists, for example because you
are resuming a partial setup, do not create it again. Check first, and
reuse the existing key only if its address is the one you funded:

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
offline, labelled by key name. Do not paste a mnemonic into a repo, a
log, a screenshot, or evidence. Losing a mnemonic and its keyring means
losing that account and everything it controls.

Then read the addresses into variables. Every later step uses these exact
variables:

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

Buy POKT on an exchange that lists it and supports withdrawals to a
`pokt1...` Pocket address, or receive it from a wallet you control.
Confirm the withdrawal network is Pocket Mainnet and the denomination is
POKT before sending. Send a small test amount to the owner first, confirm
it arrives, then send the rest. Fund each account for its own job:

- Owner: at least 1,002 POKT for registration plus gas buffer, plus the
  59,500 POKT supplier stake and staking gas. Hold 60,510 POKT or more
  before you start, re-reading the live `add_service_fee` and supplier
  `min_stake` first.
- Operator: 10 POKT working balance for the public-key self-transfer and
  claim and proof fees. Keep it above a few POKT at all times. An
  operator that cannot pay a proof fee forfeits the session earnings.
- Application: at least 1,002 POKT, the 1,000 POKT application stake plus
  gas buffer, re-reading the live application `min_stake` first.

Check each balance, and check the amount, not just that some dust
arrived:

```bash
for ADDRESS in "$OWNER_ADDRESS" "$OPERATOR_ADDRESS" "$APP_ADDRESS"; do
  pocketd query bank balances "$ADDRESS" --network=main -o json
done
```

### Register on Mainnet, safely

Validate the Mainnet stack before you register. Registration spends
the permanent 1,000 POKT fee, so it comes after the exact host stack
validates, not before. Do the preparation block, operator keys file,
and Compose validation in Install HA RelayMiner and Redis below first,
on the deployment host, with the Mainnet values. Only when both
configs validate with the exact files you will start, come back here
and register. The sections below are in reading order; the spending
order is validate, then register, then stake.

The service ID is permanent on Mainnet too. It cannot be renamed or
deleted. Check the ID and the API name on Mainnet first, exactly as in
Part 3 with `--network main` and `--network=main`. On 2026-12-11 the
author's ID and API name were both unclaimed on Mainnet, evidence 08.
That can change, and your chosen names need their own check. The
registration script also checks the ID itself and aborts on any query
failure that is not an explicit NotFound, so an RPC outage can never be
mistaken for a free ID.

The confirmation parser is strict like the scripts: duplicate JSON
keys, NUL bytes, and invalid UTF-8 refuse, so a card with two
`identity` objects can never confirm on the second one. Confirm the card before any Mainnet dry run. The Mainnet service ID
may differ from the Beta one, and a Beta card must never be registered
on Mainnet by accident. `CARD_FILE` must exist, and its identity must
name exactly the Mainnet `SERVICE_ID` and `API_NAME` you just checked:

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

If that confirmation refuses, recover before going further. If
`build/card.json` is missing, regenerate it with
`examples/make-card.py` using the Mainnet service ID, API name, and
your published URLs, as in Part 4. If it names the Beta ID or a
different API name, regenerate it for Mainnet with `--force`, or
restore the correct Mainnet card from your own records. Do not edit
the identity by hand and do not register a card whose identity does
not match. If the Mainnet ID already exists with you as owner, this
is an update, not a registration: follow the update path below and
set `ALLOW_UPDATE=1` only when you mean it.

Review before you sign. The dry run validates the card, checks the ID
and the balance, and writes the unsigned transaction for review. A dry
run and an owner update require only the 1 POKT gas buffer. A new
registration requires the live fee plus that buffer:

```bash
DRY_RUN=1 CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY="$OWNER_KEY" KEYRING_BACKEND="$KEYRING_BACKEND" \
POCKETD_HOME="$MAIN_HOME" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

Then register. The script requires `CONFIRM_MAINNET=1` and a typed
confirmation naming your service ID, then pocketd asks again with the fee.
It never passes `--yes` on Mainnet:

```bash
CONFIRM_MAINNET=1 SERVICE_ID="$SERVICE_ID" API_NAME="$API_NAME" \
KEY="$OWNER_KEY" KEYRING_BACKEND="$KEYRING_BACKEND" \
POCKETD_HOME="$MAIN_HOME" CARD_FILE="$CARD_FILE" \
./examples/register.sh main
```

The manual equivalent uses the guide gas pattern and no `--yes`. It does
not do the script checks: no ID availability check, no balance gate, no
typed confirmation. Prefer the script:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll `pocketd query tx` until it commits with code 0, as in Part 6, then
prove the record and raw card bytes as in Part 7 with `--network=main`.
If you are resuming after a partial setup and the ID already exists with
you as owner, do not register again. Set `ALLOW_UPDATE=1` only when you
mean to update the name, price, or card. The script prints existing
versus new name, compute units, and card, and a broadcasting update
needs `CONFIRM_UPDATE` set to the exact text `update <SERVICE_ID>` or
the same text typed at the prompt. On Mainnet the typed confirmation
reads `update <SERVICE_ID> on mainnet` and states gas only, because an
update does not spend the add-service fee. Re-read the live compute
units first so a stale price does not silently reprice the service.

### Install HA RelayMiner and Redis

Use HA RelayMiner, the recommended RelayMiner for new services. The
single-process RelayMiner built into pocketd is legacy and struggles with
REST. HA RelayMiner is one binary run as two processes, relayer and
miner, plus Redis. The relayer verifies signed relays, forwards them to
your backend, signs the response, and queues the relay in Redis. The
miner builds claims from the queue and submits claim then proof in their
on-chain windows. Redis holds relays until they are claimed and proved,
so it needs a persistent volume and must never evict.

This tutorial pins one version everywhere: pocket-relay-miner v0.1.6,
the current release on 2026-12-11, and Redis 8.10.1. Relayer and miner
must run the same release. Check the releases page before upgrading and
read the release notes. The stack in `examples/deploy/docker-compose.yaml`
runs backend, Redis, miner, and relayer together with CPU and memory
limits on every process. You need Docker with the Compose v2 plugin on a
Linux host and outbound HTTPS to the Mainnet endpoints below. Size the
host for the compose limits, not for hope: memory limits sum to 10.5 GiB
(backend 512m, Redis 4g, miner 4g, relayer 2g) and CPU limits sum to 7
CPUs (1, 2, 2, and 2). Provision at least 12 GiB of RAM and 8 vCPUs so
the host, Docker, and the reverse proxy have headroom above those
limits. A smaller host will throttle or OOM-kill a process under load,
and a killed miner misses claim and proof windows.

Mainnet endpoints, from the Networks page, already set in the configs:

```text
RPC   https://sauron-rpc.infra.pocket.network
gRPC  sauron-grpc.infra.pocket.network:443
```

Public Sauron endpoints are fine for a first deployment. For production,
point the miner at a full node you control, because it submits the claims
and proofs that determine payment.

Prepare the files. You need `OWNER_ADDRESS`, `OPERATOR_ADDRESS`,
`SERVICE_ID`, and `RELAY_HOSTNAME` set from the account steps above.
The preparation block is one shell function, so every refusal returns
and stops the block even when you paste it interactively without
`set -e`. It requires each variable to be set and non-empty before any
substitution, validates the service ID shape and placeholder tokens in
any letter case, validates both addresses as `pokt1` account
addresses with a correct bech32 checksum, refuses owner equal to
operator, lowercases the hostname, and validates the hostname shape
while refusing `localhost`, any `*.localhost`, reserved top-level
domains including `arpa` and `alt`, `example.com`, `example.org`,
`example.net`, the `your-domain` label under any top level domain,
placeholder tokens, and raw IP addresses. Valid values that merely
contain the word replacement, such as `replacement-reader` or
`relay.replacement.dev`, pass. It fails before substituting if an
expected deployment file is missing. Rerunning it with the same values
is safe. Rerunning it with different values after a successful run
refuses before changing any file, because the placeholders are gone
and the current values are absent: restore the deploy files from git,
or start from a fresh copy, then run it once with the new values. It
never prints success over stale values. After substitution it asserts
the service ID, both addresses, and the hostname are present in each
target file, then searches `Caddyfile.example`, and `Caddyfile` and
`supplier-keys.yaml` when they exist, through
`check-placeholders.sh`. It must print no placeholders left. `DEPLOY_DIR` defaults to
`examples/deploy`; the Beta rehearsal sets it to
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
Fix it and run the check again. The check distinguishes grep exit 1,
no matches, from grep errors, which fail closed, and it fails if an
expected deployment file is absent. `supplier-keys.example.yaml` must
exist but is not content-searched, because it is the retained template
for the git-ignored `supplier-keys.yaml` you create next. The real
`supplier-keys.yaml`, when it exists, is validated, and `Caddyfile`,
when it exists, is searched, so a stale hostname cannot hide in
either. Start the stack from inside the deploy directory,
`examples/deploy` or `examples/deploy-beta`, as the commands below
show. Only when it
prints no placeholders left, remove the backups: `rm -f *.bak`. Stay in
`examples/deploy` for the rest of Part 8 unless a step says otherwise.

Create the operator keys file from the keyring. This exports the operator
private key, so do it on the deployment host only, keep the file mode
0600, and never commit it. It is git-ignored. pocketd asks for a
confirmation before exporting an unarmored private key unless you pass
`--yes`. That prompt reads from the terminal, so run this interactively
and answer it yourself. Do not pipe a yes into it from a script:

```bash
umask 077
OPERATOR_KEY_HEX="$(pocketd keys export "$OPERATOR_KEY" \
  --unarmored-hex --unsafe \
  --keyring-backend "$KEYRING_BACKEND" --home "$MAIN_HOME")"
printf 'keys:\n  - "%s"\n' "$OPERATOR_KEY_HEX" > supplier-keys.yaml
chmod 600 supplier-keys.yaml
unset OPERATOR_KEY_HEX
```

The miner and relayer containers run as UID 1000. A mode 0600 file owned
by your host user is unreadable to them unless your host user is also
UID 1000. Check with `id -u`, and if needed hand the file to the
container user while keeping it private: `sudo chown 1000:1000
supplier-keys.yaml`, then confirm `ls -l supplier-keys.yaml` still shows
mode 0600.

What the configs set, and why:

- `miner.yaml`: same Redis as the relayer, Mainnet RPC and gRPC,
  `chain_id: pocket`, `block_time_seconds: 60`, operator keys file,
  metrics on 9092 with `GET /health`.
- `relayer.yaml`: listen 8080, same Redis and keys, Mainnet endpoints,
  your service keyed by ID with `default_backend: rest`, backend key
  `rest` matching the card rpc type `REST` exactly, backend URL
  `http://backend:8080` mounted at the root so the client path appends
  cleanly, `max_body_size_bytes: 1000000` matching the card, fast timeout
  profile, active health check on `/v1/health` expecting `"ok"`, ready
  endpoint on 8081, metrics on 9090.
- `redis.conf`: `maxmemory 3gb` under the 4g container limit so the
  snapshot fork has headroom, `maxmemory-policy noeviction`, RDB
  snapshots on a persistent volume, no AOF. Both RelayMiner processes
  refuse to start against Redis older than 8.10, a `maxmemory` of 0, or
  an evicting policy. Never publish the Redis port.
- `docker-compose.yaml`: backend limited to 512m and 1 CPU, Redis 4g and
  2 CPUs, miner 4g and 2 CPUs with `GOMEMLIMIT 3600MiB` and
  `GOMAXPROCS 2`, relayer 2g and 2 CPUs with `GOMEMLIMIT 1800MiB` and
  `GOMAXPROCS 2`. Without CPU and memory limits each Go process sizes
  itself against the whole host. The backend publishes no port. The
  relayer relay port and the ready and metrics ports bind to loopback
  only, for your reverse proxy and your monitoring.

Validate both configs with the exact files you will start, before staking
anything. The Docker Compose path is the exact-file path: it validates
the same substituted files, mounted the same way, that the stack starts.
From `examples/deploy`:

```bash
docker compose -f docker-compose.yaml run --rm --no-deps \
  miner miner validate --config /config/miner.yaml
docker compose -f docker-compose.yaml run --rm --no-deps \
  relayer relayer validate --config /config/relayer.yaml
```

Or install the binary and validate directly, with the same preparation
first: run the substitution and placeholder check above, create
`supplier-keys.yaml` with mode 0600, and make the Redis hostname and the
keys file path in the configs resolve on this host, because the shipped
values name the compose network and the container mount. Download the
archive for your architecture from the pocket-relay-miner v0.1.6
release, verify it against the release `checksums.txt`, then, from
`examples/deploy`:

```bash
pocket-relay-miner miner validate --config miner.yaml
pocket-relay-miner relayer validate --config relayer.yaml
```

Direct-binary validation proves the substituted files load on this host.
It does not prove the compose mounts, container user, or loopback ports,
which only the Compose validation path covers. Expected on either path:
`config OK: ... would start` and exit status 0 for both. After
staking, validate again with `--check-stake` on the relayer. It lists any
service the supplier is staked for that has no backend configured.

### Run the backend for production

The compose stack runs the backend for you, on the private container
network, with your service ID in its environment and no published port.
It sets no per-IP rate limit, deliberately. Behind the RelayMiner every
relay arrives from one address, so a per-IP limit in the backend would
cap the whole service, including bursts gateways send when they hedge
and retry. The identity and health probes are exempt from the backend
rate limit in any case, so readiness can never fail because of it. Enforce
rate limits at the reverse proxy or in the RelayMiner, where client
identity still exists. If you run the backend outside compose, keep it on
localhost or a private network behind the RelayMiner. From
`examples/deploy`, where Part 8 has kept you, the backend is one level
up:

```bash
SERVICE_ID="$SERVICE_ID" HOST=127.0.0.1 PORT=8080 \
MAX_BODY_BYTES=1000000 MAX_CONCURRENT_REQUESTS=64 \
RATE_LIMIT_PER_MINUTE=0 SOCKET_TIMEOUT_SECONDS=10 \
REQUEST_DEADLINE_SECONDS=30 \
python3 ../backend.py
```

Run it under your process supervisor so it restarts on failure. The
RelayMiner forwards whatever request arrives and signs whatever bytes the
backend returns, status and body included. That is why every HTTP
response this process sends is a JSON object, HEAD responses carrying
headers only, why inputs arrive in the body, and why responses must not
be gzipped. Answer well inside the relay timeout. A relay that finishes
after the session plus its grace period is not paid. Keep the JSON access
log, and alert on 5xx responses and on health probe failures.

Start the stack from `examples/deploy`, where Part 8 has kept you,
Redis first by dependency, then miner, then relayer:

```bash
SERVICE_ID="$SERVICE_ID" docker compose -f docker-compose.yaml up -d
docker compose -f docker-compose.yaml ps
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8081/ready
curl -s "http://127.0.0.1:8081/ready/$SERVICE_ID"
curl -s http://127.0.0.1:9090/metrics | head
curl -s http://127.0.0.1:9092/metrics | head
```

Expected: every service healthy, `/ready` answers 200 once the relayer
can serve relays, and the per-service ready check shows your backend
healthy. `/ready` answers 503 until the miner is running, so a relayer
that never turns ready usually means the miner is not up. Scrape the
relayer metrics on loopback 9090 and the miner metrics on loopback 9092,
both published by the compose file for exactly that. The
pocket-relay-miner repository ships Grafana dashboards and a triage
order for incidents.

### Publish the endpoint and stake the supplier

The relayer speaks plain HTTP. Terminate TLS at a reverse proxy, Caddy,
nginx, or a cloud load balancer, on a public https hostname with a
publicly trusted certificate, and forward to the relayer loopback port.
`Caddyfile.example` is the complete Caddy shape. That https hostname is
the endpoint you stake. Plain HTTP and raw IP endpoints can be refused by
gateways and fail the Service Audit. Do not add authentication at the
proxy: every relay request is already signed.

With Caddy, from `examples/deploy` after the placeholder substitution
has put your hostname in the file: point the hostname DNS A or AAAA
record at this host first, open TCP 80 and 443 in the host firewall and
any cloud security group, because Caddy needs port 80 for the ACME
challenge and 443 for relays, then rename and run it:

```bash
cp Caddyfile.example Caddyfile
caddy validate --config Caddyfile
caddy run --config Caddyfile
```

Run Caddy under your process supervisor for production instead of the
foreground `caddy run`. Confirm the public endpoint answers over TLS
with a publicly trusted certificate before staking it, for example
`curl -I https://$RELAY_HOSTNAME/`. A certificate warning, a DNS record
pointing elsewhere, or a closed port 443 fails the audit TLS rule.

Before staking, record the operator public key on chain with a tiny
self-transfer. Gateways reject responses from an operator whose key they
cannot look up:

```bash
pocketd tx bank send "$OPERATOR_KEY" "$OPERATOR_ADDRESS" 1upokt \
  --from "$OPERATOR_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll that transaction to commitment as in Part 6, then confirm the
account record carries `public_key`. Until the transaction is in a
block, the field is missing. Do not stake before it appears:

```bash
pocketd query auth account "$OPERATOR_ADDRESS" --network=main -o json
```

Check `supplier_stake_config.yaml` after substitution: owner address,
operator address, the live `min_stake` as `stake_amount`, revenue share
to the owner, your service ID, your https endpoint, and `rpc_type: REST`
matching the card. Then stake from `examples/deploy`, signing as the
operator. Poll the stake transaction to commitment as in Part 6 with
`--network=main` before querying: a broadcast response is not a
committed stake, and querying immediately can read the pre-stake
record. Then verify the record shows your owner, operator, service,
endpoint, and stake amount:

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

The stake config lists every service the supplier serves. To add a
service later, stake again with the full list and add the service to the
relayer config at the same time, then restart the relayer. The new
configuration becomes active at the start of the next session.

### Stake an application and test real relays

Relays are paid by application stake, so end-to-end testing needs an
application staked for your service. On Beta this is free. On Mainnet the
minimum is 1,000 POKT locked as stake, queried live in evidence 08.
`app_stake_config.yaml` carries the stake amount and exactly one service
ID. Stake it, poll the transaction to commitment as in Part 6 with
`--network=main`, then query the application record and confirm it
lists your service and stake amount before sending relays. Remember
your own relays burn from this stake:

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
command-line relay client. It signs with the application key directly. No
gateway and no delegation are needed, because an application is always a
member of its own signing ring:

Install a pinned release if the Beta rehearsal did not already install
it. From source needs the Go version in the
pocket-ap `go.mod`, Go 1.27.3 for the release current on 2026-12-11, so
check `go version` first and upgrade Go if it is older:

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

Export the application key into the environment only. pocketd asks for
a confirmation before exporting the unarmored key; answer it at the
terminal. Never write the key to a file in this repo, and unset it when
you are done. Run this from `examples/deploy`, where `pocket-ap.yaml`
lives:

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

Keep `APP_KEY_HEX` set only until the comparison call below finishes,
then unset it. Unset it immediately if you skip the comparison, if
either call fails, or if you interrupt either call.

The answer must carry the same SHA-256 as Part 1. The `--compare` flag
takes a required URL argument: it sends the same request straight to
that URL and diffs the answers, which is exactly the check this service
is built for. The compose backend publishes no port, so for a direct
comparison run a standalone backend copy on loopback port 8080 with the
same `SERVICE_ID`. Start it in a second terminal from
`examples/deploy`, where the backend is one level up, and leave it
running only for the comparison:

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
`sha256sum`. Stop the standalone backend copy in the second terminal
when the comparison is done; the compose backend is the one serving
relays. If the comparison fails or you interrupt it, unset
`APP_KEY_HEX` in the first terminal before doing anything else.

Confirm the accounting on chain and keep going until a claim settles.
`list-claims` pages at 100 records by default, so ask for the total and
page with `--limit` and `--offset` until you have seen every claim for
your operator:

```bash
pocketd query proof list-claims \
  --supplier-operator-address "$OPERATOR_ADDRESS" --network=main \
  --limit 100 --offset 0 --count-total -o json
```

A claim is settled when its `proof_validation_status` reads
`VALIDATED`. Anything else is still in flight. Settlement is not
instant: the session must end, then the claim window and proof window
run, so plan on at least one to two sessions after the relay session
ends before judging it, about 10 to 20 minutes on Beta and 20 to 40
minutes on Mainnet at the block times in the rehearsal table. Re-query
the shared parameters for the current window offsets instead of
trusting those planning numbers. Poll every few minutes, keep the
operator balance above a few POKT so the proof transaction can pay its
fee, and do not restake or restart the miner mid-window unless it is
down.

A settled claim is the only on-chain proof that a relay went through the
protocol, reached the backend, and was paid. The Service Audit requires
one on the network you submit for.

### Gateway operators, Service Audit, and listing

Gateway operators configure services manually today. Publish the SAGE
snippet in `sage-service.yaml`, with your service ID substituted, in your
operator docs so an operator can copy it: type passthrough,
`rpc_types: ["rest"]`, relay timeout 30s, and active health checks
mirroring the card probes. Do not add a sync check or sync allowance.
This is not a blockchain service.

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
the Agentic Portal is separate and curated by the Pocket Network
Foundation, and each portal sets its own criteria. The Agentic Portal
accepts services that are new and not substantially the same as one
already listed, so check the catalogue before you build, that are not
about Pocket itself, because Pocket blockchain data is already listed,
that serve lawful content, and that pass the Service Audit on Mainnet
including a settled claim. A listed service that receives no requests
for more than 30 days may be delisted. When the audit passes on Mainnet,
request the listing by email to directors@pokt.foundation with the
service ID and network, your supplier operator address, one line on what
the service does and who it is for, and the audit result. See
https://docs.pocket.network/agent-services/list-your-service/.

### Manage the service: update, transfer, allowlist

All three commands are owner-signed and cost gas only. They run from
`examples/deploy`, where Part 8 has kept you, and `CARD_FILE` is the
absolute repo-root card path set at the start of Part 8, so the update
command resolves the repo-root card rather than a path inside
`examples/deploy`. The fee flags below
follow the same guide pattern. Re-read the live compute units before any
update, because `add-service` replaces the name and price with what you
pass. A stale price silently reprices the service.

Before any update, repeat the card identity confirmation from
Register on Mainnet, safely above, against the exact `CARD_FILE`,
`SERVICE_ID`, and `API_NAME`, so a stale Beta card cannot be published
by an update. Update name, price, or card. Omitting `--card-file` preserves the stored
card. There is no way to clear a card back to empty; publishing a minimal
schema-only card is the closest equivalent. A price change takes effect
at the next session boundary, and sessions in flight keep the old price:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll the update transaction to commitment as in Part 6 with
`--network=main`, then verify the post-state: the record shows the new
name, compute units, and owner, and the raw stored card still matches
the file you published:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
pocketd query service card "$SERVICE_ID" --network=main --raw > onchain-card.json
cmp "$CARD_FILE" onchain-card.json && echo "card bytes identical"
```

Transfer ownership. Replace the `REPLACE_WITH_NEW_OWNER_ADDRESS`
token with the real new owner address before running this; the token
is not an address and pocketd will refuse it. The new owner
immediately gains sole right to update
the service and receives the owner's share of settlements from that
point. The transfer is immediate and cannot be reversed except by the new
owner transferring it back:

```bash
pocketd tx service transfer-service "$SERVICE_ID" \
  REPLACE_WITH_NEW_OWNER_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll the transfer transaction to commitment as in Part 6 with
`--network=main`, then query the record and confirm `owner_address`
is exactly the new owner before treating the transfer as done:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
```

Restrict who may supply the service. Warning first: include your own
supplier owner or operator address in the very first allowlist entry.
The moment the list is non-empty, unlisted suppliers are on the path
to deactivation for the service, including yours if you forgot it.
Replace the
`REPLACE_WITH_SUPPLIER_ONE_ADDRESS` and
`REPLACE_WITH_SUPPLIER_TWO_ADDRESS` tokens with real supplier
addresses before running this; the tokens are not addresses and
pocketd will refuse them. Entries may be supplier owner or
operator addresses, in canonical lowercase bech32. At most 100 entries
combined across `--add` and `--remove` in one update. The timing and
cap in this paragraph are from the pocketd v0.1.37
`update-supplier-allowlist --help` text, checked 2026-12-11, not from
the management docs page, which does not cover the allowlist. The service is
permissioned while the allowlist is non-empty, and new stakes by unlisted
suppliers are rejected at once. Already-staked unlisted suppliers are
deactivated for the service at the second session start after the first
entry is added to an open service, so finish the list within the current
session, and at the next session start after a later removal. Current
sessions are never affected:

```bash
pocketd tx service update-supplier-allowlist "$SERVICE_ID" \
  --add REPLACE_WITH_SUPPLIER_ONE_ADDRESS,REPLACE_WITH_SUPPLIER_TWO_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query service supplier-allowlist "$SERVICE_ID" --network=main -o json
```

Poll the allowlist transaction to commitment as in Part 6 with
`--network=main` before that query, then confirm the returned list
contains exactly the addresses you meant, including your own supplier.

Use `--remove` with the same shape to take suppliers off the list. An
empty allowlist means any supplier may serve the service, which is the
right default for a public service.

## Evidence

Captured command blocks in the evidence files record the exact argv,
working directory, environment, date, exit status, and raw stdout and
stderr. That uniformity applies to captured blocks only. Historical
summaries and actions with no argv, such as the faucet grant, label the
provenance fields that were not captured or do not apply rather than
inventing them, and their results are re-queried live in later
evidence. Evidence 11 is recaptured from a fresh clone at the recorded
final code commit, with the clone command, HEAD, and clean status
recorded, so the clean reproduction proves that exact code and README
tree. The evidence-only commit on top of it adds the reproduction
record and changes no code, README claim, test, or config.

- `evidence/01-install-and-checksum.txt`: release checksums for every
  platform, archive verification, binary version.
- `evidence/02-backend-test.txt`: backend startup command and
  environment, identity, health, fingerprint, bad input, oversize
  refusal, backend test suite.
- `evidence/03-beta-params-and-id-check.txt`: live Beta parameters, the
  author's ID now taken, the historical pre-registration NotFound, API
  name claim check, compute-unit distribution.
- `evidence/04-card-validation.txt`: reader card generation with a
  non-placeholder stand-in domain, validation of the registered and
  generated cards, placeholder host and ID refusal, card sizes.
- `evidence/05-faucet-and-balance.txt`: author signer key name `provider`,
  mnemonic discarded and never captured with the keyring-retention warning,
  faucet grant, balance arithmetic.
- `evidence/06-registration-broadcast.txt`: the historical broadcast
  command, with the sandbox node flag and fixed-fee pattern explained.
- `evidence/07-service-live.txt`: registration transaction re-queried,
  on-chain record, raw card download with `cmp` and SHA-256 proof.
- `evidence/08-mainnet-params.txt`: live Mainnet parameters, read only.
- `evidence/09-verify-script-run.txt`: `verify.sh` against the live Beta
  service.
- `evidence/10-script-guard-tests.txt`: the full script guard suite,
  pretty-printed fake pocketd output with pretty balance registration
  and paginated dry run, duplicate JSON key refusal on every surface,
  CRLF NotFound refusal, stderr-on-success refusal, sole-result
  NotFound classification, strict transaction polling, fail-closed
  safety switches, keyring allowlist, gas price cap, card gate
  defects, make-card placeholder refusal and output safety, balance
  pagination totals and page keys, bech32 checksum checks, update
  repricing guard, broadcast recovery, dry-run symlink refusal, verify
  under PYTHONOPTIMIZE, verify preflight parity, cross-tool rule
  alignment, the exact README preparation block simulation, deploy
  placeholder checks, stale preparation rerun refusal, malformed
  pocketd bytes refusal, strict README parsers, and check-api-name
  pagination, run against a
  fake pocketd so nothing broadcasts.
- `evidence/11-clean-reproduction.txt`: clone command, backend tests,
  script tests, and live verification from a fresh clone at the
  recorded final code commit, with HEAD, clean status, exact argv, and
  live result recorded.
- `evidence/12-pricing.txt`: cost-per-relay arithmetic, `mint_ratio`
  0.975, and the live settlement distribution from the tokenomics
  parameters on Beta and Mainnet, with the resulting amounts from a
  100 upokt burn and the executable commands recorded.
- `evidence/13-deploy-config-validation.txt`: binary-copy validation of the
  `examples/deploy/` miner and relayer configs with the pocket-relay-miner
  v0.1.6 binary against Mainnet endpoints, with a throwaway key and the
  three local substitutions recorded. It is not Docker Compose validation of
  the exact shipped files.

Run the tests yourself:

```bash
python3 -m unittest discover -s tests -v
bash tests/test_scripts.sh
./examples/verify.sh
```

The first two need no network and no pocketd. The third queries the live
Beta service and fails, rather than skipping, if pocketd is missing. CI
runs the backend and script tests on Ubuntu and macOS across Python 3.10
and 3.12, syntax-checks each shell script separately including the
deploy placeholder check, runs `verify.sh` against a fake pocketd,
checks make-card refusal of invalid and placeholder URLs and dates,
and validates the generated and registered cards with a
checksum-verified pocketd. That pocketd card validation runs only in
the Ubuntu Python 3.12 cell; the other three cells run the backend
tests, script tests, syntax checks, fake-pocketd verify, and make-card
refusals without it.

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
