# When something fails

What a FlockError carries, and how to get a next step out of it.

← [Back to the README](../README.md)

`FlockError` carries what is wrong in `message` (the server's own reason when it gave one, otherwise
what the status means, such as `The server found nothing at this address`), and a `hint()` saying how
to fix it. `describe()` gives you both:

```gdscript
if not result.ok:
    push_warning(result.error.describe())
    # OAuth authentication failed
    # Fix: The server rejected the provider credential. In the order worth checking: …
```

```csharp
if (!result.Ok)
    GD.PushWarning(result.Error.ToString());   // the code, the message, then "Fix: ..."
```

Hints are for you, not for players: they name config fields and dashboard settings. `hint()` is never
empty: a code with no advice of its own gets the advice for its kind of failure. Every failure Flock's
game API sends carries a code, so an answer without one came from something else (a proxy, a captive
portal, an `api_url` that points at another server) and the hint says so; a code newer than this SDK
is named in the hint. `FlockErrorHints.for_code()` still answers an empty string for a code with no
table entry.

`result.error_code()` is safe to compare without a null check, on both languages
(`result.ErrorCode` in C#), which matters because a failed call has an error and a successful one
does not.
