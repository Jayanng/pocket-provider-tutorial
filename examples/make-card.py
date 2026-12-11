#!/usr/bin/env python3
"""Generate a service card from examples/card.template.json.

Every placeholder must be replaced before the card is registered. The
identity probe in the generated card pins the backend to your service ID,
so the ID, the API name, and the backend SERVICE_ID must all agree.

URLs must be public https URLs: a real hostname with a dot and an
alphabetic top level domain of at least two letters, no username or
password, no whitespace or control characters, and no quote or JSON
syntax characters. Localhost and bare https:// are refused. The
--updated value must be a real calendar date in YYYY-MM-DD form.

Example, with your own published URLs in place of the ones shown:
    python3 examples/make-card.py \
      --service-id text-fingerprint-your-unique-suffix \
      --api-name text-fingerprint-your-unique-suffix-api \
      --docs-url https://docs.your-domain.com/text-fingerprint/docs \
      --spec-url https://docs.your-domain.com/text-fingerprint/openapi/v1.0.0/openapi.json \
      --operator-docs-url https://docs.your-domain.com/text-fingerprint/operators \
      --output build/card.json

Reserved and placeholder hosts are refused: the localhost, local,
invalid, example, test, onion, and internal top level domains, and
example.com, example.org, example.net, and your-domain under any top
level domain, with any subdomain. Placeholder tokens are refused
anywhere they would make
the generated card unregistrable, in any letter case: in the service
ID, in the API name, which is also capped at 64 characters, and in
any part of a URL, path and query included. A card at or above 4 KiB is refused
unless --allow-large-card is given, because the Service Audit fails
cards of 4 KiB or more. An existing output file is refused unless
--force is given. Writes are atomic and never follow a symlink at the
output path. A symlinked parent directory is followed deliberately, so
only write through a parent directory you trust. The --updated date is
checked against the current UTC date, not the local timezone date.

Then validate it:
    pocketd tx service validate-card build/card.json
"""
import argparse
import datetime
import os
import tempfile
import json
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "examples" / "card.template.json"
ID_PATTERN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,41}$")
API_PATTERN = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
DATE_PATTERN = re.compile(r"^\d{4}-\d{2}-\d{2}$")
LABEL_PATTERN = re.compile(r"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$")
TLD_PATTERN = re.compile(r"^[a-z]{2,}$")
FORBIDDEN_URL_CHARS = set('"<>\\{}|^`')
RESERVED_TLDS = frozenset(
    {"localhost", "local", "invalid", "example", "test", "onion", "internal"}
)
RESERVED_HOSTS = (
    "example.com",
    "example.org",
    "example.net",
)
# One placeholder rule set, shared with the register.sh card gate: any
# of these, in any letter case, anywhere in a value that lands in the
# card makes the card unregistrable, so the generator refuses it first.
PLACEHOLDER_TOKENS = (
    "your-unique-suffix",
    "replace-with",
    "replace_with",
    "pokt1replace",
    "example.org",
    "example.com",
    "example.net",
)
PLACEHOLDER_TOKEN_PATTERN = re.compile(
    r"__[A-Za-z0-9_]+__|your-domain\.[a-z]{2,}|"
    + "|".join(re.escape(token) for token in PLACEHOLDER_TOKENS),
    re.IGNORECASE,
)
# Percent-decoding is repeated a bounded number of times when scanning
# for placeholders, so double or triple encoding cannot smuggle a
# placeholder past the scan, and a hostile value cannot make the scan
# loop or expand without limit. Decoding never grows the value.
MAX_PERCENT_DECODE_ROUNDS = 5


def percent_decoded_forms(value):
    forms = [value]
    current = value
    for _ in range(MAX_PERCENT_DECODE_ROUNDS):
        if "%" not in current:
            break
        decoded = unquote(current, errors="replace")
        if decoded == current:
            break
        forms.append(decoded)
        current = decoded
    return forms


def placeholder_in(value):
    for form in percent_decoded_forms(value):
        match = PLACEHOLDER_TOKEN_PATTERN.search(form)
        if match:
            return match.group(0)
    return None


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def strict_loads(text):
    return json.loads(text, object_pairs_hook=strict_object)


