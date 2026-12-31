extends Node

## The `Flock` autoload — the SDK's entry point.
##
## Registered by the editor plugin, so enabling Flock in Project Settings >
## Plugins is all a project has to do to reach it:
##
## [codeblock]
## func _ready() -> void:
##     if not Flock.is_initialized():
##         var config := FlockConfig.new()
##         config.api_url = "https://api.example.com"
##         config.api_key = "..."
##         Flock.initialize(config)
## [/codeblock]
##
## [b]Auto-initialization.[/b] On entering the tree, the autoload looks for a
## config resource at [constant CONFIG_PATH]. If one exists and its
## [member FlockConfig.auto_initialize] is true, it is applied automatically —
## the "hands-off startup" path. Set `auto_initialize = false` on the resource,
## or omit the resource entirely, to call [method initialize] yourself instead.
##
## [b]Offline-safe by construction.[/b] Neither loading a config nor calling
## [method initialize] touches the network — both are local validation and
## wiring. A launch with no connectivity still produces a usable client.
##
## [b]`initialize` is synchronous, unlike every provider call.[/b] Provider
## methods return a [FlockRequest], because they cross the
## network. This method never does, so it returns a plain [FlockResult] with
## nothing to await.

## Path a project's own config resource is expected at. Not part of the addon —
## a project creates this itself, the way any other `.tres` is authored.
const CONFIG_PATH := "res://flock_config.tres"

## The SDK's event hub. See [FlockEvents].
##
## [b]Built here, at declaration, rather than in [method initialize].[/b] A game
## connects in its own `_ready()`, which runs after this autoload's — so a hub
## created by initialization would be null for any project that initializes by
## hand, at exactly the moment scripts are trying to subscribe. It exists before
## the SDK is configured, and it never stops existing.
var events: FlockEvents = FlockEvents.new()

## Sign-in, registration and how long a sign-in lasts. See [FlockAuthProvider].
##
## Null until [method initialize] succeeds, like every provider — a provider
## needs a configured transport, and there is nothing useful it could do without
## one. The events hub is the exception, because a game subscribes before the SDK
## is up.
var auth: FlockAuthProvider

## The game and its versions. See [FlockGameProvider].
##
## Needs no signed-in player: these routes are identified by the API key, so a
## loading screen can read them before anyone signs in.
var game: FlockGameProvider

## Remote config, patches and per-player features. See [FlockGameConfigProvider].
##
## Needs no signed-in player either, for the same reason — which is what lets a
## game read its tuning values while the loading screen is still up.
##
## [b]Named [code]game_config[/code] rather than [code]config[/code] on purpose.[/b]
## [FlockConfig] is the local settings resource a project authors, and a
## [code]Flock.config[/code] that answered with something else entirely would
## invite exactly the wrong guess — not least from this provider's own error
## text, which tells you to set [member FlockConfig.game_version_id]. The wire
## calls this surface `game_config` too.
var game_config: FlockGameConfigProvider

## Player data and the templates behind it, writing it, granting currency,
## unlocking achievements, the offline write queue, and the ban lookup. See
## [FlockPlayerProvider].
##
## Templates need no signed-in player; the reads that answer for "me" and every
## write do, and say so rather than guessing at a player.
var player: FlockPlayerProvider

## Shops, what they sell, buying it and what a player owns. See
## [FlockShopProvider].
##
## Reading the catalogue needs no signed-in player; buying, consuming and
## reading an inventory do when no player is named.
var shop: FlockShopProvider

## Taking real money, so [member shop] sells real-money items too. See [FlockStoreProvider].
##
## Off until the game calls [method FlockStoreProvider.start], and again after another
## [method initialize].
var store: FlockStoreProvider

## Boards, standings and where the player stands. See [FlockLeaderboardProvider].
##
## Reading a board's configuration or its standings needs no signed-in player;
## the two reads that answer for "me" do. Nothing here writes a score — a score
## changes by writing the player-data field the board watches, through
## [member player].
var leaderboard: FlockLeaderboardProvider

