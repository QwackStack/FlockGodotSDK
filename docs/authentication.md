# Authentication

Signing in, linking credentials, account recovery, and how sessions survive a restart.

← [Back to the README](../README.md)

## Signing in


Email and device sign-in, plus registration for each:

```gdscript
await Flock.auth.login_with_email(email, password).completed
await Flock.auth.register_with_email(email, password, display_name).completed

await Flock.auth.login_with_device().completed        # anonymous, tied to the device
await Flock.auth.register_with_device().completed
```

```csharp
await FlockClient.Auth.LoginWithEmailAsync(email, password);
await FlockClient.Auth.LoginWithDeviceAsync();
```

Player names are unique per game, so check one before spending a registration on it:

```gdscript
var free := await Flock.auth.is_name_available("Ada").completed
```

**OAuth providers** — Google, Apple and Steam. Your game obtains the credential from the platform;
the SDK exchanges it for a session:

```gdscript
await Flock.auth.login_with_google(id_token).completed          # Google ID token
await Flock.auth.login_with_apple(identity_token).completed     # Sign in with Apple JWT
await Flock.auth.login_with_steam(session_ticket).completed     # Steamworks session ticket
```

Each has a `register_with_*` counterpart. Google and Apple credentials are checked locally for shape
and expiry before a request is spent on them.

> **The OAuth routes require `game_version_id`.** They are the only routes that do, so email and
> device sign-in working is not evidence that it is set.

`Flock.auth.is_signed_in()` and `Flock.auth.player_id()` answer without a call. In C# both are
properties: `FlockClient.Auth.IsSignedIn`, `FlockClient.Auth.PlayerId`.

## Account linking


A player can attach more than one way to sign in — a device account that later adds an email, or a
Google account that adds Steam:

```gdscript
await Flock.auth.link_email(email, password).completed
await Flock.auth.link_device(device_id).completed
await Flock.auth.link_oauth("google", token).completed

var accounts := await Flock.auth.list_linked_accounts().completed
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
answers 401 when there is no session.

## Sessions


A signed-in session is kept in an encrypted file under `user://` and restored on the next launch:

```gdscript
var result := await Flock.auth.try_restore_session().completed
if result.value:
    start_game()
else:
    show_login()
```

```csharp
var restored = await FlockClient.Auth.TryRestoreSessionAsync();
if (restored.Value) StartGame(); else ShowLogin();
```

`try_restore_session()` succeeds either way — `value` is `false` when there was no stored session,
which is the normal state of a first launch rather than an error. An expired access token is renewed
before the session is reported as restored.

Expired tokens are otherwise invisible: any call the server rejects triggers a single refresh and is
retried once, so you never have to think about token lifetime. `Flock.events.auth_expired` fires when
a session cannot be recovered and the player must sign in again.

**What the encryption gives you.** The file is real ciphertext, and the key is derived from the device
and the game, so a copied file is undecryptable on another machine. It is **not** platform-secure
storage — Godot exposes no Keychain, Keystore or DPAPI binding, and anyone able to run code on the
device can derive the same key. Treat it as protection against casual inspection and file theft. Set
`persist_session = false` to keep the session in memory only.
