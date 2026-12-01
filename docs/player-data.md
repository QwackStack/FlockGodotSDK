# Player data

Templates, rows and bans; and the writes that change them, including the offline queue.

← [Back to the README](../README.md)

## Player data


Templates describe what a kind of player record looks like; rows are the records themselves.

```gdscript
var templates: FlockResult = await Flock.player.get_templates().completed
var mine: FlockResult = await Flock.player.get_my_data().completed
var one: FlockResult = await Flock.player.get_my_data_by_template(template_id).completed

var ban: FlockResult = await Flock.player.get_ban().completed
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

**`get_my_data()` reads one page** (100 rows by default) with `has_more()` and `seen()`: read the
next page while `has_more()` is true, or a player with more rows is silently cut short.
`get_my_data_by_template()` and `get_my_data_by_tag()` walk every page for you. Row values are read through the same typed getters as config.

**A player with no row is `null`, not an error** — rows are created by the first write, so their
absence is the ordinary state of a new player.

## Writing player data


Writes live on `Flock.commands`, separately from the reads above.

```gdscript
# whole-row write — a full REPLACE, not a merge
var row: FlockPlayerData = (await Flock.player.get_my_data_by_template(id).completed).value
var fields := row.data.to_dictionary()
fields["Level"] = 7
await Flock.commands.update_player_data(row.id, fields).completed

# single field
await Flock.commands.update_player_data_field(row.id, "Level", 7).completed

await Flock.commands.unlock_achievement(achievement_name).completed   # the field name the template declares
await Flock.commands.add_game_funds("Gold", 100).completed
```

> **`update_player_data` replaces the row.** Every field a template declares is required, nullable
> ones included, so build the dictionary from the row you read and change what you mean to change.
> `key` in `update_player_data_field` is a top-level field name, not a path — write a nested object
> by passing a `Dictionary` as the value.

**Writes queue when the SDK already knows it is offline** and replay when a connection returns —
automatically, on reconnection or on the next sign-in. The queue is per player, survives relaunch,
and now survives a game-version bump.

```gdscript
var pending := Flock.commands.pending_write_count()
var delivered: FlockResult = await Flock.commands.flush_pending_writes().completed
```

**`add_game_funds` is never queued and never retried.** Neither is a shop purchase. The SDK cannot
tell a lost request from a lost reply, so anything that moves currency is sent once and reported
honestly.

If a write moves a value a leaderboard watches, the board's answer comes back **on that write**:

```gdscript
var result: FlockResult = await Flock.commands.update_player_data_field(row.id, "Score", 900).completed
for refusal in result.value.refusals:
    print(refusal.leaderboard_name, " refused: ", refusal.reason)   # gain_limit, score_bounds
```
