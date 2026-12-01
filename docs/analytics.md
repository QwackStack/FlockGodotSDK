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

A session is the unit everything else is attributed to. One starts automatically when a player signs
in (or agrees to collection while signed in) unless you turn that off, and ends on sign-out, when the
sign-in expires, when another player signs in, and on quit.

```gdscript
var result: FlockResult = await Flock.analytics.start_session().completed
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
reads both as churn. The reason reaches your dashboard on the `session_end` event described below,
because the session route itself has no field for it.

Most ends are not yours to call. The SDK ends a session on sign-out, on quit, and when the player
comes back after being away longer than `FlockConfig.analytics_session_timeout_seconds` — that last
one ends the old session with reason `timeout` and starts a fresh one, so a player returning the next
morning does not report a fourteen-hour session.

Set `FlockConfig.analytics_auto_start_session` to `false` if you would rather start the session when
play actually begins, rather than at sign-in — a launcher or a long menu otherwise counts as
playtime.

A session that ends in a crash is still reported. The SDK leaves a marker on disk while a session is
live; the next launch of the same game finds it, knows the previous process never reached its quit
path, and reports that session before starting a new one. A quit uses the same marker: the quit
records the session's end in it, and the next launch sends that end. With
`analytics_auto_end_on_quit` off, a quit ends nothing and clears the marker as the game closes, so
the session stays open on the server and no crash is reported; a crash before then still is.

## What the SDK records by itself

Four events are recorded without you calling anything. They exist because the session routes carry
only four fields — duration, screens viewed, bounce and end time — so everything else a session knows
about itself needs an event to travel on.

| Event | Category | When | Carries |
|---|---|---|---|
| `sdk_heartbeat` | `system` | every `analytics_heartbeat_interval_seconds` | duration so far, screens viewed, average FPS |
| `session_end` | `session` | every session end, including a timeout rotation | the end reason, session number, duration, screens viewed, bounce, pause count, min/max/average FPS |
| `app_termination` | `session` | the launch after a run whose session end was not sent: a quit or a crash | which session it was, the classification, and roughly when |
| `screen_view` | `navigation` | each `record_screen()` call | the screen name |

`app_termination` carries the one thing worth watching: `classification` is `abnormal` when the game
died in the foreground, `background_kill` when the OS reclaimed it while backgrounded, and `clean`
when it quit properly but the end never reached the server. **Only `abnormal` is a crash.** Mobile
platforms reclaim backgrounded games as routine memory management, and counting that as a fault gives
you a crash rate nobody can act on.

Frame-rate keys are **absent** rather than zero when nothing was sampled — a reported 0 FPS and a
session that never sampled are different facts.

### Where you plug in

```gdscript
Flock.events.session_started.connect(func(session_id: String) -> void: ...)
Flock.events.session_ended.connect(func(info: Dictionary) -> void: ...)
Flock.events.session_paused.connect(...)
Flock.events.session_resumed.connect(...)
```

`session_ended` hands you the full local summary — including `screen_names` and `session_number`,
which the SDK keeps on the device and does not send.

**What the SDK cannot know, and you must call:**

| Call | Because |
|---|---|
| `record_screen(name)` | Only your game knows what a screen is. Nothing is inferred from scene changes. |
| `track_event(name, props)` | Your own funnel steps. |
| `log_exception(...)` | GDScript has no exceptions to catch, so there is no global handler to install — see [Diagnostics](diagnostics.md). |

### Turning them off

`analytics_enabled` off, or consent withheld, stops all four. `analytics_heartbeat_interval_seconds`
at `0` stops the heartbeat alone. `analytics_persist_session` off stops `app_termination`, because
there is no marker to find: a session ended by a quit or a crash then stays open on the server, and
the session number is not kept between launches. `screen_view` stops when you stop calling `record_screen()`.


## Screens and events

Both are recorded locally and delivered later. Neither touches the network, neither can fail because
the server is down, and both are safe to call before anyone has signed in. They need the spool: with
`enable_offline_cache` or `analytics_cache_failed_events` off nothing is recorded, and that includes
the four events the SDK records by itself.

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

Neither returns a request handle, because there is no exchange to hand you: `track_event()` returns
a `bool`, whether the entry reached the spool, and `record_screen()` returns nothing. `record_screen()` is `track_event()` with the event name
`screen_view`.

The optional third argument on `track_event()` is an event category, which is how the dashboard groups
related events.

A name longer than 200 characters (`FlockAnalyticsProvider.MAX_EVENT_NAME_LENGTH`) or a category longer
than 100 (`MAX_EVENT_CATEGORY_LENGTH`) is refused: `track_event()` returns `false` and logs a warning
naming the limits. The server cannot store it, and would fail every event sent in the same batch.

## Transactions

```gdscript
var result: FlockResult = await Flock.analytics.record_transaction(4.99, "USD").completed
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
this for them. Unlike a call you make yourself, those automatic records wait for consent: while
`Flock.analytics.is_collecting()` is false (consent not granted, or `analytics_enabled` off) a purchase
records nothing. A purchase that stopped because its item could not be read was never sent, and
records nothing either.

## Consent

```gdscript
if Flock.analytics.requires_consent() and not Flock.analytics.has_consent_answer():
    show_consent_dialog()

Flock.analytics.grant_consent()
Flock.analytics.withdraw_consent()
```

