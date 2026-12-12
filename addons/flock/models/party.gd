class_name FlockParty
extends RefCounted

## The signed-in player's party: who is in it, who leads it, its size and the
## game's own settings, kept up to date while it is the player's.
##
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.create_party().completed
## if result.ok:
##     var party: FlockParty = result.value
##     party.members_changed.connect(_show_lobby)
##     party.ended.connect(func(reason: String) -> void: print("party over: ", reason))
##     print("invite your friends with ", party.invite_code)
## [/codeblock]
##
## [b]The SDK keeps it.[/b] A player is in one party at a time per game, and
## [method FlockMultiplayerProvider.get_my_party] hands back this same object for
## as long as it is the player's; a variable of the game's own is not needed to
## keep hearing it. It hears every change in the background — another player
## joining, leaving or being removed, leadership moving, the leader changing the
## settings — and reads itself again after each call this game makes, so its
## signals come from the same place whoever made the change. While the server
## cannot send changes (busy, or out of reach) it is read again every
## [member FlockConfig.multiplayer_read_again_seconds].
##
## [b]A party searches as one:[/b] its leader calls [method find_match], and
## every member's game, the leader's too, hears the search through
## [signal search_started]; connect it when the party is made or joined.
##
## [b]Signals arrive on a later frame[/b], with the party already up to date.

## Why a party stopped being the player's: [member end_reason] and
## [signal ended]. An open set: compare with these constants.
## The player left it with [method leave].
const END_LEFT := "left"
## The party was disbanded: by this game's [method disband], or by its leader.
const END_DISBANDED := "disbanded"
## The leader removed the player from the party.
const END_KICKED := "kicked"
## The server no longer lists the player in the party, for a reason it did not
## say: the player left it from another device, or the change was found by
## reading the party again rather than heard.
const END_REMOVED := "removed"
## The sign-in the party belonged to ended: a sign-out, another player signing
## in, the sign-in expiring, or [method FlockClient.initialize] running again. The
## player is still in the party on the server;
## [method FlockMultiplayerProvider.get_my_party] after signing in finds it.
const END_SIGNED_OUT := "signed_out"

## The players in the party changed: [member members] is up to date.
signal members_changed
## Another player leads the party now: [member leader_player_id] is up to date.
signal leader_changed
## The leader changed [member max_size], [member settings] or both.
signal settings_changed
## The party stopped being the player's, raised once, with [param reason] one of
## the `END_` constants. Its calls are refused from then on.
signal ended(reason: String)
## The leader put the party in a queue: [param search] is this player's part of
## it, which every member's game follows to the same match. Raised in every
## member's game, the leader's too.
signal search_started(search: FlockMatchSearch)
## The leader hosted a session for the party ([method host_session]): the server
## seated every member in [param session], which the SDK now holds, as
## [method FlockMultiplayerProvider.get_my_session] answers. Raised in every
## member's game, the leader's too.
signal session_hosted(session: FlockMultiplayerSession)

## The party's id.
var id: String = ""
## The code other players join with, through
## [method FlockMultiplayerProvider.join_party]. Letter case does not matter.
var invite_code: String = ""
## The player who leads the party. Only the leader can remove players, hand over
## leadership, update or disband it, search for a match or host a session for it.
var leader_player_id: String = ""
## The players in the party, in the order they joined. When the leader leaves,
## the first of the others leads. A new array on every change.
var members: Array[FlockPartyMember] = []
## How many players the party holds, 2 to 64.
var max_size: int = 0
## The game's own data on the party, as the leader last set it. A new dictionary
## on every change.
var settings: Dictionary = {}

var _owner: WeakRef
## The signed-in player when the party became theirs, and that sign-in.
var _player_id: String = ""
var _session: FlockSession
var _sign_in_number: int = 0
## Set once, when the party ends.
var _end_reason: String = ""
## The loop's id for this party's listener, or 0.
var _listener_id: int = 0
## Holds this party until the signals raised for a later frame have gone out, so
## the SDK letting go of an ended party does not free it before [signal ended] fires.
var _keep_alive_until_raised: FlockParty
var _raises_waiting: int = 0


## True when the signed-in player leads the party.
func is_leader() -> bool:
	return leader_player_id == _player_id


## True once the party is no longer the player's here: its calls are then
## refused and it hears nothing more.
func has_ended() -> bool:
	return not end_reason().is_empty()


## Empty while the party is the player's; one of the `END_` constants once it
## has ended. A party whose sign-in ended reads [constant END_SIGNED_OUT] at once,
## before [signal ended] reaches the game.
func end_reason() -> String:
	if not _end_reason.is_empty():
		return _end_reason
	if _session == null or _session._sign_in_number() != _sign_in_number \
			or _session.was_replaced_by_a_new_client():
		return END_SIGNED_OUT
	return ""


## Leaves the party. A server that says the player is already out of it, or that
## the party is gone, counts as leaving. When the leader leaves, the first of the others leads; the last one
## out disbands it. Completes with this [FlockParty], ended.
func leave() -> FlockRequest:
	return _call("leave", [])


