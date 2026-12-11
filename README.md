# Become a Pocket service provider: register your service on chain and prove it is live

A reproducible walkthrough for developers who want to provide a service on
Pocket Network. By the end you will have built a small real backend, written
and validated its service card, funded a fresh account for free on Beta
TestNet, registered the service on chain, and proved it is live by querying
it back. You will also have the exact steps to deploy the same service on
Mainnet, with the real cost stated plainly before you spend anything.

Every command in the Beta walkthrough was executed on 2026-12-11 against the
live Beta endpoints. Every output block is a copy of what those commands
really returned, cut down only where the label says abridged. Nothing here
is simulated. The Beta run spent no real money.

The service built here is Text Fingerprint, service ID
`text-fingerprint-v1`. It returns a deterministic SHA-256 fingerprint of any
text, with byte, character, word and line counts. Agents use fingerprints to
prove content has not changed, deduplicate documents, and check citations.
Every answer can be verified independently with `sha256sum`, so a caller
never has to trust the provider.

## How providing a service works

A Pocket service is two things. The backend is your HTTP server. The
registration is a record in Pocket chain state that names the service, its
owner, its compute units per relay, and a service card that describes how to
serve it. Suppliers stake for a service ID and run its backend behind a
RelayMiner. Gateways route application relays to those suppliers. Registering
the service is the step that makes all of that possible, and it is the step
this tutorial proves live.

```
your backend (examples/backend.py)
  GET  /v1/health        readiness probe
  POST /v1/fingerprint   {"text": "..."} -> {"sha256": "...", ...}
        ^
        |  described by
examples/card.json  (pocket-service-card/v1, validated offline)
        |
        |  published by one transaction
pocketd tx service add-service text-fingerprint-v1 "Text Fingerprint" 500
        |
        v
Pocket chain state: id, name, compute units per relay, owner, card
        |
        +--> pocketd query service show-service text-fingerprint-v1
             proves the service is live, to anyone, for free
```

Three facts shape everything below:

1. Registration costs the `add_service_fee`, charged once at creation, plus
   the transaction gas fee. On Beta and on Mainnet the fee read live on
   2026-12-11 was 1,000,000,000 upokt, which is 1,000 POKT. On Beta you pay
   it in free test POKT. On Mainnet you pay it in real POKT.
2. The service ID must be unique on the network you register on. Only the
   owner address can update the service afterwards. Check the ID is free
   before you fund anything.
3. Registration proves the service exists on chain. It does not by itself
   serve relays or earn. Earning needs suppliers staked for your service ID
   running your backend behind a RelayMiner, which is the documented next
   step at the end of this tutorial.

## Prerequisites

- Linux or macOS, Python 3.10 or newer, `curl`, and `sha256sum` (or
  `shasum -a 256` on macOS). The backend uses only the Python standard
  library.
- No wallet, no tokens, and no account to start. The Beta walkthrough
  creates a fresh testnet key and funds it from the free Beta faucet.
- For the Mainnet section only: a Pocket account holding at least 1,000 POKT
  plus enough extra for the gas fee. Read that section fully before funding
  anything.

## Part 1: Build and test the backend

The backend is `examples/backend.py` in this repo. Run it and call it:

```bash
python3 examples/backend.py            # listens on port 8080
curl -s localhost:8080/v1/health
curl -s -X POST localhost:8080/v1/fingerprint \
  -H 'Content-Type: application/json' \
  -d '{"text": "Pocket Network"}'
```

Expected result:

```json
{"status": "ok", "service": "text-fingerprint-v1"}
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

Now verify the answer without trusting the backend:

```bash
printf "Pocket Network" | sha256sum
```

```text
bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356  -
```

The hashes match. That is the design rule for a good Pocket service: make
the answer checkable. Bad input is refused, not guessed at. Sending
`{"text": 42}` returns HTTP 400 with a JSON error, and bodies over 1 MB are
refused with HTTP 413. Full output is in `evidence/02-backend-test.txt`.

## Part 2: Install pocketd and verify the checksum

The official binaries ship in the poktroll repository releases with a
`release_checksum` file. Download both and verify before you trust:

```bash
curl -sL -o pocket_linux_amd64.tar.gz \
  https://github.com/pokt-network/poktroll/releases/download/v0.1.37/pocket_linux_amd64.tar.gz
