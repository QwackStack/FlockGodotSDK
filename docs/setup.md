# The Flock setup window

Getting from "installed the addon" to "made a call", editing every setting, and what to do when
something is missing.

← [Back to the README](../README.md)

Everything Flock does at edit time lives under one menu:

```
Project > Tools > Flock >
    Open Flock setup
    ─────────────────
    Resolve game version
    Test connection
    ─────────────────
    Generate content code
    ─────────────────
    Setup guide
```

## On a new project

Press **Create config** on the Setup tab first: it makes `res://flock_config.tres`, and until it
exists there is nothing to save into (Resolve version and Test connection stay off).

## The three tabs

| Tab | What it holds |
|---|---|
| **Setup** | The first-run checklist, your credentials, the game your key opens, and the buttons that satisfy it |
| **Configuration** | The settings a project must get right for anything to work: Connection, HTTP, Initialization |
| **Advanced** | Everything else — offline cache, assets, analytics, content code, editor and diagnostics |

**The Configuration and Advanced fields are generated from `FlockConfig` itself**, grouped exactly as
the resource declares them. A setting added to the SDK appears here without anyone having to
remember to add it, and cannot silently go missing. Every field is the same value the inspector
edits — this is a second way in, not a second copy.

**Edits save as you make them.** A panel that discards what you typed when you switch tabs is worse
than one that writes eagerly, and the resource is small enough that the cost does not matter.

## Edits save as you make them

There is no Save button anywhere in this window. Every field commits when you leave it or press
Enter, straight into `flock_config.tres`.

**The credentials on Setup are the same settings as the Connection group on Configuration**, not a
copy of them — they are shortcuts to the rows you would otherwise scroll to. Type an API key on
either tab and the other shows it immediately. Two views of one setting that can disagree are worse
than one view: you would fix it where you happened to be looking, switch tab, and find the old value
staring back with nothing to say which one the SDK actually uses.

The two **resolved** rows are the exception, because they are answers rather than inputs. `Version
id` is shown on Configuration but cannot be typed, and `Game id` is not listed there at all — an id
edited by hand would simply disagree with the name beside it, and nothing could tell you, because
your config cannot see the dashboard.

## Which game your key opens

Type your game's name into **Game** — exactly as it appears in the dashboard — and press
**Resolve version**. There is one resolve, and it settles both names: the **Game id** row fills in,
then the version is looked up. Pressing Enter in either name field does the same thing.

**This is the one thing worth checking before you ship.** An API key from the wrong game is otherwise
completely silent: every call succeeds, against the wrong project, and neither the key nor the
version id tells you which game it belongs to.

So the name is not a search — there is no by-name game lookup on this API, because the key already
identifies exactly one game. It is a **claim, and the resolve checks it**:

| What you typed | What happens |
|---|---|
| Nothing yet | The name is filled in from the server. Nothing to disagree with on a first run. |
| The game your key opens | The id is resolved and saved. Surrounding spaces and capitalisation are not a different game. |
| A different game | Nothing is written — not even the version id — and you are told which game the key actually opens. |

The game is read **before** the version, and a disagreement stops there. A version id resolved out
of a game you did not name is exactly what this check exists to prevent, so nothing is baked until
the names agree. **Test connection** makes the same check, because it reads the same thing.

`FlockConfig.game_name` and `FlockConfig.game_id` are both edit-time metadata — neither is ever sent
on a request. The key is what identifies the game to the server.

## Resolving the game version

`FlockConfig.game_version_id` is required — the SDK refuses to start without it — and it is a ULID
nobody can type from memory. Rather than reading it off the dashboard and pasting it in:

1. Type the version **name** as it appears in the dashboard (`1.0.0`).
2. Press **Resolve version**.

The id is looked up by name and written into your `flock_config.tres`.

**The lookup happens in the editor, and the answer is baked into the resource.** Starting the game
contacts no server — that is true of every part of this SDK and stays true here. A build with no
connectivity still produces a usable client, because the version it sends was decided at edit time.

A successful resolve also counts as a connection test: the same exchange proved the server is there
and the key was accepted, so you are not asked to prove it twice.

## The checklist

Six rows, in the order worth fixing them.

| Row | Blocks the SDK? | Why |
|---|---|---|
| Flock autoload | **yes** | Without it every `Flock.` call in your project is a null, and the failure surfaces far from the cause |
| Config resource | **yes** | Nothing else can be judged without one |
| API URL and key | **yes** | Sent on every request |
| Game version | **yes** | `initialize()` refuses without it |
| Connection | no | Untested is an unknown, not a failure |
| Initialization | no | Calling `initialize()` yourself is a legitimate way to ship |

**An unresolved version does not also report your API key as wrong.** Both make validation fail, but
they are fixed in completely different ways — one is pasted, the other is looked up — and sending
you to check a key that was fine wastes the time this panel exists to save.

**"Flock autoload: not registered" is worth taking seriously** even though enabling the plugin is
supposed to handle it. The editor applies an autoload change a frame after it is asked to, so a
session that ended before that landed can leave the plugin enabled and the autoload absent. Disable
and re-enable Flock in **Project Settings > Plugins** to fix it.

## The play guard

Pressing Play with an incomplete setup used to start a game whose SDK refused to initialize — and
several routes answer a misleading *not found* rather than saying the version is missing, so the
debugging went to the wrong question entirely. The editor now says so first, with the panel one
click away.

It **blocks** only where the SDK provably cannot start:

- the autoload is not registered
- the game version is not resolved
- the config is otherwise invalid

It **warns** where the SDK can still run — no config resource at all, which is legitimate if you are
running a scene that does not use Flock.

It does **neither** when you turn it off: untick **Play mode guard enabled** on the **Advanced** tab
(`play_mode_guard_enabled` on `flock_config.tres`). The setting lives on the config, not your editor,
so a team shares the decision rather than each developer re-making it. With no config at all, the
guard runs.

## Exporting

An export checks the game version on every platform. When `flock_config.tres` has no game version, or
another version than the content code was generated for ([Content code](content-code.md)), the export
ends with an error that names the fix: resolve the game version, or generate the content code again.

**Godot cannot stop an export from an addon**, so the files are still written: the error appears in
the export's result, and a command-line export prints it and still exits 0. Read the result, or check
in CI with `content_code.gd -- --check` (exit 2 when the version changed). Turn the check off with
**Fail export if version unresolved** on the **Advanced** tab.

## Testing the connection

**Test connection** reads the game your key belongs to, which needs only the **API URL and key** —
no version, no signed-in player. So it tests exactly what it claims to, and it works before you know
a version name.

**The proof is the server naming your game, not a status code.** A response that arrives but carries
nothing usable is not a working connection, whatever number came with it.

A refused key reports the server's own words — *Invalid API Key* — rather than "HTTP 401", so you are
not left guessing which of the URL, the key or the version was wrong.
