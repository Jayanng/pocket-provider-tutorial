# Part 8 continued: Gateway, Service Audit, and management

## Gateway operators, Service Audit, and listing

Gateway operators configure services manually today. Publish the SAGE
snippet in `sage-service.yaml`, with your service ID substituted, in your
operator docs: type passthrough, `rpc_types: ["rest"]`, relay timeout
30s, and health checks mirroring the card probes. Do not add a sync check
or sync allowance. This is not a blockchain service.

Run the Service Audit against Mainnet before asking for any listing. It
checks registration, a valid card under 4 KiB, API name uniqueness, the
supplier stake, an https endpoint whose rpc type matches the card,
publicly trusted TLS, at least one settled claim, content quality
including the identity and functional probes and a machine-readable spec,
and price against the 95th percentile:

```text
https://mcp.pocketmcp.network/api/audit?network=main&ids=<your-service-id>&operator=<pokt1your-operator>
```

Registering and supplying a service needs nobody's permission. Listing on
the Agentic Portal is separate and curated by the Pocket Network
Foundation. It accepts services that are new and not substantially the
same as one already listed, that are not about Pocket itself, that serve
lawful content, and that pass the Service Audit on Mainnet including a
settled claim. A listed service with no requests for more than 30 days
may be delisted. When the Service Audit passes, request the listing by email to
directors@pokt.foundation with the service ID and network, your supplier
operator address, one line on what the service does and who it is for,
and the Service Audit result. See
https://docs.pocket.network/agent-services/list-your-service/.

## Manage the service: update, transfer, allowlist

All three commands are owner-signed and cost gas only. They run from
`examples/deploy`, and `CARD_FILE` is the absolute card path set at the
start of Part 8. Re-read the live compute units before any update,
because `add-service` replaces the name and price with what you pass. A
stale price silently reprices the service. Repeat the card identity
confirmation from Register on Mainnet, safely above, so a stale Beta card
cannot be published by an update.

Update name, price, or card. Omitting `--card-file` preserves the stored
card, and there is no way to clear a card back to empty. A price change
takes effect at the next session boundary:

```bash
pocketd tx service add-service "$SERVICE_ID" "$SERVICE_NAME" "$COMPUTE_UNITS" \
  --card-file "$CARD_FILE" \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll the update to commitment as in Part 6 with `--network=main`, then
verify the record and the raw stored card:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
pocketd query service card "$SERVICE_ID" --network=main --raw > onchain-card.json
cmp "$CARD_FILE" onchain-card.json && echo "card bytes identical"
```

Transfer ownership. Replace `REPLACE_WITH_NEW_OWNER_ADDRESS` with the real
new owner address first; the token is not an address and pocketd will
refuse it. The new owner immediately gains sole right to update the
service and receives the owner's share of settlements. The transfer
cannot be reversed except by the new owner transferring it back:

```bash
pocketd tx service transfer-service "$SERVICE_ID" \
  REPLACE_WITH_NEW_OWNER_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
```

Poll it to commitment, then confirm `owner_address` is exactly the new
owner before treating the transfer as done:

```bash
pocketd query service show-service "$SERVICE_ID" --network=main -o json
```

Restrict who may supply the service. Warning first: include your own
supplier owner or operator address in the very first allowlist entry.
Once the list is non-empty, unlisted suppliers are on the path to
deactivation for the service, including yours if you forgot it. Replace
the `REPLACE_WITH_SUPPLIER_ONE_ADDRESS` and
`REPLACE_WITH_SUPPLIER_TWO_ADDRESS` tokens with real addresses. Entries
are supplier owner or operator addresses in canonical lowercase bech32,
at most 100 combined across `--add` and `--remove` in one update. New
stakes by unlisted suppliers are rejected at once. Already-staked
unlisted suppliers are deactivated at the second session start after the
first entry is added to an open service, so finish the list within the
current session, and at the next session start after a later removal.
Current sessions are never affected. (Timing and cap from the pocketd
v0.1.37 `update-supplier-allowlist --help` text, checked 2026-12-11.)

```bash
pocketd tx service update-supplier-allowlist "$SERVICE_ID" \
  --add REPLACE_WITH_SUPPLIER_ONE_ADDRESS,REPLACE_WITH_SUPPLIER_TWO_ADDRESS \
  --from "$OWNER_KEY" --keyring-backend "$KEYRING_BACKEND" \
  --home "$MAIN_HOME" --network=main \
  --gas=auto --gas-prices=1upokt --gas-adjustment=1.5 -o json
pocketd query service supplier-allowlist "$SERVICE_ID" --network=main -o json
```

Poll the allowlist transaction to commitment as in Part 6 with
`--network=main` before that query, then confirm the list contains
exactly the addresses you meant, including your own supplier. Use
`--remove` with the same shape to take suppliers off. An empty allowlist
means any supplier may serve the service, the right default for a public
service.

---

[Previous](11-publish-stake-and-test-relays.md) · [Tutorial home](../README.md) · [Next](13-evidence-and-sources.md)
