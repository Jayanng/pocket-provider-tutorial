#!/usr/bin/env python3
"""Check that an apis[] name is not claimed by another service card.

The Service Audit fails a duplicate API name, so check yours on the network
you will register on before you fund anything. This reads every service
card on the network with pocketd and decodes the apis[] claims.

Example:
    python3 examples/check-api-name.py text-fingerprint-your-suffix-api \
      --network beta

Exit code 0 means the name is unclaimed, or claimed only by --allow-service.
Exit code 1 means another service claims it. Exit code 2 means the check
itself could not run.
"""
import argparse
import base64
import json
import os
import subprocess
import sys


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
    args = parser.parse_args()

    command = [
        args.pocketd,
        "query",
        "service",
        "all-services",
        f"--network={args.network}",
        "--page-limit",
        "1000",
        "--dehydrated=false",
        "-o",
        "json",
    ]
    if args.node:
        command.append(f"--node={args.node}")
    try:
        result = subprocess.run(
            command, capture_output=True, text=True, timeout=180
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(f"error: could not run pocketd: {exc}", file=sys.stderr)
        return 2
    if result.returncode != 0:
        print(result.stderr.strip(), file=sys.stderr)
        return 2
    try:
        services = json.loads(result.stdout)["service"]
    except (ValueError, KeyError, TypeError):
        print("error: unexpected pocketd output", file=sys.stderr)
        return 2

    claimants = []
    for service in services:
        card = (service.get("metadata") or {}).get("card")
        if not card:
            continue
        try:
            decoded = json.loads(base64.b64decode(card))
        except (ValueError, TypeError):
            continue
        if args.api_name in (decoded.get("apis") or []):
            claimants.append(service["id"])

    others = [s for s in claimants if s != args.allow_service]
    print(
        f"checked {len(services)} services on {args.network}; "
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