curl -sL -o release_checksum \
  https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum
grep pocket_linux_amd64.tar.gz release_checksum
echo 'e0c5d10bbfcc8cff23736a1b02b7e4066e4681f2b1d1a9596345fd8cedaa21be  pocket_linux_amd64.tar.gz' | sha256sum -c -
tar -xzf pocket_linux_amd64.tar.gz
./pocketd version
```

Expected result:

```text
pocket_linux_amd64.tar.gz: OK
0.1.37
```

Use the archive that matches your platform and its matching checksum line.
Put `pocketd` on your PATH for the rest of the tutorial. Evidence is in
`evidence/01-install-and-checksum.txt`.

## Part 3: Read the live Beta parameters and check your service ID

Before funding anything, read the registration fee from the chain itself and
confirm your service ID is free:

```bash
pocketd query service params --network=beta -o json
pocketd query service show-service text-fingerprint-v1 --network=beta -o json
```

Expected result, before registration:

```json
{
  "params": {
    "add_service_fee": {
      "denom": "upokt",
      "amount": "1000000000"
    },
    "target_num_relays": "100000"
  }
}
```

```text
rpc error: code = NotFound desc = service ID not found: "text-fingerprint-v1"
```

1,000,000,000 upokt is 1,000 POKT, because 1 POKT is 1,000,000 upokt. The
NotFound error is the answer you want: the ID is free on Beta. If the query
returns a service instead, someone owns that ID. Pick a different ID and
check again. Evidence is in `evidence/03-beta-params-and-id-check.txt`.

## Part 4: Write and validate the service card

The card is the self-describing JSON document suppliers and gateway operators
read to serve your service. It names the RPC type, the endpoints, the
healthcheck, and the resource needs. This repo's card is
`examples/card.json`. Validate it offline, before spending any gas. The chain
enforces only the card size, at most 256 KiB, and never parses the payload,
so this is the only place a malformed card gets caught before it lands on
chain:

```bash
pocketd tx service validate-card examples/card.json
```

Expected result:

```text
valid service card: pocket-service-card/v1, 1403 bytes (onchain max 262144)
```

Edit the card for your own service, then validate again. Keep the
healthcheck honest: it must be a request your backend really answers, with
the response you really return. Evidence is in
`evidence/04-card-validation.txt`.

## Part 5: Create a Beta account and fund it free

Create a fresh key. The `test` keyring backend stores keys unencrypted on
disk and is for testnet only. For anything real, use the `os` or `file`
backend, and write the mnemonic down offline when it is shown. Never commit
a mnemonic, a private key, or a keyring to a repo.

```bash
pocketd keys add provider --keyring-backend test
pocketd keys show provider -a --keyring-backend test
```

That prints your Beta address, a `pokt1...` string. Fund it from the Beta
web faucet at https://faucet.beta.pocket.network by pasting the address into
the page. The faucet config, read live on 2026-12-11, sends 100,000 test
POKT per request, at most 2 requests per address per 24 hours. The same call
the faucet page makes is:

```bash
curl -s https://faucet.beta.pocket.network/send/beta-pokt/<your-address>
pocketd query bank balances <your-address> --network=beta -o json
```

Expected result:

```json
{"result":{"code":0,"height":896438,"txhash":"3BEBEC2DE115E6582582966964B0D2175263811A4CFC8050600BB13FBB5F0E28"}}
```

```json
{
  "balances": [
    {
      "denom": "upokt",
      "amount": "100000000000"
    }
  ]
}
```

100,000,000,000 upokt is 100,000 test POKT. Your height and transaction hash
will differ. Note the `pocketd faucet fund` CLI path is intentionally
unsupported by the Pocket team, so use the web faucet. Evidence is in
`evidence/05-faucet-and-balance.txt`.

## Part 6: Register the service on Beta

One transaction registers the service. The arguments are the service ID, the
service name, and the compute units per relay. This service uses 500, a light
weight for deterministic compute, in line with other small services on Beta.
The owner can update it later.

```bash
pocketd tx service add-service text-fingerprint-v1 "Text Fingerprint" 500 \
  --card-file examples/card.json \
  --from provider --keyring-backend test \
  --network=beta \
  --gas=auto --fees=1upokt --yes -o json
