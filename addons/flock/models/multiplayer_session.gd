class_name FlockMultiplayerSession
extends RefCounted

## The session the signed-in player holds a seat in: who is seated, who hosts,
## its seats and the game's own data, kept up to date while the seat is the
## player's. What the server sets is read-only: the host changes it with
## [method update].
##
## [codeblock]
## var settings := FlockMultiplayerSessionSettings.new()
## settings.max_players = 4
## var result: FlockResult = await Flock.multiplayer_service.host_session(settings).completed
## if result.ok:
##     var session: FlockMultiplayerSession = result.value
##     session.players_changed.connect(_show_lobby)
##     session.ended.connect(func(reason: String) -> void: print("session over: ", reason))
##     print("share this code with your friends: ", session.join_code)
## [/codeblock]
##
## [b]Private by default.[/b] A session is joined with its
## [member join_code] alone, and only the host reads the code: the other players
## read an empty one. The host hands it out (a lobby screen, a party's chat). A
## [member public] session is also listed by
## [method FlockMultiplayerProvider.browse_sessions] and joined by its id or with
## [method FlockMultiplayerProvider.quick_join].
##
## [b]The SDK keeps it.[/b] A player holds one seat at a time per game, and
## [method FlockMultiplayerProvider.host_session], [method FlockMultiplayerProvider.join_session],
## [method FlockMultiplayerProvider.join_session_by_id], [method FlockMultiplayerProvider.quick_join]
## and [method FlockMultiplayerProvider.get_my_session] hand back this same object
## for as long as the seat is the player's. The SDK keeps the seat with
## heartbeats at the interval the server sets (20 seconds with the server's
## default timeouts), and hears every change in the background: a player joining,
## leaving or being dropped, hosting moving. While the server cannot send changes
## (busy, or out of reach) it is read again every
## [member FlockConfig.multiplayer_read_again_seconds].
##
## [b]A seat outlives the game.[/b] Quitting does not leave the session: a
## restart finds the seat again with
## [method FlockMultiplayerProvider.get_my_session]. Once heartbeats stop, the
## server gives the seat up after the game's timeout (90 seconds by default), and
## a silent host's session moves to another player after 60. Call [method leave]
## when the player chooses to go, so the others see it at once.
##
## [b]Playing together.[/b] [method start_multiplayer] starts the game's own
## Godot networking for the session: the host listens and publishes how to reach
## it, and every other player connects to it.
## [codeblock]
## var result: FlockResult = await session.start_multiplayer(7777).completed
## if result.ok:
##     print("playing as peer ", multiplayer.get_unique_id())
## else:
##     push_warning(result.error.describe())
## [/codeblock]
##
## [b]Only the session's players get in.[/b] The host holds each player that
## connects until Flock has verified the join token the player's
## [method start_multiplayer] sent, then asks the game's own
## [member approve_joining_player]; anyone else is refused and told why, before
## Godot's [signal MultiplayerAPI.peer_connected] fires. [method player_id_of_peer]
## says which Flock player a peer is, and [method peer_id_of_player] which peer a
## Flock player is.
##
## [b]Signals arrive on a later frame[/b], with the session already up to date.

## Why a session stopped being the player's: [method end_reason] and
## [signal ended]. An open set: the server can add reasons, so compare with
## these constants and keep a default.
## The player left it, with [method leave] or from another device.
const END_LEFT := "left"
## The host ended it, with [method end].
const END_ENDED_BY_HOST := "ended_by_host"
## The host left and nobody was left to take over.
const END_HOST_LEFT := "host_left"
## Every player left.
const END_EMPTY := "empty"
## It reached the longest a session may last, set in the game's multiplayer
## settings in the Flock dashboard.
const END_EXPIRED := "expired"
## The server stopped hearing from the player's heartbeats and gave the seat up.
const END_DROPPED := "dropped"
## The host removed the player, who cannot rejoin this session.
const END_KICKED := "kicked"
## The player hosted, joined or quick-joined another session, or their party's
## leader hosted one for the party, which gives this seat up.
const END_MOVED_TO_ANOTHER_SESSION := "moved_to_another_session"
## The sign-in the session belonged to ended: a sign-out, another player signing
## in, the sign-in expiring, or [method FlockClient.initialize] running again.
## The player still holds the seat on the server until it times out;
## [method FlockMultiplayerProvider.get_my_session] after signing in finds it.
const END_SIGNED_OUT := "signed_out"

