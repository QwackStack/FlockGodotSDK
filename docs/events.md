# Events

The SDK's lifecycle signals, and how to receive ones raised before your node existed.

← [Back to the README](../README.md)

`Flock.events` publishes SDK lifecycle events. Signals are always emitted deferred, so a handler
connected in your `_ready()` still receives events raised during startup.

```gdscript
func _ready() -> void:
    Flock.events.authenticated.connect(_on_authenticated)
    Flock.events.auth_expired.connect(_on_auth_expired)
    Flock.events.offline_changed.connect(_on_offline_changed)
```

```csharp
FlockClient.Events.Authenticated += info => GD.Print($"signed in: {info.PlayerId}");
FlockClient.Events.AuthExpired += () => ShowLogin();
FlockClient.Events.OfflineChanged += offline => _banner.Visible = offline;
```

`when_initialized()` fires even if initialization already happened, which a plain `connect()` cannot —
useful when your node is created after startup:

```gdscript
Flock.events.when_initialized(_on_ready)
```
