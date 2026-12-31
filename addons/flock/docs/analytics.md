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
| Calls | `start_session`, `end_session`, `record_screen`, `record_event`, the tracking plan's `record_level_start` and its siblings, `record_transaction` | `log_debug`, `log_logic_error`, `log_exception` |

A crash is not a funnel step. Recording a level-complete as a debug entry puts your game's telemetry
in the engineering diagnostics stream, where nobody building a retention chart will find it — and the
reverse buries a real fault in a funnel. Pick the surface by the question you want answered, not by
which method name is closest to hand.

## Sessions

A session is the unit everything else is attributed to. One starts automatically when a player signs
in (or agrees to collection while signed in) unless you turn that off, and ends on sign-out, when the
sign-in expires, when another player signs in, on quit, and when `initialize()` runs again (as
`restarted`).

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

`end_session()` takes a reason, `ended_by_the_game` unless you pass another. It matters: a player
leaving and a player timing out are opposite signals, and a funnel that cannot tell them apart reads
both as churn. The reason reaches your dashboard on the `session_end` event described below, because
the session route itself has no field for it. The reasons are constants on `FlockAnalyticsSession`:

| Reason | When |
|---|---|
| `ended_by_the_game` | your game called `end_session()` |
| `quit` | the game quit |
| `sign_out` | the player signed out, or the sign-in expired |
| `player_changed` | another player signed in without a sign-out first |
| `timeout` | the player came back after being away too long (below) |
| `restarted` | `initialize()` ran again |
| `unexpected_exit` | the game crashed or was killed; sent on the next launch |

Most ends are not yours to call. The SDK ends a session on sign-out, on quit, when `initialize()` runs
again, and when the player
comes back after being away for `FlockConfig.analytics_session_timeout_seconds` or longer — that last
one ends the old session with reason `timeout` and starts a fresh one, so a player returning the next
morning does not report a fourteen-hour session.

A close request or an Android back press is a quit only when the engine quits on it
(`get_tree().auto_accept_quit`, `get_tree().quit_on_go_back`). With either turned off, your game may
decline the request, and the session goes on.

Set `FlockConfig.analytics_auto_start_session` to `false` if you would rather start the session when
play actually begins, rather than at sign-in — a launcher or a long menu otherwise counts as
playtime.

A session that ends in a crash is still reported. The SDK leaves a marker on disk while a session is
live; the next launch of the same game finds it, knows the previous process never reached its quit
path, and reports that session before starting a new one. A quit uses the same marker: the quit
records the session's end in it, and the next launch sends that end. An end that launch cannot send
either stays on disk, and each later launch tries it until the server takes it or refuses it for good. A launch
that may not collect (no consent, or `analytics_enabled` off) deletes it unsent. With
`analytics_auto_end_on_quit` off, a quit ends nothing and clears the marker as the game closes, so
the session stays open on the server and no crash is reported; a crash before then still is.

## What the SDK records by itself

These events are recorded without you calling anything. Most exist because the session routes carry
only four fields — duration, screens viewed, bounce and end time — so everything else a session knows
about itself needs an event to travel on.

| Event | Category | When | Carries |
|---|---|---|---|
| `app_open` | `app` | every launch | the `flock_` parameters below |
| `first_launch` | `app` | the first launch on a device that never played this game | |
| `app_update` | `app` | the first launch after the game's version (`application/config/version`) changed | `previous_app_version` |
| `session_end` | `session` | every session end, including a timeout rotation and a crash | `reason`, `duration_seconds` (whole seconds), `screens_viewed`, `is_bounce`, `session_number`, `is_first_session`, `pause_count`, `average_fps`, `min_fps` |
| `screen_view` | `screen` | each `record_screen()` call | `screen_name` |
| `store_purchase` | `store` | a payment in Google Play the player closed, that failed, or that waits to be paid (`Flock.store`); a paid purchase is recorded by the server | `outcome` (`cancelled`, `failed` or `deferred`), `store` (`google_play`), `item_id`, `product_id` |
| `performance_window` | `playtest` | every ten seconds of play, with `analytics_track_performance` on | frame times (median, 95th and 99th percentile), hitches (frames of `analytics_hitch_frame_time_ms` or more, 60 by default), memory, and the scene as `map` |
| `level_loaded` | `playtest` | each change of the current scene, with `analytics_track_performance` on | `map`, `previous_map`, `load_seconds` |

`first_launch` is not recorded on a device that already played the game before this version of the SDK
remembered it: one with a session number or a consent answer saved by an earlier launch. A crashed
session's `session_end` arrives with the next launch, under the crashed session, with reason
`unexpected_exit`. A session is a bounce when it lasted less than `analytics_bounce_threshold_seconds`.