## Whether [method start_multiplayer] connects through Flock's relay
## ([member relay_mode]).
enum RelayMode {
	## Through Flock's relay unless the player shares the host's network. The host
	## publishes both ways; a player on the host's network tries its LAN address
	## first (the relay when the host does not answer there within 3 seconds), and
	## anyone else goes through the relay.
	WHEN_NEEDED,
	## Always through Flock's relay. The host listens on this device alone and
	## publishes no address of its own.
	ALWAYS,
	## Never through Flock's relay, only directly.
	NEVER,
}

## The seated players changed: [member players] is up to date.
signal players_changed
## Another player hosts the session now: [member host_player_id] is up to date.
signal host_changed
## The host published how to reach it again, or hosting moved and the old
## host's way is gone: [member connection] is up to date.
signal connection_changed
## The host changed how the session is found and joined: [member public],
## [member open_to_new_players], [member mode], [member map], [member max_players],
## [member data] and [member join_code] are up to date.
signal settings_changed
## The search for replacement players changed (opened, filled a seat, filled,
## stopped, ran out or ended): [param search] is [member replacement_search], up
## to date, or null when the server reads none.
signal replacement_search_changed(search: FlockReplacementSearch)
## The session stopped being the player's, raised once, with [param reason] one
## of the [code]END_[/code] constants or a reason the server added. Its calls are refused
## from then on.
signal ended(reason: String)
## Flock's relay, which [method start_multiplayer] connected this device
## through, stopped working mid-game ([constant FlockError.RELAY_LOST], saying
## why); the game's peer will see its players drop. Raised once per start.
signal relay_lost(error: FlockError)

## The session's id.
var id: String:
	get: return _id
	set(_value): _refuse_change("id")
## The code other players join with, through
## [method FlockMultiplayerProvider.join_session]; letter case does not matter.
## [b]Empty unless the signed-in player hosts[/b] while the session is private: only
## the host reads a private session's code. When hosting moves to this player, the
## code arrives with that change, before [signal host_changed].
## [method new_join_code] replaces it.
var join_code: String:
	get: return _join_code
	set(_value): _refuse_change("join_code")
## The player who hosts the session. Only the host can end it or hand hosting
## over; when the host leaves or goes silent, the player seated longest hosts.
var host_player_id: String:
	get: return _host_player_id
	set(_value): _refuse_change("host_player_id")
## The players seated now, longest seated first. A new array on every change.
var players: Array[FlockMultiplayerSessionPlayer]:
	get: return _players
	set(_value): _refuse_change("players")
## How many players the session seats, 2 to 16.
var max_players: int:
	get: return _max_players
	set(_value): _refuse_change("max_players")
## The game's own data on the session, as the host set it.
var data: Dictionary:
	get: return _data
	set(_value): _refuse_change("data")
## True when anyone may find the session with
## [method FlockMultiplayerProvider.browse_sessions] and join it by its id or with
## [method FlockMultiplayerProvider.quick_join], and every seated player reads
## [member join_code]. False (the default when hosting) keeps it private.
## The host changes it with [method update].
var public: bool:
	get: return _public
	set(_value): _refuse_change("public")
## False once the host closed the session to new players: no one joins it then,
## by code, by id or with quick_join(). The host changes it with [method update].
var open_to_new_players: bool:
	get: return _open_to_new_players
	set(_value): _refuse_change("open_to_new_players")
