#!/usr/bin/env bash
# Fail closed if any deployment placeholder remains.
#
# Run from examples/deploy after substitution:
#   ./check-placeholders.sh
#
# Every expected deployment file must exist. The content search names
# its files explicitly and includes Caddyfile.example, so a hostname
# left as relay.your-domain.com or relay.example.org cannot pass.
# supplier-keys.example.yaml must exist but is not content-searched:
# it is the retained template for the git-ignored supplier-keys.yaml
# you create with mode 0600, so its private-key placeholder is
# expected to remain in the example file itself.
set -uo pipefail
cd "$(dirname "$0")"

EXPECTED_FILES="miner.yaml relayer.yaml redis.conf docker-compose.yaml supplier_stake_config.yaml app_stake_config.yaml pocket-ap.yaml sage-service.yaml Caddyfile.example supplier-keys.example.yaml check-placeholders.sh"
SEARCH_FILES="miner.yaml relayer.yaml redis.conf docker-compose.yaml supplier_stake_config.yaml app_stake_config.yaml pocket-ap.yaml sage-service.yaml Caddyfile.example"

for FILE in $EXPECTED_FILES; do
  if [ ! -f "$FILE" ]; then
    echo "FAIL: expected deployment file $FILE is missing" >&2
    exit 2
  fi
done

# grep exit 1 means no matches. Any other nonzero status is a check
# error, never a pass.
grep -n -i -E 'replace|example\.(org|com|net)|your-domain\.com|your-unique-suffix' -- $SEARCH_FILES
GREP_STATUS=$?
if [ "$GREP_STATUS" -eq 1 ]; then
  echo "no placeholders left"
  exit 0
fi
if [ "$GREP_STATUS" -ne 0 ]; then
  echo "FAIL: placeholder check failed with grep exit $GREP_STATUS" >&2
  exit 2
fi
echo "FAIL: placeholders remain in the lines above" >&2
exit 1
