## Playing together with Flock, on one screen.
##
## Sign in, then host a session and read its code out to a friend, join with a friend's code, or
## find a match in one of the game's queues. Once two players share a session, Godot's own
## multiplayer connects them: directly on one network, through Flock's relay otherwise. "Wave"
## sends an RPC to everyone; each player names the sender by the player Flock verified for that
## connection, never by anything the sender claims.
##
## Needs Flock initialized (a `res://flock_config.tres`, or [method FlockClient.initialize]) and,
## for Find a match, a queue set up in the Flock dashboard. Two copies on one computer need
## different device names, and different ports if both may host.
extends Control

## The UDP port this player listens on when it hosts.
@export var port := 7777

## The session this player is in, or null.
var session: FlockMultiplayerSession
## Every wave this player heard, as "player id: text".
var waves_heard: Array[String] = []
## The last call that failed, saying what is wrong and how to fix it; null while none has.
var last_error: FlockError

var _search: FlockMatchSearch
## The find_match() request while Flock is still making the search, so Leave can cancel it too.
var _searching: FlockRequest
## Host, Join and Find a match run one at a time: a second press while one runs does nothing.
var _busy := false
## Counts the starts, so a start that hosting moving replaced is not taken for a failure.
var _starts := 0
var _starting := false

@onready var _device_name: LineEdit = %DeviceName
@onready var _join_code: LineEdit = %JoinCode
@onready var _queue_name: LineEdit = %QueueName
@onready var _status: Label = %Status
@onready var _log: RichTextLabel = %Log


func _ready() -> void:
	_device_name.text = OS.get_unique_id().left(12) if not OS.get_unique_id().is_empty() else "player-%d" % [randi() % 10000]
	%SignIn.pressed.connect(sign_in)
	%Host.pressed.connect(host)
	%Join.pressed.connect(func() -> void: join(_join_code.text))
	%FindMatch.pressed.connect(func() -> void: find_match(_queue_name.text))
	%Wave.pressed.connect(func() -> void: wave("hello"))
	%Leave.pressed.connect(leave)
	_show("Sign in to play.")


## Signs in with the device name, registering it the first time.
func sign_in() -> bool:
	var device := _device_name.text.strip_edges()
	var result: FlockResult = await Flock.auth.register_with_device(device).completed
	if result.error_code() == FlockError.PLAYER_DEVICE_ALREADY_REGISTERED:
		result = await Flock.auth.sign_in_with_device(device).completed
	if not result.ok:
		return _fail("Could not sign in", result.error)
	_show("Signed in as %s." % [Flock.auth.player_id()])
	return true


## Hosts a session of two; read its join code out to a friend.
func host() -> bool:
	if _busy:
		return false
	_busy = true
	var result: FlockResult = await Flock.multiplayer_service.host_session(2).completed
	var playing := await _play_in(result.value) if result.ok else _fail("Could not host", result.error)
	_busy = false
	return playing


## Takes a seat in a friend's session by its join code.
func join(code: String) -> bool:
	if _busy:
		return false
	_busy = true
	var result: FlockResult = await Flock.multiplayer_service.join_session(code.strip_edges()).completed
	var playing := await _play_in(result.value) if result.ok else _fail("Could not join", result.error)
	_busy = false
	return playing


## Searches the queue until Flock matches this player with others, then plays in the match's session.
## Leave cancels the search.
func find_match(queue: String) -> bool:
	if _busy:
		return false
	_busy = true
	var playing := await _search_and_play(queue)
	_busy = false
	return playing


func _search_and_play(queue: String) -> bool:
	_searching = Flock.multiplayer_service.find_match(queue)
	_show("Searching in %s..." % [queue])
	var result: FlockResult = await _searching.completed
	if not result.ok:
		return _fail("Could not search", result.error)
	_search = result.value
	var reason: String = _search.end_reason() if _search.has_ended() else await _search.ended
	if reason != FlockMatchSearch.END_MATCHED:
		_show("The search ended (%s)." % [reason])
		return false
	if _search.session == null:
		# Matched, but this player's seat was already gone (it left the match's session elsewhere).
		_show("The match was found, but this player no longer holds its seat.")
		return false
	return await _play_in(_search.session)


## Sends [param text] to every player in the game, this one included.
func wave(text: String) -> void:
	if multiplayer.has_multiplayer_peer() and multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
		_hear_wave.rpc(text)


## Cancels a search; ends the session for everyone when hosting; otherwise gives this player's seat up.
func leave() -> void:
	var result: FlockResult
	if _searching != null and not _searching.is_done():
		_searching.cancel()
		return
	if _search != null and not _search.has_ended():
		result = await _search.cancel().completed
	elif session != null and not session.has_ended():
		result = await (session.end() if session.is_host() else session.leave()).completed
	if result != null and not result.ok:
		_fail("Could not leave", result.error)


@rpc("any_peer", "call_local", "reliable")
func _hear_wave(text: String) -> void:
	var sender := session.player_id_of_peer(multiplayer.get_remote_sender_id()) if session != null else ""
	waves_heard.append("%s: %s" % [sender, text])
	_log.add_text("%s waves: %s\n" % [sender, text])  # add_text: a wave's text is never read as markup


## Plays in [param held] from now on; the networking of a session held before stops.
func _play_in(held: FlockMultiplayerSession) -> bool:
	if held == session and not held.has_ended():
		return true  # joining again hands back the session already held, and already playing
	_stop_networking()
	session = held
	held.players_changed.connect(func() -> void: _log.add_text("%d players in the session\n" % [held.players.size()]))
	held.host_changed.connect(func() -> void:
		if held == session:
			_start_again("Hosting moved"))
	held.relay_lost.connect(func(error: FlockError) -> void:
		if held == session:
			_start_again("The relay stopped: " + error.describe()))
	# The host started again (its relay stopped) and published a new way in: a player it dropped reconnects.
	held.connection_changed.connect(func() -> void:
		if held == session and not held.is_host() and not _starting and not held.connection.is_empty() \
				and multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
			_start_again("The host started again"))
	held.ended.connect(func(reason: String) -> void:
		if held == session:
			_stop_networking()
			_show("The session ended (%s)." % [reason]))
	return await _start_playing()


## Starts Godot's networking: listening when hosting, connected to the host otherwise. A start that
## fails gives the seat up, so nobody waits on a player who cannot play.
func _start_playing() -> bool:
	_starts += 1
	var this_start := _starts
	_starting = true
	var result: FlockResult = await session.start_multiplayer(port).completed
	if this_start != _starts:
		return result.ok  # hosting moved meanwhile, and the start after host_changed took over
	_starting = false
	if not result.ok:
		_fail("Could not start playing", result.error)
		if not session.has_ended():
			var left: FlockResult = await session.leave().completed
			if not left.ok:
				_fail("Could not give the seat up either", left.error)
		return false
	_show("Hosting. Your friend joins with the code %s." % [session.join_code] if session.is_host()
		else "Playing; the host is %s." % [session.host_player_id])
	return true


## Hosting moved (the host left or went quiet) or the relay stopped: start again, hosting or
## connected to whoever hosts now.
func _start_again(why: String) -> void:
	_show(why + "; starting again.")
	_stop_networking()
	await _start_playing()


func _stop_networking() -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.multiplayer_peer is OfflineMultiplayerPeer:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()


func _fail(what: String, error: FlockError) -> bool:
	last_error = error
	_show("%s: %s" % [what, error.describe()])
	return false


func _show(text: String) -> void:
	_status.text = text
	_log.add_text(text + "\n")
