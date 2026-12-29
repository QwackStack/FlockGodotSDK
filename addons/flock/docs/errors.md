# When something fails

What a FlockError carries, and how to get a next step out of it.

← [Back to the README](../README.md)

`FlockError` carries what is wrong in `message` (the server's own reason when it gave one, otherwise
what the status means, such as `The server found nothing at this address`), and a `hint()` saying how
to fix it. `server_message` (`ServerMessage` in C#) holds the server's own reason alone, and is empty
when the failure carries no Flock error code or the server gave no reason. `reached_server()`, `is_transient()` and
`is_permanently_refused()` (`ReachedServer`, `IsTransient`, `IsPermanentlyRefused`) say whether the server answered, whether
the same call may work later, and whether it was refused for good. `outcome_unknown` (`OutcomeUnknown`) is true when a
purchase, a store purchase's redemption, a consume or a grant of funds failed, or was cancelled after it was sent, but may have gone through. Error codes are constants on `FlockError` in both
languages, the SDK's own (`FlockError.TIMEOUT`) and the server's (below), and C#'s `FlockResult<T>.ValueOr(fallback)` gives the value or a fallback. `describe()`
gives you the message and the hint:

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

Every feature code the server sends that this SDK knows is a constant on `FlockError` too, named after the
code itself, so the name can be read off a log line: `multiplayer.session_full` is
`FlockError.MULTIPLAYER_SESSION_FULL`, `shop.insufficient_funds` is `FlockError.SHOP_INSUFFICIENT_FUNDS`.
Compare with the constant rather than a typed string, which a typo turns into a check that never
matches:

```gdscript
if bought.error_code() == FlockError.SHOP_INSUFFICIENT_FUNDS:
    show_top_up_offer()
```

```csharp
if (bought.ErrorCode == FlockError.SHOP_INSUFFICIENT_FUNDS)
    ShowTopUpOffer();
```

A code newer than this SDK has no constant; it still arrives in `error_code()` as the server's string. So does
one code with no feature prefix, `conflict`: two requests racing on something the server keeps one of. Compare
it as `"conflict"`; `FlockError.CONFLICT` is the SDK's own code for a 409 that carried no code at all.
