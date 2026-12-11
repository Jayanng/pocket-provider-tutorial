# The proven example, and the one thing you must change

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
  captures are in `../evidence/`.
- Mainnet numbers come from read-only parameter queries on 2026-12-11 (evidence
  08 in `../evidence/`). Query them again before you transact, governance
  can change them.

# How providing a service works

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

# Prerequisites

- Git, Bash, tar, and curl.
- Python 3.10 or newer. The backend and tools use only the standard
  library.
- `sha256sum` on Linux, or `shasum` on macOS.
- Network access to GitHub, the Pocket Beta endpoints, and the Beta
  faucet.
- A second terminal for Part 1, or a willingness to background the
  backend.

# Choose your identity first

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

---

[Tutorial home](../README.md) · [Next](01-run-the-backend.md)
