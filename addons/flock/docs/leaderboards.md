# Leaderboards

Boards, standings, and where the player stands.

← [Back to the README](../README.md)

Boards are addressed **by name**; there is no id-addressed read on this API.

```gdscript
var board: FlockResult = await Flock.leaderboard.get_by_name("HighScores").completed
var page: FlockResult = await Flock.leaderboard.get_standings("HighScores", 1, 50).completed
var mine: FlockResult = await Flock.leaderboard.get_my_rank("HighScores").completed
var near: FlockResult = await Flock.leaderboard.get_around_me("HighScores", 5).completed

if mine.value.is_ranked():
    print("you are #", mine.value.rank)
```

```csharp
var board = await FlockClient.Leaderboard.GetByNameAsync("HighScores");
var page = await FlockClient.Leaderboard.GetStandingsAsync("HighScores", 1, 50);
foreach (FlockStandingEntry entry in page.Value.Items)
    GD.Print($"{entry.Rank} {entry.PlayerName} {board.Value.FormatScore(entry.Score)}");
```

**`is_ranked()` is the only test** — an unranked player's rank and score read 0 and 0.0 (the server sends null), and no
sentinel is safe: a score of 0 is legitimate, and so is a negative one on a lower-is-better board.

**Render scores through `format_score()`.** It is the only place the SDK knows what a score means: a
`duration` board's value is seconds, and every number arrives as a float even on an integer board.

Reading a window nobody has played answers an **empty board, not an error**, so check `total` rather
than expecting a failure. Board configuration is cached; standings are not — they are a race in
progress, and a stored copy would be a picture of a board that has since moved on.

**Nothing here writes a score.** A score changes by writing the player-data field the board watches;
see [Writing player data](player-data.md#writing-player-data).
