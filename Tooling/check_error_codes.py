#!/usr/bin/env python3
"""Every error code a route this SDK calls can send has a hint in FlockErrorHints, and every server code
with a hint has its named constant on FlockError (`multiplayer.session_full` is MULTIPLAYER_SESSION_FULL).

A code with no hint is not an error anywhere: the failure still carries its code, and the hint falls
back to "this version has no advice for the code", so a game that meets a new code reads a shrug and
nothing turns red. Only a diff against what the server sends can see that, so this check runs on every
pull request against `Tooling/wire_error_codes.txt`, the checked-in list of codes and the routes that
send them (CI has neither the backend nor its spec).

    python Tooling/check_error_codes.py
        CI's check: every code a called route can send has a hint, unless the list says why this SDK
        never receives it.

    python Tooling/check_error_codes.py --spec ../flock_openapi.text
        Also compares the list's [documented] section with a spec (a file, or the live
        http://localhost:8001/openapi.json saved to one). Fails on any difference.

    python Tooling/check_error_codes.py --spec ../flock_openapi.text --write
        Rewrites the [documented] section from the spec. Review the diff: each new code on a route this
        SDK calls then needs a hint, and the plain check says which.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from generate_endpoints import HTTP_METHODS  # noqa: E402  (one list of what counts as a spec method)

REPO_ROOT = Path(__file__).resolve().parent.parent
CODES_FILE = REPO_ROOT / "Tooling" / "wire_error_codes.txt"
HINTS_FILE = REPO_ROOT / "addons" / "flock" / "core" / "error_hints.gd"
ERRORS_FILE = REPO_ROOT / "addons" / "flock" / "core" / "errors.gd"
ENDPOINTS_FILE = REPO_ROOT / "addons" / "flock" / "core" / "endpoints.gd"
SOURCE_DIR = REPO_ROOT / "addons" / "flock"

DOCUMENTED = "[documented]"
UNDOCUMENTED = "[undocumented]"
NOT_RECEIVED = "[not received by this SDK]"
SECTIONS = (DOCUMENTED, UNDOCUMENTED, NOT_RECEIVED)
EVERY_ROUTE = "*"
# A code is `<feature>.<name>` in lowercase words that may carry digits, or a quota code in capitals
# (`API_CALLS_LIMIT_EXCEEDED`), which the server sends from its plan limits.
CODE_TEXT = r"(?:[a-z0-9_]+\.[a-z0-9_]+|[A-Z][A-Z0-9_]+)"
CODE = re.compile(f"^{CODE_TEXT}$")


def read_codes_file(text: str) -> dict[str, dict[str, str]]:
    """Section -> {code: rest of the line}. A line starting with `#` is a comment; a reason may hold `#`."""
    sections: dict[str, dict[str, str]] = {s: {} for s in SECTIONS}
    section = None
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("["):
            if line not in sections:
                raise ValueError(f"line {number}: unknown section {line}")
            section = line
            continue
        if section is None:
            raise ValueError(f"line {number}: a code before any section")
        code, _, rest = line.partition(" ")
        if not CODE.match(code) or not rest.strip():
            raise ValueError(f"line {number}: expected '<code> <routes or reason>', got {raw!r}")
        if code in sections[section]:
            raise ValueError(f"line {number}: {code} listed twice in {section}")
        sections[section][code] = rest.strip()
    return sections


def routes_of(rest: str) -> set[str]:
    return {r.strip() for r in rest.split(",") if r.strip()}


def read_hinted(text: str) -> set[str]:
    # Every entry is written `\t"code":` at the start of its line, the text on the lines after it.
    return set(re.findall(rf'^\t"({CODE_TEXT})":', text, re.M))


def read_endpoints(text: str) -> dict[str, str]:
    """Endpoint name -> "METHOD /path"."""
    rows = {}
    # A path carries `{id}` braces, so the row is read to the end of its line, not to the first `}`.
    for name, body in re.findall(r'^\t"([a-z_0-9]+)":\s*\{(.*)\},?[ \t]*(?:#.*)?$', text, re.M):
        method = re.search(r'"method":\s*"(\w+)"', body)
        path = re.search(r'"path":\s*"([^"]+)"', body)
        if method and path:
            rows[name] = f"{method.group(1)} {path.group(1)}"
    return rows


def read_called(sources: dict[str, str], endpoint_names) -> set[str]:
    """The endpoint names the addon writes as a string anywhere outside the table itself.

    Providers name an endpoint in several ways (`_send("x"`, `_post("x"`, a name picked into a variable,
    a name passed on to a helper), so a call pattern misses some. A quoted name is matched whole, so
    `"get_shop"` is not `"get_shops"`; a stray string that happens to equal a name only asks for more hints.
    """
    names = set(endpoint_names)
    called = set()
    for path, text in sources.items():
        if Path(path).name != ENDPOINTS_FILE.name:
            called.update(n for n in re.findall(r'"([a-z_0-9]+)"', text) if n in names)
    return called


def check(codes_text: str, hints_text: str, endpoints_text: str, sources: dict[str, str]) -> list[str]:
    """Each line is one failure, saying what is wrong and how to fix it. Empty when all is well."""
    try:
        sections = read_codes_file(codes_text)
    except ValueError as e:
        return [f"{CODES_FILE.name}: {e}"]
    endpoints = read_endpoints(endpoints_text)
    if not endpoints:
        return [f"No endpoint read from {ENDPOINTS_FILE.name}. Rows are written "
                '`\t"name": {"method": ..., "path": ...},` one per line; if that changed, update this check with it.']
    called = read_called(sources, endpoints)
    if not called:
        return ["No endpoint name read from the addon's scripts. If providers stopped naming endpoints "
                "as strings, update read_called() with how they do it now."]
    failures = []
    called_routes = {endpoints[n] for n in called}
    hinted = read_hinted(hints_text)
    not_received = sections[NOT_RECEIVED]
    sent = {code: routes_of(rest) for code, rest in sections[DOCUMENTED].items()}
    for code, rest in sections[UNDOCUMENTED].items():
        sent.setdefault(code, set()).update(routes_of(rest))

    known_routes = set(endpoints.values()).union(*(routes_of(r) for r in sections[DOCUMENTED].values()))
    for code, rest in sorted(sections[UNDOCUMENTED].items()):
        for route in sorted(routes_of(rest) - known_routes - {EVERY_ROUTE}):
            failures.append(f"{code} under {UNDOCUMENTED} names {route}, which neither {ENDPOINTS_FILE.name} nor "
                            f"{DOCUMENTED} has. Copy the route from one of them.")
    for code in sorted(not_received.keys() - sent.keys()):
        failures.append(f"{code} is under {NOT_RECEIVED} but no route sends it any more. Delete its line.")
    for code, routes in sorted(sent.items()):
        reaching = sorted(routes & called_routes) if EVERY_ROUTE not in routes else ["every route"]
        if not reaching or code in hinted or code in not_received:
            continue
        failures.append(
            f"{code} has no hint, and {', '.join(reaching)} can send it to this SDK. Read where the backend "
            f"raises it, then add its entry to FlockErrorHints.HINTS; if this SDK can never receive it, "
            f"list it under {NOT_RECEIVED} with the reason.")
    return failures


def constant_name(code: str) -> str:
    """The FlockError constant a server code is named by: `multiplayer.session_full` is MULTIPLAYER_SESSION_FULL."""
    return code.upper().replace(".", "_")


def constant_failures(hints_text: str, errors_text: str) -> list[str]:
    """Every server code with a hint has its FlockError constant, and every constant names a code with a hint.

    The SDK's own `flock.` codes keep their shorter names (NETWORK_UNREACHABLE) and are not checked here.
    """
    hinted = {code for code in read_hinted(hints_text) if not code.startswith("flock.")}
    constants = {value: name for name, value in
                 re.findall(rf'^const ([A-Z][A-Z0-9_]*) := "({CODE_TEXT})"', errors_text, re.M)
                 if not value.startswith("flock.")}
    if not constants:
        return [f"No server code constant read from {ERRORS_FILE.name}. They are written "
                '`const NAME := "feature.code"`, one per line; if that changed, update this check with it.']
    failures = []
    for code in sorted(hinted - constants.keys()):
        failures.append(f'{code} has a hint but no constant. Add `const {constant_name(code)} := "{code}"` to '
                        f"{ERRORS_FILE.name}, and the same line to bindings/csharp/FlockResult.cs.")
    for code in sorted(constants.keys() - hinted):
        failures.append(f"FlockError.{constants[code]} names {code}, which has no hint. Add its hint to "
                        f"FlockErrorHints.HINTS, or delete the constant if the server no longer sends it.")
    for code, name in sorted(constants.items()):
        if code in hinted and name != constant_name(code):
            failures.append(f"FlockError.{name} names {code}; rename it {constant_name(code)}, so the name "
                            f"can be read off the code in a log.")
    return failures


def documented_from_spec(spec: dict) -> dict[str, str]:
    """Code -> the `/v1` routes whose documented responses carry it."""
    found: dict[str, set[str]] = {}
    for path, operations in spec.get("paths", {}).items():
        if not path.startswith("/v1/"):
            continue
        for method, operation in operations.items():
            if method.lower() not in HTTP_METHODS:
                continue
            for code in set(re.findall(rf'"code":\s*"({CODE_TEXT})"', json.dumps(operation.get("responses", {})))):
                found.setdefault(code, set()).add(f"{method.upper()} {path}")
    return {code: ", ".join(sorted(routes)) for code, routes in found.items()}


def spec_differences(codes_text: str, spec: dict) -> list[str]:
    listed = read_codes_file(codes_text)[DOCUMENTED]
    want = documented_from_spec(spec)
    out = [f"{c} is in the spec, not in {DOCUMENTED}" for c in sorted(want.keys() - listed.keys())]
    out += [f"{c} is in {DOCUMENTED}, no longer in the spec" for c in sorted(listed.keys() - want.keys())]
    out += [f"{c}'s routes differ: the spec has {want[c]}" for c in sorted(want.keys() & listed.keys())
            if routes_of(want[c]) != routes_of(listed[c])]
    return out


def rewrite_documented(codes_text: str, spec: dict) -> str:
    """The file with its [documented] section replaced, everything else (comments included) kept."""
    lines = codes_text.splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == DOCUMENTED)
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("[")), len(lines))
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    body = [f"{code} {routes}" for code, routes in sorted(documented_from_spec(spec).items())]
    return "\n".join(lines[: start + 1] + body + lines[end:]) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--spec", type=Path, help="an OpenAPI spec to compare [documented] with")
    parser.add_argument("--write", action="store_true", help="rewrite [documented] from --spec")
    args = parser.parse_args()

    codes_text = CODES_FILE.read_text(encoding="utf-8")
    if args.spec:
        spec = json.loads(args.spec.read_text(encoding="utf-8"))
        if args.write:
            codes_text = rewrite_documented(codes_text, spec)
            CODES_FILE.write_text(codes_text, encoding="utf-8", newline="\n")
            print(f"Rewrote {DOCUMENTED} in {CODES_FILE.name} from {args.spec}.")
        else:
            differences = spec_differences(codes_text, spec)
            for d in differences:
                print(f"ERROR: {d}")
            if differences:
                print(f"Fix: run this again with --write, review the diff, then add a hint for each new code "
                      f"the plain check asks for.")
                return 1

    sources = {str(p): p.read_text(encoding="utf-8") for p in SOURCE_DIR.rglob("*.gd")}
    hints_text = HINTS_FILE.read_text(encoding="utf-8")
    failures = check(codes_text, hints_text, ENDPOINTS_FILE.read_text(encoding="utf-8"), sources)
    failures += constant_failures(hints_text, ERRORS_FILE.read_text(encoding="utf-8"))
    for f in failures:
        print(f"ERROR: {f}")
    if failures:
        return 1
    print("Every error code a called route can send has a hint, and every hinted code its FlockError constant.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
