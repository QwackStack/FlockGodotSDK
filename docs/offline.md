# Working offline

What is cached, what deliberately is not, and how writes queue.

← [Back to the README](../README.md)

Read-only responses are snapshotted to disk. When the server cannot be reached, a call that has been
made successfully before is served from that snapshot rather than failing, so a game that has been
online once still starts offline. After a request gets no answer, the server is not asked again for
`offline_latch_seconds` (30 by default): a read with a snapshot is answered from it, and any other
read fails at once with `flock.network_unreachable`.

Four rules make that trustworthy rather than merely convenient:

- **A server that answers with an error is not offline.** Only a request that never reached the
  server counts, so a live backend fault is reported rather than hidden behind stale data.
- **Live state is never cached.** Standings, inventory, purchases and the ban lookup all reach the
  network or fail. A stale "not banned" is the one wrong answer this SDK must never give.
- **Player-scoped data stays with its player.** The list of a player's own rows (`get_my_data()`, a
  template's `fetch_mine()`) is kept in memory only and dropped on sign-out, so it is never served to
  the next player on a shared device, and it needs the network after a relaunch. A signed-in
  player's config values are saved under that player. A row the game wrote is saved by its id, for
  an offline read of that row. Signing out (or a sign-in that can no longer be renewed) deletes the
  saved notification inbox.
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

Set `enable_offline_cache = false` to turn snapshots off; every read then goes to the network. It
also turns off what analytics and writes keep on disk: queued writes are lost when the game closes,
the player's consent answer is not saved, and analytics events and the quit and crash reports are not
recorded (sessions still start and end). The saved sign-in (`persist_session`) and the asset cache
(`enable_asset_cache`) have switches of their own.
