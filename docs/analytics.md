# Analytics

Sessions, screens, gameplay events and transactions — what your players did.

← [Back to the README](../README.md)

`Flock.analytics` carries two surfaces that are easy to confuse and must not be. This page covers the
first one. The second — developer diagnostics — is [Diagnostics](diagnostics.md), and it is a genuinely
different thing.

| | Analytics | [Log events](diagnostics.md) |
|---|---|---|
| Answers | What did players do? | What went wrong? |
| Read by | Design, product, LiveOps | Engineering |
| Routes | `/v1/analytics/*` | `/v1/log_event` |
| Dashboard | **Dashboards → Game Metrics** | **Diagnostics → Events** / **Diagnostics → Errors** |
| Calls | `start_session`, `end_session`, `record_screen`, `track_event`, `record_transaction` | `log_debug`, `log_logic_error`, `log_exception` |

A crash is not a funnel step. Recording a level-complete as a debug entry puts your game's telemetry
in the engineering diagnostics stream, where nobody building a retention chart will find it — and the
reverse buries a real fault in a funnel. Pick the surface by the question you want answered, not by
which method name is closest to hand.

## Sessions

A session is the unit everything else is attributed to. One starts automatically unless you turn that
off, and ends on quit.

```gdscript
var result := await Flock.analytics.start_session().completed
if result.ok:
    print("session ", result.value)

await Flock.analytics.end_session().completed
```

```csharp
var result = await FlockClient.Analytics.StartSessionAsync();
await FlockClient.Analytics.EndSessionAsync();
```

`end_session()` takes a reason — `manual`, `logout`, `timeout`, `quit` or `restarted`. It matters: a
player leaving and a player timing out are opposite signals, and a funnel that cannot tell them apart
reads both as churn.

Set `FlockConfig.analytics_auto_start_session` to `false` if you would rather start the session when
play actually begins, rather than at initialization — a launcher or a long menu otherwise counts as
playtime.

A session that ends in a crash is still reported. The SDK leaves a marker on disk while a session is
live; the next launch finds it, knows the previous process never reached its quit path, and reports
that session before starting a new one.

## Screens and events

Both are recorded locally and delivered later. Neither touches the network, neither can fail because
the server is down, and both are safe to call before anyone has signed in.

```gdscript
Flock.analytics.record_screen("shop")
Flock.analytics.track_event("level_complete", {"level": 3, "seconds": 41.2})
Flock.analytics.track_event("boss_defeated", {"boss": "ice_golem"}, "progression")
```

```csharp
FlockClient.Analytics.RecordScreen("shop");
FlockClient.Analytics.TrackEvent("level_complete", new Godot.Collections.Dictionary
{
    { "level", 3 }, { "seconds", 41.2 }
});
```

They return `bool` — whether the entry reached the spool — rather than a request handle, because
there is no exchange to hand you. `record_screen()` is `track_event()` with the event name
`screen_view`.

The optional third argument on `track_event()` is an event category, which is how the dashboard groups
related events.

## Transactions

```gdscript
var result := await Flock.analytics.record_transaction(4.99, "USD").completed
if result.ok and result.value.has_transaction_id():
    reconcile(result.value.transaction_id)
```

```csharp
var result = await FlockClient.Analytics.RecordTransactionAsync(4.99f, "USD");
```

Sent immediately rather than spooled. Transactions are rare, and the server issues the transaction id
on the response — spooling would mean an id that arrives minutes later or not at all, and that id is
the one value you may need promptly to reconcile against a store receipt.

**Transactions are exempt from the consent gate**, and deliberately so: a transaction record is part
of the commercial record of a purchase rather than behavioural telemetry, and is kept under a
different basis. Gated, a player who opted out of analytics would silently stop generating the records
a refund or a chargeback is resolved from. `FlockConfig.analytics_enabled` still switches them off.

Purchases made through `Flock.shop` report themselves here automatically — you do not need to call
this for them.

## Consent

```gdscript
if Flock.analytics.requires_consent():
    show_consent_dialog()

Flock.analytics.grant_consent()
Flock.analytics.withdraw_consent()
```

With `FlockConfig.analytics_require_explicit_consent` on, every recording path is a no-op until the
player agrees — and "nothing is collected" includes disk, not just the network.

Withdrawing stops collection and clears what was already spooled. It does **not** erase everything the
SDK holds; objecting to further processing and demanding erasure are different requests, and
`clear_local_data()` is the second one.

The consent store is tri-state — granted, withdrawn, or never decided — so `withdraw_consent()` does
something real even on a project that never asked in the first place.

**The gate covers log events too.** A player who opts out stops generating diagnostics as well as
telemetry. If your crash reporting needs to survive an analytics opt-out, that is a product decision
to make deliberately rather than discover.

## Delivery, offline and flushing

Everything except transactions is written to an on-disk spool and drained on a schedule: on an
interval, on reconnect, on authentication, when the game is backgrounded, and at session end.

```gdscript
print(Flock.analytics.spooled_count(), " waiting, ", Flock.analytics.dropped_count(), " dropped")
var result := await Flock.analytics.flush().completed
```

Backgrounding is a flush trigger because a backgrounded mobile game may never get another frame — it
is the last reliable chance to deliver. You rarely need `flush()` by hand.

The spool survives a version bump: it is state, not cache, so shipping a build with a new
`game_version_id` cannot delete a player's undelivered events. It is bounded by
`FlockConfig.analytics_max_cached_events`, oldest dropped first, and `dropped_count()` reports what
that cost this run.

Events recorded before anyone signs in are attributed to whoever authenticates next. On a single-player
device that is right; on a shared one it over-attributes. Recorded as a caveat rather than solved,
because the alternative is discarding data a player legitimately generated.

## Configuration

Fourteen settings under **Analytics** in `Project > Tools > Flock`, all prefixed `analytics_`. Note
that the spool settings — `analytics_max_cached_events`, `analytics_cache_flush_batch_size`,
`analytics_event_buffer_flush_interval_seconds` — govern **both** surfaces, log events included,
despite the prefix.

## Related

- [Diagnostics](diagnostics.md) — the other surface on this provider: exceptions, logic errors and debug entries
- [Working offline](offline.md) — what is cached, what is not, and how the spool behaves
- [Error handling](errors.md) — `FlockError` and what a failed call tells you
