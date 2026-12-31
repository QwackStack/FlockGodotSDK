# Authentication

Signing in, linking credentials, account recovery, and how a sign-in survives a restart.

← [Back to the README](../README.md)

## Signing in


Email and device sign-in, plus registration for each:

```gdscript
await Flock.auth.sign_in_with_email(email, password).completed
await Flock.auth.register_with_email(email, password, display_name).completed

await Flock.auth.sign_in_with_device().completed        # anonymous, tied to the device
await Flock.auth.register_with_device().completed
```

```csharp
await FlockClient.Auth.SignInWithEmailAsync(email, password);
await FlockClient.Auth.SignInWithDeviceAsync();
```

Every `sign_in_with_*` and `register_with_*` call completes with a `FlockAuthInfo`: the player's id,
the way they signed in, and whether the sign-in was restored. It is the same value the `signed_in` event
carries. The tokens stay inside the SDK and never reach your game.

**Signing in does not create an account.** On a device that was never registered, `sign_in_with_device()`
answers `player.invalid_login_credentials`; call `register_with_device()` then, which creates the player
and signs them in too:

```gdscript
var signed_in: FlockResult = await Flock.auth.sign_in_with_device().completed
if signed_in.error_code() == FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS:
    signed_in = await Flock.auth.register_with_device().completed
```

Player names are unique per game, so check one before spending a registration on it:

```gdscript
var free: FlockResult = await Flock.auth.is_name_available("Ada").completed
```

**OAuth providers** — Google, Apple and Steam. Your game obtains the credential from the platform;
the SDK exchanges it for a sign-in:

```gdscript
await Flock.auth.sign_in_with_google(id_token).completed          # Google ID token
await Flock.auth.sign_in_with_apple(identity_token).completed     # Sign in with Apple JWT
await Flock.auth.sign_in_with_steam(session_ticket).completed     # Steamworks session ticket
```

Each has a `register_with_*` counterpart. Google and Apple credentials are checked locally for shape
and expiry before a request is spent on them.

`player.invalid_login_credentials` means no account matches, and its fix names the call for the way
in: register this device, a wrong email or password, or a provider identity not linked yet.

`Flock.auth.is_signed_in()` and `Flock.auth.player_id()` answer without a call. In C# both are
properties: `FlockClient.Auth.IsSignedIn`, `FlockClient.Auth.PlayerId`. To ask the server who it sees,
`Flock.auth.check_sign_in_with_server()` completes with the player id the server reads from the sign-in.

## Account linking


A player can attach more than one way to sign in — a device account that later adds an email, or a
Google account that adds Steam:

```gdscript
await Flock.auth.link_email(email, password).completed
await Flock.auth.link_device(device_id).completed
await Flock.auth.link_oauth("google", token).completed

var accounts: FlockResult = await Flock.auth.list_linked_accounts().completed
await Flock.auth.unlink("device_id").completed
```

Every one of these completes with the player's **full credential list**, so a link doubles as a
re-read and there is no follow-up call to make. `unlink()` names a *provider*, not a credential — a
player must always keep at least one way in, and the server refuses to remove the last.

## Account recovery


```gdscript
await Flock.auth.forgot_password(email).completed        # server emails a code
await Flock.auth.reset_password(email, code, new_password).completed

await Flock.auth.send_email_verification().completed     # signed-in player
await Flock.auth.verify_email(code).completed
```

The two email routes deliberately carry **no local signed-in guard** — the server decides, and
answers 401 when nobody is signed in.

## Local players

For couch and booth games, several players can be signed in at once on one machine. Each **local player**
has a sign-in and a connection of their own, and the same `auth`, `player` and `leaderboard` surfaces
`Flock` has:

```gdscript
var sara := Flock.add_local_player()
var signed_in: FlockResult = await sara.auth.sign_in_with_device("typed-name:sara").completed
if signed_in.error_code() == FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS:
    # No player has this device id yet.
    signed_in = await sara.auth.register_with_device("typed-name:sara", "Sara").completed

var template: FlockPlayerTemplate = (await sara.player.get_template_by_name("MatchScore").completed).value
var row: FlockPlayerData = (await sara.player.get_my_data_by_template(template.id).completed).value
await sara.player.update_player_data_field(row.id, "Score", 1200).completed

await Flock.remove_local_player(sara).completed
```

```csharp
FlockLocalPlayer sara = FlockClient.AddLocalPlayer();
await sara.Auth.SignInWithDeviceAsync("typed-name:sara");
await FlockClient.RemoveLocalPlayerAsync(sara);
```

- **One player never changes who another's calls act for**, however their calls interleave. The player
  signed in through `Flock.auth` is a separate player again, and is not affected.
- **Kept in memory only.** A local player's sign-in is not saved; sign them in again on the next launch.
- **Their events are their own.** Sign-ins and sign-outs are raised on `sara.events`, not `Flock.events`,
  and analytics stays with the player signed in through `Flock.auth`.