## The game's asset library and its bytes. See [FlockAssetProvider].
##
## Needs no signed-in player — the API key identifies the game, so a title
## screen can fetch its own artwork before anyone has signed in.
var assets: FlockAssetProvider

## Sessions, events, transactions and crash reports. See [FlockAnalyticsProvider].
##
## Recording is local and always safe to call — events are kept on disk and
## sent on their own schedule, so a hot path never waits on the network and
## nothing is lost while the server is unreachable. Collection can be gated on
## the player's consent; see [member FlockConfig.analytics_require_explicit_consent].
var analytics: FlockAnalyticsProvider

## The signed-in player's notification inbox. See [FlockNotificationProvider].
##
## Every call needs a signed-in player — an inbox belongs to one. Nothing polls:
## the routes are metered, so the game decides when to refresh, and
## [signal FlockEvents.unread_count_changed] and
## [signal FlockEvents.notification_received] ride the reads it makes.
var notifications: FlockNotificationProvider

## Parties, sessions, matchmaking and connecting players directly. See [FlockMultiplayerProvider].
##
## [b]Named [code]multiplayer_service[/code] because [code]multiplayer[/code] is
## taken:[/b] this autoload is a [Node], and every node already has the engine's
## own [member Node.multiplayer].
var multiplayer_service: FlockMultiplayerProvider

var _http: FlockHttpClient
## The background updates of the party, session and search; rebuilt on every
## [method initialize], because it belongs to the session it is built over.
var _live_updates: FlockLiveUpdates
var _cache: FlockCache
var _asset_cache: FlockAssetCache
var _asset_downloader: FlockAssetDownloader
var _lifecycle_pump: FlockLifecyclePump

## This launch's folder for its analytics files, and the ended launches it took
## over ([FlockAnalyticsLaunches]). Null when the offline cache is off.
var _analytics_launches: FlockAnalyticsLaunches

## Refreshes the launch's lock where it is a heartbeat rather than held by the
## system. A timer of its own, not the lifecycle pump: the pump stops while the
## window is unfocused, which is exactly when a second copy beside this one is
## in focus and would otherwise read this one as ended.
var _launch_keep_alive: Timer
var _analytics_spool: FlockEventSpool
var _analytics_tracker: FlockTerminationTracker
var _session: FlockSession
var _token_store: FlockTokenStore
var _local_players: Array[FlockLocalPlayer] = []
## Players removed whose sign-out has not answered yet: still to be ended.
var _local_players_being_removed: Array[FlockLocalPlayer] = []
## Connections of removed local players, each with a weak hold on that player's
## session. Every surface of the player holds the session, so once it is gone
## nothing can call through the connection, and it is freed when idle.
var _released_connections: Array[Dictionary] = []
## The config the last successful [method initialize] used; local players' connections are set up from it.
var _config: FlockConfig

## True once a game supplied its own store, which then survives re-initialization
## because the SDK has no business replacing something it did not choose.
var _token_store_injected: bool = false
var _initialized: bool = false


func _ready() -> void:
	var config := _load_config()
	if config != null and config.auto_initialize:
		initialize(config)


