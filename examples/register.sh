#!/usr/bin/env bash
# Register the Text Fingerprint service.
#
# Beta (free, test POKT):
#   KEY=provider ./examples/register.sh beta
#
# Mainnet (REAL money: 1,000 POKT add_service_fee plus gas):
#   KEY=provider CONFIRM_MAINNET=1 ./examples/register.sh main
#
# The key must already exist in your pocketd keyring and hold enough POKT
# for the fee plus gas. Set KEYRING_BACKEND and POCKETD_HOME if you do not
# use the defaults. Set SERVICE_ID to register under a different ID.
set -euo pipefail
cd "$(dirname "$0")/.."

NETWORK="${1:-beta}"
KEY="${KEY:-provider}"
SERVICE_ID="${SERVICE_ID:-text-fingerprint-v1}"
KEYRING_BACKEND="${KEYRING_BACKEND:-test}"
HOME_FLAG=()
if [ -n "${POCKETD_HOME:-}" ]; then HOME_FLAG=(--home "$POCKETD_HOME"); fi
NODE_FLAG=()
if [ -n "${POCKETD_NODE:-}" ]; then NODE_FLAG=(--node "$POCKETD_NODE"); fi

if [ "$NETWORK" = "main" ] && [ "${CONFIRM_MAINNET:-}" != "1" ]; then
  echo "Refusing: Mainnet registration costs 1,000 real POKT plus gas."
  echo "Re-run with CONFIRM_MAINNET=1 only when you mean it."
  exit 1
fi
if [ "$NETWORK" != "beta" ] && [ "$NETWORK" != "main" ]; then
  echo "Usage: $0 [beta|main]"
  exit 1
fi

pocketd tx service validate-card examples/card.json
pocketd tx service add-service "$SERVICE_ID" "Text Fingerprint" 500 \
  --card-file examples/card.json \
  --from "$KEY" --keyring-backend "$KEYRING_BACKEND" "${HOME_FLAG[@]}" \
  --network="$NETWORK" "${NODE_FLAG[@]}" \
  --gas=auto --fees=1upokt --yes -o json
echo "Broadcast accepted. Prove it committed with:"
echo "  pocketd query service show-service $SERVICE_ID --network=$NETWORK -o json"