```

Expected result:

```json
{"height":"0","txhash":"0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F","codespace":"","code":0,"data":"","raw_log":"","logs":[],"info":"","gas_wanted":"0","gas_used":"0","tx":null,"timestamp":"","events":[]}
```

Code 0 in sync broadcast mode means the mempool accepted the transaction. It
does not yet prove the transaction committed. That proof is the next part,
and it is the part most tutorials skip. Evidence is in
`evidence/06-registration-broadcast.txt`. The same registration is scripted
in `examples/register.sh`.

## Part 7: Prove the service is live on chain

Query the transaction, then query the service. Anyone can run these, for
free, with no key:

```bash
pocketd query tx 0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F --network=beta -o json
pocketd query service show-service text-fingerprint-v1 --network=beta -o json
pocketd query service card text-fingerprint-v1 --network=beta
pocketd query bank balances <your-address> --network=beta -o json
```

Expected result, abridged:

```json
{
  "height": "896439",
  "txhash": "0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F",
  "code": 0,
  "gas_wanted": "154294",
  "gas_used": "152487",
  "message_type": "/pocket.service.MsgAddService",
  "service_id": "text-fingerprint-v1",
  "compute_units_per_relay": "500"
}
```

```json
{
  "id": "text-fingerprint-v1",
  "name": "Text Fingerprint",
  "compute_units_per_relay": "500",
  "owner_address": "pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2",
  "card_bytes": 1403
}
```

The card query returns the full card, byte for byte the file that was
validated in Part 4. The balance after registration was 98,999,999,999 upokt.
That is the 100,000 POKT faucet grant, minus the 1,000 POKT registration
fee, minus the 1 upokt gas fee. The arithmetic matches exactly, which proves
what was charged and that nothing else was. Full output is in
`evidence/07-service-live-on-beta.txt`.

Run the whole check again any time with:

```bash
./examples/verify.sh
```

It starts the backend, checks the health and fingerprint answers against
`sha256sum`, and queries Beta to prove the service is live. Output from the
verified run is in `evidence/09-verify-script-run.txt`.

## Part 8: Deploy on Mainnet

This section is the Mainnet deployment instruction set. It was documented
and checked against live Mainnet parameters on 2026-12-11. Do the Beta
walkthrough first. Deploy on Mainnet only when your backend is ready to be
served and you accept the cost.

Step 1, recheck the fee and the ID on Mainnet. Parameters and ID ownership
can change, so never rely on a tutorial number, including this one:

```bash
pocketd query service params --network=main -o json
pocketd query service show-service text-fingerprint-v1 --network=main -o json
```

On 2026-12-11 the Mainnet fee was the same 1,000,000,000 upokt, which is
1,000 POKT, and `text-fingerprint-v1` was not found on Mainnet, so the ID
was free there too. Evidence is in `evidence/08-mainnet-params-check.txt`.
If the ID is taken when you deploy, choose a new unique ID, update the card
if it names the ID, validate the card again, and use the new ID in every
command below.

Step 2, prepare the backend for production. Run `examples/backend.py` behind
a public HTTPS endpoint with a process manager, so it restarts on failure.
Confirm `GET /v1/health` returns `{"status": "ok", ...}` from outside your
network. Suppliers and gateway operators will run this backend or point at
an endpoint you operate, and the healthcheck in your card must keep passing.

Step 3, create the owner key with a real keyring backend. Do not use the
`test` backend on Mainnet. Write the mnemonic down offline when it is shown.
Whoever holds this key owns the service and is the only address that can
update it.

```bash
pocketd keys add provider --keyring-backend os
pocketd keys show provider -a --keyring-backend os
```

Step 4, fund the owner address with at least 1,000 POKT for the fee, plus
extra POKT for gas. Budget more than the exact fee, because the gas fee you
set is paid on top of the 1,000 POKT. The Beta run set `--fees=1upokt` and
used 152,487 gas. Mainnet fee conditions can differ, so fund a buffer above
1,000 POKT and check the balance before broadcasting:

```bash
pocketd query bank balances <your-address> --network=main -o json
```

Do not proceed until the balance covers 1,000 POKT plus your gas fee.

Step 5, validate the card one last time, then broadcast the registration on
Mainnet. This is the step that spends the 1,000 real POKT:

```bash
pocketd tx service validate-card examples/card.json
pocketd tx service add-service text-fingerprint-v1 "Text Fingerprint" 500 \
  --card-file examples/card.json \
  --from provider --keyring-backend os \
  --network=main \
  --gas=auto --fees=1upokt --yes -o json
