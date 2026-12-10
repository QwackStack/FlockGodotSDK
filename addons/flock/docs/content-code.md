# Content code

Typed classes made from your game's own dashboard content: its configs, player templates, shop items, currencies
and achievements.

← [Back to the README](../README.md)

## Generating

**Project > Tools > Flock > Generate content code** reads the game version set in `flock_config.tres` with its
API key (no player sign-in) and writes the classes into the config's **Generated code path**,
`res://flock/generated` by default. Run it again whenever the dashboard changes; the setup window says how many
files it wrote and removed. In a C# project, build the project afterwards.

| File | What it holds |
|---|---|
| `configs/<name>_config.gd` | A class per config: a typed member per field, and `fetch()` |
| `templates/<name>_template.gd` | A class per player template: a typed member per field, `fetch_mine()` and `save()` |
| `flock_shop_item_id.gd` | `FlockShopItemId`: every shop item a player can buy, by name; the value is the item's id |
| `flock_currency_id.gd` | `FlockCurrencyId`: every currency a grant can name (the wallet template's game currencies) |
| `flock_achievement_id.gd` | `FlockAchievementId`: every achievement an unlock can name |
| `flock_content.gd` | `FlockContent`: the game version and a hash of everything generated |
| `csharp/*.g.cs` | The same classes in C#, namespace `Flock.Generated` — only in a project with a `.csproj` |

A config named `GameplayTest` becomes `GameplayTestConfig`; a template named `PlayerLevel` becomes
`PlayerLevelTemplate`. Members are `snake_case` in GDScript and `PascalCase` in C#, and each one's doc comment
names the field as the dashboard spells it. The ids are `UPPER_CASE` constants in GDScript and `PascalCase` in
C#: `FlockShopItemId.GOLD_ITEM` is `FlockShopItemId.GoldItem`, and a name starting with a digit gets a leading
underscore in both (`_100_GEMS`, `_100Gems`).

## Using the classes

```gdscript
var config: FlockResult = await GameplayTestConfig.fetch().completed
if config.ok:
    print(config.value.quest["key_1"].level)   # an int, not a float

var row: FlockResult = await PlayerLevelTemplate.fetch_mine().completed
if row.ok and row.value != null:
    var level: PlayerLevelTemplate = row.value
    level.level.stage += 1
    var saved: FlockResult = await level.save().completed

await Flock.shop.purchase(FlockShopItemId.GOLD_ITEM).completed
await Flock.player.add_game_funds(FlockCurrencyId.GOLD, 50).completed
await Flock.player.unlock_achievement(FlockAchievementId.YOU_ROCK).completed
```

```csharp
using Flock.Generated;

var config = await GameplayTestConfig.FetchAsync();
long level = config.Value.Quest["key_1"].Level;

var row = await PlayerLevelTemplate.FetchMineAsync();
if (row.Ok && row.Value != null)
{
    row.Value.Level.Stage += 1;
    var saved = await row.Value.SaveAsync();
}
```

- `fetch()` answers what `Flock.game_config.resolve_config_data()` does: with a player signed in, a gameplay
  or feature config with their segment and player overrides applied ([Remote config](game-config.md)); otherwise
  the config's patch when it has one, else the config itself.
- `fetch_mine()` reads the signed-in player's row and completes with null when the player has none for that
  template yet. The object remembers the row it came from, and `save()` writes **every** member back to it: the
  server refuses a write that leaves a field out. `save()` on an object that was never read fails with
  `flock.invalid_argument` and sends nothing. A save queues offline like any other player data write
  ([Working offline](offline.md)).
- Before `Flock.initialize()`, the GDScript reads fail with `flock.not_initialized`; in C#, `FlockClient` throws
  an `InvalidOperationException` saying to initialize first, as every C# call does then.

**Values.** A nested object is a nested class; a list or dictionary of them is a typed `Array` or `Dictionary`.
A field the dashboard allows to be null (`integer?`, `list?`) holds null or its value. A value that was not
authored, or has another type, reads as the type's empty value (`0`, `""`, `false`), as
[`FlockStructuredData`](game-config.md)'s getters do. A field of a type the SDK does not know is kept as it
arrived, so `save()` still sends it. Dates stay the text the server sent.

## Checking in CI

Import the project first: a fresh checkout has no class list yet, and without it the script cannot find
the SDK's classes (the run fails with parse errors and exit 1).

```
godot --headless --path . --import
godot --headless --path . --script res://addons/flock/editor/content_code.gd -- --check
```

Check with the Godot version you generate with: a nested class named like one of Godot's own classes is
renamed, and that list differs between Godot versions.

| Exit | Meaning |
|---|---|
| 0 | The generated files match the dashboard |
| 2 | They do not: generate again (never generated, another game version, the content changed, a generated file was edited or deleted by hand, or a generated file the dashboard no longer has is still there) |
| 1 | It could not tell: no `flock_config.tres`, no game version set, or the server could not be read |

`-- --write` generates without the editor. A dashboard change to a price or a value is not a change: no price or
value is written into the code.

## What it will not do

The generator replaces and removes only files it wrote itself (each starts with a "Generated by Flock content
code" line), so a file of your own in that folder is kept. A run stops without changing anything, and says why,
when it would:

- overwrite a file of yours,
- generate a class with the name of one your project or Godot already declares (rename one of them),
- write into `addons/`, which an addon update replaces,
- find no configs, templates or shop items at all for the game version — usually a game version id typed wrong.

A config or template with no field list gets no class, and a name that has to change (two items called
`Sword` become `SWORD` and `SWORD_2`; a field called `save` becomes `save_2`) is reported too, in the Output
panel. Rename it in the dashboard to choose the name: the numbered one would move if the other were deleted.

Only shop items a player can buy are listed. Switching an item off in the dashboard and generating again
removes its constant, so code that names it stops loading until it no longer does.
