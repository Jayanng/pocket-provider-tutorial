#!/usr/bin/env python3
"""Check that an apis[] name is not claimed by another service card.

The Service Audit fails a duplicate API name, so check yours on the network
you will register on before you fund anything. This reads every service
card on the network with pocketd and decodes the apis[] claims. It pages
through the whole registry with --page-offset, 1000 services at a time by
default, and never reports a name free from a partial registry.

Malformed registry data fails closed with exit code 2: a service record
without an id, a card that is not valid base64 JSON, duplicate JSON
keys, an apis field that is not a list of strings, stderr on a
successful query, pagination that does not add up, or pocketd output
that is not strict UTF-8 or carries a NUL byte. Output is captured as
bytes and decoded strictly, so invalid bytes produce a clean error,
never a traceback and never a name reported free. A service with
no card at all claims nothing; those are counted and reported. The API
name itself must satisfy the same rules register.sh enforces, lowercase
kebab-case, at most 64 characters, and no tutorial placeholder token,
so this checker never reports an unregistrable name as free.

Example:
    python3 examples/check-api-name.py text-fingerprint-your-suffix-api \
      --network beta

Exit code 0 means the name is unclaimed, or claimed only by --allow-service.
Exit code 1 means another service claims it. Exit code 2 means the check
itself could not run or could not trust the registry data.
"""
import argparse
import base64
import binascii
import json
import os
import re
import subprocess
import sys

API_PATTERN = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
MAX_PAGES = 10000


class CheckError(Exception):
    """Registry data or pocketd output that must fail closed."""


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def strict_loads(text):
    return json.loads(text, object_pairs_hook=strict_object)


