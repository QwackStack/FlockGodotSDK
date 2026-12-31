# Player data

Templates, rows and bans; and the writes that change them, including the offline queue.

← [Back to the README](../README.md)

## Player data


Templates describe what a kind of player record looks like; rows are the records themselves.

```gdscript
var templates: FlockResult = await Flock.player.get_templates().completed
var mine: FlockResult = await Flock.player.get_my_data().completed
var one: FlockResult = await Flock.player.get_my_data_by_template(template_id).completed

var ban: FlockResult = await Flock.player.get_my_ban().completed
if ban.value.is_banned():
    for feature in ban.value.features():
        print("banned from ", feature, ": ", ban.value.ban_for(feature).reason)
if ban.value.is_banned_from("leaderboard"):
    hide_leaderboards()
```

```csharp
var mine = await FlockClient.Player.GetMyDataAsync();
foreach (var row in mine.Value.Items)
    GD.Print(row.Id);
```

Each read about the signed-in player has a twin that names another player: `get_player_data(player_id)`
beside `get_my_data()`, and `get_player_ban(player_id)` beside `get_my_ban()`.

**`get_my_data()` reads one page** (100 rows by default) with `has_more()` and `seen()`: read the
next page while `has_more()` is true, or a player with more rows is silently cut short.
`get_my_data_by_template()` and `get_my_data_by_tag()` read the player's rows page by page for you and
answer the one row for that template or tag, or `null` when there is none. Row values are read through the same typed getters as config.

**A player with no row is `null`, not an error** — rows are created by the first write, so their
absence is the ordinary state of a new player.

`Flock.player.get_wallet()` answers the player's balances by currency code: see
[Shop and inventory](shop.md#a-shop-screen). A player with no wallet is a failure
there (`FlockError.SHOP_WALLET_NOT_FOUND`), not `null`.

## Writing player data


Writes are on `Flock.player` too.

```gdscript
# whole-row write — a full REPLACE, not a merge
var row: FlockPlayerData = (await Flock.player.get_my_data_by_template(id).completed).value
var fields := row.data.to_dictionary()
fields["Level"] = 7
await Flock.player.update_player_data(row.id, fields).completed

# single field
await Flock.player.update_player_data_field(row.id, "Level", 7).completed

await Flock.player.unlock_achievement(achievement_name).completed   # the field name the template declares
await Flock.player.add_game_funds("Gold", 100).completed
```

> **`update_player_data` replaces the row.** Every field a template declares is required, nullable
> ones included, so build the dictionary from the row you read and change what you mean to change.
> `key` in `update_player_data_field` is a top-level field name, not a path — write a nested object
> by passing a `Dictionary` as the value.

**Writes queue when the SDK already knows it is offline** and replay when a connection returns —
automatically, on reconnection or on the next sign-in. The queue is per player, survives relaunch,
and survives a game-version bump. Every write needs a signed-in player: made while nobody is signed
in, it fails with `flock.not_signed_in` and is neither sent nor queued.

A player's writes go out one at a time: each waits until the one before it is done or gives up, its retries included. Offline
nothing waits: a write, and any still waiting, is saved on the device at once.

```gdscript
var pending := Flock.player.pending_write_count()
var result: FlockResult = await Flock.player.flush_pending_writes().completed
var flushed: FlockFlushResult = result.value
if not flushed.nothing_lost():
    push_warning("%d writes refused: %s" % [flushed.refused, flushed.first_refusal])
```

`flush_pending_writes()` completes with a `FlockFlushResult`, as the analytics `flush()` does: `sent`,
the writes the server took; `refused`, the writes it refused for good and that were dropped; and
`first_refusal`, why the first went. A call made while a flush is running completes with that flush's
result.

**`add_game_funds` is never queued and never retried.** The SDK cannot tell a lost request from a
lost reply, so a grant is sent once; when it may have gone through, `error.outcome_unknown` is true. The one refusal it is sent again after is `player.expired_token`, once the sign-in is
renewed: the server checks the token before it credits anything, so nothing was applied.

**A grant waits for nothing, so it is refused while earlier writes are waiting** (`pending_write_count()` above 0),
with `flock.invalid_argument`: sent past them it would reach the server first. Call
`flush_pending_writes()`, then grant.

If a write moves a value a leaderboard watches, the board's answer comes back **on that write**:

```gdscript
var result: FlockResult = await Flock.player.update_player_data_field(row.id, "Score", 900).completed
for refusal in result.value.refusals:
    print(refusal.leaderboard_name, " refused: ", refusal.reason)   # gain_limit, score_bounds
```
