class_name FlockVersion
extends RefCounted

## SDK version, mirrored from `plugin.cfg`.
##
## These two are the version pair CI enforces: `plugin.cfg`'s `version=` is the
## source of truth, and `SDK_VERSION` must equal it. `consistency.yml` fails the
## build when they drift, and `release.yml` refuses to publish a tag that does
## not match. Bump both in the same commit as the CHANGELOG entry.

const SDK_VERSION := "0.1.0"

## True until the first public release. Surfaced to the backend so pre-release
## traffic is distinguishable from production traffic.
const IS_BETA_VERSION := true