def fetch_page(args, offset):
    command = [
        args.pocketd,
        "query",
        "service",
        "all-services",
        f"--network={args.network}",
        "--page-limit",
        str(args.page_limit),
        "--page-offset",
        str(offset),
        "--page-count-total",
        "--dehydrated=false",
        "-o",
        "json",
    ]
    if args.node:
        command.append(f"--node={args.node}")
    try:
        result = subprocess.run(
            command, capture_output=True, timeout=180
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise CheckError(f"could not run pocketd: {exc}")
    # Capture bytes and decode strictly. Text mode would raise an
    # uncaught UnicodeDecodeError on invalid UTF-8, and lenient
    # decoding could hide a NUL byte inside otherwise valid JSON.
    for label, raw in (("stdout", result.stdout), ("stderr", result.stderr)):
        if b"\x00" in raw:
            raise CheckError(
                f"pocketd all-services {label} at page offset {offset} "
                "contains a NUL byte; refusing to trust it"
            )
    try:
        stdout = result.stdout.decode("utf-8")
        stderr = result.stderr.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise CheckError(
            f"pocketd all-services output at page offset {offset} is "
            f"not strict UTF-8 ({exc}); refusing to trust it"
        )
    if result.returncode != 0:
        detail = stderr.strip() or stdout.strip()
        raise CheckError(
            f"pocketd all-services failed at page offset {offset} "
            f"with exit {result.returncode}: {detail[:500]}"
        )
    if stderr:
        raise CheckError(
            f"pocketd all-services exited 0 at page offset {offset} "
            f"but also wrote to stderr: {stderr.strip()[:500]}"
        )
    try:
        document = strict_loads(stdout)
    except ValueError as exc:
        raise CheckError(
            f"pocketd all-services returned malformed JSON at page "
            f"offset {offset} ({exc})"
        )
    if not isinstance(document, dict):
        raise CheckError("pocketd all-services output is not a JSON object")
    services = document.get("service")
    if not isinstance(services, list):
        raise CheckError("pocketd all-services output has no service list")
    if len(services) > args.page_limit:
        raise CheckError(
            f"pocketd returned {len(services)} services for a page limit "
            f"of {args.page_limit}"
        )
    # --page-count-total was requested, so pagination metadata and a
    # valid total are required on every page. Their absence means the
    # registry cannot be proved complete, so fail closed.
    if "pagination" not in document:
        raise CheckError(
            "pocketd all-services output has no pagination object, "
            "although --page-count-total was requested"
        )
    pagination = document["pagination"]
    if not isinstance(pagination, dict):
        raise CheckError("pocketd pagination is not a JSON object")
    if "total" not in pagination:
        raise CheckError(
            "pocketd pagination has no total, although "
            "--page-count-total was requested"
        )
    raw_total = pagination["total"]
    if isinstance(raw_total, bool):
        raise CheckError(f"pagination total is not numeric: {raw_total!r}")
    if isinstance(raw_total, int):
        if len(str(abs(raw_total))) > 18:
            raise CheckError("pagination total has too many digits")
        total = raw_total
    elif isinstance(raw_total, str) and re.fullmatch(
        r"0|[1-9][0-9]*", raw_total
    ):
        if len(raw_total) > 18:
            raise CheckError("pagination total has too many digits")
        total = int(raw_total)
    else:
        raise CheckError(f"pagination total is not numeric: {raw_total!r}")
    if total < 0:
        raise CheckError(f"pagination total is negative: {total}")
    next_key = None
    next_key_present = False
    if "next_key" in pagination:
        next_key_present = True
        next_key = pagination["next_key"]
        if next_key is not None and not isinstance(next_key, str):
            raise CheckError("pagination next_key is not a string")
        if isinstance(next_key, str) and next_key:
            if any(
                char.isspace() or ord(char) < 32 or ord(char) == 127
                for char in next_key
            ):
                raise CheckError(
                    "pagination next_key contains whitespace or control "
                    "characters"
                )
            if len(next_key) > 4096 or len(next_key) % 4 != 0:
                raise CheckError(
                    "pagination next_key is not canonical base64"
                )
            try:
                decoded = base64.b64decode(next_key, validate=True)
            except (binascii.Error, ValueError):
                raise CheckError(
                    "pagination next_key is not canonical base64"
                )
            if (
                not decoded
                or base64.b64encode(decoded).decode("ascii") != next_key
            ):
                raise CheckError(
                    "pagination next_key is not canonical base64"
                )
    return services, total, next_key, next_key_present


def collect_services(args):
    services = []
    seen_ids = set()
    seen_pages = set()
    expected_total = None
    offset = 0
    pages = 0
    while True:
        pages += 1
        if pages > MAX_PAGES:
            raise CheckError(
                f"registry paging did not finish within {MAX_PAGES} pages"
            )
        page, total, next_key, next_key_present = fetch_page(args, offset)
        if expected_total is None:
            expected_total = total
        elif total != expected_total:
            raise CheckError(
                f"pagination total changed from {expected_total} to "
                f"{total} while paging"
            )
        page_ids = []
        for service in page:
            if not isinstance(service, dict):
                raise CheckError("a service record is not a JSON object")
            service_id = service.get("id")
            if not isinstance(service_id, str) or not service_id:
                raise CheckError("a service record has no non-empty id")
            page_ids.append(service_id)
        page_fingerprint = tuple(page_ids)
        if page_fingerprint and page_fingerprint in seen_pages:
            raise CheckError(
                "pocketd returned the same page twice while paging; "
                "refusing to trust a partial registry"
            )
        seen_pages.add(page_fingerprint)
        for service_id in page_ids:
            if service_id in seen_ids:
                raise CheckError(
                    f"service {service_id} appeared twice while paging; "
                    "refusing to trust a partial registry"
                )
            seen_ids.add(service_id)
        services.extend(page)
        collected = len(services)
        if collected > expected_total:
            raise CheckError(
                f"collected {collected} services but pagination total "
                f"is {expected_total}"
            )
        if collected == expected_total:
            if next_key:
                raise CheckError(
                    "pagination next_key is set although the total was "
                    "already collected"
                )
            break
        if len(page) < args.page_limit:
            if collected < expected_total:
                raise CheckError(
                    f"registry paging ended after {collected} services "
                    f"but pagination total is {expected_total}; refusing "
                    "to report from a partial registry"
                )
            break
        # A full page with more to collect: keep paging by offset.
        if next_key_present and not next_key:
            raise CheckError(
                "pagination next_key is empty although more services "
                "remain; refusing to report from a partial registry"
            )
        if not page:
            raise CheckError("registry paging returned an empty full page")
        offset += args.page_limit
    if len(services) != expected_total:
        raise CheckError(
            f"collected {len(services)} services but pagination total "
            f"is {expected_total}"
        )
    return services


def claimants_for(services, api_name):
    claimants = []
    without_card = 0
    for service in services:
        service_id = service["id"]
        if "metadata" in service:
            metadata = service["metadata"]
            if not isinstance(metadata, dict):
                raise CheckError(
                    f"service {service_id} metadata is not a JSON object"
                )
        else:
            metadata = {}
        if "card" not in metadata or metadata["card"] == "":
            # No card claims nothing. Count it so the report is honest.
            without_card += 1
            continue
        card = metadata["card"]
        if not isinstance(card, str):
            raise CheckError(f"service {service_id} card is not a string")
        try:
            raw = base64.b64decode(card, validate=True)
        except (binascii.Error, ValueError):
            raise CheckError(
                f"service {service_id} card is not valid base64"
            )
        if b"\x00" in raw:
            raise CheckError(
                f"service {service_id} card contains a NUL byte"
            )
        try:
            decoded = strict_loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as exc:
            raise CheckError(
                f"service {service_id} card does not decode to strict "
                f"JSON ({exc})"
            )
        if not isinstance(decoded, dict):
            raise CheckError(
                f"service {service_id} card is not a JSON object"
            )
        if "apis" in decoded:
            apis = decoded["apis"]
            if not isinstance(apis, list) or not all(
                isinstance(entry, str) for entry in apis
            ):
                raise CheckError(
                    f"service {service_id} card apis is not a list of "
                    "strings"
                )
            if api_name in apis:
                claimants.append(service_id)
    return claimants, without_card


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("api_name")
    parser.add_argument("--network", choices=("beta", "main"), default="beta")
    parser.add_argument(
        "--allow-service",
        default="",
        help="service ID allowed to already claim the name (your own)",
    )
    parser.add_argument(
        "--pocketd",
        default=os.environ.get("POCKETD_BIN", "pocketd"),
        help="pocketd binary (default: $POCKETD_BIN or pocketd on PATH)",
    )
    parser.add_argument(
        "--node",
        default=os.environ.get("POCKETD_NODE", ""),
        help="optional CometBFT RPC node override",
    )
    parser.add_argument(
        "--page-limit",
        type=int,
        default=1000,
        help="services per page while paging the registry (default: 1000)",
    )
    args = parser.parse_args()
    if not API_PATTERN.fullmatch(args.api_name):
        parser.error("API name must be lowercase kebab-case")
    if len(args.api_name) > 64:
        parser.error("API name must be at most 64 characters")
    if any(
        token in args.api_name
        for token in ("your-unique-suffix", "replace-with", "pokt1replace")
    ):
        parser.error(
            "API name still carries a tutorial placeholder; choose "
            "your own unique API name"
        )
    if not 1 <= args.page_limit <= 1000:
        parser.error("--page-limit must be from 1 to 1000")

    try:
        services = collect_services(args)
        claimants, without_card = claimants_for(services, args.api_name)
    except CheckError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    others = [s for s in claimants if s != args.allow_service]
    print(
        f"checked {len(services)} services on {args.network} "
        f"({without_card} without a card); "
        f"{args.api_name} claimed by: {claimants or 'nobody'}"
    )
    if others:
        print(
            f"error: {args.api_name} is already claimed by {others}. "
            "Choose a different API name.",
            file=sys.stderr,
        )
        return 1
    if claimants:
        print(
            f"ok: {args.api_name} is claimed only by "
            f"{args.allow_service} on {args.network}"
        )
    else:
        print(f"ok: {args.api_name} is free to claim on {args.network}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
