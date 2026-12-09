# GDScript and C#

How the two languages share one client, what crosses the boundary, and the naming rules.

← [Back to the README](../README.md)

The SDK is **one client with two front doors**. The core is GDScript, reached through the `Flock`
autoload; C# gets a generated, fully typed facade that calls straight into it.

```
      your GDScript                    your C#
            │                             │
            │                    ┌────────▼─────────┐
            │                    │  Flock.* facade  │   generated, typed, ships in the addon
            │                    │  FlockClient.Auth│
            │                    └────────┬─────────┘
            │                             │  Call("sign_in_with_email", …)
            ▼                             ▼
      ┌──────────────────────────────────────────────┐
      │   Flock autoload — GDScript core             │
      │   one sign-in · one token store · one cache  │
      └──────────────────────────────────────────────┘
                            │
                            ▼
                     Flock backend
```

**Why a facade and not a separate C# client.** A Godot C# project is almost never pure C#: plugins,
tool scripts and most addons are GDScript, so it is a mixed-language process. Two independent clients
in one process would mean two sign-ins (signing in from C# would leave the GDScript side signed
out), two token stores with no authority after a renewal, and two writers to the same cache files.
One autoload holding one sign-in is simply correct. It also means anything you sign in with on one
side is immediately visible on the other.

**What crosses the boundary.** Signals are the only async currency both languages can await, which is
what `FlockRequest` exists for. The facade awaits the handle for you and hands back a typed result:

```csharp
// what the generated facade does for you
var handle = _provider.Call("sign_in_with_email", email, password).As<GodotObject>();
var result = await FlockRequestAwaiter.AwaitAsync(handle, cancellationToken);
```

**The naming rules are mechanical**, so you can read the GDScript docs and know the C# name:

| GDScript | C# | Example |
|---|---|---|
| provider method | PascalCase + `Async` | `get_standings` → `GetStandingsAsync` |
| model property | PascalCase | `player_name` → `PlayerName` |
| zero-argument reader (a check or a getter) | property, no parens | `is_ranked()` → `IsRanked`, `player_id()` → `PlayerId` |
| non-async method | PascalCase, stays a method | `clear_cache()` → `ClearCache()` |
| conversion (`to_*`) | PascalCase, stays a method | `to_dictionary()` → `ToDictionary()` |
| constant | **kept verbatim** | `REASON_GAIN_LIMIT` → `REASON_GAIN_LIMIT` |
| `static func` | `static`, called on the class | `FlockDeviceToken.platform_of_this_device()` → `FlockDeviceToken.PlatformOfThisDevice` |
| `int` | `long` | `size_bytes` → `long SizeBytes` |
| `float` | `double` | `score` → `double Score` |

Constants keep their GDScript spelling on purpose: they exist to be compared against strings the
server sends, so the identifier you read in the docs is the identifier you type.

Numbers keep their GDScript width. A GDScript `int` is 64-bit and a `float` is a double, so C# gets
`long` and `double`: a file size past 2 GB or a large score reads back whole. Passing an `int` or a
`float` argument still works. Reading a value into an `int` needs a cast, and a result or event
handler takes the wide type: `FlockResult<long>`, `UnreadCountChanged += (long count) => ...`.

**Every async method takes a `CancellationToken`.** A cancelled call comes back as a *result*
carrying `flock.cancelled`, never as an exception. A call the server has already answered cannot be
cancelled — that is real semantics, not a quirk.

```csharp
using System.Threading;
using Flock;

var cts = new CancellationTokenSource();
var listing = await FlockClient.Assets.GetAllAsync(cts.Token);
```

**Events reach C# as ordinary events:**

```csharp
using Flock;

FlockClient.Events.SignedIn += info => GD.Print($"signed in: {info.PlayerId}");
FlockClient.Events.SignInExpired += () => ShowLogin();
```

**A party, a session and a search are live objects.** Each call that answers one answers the same C# object, its
properties read it as it is now, and its signals are C# events (`session.HostChanged += ...`). A handler does not keep
it alive, as in GDScript. Every other model is a snapshot: its properties hold what the call answered. See
[Multiplayer](multiplayer.md#in-c).

**GDScript projects pay nothing for any of this.** The C# files are inert in a non-.NET project —
Godot has no loader registered for them, so they are walked past rather than tolerated.
