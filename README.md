# Flock Godot SDK

Access to Flock's game backend services from Godot.

> **Pre-release — no features are implemented yet.**
> This repository currently contains the plugin scaffolding and the integration path. Features are
> added one at a time, each with its own tests. See the [CHANGELOG](CHANGELOG.md) for what has landed.

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Language support](#language-support)
- [Repository layout](#repository-layout)
- [Development](#development)
- [Licence](#licence)

## Requirements

Godot **4.7.1** is what the SDK is developed and tested against.

**No supported version range is claimed yet.** A range means every version in it has been built and
tested, so it will be stated once CI has actually run that matrix — not before.

## Installation

A Godot addon is a folder under `res://addons/` containing a `plugin.cfg`. Install it either way:

**From a release archive**

1. Download the latest release and extract it.
2. Copy the `flock` folder into your project's `addons/` directory, creating it if it does not exist.
3. Enable **Flock** in **Project Settings → Plugins**.

**As a git submodule**

```bash
git submodule add <repository-url> addons/flock
```

Then enable **Flock** in **Project Settings → Plugins**.

Enabling the plugin registers the `Flock` autoload. That is the whole install — there is nothing to add
to a scene and no node to place.

```gdscript
func _ready() -> void:
    print(Flock.sdk_version())
```

## Language support

The SDK is written in GDScript and is usable from all three languages Godot supports:

| Language | How it is reached | Status |
|---|---|---|
| **GDScript** | Directly, via the `Flock` autoload. | Available |
| **C#** | A typed facade under `addons/flock/bindings/csharp/`. A .NET project's csproj globs `**/*.cs`, so the facade compiles into your assembly with no extra install step. | Not written yet |
| **C++** | A header facade under `addons/flock/bindings/cpp/`, calling the autoload through godot-cpp. | Not written yet |

GDScript was chosen because it is what the engine ships: it exports to every target Godot exports to,
it needs no toolchain from the developer consuming it, and it carries no binary ABI that a Godot
release can invalidate.

## Repository layout

The repository root is itself a Godot project, so the addon can be opened and run in place. **Only
`addons/flock/` is distributed** — everything else is development scaffolding.

```
addons/flock/          the plugin — this is what ships
  plugin.cfg           addon manifest; `version=` is the version source of truth
  plugin.gd            EditorPlugin: registers the `Flock` autoload
  core/                client, transport, shared primitives
  providers/           one per feature area
  models/              typed response models
  editor/              editor-only tooling
  bindings/csharp/     C# facade
  bindings/cpp/        C++ facade
tests/                 headless test harness
docs/                  feature guides
project.godot          development project — not distributed
```

## Development

Open the repository root in Godot; the plugin is already enabled in the development project.

Run the tests headlessly:

```bash
godot --headless --path . --script res://tests/run_tests.gd
```

The harness is dependency-free and exits non-zero on failure. Feature suites are registered from
`tests/run_tests.gd` as features land.

## Licence

MIT — see [LICENSE.md](LICENSE.md).