## Applies [param config], creating the internal transport on first call and
## reconfiguring it on any later call. Safe to call repeatedly — a project
## switching environments at runtime re-initializes cleanly.
##
## Clears any bearer the transport was holding: initializing establishes a
## fresh, signed-out state rather than carrying a session across a possible
## environment change.
func initialize(config: FlockConfig) -> FlockResult:
	if config == null:
		return _fail_initialization(FlockError.INVALID_ARGUMENT, "config was null")

	var problem := config.validation_error()
	if not problem.is_empty():
		return _fail_initialization(FlockError.NOT_INITIALIZED, problem)

	if _http == null:
		_http = FlockHttpClient.new()
		_http.name = "FlockHttpClient"
		add_child(_http)
		# Connected once, at construction rather than per initialize(), so
		# re-initializing cannot stack duplicate republishers on one transport.
		_http.offline_changed.connect(_on_transport_offline_changed)

	# A search still running would seat a player nobody follows: cancel it while the old bearer is set.
	if multiplayer_service != null:
		multiplayer_service._cancel_search_and_wait_briefly()
	_http.apply_config(config)
	_http.clear_bearer()
	# Each local player's connection was set up from the previous config.
	for local in _local_players + _local_players_being_removed:
		_release_local_player(local, FlockLocalPlayer._ENDED_BY_INITIALIZE_REASON)
	_local_players.clear()
	_local_players_being_removed.clear()
	_free_unused_connections()
	# Whose analytics the provider being replaced was for: the config resource itself
	# may be the same one, edited since.
	var previous_game_key := _config.game_key() if _config != null else ""
	# A copy: the game may edit its config resource afterwards, and local players
	# must connect with the settings in force.
	_config = config.duplicate()

	events.verbose_logging = config.verbose_logging

	# Rebuilt per initialize(), not reused: the cache directory and the enabled
	# flag both come from config, so an environment switch must not keep serving
	# the previous environment's snapshots.
	var snapshots: FlockSnapshotStore = null
	# Worked out once, here: the take-over, the spool and the crash marker must all
	# name the same game, even if the game edits its config resource afterwards.
	var game_key := config.game_key()
	if config.offline_cache_enabled:
		snapshots = FlockSnapshotStore.new(
			config.resolved_offline_cache_directory(), config.verbose_logging)
		# Order matters and is the whole fix: rescue state out of the
		# version-scoped tree BEFORE pruning it. A queue left where 0.9.0 put it
		# would already be deleted by the time its provider went looking, which
		# is exactly how a version bump used to lose a player's unsent writes.
		snapshots.migrate_legacy_state([FlockCommandProvider._STATE_LEAF])
		if not config.game_version_id.is_empty():
			snapshots.prune_other_versions(config.game_version_id)
		# Analytics state is kept per game. Files an earlier build kept for every
		# game at once are taken over by the first game to start — once, and never
		# over its own.
		FlockAnalyticsState.take_over_earlier_state(snapshots, game_key)
		# Temporary files a crash left mid-write, anywhere in the store. Only old
		# ones: a young one may be another copy of the game writing right now.
		snapshots.delete_left_over_files()
	_cache = FlockCache.new(snapshots, _http.is_likely_offline, config.verbose_logging)

	# Rebuilt from config on every initialize(), unless a game injected its own.
	# The encrypted store derives its key from the API key, so a config change
	# has to reach it — a store kept from a previous call would keep reading and
	# writing the previous environment's session.
	if not _token_store_injected:
		_token_store = _build_token_store(config)
	# The session being replaced is told its sign-in is over, so a renewal still
	# on its way cannot write the old player's tokens into the transport and the
	# store this new session shares with it. The saved sign-in is left alone —
	# restoring it is how the new session picks that player back up.
	if _session != null:
		_session.forget_tokens_in_memory(true)
	_session = FlockSession.new(_http, events, _token_store)
	auth = FlockAuthProvider.new(_http, _session, events, _cache)
	game = FlockGameProvider.new(_http, _session, events, _cache)
	game_config = FlockGameConfigProvider.new(_http, _session, events, _cache)
	player = FlockPlayerProvider.new(_http, _session, events, _cache)

	# [b]Built before the shop, because the shop reports purchases through it.[/b]
	# The dependency runs one way only — analytics knows nothing about the shop —
	# so ordering is all that is needed rather than a setter after the fact.
	# A previous initialize() may have left a live analytics session, and
	# replacing the provider would orphan it: the old one holds the session, the
	# new one starts empty, and the crash marker armed by the old session is
	# never disarmed — so the NEXT launch reports a crash that never happened.
	# Measured on the live sweep, which re-initializes to reach a dead port and
	# duly reported one on every subsequent run.
	var replaced_analytics := analytics
	if analytics != null:
		# Ends the session as `restarted`, not as a quit. The launch made below takes
		# over what the old provider still holds; left running, it would send that a
		# second time, or to the previous backend.
		analytics._retire()
	# After the shutdown has written the session's end into the marker: the
	# folder is let go for the launch made below to take over.
	if _analytics_launches != null:
		_stop_writing_into_the_launch_folder()
		_analytics_launches.release()
		_analytics_launches = null

	# Analytics owns four pieces of persisted state (the spool, the consent
	# decision, the crash marker, the unsent session ends) and one Node. The pump is parented here for the
	# same reason the downloader is — it needs _process and _notification, which
	# a RefCounted provider cannot have, and parenting during _init hangs this
	# engine outright.
	#
	# The spool and the marker are this game's (FlockAnalyticsState); consent is
	# the install's.
	if _lifecycle_pump == null:
		_lifecycle_pump = FlockLifecyclePump.new()
		_lifecycle_pump.name = "FlockLifecyclePump"
		add_child(_lifecycle_pump)
	_lifecycle_pump.heartbeat_interval_seconds = config.analytics_heartbeat_interval_seconds
	_lifecycle_pump.flush_interval_seconds = config.analytics_event_buffer_flush_interval_seconds
	# A folder of this launch's own for the spool and the marker, so a second
	# copy of the game running beside this one never touches them; and whatever
	# launches that have ended left behind, handed to this one.
	if snapshots != null:
		_analytics_launches = FlockAnalyticsLaunches.start(snapshots, game_key, config.verbose_logging)
	var launch_scope := _analytics_launches.own_scope() if _analytics_launches != null else ""
	_analytics_spool = FlockEventSpool.new(
		_cache,
		launch_scope,
		config.analytics_max_cached_events if config.analytics_cache_failed_events else 0,
		config.verbose_logging)
	# Off with the session kept on disk: no marker, so no quit
	# or crash report, and a session ended by a quit or a crash stays open on the server.
	_analytics_tracker = FlockTerminationTracker.new(_cache, launch_scope) \
			if config.analytics_persist_session else null
	if _analytics_launches != null:
		_analytics_launches.hand_over(_analytics_spool, _analytics_tracker)
	_start_launch_keep_alive()
	analytics = FlockAnalyticsProvider.new(
		_http, _session, events, _cache, config,
		_analytics_spool,
		FlockConsentStore.new(_cache, config.analytics_require_explicit_consent),
		_analytics_tracker,
		_lifecycle_pump)
	# The same game's new provider takes over the session ends the replaced one could
	# not send, before it sends any of its own: the answer to one on its way is its.
	# And this is still the same launch, so its app_open is not recorded twice.
	if replaced_analytics != null and previous_game_key == game_key:
		analytics._take_lost_session_ends_from(replaced_analytics)
		analytics._launch_events_recorded = replaced_analytics._launch_events_recorded
	# Before anything can arm a marker of its own: a marker found after arming
	# would be this process's, and reporting it would invent a crash.
	analytics._report_lost_session()
	analytics._record_launch_events()
	# Built after the player provider because it writes through to it: the wallet
	# a purchase reports updates a row that provider may be holding an older copy of.
	if store != null:
		store.stop()
	shop = FlockShopProvider.new(_http, _session, events, _cache, player, analytics)
	store = FlockStoreProvider.new(_http, _session, events, shop, _cache, _lifecycle_pump)
	leaderboard = FlockLeaderboardProvider.new(_http, _session, events, _cache)
	notifications = FlockNotificationProvider.new(_http, _session, events, _cache)
	# The old loop listens for the session just replaced: stopped, so no answer to
	# its hold raises anything for the new configuration, then freed.
	# The old provider's party ends first, and stops listening on the loop before
	# it is freed: a game that kept that provider or party is not left pointing at it.
	if multiplayer_service != null:
		multiplayer_service._stop()
	if _live_updates != null:
		_live_updates._stop()
		_live_updates.queue_free()
	_live_updates = FlockLiveUpdates.new(_http, _session, events)
	_live_updates.verbose_logging = config.verbose_logging
	add_child(_live_updates)
	multiplayer_service = FlockMultiplayerProvider.new(_http, _session, events, _cache, _live_updates,
		config.multiplayer_read_again_seconds)
	_wire_auth()

	# Asset bytes get their own store and their own transport, both rebuilt per
	# initialize() for the same reason the snapshot store is: the directory, the
	# budget and the enabled flag all come from config.
	#
	# The downloader is a Node because it owns HTTPRequest children, so it is
	# parented here the way the transport is. Reparented rather than recreated
	# when initialize() runs twice, so an environment switch does not leak the
	# previous one's node.
	_asset_cache = FlockAssetCache.new(
		config.resolved_asset_cache_directory(),
		config.asset_cache_enabled,
		config.asset_cache_max_size_mb,
		config.verbose_logging)
	if _asset_downloader == null:
		_asset_downloader = FlockAssetDownloader.new()
		_asset_downloader.name = "FlockAssetDownloader"
		add_child(_asset_downloader)
	_asset_downloader.timeout_seconds = config.asset_download_timeout_seconds
	_asset_downloader.max_attempts = maxi(1, config.asset_download_max_attempts)
	_asset_downloader.max_concurrent_downloads = maxi(1, config.asset_max_concurrent_downloads)
	_asset_downloader.verbose_logging = config.verbose_logging
	assets = FlockAssetProvider.new(
		_http, _session, events, _cache, _asset_cache, _asset_downloader)


	_initialized = true
	events._raise(events.initialized)
	return FlockResult.success()


