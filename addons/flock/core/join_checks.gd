class_name FlockJoinChecks
extends RefCounted

## Who may join, for one peer [method FlockMultiplayerSession.start_multiplayer]
## set on a [SceneMultiplayer], through Godot's authentication step. The host
## holds every joining peer there until Flock has verified the peer's join token
## and the game's own check ([member FlockMultiplayerSession.approve_joining_player])
## has let it in; anyone else is told why and dropped. A player sends its join
## token and reads the host's refusal. Removed, with the [SceneMultiplayer]'s own
## settings put back, once the peer is no longer the one running on it. The SDK's own.

## How long Godot holds a joining peer in authentication, on the host and on the player.
const HOLD_SECONDS := 10.0
## Flock's check gives up first, so the refusal reaches the player before Godot drops it.
const CHECK_SECONDS := 8.0
## The game's own check gives up this long before the hold ends, for the same reason.
const GAME_CHECK_MARGIN_SECONDS := 1.0
## The server refuses a longer token.
const LONGEST_TOKEN := 512
## A join token's message is far shorter; anything longer is refused unread.
const LONGEST_MESSAGE := 2048

## Why the host refused a player, sent to the player before it is dropped.
const NO_JOIN_TOKEN := "no_join_token"
const JOIN_TOKEN_INVALID := "join_token_invalid"
const ALREADY_CONNECTED := "already_connected"
const FLOCK_UNREACHABLE := "flock_unreachable"
const SESSION_ENDED := "session_ended"
const NOT_HOST := "not_host"
const REFUSED_BY_THE_GAME := "refused_by_the_game"
const GAME_CHECK_FAILED := "game_check_failed"

## Every running check, by its API's instance id, held until its peer leaves the
## API: an auth_callback whose object were freed would let peers in unchecked.
static var _running: Dictionary = {}

var _api: WeakRef
var _peer: WeakRef
var _session: WeakRef
var _as_host: bool = false
## The host's player: peer 1.
var _host_player_id: String = ""
## The player's own join token (a player only).
var _token: String = ""
## Peer id -> the player Flock verified for it: let in, or being asked the game about.
var _players: Dictionary = {}
## Peer ids being decided now: one decision per connection.
var _deciding: Dictionary = {}
var _timeout_before: float = 3.0
var _check_seconds: float = CHECK_SECONDS
var _hold_seconds: float = HOLD_SECONDS
## Peer id -> when the host began holding it (a host only).
var _arrived: Dictionary = {}
var _removed: bool = false
## What the host sent this player before dropping it (a player only).
var _refusal: Dictionary = {}
## True once the host let this player in (a player only).
var _let_in: bool = false
## True once the host dropped this player (a player only).
var _turned_away: bool = false


## True when [param api]'s auth_callback is a check of the SDK's own.
static func is_ours(api: SceneMultiplayer) -> bool:
	return api.auth_callback.is_valid() and api.auth_callback.get_object() is FlockJoinChecks


## Installs the checks for [param peer], about to be set on [param api], for
## [param held]: as the host when [param as_host], else as a player sending [param token].
## Null, installing nothing, when the game has set an auth_callback of its own.
static func install(api: SceneMultiplayer, peer: ENetMultiplayerPeer, held: FlockMultiplayerSession,
		as_host: bool, token: String = "", hold_seconds: float = HOLD_SECONDS,
		check_seconds: float = CHECK_SECONDS) -> FlockJoinChecks:
	if api.auth_callback.is_valid() and not is_ours(api):
		return null
	if is_ours(api):
		(api.auth_callback.get_object() as FlockJoinChecks).remove()
	var checks := FlockJoinChecks.new()
	checks._api = weakref(api)
	checks._peer = weakref(peer)
	checks._session = weakref(held)
	checks._as_host = as_host
	checks._host_player_id = held.host_player_id
	checks._token = token
	checks._check_seconds = check_seconds
	checks._hold_seconds = hold_seconds
	checks._timeout_before = api.auth_timeout
	api.auth_callback = checks._on_auth_data
	api.auth_timeout = hold_seconds
	api.peer_authenticating.connect(checks._on_authenticating)
	if not as_host:
		api.connected_to_server.connect(checks._on_let_in)
		api.peer_authentication_failed.connect(checks._on_turned_away)
	(Engine.get_main_loop() as SceneTree).process_frame.connect(checks._remove_once_the_peer_stops)
	_running[api.get_instance_id()] = checks
	held._started_api = weakref(api)
	held._started_peer = weakref(peer)
	return checks


