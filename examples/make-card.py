#!/usr/bin/env python3
"""Generate a service card from examples/card.template.json.

Every placeholder must be replaced before the card is registered. The
identity probe in the generated card pins the backend to your service ID,
so the ID, the API name, and the backend SERVICE_ID must all agree.

Example:
    python3 examples/make-card.py \
      --service-id text-fingerprint-your-unique-suffix \
      --api-name text-fingerprint-your-unique-suffix-api \
      --docs-url https://example.org/text-fingerprint/docs \
      --spec-url https://example.org/text-fingerprint/openapi/v1/openapi.json \
      --operator-docs-url https://example.org/text-fingerprint/operators \
      --output build/card.json

Then validate it:
    pocketd tx service validate-card build/card.json
"""
import argparse
import datetime
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "examples" / "card.template.json"
ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,42}$")
API_PATTERN = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--service-id", required=True)
    parser.add_argument("--api-name", required=True)
    parser.add_argument("--docs-url", required=True)
    parser.add_argument("--spec-url", required=True)
    parser.add_argument("--operator-docs-url", required=True)
    parser.add_argument("--output", default="build/card.json")
    parser.add_argument(
        "--updated",
        default=datetime.date.today().isoformat(),
        help="card revision date, YYYY-MM-DD (default: today)",
    )
    args = parser.parse_args()

    if not ID_PATTERN.fullmatch(args.service_id):
        parser.error(
            "service ID must be 1 to 42 characters using letters, digits, "
            "hyphens, or underscores"
        )
    if not API_PATTERN.fullmatch(args.api_name):
        parser.error("API name must be lowercase kebab-case")
    for label, url in (
        ("docs-url", args.docs_url),
        ("spec-url", args.spec_url),
        ("operator-docs-url", args.operator_docs_url),
    ):
        if not url.startswith("https://"):
            parser.error(f"--{label} must be an https URL")

    card = json.loads(TEMPLATE.read_text(encoding="utf-8"))
    text = json.dumps(card, indent=4, sort_keys=True)
    replacements = {
        "__SERVICE_ID__": args.service_id,
        "__API_NAME__": args.api_name,
        "__DOCS_URL__": args.docs_url,
        "__SPEC_URL__": args.spec_url,
        "__OPERATOR_DOCS_URL__": args.operator_docs_url,
        "__UPDATED_DATE__": args.updated,
    }
    for placeholder, value in replacements.items():
        text = text.replace(placeholder, value)
    if "__" in text:
        print("error: unreplaced placeholder remains in the card", file=sys.stderr)
        return 1
    parsed = json.loads(text)
    if parsed["apis"] != [args.api_name]:
        print("error: generated card API name mismatch", file=sys.stderr)
        return 1
    identity = parsed["serving"]["healthcheck"][0]["expect"]["matches"]
    if identity != f"^{args.service_id}$":
        print("error: generated card identity probe mismatch", file=sys.stderr)
        return 1

    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(text + "\n", encoding="utf-8")
    size = len((text + "\n").encode("utf-8"))
    print(f"wrote {output} for {args.service_id}, {size} bytes")
    if size >= 4096:
        print(
            "warning: card is 4 KiB or larger; the Service Audit fails "
            "cards of 4 KiB or more",
            file=sys.stderr,
        )
    print(f"validate it: pocketd tx service validate-card {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