## The label players filter on (the game's mode, say), or empty. The host changes
## it with [method update].
var mode: String:
	get: return _mode
	set(_value): _refuse_change("mode")
## The second label players filter on (the map, say), or empty. The host changes
## it with [method update].
var map: String:
	get: return _map
	set(_value): _refuse_change("map")
## The newest search for players to fill the session's free seats
## ([method find_replacement_players]), whatever became of it; null when none was
## started. A new object each time the session is read; [signal replacement_search_changed]
## says when it changed.
var replacement_search: FlockReplacementSearch:
	get: return _replacement_search
	set(_value): _refuse_change("replacement_search")
## How to reach the host, as it published it: its `mode` ("relay" for
## [method start_multiplayer]'s when it holds an address on Flock's relay, with
## its direct addresses too unless [member relay_mode] is [constant RelayMode.ALWAYS];
## "direct" when it holds none; "direct" and "relay" are Flock's own, so a game
## names its own mode anything else with [method publish_connection]) and the
## values that mode needs. Empty until the
## host publishes, and again when hosting moves, until the new host does.
var connection: Dictionary:
	get: return _connection
	set(_value): _refuse_change("connection")
## The host game's own check of a player joining through [method start_multiplayer],
## run once Flock has verified the player's join token: called with the player's
## peer id and Flock player id, it returns [code]true[/code] to let the player in,
## or [code]false[/code] or a reason ([String]) to refuse, which the player's
## [method start_multiplayer] quotes. In GDScript it may [code]await[/code]: the
## player is held meanwhile, for up to 9 seconds from connecting, after which the
## player is refused and the host logs a warning. An
## answer that is none of these, or a check whose object was freed, refuses too,
## with a warning. Empty lets every verified
## player in. Read on the host only; set it before [method start_multiplayer].
## [codeblock]
## session.approve_joining_player = func(peer_id: int, player_id: String) -> Variant:
##     return true if not banned.has(player_id) else "You are banned from this lobby."
## [/codeblock]
var approve_joining_player: Callable = Callable()
## Whether [method start_multiplayer] connects through Flock's relay, which
## reaches a host no other player could otherwise (no port forwarded, a network
## that keeps devices apart): [constant RelayMode.WHEN_NEEDED] by default. Set it
## before [method start_multiplayer].
var relay_mode: RelayMode = RelayMode.WHEN_NEEDED

var _id: String = ""
var _join_code: String = ""
var _host_player_id: String = ""
var _players: Array[FlockMultiplayerSessionPlayer] = []
var _max_players: int = 0
var _data: Dictionary = {}
var _public: bool = false
var _open_to_new_players: bool = true
var _mode: String = ""
var _map: String = ""
var _replacement_search: FlockReplacementSearch = null
var _connection: Dictionary = {}

var _owner: WeakRef
## The signed-in player when the seat became theirs, and that sign-in.
var _player_id: String = ""
var _session: FlockSession
var _sign_in_number: int = 0
## Set once, when the session ends.
var _end_reason: String = ""
## The match that made the session, or empty: hosted, joined or quick-joined.
var _match_id: String = ""
## The loop's id for this session's listener, or 0.
var _listener_id: int = 0
## How often to heartbeat, as the server says for the game's timeouts.
var _heartbeat_seconds: float = 20.0
## Grows each time hosting moves: a reading with a lower one is older than what is held.
var _host_epoch: int = 0
## Grows each time the host publishes: a reading with a lower one is older.
var _connection_epoch: int = 0
## The [method start_multiplayer] call running, if any: a second start is refused meanwhile,
## unless hosting moved since it began. Weak, so a finished one (whose result holds the peer) is not kept.
var _multiplayer_start: WeakRef
## [member _host_epoch] when the running start began, and whether it began as the host.
var _multiplayer_start_host_epoch: int = 0
var _multiplayer_start_as_host: bool = false
## The listening peer of the running start, when it hosts: let go at once when a newer start replaces it.
var _multiplayer_start_peer: WeakRef
## The API and peer the last start set up, for stop_multiplayer(): kept after the peer disconnects.
var _started_api: WeakRef
var _started_peer: WeakRef
## The relay address the running start holds, or null; closed when the session
## ends, hosting moves or the game's peer stops.
var _relay: FlockRelayConnection
## Holds this session until the signals raised for a later frame have gone out,
## so the SDK letting go of an ended session does not free it before
## [signal ended] fires.
var _keep_alive_until_raised: FlockMultiplayerSession
var _raises_waiting: int = 0


