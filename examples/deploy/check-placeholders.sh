#!/usr/bin/env bash
# Fail closed if any deployment placeholder remains, if a public
# endpoint is localhost, reserved, or a raw IP address, or if the
# files do not carry the current values from the environment.
#
# Run the docs/10-relayminer-and-production-backend.md preparation first, from the repo root, with
# OWNER_ADDRESS, OPERATOR_ADDRESS, SERVICE_ID, and RELAY_HOSTNAME set.
# Preparation substitutes those values and runs this check. To run the
# check again by hand, start from examples/deploy (or
# examples/deploy-beta for the Beta rehearsal):
#   ./check-placeholders.sh
#
# Every expected deployment file must exist. The content search names
# its files explicitly and includes Caddyfile.example, plus Caddyfile
# and supplier-keys.yaml when they exist, so a stale hostname or a
# placeholder key cannot hide in either. supplier-keys.example.yaml
# must exist but is not content-searched: it is the retained template
# for the git-ignored supplier-keys.yaml you create with mode 0600, so
# its private-key placeholder is expected to remain in the example
# file itself. The real supplier-keys.yaml, when present, is searched
# and validated: it must hold one or more distinct 64 hex character
# keys and nothing else. Key values are never printed.
#
# Only actual placeholder tokens are refused, so a valid value that
# merely contains the word replacement, such as a service ID naming a
# replacement reader or a relay hostname under a replacement domain,
# passes. Public endpoints, the supplier stake publicly exposed URL
# and the Caddy site hostname, must be public hostnames: localhost,
# reserved top level domains including arpa and alt, placeholder
# hosts, and raw IP addresses are refused. Internal loopback and
# compose-network addresses elsewhere in the configs are not public
# endpoints and are not refused.
#
# When SERVICE_ID, OWNER_ADDRESS, OPERATOR_ADDRESS, or RELAY_HOSTNAME
# is set in the environment, the files that must carry that value are
# checked for it, so rerunning preparation with new values over files
# prepared with old values refuses instead of passing over stale
# values.
set -uo pipefail
cd "$(dirname "$0")"

EXPECTED_FILES="miner.yaml relayer.yaml redis.conf docker-compose.yaml supplier_stake_config.yaml app_stake_config.yaml pocket-ap.yaml sage-service.yaml Caddyfile.example supplier-keys.example.yaml check-placeholders.sh"
SEARCH_FILES="miner.yaml relayer.yaml redis.conf docker-compose.yaml supplier_stake_config.yaml app_stake_config.yaml pocket-ap.yaml sage-service.yaml Caddyfile.example"
if [ -f Caddyfile ]; then
  SEARCH_FILES="$SEARCH_FILES Caddyfile"
fi
if [ -f supplier-keys.yaml ]; then
  SEARCH_FILES="$SEARCH_FILES supplier-keys.yaml"
fi

for FILE in $EXPECTED_FILES; do
  if [ ! -f "$FILE" ]; then
    echo "FAIL: expected deployment file $FILE is missing" >&2
    exit 2
  fi
done

# grep exit 1 means no matches. Any other nonzero status is a check
# error, never a pass. The pattern names actual placeholder tokens
# only, never the bare word replace.
grep -n -i -E 'REPLACE_WITH_|replace-with|__[A-Za-z0-9_]+__|your-unique-suffix|your-domain\.[a-z]{2,}|example\.(org|com|net)|pokt1replace' -- $SEARCH_FILES
GREP_STATUS=$?
if [ "$GREP_STATUS" -ne 1 ]; then
  if [ "$GREP_STATUS" -eq 0 ]; then
    echo "FAIL: placeholders remain in the lines above" >&2
    exit 1
  fi
  echo "FAIL: placeholder check failed with grep exit $GREP_STATUS" >&2
  exit 2
fi

# Endpoint, supplier-keys, stale-value, and strict encoding checks.
# SEARCH_FILES is passed as arguments, never through the environment,
# and every file is read as bytes and decoded strictly, so a NUL byte
# or invalid UTF-8 fails closed instead of being silently dropped.
python3 -I - $SEARCH_FILES <<'PYEOF'
import ipaddress
import os
import re
import sys
from pathlib import Path

search_files = sys.argv[1:]
texts = {}
for name in search_files:
    try:
        raw = Path(name).read_bytes()
    except OSError as exc:
        print(f"FAIL: could not read {name}: {exc}", file=sys.stderr)
        raise SystemExit(2)
    if b"\x00" in raw:
        print(f"FAIL: {name} contains a NUL byte", file=sys.stderr)
        raise SystemExit(2)
    try:
        texts[name] = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        print(f"FAIL: {name} is not strict UTF-8 ({exc})", file=sys.stderr)
        raise SystemExit(2)

problems = []
RESERVED_TLDS = {
    "localhost", "local", "invalid", "example", "test", "onion",
    "internal", "arpa", "alt", "home", "corp", "lan",
}
RESERVED_HOSTS = ("example.com", "example.org", "example.net")
LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\Z")


