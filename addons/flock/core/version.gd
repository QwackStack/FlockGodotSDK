class_name FlockVersion
extends RefCounted

## SDK version, mirrored from `plugin.cfg`.
##
## `plugin.cfg`'s `version=` is the source of truth and `SDK_VERSION` must equal
## it. Bump both in the same commit as the CHANGELOG entry.
##
## [b]Nothing checks the pair — keep them in step by hand.[/b] `release.yml`
## compares the [i]tag[/i] against `plugin.cfg`, so a mismatched tag cannot ship,
## but a `SDK_VERSION` that drifts from `plugin.cfg` passes every gate and the
## SDK then reports a version it is not. Worth a CI check; there isn't one yet.

const SDK_VERSION := "0.1.0"

## True until the first public release. Surfaced to the backend so pre-release
## traffic is distinguishable from production traffic.
const IS_BETA_VERSION := true