## True when the signed-in player hosts the session.
func is_host() -> bool:
	return host_player_id == _player_id


## True once the session is no longer the player's here: its calls are then
## refused and it hears nothing more.
func has_ended() -> bool:
	return not end_reason().is_empty()


## Empty while the seat is the player's; one of the `END_` constants (or a
## reason the server added) once it has ended. A session whose sign-in ended
## reads [constant END_SIGNED_OUT] at once, before [signal ended] reaches the game.
func end_reason() -> String:
	if not _end_reason.is_empty():
		return _end_reason
	if _session == null or _session._sign_in_number() != _sign_in_number \
			or _session.was_replaced_by_a_new_client():
		return END_SIGNED_OUT
	return ""


## Gives up the seat. When the host leaves, the player seated longest hosts; the
## last one out ends the session. A server that says the player holds no seat
## any more counts as leaving. Completes with this [FlockMultiplayerSession],
## ended as [constant END_LEFT].
func leave() -> FlockRequest:
	return _call("leave", [])


## Ends the session for every player and frees every seat. Host only.
## Completes with this [FlockMultiplayerSession], ended as
## [constant END_ENDED_BY_HOST].
func end() -> FlockRequest:
	return _call("end", [])


## Hands hosting to [param player_id], who must be seated. Host only.
## Completes with this [FlockMultiplayerSession], [member host_player_id] up to date.
func make_host(player_id: String) -> FlockRequest:
	return _call("make_host", [player_id])


## Changes what [param settings] sets: whether the session is [member public] and
## [member open_to_new_players], its [member mode] and [member map] (an empty one
## clears it), [member max_players] (never below the players seated) and [member data]
## (replaced whole). Members left null stay as they are. Host only.
## Completes with this [FlockMultiplayerSession], up to date; the other players
## read the change in the background, with [signal settings_changed]. A host whose
## [method start_multiplayer] runs needs no restart for more seats.
func update(settings: FlockMultiplayerSessionSettings) -> FlockRequest:
	return _call("update", [settings])


## Removes [param player_id] from the session; a removed player cannot rejoin it,
## and their session ends as [constant END_KICKED]. On the host, a running
## [method start_multiplayer] disconnects them at once. Host only; the host cannot
## remove themselves. Completes with this [FlockMultiplayerSession], [member players] up to date.
func kick(player_id: String) -> FlockRequest:
	return _call("kick", [player_id])


## Replaces the [member join_code]: the old code stops working at once, and players
## already seated keep their seats. Host only. Completes with this
## [FlockMultiplayerSession], the new code in [member join_code].
func new_join_code() -> FlockRequest:
	return _call("new_join_code", [])


## Fills the session's free seats with players searching in the matchmaking queue
## that made the session (a seat counts as free up to the queue's match size, not
## [member max_players]), searching for [param time_limit_seconds] (15 to 3600; 0
## takes the queue's search timeout), never past the session's own end. The session
## must be open to new players. Host only, on a session a match made.
## Completes with this [FlockMultiplayerSession], its [member replacement_search]
## open; asking again while one is open changes nothing. Each player it seats
## arrives as a joining player does ([signal players_changed]).
func find_replacement_players(time_limit_seconds: int = 0) -> FlockRequest:
	return _call("find_replacement_players", [time_limit_seconds])