## The Flock player of [param peer_id] on the peer [param held] started: peer 1
## is the host, this device's own id is its player, and on the host every peer
## it let in. Empty for anything else.
static func player_id_of_peer(held: FlockMultiplayerSession, peer_id: int) -> String:
	for checks: FlockJoinChecks in _running.values():
		if checks._session.get_ref() == held and not checks._removed:
			return checks._player_of(held, peer_id)
	return ""


## The peer id of [param player_id] on the peer [param held] started: 1 for the
## host, this device's own id for its player, and on the host every player it let
## in. 0 for anything else.
static func peer_id_of_player(held: FlockMultiplayerSession, player_id: String) -> int:
	for checks: FlockJoinChecks in _running.values():
		if checks._session.get_ref() == held and not checks._removed:
			return checks._peer_of(held, player_id)
	return 0


## Stops the peer [param held] started: Godot's offline peer goes back on its API,
## the peer closes, and the API's own settings are put back.
static func stop(held: FlockMultiplayerSession) -> void:
	# The peer is remembered on the session: the checks remove themselves once it disconnects, and it stays on the API.
	var api: SceneMultiplayer = held._started_api.get_ref() if held._started_api != null else null
	var peer: MultiplayerPeer = held._started_peer.get_ref() if held._started_peer != null else null
	held._started_api = null
	held._started_peer = null
	var started := [[api, peer]]
	for checks: FlockJoinChecks in _running.values():
		if checks._session.get_ref() == held:
			started.append([checks._api.get_ref(), checks._peer.get_ref()])  # a start on another MultiplayerAPI too
			checks.remove()
	for pair in started:
		var on: SceneMultiplayer = pair[0]
		var running: MultiplayerPeer = pair[1]
		if on != null and running != null and on.multiplayer_peer == running:
			on.multiplayer_peer = OfflineMultiplayerPeer.new()
		if running != null:
			running.close()


## On the host of [param held], disconnects every peer Flock let in as
## [param player_id] (a player the host kicked).
static func disconnect_player(held: FlockMultiplayerSession, player_id: String) -> void:
	for checks: FlockJoinChecks in _running.values():
		if checks._session.get_ref() != held or checks._removed or not checks._as_host:
			continue
		var peer: MultiplayerPeer = checks._peer.get_ref()
		if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
			continue
		for peer_id in checks._players.keys():
			if str(checks._players[peer_id]) == player_id:
				peer.disconnect_peer(int(peer_id))


## Takes the checks off the API, putting back what the game had, unless the game
## set an auth_callback of its own since.
func remove() -> void:
	if _removed:
		return
	_removed = true
	var api: SceneMultiplayer = _api.get_ref()
	for id in _running.keys():
		if _running[id] == self:
			_running.erase(id)
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.process_frame.is_connected(_remove_once_the_peer_stops):
		tree.process_frame.disconnect(_remove_once_the_peer_stops)
	if api == null:
		return
	for pair in [[api.peer_authenticating, _on_authenticating], [api.connected_to_server, _on_let_in],
			[api.peer_authentication_failed, _on_turned_away]]:
		if (pair[0] as Signal).is_connected(pair[1]):
			(pair[0] as Signal).disconnect(pair[1])
	if api.auth_callback == Callable(self, "_on_auth_data"):
		api.auth_callback = Callable()
		api.auth_timeout = _timeout_before


func _remove_once_the_peer_stops() -> void:
	var api: SceneMultiplayer = _api.get_ref()
	var peer: MultiplayerPeer = _peer.get_ref()
	if api == null or peer == null or api.multiplayer_peer != peer \
			or peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
		remove()


