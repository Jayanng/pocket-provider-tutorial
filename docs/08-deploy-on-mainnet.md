# Part 8: Deploy on Mainnet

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

## Rehearse serving on Beta first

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

## What Mainnet deployment really costs

Live Mainnet parameters on 2026-12-11 (evidence 08 in `../evidence/`). Query them again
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

---

[Previous](07-prove-it-is-live.md) · [Tutorial home](../README.md) · [Next](09-mainnet-accounts-and-registration.md)
