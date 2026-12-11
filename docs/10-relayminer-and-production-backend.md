# Part 8 continued: RelayMiner and the production backend

## Install HA RelayMiner and Redis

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

## Run the backend for production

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

---

[Previous](09-mainnet-accounts-and-registration.md) · [Tutorial home](../README.md) · [Next](11-publish-stake-and-test-relays.md)