## Stops the search [method find_replacement_players] started; players it already
## seated keep their seats. Host only (a player hosting moved to can stop the old
## host's search). Completes with this [FlockMultiplayerSession], its
## [member replacement_search] up to date; a search that had already ended (or none
## at all) counts as stopped.
func stop_finding_replacement_players() -> FlockRequest:
	return _call("stop_finding_replacement_players", [])


## Starts the game's own Godot networking for this session on
## [param multiplayer_api] (the scene tree's when null). Completes with an
## [ENetMultiplayerPeer], already set as the API's multiplayer peer.
##
## [b]The host[/b] listens on [param port] (UDP) with room for 15 other players (the
## most a session seats, so [method update] needs no restart), letting in only the
## seated, then publishes its addresses: those on its network, its public address
## from one request to a STUN server Flock lists, and its address on Flock's relay. [b]Every other player[/b] waits up to
## [param wait_for_host_seconds] for the host to publish, then connects: to the
## host's address on its network when the two share a public address, else
## through Flock's relay (or at the host's public address when it published no
## relay address), and completes once connected. [member relay_mode] changes that
## (through the relay always, or never); the relay needs no port forwarded.
##
## Refused with [code]flock.host_never_published[/code], [code]flock.could_not_start[/code] (the port is
## taken, no network address, or a web build, which cannot open the connection),
## [code]flock.could_not_connect[/code], a [code]flock.relay_[/code] code, or [code]flock.invalid_argument[/code]
## while a start runs (unless hosting moved since it began: this call then ends
## it, "Hosting moved") or a peer already runs on the API; each failure says why
## and what to do. The relay is given back when the session ends, hosting moves,
## or the game's peer stops; [signal relay_lost] says when it stopped by itself. After [signal host_changed], the game
## calls [method stop_multiplayer], then this again.
##
## Only the session's players get in: a player sends a join token Flock gives it,
## and the host lets it in once Flock has verified the token and
## [member approve_joining_player] agrees. A refused player's start fails with
## [code]flock.join_refused[/code], saying why. [param multiplayer_api] must be a
## [SceneMultiplayer] with no [member SceneMultiplayer.auth_callback] of the
## game's own: the SDK sets it, and its [member SceneMultiplayer.auth_timeout] to
## 10 seconds, until the peer stops running on it, then puts back what was there.
func start_multiplayer(port: int = 7777, multiplayer_api: MultiplayerAPI = null,
		wait_for_host_seconds: float = 60.0) -> FlockRequest:
	return _call("start_multiplayer", [port, multiplayer_api, wait_for_host_seconds])


## Publishes how to reach this player's game as the host, for a connection the
## game makes itself (Steam, a WebSocket server, a web build): [param values]
## must hold a `mode` of the game's own naming (up to 32 characters) and whatever
## else its players need, comfortably under 4 KB as JSON. Replaces what was
## published before; every player's [member connection] receives it, with
## [signal connection_changed]. Host only. Completes with this
## [FlockMultiplayerSession].
func publish_connection(values: Dictionary) -> FlockRequest:
	return _call("publish_connection", [values])


## The Flock player of [param peer_id] on the peer [method start_multiplayer]
## started, while it runs: peer 1 is the host, this device's own peer id is the
## signed-in player, and on the host every peer it let in is the player Flock
## verified. Empty for any other peer, or once that peer stopped.
## [codeblock]
## @rpc("any_peer")
## func say(text: String) -> void:
##     print(session.player_id_of_peer(multiplayer.get_remote_sender_id()), ": ", text)
## [/codeblock]
func player_id_of_peer(peer_id: int) -> String:
	return FlockJoinChecks.player_id_of_peer(self, peer_id)


