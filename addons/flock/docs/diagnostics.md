# Diagnostics (log events)

Exceptions, logic errors and debug entries — what went wrong, for the people who fix it.

← [Back to the README](../README.md)

This is the `log_event` surface. It travels over `/v1/log_event`, separately from
[Analytics](analytics.md), and it is read on a different part of the dashboard by different people.

| | [Analytics](analytics.md) | Log events |
|---|---|---|
| Answers | What did players do? | What went wrong? |
| Read by | Design, product, LiveOps | Engineering |
| Routes | `/v1/analytics/*` | `/v1/log_event` |
| Dashboard | **Dashboards → Game Metrics** | **Diagnostics → Events** / **Diagnostics → Errors** |

**Do not use these to record gameplay.** A level-complete written as a debug entry lands in the
engineering diagnostics stream, where nobody building a retention chart will ever find it, and it will
not appear in Game Metrics at all. Gameplay goes through
[`record_event()`](analytics.md#screens-and-events).

## The three categories

There are exactly three, and which one you pick decides which dashboard view the entry appears in.

| Call | Wire type | Appears on | Use for |
|---|---|---|---|
| `log_debug` | `debug` | **Diagnostics → Events** | Trace and context — things that are not faults |
| `log_logic_error` | `logic_error` | **Diagnostics → Errors** | Something wrong that did not raise |
| `log_exception` | `exception` | **Diagnostics → Errors** | A caught failure, with its stack trace |

All three record locally and return `bool` — whether the entry was saved to be sent. None of them touches
the network, none can fail because the server is down, and all are safe to call before anyone has
signed in. They wait and are sent [on the same schedule](analytics.md#delivery-offline-and-flushing)
as analytics events.

## Debug entries

```gdscript
Flock.analytics.log_debug("matchmaking started", {"queue": "ranked", "region": "eu-west"})
```

```csharp
FlockClient.Analytics.LogDebug("matchmaking started", new Godot.Collections.Dictionary
{
    { "queue", "ranked" }
});
```

Not a fault — context you want beside one when it happens. These are the highest-volume category, so
mind `FlockConfig.analytics_max_cached_events`: a chatty debug loop can push real errors out of the
bounded list of events waiting to be sent.

## Logic errors

Something the game knows is wrong but which did not raise — a state that should have been
unreachable, a validation that failed, an invariant that did not hold.

```gdscript
Flock.analytics.log_logic_error(
    "player ended quest without reward",
    "reward was null at completion",         # what it means
    "QUEST_NO_REWARD",                       # your error code
    "quest.completed and reward == null",   # the expression that failed
    {"quest_id": quest.id},                  # error_data — what the failure carried
    {"save_slot": 2})                        # extra_data — context you want attached
```

`log_logic_error()` and `log_exception()` start the same way: the message, what went wrong, then your
error code.

`error_data` and `extra_data` are two separate fields on the wire and mean different things: what the
failure carried, versus what your game wants attached to it. Folding your own context into
`error_data` puts it in the column the dashboard reads as fault detail.

## Exceptions

```gdscript
Flock.analytics.log_exception("save failed", "disk full", "SAVE_IO", {"path": path})
```

```csharp
FlockClient.Analytics.LogException("save failed", "disk full", "SAVE_IO");
```

The stack trace is captured for you. You can pass your own as the last argument, and it wins if you
do — whoever caught the failure was there, and a trace captured inside the logger describes the
logger's own call site instead.

**A release export carries no trace by default.** Godot keeps no GDScript call stack in a release
build, so the entry arrives with its message and data but no frames. Debug exports and the editor
always have the trace.

- **Godot 4.5 and later:** turn on `debug/settings/gdscript/always_track_call_stacks` (**Project
  Settings › Debug › Settings › GDScript › Always Track Call Stacks**; if it is not listed, turn on
  Advanced Settings). The editor asks to restart after the change. It costs a little on every script
  call.
- **Godot 4.4:** there is no such setting, so a release export never has a trace, and the game's own
  `get_stack()` is empty there too. Describe where the failure happened in the message or the error
  data instead.

Trace capture is skipped when the events waiting to be sent are already at that limit, because symbol resolution is the expensive
part and an error storm must not pay for entries that will be evicted the moment they arrive.

### Errors your game did not handle

On Godot 4.5 and later the SDK also reports, as exceptions, the errors your game raised and did not
handle: a script's runtime error and every `push_error()`, engine or shader error, from any thread. Each
arrives with its own stack trace when the build keeps one (above), and `extra_data` saying where:
`exception_source` (`script_error` or `engine_error`), `file`, `line` and `function`. Warnings are
not reported, nor the SDK's own errors (a `[Flock]` message, or one raised inside the addon's
folder). They are still printed to the console as before. The count of errors heard during a session
travels on the `app_termination` the next launch reports for it as `unhandled_exception_count`.

An error that repeats is reported once, then once more as a summary with `repeat_count` when
`analytics_exception_repeat_window_seconds` (60 by default) has passed (its `extra_data` carries
`repeat_window_seconds` too), so an error raised every
frame sends two entries a minute rather than sixty a second. A launch reports at most 100 different
faults; past that, a debug entry `exception_reports_held_back` says how many were held back. Giving consent, withdrawing it
and `clear_local_data()` drop the errors not reported yet and start both counts again.

`analytics_capture_exceptions` off, or `analytics_enabled` off, turns this off. On Godot 4.4 the engine has no way to hear its
errors, so nothing is reported for you there: call `log_exception()` where you handle a failure. The SDK
says so in the console at start-up and, once per build, with a debug entry `exception_capture_limited` on
**Diagnostics** (`extra_data`: `engine_version`, and `script_errors`, `engine_errors` and `crashes` saying
what it can report), so an exported game's missing errors are explained where you read them.

## What this surface is not

**Not the engine console.** `print()` and `push_error()` stay local. These calls send to the backend.

**Not a handler.** Reporting an error your game did not handle (above) changes nothing about it: it
is still printed, and the game carries on as the engine decides. A failure your game handles itself
is yours to report with `log_exception()`.

**Not free of the consent gate.** All three are gated by
[`is_collecting()`](analytics.md#consent), so a player who opts out of analytics stops generating
diagnostics too. If crash reporting needs to survive an analytics opt-out in your game, that is a
product decision worth making deliberately.

## Related

- [Analytics](analytics.md) — the other surface on this provider: sessions, screens, events, transactions
- [Error handling](errors.md) — `FlockError`, the codes a failed SDK call returns, and their hints
- [Working offline](offline.md) — how events wait to be sent when the server is unreachable