**Every event carries the `flock_` parameters**, yours included, so any chart can be broken down without
your game sending them: `flock_platform` (`windows`, `macos`, `linux`, `android`, `ios`, `web`),
`flock_os`, `flock_device_model`, `flock_language` (a language tag such as `en-US`),
`flock_app_version`, `flock_sdk_version` and, during a session, `flock_session_number`. A value the
device cannot give is left out rather than sent empty, and a key your own properties already hold keeps
your value.

The performance events are off by default because they cost a little every frame. Turn on
`analytics_track_performance` for a playtest build; the map is the scene file's name (`forest` for
`res://levels/forest.tscn`). Frames while the game is paused count, as a pause menu still draws them; the
first frame back from the background does not. Memory is the engine's own (Godot has no reading of the whole
process's), and is left out of an exported release build, which does not track it.

**A crash is reported on the next launch as a debug log entry, `app_termination`**, read on
**Diagnostics**, not as an analytics event, whether or not a session was running: a crash on the
title screen before sign-in counts too. Its `extra_data` says which session it was
(`previous_session_id`, left out when none was running), roughly when it died (`last_alive_at`), the game and SDK versions that ran it
(`app_version`, `sdk_version`), `unhandled_exception_count`, and the one thing worth watching:
`classification` is `abnormal` when the game died in the foreground and `background_kill` when the OS
reclaimed it while backgrounded. **Only `abnormal` is a crash.** Mobile platforms reclaim backgrounded
games as routine memory management, and counting that as a fault gives you a crash rate nobody can act
on. A quit sends no `app_termination`: when its session end could not be sent before the game closed,
the next launch just delivers it.

Frame-rate keys are **absent** rather than zero when nothing was sampled — a reported 0 FPS and a
session that never sampled are different facts.

### Where you plug in

```gdscript
Flock.events.session_started.connect(func(session_id: String) -> void: ...)
Flock.events.session_ended.connect(func(summary: FlockSessionSummary) -> void: ...)
Flock.events.session_paused.connect(...)
Flock.events.session_resumed.connect(...)
```

`session_ended` hands you the full local summary as a `FlockSessionSummary` — including `screen_names`,
which the SDK keeps on the device and does not send. While a session is live,
`Flock.analytics.session_summary()` returns the same model with the figures so far, and `null` when
there is no session.

**What the SDK cannot know, and you must call:**

| Call | Because |
|---|---|
| `record_screen(name)` | Only your game knows what a screen is. Nothing is inferred from scene changes. |
| `record_event(name, props)` | Your own funnel steps. |
| `log_exception(...)` | A failure your game handled itself. Errors it did not handle are reported for you on Godot 4.5 and later — see [Diagnostics](diagnostics.md). |

### Turning them off

`analytics_enabled` off, or consent withheld, stops all of them and `app_termination`.
`analytics_send_default_events` off stops all of them too, but not `app_termination`, which is a log
entry, nor the performance events, which you asked for by turning
`analytics_track_performance` on; `record_screen()` still counts the screen in the session's
`screens_viewed`, and the session itself still starts and ends on the server. `analytics_persist_session` off stops `app_termination`, because
there is no marker to find: a session ended by a quit or a crash then stays open on the server, and
the session number is not kept between launches. `screen_view` stops when you stop calling `record_screen()`.


## Screens and events

Both are recorded locally and delivered later. Neither touches the network, neither can fail because
the server is down, and both are safe to call before anyone has signed in. They need somewhere to wait:
with `offline_cache_enabled` or `analytics_cache_failed_events` off, or `analytics_max_cached_events` at
`0`, nothing is recorded, and that includes the events the SDK records by itself.

```gdscript
Flock.analytics.record_screen("shop")
Flock.analytics.record_event("level_complete", {"level": 3, "seconds": 41.2})
Flock.analytics.record_event("boss_defeated", {"boss": "ice_golem"}, "progression")
```

```csharp
FlockClient.Analytics.RecordScreen("shop");
FlockClient.Analytics.RecordEvent("level_complete", new Godot.Collections.Dictionary
{
    { "level", 3 }, { "seconds", 41.2 }
});
```

Neither returns a request handle, because there is no exchange to hand you: `record_event()` returns
a `bool`, whether the entry was saved to be sent, and `record_screen()` returns nothing. `record_screen()`
counts the screen in the session and records `screen_view`, one of the SDK's own events: it stops with
`analytics_send_default_events` off, and a blank name records nothing.

