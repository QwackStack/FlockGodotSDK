#!/usr/bin/env python3
"""Reference tool for addons/flock/core/endpoints.gd.

endpoints.gd is HAND-MAINTAINED. It was seeded from the OpenAPI spec, and feature
branches add or amend entries by hand from here on. This script exists to answer
the one question that cannot be answered by reading the route:

    what response shape does this endpoint use?

Which shape a route uses does NOT follow its path. Of 92 /v1 ops, 50 are enveloped
and 42 return a root model -- and those 42 are the /v1/player/* ops *plus seventeen
others* scattered across shop, game_command, analytics and log_event. Guessing
wrong passes every enveloped fixture and fails only against a real backend, so read
the shape off the spec rather than inferring it.

Usage
-----
    python Tooling/generate_endpoints.py --show leaderboard
        Print ready-to-paste entries for every route matching a substring.

    python Tooling/generate_endpoints.py --diff
        Report where the hand-maintained file and the spec disagree. Informational
        -- hand edits are expected, so differences are not automatically wrong.

    python Tooling/generate_endpoints.py --write
        Regenerate the whole file from the spec. DESTRUCTIVE: discards hand edits.
        For resetting after a large backend change, not for routine use.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SPEC = REPO_ROOT.parent / "flock_openapi.text"
OUTPUT = REPO_ROOT / "addons" / "flock" / "core" / "endpoints.gd"

HTTP_METHODS = ("get", "post", "put", "patch", "delete")

# One row of endpoints.gd's ALL table: its method and path.
TABLE_ROW = re.compile(r'^\t"\w+": \{"method": "(\w+)", "path": "([^"]+)"')

# Routes that must never be retried automatically, even on a transient failure.
#
# The server may already have done what was asked when the response was lost, so a
# re-send does it again or reports the first send as a failure. A caller who wants
# to try again must decide that deliberately. The same set as the `"retryable": false`
# rows of endpoints.gd, whose comments say why for each.
NON_RETRYABLE = {
    # Money: a re-send can charge a player, grant funds or consume twice.
    ("POST", "/v1/shop/transaction"),
    ("POST", "/v1/game_command/add_game_funds"),
    ("POST", "/v1/player_inventory/{inventory_id}/consume"),
    ("POST", "/v1/analytics/transactions"),
    # Accounts: a re-send of a call that worked answers already registered or linked.
    ("POST", "/v1/player/register"),
    ("POST", "/v1/player/register/apple"),
    ("POST", "/v1/player/register/device"),
    ("POST", "/v1/player/register/google"),
    ("POST", "/v1/player/register/steam"),
    ("POST", "/v1/player/link/device"),
    ("POST", "/v1/player/link/email"),
    ("POST", "/v1/player/link/oauth/{provider}"),
    ("POST", "/v1/player/unlink/{provider}"),
    # Email codes: asking replaces the code before it, using one spends it.
    ("POST", "/v1/player/password/forgot"),
    ("POST", "/v1/player/password/reset"),
    ("POST", "/v1/player/email/send-verification"),
    ("POST", "/v1/player/email/verify"),
    # The server rotates both tokens as it answers.
    ("POST", "/v1/player/token/refresh"),
    # Every send creates a reminder.
    ("POST", "/v1/notification/schedule"),
}


def response_shape(operation: dict) -> str:
    """Classifies the 200 response into one of the five shapes the SDK decodes."""
    schema = (
        operation.get("responses", {})
        .get("200", {})
        .get("content", {})
        .get("application/json", {})
        .get("schema", {})
    )
    ref = schema.get("$ref", "")
    name = ref.rsplit("/", 1)[-1] if ref else ""

    if not name:
        # An inline object or array (the analytics and log_event writes declare
        # `{"type": "object", "additionalProperties": true}`) is a body at the root.
        if schema.get("type") in ("object", "array") or "properties" in schema or "items" in schema:
            return "ROOT"
        # No declared schema: an empty body is a legitimate success here.
        return "EMPTY"
    if name.startswith("GenericResponse_"):
        inner = name[len("GenericResponse_"):]
        # GenericResponse_Union_PartyDetailSchema__NoneType__ -- null is a real
        # answer ("no party", "no ban"), not a missing-result failure.
        if inner.startswith("Union_") and "NoneType" in inner:
            return "ENVELOPED_NULLABLE"
        return "ENVELOPED"
    if name.startswith("PaginationResponse_"):
        return "PAGINATED"
    return "ROOT"


def declares_bearer(operation: dict) -> bool:
    return any(
        p.get("in") == "header" and p.get("name") == "Authorization"
        for p in operation.get("parameters", [])
    )


def endpoint_key(operation_id: str, method: str, path: str, taken: set) -> str:
    """Derives a stable, readable key.

    FastAPI operation ids look like `player_auth_test_v1_player_auth_test_get`:
    the part before `_v1_` is the handler's own name, which is already the most
    readable identifier available. Fall back to the path when that is absent.
    Two routes that make the same name are told apart by the method of the one
    that comes LATER in the spec, so a new route placed before an existing one of
    the same name takes the plain name from it: compare keys by method and path,
    as --diff does for routes the spec no longer has, never by key alone.
    """
    base = operation_id.split("_v1_")[0] if "_v1_" in operation_id else ""
    if not base:
        base = path.replace("/v1/", "").replace("/", "_")
        base = base.replace("{", "by_").replace("}", "").replace("-", "_")
    if base in taken:
        base = f"{base}_{method.lower()}"
    return base


def collect(spec: dict) -> list[dict]:
    rows: list[dict] = []
    taken: set = set()
    for path, operations in spec.get("paths", {}).items():
        if not path.startswith("/v1/"):
            continue
        for method, operation in operations.items():
            if method.lower() not in HTTP_METHODS:
                continue
            verb = method.upper()
            key = endpoint_key(operation.get("operationId", ""), verb, path, taken)
            taken.add(key)
            rows.append(
                {
                    "key": key,
                    "method": verb,
                    "path": path,
                    "shape": response_shape(operation),
                    "retryable": (verb, path) not in NON_RETRYABLE,
                    "bearer": declares_bearer(operation),
                }
            )
    # Sorted so regenerating an unchanged spec produces a zero-byte diff.
    rows.sort(key=lambda r: r["key"])
    return rows


def render(rows: list[dict]) -> str:
    counts: dict = {}
    for row in rows:
        counts[row["shape"]] = counts.get(row["shape"], 0) + 1
    summary = ", ".join(f"{k} {v}" for k, v in sorted(counts.items()))

    out = [
        "class_name FlockEndpoints",
        "extends RefCounted",
        "",
        "## The API surface.",
        "##",
        "## [b]Hand-maintained.[/b] Add or amend entries here as a feature branch needs",
        "## them — this file was seeded from the OpenAPI spec, but it is edited by hand",
        "## from now on.",
        "##",
        "## [b]Read `shape` off the spec; never guess it.[/b] Which response shape a",
        "## route uses does not follow its path, so the value belongs here rather than",
        "## being decided at the call site. To look one up for a route you are adding:",
        "## [codeblock]",
        "## python Tooling/generate_endpoints.py --show /v1/your/route",
        "## [/codeblock]",
        "##",
        f"## {len(rows)} operations under `/v1` — {summary}.",
        "##",
        "## [b]`shape` is the point of this table.[/b] Which response shape a route",
        "## uses is a property of that route and does not follow the path prefix, so",
        "## reading it from here rather than guessing is what keeps the decoder honest.",
        "## Picking the wrong shape passes every fixture and fails only against a real",
        "## backend.",
        "",
        "## Payload is wrapped in `{error, response, result}`; the model is under `result`.",
        'const SHAPE_ENVELOPED := "ENVELOPED"',
        "## Enveloped, but `result` may legitimately be null (\"no party\", \"no ban\").",
        'const SHAPE_ENVELOPED_NULLABLE := "ENVELOPED_NULLABLE"',
        "## The body is the model itself, with no wrapper.",
        'const SHAPE_ROOT := "ROOT"',
        "## A pagination wrapper at the root, not inside an envelope.",
        'const SHAPE_PAGINATED := "PAGINATED"',
        "## No declared schema — an empty body is a successful response.",
        'const SHAPE_EMPTY := "EMPTY"',
        "",
        "## Every operation, keyed by a stable name.",
        "##",
        "## `retryable` is false where a re-send could apply a money mutation twice;",
        "## the retry policy must honour it even for an otherwise transient failure.",
        "## `bearer` records whether the route declares an Authorization header.",
        "const ALL := {",
    ]
    for row in rows:
        out.append(
            '\t"{key}": {{"method": "{method}", "path": "{path}", '
            '"shape": {shape}, "retryable": {retryable}, "bearer": {bearer}}},'.format(
                key=row["key"],
                method=row["method"],
                path=row["path"],
                shape="SHAPE_" + row["shape"],
                retryable="true" if row["retryable"] else "false",
                bearer="true" if row["bearer"] else "false",
            )
        )
    out += [
        "}",
        "",
        "",
        "## The endpoint registered under [param key], or an empty Dictionary when",
        "## there is none. An unknown key is a programming error, not a runtime",
        "## condition, so callers should treat an empty result as a bug.",
        "static func get_endpoint(key: String) -> Dictionary:",
        "\treturn ALL.get(key, {})",
        "",
        "",
        "static func has_endpoint(key: String) -> bool:",
        "\treturn ALL.has(key)",
        "",
        "",
        "## Fills `{placeholders}` in a path template from [param params].",
        "##",
        "## Values are percent-encoded, so a leaderboard or template name containing a",
        "## space or a slash cannot silently change which route is called.",
        "static func build_path(template: String, params: Dictionary = {}) -> String:",
        "\tvar path := template",
        "\tfor name in params:",
        "\t\tpath = path.replace(",
        '\t\t\t"{%s}" % [name], str(params[name]).uri_encode())',
        "\treturn path",
        "",
    ]
    return "\n".join(out)


def entry_line(row: dict) -> str:
    """One table entry, formatted exactly as it appears in endpoints.gd."""
    return (
        '\t"{key}": {{"method": "{method}", "path": "{path}", '
        '"shape": SHAPE_{shape}, "retryable": {retryable}, "bearer": {bearer}}},'.format(
            key=row["key"],
            method=row["method"],
            path=row["path"],
            shape=row["shape"],
            retryable="true" if row["retryable"] else "false",
            bearer="true" if row["bearer"] else "false",
        )
    )


def show(rows: list[dict], pattern: str) -> int:
    needle = pattern.lower()
    matched = [r for r in rows if needle in r["path"].lower() or needle in r["key"].lower()]
    if not matched:
        print(f"no route matches {pattern!r}", file=sys.stderr)
        return 1
    print(f"# {len(matched)} route(s) matching {pattern!r} — paste into ALL:\n")
    for row in matched:
        print(entry_line(row))
    return 0


def diff(rows: list[dict]) -> int:
    """Reports where the hand-maintained file disagrees with the spec."""
    if not OUTPUT.exists():
        print(f"{OUTPUT} does not exist yet — use --write to seed it", file=sys.stderr)
        return 1
    current = OUTPUT.read_text(encoding="utf-8")
    missing = [r for r in rows if f'"{r["key"]}":' not in current]
    stale = [r for r in rows if f'"{r["key"]}":' in current and entry_line(r).strip() not in
             (line.strip() for line in current.splitlines())]
    in_spec = {(r["method"], r["path"]) for r in rows}
    gone = [line.strip() for line in current.splitlines()
            if (found := TABLE_ROW.match(line)) and (found.group(1), found.group(2)) not in in_spec]

    if not missing and not stale and not gone:
        print(f"endpoints.gd agrees with the spec on all {len(rows)} operations")
        return 0
    if missing:
        print(f"\n{len(missing)} route(s) in the spec but not in endpoints.gd:")
        for row in missing:
            print(entry_line(row))
    if stale:
        print(f"\n{len(stale)} route(s) present but differing from the spec:")
        for row in stale:
            print(entry_line(row))
    if gone:
        print(f"\n{len(gone)} route(s) in endpoints.gd that the spec no longer has:")
        for line in gone:
            print("\t" + line)
    print("\nDifferences are informational — this file is hand-maintained.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--spec", type=Path, default=DEFAULT_SPEC)
    parser.add_argument("--show", metavar="PATTERN",
                        help="print ready-to-paste entries for routes matching PATTERN")
    parser.add_argument("--diff", action="store_true",
                        help="report where endpoints.gd and the spec disagree")
    parser.add_argument("--write", action="store_true",
                        help="regenerate the whole file (DESTRUCTIVE: discards hand edits)")
    args = parser.parse_args()

    if not args.spec.exists():
        print(f"spec not found: {args.spec}", file=sys.stderr)
        return 2

    rows = collect(json.loads(args.spec.read_text(encoding="utf-8")))

    if args.show:
        return show(rows, args.show)
    if args.diff:
        return diff(rows)
    if args.write:
        OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT.write_text(render(rows), encoding="utf-8")
        print(f"rewrote {OUTPUT.relative_to(REPO_ROOT)} — {len(rows)} operations "
              "(hand edits discarded)")
        return 0

    # No action: say what is available rather than silently overwriting a
    # hand-maintained file.
    print(f"{len(rows)} operations in the spec. endpoints.gd is hand-maintained.")
    print("  --show PATTERN   entries for a route you are adding")
    print("  --diff           where the file and the spec disagree")
    print("  --write          regenerate wholesale (discards hand edits)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
