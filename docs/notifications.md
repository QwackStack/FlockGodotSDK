# Notifications

The signed-in player's inbox: what arrived, how many are unread, and marking them read.

← [Back to the README](../README.md)

Every call needs a signed-in player — an inbox belongs to one.

```gdscript
var page := await Flock.notifications.get_inbox().completed        # newest first, 50 a page
var unread := await Flock.notifications.get_unread_count().completed
var bell := await Flock.notifications.get_summary(5).completed     # the count and the newest 5, one call

await Flock.notifications.mark_read(page.value.items[0].id).completed
await Flock.notifications.mark_all_read().completed
```

```csharp
var summary = await FlockClient.Notifications.GetSummaryAsync(5);
foreach (FlockNotification n in summary.Value.Items)
    GD.Print($"{n.Title} {(n.IsRead ? "" : "(new)")}");
```

## Reacting to arrivals

```gdscript
func _ready() -> void:
    Flock.events.unread_count_changed.connect(func(count): badge.text = str(count))
    Flock.events.notification_received.connect(func(n: FlockNotification): toast(n.title))
```

**Nothing polls.** The inbox routes are metered, so your game decides when to refresh, and
`get_summary()` is the cheapest way to do it. Both signals ride the reads you make:

- `unread_count_changed` carries a count the server just reported — from `get_unread_count()`,
  `get_summary()` and `mark_all_read()`, which reports `0`. It fires only when the count moves, and
  always for a newly signed-in player's first count.
- `notification_received` fires once per notification the SDK has not surfaced before, **oldest
  first**, from `get_inbox()` and `get_summary()`. "Received" means first seen by a read: there is no
  realtime channel, and a push notification wakes the device, not your game.

**A player's first read is silent**, so mail that was already waiting does not arrive as a burst.
Only a read that can see the newest notifications counts as that first read — an unread-only page, a
page after the first, or `get_summary(0)` does not.

What has been announced is remembered **per player**, and — with the offline cache on, which is the
default — it survives a restart, a sign-out, a `clear_cache()` and a build shipping a new game
version. With `enable_offline_cache = false` there is nowhere to keep it: the events still fire while
the game runs, but the first read after a restart is silent again, so anything that arrived while
the game was closed is not announced. Two notifications created in the same instant are both
announced, and so is a burst larger than one read: `get_summary(5)` announces the five it shows, and
the rest arrive as soon as a read reaches back to what was already announced — the first page of
`get_inbox()`, for one.

## Reading a notification

`is_read()` and `has_campaign()` are the tests: `read_at` and `campaign_id` arrive as null when
absent. `type` is the dashboard template's category and `severity` is usually `info`, `warning` or
`critical` — both are plain strings, because neither set is fixed.

Read `data` through the typed getters. Every JSON number arrives as a float in Godot, so a `7` the
sender wrote is `7.0` in the dictionary:

```gdscript
var level := n.get_data_int("level", 1)     # 7, not 7.0 — and 2.5 answers the fallback
var link := n.get_data_string("deep_link")
```

## Paging

`get_inbox(unread_only, page, limit)` pages from 1. `has_more()` counts against `total`, so a last
page that happens to be exactly full still says there is nothing more.

## Offline and signing out

The inbox, the count and the summary are cached **per player** and served only while the server
cannot be reached, so a notifications screen still shows the last-known list. A count answered from
that cache is returned to the caller but **not** raised through `unread_count_changed` — it is an old
answer, and raising it would repaint a badge with mail that may no longer exist.

Marking read is never cached or queued: replayed later, a read receipt would mark mail the player
never saw, so it fails while offline instead. A successful `mark_read()` drops the cached count and
summaries, which it has just made wrong; `mark_all_read()` also caches a count of `0`, so going
offline right afterwards cannot bring the old number back. Cached inbox pages are kept, and may
show a stale read flag until the next read reaches the server. A count or summary that was already on
its way when you marked read is still returned to its caller, but not raised or cached: it predates
the write.

Signing out — or a session the server has expired — drops the departing player's cached inbox,
including a read that lands after it. `clear_cache()` drops the signed-in player's cache without
signing out, and never touches anyone else's.

## Errors

| Code | Meaning |
|---|---|
| `flock.not_signed_in` | No player is signed in. Nothing was sent. |
| `flock.invalid_argument` | A `page` or `limit` below 1, a negative summary limit, or an empty id. Nothing was sent. |
| `request.not_found` | `mark_read` with an id this player does not own. |
| `flock.invalid_response` | The server's answer lacked the count it exists for. Nothing was raised or cached; `mark_all_read()` still clears the badge, since the server did mark everything. |

Marking a notification that is already read succeeds, and keeps its original `read_at` — so retrying
either write is safe. A `mark_all_read()` retried after a lost reply reports `0`, because the first
attempt had already marked everything.
