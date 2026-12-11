# Become a Pocket service provider

Register your own service on Pocket and prove it is live on chain.

Most tutorials teach you how to call a Pocket service. This one goes
the other way. You build a small API, register it on the Beta TestNet
for free, prove the registration on chain, then follow the full
Mainnet deployment path with the real costs stated up front.

The example service is Text Fingerprint. POST a text, get back its
SHA-256 fingerprint and a few simple counts:

```json
{"sha256": "bd4adfc71b3e3b46204a5cc270a41b459c9bd868ae91f04dfcefc17708779356", "bytes": 14, "characters": 14, "words": 2, "lines": 1}
```

Anyone can check that answer with `sha256sum`, without trusting the
backend. Cheap to run, easy to verify. A good first service.

## The proven example

I ran the whole Beta path myself on 2026-12-11, with free test POKT.

| | |
| --- | --- |
| Service | `text-fingerprint-v1` on Pocket Beta TestNet |
| Owner | `pokt1zylcxy58h27rt6dpwhwlw227q34xlzjwftphv2` |
| Price | 500 compute units per relay |
| Registration tx | `0E1B85D5B6812F01857176791C4016E33AE7F7CB7648119A1C9B5AC0743B5C0F` |
| Result | Committed, code 0, Beta height 896439 |

That service ID is taken, because it is mine. You pick your own unique
ID and use it everywhere. The tutorial threads one variable,
`SERVICE_ID`, through every step so the pieces cannot drift apart.

Query them again before you transact. Governance can change them.

## Start here

```bash
git clone https://github.com/Jayanng/pocket-provider-tutorial.git
cd pocket-provider-tutorial
./examples/verify.sh
```

That last command checks my live Beta service end to end: backend,
identity, health, fingerprint, and the on-chain record. If it passes,
the claims in this tutorial are real. Then start at
[Before you start](docs/00-before-you-start.md) and work through the
parts in order.

## Prerequisites

- Git, Bash, tar, and curl
- Python 3.10 or newer, standard library only
- `sha256sum` on Linux, or `shasum` on macOS
- Network access to GitHub, the Pocket Beta endpoints, and the
  [Beta faucet](https://faucet.beta.pocket.network)
- A second terminal, or comfort running the backend in the background

## The tutorial

Free on Beta first. Real money only when you choose Mainnet.

| Part | What you do |
| --- | --- |
| [Before you start](docs/00-before-you-start.md) | How providing a service works, and choosing your identity |
| [1. Run the backend](docs/01-run-the-backend.md) | Start the API and check its answers yourself |
| [2. Install pocketd](docs/02-install-pocketd.md) | Verified download, checksum checked |
| [3. Parameters, ID, and price](docs/03-parameters-id-and-price.md) | Read live parameters, claim a free ID, set your price |
| [4. Generate and validate the card](docs/04-generate-and-validate-the-card.md) | The metadata card suppliers and gateways read |
| [5. Create a Beta account](docs/05-create-a-beta-account.md) | Dedicated keys, funded free from the faucet |
| [6. Register on Beta](docs/06-register-on-beta.md) | One fail-closed command, then commitment polling |
| [7. Prove it is live](docs/07-prove-it-is-live.md) | Query the record back, compare the card byte for byte |
| [8. Deploy on Mainnet](docs/08-deploy-on-mainnet.md) | Rehearse serving on Beta, then the real costs |
| [8b. Accounts and registration](docs/09-mainnet-accounts-and-registration.md) | Key placement, funding, safe registration |
| [8c. RelayMiner and backend](docs/10-relayminer-and-production-backend.md) | HA RelayMiner, Redis, production backend |
| [8d. Publish, stake, test](docs/11-publish-stake-and-test-relays.md) | TLS endpoint, supplier stake, real relay tests |
| [8e. Gateway and management](docs/12-gateway-audit-and-management.md) | Service Audit, listing, update, transfer, allowlist |
| [Evidence and sources](docs/13-evidence-and-sources.md) | What was run, what came back, and where to read more |

## Costs at a glance

Beta is free. Mainnet figures are live parameters from 2026-12-11.
Full detail in [Part 8](docs/08-deploy-on-mainnet.md).

| Item | Amount | Kind |
| --- | --- | --- |
| Beta registration | 1,000 test POKT | Free, from the faucet |
| Mainnet registration | 1,000 POKT plus gas | Spent, once |
| Supplier stake | 59,500 POKT | Locked as stake, not a fee |
| Application stake for relay tests | 1,000 POKT | Locked; your relays burn from it |
| Operator balance | Hold 10 POKT | Claim and proof fees |
| Infrastructure | Your hosting bill | Backend, RelayMiner, Redis, TLS |

That is the large number, and the tutorial says so plainly.

## Proof

Numbered captures live in [`evidence/`](evidence/): install and
checksum, backend tests, live parameters, card validation, faucet
funding, the registration broadcast, the live service query with raw
card byte comparison, Mainnet parameters, the verify run, the test
suite, a clean reproduction from a fresh clone, pricing, and deploy
config validation. No mnemonics or private keys anywhere.

Run the tests yourself:

```bash
python3 -m unittest discover -s tests -v
bash tests/test_scripts.sh
./examples/verify.sh
```

The first two need no network and no pocketd. The third queries the
live Beta service. CI runs the backend and script tests on Ubuntu and
macOS across Python 3.10 and 3.12.

## Sources

- [Register a Service](https://docs.pocket.network/services/register/)
- [Deploy a Service](https://docs.pocket.network/services/deploy/)
- [Service Management](https://docs.pocket.network/services/management)
- [Explorer services](https://explorer.pocket.network/services) and
  [parameters](https://explorer.pocket.network/params)
- [Beta faucet](https://faucet.beta.pocket.network)

More in [Evidence and sources](docs/13-evidence-and-sources.md).

## License

MIT. See [LICENSE](LICENSE).
