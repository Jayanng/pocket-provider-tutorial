# Part 8 continued: Publish, stake, and test relays

## Publish the endpoint and stake the supplier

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

## Stake an application and test real relays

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

---

[Previous](10-relayminer-and-production-backend.md) · [Tutorial home](../README.md) · [Next](12-gateway-audit-and-management.md)
