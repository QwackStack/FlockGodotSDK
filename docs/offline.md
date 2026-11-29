# Working offline

What is cached, what deliberately is not, and how writes queue.

← [Back to the README](../README.md)

Read-only responses are snapshotted to disk. When the server cannot be reached, a call that has been
made successfully before is served from that snapshot rather than failing, so a game that has been
online once still starts offline.

Four rules make that trustworthy rather than merely convenient:

- **A server that answers with an error is not offline.** Only a request that never reached the
  server counts, so a live backend fault is reported rather than hidden behind stale data.
- **Live state is never cached.** Standings, inventory, purchases and the ban lookup all reach the
  network or fail. A stale "not banned" is the one wrong answer this SDK must never give.
- **Player-scoped data never outlives its player.** Signing out drops it, so one player's save can
  never be served to the next on a shared device.
- **An answer served offline lasts only while offline.** Game content (the game and its versions,
  remote config, player templates, the shop catalogue, a leaderboard's settings, asset records) is
  kept in memory, so asking again in the same launch costs nothing. An answer the snapshot served is
  kept that way only until the server can be reached again; the next read then asks the server, so a
  game does not show the offline copy until it restarts.

The notification inbox, its unread count and its summary are cached this way too, per player, so a
notifications screen still shows the last-known list. See [Notifications](notifications.md).

Writes are different from reads: player-data writes **queue** rather than falling back, and replay
when a connection returns. See [Writing player data](player-data.md#writing-player-data). Marking a
notification read does neither — it fails while offline, because a read receipt replayed later would
mark mail the player never saw.

Analytics events and log entries wait in an on-disk spool and are sent when the server can be
reached (with `enable_offline_cache` and `analytics_cache_failed_events` on, the defaults; with either
off nothing is spooled). The spool, like the crash marker, is kept per game — per backend and API key — so it is only
ever sent to the game it was recorded for; the player's consent is kept once for the install. A build
before 0.17.2 kept one spool for every game, and the first game to start after the update takes it
over. See [Analytics](analytics.md#delivery-offline-and-flushing).

Set `enable_offline_cache = false` to turn snapshots off; every read then goes to the network.
