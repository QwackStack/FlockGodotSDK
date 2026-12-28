class_name FlockAnalyticsLaunches
extends RefCounted

## Gives each running launch of the game a folder of its own for its analytics
## files, and hands this launch whatever launches that have ended left behind.
##
## [codeblock]
## _state/analytics/<game key>/launches/<UTC time>-<8 hex>/in-use.lock
## _state/analytics/<game key>/launches/<UTC time>-<8 hex>/spooled_events
## _state/analytics/<game key>/launches/<UTC time>-<8 hex>/termination_marker
## _state/analytics/<game key>/launches/<UTC time>-<8 hex>/unsent_session_ends
## [/codeblock]
##
## [b]Why.[/b] Two copies of one game on one machine — two windows side by side,
## the editor's Play beside an exported build — used to share one spool and one
## termination marker. The second copy read the first's live marker as a crash
## and reported it, and the two wrote over each other's spool, so one copy's
## unsent events vanished. Now each copy writes only into its own folder, and a
## folder is taken over only once its launch has ended ([FlockLaunchFolder]).
##
## [b]Taken over once, at start, before anything is recorded:[/b] each ended
## launch's termination marker is read and deleted from its folder at once — it is
## reported from memory, so a launch that dies mid-start never reports it twice —
## and its unsent session ends and events join this launch's. The ended folder is
## deleted once both are safely in this launch's folder; what could not be saved
## stays in it for a later launch.
##
## [b]What stays outside the launch folders:[/b] the consent decision (the
## install's) and the session number (the game's), as [FlockAnalyticsState] says.

## Leaf under the game's scope that holds the launch folders.
const LEAF := "launches"

var _store: FlockSnapshotStore
var _game_key: String
var _own_folder: FlockLaunchFolder
var _own_scope: String = ""
var _system_holds_open_files: bool
var _only_one_copy_runs: bool
var _clock: Callable
var _verbose: bool

## Each ended launch taken over: {"folder": FlockLaunchFolder, "scope": String}.
var _folders_taken_over: Array[Dictionary] = []

## The termination markers found, oldest launch first, not yet handed over.
var _markers: Array[Dictionary] = []

## The unsent session ends found in ended launches, by session id.
var _unsent_session_ends: Dictionary = {}

## The spooled rows found in ended launches, oldest launch first.
var _rows: Array = []

## How many ended launches were taken over at start, for diagnostics.
var _taken_over: int = 0


## Where [param game_key]'s launch folders are kept.
static func launches_scope(game_key: String) -> String:
	return "%s/%s" % [FlockAnalyticsState.game_scope(game_key), LEAF]


## The game scope a launch scope belongs to, or an empty string when
## [param launch_scope] is not one.
static func game_scope_of(launch_scope: String) -> String:
	var marker := "/%s/" % [LEAF]
	var at := launch_scope.rfind(marker)
	return launch_scope.substr(0, at) if at > 0 else ""


## Makes this launch's folder and takes over every launch of [param game_key] that
## has ended. Never answers null; check [method is_holding_its_folder].
##
## [param system_holds_open_files], [param clock] and [param only_one_copy_runs]
## are for tests; a game passes none of them.
static func start(store: FlockSnapshotStore, game_key: String,
		verbose_logging: bool = false,
		system_holds_open_files: bool = FlockLaunchFolder.system_holds_open_files(),
		clock: Callable = Callable(),
		only_one_copy_runs: bool = FlockLaunchFolder.only_one_copy_runs()) -> FlockAnalyticsLaunches:
	var launches := FlockAnalyticsLaunches.new()
	launches._store = store
	launches._game_key = game_key
	launches._system_holds_open_files = system_holds_open_files
	launches._only_one_copy_runs = only_one_copy_runs
	launches._clock = clock
	launches._verbose = verbose_logging
	if store == null:
		return launches
	var parent := store.directory_of(launches_scope(game_key))
	launches._own_folder = FlockLaunchFolder.create(parent, system_holds_open_files, clock)
	if launches._own_folder == null:
		push_warning(("Flock: could not make a folder for this launch's analytics files "
			+ "under %s, so this launch keeps none on disk: events not yet sent when the "
			+ "game quits are lost, a crash is not reported by the next launch, and session "
			+ "numbers start again from 1. Check that the folder exists and is writable, or "
			+ "point FlockConfig.offline_cache_directory at one that is.") % [parent])
		return launches
	launches._own_scope = "%s/%s" % [launches_scope(game_key), launches._own_folder.directory.get_file()]
	launches._take_over_earlier_build()
	launches._take_over_ended_launches()
	return launches


## Whether this launch holds a folder of its own. False only when one could not
## be made; this launch then keeps no analytics files at all.
func is_holding_its_folder() -> bool:
	return _own_folder != null and _own_folder.is_holding()


## The scope this launch's spool and marker are written under, or an empty string
## when it holds no folder.
func own_scope() -> String:
	return _own_scope if is_holding_its_folder() else ""


## How many ended launches were taken over at start.
func ended_launch_count() -> int:
	return _taken_over


## Hands what the ended launches left to this launch: their unsent events into
## [param spool], their termination markers and unsent session ends to [param tracker].
## Then deletes each ended launch, or lets go of it with what could not be saved still
## inside, for a later launch — its events also when spooling is off: off holds
## nothing, and it does not erase what was recorded while it was on either.
##
## Once only: a second call hands nothing over.
func hand_over(spool: FlockEventSpool, tracker: FlockTerminationTracker) -> void:
	var ends_saved := true
	if tracker != null:
		tracker.receive_markers(_markers)
		if not _unsent_session_ends.is_empty():
			ends_saved = tracker.save_unsent_session_ends(_unsent_session_ends)
	_markers = []
	_unsent_session_ends = {}
	var saved := _rows.is_empty()
	if not saved and spool != null and spool.is_enabled():
		saved = spool.add_rows(_rows)
	_rows = []
	for taken in _folders_taken_over:
		var folder: FlockLaunchFolder = taken["folder"]
		if saved and ends_saved:
			folder.delete_everything()
			continue
		if saved:
			_store.delete(taken["scope"], FlockAnalyticsState.SPOOLED_EVENTS_KEY)
		if ends_saved:
			_store.delete(taken["scope"], FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY)
		folder.release()
	_folders_taken_over = []