The optional third argument on `record_event()` is an event category, which is how the dashboard groups
related events.

A name the SDK sends itself (`session_end`, `app_open`, `screen_view` and the rest in
`FlockAnalyticsProvider.RESERVED_EVENT_NAMES`) is refused: `record_event()` returns `false` and logs a
warning, because your event would be counted as the SDK's.

### The tracking plan

Eight calls record the events most games need, under names and properties every Flock dashboard
already understands. Every argument is optional; leave one out with `null` and it is not sent. The last
argument is a dictionary of your own properties, sent beside them.

```gdscript
Flock.analytics.record_level_start(3, "hard")
Flock.analytics.record_level_complete(3, 1200, 45, 2)
Flock.analytics.record_match_complete("duel", FlockAnalyticsProvider.MATCH_RESULT_WIN, 12, 300, 4)
```

```csharp
FlockClient.Analytics.RecordLevelComplete(3, 1200, durationSeconds: 45);
```

| Call | Event | Category |
|---|---|---|
| `record_level_start(level, difficulty)` | `level_start` | `gameplay` |
| `record_level_complete(level, score, duration_seconds, stars)` | `level_complete` | `gameplay` |
| `record_level_fail(level, reason, duration_seconds)` | `level_fail` | `gameplay` |
| `record_checkpoint(level, checkpoint)` | `checkpoint_start` | `gameplay` |
| `record_tutorial_step(step, step_name)` | `tutorial_step` | `ui` |
| `record_settings_change(setting, value)` | `settings_change` | `ui` |
| `record_match_start(mode, map, team_size)` | `match_start` | `gameplay` |
| `record_match_complete(mode, result, score, duration_seconds, kills)` | `match_complete` | `gameplay` |

Each argument is sent under its own name. `result` is `win`, `loss` or `draw`
(`FlockAnalyticsProvider.MATCH_RESULT_WIN` and its siblings).

A name longer than 200 characters (`FlockAnalyticsProvider.MAX_EVENT_NAME_LENGTH`) or a category longer
than 100 (`MAX_EVENT_CATEGORY_LENGTH`) is refused: `record_event()` returns `false` and logs a warning
naming the limits. The server cannot store it, and would fail every event sent in the same batch.

## Transactions

```gdscript
var result: FlockResult = await Flock.analytics.record_transaction(4.99, "USD").completed
if result.ok and result.value.has_transaction_id():
    reconcile(result.value.transaction_id)
```

```csharp
var result = await FlockClient.Analytics.RecordTransactionAsync(4.99, "USD");
```

The currency is required. A transaction is a purchase that went through unless you say otherwise:
the type defaults to `FlockAnalyticsProvider.TRANSACTION_PURCHASE` and the status to
`FlockAnalyticsProvider.STATUS_PURCHASED`. Everything else is an optional key of the third argument,
`details`: `shop_item_id`, `quantity`, `transaction_type`, `status`, `payment_provider`,
`external_transaction_id` and `currency_id`. Any other key fails with `flock.invalid_argument`, naming it, and
nothing is sent.

```gdscript
await Flock.analytics.record_transaction(4.99, "USD", {
    "shop_item_id": item_id,
    "payment_provider": "steam",
    "external_transaction_id": receipt_id,
}).completed
```

Sent immediately rather than saved to be sent later. Transactions are rare, and the server issues the
transaction id on the response — waiting would mean an id that arrives minutes later or not at all, and that id is
the one value you may need promptly to reconcile against a store receipt.

A transaction is sent again only when the server answers 429 (too many requests), up to
`FlockConfig.max_attempts` sends: nothing was recorded then. If the last send is answered 429
too (`result.error.status`), as when the studio is over its plan's limit, nothing was recorded and the game may call
again later. After any other failure it may be recorded already, so the SDK does not send it again.

**Transactions are exempt from the consent gate**, and deliberately so: a transaction record is part
of the commercial record of a purchase rather than behavioural telemetry, and is kept under a
different basis. Gated, a player who opted out of analytics would silently stop generating the records
a refund or a chargeback is resolved from. `FlockConfig.analytics_enabled` still switches them off.

A real-money item is recorded by Flock's server, not by the SDK: do not record one either. Other purchases
made with `Flock.shop.purchase()` and `purchase_for_player()` report themselves here automatically — you do not need to call
this for them. Each is recorded for the player who bought and that player's session, as they were when
the purchase started, even if another player has signed in by the time it answers; a purchase made for
another player with `purchase_for_player()` is recorded under that player. Unlike a call you make yourself, those automatic records wait for consent: while
`Flock.analytics.is_collecting()` is false (consent not granted, or `analytics_enabled` off) a purchase
records nothing, and one still waiting to be sent is dropped when consent is withdrawn or `clear_local_data()` runs. A purchase that stopped because its item could not be read was never sent, and
records nothing either. A Google Play or App Store purchase redeemed through `Flock.shop` is recorded by Flock's server:
do not record it with this call, or the sale counts twice.