## The peer id of [param player_id] on the peer [method start_multiplayer]
## started, while it runs, for [method Node.rpc_id]: 1 for the host, this device's
## own peer id for the signed-in player, and on the host the peer of every player
## it let in. 0 for any other player, or once the peer stopped.
func peer_id_of_player(player_id: String) -> int:
	return FlockJoinChecks.peer_id_of_player(self, player_id)


## Stops the networking [method start_multiplayer] started for this session:
## closes its peer and puts Godot's offline peer back on the [MultiplayerAPI]
## with the API's own settings, and gives the relay back. A start still on its
## way fails with [code]flock.could_not_start[/code] or
## [code]flock.could_not_connect[/code]. Nothing happens when none runs. The seat
## stays the player's: [method start_multiplayer] starts again, as after
## [signal host_changed]; [method leave] gives the seat up.
func stop_multiplayer() -> void:
	var starting: FlockRequest = _multiplayer_start.get_ref() if _multiplayer_start != null else null
	if starting != null and not starting.is_done():
		var error := FlockError.make(FlockError.COULD_NOT_START if _multiplayer_start_as_host else FlockError.COULD_NOT_CONNECT,
			"stop_multiplayer() stopped the session's networking while it started.")
		error.fix = "Call start_multiplayer() again when the game wants to play."
		starting._complete(FlockResult.failure(error))
		var listening: ENetMultiplayerPeer = _multiplayer_start_peer.get_ref() if _multiplayer_start_peer != null else null
		if listening != null:
			listening.close()
	FlockJoinChecks.stop(self)


func _call(what: String, arguments: Array) -> FlockRequest:
	var owner: FlockMultiplayerProvider = _owner.get_ref() if _owner != null else null
	if owner == null:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("A session call"))
	return owner.callv("_session_" + what, [self] + arguments)


# ── For the SDK's own use ────────────────────────────────────────────────────

static func _from_answer(owner: FlockMultiplayerProvider, session: FlockSession, answer: Dictionary) -> FlockMultiplayerSession:
	var made := FlockMultiplayerSession.new()
	made._owner = weakref(owner)
	made._session = session
	made._sign_in_number = session._sign_in_number()
	made._player_id = session.player_id()
	# Taken before the id is set, so the first answer raises nothing.
	made._take(answer)
	made._id = str(answer.get("id", ""))
	return made


## True when [param answer] was read before what is held: hosting moved since.
func _is_older(answer: Dictionary) -> bool:
	return int(answer.get("host_epoch", _host_epoch)) < _host_epoch \
		or int(answer.get("connection_epoch", _connection_epoch)) < _connection_epoch