def check_public_host(label, host):
    host = host.strip().strip('"').strip("'").rstrip(".").lower()
    if not host:
        problems.append(f"{label} has no hostname")
        return
    if host.startswith("[") or host.endswith("]"):
        problems.append(
            f"{label} endpoint {host} is a raw IP address; use your "
            "own public hostname"
        )
        return
    try:
        ipaddress.ip_address(host)
    except ValueError:
        pass
    else:
        problems.append(
            f"{label} endpoint {host} is a raw IP address; use your "
            "own public hostname"
        )
        return
    labels = host.split(".")
    if host == "localhost" or host.endswith(".localhost"):
        problems.append(
            f"{label} endpoint {host} is localhost; use your own "
            "public hostname"
        )
        return
    if len(labels) < 2 or not re.fullmatch(r"[a-z]{2,}", labels[-1]):
        problems.append(
            f"{label} endpoint {host} is not a public hostname with "
            "a dot and an alphabetic top level domain"
        )
        return
    if labels[-1] in RESERVED_TLDS:
        problems.append(
            f"{label} endpoint {host} uses the reserved top level "
            f"domain {labels[-1]}; use your own public hostname"
        )
        return
    if any(
        host == reserved or host.endswith("." + reserved)
        for reserved in RESERVED_HOSTS
    ) or "your-domain" in labels:
        problems.append(
            f"{label} endpoint {host} is a placeholder host; use "
            "your own public hostname"
        )
        return
    if len(host) > 253 or any(
        not 1 <= len(part) <= 63 or not LABEL.fullmatch(part)
        for part in labels
    ):
        problems.append(f"{label} endpoint {host} is not a valid hostname")


# Supplier stake public endpoint or endpoints.
stake_text = texts.get("supplier_stake_config.yaml", "")
stake_urls = re.findall(
    r"publicly_exposed_url:\s*(\S+)", stake_text
)
if not stake_urls:
    problems.append(
        "supplier_stake_config.yaml has no publicly_exposed_url"
    )
for url in stake_urls:
    url = url.strip('"').strip("'")
    if not url.startswith("https://"):
        problems.append(
            f"supplier_stake_config.yaml publicly_exposed_url {url} "
            "must be an https URL on your own public hostname"
        )
        continue
    host = url[len("https://"):].split("/", 1)[0].split("?", 1)[0]
    host = host.rsplit("@", 1)[-1]
    if host.startswith("["):
        check_public_host("supplier_stake_config.yaml", host)
    else:
        check_public_host(
            "supplier_stake_config.yaml", host.split(":", 1)[0]
        )

# Caddy site hostname or hostnames, in the example and in a real
# Caddyfile when one exists.
for name in ("Caddyfile.example", "Caddyfile"):
    if name not in texts:
        continue
    sites = []
    for line in texts[name].splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped.endswith("{"):
            sites.extend(
                part.strip()
                for part in stripped[:-1].split(",")
                if part.strip()
            )
    if not sites:
        problems.append(f"{name} has no site hostname block")
    for site in sites:
        host = site
        if "://" in host:
            host = host.split("://", 1)[1]
        host = host.split("/", 1)[0].rsplit("@", 1)[-1]
        if host.startswith("["):
            check_public_host(name, host)
        else:
            check_public_host(name, host.split(":", 1)[0])

# The real supplier keys file, when present, must hold only distinct
# 64 hex character keys under a keys list. Values are never printed.
if "supplier-keys.yaml" in texts:
    keys = []
    saw_keys = False
    for line in texts["supplier-keys.yaml"].splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped == "keys:":
            saw_keys = True
            continue
        match = re.fullmatch(r'-\s*"?([0-9a-fA-F]{64})"?', stripped)
        if match and saw_keys:
            keys.append(match.group(1).lower())
            continue
        problems.append(
            "supplier-keys.yaml must contain only a keys list of "
            "64 hex character operator keys; fix it and check again"
        )
        break
    else:
        if not saw_keys or not keys:
            problems.append(
                "supplier-keys.yaml has no operator key; create it "
                "from the example shape with your operator key"
            )
        elif len(set(keys)) != len(keys):
            problems.append(
                "supplier-keys.yaml repeats an operator key; keep "
                "each key once"
            )

# Stale-value assertions for whichever current values are set.
assertions = (
    ("SERVICE_ID", (
        "relayer.yaml", "supplier_stake_config.yaml",
        "app_stake_config.yaml", "pocket-ap.yaml", "sage-service.yaml",
    )),
    ("OWNER_ADDRESS", ("supplier_stake_config.yaml",)),
    ("OPERATOR_ADDRESS", ("supplier_stake_config.yaml",)),
    ("RELAY_HOSTNAME", (
        "supplier_stake_config.yaml", "Caddyfile.example",
    ) + (("Caddyfile",) if "Caddyfile" in texts else ())),
)
for name, files in assertions:
    if name not in os.environ:
        continue
    value = os.environ[name]
    if not value:
        problems.append(
            f"{name} is set but empty; set it to the current value "
            "or unset it"
        )
        continue
    for filename in files:
        text = texts.get(filename, "")
        if name == "OWNER_ADDRESS":
            present = re.search(
                r"^owner_address:\s*" + re.escape(value) + r"\s*$",
                text,
                re.MULTILINE,
            )
        elif name == "OPERATOR_ADDRESS":
            present = re.search(
                r"^operator_address:\s*" + re.escape(value) + r"\s*$",
                text,
                re.MULTILINE,
            )
        else:
            present = value in text
        if not present:
            problems.append(
                f"{filename} does not contain the current {name} "
                f"value {value}; it still carries a stale value. "
                "Restore the deploy files from git or start from a "
                "fresh copy, then run the docs/10-relayminer-and-production-backend.md preparation "
                "once with the new values"
            )

if problems:
    for problem in problems:
        print(f"FAIL: {problem}", file=sys.stderr)
    raise SystemExit(1)
PYEOF
PYTHON_STATUS=$?
if [ "$PYTHON_STATUS" -ne 0 ]; then
  exit "$PYTHON_STATUS"
fi
echo "no placeholders left"
exit 0