## Ends a live analytics session on the way out.
##
## [b]Here rather than only on the pump, because teardown order is not
## guaranteed.[/b] The analytics provider is a [RefCounted] this node holds, and
## this engine drops a signal connection as soon as either end is freed — so the
## pump raising `quitting` from its own `_exit_tree` can be delivered to a
## provider that has already gone, leaving the crash marker armed and making the
## next launch report a crash that never happened. This node owns the reference,
## so calling it from here is the one path that cannot lose the race.
## [method FlockAnalyticsProvider._shutdown] is idempotent, so both firing is fine.
func _exit_tree() -> void:
	# A purchase waiting for its payment page is answered, not left waiting for a node that is gone.
	if store != null:
		store.stop()
	# A search still running would seat a player who has gone.
	if multiplayer_service != null:
		multiplayer_service._cancel_search_and_wait_briefly()
	# A relay thread still running into the engine's teardown would give no address back.
	FlockRelayPlay.stop_all()
	FlockRelayConnection.close_all_and_wait()
	if analytics != null:
		analytics._shut_down_as_the_process_ends()
	# Last, once the session's end is in the marker: a later launch may take the
	# folder over at once rather than waiting for it to fall silent.
	if _analytics_launches != null:
		_analytics_launches.release()


## The spool and the marker of a launch about to be let go stop writing into its
## folder: the launch that takes it over may be deleting it, and a late write — a
## request still in flight finishing, a sign-in the old provider still hears —
## would make it again without a lock, where nothing would ever claim it.
## What the old spool still holds stays in memory.
func _stop_writing_into_the_launch_folder() -> void:
	if _analytics_spool != null:
		_analytics_spool.move_to("")
	if _analytics_tracker != null:
		_analytics_tracker.move_to("")


