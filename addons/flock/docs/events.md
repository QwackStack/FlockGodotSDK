# Events

The SDK's lifecycle signals, and how to receive ones raised before your node existed.

← [Back to the README](../README.md)

`Flock.events` publishes SDK lifecycle events. Signals are always emitted deferred, so a handler
connected in your `_ready()` still receives events raised during startup.

```gdscript
func _ready() -> void:
    Flock.events.signed_in.connect(_on_signed_in)
    Flock.events.sign_in_expired.connect(_on_sign_in_expired)
    Flock.events.offline_changed.connect(_on_offline_changed)
```

```csharp
FlockClient.Events.SignedIn += info => GD.Print($"signed in: {info.PlayerId}");
FlockClient.Events.SignInExpired += () => ShowLogin();
FlockClient.Events.OfflineChanged += offline => _banner.Visible = offline;
```

## Every signal

| Signal | Arguments | Fires when |
|---|---|---|
| `initialized` | — | `initialize()` succeeded, including a second call against another environment |
| `initialization_failed` | `error: FlockError` | `initialize()` was refused; the same error the call returned |
| `offline_changed` | `is_offline: bool` | a request never reached the server (`true`); the next exchange completed, `offline_grace_seconds` passed, or `initialize()` moved to another `api_url` (`false`); only on a change |
| `signed_in` | `info: FlockAuthInfo` | a player signed in by any way: sign-in, registration or a restored sign-in |
| `sign_in_renewed` | — | the access token was renewed |
| `sign_in_expired` | — | the server refused the refresh token, so the saved sign-in is gone and the player must sign in again |
| `signed_out` | — | `sign_out()` finished; the sign-in on this device is cleared even when the server could not be reached |
| `sign_in_restored` | `was_restored: bool` | `restore_sign_in()` finished; `false` when there was no sign-in to restore |
| `account_linked` | `provider: String` | a way to sign in was added to the signed-in player |
| `account_unlinked` | `provider: String` | a way to sign in was removed from the signed-in player |
| `session_started` | `session_id: String` | an analytics session began |
| `session_ended` | `summary: FlockSessionSummary` | an analytics session ended, by any path; carries its final figures and the reason |
| `session_paused` | — | the game was backgrounded during an analytics session |
| `session_resumed` | — | the game came back before the session timed out (a session that timed out ends instead) |
| `consent_changed` | `granted: bool` | analytics consent was granted or withdrawn |
| `unread_count_changed` | `count: int` | a read of the notifications reported a different unread count; a player's first count always fires |
| `notification_received` | `notification: FlockNotification` | a read of the notifications returned one not seen before, once each, oldest first; a player's first read is silent |
| `purchase_completed` | `item: FlockShopItem, purchase: FlockPurchaseResult` | while `Flock.store` is started: the player paid and Flock delivered the item, including one paid after it was pending and one an earlier launch left. Once each, or again in a later launch when Google Play did not hear that it was finished: read the wallet and the inventory, never count the events; `item` is null when it can no longer be read |
| `purchase_not_delivered` | `purchase: FlockUndeliveredPurchase` | the player paid Google Play for something Flock could not deliver, once a sign-in for each purchase; it is sent again later. Never raised by a web checkout |

In C# each is an event named in PascalCase (`unread_count_changed` → `UnreadCountChanged`), with the
same typed arguments and an `int` argument as `long`.

`when_initialized()` fires even if initialization already happened, which a plain `connect()` cannot —
useful when your node is created after startup:

```gdscript
Flock.events.when_initialized(_on_ready)
```