## Consent

```gdscript
if Flock.analytics.requires_consent() and not Flock.analytics.has_consent_answer():
    show_consent_dialog()

Flock.analytics.grant_consent()
Flock.analytics.withdraw_consent()
```

With `FlockConfig.analytics_require_explicit_consent` on, every recording path is a no-op until the
player agrees — and "nothing is collected" includes disk, not just the network.

Withdrawing stops collection and drops the live session, and any session end still waiting to be sent, without
reporting them. It does **not** erase
the events already waiting to be sent; objecting to further processing and demanding erasure are different
requests, and `clear_local_data()` is the second one. It erases the events and session ends waiting to be sent and the crash marker of every
game on the install, not only the running game's, and the errors this running game captured and has not reported. The live session is erased too and is not ended on the server, so it
stays open there; with a player signed in and `analytics_auto_start_session` on, a new session starts.

The decision is kept once for the install, not per game: it is the player's privacy decision on this
device, so a game whose `api_url` or `api_key` changes still has it. With `offline_cache_enabled` off it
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

Everything except transactions is saved on disk and sent on a schedule: on an interval, on reconnect,
on authentication, and when the game is backgrounded or loses focus. Events waiting to be sent are saved
as plain JSON, and a whole number is read back as a whole number, so an event sent on a later launch
says the same as it would have on the launch that recorded it: a `3` in an event's properties arrives
as `3`, not `3.0`.

```gdscript
print(Flock.analytics.waiting_event_count(), " waiting, ", Flock.analytics.dropped_count(), " dropped")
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
entries dropped because the server refused them for good (or because they failed 50 answered sends);
and `first_refusal`, why the first went, with the server's error code. Entries
neither sent nor refused are still queued for a later flush, so `nothing_lost()` does not mean the
queue is empty.

How a failed send is handled:

- **The server refuses a batch for what it holds** (400, 409, 413, 422): each entry is sent again on
  its own, and only an entry the server refuses alone is dropped.
- **The server refuses the game's key or version** (a `game.*` or `game_version.*` code): the entries
  are kept, up to `analytics_max_cached_events`, and such a send spends none of the 50. They are sent
  once the version is right, or the server accepts the same key again. A refused version also makes
  the interval flush wait longer, as a failing server does below.
- **The address is one the server does not have** (a 404 with no code): the entries are kept, and each
  such send counts toward the 50.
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

The events waiting to be sent survive a version bump: they are state, not cache, so shipping a build with a new
`game_version_id` cannot delete a player's undelivered events. It is bounded by
`FlockConfig.analytics_max_cached_events`, oldest dropped first, and `dropped_count()` reports what
that cost this run.

The events and session ends waiting to be sent, the crash marker and the session number are kept **per game**, the game being the backend
and the API key (`api_url` and `api_key`, `FlockConfig.game_key()`). A project pointed at another
backend or key starts with its own, and what it recorded before waits for that game to start again:
another backend has never seen the player and would refuse it. Consent is kept for the install.

Events recorded before anyone signs in are attributed to whoever signs in next. On a single-player
device that is right; on a shared one it over-attributes. Recorded as a caveat rather than solved,
because the alternative is discarding data a player legitimately generated.

## Configuration

Eighteen settings under **Analytics** on the Advanced tab of `Project > Tools > Flock > Open Flock setup`,
all prefixed `analytics_`.

**`analytics_session_timeout_seconds` deserves a second look before you change it.** It measures time
spent *backgrounded*, checked when the player comes back — not idle time during play. Setting it to
`0` rotates the session on **every** backgrounding, which on desktop means every alt-tab: each
rotation is two requests plus a `session_end` event. That is a legitimate configuration, but it is not
a free one.

Note that the settings for events waiting to be sent — `analytics_max_cached_events`, `analytics_cache_flush_batch_size`,
`analytics_event_buffer_flush_interval_seconds` — govern **both** surfaces, log events included,
despite the prefix.

## Related

- [Diagnostics](diagnostics.md) — the other surface on this provider: exceptions, logic errors and debug entries
- [Working offline](offline.md) — what is cached, what is not, and how events wait to be sent
- [Error handling](errors.md) — `FlockError` and what a failed call tells you
