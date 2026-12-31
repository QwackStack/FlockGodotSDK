# Notifications

The signed-in player's inbox — what arrived, how many are unread, and marking them read — plus the
templates a game schedules from, reminders the server delivers later, and push tokens.

← [Back to the README](../README.md)

Every inbox call needs a signed-in player — an inbox belongs to one. Reading templates does not.

```gdscript
var page: FlockResult = await Flock.notifications.get_inbox().completed        # newest first, 50 a page
var unread: FlockResult = await Flock.notifications.get_unread_count().completed
var bell: FlockResult = await Flock.notifications.get_summary(5).completed     # the count and the newest 5, one call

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
version. With `offline_cache_enabled = false` there is nowhere to keep it: the events still fire while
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

Signing out — or a sign-in the server has expired — drops the departing player's cached inbox,
including a read that lands after it. `clear_cache()` drops the signed-in player's cache without
signing out, and never touches anyone else's.

## Templates

Scheduling works from the templates authored in the dashboard, addressed by **name**:

```gdscript
var all: FlockResult = await Flock.notifications.get_templates().completed          # every active template
var one: FlockResult = await Flock.notifications.get_template_by_name("EnergyFull").completed
```

Neither needs a signed-in player — the catalogue belongs to the game. The name match is exact: case
and whitespace count. A template authored in several locales appears in `get_templates()` once per
locale, under the same name; pass a `locale` to `get_template_by_name()` when it matters, or leave it
empty to get English, falling back to the first locale on file.

Both are kept in memory for the launch once the server has answered. They are snapshotted too, and
the snapshot is served only while the server cannot be reached — an offline answer is never kept, so
the first read after reconnecting asks the server.

## Scheduling a notification

```gdscript
# In four hours...
var made: FlockResult = await Flock.notifications.schedule_in("EnergyFull", 4 * 3600, {"hearts": 5}).completed
# ...or at a fixed moment, in UTC.
await Flock.notifications.schedule_at("DailyReward", "2027-01-31T18:00:00Z").completed

var pending: FlockResult = await Flock.notifications.get_scheduled().completed      # this player's, from the server
await Flock.notifications.cancel_scheduled(made.value.id).completed
var cancelled: FlockResult = await Flock.notifications.cancel_all_scheduled().completed   # how many
```

```csharp
var made = await FlockClient.Notifications.ScheduleInAsync("EnergyFull", 4 * 3600);
if (made.Ok)
    await FlockClient.Notifications.CancelScheduledAsync(made.Value.Id);
```

- **The server holds the schedules.** `get_scheduled()` reads them fresh every time and nothing about
  them is cached, so a reinstall or a second device sees the same list — and the call fails while
  offline.
- **A schedule is never re-sent after an ambiguous failure, and never queued offline.** A second send
  would be a second reminder. After a timeout, read `get_scheduled()` to see whether it landed.
- The name is looked up before anything is sent, so a name the game does not have fails with
  `notification_template.not_found` and schedules nothing.
- `variables` fill the template's placeholders; a whole number is sent as an integer even when it came
  back from JSON as a float. Anything JSON cannot carry — an object, a vector, a number that is not
  finite — is refused locally. `channels`, a `PackedStringArray`, picks from `CHANNEL_IN_APP`, `CHANNEL_EMAIL` and
  `CHANNEL_PUSH` on `FlockScheduledNotification`; leave it empty to use the template's own.
- A time in the past is accepted and delivers on the server's next sweep. A player holds at most 100
  pending schedules by default, and the next one fails with `flock.rate_limited`.
- `get_scheduled(status, page, limit)` lists `pending` ones when `status` is empty, or `delivered` or
  `canceled` — spelled exactly. Pages count from 1, and `limit` runs from 1 to 100.
- Cancelling a schedule that is no longer pending — already cancelled, delivered, never issued, or
  another player's — fails with `request.conflict`, and so does a cancel retried after its reply was
  lost. `cancel_all_scheduled()` skips those rather than failing, and stops if the player changes
  part-way through.

Times on `FlockScheduledNotification` are naive UTC strings, exactly as the server sent them. A
delivered schedule whose template was switched off before it fell due produced nothing — check
`has_notification()`.

## Push tokens

```gdscript
# The token comes from the push plugin your game uses.
await Flock.notifications.register_device_token(token).completed          # platform from the build
await Flock.notifications.register_device_token(apns_hex, FlockDeviceToken.PLATFORM_IOS).completed
var retired: FlockResult = await Flock.notifications.unregister_device_token(token).completed   # true if it was active
```

- **This SDK does not obtain tokens itself yet.** Pass the FCM registration token on Android or web,
  or the APNs device token as hex on iOS. An iOS token that is not hex is refused locally: an FCM token
  filed under iOS is accepted by the server and then never delivers. A token carrying any whitespace —
  a stray newline from a copy — is refused for the same reason.
- With no platform given, it comes from the running build. On desktop and in the editor the call is
  refused, because no desktop operating system runs a push service.
- Registering is safe to repeat. A token another player registered on this device moves to whoever
  registered it last. Register again whenever the platform issues a new token.
- **Signing out unregisters every token registered through the SDK for that player**, before the
  sign-in is revoked, so the next player on a shared device is not sent the last one's pushes. The SDK
  remembers those tokens in the offline cache's state, which survives a restart; with
  `offline_cache_enabled = false` it lasts until the game closes. A sign-in that expires, rather than
  being signed out, cannot unregister anything by itself; its tokens are unregistered when another
  player signs in on this device, and so are those of a player who never signed out. Register the
  device's token again after a sign-in, for the player now signed in. Registering while that player's sign-out is under way
  is refused with `flock.not_signed_in`, and tokens are remembered per backend and API key, so
  switching environment never sends one environment's tokens to another.
- A push reaches a device only once the game's push credentials — FCM for Android and web, APNs for
  iOS — are configured in the dashboard.

## Errors

| Code | Meaning |
|---|---|
| `flock.not_signed_in` | No player is signed in — or a token was registered while that player's sign-out was under way. Nothing was sent. |
| `flock.invalid_argument` | A `page` or `limit` out of range, a negative summary limit, an empty id or name, a schedule time that is not ISO 8601, a negative delay, variables JSON cannot carry, a platform other than `android`, `ios` or `web`, a token containing whitespace, or an iOS token that is not hex. Nothing was sent. |
| `request.not_found` | `mark_read` with an id this player does not own. |
| `notification_template.not_found` | No active template with that name. Nothing was scheduled. |
| `request.conflict` | Cancelling a schedule that is no longer pending. |
| `request.validation_failed` | `get_scheduled` with a status the server does not recognise. |
| `flock.rate_limited` | Scheduling past the pending limit. |
| `flock.invalid_response` | The server's answer lacked the count it exists for. Nothing was raised or cached; `mark_all_read()` still clears the badge, since the server did mark everything. |

Marking a notification that is already read succeeds, and keeps its original `read_at` — so retrying
either write is safe. A `mark_all_read()` retried after a lost reply reports `0`, because the first
attempt had already marked everything.
