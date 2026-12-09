# Flock for Godot

Flock's game backend services from Godot, in GDScript and C#: sign-in, player data, the shop,
leaderboards, notifications, remote config, analytics, assets, parties, sessions, matchmaking and connecting players directly.

## Start here

1. Enable **Flock** in **Project Settings → Plugins**.
2. Open **Project → Tools → Flock → Open Flock setup** and fill in your API key and game version.
3. Follow the [setup guide](docs/setup.md).

## Guides

| Guide | |
|---|---|
| [Setup window](docs/setup.md) | The setup checklist, every config setting, the game version, the play guard |
| [GDScript and C#](docs/csharp.md) | The two-language layer and its naming rules |
| [Authentication](docs/authentication.md) | Sign-in, account linking, recovery, local players |
| [Events](docs/events.md) | The `Flock.events` hub |
| [Game and remote config](docs/game-config.md) | Game metadata, dashboard config, patches, player features |
| [Player data](docs/player-data.md) | Templates, rows, bans, writes and the offline write queue |
| [Shop and inventory](docs/shop.md) | Catalogue, purchases, consuming, inventory |
| [Leaderboards](docs/leaderboards.md) | Boards, standings, rank, around-me |
| [Notifications](docs/notifications.md) | The inbox, templates, scheduled reminders, push tokens |
| [Multiplayer: parties, sessions, matchmaking and playing together](docs/multiplayer.md) | Parties by invite code, private sessions by join code, searching a queue alone or as a party, and connecting the players with Godot's own networking, kept up to date in the background |
| [Assets](docs/assets.md) | Library, downloads, textures, audio, the binary cache |
| [Analytics](docs/analytics.md) | Sessions, screens, gameplay events, transactions |
| [Diagnostics](docs/diagnostics.md) | Exceptions, logic errors and debug entries |
| [Error handling](docs/errors.md) | `FlockError`, codes and the hints that name a next step |
| [Content code](docs/content-code.md) | Typed classes for your dashboard content |
| [Working offline](docs/offline.md) | What is cached and how writes queue |

## Updating

Delete this `addons/flock/` folder and extract the new release in its place. Your settings
(`res://flock_config.tres`) and generated content code live outside it.

## More

- What changed in each version: [CHANGELOG](https://github.com/QwackStack/FlockGodotSDK/blob/main/CHANGELOG.md)
- Releases and source: https://github.com/QwackStack/FlockGodotSDK
- Online docs: https://docs.qwacks.com/sdk/godot
- Licence: MIT, see [LICENSE.md](LICENSE.md)
