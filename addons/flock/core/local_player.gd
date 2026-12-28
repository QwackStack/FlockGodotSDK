class_name FlockLocalPlayer
extends RefCounted

## One of several players signed in at the same time on this machine — for couch
## and booth games where players take turns or play side by side. Made with
## [method FlockClient.add_local_player].
##
## [codeblock]
## var sara := Flock.add_local_player()
## await sara.auth.sign_in_with_device("typed-name:sara").completed
## var row: FlockPlayerData = (await sara.player.get_my_data_by_template(id).completed).value
## await sara.player.update_player_data_field(row.id, "Score", 1200).completed
## await Flock.remove_local_player(sara).completed
## [/codeblock]
##
## [b]Each local player has a sign-in of its own.[/b] The surfaces below are the
## same ones [code]Flock[/code] offers, built over this player's own sign-in and
## connection, so one player signing in never changes who another player's calls
## act for. The player signed in through [code]Flock.auth[/code] is a separate
## player again, and is not affected either.
##
## [b]Kept in memory only.[/b] A local player's sign-in is not saved, so it ends
## with the game; sign them in again on the next launch.
##
## [b]Their sign-ins and sign-outs are raised on [member events], not on
## [code]Flock.events[/code].[/b] Analytics belongs to the player signed in
## through [code]Flock.auth[/code] alone.

## Signing in, registering, linking and signing out, for this player only.
var auth: FlockAuthProvider

## This player's saved data: reading it and writing it.
var player: FlockPlayerProvider

## Where this player stands on a board.
var leaderboard: FlockLeaderboardProvider

## This player's own sign-in and sign-out events.
var events: FlockEvents

var _http: FlockHttpClient
var _session: FlockSession
var _removed := false

const _REMOVED_REASON := "This local player was removed with Flock.remove_local_player()."
const _ENDED_BY_INITIALIZE_REASON := "Flock was initialized again, which ended this local player."
const _ENDED_FIX := "Add a new one with Flock.add_local_player() and sign them in again."
const _SIGNED_IN_AS_MAIN_PLAYER_REASON := "This local player was ended because the main player signed in as the same player."
const _SIGNED_IN_AS_MAIN_PLAYER_FIX := ("Sign each player in once on a machine: use the main player (Flock.auth) for them, "
	+ "or add a new local player and sign them in as someone else.")
const _NOT_SIGNED_IN_FIX := ("Sign this local player in first, through their own auth: "
	+ "sign_in_with_device(), sign_in_with_email() or a register call. A local player has no saved sign-in to restore.")


## The signed-in player's id, or an empty String before they sign in.
func player_id() -> String:
	return "" if _removed else _session.player_id()


## Whether this local player is signed in.
func is_signed_in() -> bool:
	return not _removed and _session.is_signed_in()


func _init(http: FlockHttpClient, cache: FlockCache, verbose_logging: bool,
		session_signed_in_as: Callable = Callable()) -> void:
	_http = http
	events = FlockEvents.new()
	events.verbose_logging = verbose_logging
	# A local copy, not the member: a closure that reads a member holds this
	# player, and the connection would then keep the player alive for good.
	var hub := events
	_http.offline_changed.connect(func(is_offline: bool) -> void:
		hub._raise(hub.offline_changed, [is_offline]))
	_session = FlockSession.new(_http, events, FlockTokenStore.new())
	_session.not_signed_in_fix = _NOT_SIGNED_IN_FIX
	# The same saved answers on disk, but "is the server reachable" asked of this
	# player's own connection, not the main one.
	cache = FlockCache.new(cache.store(), _http.is_likely_offline, verbose_logging)
	auth = FlockAuthProvider.new(_http, _session, events, cache)
	# Bound to this player's session, not a closure: a closure reading a member
	# would hold this player and keep it alive.
	if session_signed_in_as.is_valid():
		auth._session_signed_in_as = session_signed_in_as.bind(_session)
	player = FlockPlayerProvider.new(_http, _session, events, cache)
	leaderboard = FlockLeaderboardProvider.new(_http, _session, events, cache)


# Ends this player's sign-in in memory and closes their connection: requests on
# the wire finish, requests still waiting for a slot and every later call fail
# with the fix above.
func _release(reason: String, fix: String = _ENDED_FIX) -> void:
	_removed = true
	# Ended by something else than its own sign-out, which has already said so.
	if _session.is_signed_in():
		events._raise(events.signed_out)
	# Clears the in-memory saved sign-in too, so nothing can restore it.
	_session.clear()
	_http.close(reason, fix)
	# The surfaces connect closures to this player's own events, and each closure
	# holds its surface: a loop that would keep the player alive for good. The
	# player has ended, so nothing needs to hear from these events after the one above,
	# which is raised on a later frame.
	_stop_events.call_deferred(events)


static func _stop_events(hub: FlockEvents) -> void:
	for event in hub.get_signal_list():
		for connection in hub.get_signal_connection_list(event["name"]):
			hub.disconnect(event["name"], connection["callable"])