def validate_url(parser, label, url):
    """Refuse anything that is not a clean public https URL."""
    def refuse(reason):
        parser.error(f"--{label} {reason}: {url!r}")

    if not url or url != url.strip():
        refuse("must be an https URL with no surrounding whitespace")
    for char in url:
        if ord(char) <= 32 or ord(char) == 127:
            refuse("must not contain whitespace or control characters")
        if char in FORBIDDEN_URL_CHARS:
            refuse(f"must not contain the character {char!r}")
    placeholder = placeholder_in(url)
    if placeholder:
        refuse(
            f"still contains the placeholder {placeholder!r}; publish "
            "the page at your own public URL first"
        )
    if not url.startswith("https://"):
        refuse("must be an https URL")
    try:
        parts = urlsplit(url)
    except ValueError:
        refuse("is not a parseable URL")
    if parts.scheme != "https":
        refuse("must be an https URL")
    if not parts.netloc:
        refuse("must name a public host you control")
    if "@" in parts.netloc:
        refuse("must not contain a username or password")
    try:
        username = parts.username
        password = parts.password
        hostname = parts.hostname
        port = parts.port
    except ValueError:
        refuse("has an invalid host or port")
    if username or password:
        refuse("must not contain a username or password")
    if not hostname:
        refuse("must name a public host you control")
    if len(hostname) > 253:
        refuse("has a hostname longer than 253 characters")
    labels = hostname.split(".")
    if len(labels) < 2:
        refuse(
            "must use a public hostname with a dot and a top level "
            "domain; localhost and placeholder hosts are refused"
        )
    for label_part in labels:
        if not 1 <= len(label_part) <= 63 or not LABEL_PATTERN.fullmatch(
            label_part
        ):
            refuse(f"has an invalid hostname label {label_part!r}")
    if not TLD_PATTERN.fullmatch(labels[-1]):
        refuse("must end in an alphabetic top level domain of 2 or more letters")
    if labels[-1] in RESERVED_TLDS:
        refuse(
            f"must not use the reserved top level domain {labels[-1]!r}; "
            "publish the page at your own public hostname first"
        )
    for reserved in RESERVED_HOSTS:
        if hostname == reserved or hostname.endswith("." + reserved):
            refuse(
                f"must not use the reserved example host {reserved}; "
                "publish the page at your own public hostname first"
            )
    if len(labels) >= 2 and labels[-2] == "your-domain":
        refuse(
            "must not use the placeholder host your-domain under any "
            "top level domain; publish the page at your own public "
            "hostname first"
        )
    if port is not None and not 1 <= port <= 65535:
        refuse("has a port outside 1 to 65535")
    return url


def utc_today():
    """Current calendar date in UTC, independent of local timezone."""
    return datetime.datetime.now(datetime.timezone.utc).date()


