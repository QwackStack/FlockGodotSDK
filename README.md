# Flock Godot SDK

Access to Flock's game backend services from Godot, in **GDScript and C#**.

```gdscript
var board: FlockResult = await Flock.leaderboard.get_standings("HighScores").completed
for entry in board.value.items:
    print(entry.rank, " ", entry.player_name, " ", entry.score)
```

```csharp
using Flock;
using Godot;

var board = await FlockClient.Leaderboard.GetStandingsAsync("HighScores");
foreach (var entry in board.Value.Items)
    GD.Print($"{entry.Rank} {entry.PlayerName} {entry.Score}");
```

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Quick start](#quick-start)
- [How calls work](#how-calls-work)
- [GDScript and C#](#gdscript-and-c) — the two-language layer
- [Feature guides](#feature-guides) — the per-topic docs, starting with [Setup](addons/flock/docs/setup.md)
- [What's in](#whats-in)
- [Coming later](#coming-later)
- [Licence](#licence)

## Requirements

Godot **4.4.1 to 4.7.2**, the standard build or the **.NET build** (for C#). Every pull request runs the
unit suite, the import check and, on the .NET build, a build of the C# bindings on 4.4.1, 4.5.2, 4.6.3
and 4.7.2. Godot 4.3 and older are not supported: the SDK loads MP3 and WAV assets with
`load_from_buffer`, which Godot added in 4.4.

Exported games are tested on Windows, Linux, Android and the Web, in release exports of the standard and
.NET builds (the Web in the standard build only: Godot has no .NET Web export). macOS and iOS are not tested
yet. An Android export needs no setup for the SDK, except [to sell in Google Play](addons/flock/docs/shop.md#paying-in-google-play): the addon turns on the INTERNET permission itself.

## Installation

A Godot addon is a folder under `res://addons/` containing a `plugin.cfg`. Install it from a release
archive:

1. Download `flock-godot-sdk-v<version>.zip` from the latest
   [release](https://github.com/QwackStack/FlockGodotSDK/releases) (not GitHub's "Source code" archive) and
   extract it into your project's folder. The archive holds only
   `addons/flock/`: the addon, its licence and its guides.
2. Enable **Flock** in **Project Settings → Plugins**.

**To update**, delete `addons/flock/` and extract the new release in its place. Nothing of yours lives
in that folder: your settings are `res://flock_config.tres` and generated content code goes to
`res://flock/generated/` by default.

Enabling the plugin registers the `Flock` autoload. That is the whole install — there is nothing to
add to a scene and no node to place. **C# projects need no extra step**: the bindings ship inside the
addon and your `.csproj` picks them up automatically.

## Configuration

Create a `FlockConfig` resource and save it as `res://flock_config.tres`. The SDK finds it on startup
and initializes itself, so most projects never call `initialize()` at all.

Three fields are required: `api_url`, `api_key` and `game_version_id`. Everything else has a working
default.

> **`game_version_id` is required and the SDK will not start without it.** Several routes answer a
> *content-not-found* error rather than a *missing-header* error when it is absent, so a missing
> setting would otherwise look like missing content.
>
> **You do not have to find it yourself.** Open `Project > Tools > Flock > Open Flock setup`, type
> the version name as it appears in the dashboard, and press **Resolve version** — the id is looked
> up and written into your config.

That window also edits every setting on this page, and resolves **which game your API key opens** —
type the name alongside the version, and a key pointing at the wrong game is caught there instead
of silently succeeding against the wrong project. See the [setup guide](addons/flock/docs/setup.md).

> **Do not commit a production API key.** A `.tres` under `res://` ships inside your exported game
> and is readable. There is no build-time switch for the key: to ship another key, set
> `auto_initialize = false` and initialize by hand with the key you want.

To initialize by hand instead — after a splash screen, or once a player has accepted a consent
prompt — set `auto_initialize = false` on the resource, or skip the resource entirely:

```gdscript
func _ready() -> void:
    var config := FlockConfig.new()
    config.api_url = "https://api.example.com"
    config.api_key = "..."
    config.game_version_id = "..."
    var result := Flock.initialize(config)
    if not result.ok:
        push_error(result.error.describe())   # what went wrong, then "Fix: ..."
```

```csharp
using Flock;
using Godot;

public override void _Ready()
{
    var config = FlockConfig.Create();
    config.ApiUrl = "https://api.example.com";
    config.ApiKey = "...";
    config.GameVersionId = "...";
    var result = FlockClient.Initialize(config);
    if (!result.Ok)
        GD.PushError(result.Error.ToString());   // what went wrong, then "Fix: ..."
}
```

`initialize()` needs no network and returns immediately, so a launch with no connectivity still
produces a usable client.

## Quick start

Once the SDK has started, pick up the player's saved sign-in, and sign the player in with this device
only when there was none. Signing in does not create an account: on the first launch on a device,
`sign_in_with_device()` answers `player.invalid_login_credentials`, and `register_with_device()` creates
the player and signs them in.

```gdscript
func _ready() -> void:
    Flock.events.when_initialized(_on_ready)

func _on_ready() -> void:
    var restored: FlockResult = await Flock.auth.restore_sign_in().completed
    if restored.value:
        return
    var signed_in: FlockResult = await Flock.auth.sign_in_with_device().completed
    if signed_in.error_code() == FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS:
        signed_in = await Flock.auth.register_with_device().completed
    if signed_in.ok:
        print("signed in as ", Flock.auth.player_id())
    else:
        push_warning(signed_in.error.describe())
```

```csharp
using Flock;
using Godot;

public override void _Ready()
{
    FlockClient.Events.WhenInitialized(OnFlockReady);
}

private async void OnFlockReady()
{
    var restored = await FlockClient.Auth.RestoreSignInAsync();
    if (restored.Value)
        return;
    var signedIn = await FlockClient.Auth.SignInWithDeviceAsync();
    if (signedIn.ErrorCode == FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS)
        signedIn = await FlockClient.Auth.RegisterWithDeviceAsync();
    if (signedIn.Ok)
        GD.Print($"signed in as {FlockClient.Auth.PlayerId}");
    else
        GD.PushWarning(signedIn.Error.ToString());
}
```

## How calls work

Every call that crosses the network returns a **`FlockRequest`** — a handle carrying a `completed`
signal. This is the same shape as Godot's own async APIs (`create_timer().timeout`,
`tween.finished`), so both styles work:

```gdscript
var result: FlockResult = await Flock.auth.sign_in_with_email(email, password).completed   # await

Flock.auth.sign_in_with_email(email, password).completed.connect(_on_signed_in)  # connect
```

Await the handle's signal, not the method — `await Flock.auth.sign_in_with_email(...)` without
`.completed` will not do what you expect.

Every result is a **`FlockResult`** with `ok`, `value` and `error`:

```gdscript
var result: FlockResult = await Flock.auth.check_sign_in_with_server().completed
if not result.ok:
    push_warning(result.error.describe())   # what went wrong, then "Fix: ..."
    return
use(result.value)
```

**`ok` is the only success test.** Several routes answer with no body, and a couple answer a nullable
model, so a `null` payload on a successful result is meaningful data rather than a failure.

Once the SDK has started, nothing throws. A failed call is a returned result on both languages — including in C#, where an
exception would have been the more conventional choice. That is deliberate: a mixed-language project
would otherwise have to handle the same failure two different ways depending on which side made the
call.

## GDScript and C#

The SDK is **one client with two front doors**. The core is GDScript, reached through the `Flock`
autoload; C# gets a generated, fully typed facade that calls straight into it.

```
      your GDScript                    your C#
            │                             │
            │                    ┌────────▼─────────┐
            │                    │  Flock.* facade  │   generated, typed, ships in the addon
            │                    │  FlockClient.Auth│
            │                    └────────┬─────────┘
            │                             │  Call("sign_in_with_email", …)
            ▼                             ▼
      ┌──────────────────────────────────────────────┐
      │   Flock autoload — GDScript core             │
      │   one sign-in · one token store · one cache  │
      └──────────────────────────────────────────────┘
                            │
                            ▼
                     Flock backend
```

One core rather than two clients, because a Godot C# project is almost never pure C# — plugins and
most addons are GDScript, so it is a mixed-language process. Two clients in one process would mean
two sign-ins, two token stores, and two writers to the same cache files. Signing in on either
side signs in on both.

Names map mechanically, so the GDScript docs tell you the C# name: `get_standings` →
`GetStandingsAsync`, `player_name` → `PlayerName`, `is_ranked()` → `IsRanked`. Constants keep their
GDScript spelling.

**Full detail — what crosses the boundary, cancellation, events, and the complete naming table — is
in the [GDScript and C# guide](addons/flock/docs/csharp.md).**

## Feature guides

| Guide | Covers |
|---|---|
| [Setup window](addons/flock/docs/setup.md) | `Project > Tools > Flock` — setup checklist, every config setting, resolving the game version, the play guard |
| [GDScript and C#](addons/flock/docs/csharp.md) | The two-language layer, what crosses the boundary, naming rules, cancellation |
| [Authentication](addons/flock/docs/authentication.md) | Email, device and OAuth sign-in; account linking; recovery; local players; keeping and renewing a sign-in |
| [Events](addons/flock/docs/events.md) | The `Flock.events` hub, deferred emission, and replay for late subscribers |
| [Game and remote config](addons/flock/docs/game-config.md) | Game and version metadata, dashboard config, patches, per-player features |
| [Player data](addons/flock/docs/player-data.md) | Templates, rows, bans, writes, and the offline write queue |
| [Shop and inventory](addons/flock/docs/shop.md) | Catalogue, purchases, consuming, inventory, the money rules |
| [Leaderboards](addons/flock/docs/leaderboards.md) | Boards, standings, my rank, around-me, score formatting |
| [Notifications](addons/flock/docs/notifications.md) | The inbox and its arrival signals, templates, scheduled reminders, and push tokens |
| [Multiplayer: parties, sessions, matchmaking and playing together](addons/flock/docs/multiplayer.md) | Parties by invite code; sessions by join code, public ones listed, joined by id or with a quick join, a party's session, heartbeats, the host's calls; searching a queue alone or as a party, by region and skill, teams, replacement players for a match's free seats; connecting the players directly or through Flock's relay, letting only the session's players in; their signals and how each ends |
| [Assets](addons/flock/docs/assets.md) | Library, streaming downloads, textures, audio, the binary cache |
| [Analytics](addons/flock/docs/analytics.md) | Sessions, screens, gameplay events, transactions — what players did (Dashboards > Game Metrics) |
| [Diagnostics](addons/flock/docs/diagnostics.md) | Exceptions, logic errors and debug entries — what went wrong (Diagnostics > Errors / Events) |
| [Error handling](addons/flock/docs/errors.md) | `FlockError`, codes, and the hints that name a next step |
| [Content code](addons/flock/docs/content-code.md) | Typed classes for your configs, templates, shop items, currencies and achievements; the CI drift check |
| [Working offline](addons/flock/docs/offline.md) | What is cached, what deliberately is not, and how writes queue |

## What's in

| Area | GDScript | C# |
|---|---|---|
| Configuration and startup | ✅ | ✅ |
| HTTP transport, retry, reachability | ✅ | ✅ |
| Events hub — 19 signals | ✅ | ✅ |
| Offline snapshot cache | ✅ | ✅ |
| Player sign-in — email, device, renewal, restoring a saved sign-in | ✅ | ✅ |
| Encrypted sign-in storage | ✅ | ✅ |
| OAuth providers — Google, Apple, Steam | ✅ | ✅ |
| Account linking — link, unlink, list credentials | ✅ | ✅ |
| Account recovery — password reset, email verification | ✅ | ✅ |
| Game and game versions | ✅ | ✅ |
| Remote config, patches, player features | ✅ | ✅ |
| Player data, templates, bans | ✅ | ✅ |
| Writes, the offline write queue, money rules | ✅ | ✅ |
| Shop, items (real-money ones with their store product ids), purchases, inventory, the wallet and what the player owns | ✅ | ✅ |
| Real-money items paid on a web page, on desktop and the web, through Stripe, Moyasar or Tap | ✅ | ✅ |
| Real-money items paid in Google Play, on Android, through the GodotGooglePlayBilling plugin | ✅ | ✅ |
| Google Play and App Store purchases checked with the store and delivered, through any store plugin | ✅ | ✅ |
| Leaderboards — boards, standings, rank, around-me | ✅ | ✅ |
| Assets — library, downloads, textures, audio, binary cache | ✅ | ✅ |
| Notifications — inbox, unread count, mark read, arrival signals | ✅ | ✅ |
| Notification templates, scheduling, push token registration | ✅ | ✅ |
| Push token acquisition from the platform | not yet | not yet |
| Multiplayer parties — create, join by invite code, leader's calls, change signals | ✅ | ✅ |
| Multiplayer sessions — host, join by code, my seat after a restart, heartbeats, host's calls, change signals | ✅ | ✅ |
| Public sessions — list them, join by id, quick join, host's settings, removing a player, a new join code, a party's session | ✅ | ✅ |
| Matchmaking — search a queue alone or as a party, cancel, the match's session, signals | ✅ | ✅ |
| Matchmaking rules, teams and replacement players — region, skill and pings for a queue's rules (a party member's own too), each seat's team, the host filling a match's free seats from its queue | ✅ | ✅ |
| Connecting players directly — the host listens and publishes its addresses, players connect, Godot's own networking | ✅ | ✅ |
| Playing through Flock's relay — players on any network with no port forwarded (unless the game sets `relay_mode` to `RelayMode.NEVER`), UDP, TCP or TLS, Godot's own networking, moving to a direct path once one opens | ✅ | ✅ |
| Analytics — sessions, events, transactions, crash reports, logs | ✅ | ✅ |
| Analytics defaults — launch events, standard parameters, tracking-plan calls, performance windows | ✅ | ✅ |
| Errors the game did not handle, reported automatically (Godot 4.5 and later) | ✅ | ✅ |
| Editor setup window — config editing, version resolution, checklist, play guard | ✅ | — |
| Content code — typed classes and ids from the dashboard, drift check | ✅ | ✅ |

Every shipped surface is exercised against a live backend, not only unit-tested. What changed in
each version is in the [CHANGELOG](CHANGELOG.md).

## Coming later

Not in this release, and planned for the ones that follow:

- **Payments**: starting an App Store purchase from the SDK.
- **Push tokens from the platform**: today the game passes the token its push plugin gives it.
- **Assets**: lookup by name, preloading and download progress.
- **Facebook and Discord sign-in.**

## Licence

MIT — see [LICENSE.md](LICENSE.md).