With `FlockConfig.analytics_require_explicit_consent` on, every recording path is a no-op until the
player agrees — and "nothing is collected" includes disk, not just the network.

Withdrawing stops collection and drops the live session without reporting it. It does **not** erase
what was already spooled; objecting to further processing and demanding erasure are different
requests, and `clear_local_data()` is the second one. It erases the spool and the crash marker of every
game on the install, not only the running game's.

The decision is kept once for the install, not per game: it is the player's privacy decision on this
device, so a game whose `api_url` or `api_key` changes still has it. With `enable_offline_cache` off it
is kept for the launch only, so the player is asked again on the next one.

The consent store is tri-state — granted, withdrawn, or never decided — so `withdraw_consent()` does
something real even on a project that never asked in the first place. `has_consent_answer()` is true
once the player has granted or withdrawn, so a game asks the question only while it is false.
Granting while a player is signed in starts the session their sign-in could not (with
`analytics_auto_start_session` on).

**The gate covers log events too.** A player who opts out stops generating diagnostics as well as
telemetry. If your crash reporting needs to survive an analytics opt-out, that is a product decision
to make deliberately rather than discover.

## Delivery, offline and flushing

Everything except transactions is written to an on-disk spool and drained on a schedule: on an
interval, on reconnect, on authentication, and when the game is backgrounded or loses focus.

```gdscript
print(Flock.analytics.spooled_count(), " waiting, ", Flock.analytics.dropped_count(), " dropped")
var result: FlockResult = await Flock.analytics.flush().completed
var flushed: FlockFlushResult = result.value
if not flushed.nothing_lost():
    push_warning("%d entries refused: %s" % [flushed.refused, flushed.first_refusal])
```

```csharp
FlockResult<FlockFlushResult> result = await FlockClient.Analytics.FlushAsync();
if (result.Ok && !result.Value.NothingLost)
    GD.PushWarning($"{result.Value.Refused} entries refused: {result.Value.FirstRefusal}");
```

Backgrounding is a flush trigger because a backgrounded mobile game may never get another frame — it
is the last reliable chance to deliver. You rarely need `flush()` by hand.

`flush()` completes with a `FlockFlushResult`: `sent`, the entries the server took; `refused`, the
entries dropped because the server refused them for good (or because they failed 50 answered sends,
`MAX_SEND_ATTEMPTS`); and `first_refusal`, why the first went, with the server's error code. Entries
neither sent nor refused are still queued for a later flush, so `nothing_lost()` does not mean the
queue is empty.

What the drain does with a failure:

- **The server refuses a batch for what it holds** (400, 409, 413, 422): each entry is sent again on
  its own, and only an entry the server refuses alone is dropped.
- **The server refuses the request itself** (the game's version or key, or an address it does not
  have): the entries are kept for when the setup is fixed, and each such send counts toward the 50.
- **Each batch holds one player's events.** The server refuses a whole batch for one event whose
  player it cannot find, so one deleted player never costs another's events.
- **The server fails** (a 5xx, a 408, a 429): the entries are kept, and the interval flush waits twice
  as long each time, up to 15 minutes, so an outage is not met with a request every interval. Any
  delivery, or an empty queue, brings it back to `analytics_event_buffer_flush_interval_seconds`. A
  failure the server never answered (offline, a timeout), a 401, a 403 with no code of its own and a
  success that cannot be read (a captive portal's page) leave the wait as it is and spend none of an
  entry's 50 sends.

Withdrawing consent stops sending as well as recording: what was queued stays queued, unsent, until
consent is given again or `clear_local_data()` erases it. A `flush()` asked while another runs completes
with that one's result.

The spool survives a version bump: it is state, not cache, so shipping a build with a new
`game_version_id` cannot delete a player's undelivered events. It is bounded by
`FlockConfig.analytics_max_cached_events`, oldest dropped first, and `dropped_count()` reports what
that cost this run.

The spool, the crash marker and the session number are kept **per game**, the game being the backend
and the API key (`api_url` and `api_key`, `FlockConfig.game_key()`). A project pointed at another
backend or key starts with its own, and what it recorded before waits for that game to start again:
another backend has never seen the player and would refuse it. Consent is kept for the install. What a
build before 0.17.2 kept, one set for every game, is taken over by the first game that starts after the
update.

Events recorded before anyone signs in are attributed to whoever authenticates next. On a single-player
device that is right; on a shared one it over-attributes. Recorded as a caveat rather than solved,
because the alternative is discarding data a player legitimately generated.

## Configuration

Fourteen settings under **Analytics** in `Project > Tools > Flock`, all prefixed `analytics_`.

**`analytics_session_timeout_seconds` deserves a second look before you change it.** It measures time
spent *backgrounded*, checked when the player comes back — not idle time during play. Setting it to
`0` rotates the session on **every** backgrounding, which on desktop means every alt-tab: each
rotation is two requests plus a `session_end` event. That is a legitimate configuration, but it is not
a free one.

Note that the spool settings — `analytics_max_cached_events`, `analytics_cache_flush_batch_size`,
`analytics_event_buffer_flush_interval_seconds` — govern **both** surfaces, log events included,
despite the prefix.

## Related

- [Diagnostics](diagnostics.md) — the other surface on this provider: exceptions, logic errors and debug entries
- [Working offline](offline.md) — what is cached, what is not, and how the spool behaves
- [Error handling](errors.md) — `FlockError` and what a failed call tells you
