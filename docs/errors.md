# When something fails

What a FlockError carries, and how to get a next step out of it.

← [Back to the README](../README.md)

`FlockError` carries the server's `message`, and — for codes the SDK has advice for — a `hint()`
naming the next step. `describe()` gives you both:

```gdscript
if not result.ok:
    push_warning(result.error.describe())
    # OAuth authentication failed
    # Fix: The server rejected the provider credential. In the order worth checking: …
```

```csharp
if (!result.Ok)
    GD.PushWarning(result.Error.Describe());
```

Hints are for you, not for players: they name config fields and dashboard settings. `hint()` returns
an empty string for codes with no advice, which is the normal case — show the message alone then.

`result.error_code()` is safe to compare without a null check, on both languages
(`result.ErrorCode` in C#), which matters because a failed call has an error and a successful one
does not.
