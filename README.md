# Flock Godot SDK

Access to Flock's game backend services from Godot.

> **Pre-release.** The foundation, player authentication and the game/version surface are in and
> tested; the rest is not built yet. See [What's in](#whats-in) below and the
> [CHANGELOG](CHANGELOG.md).

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Quick start](#quick-start)
- [How calls work](#how-calls-work)
- [Events](#events)
- [Signing in](#signing-in)
- [The game and its versions](#the-game-and-its-versions)
- [Account linking](#account-linking)
- [Account recovery](#account-recovery)
- [When something fails](#when-something-fails)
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

## Signing in

Three kinds of credential, all reaching the same session:

```gdscript
await Flock.auth.sign_in_with_email(email, password).completed
await Flock.auth.sign_in_with_device().completed          # anonymous play
await Flock.auth.sign_in_with_google(id_token).completed
```

Each has a matching `register_*` call that creates the account and signs in as it, taking an optional
display name. Device sign-in uses the platform's own identifier by default; on web and iOS, where Godot
reports none, it fails rather than sending a blank id, and you pass one you generate and persist
yourself.

### OAuth providers

Google, Apple and Steam are supported. **The SDK sends a provider credential; it does not obtain one.**
Godot ships no Google, Apple or Steam sign-in, so your game acquires the credential from whichever
platform integration it already uses and passes it here — acquiring it would mean shipping a native
plugin per platform, which this addon deliberately does not do.

Each provider names its credential differently, and the parameters mirror what each platform hands you:

```gdscript
await Flock.auth.sign_in_with_google(id_token).completed          # Google ID token
await Flock.auth.sign_in_with_apple(identity_token).completed     # Sign in with Apple JWT
await Flock.auth.sign_in_with_steam(session_ticket).completed     # Steamworks session ticket

await Flock.auth.register_with_google(id_token, "Ada").completed  # display name optional
```

Two things must be in place before any of these work:

- **The provider must be configured for your game in the dashboard** — its client ID, or for Steam its
  Web API key and App ID. Without it the server has no credential to verify against and rejects every
  token.
- **`game_version_id` must be set in your config.** OAuth is the only surface that requires it; email
  and device sign-in work without one.

Apple returns the player's name only on the very first authorization, so capture it then and pass it to
`register_with_apple` — a later sign-in cannot recover it. Steam tickets are short-lived and single-use;
request a fresh one per sign-in rather than caching one.

## The game and its versions

Read what the dashboard knows about this build. **No sign-in needed** — these routes are identified by
your API key, so a loading screen can call them before anyone signs in:

```gdscript
var game := await Flock.game.get_game().completed
var version := await Flock.game.get_game_version().completed
if version.ok and version.value.is_production():
    disable_debug_menu()
```

`get_game_version()` resolves the id in `FlockConfig.game_version_id` into the version's **name,
environment and release type** — which is what a build actually branches on. `is_production()` is true
only for `prod`: `preprod` is neither dev nor production, so do not write it as "not dev".

`release_type` and `env` are plain strings (`FlockGameVersion.RELEASE_*`, `ENV_*`) rather than enums,
because the server can add a value — an unfamiliar one reaches you verbatim instead of being rejected.

To resolve a version you know by name rather than by id:

```gdscript
var found := await Flock.game.get_game_version_by_name("1.0.0").completed
```

**Caching.** Every repeat read in a launch is served from memory, so calling these on each scene costs
nothing. The disk snapshot underneath is an *offline* fallback rather than a freshness cache: while the
server is reachable the SDK re-reads, so a dashboard edit is picked up rather than masked. Call
`Flock.game.clear_cache()` to drop both layers and force a re-read.

## Account linking

A player who started anonymously on a device can add an email or a provider account later, so their
progress survives a new phone. Same player, same id, one more way in:

```gdscript
await Flock.auth.link_email(email, password).completed
await Flock.auth.link_device().completed                              # defaults to this device
await Flock.auth.link_oauth(FlockAuthInfo.METHOD_GOOGLE, token).completed
```

**Every one of these answers with the player's whole credential list**, so a link or an unlink doubles
as a re-read and there is never a follow-up call to find out what the account now looks like. Each
completes with an `Array[FlockLinkedAccount]`:

```gdscript
var result := await Flock.auth.list_linked_accounts().completed
for account in result.value:
    print(account.provider, " ", account.provider_user_id, " ", account.has_email())
```

`provider` is the API's own vocabulary — `device_id`, `email`, `google`, `apple`, `facebook`, `steam`,
`discord` — and `FlockAuthInfo.METHOD_*` carries the ones that also have sign-in routes. It is a plain
string rather than an enum so a provider the server learns about later works without an SDK release.

**The OAuth link body is a bare token, and it is not the field name sign-in uses.** `sign_in_with_google`
sends `id_token`, `sign_in_with_apple` sends `identity_token`, `sign_in_with_steam` sends
`session_ticket` — but linking any of them sends `token`. Pass `link_oauth` the same value you would
pass the matching sign-in call; only the name on the wire differs, and the SDK handles that.

Removing a credential takes the provider, not a credential id:

```gdscript
await Flock.auth.unlink(FlockAuthInfo.METHOD_GOOGLE).completed
```

**Unlinking does not sign the player out** — the access token stays valid until it expires or is
revoked. What changes is how they get back in next time, so removing the last remaining credential
takes away the only route to the account. Every call on this surface needs a signed-in player: the
bearer is what says which account to link to.

## Account recovery

For when the credential itself is what the player lost:

```gdscript
# Check a display name before spending a registration on it — names are unique per game
var free := await Flock.auth.check_name_available("Ada").completed

# Two-step password reset: the server emails a code, then you send it back
await Flock.auth.request_password_reset(email).completed
await Flock.auth.reset_password(email, code, new_password).completed

# Email verification, for a signed-in player
await Flock.auth.send_email_verification().completed
await Flock.auth.verify_email(code).completed
```

Each completes with a `bool`.

**`request_password_reset` succeeds even for an address with no account.** Answering otherwise would
let anyone discover which emails are registered, so never use the result to tell a player whether
their address was recognised — say "if that address has an account, a code is on its way" either way.

**Completing a reset signs the player out everywhere else.** The server clears the stored refresh
token, so their other devices keep working until the access token lapses and then cannot refresh.
That is the point of a reset, but it means they may need to sign in again on a device they still hold.

After `verify_email`, read `email_verified` off the matching entry in `list_linked_accounts()` rather
than assuming — that is the field the server actually sets.

## When something fails

`FlockError` carries the server's `message`, and — for codes the SDK has advice for — a `hint()`
naming the next step. `describe()` gives you both:

```gdscript
if not result.ok:
    push_warning(result.error.describe())
    # OAuth authentication failed
    # Fix: The server rejected the provider credential. In the order worth checking: …
```

Hints are for you, not for players: they name config fields and dashboard settings. `hint()` returns
an empty string for codes with no advice, which is the normal case — show the message alone then.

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
| OAuth providers — Google, Apple, Steam | ✅ |
| Account linking — link, unlink, list credentials | ✅ |
| Account recovery — password reset, email verification | ✅ |
| Game and game versions | ✅ |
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