func _player_of(held: FlockMultiplayerSession, peer_id: int) -> String:
	var api: SceneMultiplayer = _api.get_ref()
	if api == null or api.multiplayer_peer != _peer.get_ref():
		return ""
	if peer_id == api.get_unique_id():
		return held._player_id
	if peer_id == 1:
		return _host_player_id
	if api.get_peers().has(peer_id):
		return str(_players.get(peer_id, ""))
	return ""


func _peer_of(held: FlockMultiplayerSession, player_id: String) -> int:
	var api: SceneMultiplayer = _api.get_ref()
	if api == null or api.multiplayer_peer != _peer.get_ref() or player_id.is_empty():
		return 0
	if player_id == held._player_id:
		return api.get_unique_id()
	if player_id == _host_player_id:
		return 1
	for peer_id in api.get_peers():
		if str(_players.get(peer_id, "")) == player_id:
			return peer_id
	return 0


## [param seconds] as a person writes them: 10, 1.5.
static func _seconds(seconds: float) -> String:
	return ("%.1f" % seconds).trim_suffix(".0")


## What another side sent in the authentication step, or null when it is not
## JSON (read quietly: a stranger's bytes are no engine error).
static func _read_json(data: PackedByteArray) -> Variant:
	var json := JSON.new()
	return json.data if json.parse(data.get_string_from_utf8()) == OK else null


# ── A player ─────────────────────────────────────────────────────────────────

func _on_authenticating(peer_id: int) -> void:
	if _as_host:
		_arrived[peer_id] = Time.get_ticks_msec()
		return
	var api: SceneMultiplayer = _api.get_ref()
	if peer_id != 1 or api == null:
		return
	# Not completed here: once a side completes, the other can send it nothing more,
	# and the host's refusal must still reach this player.
	api.send_auth(1, JSON.stringify({"join_token": _token}).to_utf8_buffer())


func _on_let_in() -> void:
	_let_in = true


func _on_turned_away(peer_id: int) -> void:
	if peer_id == 1:
		_turned_away = true


func _on_auth_data(peer_id: int, data: PackedByteArray) -> void:
	if not _as_host:
		var said: Variant = _read_json(data)
		var api: SceneMultiplayer = _api.get_ref()
		if peer_id != 1 or not said is Dictionary or api == null:
			return
		if said.get("refused") is String:
			_refusal = said
		elif said.get("let_in") == true:
			api.complete_auth(1)
		return
	_decide(peer_id, data)


## The [FlockError] a refused player's start completes with, from what the host
## sent; [param held_seconds] is how long Godot held it when the host sent nothing.
func refusal_error(held_seconds: float) -> FlockError:
	var error := FlockError.make(FlockError.JOIN_REFUSED, "")
	var reason := str(_refusal.get("refused", ""))
	var said := str(_refusal.get("message", "")).strip_edges()
	match reason:
		"":
			error.message = "The host did not let this player in within %s seconds." % _seconds(held_seconds)
			error.fix = "Make sure the host runs Flock SDK 1.8.0 or later, then call start_multiplayer() again."
		JOIN_TOKEN_INVALID:
			error.message = "The host refused this player: Flock found its join token not valid (expired, or its seat is gone)."
			error.fix = "Call start_multiplayer() again, which asks for a new token; a player who lost the seat joins the session again first."
		ALREADY_CONNECTED:
			error.message = "The host refused this player: the same player is already connected to it."
			error.fix = ("Close the other connection (another copy of the game signed in as this player), or, when this player's "
				+ "earlier connection was lost, wait up to 30 seconds for the host to notice; then call start_multiplayer() again.")
		FLOCK_UNREACHABLE:
			error.message = "The host refused this player: it could not get Flock's answer about the join token in time."
			error.fix = "Call start_multiplayer() again in a moment."
		SESSION_ENDED:
			error.message = "The host refused this player: the session has ended."
			error.fix = "Host or join another session, then call start_multiplayer() on it."
		NOT_HOST:
			error.message = "The host refused this player: the device it reached no longer hosts the session."
			error.fix = "Call start_multiplayer() again once the new host publishes, which connects to it."
		REFUSED_BY_THE_GAME:
			error.message = ("The host's game refused this player: \"%s\"." % said) if not said.is_empty() \
				else "The host's game refused this player."
			error.fix = "The host's game decides who it lets in; act on its reason, then call start_multiplayer() again." if not said.is_empty() 				else "The host's game decides who it lets in; ask the host why, then call start_multiplayer() again."
		GAME_CHECK_FAILED:
			error.message = "The host refused this player: its game's check of joining players gave no answer (true, false or a reason) in time."
			error.fix = ("The host's game fixes its approve_joining_player, which answers within %s seconds of a player connecting: "
				+ "true to let the player in, or false or a reason to refuse.") % _seconds(HOLD_SECONDS - GAME_CHECK_MARGIN_SECONDS)
		NO_JOIN_TOKEN:
			error.message = "The host refused this player: it sent no join token."
			error.fix = "Connect with start_multiplayer(), which sends one."
		_:
			error.message = "The host refused this player (%s)." % reason
			error.fix = "Call start_multiplayer() again."
	return error


