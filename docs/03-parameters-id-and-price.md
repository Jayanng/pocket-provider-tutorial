# Part 3: Read the live parameters, check your ID, set your price

Stay in the repo root, in the shell where you set the identity variables.
Query the parameters instead of trusting any number in a tutorial,
including this one. The registration fee is a governance parameter:

```bash
pocketd query service params --network=beta -o json
pocketd query shared params --network=beta -o json
pocketd query supplier params --network=beta -o json
pocketd query application params --network=beta -o json
```

The live Beta values on 2026-12-11 (raw output in evidence 03):

```text
add_service_fee                  1000000000 upokt  (1,000 POKT)
compute_units_to_tokens_multiplier        40000
compute_unit_cost_granularity           1000000
num_blocks_per_session                       20
supplier min_stake             59500000000 upokt  (59,500 POKT)
application min_stake           1000000000 upokt  (1,000 POKT)
```

One POKT is 1,000,000 upokt. On Beta the fee is paid in free test POKT, so
this walkthrough costs nothing. Note that the registration guide says
Beta sets a lower fee than Mainnet; on 2026-12-11 both networks showed
1,000 POKT. Trust the dated query over the prose.

Check that your service ID is free. A free ID returns NotFound:

```bash
pocketd query service show-service "$SERVICE_ID" --network=beta -o json
```

Expected for your unique ID, on stderr, exit status 1:

```text
rpc error: code = NotFound desc = service ID not found: "text-fingerprint-your-unique-suffix"
```

That exact line, naming your ID, is the only result the registration
script counts as free. Any other error aborts it before anything is
broadcast. If you query `text-fingerprint-v1` instead you get the live
record, because that ID is taken. Pick a different suffix and check
again. It is also worth browsing https://explorer.pocket.network/services
for collisions before you commit. The ID is permanent.

Check your API name the same way. This reads every service card on the
network and reports who claims the name:

```bash
python3 examples/check-api-name.py "$API_NAME" --network beta
```

Expected, with the live counts on the day you run it:

```text
checked 144 services on beta (15 without a card); text-fingerprint-your-unique-suffix-api claimed by: nobody
ok: text-fingerprint-your-unique-suffix-api is free to claim on beta
```

The counts move as the registry grows. What matters is the shape: every
service counted, nobody claiming your name, then the ok line. If another
service claims it, choose a different API name now. Learning that
after registration costs an update transaction.

## Pricing, with the real distribution

Cost per relay in upokt is compute units times
`compute_units_to_tokens_multiplier`, divided by
`compute_unit_cost_granularity`. Applications pay it from stake,
suppliers earn it through settlement. Live values on 2026-12-11
(evidence 03, 08, and 12):

| Compute units | Beta cost per relay | Mainnet cost per relay |
| --- | --- | --- |
| 500 | 20 upokt (0.00002 POKT) | 100 upokt (0.0001 POKT) |
| 1,000 | 40 upokt | 200 upokt |
| 5,000 | 200 upokt | 1,000 upokt |
| 50,000 | 2,000 upokt | 10,000 upokt |

The same 500 compute units cost five times more on Mainnet, because the
Mainnet multiplier is 200,000 and Beta's is 40,000. Price for the network
you will actually serve. Per-relay fractions of an upokt are planning
figures only: relays are aggregated into a claim before settlement, and
integer rounding at claim level decides the whole upokt minted.

Where does 500 sit? Measured 2026-12-11 across every service (evidence
03): on Beta, 144 services, median 50,000 compute units, 10th percentile
500, 27 services at or below 500. On Mainnet, 282 services, median 5,000,
10th percentile 889, 18 at or below 500, none exactly at 500. So 500 is
deliberately at the low end. It fits here because the work is cheap, a
typical request is under 10 KB, and the answer is under 200 bytes. The
trade-off is real: at 0.0001 POKT per relay on Mainnet the price may be
too low to attract independent suppliers unless volume is high or you
supply the service yourself. Too high attracts no applications, too low
attracts no suppliers. If you raise the price, say why in the card.

Settlement does not pay the whole burned cost to the supplier. The live
tokenomics parameters on 2026-12-11, the same on Beta and Mainnet
(evidence 12), set `mint_ratio` to 0.975 and split each settled claim:
supplier 79 percent, block proposer 14 percent, DAO 4.5 percent, service
owner 2.5 percent, application 0. Those percentages apply to the minted
amount. At 500 compute units on Mainnet a relay burns 100 upokt from the
application and mints 97.5, split about 77.025 upokt to the supplier,
13.65 to the block proposer, about 4.3875 to the DAO, and about 2.4375
to the service owner, before any revenue share you configure. Query the
parameters again before you price:

```bash
pocketd query tokenomics params --network=main -o json
pocketd query tokenomics params --network=beta -o json
```

The Service Audit warns above the 95th percentile, 100,000 compute units
on both networks when measured. Price changes take effect at the next
session boundary, for everyone at once.

---

[Previous](02-install-pocketd.md) · [Tutorial home](../README.md) · [Next](04-generate-and-validate-the-card.md)