func _start_launch_keep_alive() -> void:
	var needed := _analytics_launches != null and _analytics_launches.needs_keep_alive()
	if not needed:
		if _launch_keep_alive != null:
			_launch_keep_alive.stop()
		return
	if _launch_keep_alive == null:
		_launch_keep_alive = make_launch_keep_alive_timer()
		_launch_keep_alive.timeout.connect(_keep_launch_alive)
		add_child(_launch_keep_alive)
	# Initialized before this node is in the scene tree (from another autoload's
	# _init, say), a timer cannot start yet; it starts as it enters the tree.
	_launch_keep_alive.autostart = true
	if _launch_keep_alive.is_inside_tree():
		_launch_keep_alive.start()


## Refreshes the launch's lock; when another copy took the folder over meanwhile,
## moves the spool and the marker into the new folder the launch made.
func _keep_launch_alive() -> void:
	if _analytics_launches == null or not _analytics_launches.keep_alive():
		return
	# Moved, or — when no new folder could be made — an empty scope, which keeps
	# both from writing into the folder another launch took.
	var moved_to := _analytics_launches.own_scope()
	if _analytics_spool != null:
		_analytics_spool.move_to(moved_to)
	if _analytics_tracker != null:
		_analytics_tracker.move_to(moved_to)


## The timer that refreshes a launch's lock where it is a heartbeat.
##
## [b]Real time, whatever the game does with its own clock.[/b] It runs while the
## tree is paused, and ignores [member Engine.time_scale]: a game paused with a
## time scale of 0, or in slow motion, is still running, and a lock refreshed on
## game time would fall silent and be taken over by another copy.
static func make_launch_keep_alive_timer() -> Timer:
	var timer := Timer.new()
	timer.name = "FlockLaunchKeepAlive"
	timer.process_mode = Node.PROCESS_MODE_ALWAYS
	timer.ignore_time_scale = true
	timer.wait_time = FlockLaunchFolder.KEEP_ALIVE_EVERY_SECONDS
	return timer