## Refreshes this launch's lock where it is a heartbeat. Answers true when the
## folder was taken over meanwhile, so this launch moved: [method own_scope] is
## then the new folder's, or empty when no new one could be made — and the caller
## moves the spool and the marker there.
func keep_alive() -> bool:
	if _own_folder == null or _own_folder.keep_alive():
		return false
	var old_directory := _own_folder.directory
	# Anything this launch wrote after the folder was taken — up to one refresh's
	# worth — made it again, without a lock nothing would ever claim. The launch
	# that took it holds its own lock in it while it works; with no lock at all,
	# what is there is this launch's alone, and moves with it.
	if DirAccess.dir_exists_absolute(old_directory) and FlockLaunchFolder.find_lock(old_directory).is_empty():
		FlockLaunchFolder.delete_tree(old_directory)
	var parent := _store.directory_of(launches_scope(_game_key))
	_own_folder = FlockLaunchFolder.create(parent, _system_holds_open_files, _clock)
	if _own_folder == null:
		_own_scope = ""
		push_warning(("Flock: another copy of this game took over this launch's analytics "
			+ "folder after it stopped responding for %d seconds, and no new folder could be "
			+ "made under %s, so this launch keeps no analytics on disk from now on. Check "
			+ "that the folder is writable.") % [FlockLaunchFolder.SILENT_FOR_SECONDS, parent])
		return true
	_own_scope = "%s/%s" % [launches_scope(_game_key), _own_folder.directory.get_file()]
	push_warning(("Flock: another copy of this game took over this launch's analytics "
		+ "folder after it stopped responding for %d seconds (a debugger pause, or the "
		+ "system suspending the game); its files are now kept in %s. Events it was "
		+ "still waiting to send may be sent twice, once by each copy.")
		% [FlockLaunchFolder.SILENT_FOR_SECONDS, _own_folder.directory])
	return true


## Lets go of this launch's folder and any ended launch not yet handed over, for
## a later launch to take over. Called on quit and before a re-initialize.
func release() -> void:
	for taken in _folders_taken_over:
		(taken["folder"] as FlockLaunchFolder).release()
	_folders_taken_over = []
	if _own_folder != null:
		_own_folder.release()


## Whether the lock is refreshed on a timer here — false where the system holds
## an open lock for as long as the launch runs.
func needs_keep_alive() -> bool:
	return is_holding_its_folder() and not _system_holds_open_files and not _only_one_copy_runs


# ── Internals ────────────────────────────────────────────────────────────────

## Up to 0.18.0 a game's spool and marker sat straight in its scope. A rename is
## all or nothing, so of two launches starting at once only one moves each file.
## A copy of such a build still running at that moment is the one case not told
## apart, as it holds no lock.
func _take_over_earlier_build() -> void:
	var earlier := FlockAnalyticsState.game_scope(_game_key)
	for key in [FlockAnalyticsState.SPOOLED_EVENTS_KEY, FlockAnalyticsState.TERMINATION_MARKER_KEY]:
		if _store.has(earlier, key):
			_store.move(earlier, _own_scope, key)
	# The marker moved into this launch's own folder; read it out as an ended
	# launch's would be. The spool is now simply this launch's spool.
	_collect_marker(_own_scope)


func _take_over_ended_launches() -> void:
	var parent := _store.directory_of(launches_scope(_game_key))
	for folder_path in FlockLaunchFolder.list(parent):
		if folder_path == _own_folder.directory:
			continue
		var folder := FlockLaunchFolder.claim_ended(folder_path, _system_holds_open_files, _clock,
			_only_one_copy_runs)
		if folder == null:
			continue
		# The folder's own name, which a claim of a folder with no lock changes.
		var scope := "%s/%s" % [launches_scope(_game_key), folder.directory.get_file()]
		_collect_unsent_session_ends(scope)
		_collect_marker(scope)
		var hit := _store.read(scope, FlockAnalyticsState.SPOOLED_EVENTS_KEY)
		if hit.found:
			_rows.append_array(FlockEventSpool.rows_from_saved(hit.data))
		_folders_taken_over.append({"folder": folder, "scope": scope})
		_taken_over += 1
	if _verbose and not _folders_taken_over.is_empty():
		print("[Flock] analytics: took over %d ended launch(es)." % [_folders_taken_over.size()])


## Reads the marker at [param scope] and deletes it at once: from here on it lives
## only in memory, on its way to being reported.
func _collect_marker(scope: String) -> void:
	var key := FlockAnalyticsState.TERMINATION_MARKER_KEY
	if not _store.has(scope, key):
		return
	var hit := _store.read(scope, key)
	_store.delete(scope, key)
	if hit.found and typeof(hit.data) == TYPE_DICTIONARY:
		_markers.append(hit.data)


## Reads the unsent session ends at [param scope]; [method hand_over] deletes them there.
func _collect_unsent_session_ends(scope: String) -> void:
	var key := FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY
	var hit := _store.read(scope, key)
	if hit.found and typeof(hit.data) == TYPE_DICTIONARY:
		for session_id in hit.data:
			if typeof(hit.data[session_id]) == TYPE_DICTIONARY:
				_unsent_session_ends[session_id] = FlockProviderBase._normalize(hit.data[session_id])
