# Multiplayer: parties and sessions

Group players before they play together (a party, joined by an invite code), and seat them in a session to play in
(joined by a join code, which only the host reads).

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
| `leader_player_id`, `is_leader()` | Who leads; only the leader can remove players, hand over leadership, update or disband |
| `max_size`, `settings` | The size, and the game's own data on the party |
| `has_ended()`, `end_reason()` | Whether it is still the player's, and why not |

| Signal | When |
|---|---|
| `members_changed` | A player joined, left or was removed |
| `leader_changed` | Another player leads now (the leader handed over, or left: the first of the others leads) |
| `settings_changed` | The leader changed the size, the settings or both |
| `ended(reason)` | The party stopped being the player's; raised once |

Signals arrive on a later frame, with the party already up to date. **Every process in the party hears every change**,
whoever made it: changes reach the others in the background, through one held call to the server that runs only while
the player holds a party. A change this game makes is read back the same way, so the signals come from one place.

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

| Signal | When |
|---|---|
| `players_changed` | A player took a seat, left, was dropped or removed |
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