func _notification(what: int) -> void:
	# A close request the game declines (auto_accept_quit off) is no quit.
	if what == NOTIFICATION_WM_CLOSE_REQUEST and analytics != null and get_tree().auto_accept_quit:
		analytics._shutdown()


## True once [method initialize] has succeeded at least once.
func is_initialized() -> bool:
	return _initialized


func sdk_version() -> String:
	return FlockVersion.SDK_VERSION


## Replaces the token store, for a game that keeps the sign-in somewhere of its
## own; null goes back to the store [method initialize] builds. Call [b]before[/b]
## [method initialize]; called after it, the sign-in starts over signed out.
func set_token_store(token_store: FlockTokenStore) -> void:
	_token_store_injected = token_store != null
	_token_store = token_store if token_store != null or _config == null else _build_token_store(_config)
	if _session != null:
		# Ends the old session's sign-in before dropping it, so a renewal still on
		# its way is discarded rather than written into the session replacing it.
		_session.forget_tokens_in_memory(true)
		_session = FlockSession.new(_http, events, _token_store)
		# The new session starts signed out, so the transport must stop carrying the
		# old one's token — every request would otherwise still go out as a player the
		# SDK no longer reports as signed in.
		if _http != null:
			_http.clear_bearer()
		auth = FlockAuthProvider.new(_http, _session, events, _cache)
		# Every other provider holds the session too. Rebuilding only auth left
		# them on the old one, so after a swap a read on any of them refused a
		# player auth had just signed in, as "not signed in".
		for provider in [game, game_config, player, shop, store, leaderboard,
				assets, analytics, notifications, multiplayer_service]:
			if provider != null and "_session" in provider:
				provider._session = _session
		# The background updates belonged to the old session's player: stopped, and
		# pointed at the new session, which starts signed out.
		if _live_updates != null:
			_live_updates._stop()
			_live_updates._session = _session
		# Its payments waited for belonged to the old session's player.
		if store != null:
			store._end_earlier_sign_ins()
		# Its party and session belonged to the old session's player.
		if multiplayer_service != null:
			multiplayer_service._end_what_an_ended_sign_in_held()
		if player != null:
			player._commands._session = _session
		# A rebuilt auth starts with no sign-out steps, and a sign-out that forgot
		# to release the player's push tokens would still look like it worked.
		_wire_auth()


