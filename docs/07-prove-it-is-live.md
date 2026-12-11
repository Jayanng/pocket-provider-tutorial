# Part 7: Prove it is live

From the repo root, with `SERVICE_ID`, `CARD_FILE`, and `ADDRESS` set.
Query the record back and check every field:

```bash
pocketd query service show-service "$SERVICE_ID" --network=beta -o json
```

The record must show your ID, your name, your compute units, and your
address as `owner_address`. Then download the stored card raw and compare
it byte for byte with the file you registered:

```bash
pocketd query service card "$SERVICE_ID" --network=beta --raw > onchain-card.json
cmp "$CARD_FILE" onchain-card.json && echo "card bytes identical"
sha256sum "$CARD_FILE" onchain-card.json
# macOS: shasum -a 256 "$CARD_FILE" onchain-card.json
```

`--raw` prints the exact stored bytes. Without it, pocketd re-indents the
JSON, which proves the content but not the bytes. Silent `cmp` plus equal
SHA-256 hashes is the proof. `onchain-card.json` is git-ignored so it
cannot be committed by accident. For my service both hashes are
`9a2bec2b0ad33ae43b6f11abf6c7c242e619daa589aba4dff289bb4980587ee3`
(evidence 07).

Or run the whole proof as one command. It starts the backend on a free
port, checks the identity, health, and fingerprint probes, cross-checks
the hash independently, then checks the on-chain record and raw card
bytes:

```bash
SERVICE_ID="$SERVICE_ID" EXPECTED_OWNER="$ADDRESS" \
CARD_FILE="$CARD_FILE" ./examples/verify.sh
```

Expected final line:

```text
PASS: backend, identity, health, fingerprint, and on-chain record verified
```

With no variables set, `./examples/verify.sh` verifies my Beta service.
That is the fastest way to confirm this tutorial's claims before you
spend any effort (evidence 09, and evidence 11 from a fresh copy).

Serving it is Part 8.

---

[Previous](06-register-on-beta.md) · [Tutorial home](../README.md) · [Next](08-deploy-on-mainnet.md)