```

If the transaction is rejected for an insufficient fee, nothing is
registered. Raise `--fees`, confirm the balance still covers the fee plus
gas, and broadcast again. The scripted form refuses Mainnet unless you mean
it:

```bash
KEY=provider KEYRING_BACKEND=os CONFIRM_MAINNET=1 ./examples/register.sh main
```

Step 6, prove the Mainnet registration committed, exactly as on Beta. Save
the transaction hash from the broadcast output, then query it and the
service:

```bash
pocketd query tx <txhash> --network=main -o json
pocketd query service show-service text-fingerprint-v1 --network=main -o json
pocketd query service card text-fingerprint-v1 --network=main
pocketd query bank balances <your-address> --network=main -o json
```

You are looking for code 0 at a real block height, the service record with
your owner address and compute units per relay, the full card returned
unchanged, and a balance reduced by 1,000 POKT plus the gas fee you set. If
the transaction query shows a non-zero code, the registration did not land.
Read the error, fix the cause, and only then broadcast again.

Step 7, after registration. You own the service record. To update the name,
compute units, or card later, run the same `add-service` command from the
owner address with the new values. To hand the service to another address,
use `pocketd tx service transfer-service`. To control which suppliers may
serve it, use `pocketd tx service update-supplier-allowlist` and check the
result with `pocketd query service supplier-allowlist`.

## What registration does not do, and the next step

Registration makes your service real in Pocket chain state. It does not
serve a single relay by itself, and it does not earn by itself. For relays
to flow, suppliers must stake for your service ID and run your backend
behind a RelayMiner, and applications must be staked for the service so
gateways route their relays to those suppliers. That serving layer is the
next step after this tutorial, and it is why the card carries a healthcheck,
resource needs, and serving notes: it is the contract a supplier operator
reads before staking. Design the backend so its answers are checkable, keep
the healthcheck honest, and your service is ready for that step.

## Evidence

Every claim above traces to a numbered file in `evidence/`:

- `01-install-and-checksum.txt`: pocketd v0.1.37 tarball checksum verified.
- `02-backend-test.txt`: health, fingerprint, sha256sum cross-check, bad
  input refused.
- `03-beta-params-and-id-check.txt`: live Beta fee and free service ID.
- `04-card-validation.txt`: card validated offline, 1,403 bytes.
- `05-faucet-and-balance.txt`: faucet config, funding transaction, balance.
- `06-registration-broadcast.txt`: Beta registration broadcast, code 0.
- `07-service-live-on-beta.txt`: committed transaction, service record,
  decoded card, balance arithmetic.
- `08-mainnet-params-check.txt`: live Mainnet fee and free ID check.
- `09-verify-script-run.txt`: `examples/verify.sh` run end to end, plus the
  Mainnet guard in `examples/register.sh` refusing without confirmation.

## Sources

- https://docs.pocket.network/
- https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum
- https://faucet.beta.pocket.network
- https://sauron-rpc.beta.infra.pocket.network
