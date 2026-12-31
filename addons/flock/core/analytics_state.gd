class_name FlockAnalyticsState
extends RefCounted

## Where analytics keeps its state on disk, and the one-time take-over of the
## state an earlier build left behind.
##
## [codeblock]
## _state/analytics/consent                                         the player's decision, for the whole install
## _state/analytics/<game key>/session_number                       the last session number used
## _state/analytics/<game key>/launch_facts                         first launch recorded, and the last game version
## _state/analytics/<game key>/launches/<launch>/spooled_events     events and log entries not yet sent
## _state/analytics/<game key>/launches/<launch>/termination_marker the session a later launch reports
## _state/analytics/<game key>/launches/<launch>/unsent_session_ends ends of earlier sessions not yet sent
## [/codeblock]
##
## [b]The last three are kept per launch[/b], so two copies of one game
## running at once never touch each other's — see [FlockAnalyticsLaunches].
##
## [b]State, not cache[/b], so all of it lives under
## [constant FlockSnapshotStore.STATE_SCOPE] and a version bump cannot delete it.
##
## [b]Kept per game, because a backend refuses another game's records.[/b] A
## project whose API URL or API key changes — a build pointed at another backend,
## a second game in the same project — would otherwise send the first game's
## unsent events, its termination marker and that marker's session to a backend
## that has never seen the player. It answers `analytics.player_not_found`, and
## the records are dropped. The game is [method FlockConfig.game_key_of]: the API
## URL and the API key are the only identifiers that reach the server.
##
## [b]Consent is kept for the install, not per game.[/b] It is the player's
## privacy decision on this device, and a player who opted out must not find
## themselves opted back in because the game's backend changed.

## Reserved leaf under [constant FlockSnapshotStore.STATE_SCOPE].
const LEAF := "analytics"

const SPOOLED_EVENTS_KEY := "spooled_events"
const TERMINATION_MARKER_KEY := "termination_marker"
## Session id -> its end request, until the server takes or refuses it.
const UNSENT_SESSION_ENDS_KEY := "unsent_session_ends"
const SESSION_NUMBER_KEY := "session_number"
## Whether `first_launch` was recorded, and the game version the last launch ran.
const LAUNCH_FACTS_KEY := "launch_facts"
const CONSENT_KEY := "consent"
## The build that last sent `exception_capture_limited`, so it is sent once per build.
const CAPTURE_NOTICE_KEY := "capture_notice"

## What an earlier build kept in [method install_scope] for every game, and what
## now belongs to one game. Consent is not among them: it stays where it was.
## The termination marker's run, clean-end and background records are fields of
## the marker itself, so they travel with it.
const _KEPT_PER_GAME := [SPOOLED_EVENTS_KEY, TERMINATION_MARKER_KEY, SESSION_NUMBER_KEY]


## Where the player's consent is kept: one decision for the whole install,
## whichever game runs.
static func install_scope() -> String:
	return "%s/%s" % [FlockSnapshotStore.STATE_SCOPE, LEAF]


## Where one game's spool, termination marker and session number are kept.
##
## [param game_key] is [method FlockConfig.game_key]'s answer. An empty one is
## written as "_", never as nothing: the store drops an empty path segment, which
## would put the game's state in [method install_scope], where the next start
## takes it over as an earlier build's.
static func game_scope(game_key: String) -> String:
	return "%s/%s" % [install_scope(), game_key if not game_key.is_empty() else "_"]


## Moves the state an earlier build kept for every game into
## [param game_key]'s scope, once. Answers how many entries moved.
##
## [b]Why there is anything to take over.[/b] Up to 0.17.1 one spool, one
## termination marker and one session number served every game a project ever
## ran. Nearly every project only ever had one game, so that state is handed to
## the first game that starts after the update — almost always the game it was
## recorded for — rather than being thrown away.
##
## An entry moves only when the game has none of its own yet: the game's own was
## written by this build, for this game, and wins. Either way the earlier entry is
## gone from the old place afterwards, so a second game can never take it too. An
## entry the disk would not move stays where it was, for the next start to try.
static func take_over_earlier_state(store: FlockSnapshotStore, game_key: String) -> int:
	if store == null:
		return 0
	var earlier := install_scope()
	var own := game_scope(game_key)
	var moved := 0
	for key in _KEPT_PER_GAME:
		if not store.has(earlier, key):
			continue
		if store.has(own, key):
			store.delete(earlier, key)
		elif store.move(earlier, own, key):
			moved += 1
	return moved


## Erases every game's spool, termination marker and unsent session ends on this install, and any an
## earlier build left in [method install_scope].
##
## [b]Every game's, not only the running one's[/b], because this is what a player
## asking for their local data to be erased is asking for: the data is theirs
## whichever backend the game was pointed at when it was recorded. Consent and the
## session numbers are kept — the first is the player's decision rather than data
## collected about them, the second (with the launch facts) a counter.
static func erase_every_game(store: FlockSnapshotStore) -> void:
	if store == null:
		return
	var scopes: Array[String] = [install_scope()]
	for game in store.child_scopes(install_scope()):
		scopes.append(game)
		# Every launch's, ended or running: a running copy keeps what it holds in
		# memory, and writes only that back.
		scopes.append_array(store.child_scopes("%s/%s" % [game, FlockAnalyticsLaunches.LEAF]))
	for scope in scopes:
		store.delete(scope, SPOOLED_EVENTS_KEY)
		store.delete(scope, TERMINATION_MARKER_KEY)
		store.delete(scope, UNSENT_SESSION_ENDS_KEY)
