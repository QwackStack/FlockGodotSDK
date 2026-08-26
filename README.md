# Flock Godot SDK

Access to Flock's game backend services from Godot.

> **Pre-release.** The foundation and player authentication are in and tested; the rest of the feature
> surface is not built yet. See [What's in](#whats-in) below and the [CHANGELOG](CHANGELOG.md).

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Quick start](#quick-start)
- [How calls work](#how-calls-work)
- [Events](#events)
- [Sessions](#sessions)
- [Working offline](#working-offline)
- [What's in](#whats-in)
- [Language support](#language-support)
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

## Configuration

Create a `FlockConfig` resource and save it as `res://flock_config.tres`. The SDK finds it on startup
and initializes itself, so most projects never call `initialize()` at all.

Only two fields are required: `api_url` and `api_key`. Everything else has a working default.

> **Do not commit a production API key.** A `.tres` under `res://` ships inside your exported game and
> is readable. Keep the committed resource pointed at development and override the key at build time.

To initialize by hand instead — after a splash screen, or once a player has accepted a consent
prompt — set `auto_initialize = false` on the resource, or skip the resource entirely:

```gdscript
func _ready() -> void:
    var config := FlockConfig.new()
    config.api_url = "https://api.example.com"
    config.api_key = "..."
    var result := Flock.initialize(config)
    if not result.ok:
        push_error(result.error.message)
```

`initialize()` touches no network and returns immediately, so a launch with no connectivity still
produces a usable client.

## Quick start

```gdscript
func _ready() -> void:
    Flock.events.when_initialized(_on_ready)

func _on_ready() -> void:
    var result := await Flock.auth.sign_in_with_device().completed
    if result.ok:
        print("signed in as ", Flock.auth.player_id())
    else:
        push_warning(result.error.message)
```

## How calls work

Every call that crosses the network returns a **`FlockRequest`** — a handle carrying a `completed`
signal. This is the same shape as Godot's own async APIs (`create_timer().timeout`, `tween.finished`),
so both styles work:

```gdscript
var result := await Flock.auth.sign_in_with_email(email, password).completed   # await

Flock.auth.sign_in_with_email(email, password).completed.connect(_on_signed_in)  # connect
```

Await the handle's signal, not the method — `await Flock.auth.sign_in(...)` without `.completed` will
not do what you expect.

Every result is a **`FlockResult`** with `ok`, `value` and `error`:

```gdscript
var result := await Flock.auth.auth_test().completed
if not result.ok:
    push_warning("%s: %s" % [result.error.code, result.error.message])
    return
use(result.value)
```

**`ok` is the only success test.** Several routes answer with no body, and a couple answer a nullable
model, so a `null` payload on a successful result is meaningful data rather than a failure.

## Events

`Flock.events` publishes SDK lifecycle events. Signals are always emitted deferred, so a handler
connected in your `_ready()` still receives events raised during startup.

```gdscript
func _ready() -> void:
    Flock.events.when_initialized(_on_flock_ready)
    Flock.events.authenticated.connect(_on_authenticated)
    Flock.events.auth_expired.connect(_show_login_screen)
    Flock.events.offline_changed.connect(_on_offline_changed)
```

Use **`when_initialized()`** rather than connecting to `initialized` for anything gated on startup: it
fires even if the SDK came up before your scene existed. Plain `.connect()` keeps ordinary Godot
semantics and never replays.

Some signals are declared ahead of the features that will raise them. Connecting to one of those logs
a warning at startup naming the signal and what it is waiting on, so a handler that cannot fire yet
tells you rather than staying silent.

## Sessions

A signed-in session is kept in an encrypted file under `user://` and restored on the next launch:

```gdscript
var result := await Flock.auth.restore_session().completed
if result.value:
    start_game()
else:
    show_login()
```

`restore_session()` succeeds either way — `value` is `false` when there was no stored session, which
is the normal state of a first launch rather than an error. An expired access token is renewed before
the session is reported as restored.

Expired tokens are otherwise invisible: any call that the server rejects triggers a single refresh and
is retried once, so you never have to think about token lifetime. `Flock.events.auth_expired` fires
when a session cannot be recovered and the player must sign in again.

**What the encryption gives you.** The file is real ciphertext, and the key is derived from the device
and the game, so a copied file is undecryptable on another machine. It is **not** platform-secure
storage — Godot exposes no Keychain, Keystore or DPAPI binding, and anyone able to run code on the
device can derive the same key. Treat it as protection against casual inspection and file theft. Set
`persist_session = false` to keep the session in memory only.

## Working offline

Read-only responses are snapshotted to disk. When the server cannot be reached, a call that has been
made successfully before is served from that snapshot rather than failing, so a game that has been
online once still starts offline. A server that answers with an error is *not* treated as offline —
that would hide a real fault behind stale data.

Set `enable_offline_cache = false` to turn it off; every call then goes to the network.

## What's in

| Area | Status |
|---|---|
| Configuration and startup | ✅ |
| HTTP transport, retry, reachability | ✅ |
| Events hub | ✅ |
| Offline snapshot cache | ✅ |
| Player auth — email, device, refresh, session restore | ✅ |
| Encrypted session storage | ✅ |
| OAuth providers, account linking, account recovery | not yet |
| Player data, shop, leaderboards, assets, notifications, analytics | not yet |

## Language support

The SDK is written in GDScript and is reached through the `Flock` autoload.

GDScript was chosen because it is what the engine ships: it exports to every target Godot exports to,
it needs no toolchain from the developer consuming it, and it carries no binary ABI that a Godot
release can invalidate.

A typed C# facade is planned. Until it lands, C# projects reach the SDK through `Call()`, awaiting the
same `completed` signal:

```csharp
var handle = flock.Call("sign_in_with_device").AsGodotObject();
var result = (await ToSignal(handle, "completed"))[0];
```

## Licence

MIT — see [LICENSE.md](LICENSE.md).