## Adds a player who signs in beside the others on this machine — for couch and
## booth games. Returns the player at once, signed out: sign them in through their
## [member FlockLocalPlayer.auth], then use its [code]player[/code] and
## [code]leaderboard[/code] the way you use [code]Flock[/code]'s.
##
## [codeblock]
## var sara := Flock.add_local_player()
## var signed_in: FlockResult = await sara.auth.sign_in_with_device("typed-name:sara").completed
## [/codeblock]
##
## Each local player has their own sign-in, so they can sign in and play at the
## same time without one changing who another's calls act for. Kept in memory
## only. Before [method initialize] has succeeded it returns null and logs an
## error saying so.
func add_local_player() -> FlockLocalPlayer:
	if not _initialized:
		push_error("[Flock] add_local_player() needs Flock initialized first. "
			+ "Fix: wait for Flock.events.initialized, or check Flock.is_initialized().")
		return null
	_free_unused_connections()
	var connection := FlockHttpClient.new()
	connection.name = "FlockLocalPlayerConnection"
	add_child(connection, true)
	connection.apply_config(_config)
	var local := FlockLocalPlayer.new(connection, _cache, _config.verbose_logging, _session_signed_in_as)
	local.auth._keep_tokens_for_the_same_player = \
		_keep_tokens_for_the_same_player.bind(local._session._api_key_hash_when_built)
	_local_players.append(local)
	return local


## Signs [param local] out and ends them. Completes with the sign-out's result;
## the player is removed either way. Requests already on the wire finish; every
## later call through them fails with [constant FlockError.NOT_SIGNED_IN] and a fix
## (a board's configuration already read is still answered from memory).
## A player already removed, or added before the last [method initialize], is
## refused with [constant FlockError.INVALID_ARGUMENT].
func remove_local_player(local: FlockLocalPlayer) -> FlockRequest:
	if local == null or not _local_players.has(local):
		return FlockRequest._completed_with(FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"That local player is not one of this client's: it was already removed, or Flock was initialized again since it was added."
			).with_fix("Remove each local player once. After Flock.initialize(), add and sign in the players again.")))
	_local_players.erase(local)
	_local_players_being_removed.append(local)
	local.auth._refuse_sign_ins_with = FlockResult.failure(FlockError.make(FlockError.NOT_SIGNED_IN,
		FlockLocalPlayer._REMOVED_REASON).with_fix(FlockLocalPlayer._ENDED_FIX))
	# A request of its own, completed only once the player is released. Handing
	# back the sign-out's request would not do: it reads as done before its signal
	# fires, and a caller that takes the result on is_done() would carry on with
	# the player not yet released.
	var out := FlockRequest.new()
	var finish := func(result: FlockResult) -> void:
		# Unless initialize() ended this player while the sign-out was answering.
		if _local_players_being_removed.has(local):
			_local_players_being_removed.erase(local)
			_release_local_player(local, FlockLocalPlayer._REMOVED_REASON)
		_free_unused_connections()
		out._complete(result)
	var signing_out := local.auth.sign_out()
	if signing_out.is_done() and signing_out.result != null:
		finish.call(signing_out.result)
	else:
		signing_out.completed.connect(finish, CONNECT_ONE_SHOT)
	return out


# The session signed in on this machine as [param player_id] — the main player's or
# another local player's — or null. [param asking] is the session asking, left out.
func _session_signed_in_as(player_id: String, asking: FlockSession) -> FlockSession:
	if _session != null and _session != asking and _session.is_signed_in() and _session.player_id() == player_id:
		return _session
	for local in _local_players:
		if local._session != asking and local._session.is_signed_in() and local._session.player_id() == player_id:
			return local._session
	return null


