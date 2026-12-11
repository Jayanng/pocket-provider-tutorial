# Evidence

The captures in `../evidence/` are the sanitized test results behind the
claims above: commands, dates, exit statuses, and raw output, with no
mnemonics or private keys anywhere.

- `evidence/01-install-and-checksum.txt`: release checksums, archive
  verification, binary version.
- `evidence/02-backend-test.txt`: backend probes and the test suite.
- `evidence/03-beta-params-and-id-check.txt`: live Beta parameters, the
  taken ID, the API name check, the compute-unit distribution.
- `evidence/04-card-validation.txt`: card generation and validation,
  placeholder refusal, card sizes.
- `evidence/05-faucet-and-balance.txt`: faucet grant and balance.
- `evidence/06-registration-broadcast.txt`: the registration broadcast.
- `evidence/07-service-live.txt`: on-chain record and raw card proof.
- `evidence/08-mainnet-params.txt`: live Mainnet parameters, read only.
- `evidence/09-verify-script-run.txt`: `verify.sh` against the live Beta
  service.
- `evidence/10-script-guard-tests.txt`: the script guard suite, run
  against a fake pocketd so nothing broadcasts.
- `evidence/11-clean-reproduction.txt`: tests and live verification from
  a fresh clone.
- `evidence/12-pricing.txt`: cost-per-relay arithmetic and the settlement
  distribution.
- `evidence/13-deploy-config-validation.txt`: miner and relayer config
  validation with the v0.1.6 binary.

Run the tests yourself:

```bash
python3 -m unittest discover -s tests -v
bash tests/test_scripts.sh
./examples/verify.sh
```

The first two need no network and no pocketd. The third queries the live
Beta service and fails, rather than skipping, if pocketd is missing. CI
runs the backend and script tests on Ubuntu and macOS across Python 3.10
and 3.12.

# Sources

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

---

[Previous](12-gateway-audit-and-management.md) · [Tutorial home](../README.md)