## Takes a newer answer and, with [param raise_changes], raises what it changed
## on a later frame.
func _take(answer: Dictionary, raise_changes: bool = true) -> void:
	var players_before := _player_ids(players)
	var host_before := host_player_id
	var epoch_before := _host_epoch
	var connection_epoch_before := _connection_epoch
	var connection_before := connection
	var settings_before := _settings_state()
	var search_before := _search_state()
	_join_code = str(answer["join_code"]) if answer.get("join_code") is String else ""
	_host_player_id = str(answer.get("host_player_id", host_player_id))
	_max_players = int(answer.get("max_players", max_players))
	_host_epoch = int(answer.get("host_epoch", _host_epoch))
	var new_data: Variant = answer.get("data")
	_data = (new_data as Dictionary).duplicate(true) if new_data is Dictionary else {}
	_data.make_read_only()  # read-only in place too: the server's copy, changed with update()
	if answer.get("visibility") is String:
		_public = answer["visibility"] == "public"
	if answer.get("joinable") is bool:
		_open_to_new_players = answer["joinable"]
	_mode = str(answer["mode"]) if answer.get("mode") is String else ""
	_map = str(answer["map"]) if answer.get("map") is String else ""
	if answer.has("match_id"):
		_match_id = str(answer["match_id"]) if answer["match_id"] is String else ""
	var search: Variant = answer.get("backfill")
	_replacement_search = FlockReplacementSearch.from_dict(search) if search is Dictionary else null
	var new_connection: Variant = answer.get("connection_info")
	_connection = (new_connection as Dictionary).duplicate(true) if new_connection is Dictionary else {}
	_connection.make_read_only()
	_connection_epoch = int(answer.get("connection_epoch", _connection_epoch))
	# An interval that is missing, zero or below keeps the one held (20 s until the server gives one).
	var interval: Variant = answer.get("heartbeat_interval_seconds")
	if (interval is float or interval is int) and float(interval) > 0.0:
		_heartbeat_seconds = maxf(1.0, float(interval))
	if answer.get("participants") is Array:
		var seated: Array[FlockMultiplayerSessionPlayer] = []
		for seat in answer["participants"]:
			if seat is Dictionary and str(seat.get("status", "")) == "joined":
				seated.append(FlockMultiplayerSessionPlayer.from_dict(seat))
		seated.make_read_only()
		_players = seated
		_let_relayed_players_in()
	if id.is_empty() or not raise_changes:
		return
	if _player_ids(players) != players_before:
		_raise(players_changed)
	# Hosting that moved away and back between two readings moved all the same.
	if host_player_id != host_before or _host_epoch != epoch_before:
		_raise(host_changed)
	if _connection_epoch != connection_epoch_before or connection != connection_before:
		_raise(connection_changed)
	if _settings_state() != settings_before:
		_raise(settings_changed)
	if _search_state() != search_before:
		_raise(replacement_search_changed, [replacement_search])


func _settings_state() -> Array:
	return [public, open_to_new_players, mode, map, max_players, data, join_code]


func _search_state() -> Array:
	if replacement_search == null:
		return []
	return [replacement_search.status, replacement_search.seats_open, replacement_search.seats_filled,
		replacement_search.expires_at]


## Ends the session once, with [param reason]; a sign-in that ended reads as
## [constant END_SIGNED_OUT] whatever ended it. Raises [signal ended] on a later frame.
func _end(reason: String) -> void:
	if not _end_reason.is_empty():
		return
	var signed_out := end_reason() == END_SIGNED_OUT
	_end_reason = END_SIGNED_OUT if signed_out else reason
	_raise(ended, [_end_reason])


## On the host, lets every seated player's published relay address in through its
## relay (a relay may give each player an address of its own), and no one else's:
## a player who left is no longer let in. The relay's own IP stays: a relay that
## gives every address one IP lets in the players reaching it with that.
func _let_relayed_players_in() -> void:
	if _relay == null or not is_host():
		return
	var addresses: Array[String] = [_relay.relayed_address()]
	for player in players:
		if not player._relay_address.is_empty():
			addresses.append(player._relay_address)
	_relay.allow_only(addresses)


## A game that assigns a member the server sets is told it changes nothing.
func _refuse_change(member: String) -> void:
	var how := {"connection": "The host publishes it with start_multiplayer() or publish_connection().",
		"replacement_search": "The host changes it with find_replacement_players() or stop_finding_replacement_players()."}
	push_error("[Flock] FlockMultiplayerSession.%s is read-only: the server sets it and the SDK keeps it up to date. %s" % [member,
		how.get(member, "The host changes the session with update(), kick(), make_host(), new_join_code() or end().")])


func _raise(which: Signal, arguments: Array = []) -> void:
	_keep_alive_until_raised = self
	_raises_waiting += 1
	_raise_now.call_deferred(which, arguments)


func _raise_now(which: Signal, arguments: Array) -> void:
	which.emit.callv(arguments)
	_raises_waiting -= 1
	if _raises_waiting == 0:
		_keep_alive_until_raised = null


static func _player_ids(list: Array[FlockMultiplayerSessionPlayer]) -> PackedStringArray:
	var ids := PackedStringArray()
	for player in list:
		ids.append(player.player_id)
	return ids
