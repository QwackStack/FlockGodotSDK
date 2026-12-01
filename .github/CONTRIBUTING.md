# Contributing to the Flock Godot SDK

Thanks for your interest in the SDK. Bug reports and pull requests are welcome —
here's how to make them land smoothly.

## Reporting bugs and requesting features

Use the [issue templates](https://github.com/QwackStack/FlockGodotSDK/issues/new/choose).
For security problems, follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## Before writing code

For anything beyond a small fix, **open an issue first** and wait for a maintainer
to confirm the direction. Changes to the public API are weighed carefully
against what already ships — an early heads-up avoids wasted work.

## Development setup

This repo **is** the addon. Its `project.godot` is a bare host for the unit suite and CI:
no main scene and no game content. Try a change in a game of your own by linking or
copying `addons/flock` into it.

1. Install Godot **4.4.1 to 4.7.2**. The standard build runs everything in GDScript; work on
   the C# bindings needs the **.NET build** and the .NET 8 SDK.
2. Clone this repo and import it once: `godot --headless --import --path .`
3. The maintainer tools under `Tooling/` need Python 3 and nothing else.

## Running the tests

The unit suite never touches the network:

```
godot --headless --path . --script res://tests/run_tests.gd
```

It prints a pass and fail count; a failure, or a `SCRIPT ERROR` anywhere in the output, fails
the run. CI runs it on every supported Godot version, standard and .NET, on every pull request,
together with these checks — run the ones your change touches:

```
python Tooling/generate_facade.py --strict    # every async method resolves to a result type
python Tooling/generate_facade.py --check     # the committed C# bindings match the GDScript
python -m unittest Tooling/test_generate_facade.py
python Tooling/check_error_codes.py           # every code a called route can send has a hint
python -m unittest Tooling/test_check_error_codes.py
```

## Pull requests

`main` is protected — all changes go through a fork + pull request, reviewed by a
maintainer. Keep each PR scoped to one change; the template checklist is enforced in
review. House rules that trip people up most often:

- **A route's response shape is read off the API spec, never guessed from its path.** It lives
  with the route in `addons/flock/core/endpoints.gd`; `python Tooling/generate_endpoints.py --spec <the API's OpenAPI file> --show <name>`
  reads it off the spec. Mirror the real wire shape in fixtures: a fixture of the wrong shape
  passes while the bug waits for a live backend.
- **Never log request bodies.** A sign-in carries a password and every other route a bearer token.
  A *failure* response body is fair game — it's the server's own error document.
- **Never hand-edit the generated C# bindings** under `addons/flock/bindings/csharp/Generated/`.
  Change the GDScript, then run `python Tooling/generate_facade.py --write`.
- **Every failure says what is wrong and how to fix it.** A new error code gets a hint, and CI
  fails a code a called route can send without one.
- **A test proves the check refuses what it should**, not only that the happy path works.
- **Plain names.** Classes, functions, settings, signals and tests say what they do for the
  game in plain words — no abbreviations or implementation jargon.
- **One change, one version.** A change that ships bumps `plugin.cfg`'s `version=` and
  `FlockVersion.SDK_VERSION` together and adds a `## [x.y.z]` CHANGELOG entry; the suite fails
  when the two versions disagree.

## Releases

Maintainers cut releases by tagging `v<version>` matching `version=` in `addons/flock/plugin.cfg`;
CI refuses a tag with no `## [version]` CHANGELOG entry and attaches the addon archive to the
[GitHub release](https://github.com/QwackStack/FlockGodotSDK/releases). Merging to `main`
publishes nothing. To try a build before tagging, run **Actions → Release → Run workflow** on any
branch: it builds the same zip and attaches it to the run, without publishing anything.
