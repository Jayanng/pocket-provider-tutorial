# Part 4: Generate and validate the metadata card

The card is the contract suppliers and gateways read. There are three
card files in this repo, and they are not interchangeable:

- `examples/card.json` is my registered Beta card, byte for byte what is
  stored on chain for `text-fingerprint-v1` (evidence 07). It is kept
  identical to the chain on purpose. Do not copy it.
- `examples/card.template.json` is the improved template your card is
  generated from, with an identity probe, a functional probe, a
  machine-readable spec link, and operator docs.
- `build/card.json` is your generated card. It is git-ignored. Changing
  a published card later takes an owner update transaction, gas only
  (Part 8).

Before generating, publish three pages at your own https URLs: human
docs, operator docs, and the machine-readable spec. `examples/openapi.json`
in this repo is the spec to publish, at a version-addressed URL you never
overwrite, for example
`https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json`.
A changed spec goes at a new version path, with the card updated to match.
Any static host works: GitHub Pages, Cloudflare Pages, Netlify, a Vercel
static deployment, or a plain server behind your domain. Then generate
the card with your real URLs in place of these:

```bash
python3 examples/make-card.py \
  --service-id "$SERVICE_ID" \
  --api-name "$API_NAME" \
  --docs-url "https://docs.your-domain.com/text-fingerprint/docs" \
  --spec-url "https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json" \
  --operator-docs-url "https://docs.your-domain.com/text-fingerprint/operators" \
  --output "$CARD_FILE"
```

The generator is strict about URLs, on purpose. It refuses anything that
is not https with a real hostname, and it refuses placeholder and
reserved hosts, including the `docs.your-domain.com` URLs above, so
replace them with your published pages. It also refuses a malformed
service ID or API name, a card of 4 KiB or more unless you pass
`--allow-large-card` (the Service Audit fails cards that size), and
overwriting an existing file unless you pass `--force`. The chain hard
limit is 256 KiB, but keep the card small and never inline the full API
specification in it.

What the generated card claims: implementation
`text-fingerprint >= 0.2.0`, maximum body 1,000,000 bytes, typical
response under 200 bytes, and three probes. Identity:
`GET /v1/version` returns your exact service ID. Readiness:
`GET /v1/health` returns ok, which the backend only does after its
self-test passes. Functional: `POST /v1/fingerprint` with the probe text
returns the known SHA-256. The 1 GB RAM and 1 GB disk figures are
conservative operator guidance for a stateless Python process, not a
measured minimum, and the typical request and response sizes describe
short text, not a benchmark. If your deployment cannot meet a claim,
change the card before registering, not after.

Validate the card:

```bash
pocketd tx service validate-card "$CARD_FILE"
```

Expected, with your byte count:

```text
✅ valid service card: pocket-service-card/v1, 3941 bytes (onchain max 262144)
```

Standalone validation catches card errors before they cost gas.
`add-service` repeats the check when you register, unless you pass
`--skip-card-validation`. Do not pass that flag. The chain stores the
card byte for byte and does not parse it, so a malformed card stays
malformed until an update replaces it. The full field reference is at
https://docs.pocket.network/services/register/.

---

[Previous](03-parameters-id-and-price.md) · [Tutorial home](../README.md) · [Next](05-create-a-beta-account.md)
