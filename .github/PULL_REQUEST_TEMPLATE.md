## Summary

<!-- What changes, and why. If anything breaks for callers, say so here and how they migrate. -->

## Linked issue

<!-- Open an issue first for anything beyond a small fix, then link it here. Use "Fixes #123". -->

## How this was tested

<!--
Name what you actually ran, with the counts it printed.

  The unit suite (never touches the network):
    godot --headless --path . --script res://tests/run_tests.gd

  CI runs the same suite on every supported Godot version, standard and .NET, plus the C# bindings
  build and the generator checks. A call against a real backend is the only proof the SDK speaks to
  the server: if you made one, say which call and what it answered. If part of the change was reasoned
  about rather than run, say which part.
-->

## Checklist

- [ ] The unit suite passes locally, with the count quoted above
- [ ] A new behaviour has a test, and that test fails when the behaviour is removed
- [ ] A new route's response shape read off the API spec (`python Tooling/generate_endpoints.py --spec <file> --show <route>`), and fixtures mirror the real wire shape
- [ ] C# bindings regenerated (`python Tooling/generate_facade.py --write`) if the GDScript surface changed — never hand-edited
- [ ] `README.md` and the matching `addons/flock/docs/` guide updated if the public API changed
- [ ] A `## [x.y.z]` CHANGELOG entry, with `plugin.cfg`'s `version=` and `FlockVersion.SDK_VERSION` moved together
- [ ] Scope is tight — the requested change and its direct dependencies, nothing bundled
