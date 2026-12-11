# Multiplayer: parties, sessions, matchmaking and playing together

Group players before they play together (a party, joined by an invite code), and seat them in a session to play in
(joined by a join code, which only the host reads), or let matchmaking find them a match: alone or as a party, the
match seats them in a session. Then `start_multiplayer()` connects the session's players with Godot's own networking.

← [Back to the README](../README.md)

Everything multiplayer is on `Flock.multiplayer_service` (`multiplayer` is taken: every Godot node already has the
engine's own `multiplayer`). Every call needs a signed-in player.

## Making and joining a party

```gdscript
# The leader
var made: FlockResult = await Flock.multiplayer_service.create_party(4, {"mode": "duo"}).completed
if made.ok:
    var party: FlockParty = made.value
    show_code(party.invite_code)   # six letters and digits, for friends to type

# A friend, typing the code in any letter case
var joined: FlockResult = await Flock.multiplayer_service.join_party("k7q2xm").completed
if joined.ok:
    var party: FlockParty = joined.value
    for member in party.members:
        print(member.player_id)
```

A player is in **one party at a time** per game: creating or joining another is refused with
`party.already_in_party` until they leave. A party holds 2 to 64 players (`max_size`, 4 by default); a full one refuses
with `party.full`, and a code no open party has with `party.invalid_invite_code`. Joining the party the player is already
in answers it again.

**After a restart**, `get_my_party()` finds the player's party, or answers `null` when they are in none:

```gdscript
var mine: FlockResult = await Flock.multiplayer_service.get_my_party().completed
if mine.ok and mine.value != null:
    rejoin_lobby(mine.value)
```

## The party object

`FlockParty` stays up to date while it is the player's, and the SDK keeps it: `create_party()`, `join_party()` and
`get_my_party()` hand back **the same object** for as long as the player is in that party, so the game does not need its
own variable to keep hearing it.

| Member | What it is |
|---|---|
| `id`, `invite_code` | The party, and the code others join with |
| `members` | `Array[FlockPartyMember]` (each a `player_id`), in the order they joined |
| `leader_player_id`, `is_leader()` | Who leads; only the leader can remove players, hand over leadership, update, disband or search for a match |
| `max_size`, `settings` | The size, and the game's own data on the party |
| `has_ended()`, `end_reason()` | Whether it is still the player's, and why not |

| Signal | When |
|---|---|
| `members_changed` | A player joined, left or was removed |
| `leader_changed` | Another player leads now (the leader handed over, or left: the first of the others leads) |
| `settings_changed` | The leader changed the size, the settings or both |
| `search_started(search)` | The leader put the party in a queue: see [Searching as a party](#searching-as-a-party) |
| `ended(reason)` | The party stopped being the player's; raised once |

Signals arrive on a later frame, with the party already up to date. **Every process in the party hears every change**,
whoever made it: changes reach the others in the background, through one held call to the server that runs only while
the player holds a party, a session or a search. A change this game makes is read back the same way, so the signals come from one place.

While the server cannot send changes (busy, rate limited, or out of reach), the party is read again every
`FlockConfig.multiplayer_read_again_seconds` (10 by default, at least 1). `0` never reads at intervals: the party is then read
again only after each call this game makes and when background updates come back.

## The leader's calls, and leaving

```gdscript
await party.update(0, {"map": "dunes"}).completed   # 0 keeps the size; null keeps the settings
await party.make_leader(friend_id).completed
await party.kick(player_id).completed
await party.disband().completed                     # everyone is free to make or join another
await party.leave().completed                       # anyone; the last one out disbands it
```

Each completes with the party: read again after `update`, `make_leader` and `kick`; ended after `leave` and `disband`.
New settings replace all of the old ones. A leave the server answers "not a member", or "not found" for a party that is gone, counts as leaving.

| Refused with | Because |
|---|---|
| `party.not_party_leader` | Only the leader can do this, and leadership may have moved: check `is_leader()` |
| `party.cannot_kick_leader` | The leader cannot remove themselves: `make_leader()` someone, then `leave()` |
| `party.target_not_a_member` | That player is not in the party: use a `player_id` from `members` |
| `party.full` | `update()` set the size below the players already in it |
| `party.not_found` | The party is gone (disbanded): the party ends here too. A player who was removed hears it through `ended` |
| `flock.invalid_argument` | Refused before sending: a size outside 2 to 64, an empty code or player id, nothing to update, settings that are not a `Dictionary` or hold what JSON cannot carry (a `Vector2`: send `{"x": 1, "y": 2}`), or a party that has ended |

## How a party ends

`ended(reason)` carries one of these, and `end_reason()` reads it afterwards:

| Reason | What happened |
|---|---|
| `FlockParty.END_LEFT` | The player left with `leave()` |
| `FlockParty.END_DISBANDED` | `disband()`, here or by the leader |
| `FlockParty.END_KICKED` | The leader removed the player |
| `FlockParty.END_REMOVED` | The server no longer lists the player, for a reason it did not say: they left on another device, or a removal or a disband was found by reading the party again while background updates were down |
| `FlockParty.END_SIGNED_OUT` | The sign-in ended: a sign-out, another player signing in, the sign-in expiring, or `Flock.initialize()` again. The player is still in the party on the server; `get_my_party()` after signing in finds it |

An ended party refuses its calls with `flock.invalid_argument`; read the player's party again with `get_my_party()`.

## Sessions

A session is where players sit to play together: up to 16 seats, a host, and the game's own data. Sessions are
**private**: a player joins with the session's join code, and **only the host reads the code** — the other players read
an empty `join_code`. The host hands it out (a lobby screen, a party's chat).

```gdscript
# The host
var hosted: FlockResult = await Flock.multiplayer_service.host_session(4, {"map": "dunes"}).completed
if hosted.ok:
    var session: FlockMultiplayerSession = hosted.value
    show_code(session.join_code)   # six letters and digits; empty for everyone but the host

# A player, typing the code in any letter case
var joined: FlockResult = await Flock.multiplayer_service.join_session("k7q2xm").completed
if joined.ok:
    var session: FlockMultiplayerSession = joined.value
    for player in session.players:
        print(player.player_id)
```

`host_session(max_players = 0, data = {}, same_version_only = true)`: `max_players` is 2 to 16, and `0` takes the
game's default from its multiplayer settings in the Flock dashboard. `data` is the game's own (comfortably under 4 KB as JSON; what
JSON cannot carry, such as a `Vector2`, is refused before sending). With `same_version_only`, players on another game
version (`FlockConfig.game_version_id`) cannot join.

A player holds **one seat at a time** per game: hosting or joining another session gives the old seat up, and the old
session ends here as `END_MOVED_TO_ANOTHER_SESSION`. Joining the session the player already sits in answers it again.

**After a restart**, `get_my_session()` finds the seat, or answers `null` when the player is seated nowhere:

```gdscript
var mine: FlockResult = await Flock.multiplayer_service.get_my_session().completed
if mine.ok and mine.value != null:
    back_to_the_game(mine.value)
```

## Keeping the seat

The SDK keeps the seat with **heartbeats**: the first as soon as the session is held (a restart included, since reading
the session does not keep the seat), then one per interval the server sets (a third of the game's shorter timeout: 20
seconds with the defaults), each sent once and never held back by a slow answer. A heartbeat that fails (offline, a server error) logs one warning for the run of failures and
the heartbeats carry on; once one gets through again, a line says the seat is kept.

**Quitting does not leave the session**, so a restart finds the seat. Once heartbeats stop (the game quit, crashed or was
suspended), the server gives the seat up after the game's participant timeout (90 seconds by default), and after the host
timeout (60 seconds) moves a silent host's session to another seated player, or ends it when no one else is seated. Call `leave()` when the player chooses to
go, so the others see it at once.

## The session object

`FlockMultiplayerSession` stays up to date while the seat is the player's, and the SDK keeps it: `host_session()`,
`join_session()` and `get_my_session()` hand back **the same object** for as long as the player sits in that session.

| Member | What it is |
|---|---|
| `id`, `join_code` | The session, and the code others join with — **empty unless this player hosts** |
| `players` | `Array[FlockMultiplayerSessionPlayer]` (each a `player_id`), seated now, longest seated first |
| `host_player_id`, `is_host()` | Who hosts; only the host can end the session or hand hosting over |
| `max_players`, `data` | The seats, and the game's own data as the host set it |
| `has_ended()`, `end_reason()` | Whether the seat is still the player's, and why not |
| `connection` | How to reach the host, as the host published it (see "Playing together" below); empty until it does |

| Signal | When |
|---|---|
| `players_changed` | A player took a seat, left, was dropped or removed |
| `connection_changed` | The host published how to reach it again, or hosting moved and the old host's way is gone |
| `host_changed` | Another player hosts now: the host handed over, left or went silent (the player seated longest hosts). A player who becomes the host reads the join code from then on |
| `ended(reason)` | The session stopped being the player's; raised once |

As for a party, signals arrive on a later frame with the session already up to date, every process seated hears every
change through the background updates, and while those are down the session is read again every
`FlockConfig.multiplayer_read_again_seconds`; heartbeat answers bring changes too.

## The host's calls, and leaving

```gdscript
await session.make_host(player_id).completed   # host only: hand hosting to a seated player
await session.end().completed                  # host only: ends it for everyone, frees every seat
await session.leave().completed                # anyone; when the host leaves, the player seated longest hosts
```

Each completes with the session: up to date after `make_host`, ended after `end` and `leave`. A leave the server
answers "not a participant", "session not found" or "kicked" counts as leaving.

| Refused with | Because |
|---|---|
| `multiplayer.invalid_join_code` | No live session has that code: ask the host for the current one |
| `multiplayer.session_full` | Every seat is taken |
| `multiplayer.version_mismatch` | The session keeps to the host's game version, and this player runs another |
| `multiplayer.session_closed` | The host closed the session to new players |
| `multiplayer.kicked` | The host removed this player, who cannot rejoin this session |
| `multiplayer.not_host` | Only the host can do this, and hosting may have moved: check `is_host()` |
| `multiplayer.target_not_a_participant` | `make_host()` named a player who is not seated: use a `player_id` from `players` |
| `multiplayer.session_not_found` | The session ended or the seat was lost: the session ends here too, with its reason |
| `multiplayer.already_in_session` | Two calls tried to seat the player at once: make the call again |
| `multiplayer.join_code_unavailable` | The server found no free code at that moment: host again |
| `flock.invalid_argument` | Refused before sending: seats outside 2 to 16, an empty code or player id, data JSON cannot carry, or a session that has ended |

## How a session ends

`ended(reason)` carries one of these, and `end_reason()` reads it afterwards. The set is open: the server can add
reasons, so keep a default.

| Reason | What happened |
|---|---|
| `FlockMultiplayerSession.END_LEFT` | The player left with `leave()`, or from another device |
| `END_ENDED_BY_HOST` | The host ended it with `end()` |
| `END_HOST_LEFT` | The host left and nobody was left to take over |
| `END_EMPTY` | Every player left |
| `END_EXPIRED` | It reached the longest a session may last (the game's multiplayer settings) |
| `END_DROPPED` | The server stopped hearing the player's heartbeats and gave the seat up |
| `END_KICKED` | The host removed the player |
| `END_MOVED_TO_ANOTHER_SESSION` | The player hosted or joined another session |
| `END_SIGNED_OUT` | The sign-in ended: a sign-out, another player signing in, the sign-in expiring, or `Flock.initialize()` again. The seat stays on the server until it times out; `get_my_session()` after signing in finds it |

An ended session refuses its calls with `flock.invalid_argument`; read the player's session again with
`get_my_session()`.

## Playing together

A session seats the players; `start_multiplayer()` connects them, with Godot's own networking (ENet, which sends the
game's traffic over UDP, the internet's fast, connectionless way of sending data). The host's game listens and publishes
how to reach it; every other player's game waits for that, then connects. The same call on every device, here from a
node's script:

```gdscript
var started: FlockResult = await session.start_multiplayer(7777).completed
if started.ok:
    var peer: ENetMultiplayerPeer = started.value  # already set as the scene tree's multiplayer peer
    # Godot's networking runs: remote calls (`@rpc`), MultiplayerSpawner and MultiplayerSynchronizer work as usual.
    print("playing as peer ", multiplayer.get_unique_id())
else:
    push_warning(started.error.describe())
```

`start_multiplayer(port = 7777, multiplayer_api = null, wait_for_host_seconds = 60.0)` completes with the
`ENetMultiplayerPeer` (in the result's `value`) it set on `multiplayer_api` (the scene tree's when `null`).

- **The host** listens on `port` (UDP), then publishes, in the session's `connection`, its addresses on its own network
  (LAN), its public internet address, which it learns from a public server Flock lists (a STUN server), and its address
  on Flock's relay.
- **A player** waits up to `wait_for_host_seconds` for the host to publish, then connects: to the host's LAN address
  when the two share a public address (one network), else through Flock's relay. It completes once the connection is up,
  and gives up after about 40 seconds without an answer. A host that published no relay address (its relay could not
  open, or it runs a version before 1.11.0) is reached at its public address, as without the relay.

**Across networks**, a player reaches the host through Flock's relay (below), with nothing to set up on either router
(with `use_relay` set to `RELAY_NEVER`, the host's router must forward the UDP port to it instead); on one network, it
connects to the host directly, and the host's firewall must let the game in. A web build cannot open this connection, and
is refused with `flock.could_not_start`. When no STUN server answers the host, it publishes no public address (and logs a
warning once): players on other networks then reach it through the relay alone, and not at all with the relay off.

### Through Flock's relay

Flock's relay (a server Flock runs that passes packets between two players, a TURN server) carries the game's packets between players a direct connection cannot join:
no port forwarded on the host's router, a phone on mobile data, a network that keeps its devices apart. Godot's
networking runs over it unchanged: the same `start_multiplayer()`, the same `ENetMultiplayerPeer`, `@rpc`,
`MultiplayerSpawner` and `MultiplayerSynchronizer`, and the same join checks (a relayed player is held until Flock has
verified its join token, like anyone else). The game sets one thing, before `start_multiplayer()`, and only if the
default does not suit it:

```gdscript
session.use_relay = FlockMultiplayerSession.RELAY_WHEN_NEEDED  # the default
```

| `use_relay` | The host | A player |
|---|---|---|
| `RELAY_WHEN_NEEDED` (default) | Publishes its direct addresses and its relay address. When the relay cannot open, hosts directly and logs a warning (none when the relay is switched off for the game) | On the host's network (the same public address), tries the host's LAN address, and the relay when the host does not answer there within 3 seconds; on another network, goes through the relay, even when the host's port is forwarded. When its own relay cannot open, connects to the host's public address instead, and is refused with the relay's code only when that does not answer either |
| `RELAY_ALWAYS` | Listens on this device alone and publishes no direct address: nobody reaches it except through the relay | Goes through the relay; refused with `flock.relay_not_offered` when the host published no relay address |
| `RELAY_NEVER` | Publishes its direct addresses only, as without a relay | Connects directly; refused with `flock.could_not_connect` when the host is reached through the relay alone |

**Moving off the relay.** When the host and a player it let in through the relay both use `RELAY_WHEN_NEEDED`, the two
try to reach each other directly, with no setup: through the relay, each offers the addresses it can be reached at (its
LAN addresses, and its internet address as a public server Flock lists, or the relay server when reached over UDP, sees
it), then each sends small test messages to the other's. Once an end's test message is answered, its game packets go
directly, which is faster and spares the relay; the relay stays open, and the direct path lasts only while it does. When
the direct path hears nothing for 4 seconds, the packets go through the relay again, and that connection does not try
again until the game starts multiplayer again. The game's connection carries on through both, so its code sees no
change. Players on one network usually end up direct (not on a network that keeps its devices apart); across networks it
depends on the routers in between (when both ends' routers give each destination its own port, as many mobile carriers
do, the two stay on the relay). Each move prints one line (`[Flock] Packets to the host now go directly; ...`, and the
way back); so does an attempt that finds no direct path within about half a minute, after which the packets stay on the
relay for that connection. `RELAY_ALWAYS`, on either end, never moves: it keeps the device's addresses hidden. An end on
1.12.0 or earlier stays on the relay. A host opens one UDP port for every player's direct path, so the work of checking
it each moment does not grow with the number of players.

The relay is on for every game until it is switched off in the Flock dashboard, under **Multiplayer settings**; it is
also paused while the studio's bill is unpaid. Each player's address on it is kept while the game's peer runs,
and given back when the session ends, hosting moves, or the game closes or replaces its peer. If the relay stops
working mid-game, the session raises `relay_lost(error)` once (`flock.relay_lost`, saying why), and the game's peer then
sees its players drop, those on a direct path too:

```gdscript
session.relay_lost.connect(func(error: FlockError) -> void: push_warning(error.describe()))
```

The relay is reached over UDP where the network allows, else over TCP or TLS on the ports it lists, so a network that
blocks UDP still gets in. Every player through the relay runs 1.11.0 or later, the host included. A player on an
earlier version connects to a 1.11.0 host's public address, which needs the host's port forwarded across networks, and
cannot reach a `RELAY_ALWAYS` host at all (`flock.could_not_connect`).

Every start that opens the relay asks Flock for this seat's relay logins, so starting again and again in one session
runs into Flock's limits (`multiplayer.mint_rate_limited`, `multiplayer.seat_mint_limit`).

**When hosting moves** (`host_changed`), the old host's connection is gone: close the peer
(`multiplayer.multiplayer_peer.close()`) and call `start_multiplayer()` again. The new host then listens and publishes
(its relay address too, as its `use_relay` says), and the others connect to it, each its own way, as on the first start:

```gdscript
session.host_changed.connect(func() -> void:
    multiplayer.multiplayer_peer.close()
    var started: FlockResult = await session.start_multiplayer(7777).completed
    if not started.ok:
        push_warning(started.error.describe()))
```

A host that leaves or hands hosting over moves it at once. A host whose game stopped without leaving (it crashed, or
lost its network) is replaced about a minute after it went silent (the game's host timeout, 60 seconds by default, and the server's next check);
meanwhile the players' peers see the host drop (`server_disconnected`), and a start made
then still goes to the old host and fails with `flock.could_not_connect`. Wait for `host_changed` instead. A start still
under way when hosting moves does not hold up the next call: calling `start_multiplayer()` again ends it, with
"Hosting moved" in its error.

After `ended`, close the peer too: once `start_multiplayer()` has completed, the SDK leaves the peer to the game. (While
it is still starting, it closes its own peer when the session ends or hosting moves, and completes with an error.)

### Who gets in

Only the session's players get into the host's game. A player's `start_multiplayer()` asks Flock for a join token (it
lasts 60 seconds) and sends it in Godot's authentication step; the host holds the player there until Flock has verified
the token, then lets it in. Anyone else (no token, a made-up or expired one, one for another session, a player no longer
seated, or the same player connected twice) is told why and dropped before `peer_connected` fires, so none of its
traffic reaches the game. A host that cannot get Flock's answer within 8 seconds refuses the player rather than let it
in unchecked, and logs a warning for each player it refuses because Flock could not check the token.

The host's game can add its own check, run once Flock has verified the player. Set it before `start_multiplayer()`:

```gdscript
session.approve_joining_player = func(peer_id: int, player_id: String) -> Variant:
    if banned.has(player_id):
        return "You are banned from this lobby."  # a reason refuses; the player reads it
    return true  # false refuses without a reason
```

It may `await`: the player waits, for up to 9 seconds from connecting. A check that has not answered by then, answers
something else, or whose object was freed refuses the player, and the host logs a warning. To learn which Flock player sent a remote call,
ask the session:

```gdscript
@rpc("any_peer")
func say(text: String) -> void:
    print(session.player_id_of_peer(multiplayer.get_remote_sender_id()), ": ", text)
```

`player_id_of_peer(peer_id)` names peer 1 as the host and this device's own peer as the signed-in player; on the host,
every peer it let in. It is empty for any other peer, and once the peer has stopped.

`start_multiplayer()` needs a `SceneMultiplayer` (the scene tree's is one) with no `auth_callback` of the game's own:
it sets that callback, and `auth_timeout` to 10 seconds, until its peer stops running there, then puts back what the
game had. The host and its players run 1.8.0 or later: a host before it never answers a player's join token.

**A connection of the game's own** (Steam, a WebSocket server, a web build) skips `start_multiplayer()`: the host
publishes what its players need, and they read it from `connection`. Name its `mode` anything but `direct` and `relay`,
which are Flock's own: `start_multiplayer()` connects to those.

```gdscript
# The host
await session.publish_connection({"mode": "steam", "lobby": lobby_id}).completed
# Every other player, whenever the host publishes (connection is empty again when hosting moves)
session.connection_changed.connect(func():
    if not session.is_host() and session.connection.has("lobby"):
        join_steam_lobby(session.connection["lobby"]))
```

`publish_connection(values)` needs a `mode` of up to 32 characters, keeps the values comfortably under 4 KB as JSON,
and replaces what was published before.

| Refused with | Because |
|---|---|
| `flock.host_never_published` | The host published nothing within `wait_for_host_seconds`, the session ended first, or hosting moved to this player (call again: it hosts now) |
| `flock.could_not_start` | Godot's networking could not start: the port is taken on the host, the device has no network address, a player's connection could not be created, the session ended, hosting moved or the game set another peer on the API while the host started, no socket on this device could be opened to carry the relay, or a web build |
| `flock.could_not_connect` | The host did not answer at the address it published within about 40 seconds (its firewall, or no port forwarding across networks), or through the relay; it published no usable address or a connection of the game's own; the host is reached through the relay alone and this player's `use_relay` is `RELAY_NEVER`; or while this player connected the session ended, hosting moved, the host published a new way to reach it or the game set another peer on the API |
| `flock.relay_not_offered` | The relay is switched off for the game in the Flock dashboard, or paused until the studio's bill is paid (a `RELAY_WHEN_NEEDED` host then hosts directly, and a `RELAY_WHEN_NEEDED` player tries the host's public address); or the host published no relay address and this player's `use_relay` is `RELAY_ALWAYS` |
| `flock.relay_unreachable`, `flock.relay_refused` | The relay could not be reached by any way it lists (naming each way tried), or refused this device (the login, no room); a `RELAY_WHEN_NEEDED` host then hosts directly, and a `RELAY_WHEN_NEEDED` player connects to the host's public address (refused, naming that address too, when it does not answer either) |
| `multiplayer.mint_rate_limited`, `multiplayer.seat_mint_limit` | Flock gave no relay logins: too many asked for in a minute, or this seat has used its own; wait, or join the session again |
| `flock.relay_lost` | The relay stopped working as it opened or while the player joined (call again); mid-game, it arrives through `relay_lost` instead |
| `flock.join_refused` | The host did not let this player in: Flock found its join token not valid, the same player is already connected (after a lost connection, the host notices within about 30 seconds and the player can then join again), the host could not get Flock's answer in time, the session ended or moved to another host, the host's game refused it (its reason quoted), or the host held it 10 seconds without answering (a host before 1.8.0) |
| `flock.invalid_response` | Flock's answer to this player's request for a join token held no token |
| `multiplayer.session_not_found`, `multiplayer.kicked` | Flock gave this player no join token: it holds no seat in the session any more |
| `multiplayer.not_host` | Only the host publishes, and hosting may have moved: check `is_host()` |
| `flock.invalid_argument` | Refused before sending: a port outside 1 to 65535, a wait of 0 or less, no `MultiplayerAPI` to start (called before the game runs), a `MultiplayerAPI` that is not a `SceneMultiplayer`, an `auth_callback` of the game's own on it (give the check to `approve_joining_player`), a start of this session still running, a peer already running on the API (close it first), values without a `mode` or that JSON cannot carry, a `use_relay` that is none of the `RELAY_` constants, or a session that has ended |

## Matchmaking

A player searches a **queue** you set up in the Flock dashboard: how many players a match
needs, and how long a search may wait (300 seconds by default). The server forms matches about every ten seconds and
seats the matched players in a session (a new one, hosted by the player who waited longest), and the SDK hands that
session over.

```gdscript
var result: FlockResult = await Flock.multiplayer_service.find_match("duel", {"deck": "red"}).completed
if result.ok:
    var search: FlockMatchSearch = result.value
    search.matched.connect(func(session: FlockMultiplayerSession) -> void: start_game(session))
    search.ended.connect(func(reason: String) -> void: show_lobby(reason))
    # Later, if the player changes their mind
    await search.cancel().completed
```

`find_match(queue_name, attributes)` takes the queue's name as it is in the dashboard, **letter case included**; spaces
around it are dropped. `attributes` is the game's own data, kept with the search; the server does not read it. The call
completes once the server has queued the search.

A player **searches once at a time** per game. A search left running from an earlier launch is cancelled and the new one
made in its place; searching again while a search runs is refused with `matchmaking.already_queued` (at once, without sending, so a search
the server matched a moment before keeps its match), and calling
`find_match()` again before the first call has answered is refused with `flock.invalid_argument`.

**The match hands back its session.** `matched(session)` carries the `FlockMultiplayerSession` the SDK keeps, the same
object `get_my_session()` answers, already seated and kept up to date: everything in [Sessions](#sessions) applies to it.
`matched` comes just before `ended(FlockMatchSearch.END_MATCHED)`. When the game's multiplayer settings in the Flock
dashboard turn off creating a session on a match, or the seat was lost before the SDK could read it,
`ended(END_MATCHED)` comes alone: `matched` is not raised and `session` stays `null`.

## Searching as a party

The party's leader searches for the whole party, and every member is matched into the same session:

```gdscript
# Every member's game, the leader's too: connect when the party is made or joined
party.search_started.connect(func(search: FlockMatchSearch) -> void:
    search.matched.connect(start_game))

# The leader
var result: FlockResult = await party.find_match("squad").completed
```

`search_started(search)` reaches every member's game, so each follows the same search to the same match. A member
calling `find_match()` on the party is refused with `matchmaking.not_party_leader`. Any member's `cancel()` stops the
search for the whole party, and **the party changing stops it**: a player joining, leaving or removed, or the party
disbanded, ends it as `END_PARTY_CHANGED`. The leader can search again at once.

## The search object

| Member | What it holds |
|---|---|
| `id` | The search's id, one per player (in a party, each member's search has its own) |
| `queue_id` | The queue it searches in |
| `party_id` | The party searching together, or empty for a search alone |
| `session` | The session the match seated the player in; `null` until matched, and when no session was read (see above) |
| `has_ended()`, `end_reason()` | Whether, and why, the search ended |
| `cancel()` | Stops searching; in a party, for every member. Completes with the search, ended |

**`cancel()` always wins.** A match the server formed a moment before the cancel gives its seat up, so a player who
cancelled is not put in a game, and `matched` is not raised. If giving the seat up fails, a warning is logged and the
server frees the seat after the game's timeout (90 seconds by default).

**Quitting cancels the search.** As the game closes, the SDK sends the cancel and waits for it at most a second, so a
player who has gone is not matched, as long as the cancel got through. A Web export cannot send it; the server lets the search run out instead. Signing
out sends the cancel too, before the sign-out ends (a search still being made is waited for first), and so does
`Flock.initialize()` run again. These three only cancel: a match formed a moment before keeps its seat until the
server drops the player who stopped sending heartbeats.

While the server cannot send changes (busy, or out of reach), the search is read again every
`FlockConfig.multiplayer_read_again_seconds`.

| Code | What it means |
|---|---|
| `matchmaking.queue_not_found` | No queue of this game has that name (letter case counts) |
| `matchmaking.already_queued` | The player already searches (or the party does): cancel that search first |
| `matchmaking.not_party_leader` | Only the party's leader searches for it |
| `matchmaking.party_too_large` | The party has more players than the queue's matches hold |
| `matchmaking.player_not_eligible` | The queue only takes some players (the dashboard's segments) |
| `matchmaking.version_mismatch` | A party member runs another game version than the leader, or reported none, on a queue that matches the same version only |
| `matchmaking.search_input_required` | The queue matches by region or skill, which `find_match()` does not send in this version: use a queue without those rules |
| `party.not_found` | The party searching no longer exists |
| `flock.invalid_argument` | Refused before sending: an empty queue name, attributes JSON cannot carry, a second `find_match()` before the first answered, or a search that has ended |

## How a search ends

`ended(reason)` carries one of these, and `end_reason()` reads it afterwards. The set is open: the server can add
reasons, so keep a default.

| Reason | What happened |
|---|---|
| `FlockMatchSearch.END_MATCHED` | The server matched it; `session` holds the session |
| `END_CANCELLED` | This game or, in a party, another member's game cancelled it |
| `END_EXPIRED` | No match formed within the queue's search timeout |
| `END_PARTY_CHANGED` | The party changed while it searched, or ended here |
| `END_SIGNED_OUT` | The sign-in ended: a sign-out, another player signing in, the sign-in expiring, or `Flock.initialize()` again |

## In C#

`FlockClient.MultiplayerService` carries every call above, each awaited as `...Async`. The party, the session and the
search are the same objects as in GDScript: each signal is a C# event (`members_changed` → `MembersChanged`,
`ended(reason)` → `Ended`, a `string`), and each property reads the object as it is now, so `HostPlayerId` is the new
host as soon as `HostChanged` is raised. Every call that answers a party, a session or a search answers the same C#
object, so a handler attached once hears every change.

```csharp
using Godot;
using Flock;

FlockResult<FlockMultiplayerSession> hosted = await FlockClient.MultiplayerService.HostSessionAsync(4);
if (hosted.Ok)
{
    FlockMultiplayerSession session = hosted.Value;
    session.PlayersChanged += () => GD.Print($"{session.Players.Length} seated");
    session.Ended += reason => GD.Print($"session over: {reason}");
    GD.Print($"share this code: {session.JoinCode}");
    FlockResult<ENetMultiplayerPeer> started = await session.StartMultiplayerAsync(7777);
    GD.Print(started.Ok ? "listening" : started.Error.Message);
}
```

As in GDScript, a handler does not keep the object alive: the SDK holds it while it is the player's, and the game's
own reference after that. A handler that is a method of a node that was freed (a lobby screen the game left) is
dropped, and a handler that throws is logged without stopping the others. A list property
(`Players`, `Members`) builds a new array on each read, so read it once per change rather than every frame. The host's own check is a `Callable`:
`session.ApproveJoiningPlayer = Callable.From((long peerId, string playerId) => Variant.From(true));`. The relay's
choice is a string property, `session.UseRelay = FlockMultiplayerSession.RELAY_ALWAYS;`, and its loss an event,
`session.RelayLost += error => GD.Print(error.Message);`.