# For a sign-in nobody keeps: hands its tokens to the session signed in here as the same
# player, or else saves them over that player's saved sign-in.
func _keep_tokens_for_the_same_player(response: Dictionary, api_key_hash: String) -> void:
	var holder := _session_signed_in_as(str(response.get(FlockTokenStore.KEY_PLAYER_ID, "")), null)
	if holder != null:
		holder.take_handed_over_tokens(response)
	elif _session != null:
		_session._save_over_the_same_players_tokens(response, api_key_hash)


func _release_local_player(local: FlockLocalPlayer, reason: String,
		fix: String = FlockLocalPlayer._ENDED_FIX) -> void:
	local._release(reason, fix)
	_released_connections.append({"session": weakref(local._session), "connection": local._http})


# Frees the connection of every removed local player nothing holds any more, once
# it has no request on the wire, so no caller is left awaiting a freed node.
func _free_unused_connections() -> void:
	for entry in _released_connections.duplicate():
		var connection: FlockHttpClient = entry["connection"]
		if not is_instance_valid(connection):
			_released_connections.erase(entry)
		elif entry["session"].get_ref() == null and connection.in_flight_count() == 0:
			connection.queue_free()
			_released_connections.erase(entry)


## Hands auth what it needs from the rest of the client: the steps other
## providers need run while a player is still signed in, and the local players to
## end when the main player signs in as one of them. One place, called wherever
## auth is (re)built, so a swap cannot drop either.
func _wire_auth() -> void:
	if auth != null and notifications != null:
		auth._add_sign_out_step(notifications._release_device_tokens)
	if auth != null and multiplayer_service != null:
		auth._add_sign_out_step(multiplayer_service._cancel_search_before_signing_out)
	if auth != null:
		auth._end_local_players_signed_in_as = _end_local_players_signed_in_as
		auth._keep_tokens_for_the_same_player = \
			_keep_tokens_for_the_same_player.bind(_session._api_key_hash_when_built)


# Ends every local player signed in as [param player_id], because the main player
# has just signed in as them. Not signed out on the server: the server keeps one
# sign-in per player, and that sign-in is now the main player's.
func _end_local_players_signed_in_as(player_id: String) -> void:
	for local in _local_players.duplicate():
		if local._session.is_signed_in() and local._session.player_id() == player_id:
			_local_players.erase(local)
			_release_local_player(local, FlockLocalPlayer._SIGNED_IN_AS_MAIN_PLAYER_REASON,
				FlockLocalPlayer._SIGNED_IN_AS_MAIN_PLAYER_FIX)


## The store [method initialize] builds when the game has not supplied one.
##
## Persistent by default — a player who signed in last launch expects to still be
## signed in, and [method FlockAuthProvider.restore_sign_in] has nothing to
## restore otherwise.
func _build_token_store(config: FlockConfig) -> FlockTokenStore:
	if not config.persist_sign_in:
		return FlockTokenStore.new()
	return FlockEncryptedTokenStore.new(
		config.resolved_sign_in_file_path(), config.api_key)


## Reports a rejected initialization to both the caller and the hub, so the two
## can never disagree about what went wrong.
func _fail_initialization(code: String, message: String) -> FlockResult:
	var result := FlockResult.fail(code, message)
	events._raise(events.initialization_failed, [result.error])
	return result


## Republishes the transport's reachability latch on the hub.
##
## The transport is internal — nothing outside the SDK is meant to hold it — so
## without this a game has no supported way to hear that the server went away.
## Re-raising rather than exposing the transport signal also puts it under the
## hub's deferral rule, which the transport itself does not follow.
func _on_transport_offline_changed(is_offline: bool) -> void:
	events._raise(events.offline_changed, [is_offline])


func _load_config() -> FlockConfig:
	if not ResourceLoader.exists(CONFIG_PATH):
		return null
	return load(CONFIG_PATH) as FlockConfig
