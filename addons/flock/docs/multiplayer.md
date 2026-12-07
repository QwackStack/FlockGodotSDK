# Multiplayer: parties

Group players before they play together: a party, joined by an invite code.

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

