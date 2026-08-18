# Changelog

All notable changes to this plugin will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](http://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Repository scaffolding.** The addon layout under `addons/flock/`, a development project at the
  repository root so the plugin can be opened and run in place, and the meta files (`.gitignore`,
  `.gitattributes`, `.editorconfig`, licence, changelog, readme).
- **Plugin integration.** `plugin.cfg` and an `EditorPlugin` that registers the `Flock` autoload, so
  enabling the plugin in Project Settings is the whole install — there is no separate "add the autoload
  yourself" step. Registration is persisted on a deferred frame, because the editor applies autoload
  changes after `add_autoload_singleton` returns and saving immediately would write a file that does not
  contain the autoload yet.
- **Version pair.** `plugin.cfg`'s `version=` is the source of truth and `FlockVersion.SDK_VERSION`
  mirrors it; CI fails the build when they drift and refuses to publish a tag that does not match.
- **Headless test harness** and the CI workflows that run it.

### Notes

- **No features are implemented.** The SDK does not talk to the network yet. Each feature lands on its
  own branch, with its own tests, one at a time.
- **No engine support range is claimed.** Developed against Godot **4.7.1**. The floor and ceiling stay
  unstated until CI has actually run against every version in a proposed range — a range is a test
  result, not an intention.