# ── The host ─────────────────────────────────────────────────────────────────

func _decide(peer_id: int, data: PackedByteArray) -> void:
	var _keep_alive := self  # a coroutine does not keep its object alive across an await
	if _deciding.has(peer_id) or _players.has(peer_id):
		return
	var authenticating := (_api.get_ref() as SceneMultiplayer).get_authenticating_peers()
	for other: int in _deciding.keys() + _arrived.keys():
		if not authenticating.has(other):
			_deciding.erase(other)  # refused, and gone
			_arrived.erase(other)
	_deciding[peer_id] = true
	if data.size() > LONGEST_MESSAGE:
		_refuse(peer_id, NO_JOIN_TOKEN)
		return
	var said: Variant = _read_json(data)
	var token: Variant = said.get("join_token") if said is Dictionary else null
	if not token is String or (token as String).is_empty():
		_refuse(peer_id, NO_JOIN_TOKEN)
		return
	if (token as String).length() > LONGEST_TOKEN:
		_refuse(peer_id, JOIN_TOKEN_INVALID)
		return
	var held: FlockMultiplayerSession = _session.get_ref()
	if held == null or held.has_ended():
		_refuse(peer_id, SESSION_ENDED)
		return
	var verifying: FlockRequest = held._call("verify_join_token", [token])
	var tree := Engine.get_main_loop() as SceneTree
	var until := Time.get_ticks_msec() + int(_check_seconds * 1000.0)
	while not verifying.is_done() and Time.get_ticks_msec() < until:
		await tree.process_frame
	if not verifying.is_done():
		verifying.cancel()  # nothing more is sent for a check given up on
		if not _still_waiting(peer_id):
			return
		if held.has_ended():
			_refuse(peer_id, SESSION_ENDED)
			return
		push_warning("[Flock] Refused a joining player: Flock did not answer the check of their join token within %s seconds." % _check_seconds)
		_refuse(peer_id, FLOCK_UNREACHABLE)
		return
	if not _still_waiting(peer_id):
		return
	if held.has_ended():
		_refuse(peer_id, SESSION_ENDED)
		return
	var verdict: FlockResult = verifying.result
	if not verdict.ok:
		var reason := _reason_for(held, verdict)
		if reason == FLOCK_UNREACHABLE:
			push_warning("[Flock] Refused a joining player: Flock could not check their join token (%s)." % verdict.error.message)
		_refuse(peer_id, reason)
		return
	var named: Variant = (verdict.value as Dictionary).get("player_id") if verdict.value is Dictionary else null
	var player_id: String = named if named is String else ""
	if player_id.is_empty():
		push_warning("[Flock] Refused a joining player: Flock's answer about their join token names no player.")
		_refuse(peer_id, FLOCK_UNREACHABLE)
		return
	if player_id == _host_player_id or _connected_elsewhere(peer_id, player_id):
		_refuse(peer_id, ALREADY_CONNECTED)
		return
	# Claimed before the game is asked: another connection of the player is refused while the game decides.
	_players[peer_id] = player_id
	var check: Callable = held.approve_joining_player
	if not check.is_null():
		# A check whose object was freed answers nothing, which refuses: it never lets everyone in.
		var asked := {}
		if check.is_valid():
			_ask_the_game(check, peer_id, player_id, asked)
		else:
			asked["answer"] = null
		var answer_by: int = _arrived.get(peer_id, Time.get_ticks_msec()) + int((_hold_seconds - GAME_CHECK_MARGIN_SECONDS) * 1000.0)
		while not asked.has("answer") and Time.get_ticks_msec() < answer_by:
			await (Engine.get_main_loop() as SceneTree).process_frame
		if not _still_waiting(peer_id):
			return
		if held.has_ended():
			_refuse(peer_id, SESSION_ENDED)
			return
		if not asked.has("answer"):
			push_warning("[Flock] Refused a joining player: approve_joining_player did not answer within %s seconds of the player connecting." % _seconds(_hold_seconds - GAME_CHECK_MARGIN_SECONDS))
			_refuse(peer_id, GAME_CHECK_FAILED)
			return
		var answer: Variant = asked["answer"]
		if answer is String:
			_refuse(peer_id, REFUSED_BY_THE_GAME, answer)
			return
		if not answer is bool:
			push_warning("[Flock] Refused a joining player: approve_joining_player answered %s; it returns true to let a player in, or false or a reason to refuse." % (
				"nothing, its object freed" if not check.is_valid() else type_string(typeof(answer))))
			_refuse(peer_id, GAME_CHECK_FAILED)
			return
		if not answer:
			_refuse(peer_id, REFUSED_BY_THE_GAME)
			return
	_deciding.erase(peer_id)
	_arrived.erase(peer_id)
	var api: SceneMultiplayer = _api.get_ref()
	api.send_auth(peer_id, JSON.stringify({"let_in": true}).to_utf8_buffer())
	api.complete_auth(peer_id)