## Removes [param player_id] from the party. Leader only; the leader cannot
## remove themselves. Completes with this [FlockParty], read again.
func kick(player_id: String) -> FlockRequest:
	return _call("kick", [player_id])


## Hands leadership to [param player_id], who must be in the party. Leader
## only. Completes with this [FlockParty], read again.
func make_leader(player_id: String) -> FlockRequest:
	return _call("make_leader", [player_id])


## Changes the party's size, its settings or both: a [param max_size] of 0 and
## a [param settings] of null keep the current value. New settings replace all
## of the old ones; settings JSON cannot carry (a [Vector2]) are refused before
## sending. Leader only. Completes with this [FlockParty], read again.
func update(max_size: int = 0, settings: Variant = null) -> FlockRequest:
	return _call("update", [max_size, settings])


## Searches for a match with the whole party, in the queue named
## [param queue_name] (as it is named in the Flock dashboard, letter case
## included), carrying [param attributes], the game's own data, which the
## server keeps with the search and never reads. Leader only: a member is
## refused with `matchmaking.not_party_leader`. Completes with a [FlockMatchSearch]
## (the leader's own) once the server has queued it; every member's game hears
## [signal search_started]. The party is matched together, never split.
## [param rules] carries what the queue matches on: the leader's region, skill and
## pings count for every member, and [method FlockMatchRules.set_for_member] gives a
## member their own.
func find_match(queue_name: String, attributes: Dictionary = {}, rules: FlockMatchRules = null) -> FlockRequest:
	return _call("find_match", [queue_name, attributes, rules])


## Hosts a session for the whole party, taking the arguments
## [method FlockMultiplayerProvider.host_session] takes: the leader hosts and every
## member is seated at once (a member seated in another session is moved out of
## it), and a search the party had queued is cancelled. The seats must hold every
## member. Leader only: a member is refused with `party.not_party_leader`.
## Completes with a [FlockMultiplayerSession]. Every member's game that holds the
## party (or a session) holds the new session too, through its background updates;
## another finds it with [method FlockMultiplayerProvider.get_my_session].
func host_session(max_players: int = 0, data: Dictionary = {}, same_version_only: bool = true,
		settings: FlockSessionSettings = null) -> FlockRequest:
	return _call("host_session", [max_players, data, same_version_only, settings])


## Disbands the party, so every player in it is free to make or join another.
## Leader only. Completes with this [FlockParty], ended.
func disband() -> FlockRequest:
	return _call("disband", [])


func _call(what: String, arguments: Array) -> FlockRequest:
	var owner: FlockMultiplayerProvider = _owner.get_ref() if _owner != null else null
	if owner == null:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("A party call"))
	return owner.callv("_party_" + what, [self] + arguments)


# ── For the SDK's own use ────────────────────────────────────────────────────

static func _from_answer(owner: FlockMultiplayerProvider, session: FlockSession, data: Dictionary) -> FlockParty:
	var party := FlockParty.new()
	party._owner = weakref(owner)
	party._session = session
	party._sign_in_number = session._sign_in_number()
	party._player_id = session.player_id()
	# Taken before the id is set, so the first answer raises nothing.
	party._take(data)
	party.id = str(data.get("id", ""))
	return party


## Takes a newer answer and raises what it changed, on a later frame. An answer
## without members (every write's) keeps the members already known.
func _take(data: Dictionary) -> void:
	var members_before := _member_ids(members)
	var leader_before := leader_player_id
	var size_before := max_size
	var settings_before := settings
	invite_code = str(data.get("invite_code", invite_code))
	leader_player_id = str(data.get("leader_player_id", leader_player_id))
	max_size = int(data.get("max_size", max_size))
	var new_settings: Variant = data.get("settings")
	settings = (new_settings as Dictionary).duplicate(true) if new_settings is Dictionary else {}
	if data.get("members") is Array:
		var read: Array[FlockPartyMember] = []
		for member in data["members"]:
			if member is Dictionary:
				read.append(FlockPartyMember.from_dict(member))
		members = read
	if id.is_empty():
		return
	if _member_ids(members) != members_before:
		_raise(members_changed)
	if leader_player_id != leader_before:
		_raise(leader_changed)
	if max_size != size_before or settings != settings_before:
		_raise(settings_changed)


## Ends the party once, with [param reason]; a sign-in that ended reads as
## [constant END_SIGNED_OUT] whatever ended it. Raises [signal ended] on a later frame.
func _end(reason: String) -> void:
	if not _end_reason.is_empty():
		return
	var signed_out := end_reason() == END_SIGNED_OUT
	_end_reason = END_SIGNED_OUT if signed_out else reason
	_raise(ended, [_end_reason])


func _raise(which: Signal, arguments: Array = []) -> void:
	_keep_alive_until_raised = self
	_raises_waiting += 1
	_raise_now.call_deferred(which, arguments)


func _raise_now(which: Signal, arguments: Array) -> void:
	which.emit.callv(arguments)
	_raises_waiting -= 1
	if _raises_waiting == 0:
		_keep_alive_until_raised = null


static func _member_ids(list: Array[FlockPartyMember]) -> PackedStringArray:
	var ids := PackedStringArray()
	for member in list:
		ids.append(member.player_id)
	return ids