- **Who they are.** `sara.auth.player_id()` and `sara.auth.is_signed_in()`, as for the main player.
- **One sign-in per player on a machine.** A local player signing in as a player already signed in here —
  the main player or another local player — is refused with `flock.player_already_signed_in`, and the
  sign-in already here keeps working. (The server keeps one sign-in per player, so the refused attempt
  has replaced it; the SDK hands the new tokens to the sign-in already here.) Removing a local player signs
  that player out on the server too. The other way round, the **main player** signing in as a player a local
  player holds goes through, and that local player is ended: their own events raise `signed_out`, and their
  later calls fail with `flock.not_signed_in` and say the main player signed in as them.
- **Removing ends them.** `Flock.remove_local_player()` signs the player out. Requests already on the wire
  finish; every later call through them fails with `flock.not_signed_in` and says to add a new one, except a
  board's configuration already read, which is answered from memory. Removing a player twice is refused with
  `flock.invalid_argument`. `Flock.initialize()` ends every local player, raising `signed_out` on their events.

## Keeping a sign-in


A sign-in is kept in an encrypted file under `user://` and restored on the next launch:

```gdscript
var result: FlockResult = await Flock.auth.restore_sign_in().completed
if result.value:
    start_game()
else:
    show_login()
```

```csharp
var restored = await FlockClient.Auth.RestoreSignInAsync();
if (restored.Value) StartGame(); else ShowLogin();
```

`restore_sign_in()` succeeds either way — `value` is `false` when there was no saved sign-in, which
is the normal state of a first launch rather than an error. An expired access token is renewed before
the sign-in is reported as restored; when the server cannot be reached (offline, a timeout, a server
error) the player is restored anyway, plays offline, and the token is renewed later. Only the server
refusing the token answers `false`.

`sign_out()` deletes the saved sign-in before anything else, so a game that quits right after signing
out starts signed out on the next launch.

A saved sign-in belongs to the `api_key` it was made with. After the key changes, it is not restored
(`value` is `false`, with a warning) and the player signs in again, so rotating a game's key signs its
players in once more. A new `api_url` with the same key restores it.

To keep the sign-in somewhere else, give the SDK a `FlockTokenStore` of your own before it initializes
(set `auto_initialize = false` and call `Flock.initialize()` after it). Set after initializing, the
SDK starts over signed out; `set_token_store(null)` goes back to the default store. Your store must save
the dictionary it is given whole.

```gdscript
Flock.set_token_store(MyTokenStore.new())
Flock.initialize(config)
```

Expired tokens are otherwise invisible: any call the server rejects triggers a single renewal and is
retried once, so you never have to think about token lifetime. `Flock.events.sign_in_expired` fires
when a sign-in cannot be recovered and the player must sign in again.

A renewal belongs to the player it was sent for. If that player signs out, or is replaced by another
player, before the server answers, the answer is discarded: it signs nobody back in, signs nobody out,
saves nothing and raises nothing. So a game that signs one player out and the next one in on the same
device never has the first player's tokens land on the second. The same holds for a call the server
rejects: if the player changed while it was in flight, the call is not sent a second time as whoever
is signed in now — you get the rejection your own call was given. If you called `renew_sign_in()`
yourself and the player changed under it, it completes with `flock.not_signed_in`, and nothing needs
doing: whoever is signed in now is unaffected. A renewal the server refused because the sign-out reached
it first answers `flock.not_signed_in` the same way, and `sign_in_expired` is not raised.

**Only the server refusing the token signs a player out**, and which answers mean that is decided by
the error code the server sent, never by the status alone. Every route checks your API key before it
reaches its own handler, so a missing or wrong key answers 401 with the player's token never looked
at — reading that as a dead refresh token would sign out every player on the device over a setting in
your build. Every other failure keeps the sign-in too: a request that never arrived, a server that is
busy or restarting, a rate limit, a gateway, or a captive portal answering in the server's place. A
player whose game happens to start during a backend deploy is not signed out by it.

A renewal is also never spent twice. The server replaces both tokens as it answers, so the pair that
was sent stops working the moment it is answered; a second send of the same refresh token would be
refused and would end a sign-in that was perfectly healthy. If the saved sign-in already holds a pair
newer than the one that was refused — because another part of your game, or an earlier `initialize()`,
renewed it — the player carries on with that pair instead of being signed out.

**Re-initializing ends the sign-in that client was holding.** `Flock.initialize()` can be called
again to move between environments, and it builds the SDK over: the player it had signed in is no
longer signed in, and a provider you kept in a variable across that call — `Flock.notifications`,
`Flock.player`, any of them — belongs to the client that was replaced and refuses everything with
`flock.not_signed_in`. Read providers off `Flock` where you use them rather than holding them. The
saved sign-in is deliberately left alone, so `Flock.auth.restore_sign_in()` picks the player back
up on the new client without asking them for anything.

**What the encryption gives you.** The file is real ciphertext, and the key is derived from the device
and the game, so a copied file is undecryptable on another machine. It is **not** platform-secure
storage — Godot exposes no Keychain, Keystore or DPAPI binding, and anyone able to run code on the
device can derive the same key. Treat it as protection against casual inspection and file theft. Set
`persist_sign_in = false` to keep the sign-in in memory only.