## Asks the game's check, putting its answer in [param asked] whenever it comes.
static func _ask_the_game(check: Callable, peer_id: int, player_id: String, asked: Dictionary) -> void:
	asked["answer"] = await check.call(peer_id, player_id)


## True while the host still holds [param peer_id] in authentication and these
## checks still run; otherwise the peer is forgotten.
func _still_waiting(peer_id: int) -> bool:
	var api: SceneMultiplayer = _api.get_ref()
	if not _removed and api != null and api.get_authenticating_peers().has(peer_id):
		return true
	_deciding.erase(peer_id)
	return false


## Flock's verdict, or the session's state; any other failure lets nobody in unchecked.
static func _reason_for(held: FlockMultiplayerSession, verdict: FlockResult) -> String:
	var code := verdict.error_code()
	if held.has_ended() or code == FlockError.MULTIPLAYER_SESSION_NOT_FOUND:
		return SESSION_ENDED
	if code == FlockError.MULTIPLAYER_INVALID_JOIN_TOKEN:
		return JOIN_TOKEN_INVALID
	if code == FlockError.MULTIPLAYER_NOT_HOST:
		return NOT_HOST
	return FLOCK_UNREACHABLE


## One connection a player: another connection of [param player_id] still here,
## waiting or let in, keeps its place. Connections that left are forgotten.
func _connected_elsewhere(peer_id: int, player_id: String) -> bool:
	var api: SceneMultiplayer = _api.get_ref()
	var here: Array = Array(api.get_peers()) + Array(api.get_authenticating_peers())
	for other: int in _players.keys():
		if not here.has(other):
			_players.erase(other)
		elif _players[other] == player_id:
			return true
	return false


## Tells [param peer_id] why, then drops it once ENet has delivered the reason (a
## plain disconnect throws away what is still unacknowledged, so a lost packet
## would lose the reason). Still being decided until it is gone: nothing it sends
## meanwhile starts another check.
func _refuse(peer_id: int, reason: String, said: String = "") -> void:
	var api: SceneMultiplayer = _api.get_ref()
	api.send_auth(peer_id, JSON.stringify({"refused": reason, "message": said}).to_utf8_buffer())
	(_peer.get_ref() as ENetMultiplayerPeer).get_peer(peer_id).peer_disconnect_later()