def validate_updated(parser, value, today=None):
    if not DATE_PATTERN.fullmatch(value):
        parser.error("--updated must be a date in YYYY-MM-DD form")
    try:
        parsed = datetime.date.fromisoformat(value)
    except ValueError:
        parser.error(f"--updated is not a real calendar date: {value!r}")
    if parsed.isoformat() != value:
        parser.error("--updated must be a date in YYYY-MM-DD form")
    if parsed > (today or utc_today()):
        parser.error(
            f"--updated must not be after the current UTC date: {value!r}"
        )
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--service-id", required=True)
    parser.add_argument("--api-name", required=True)
    parser.add_argument("--docs-url", required=True)
    parser.add_argument("--spec-url", required=True)
    parser.add_argument("--operator-docs-url", required=True)
    parser.add_argument("--output", default="build/card.json")
    parser.add_argument(
        "--force",
        action="store_true",
        help="overwrite an existing output file (never follows a symlink)",
    )
    parser.add_argument(
        "--allow-large-card",
        action="store_true",
        help="write a card of 4 KiB or more, which the Service Audit fails",
    )
    parser.add_argument(
        "--updated",
        default=utc_today().isoformat(),
        help="card revision date, YYYY-MM-DD (default: current UTC date)",
    )
    args = parser.parse_args()

    if not ID_PATTERN.fullmatch(args.service_id):
        parser.error(
            "service ID must be 1 to 42 characters, start with a letter "
            "or digit, and then use letters, digits, hyphens, or "
            "underscores"
        )
    if not API_PATTERN.fullmatch(args.api_name):
        parser.error("API name must be lowercase kebab-case")
    if len(args.api_name) > 64:
        parser.error("API name must be at most 64 characters")
    placeholder = placeholder_in(args.service_id)
    if placeholder:
        parser.error(
            f"service ID still contains the placeholder "
            f"{placeholder!r}; choose your own unique ID"
        )
    placeholder = placeholder_in(args.api_name)
    if placeholder:
        parser.error(
            f"API name still contains the placeholder "
            f"{placeholder!r}; choose your own unique API name"
        )
    docs_url = validate_url(parser, "docs-url", args.docs_url)
    spec_url = validate_url(parser, "spec-url", args.spec_url)
    operator_docs_url = validate_url(
        parser, "operator-docs-url", args.operator_docs_url
    )
    updated = validate_updated(parser, args.updated)

    try:
        card = strict_loads(TEMPLATE.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"error: could not read the card template: {exc}", file=sys.stderr)
        return 1
    if not isinstance(card, dict):
        print("error: card template is not a JSON object", file=sys.stderr)
        return 1

    # Assign parsed JSON fields. Never splice caller values into raw JSON
    # text, so a value can never break out of its field.
    specs = card.get("specs")
    serving = card.get("serving")
    if (
        not isinstance(specs, list)
        or not specs
        or not isinstance(specs[0], dict)
        or not isinstance(serving, dict)
        or not isinstance(serving.get("healthcheck"), list)
    ):
        print("error: card template has an unexpected shape", file=sys.stderr)
        return 1
    identity_probes = [
        probe
        for probe in serving["healthcheck"]
        if isinstance(probe, dict)
        and isinstance(probe.get("request"), dict)
        and probe["request"].get("path") == "/v1/version"
        and isinstance(probe.get("expect"), dict)
    ]
    if len(identity_probes) != 1:
        print(
            "error: card template must carry exactly one identity probe",
            file=sys.stderr,
        )
        return 1

    card["apis"] = [args.api_name]
    card["docs"] = docs_url
    specs[0]["api"] = args.api_name
    specs[0]["url"] = spec_url
    serving["docs"] = operator_docs_url
    identity_probes[0]["expect"]["matches"] = f"^{args.service_id}$"
    card["updated"] = updated

    text = json.dumps(card, indent=4, sort_keys=True)
    leftover = placeholder_in(text)
    if leftover:
        print(
            f"error: unreplaced placeholder {leftover} remains "
            "in the card",
            file=sys.stderr,
        )
        return 1
    parsed = strict_loads(text)
    checks = (
        (parsed.get("apis"), [args.api_name], "apis"),
        (parsed.get("docs"), docs_url, "docs"),
        (parsed["specs"][0].get("api"), args.api_name, "specs[0].api"),
        (parsed["specs"][0].get("url"), spec_url, "specs[0].url"),
        (parsed["serving"].get("docs"), operator_docs_url, "serving.docs"),
        (parsed.get("updated"), updated, "updated"),
    )
    for actual, expected, field in checks:
        if actual != expected:
            print(
                f"error: generated card field {field} is {actual!r}, "
                f"expected {expected!r}",
                file=sys.stderr,
            )
            return 1
    identity = [
        probe
        for probe in parsed["serving"]["healthcheck"]
        if probe.get("request", {}).get("path") == "/v1/version"
    ]
    if identity[0]["expect"].get("matches") != f"^{args.service_id}$":
        print("error: generated card identity probe mismatch", file=sys.stderr)
        return 1

    output = Path(args.output)
    rendered = text + "\n"
    size = len(rendered.encode("utf-8"))
    if size >= 4096 and not args.allow_large_card:
        print(
            f"error: card is {size} bytes, at or above the 4 KiB "
            "Service Audit limit. Shorten the card, or pass "
            "--allow-large-card if you really mean to write it.",
            file=sys.stderr,
        )
        return 1
    if output.is_dir():
        print(f"error: output path {output} is a directory", file=sys.stderr)
        return 1
    if (output.exists() or output.is_symlink()) and not args.force:
        print(
            f"error: {output} already exists. Refusing to overwrite it; "
            "pass --force to replace it.",
            file=sys.stderr,
        )
        return 1
    # A symlinked parent directory is followed deliberately. The
    # atomic replace below protects the output path itself, not the
    # directory the caller chose to write through.
    try:
        output.parent.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(
            f"error: could not create the output directory "
            f"{output.parent}: {exc.strerror or exc}",
            file=sys.stderr,
        )
        return 1
    # Atomic write through a fresh temporary file in the same directory.
    # os.replace swaps the directory entry itself, so a symlink planted
    # at the output path is replaced, never followed to its target.
    tmp_path = None
    try:
        fd, tmp_name = tempfile.mkstemp(
            dir=str(output.parent), prefix=".card-", suffix=".tmp"
        )
        tmp_path = Path(tmp_name)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(rendered)
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, output)
        tmp_path = None
    except OSError as exc:
        print(
            f"error: could not write {output}: {exc.strerror or exc}",
            file=sys.stderr,
        )
        return 1
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink()
            except OSError:
                pass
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
