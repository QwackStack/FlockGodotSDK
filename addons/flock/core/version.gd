class_name FlockVersion
extends RefCounted

## SDK version, mirrored from `plugin.cfg`.
##
## `plugin.cfg`'s `version=` is the source of truth and `SDK_VERSION` must equal
## it. Bump both in the same commit as the CHANGELOG entry.
##
## [b]The pair is checked — a drift fails the build.[/b] The scaffolding block in
## `tests/run_tests.gd` reads `plugin.cfg` and asserts its `version=` equals
## `SDK_VERSION`, and CI runs that suite on every pull request. `release.yml`
## separately compares the [i]tag[/i] against `plugin.cfg`, so a mismatched tag
## cannot ship either.

const SDK_VERSION := "0.19.0"

## True until the first public release. Surfaced to the backend so pre-release
## traffic is distinguishable from production traffic.
const IS_BETA_VERSION := true
