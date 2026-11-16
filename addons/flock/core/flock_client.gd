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
## methods (once written) return a [FlockRequest], because they cross the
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

## Sign-in, registration and session lifetime. See [FlockAuthProvider].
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

## Remote config, patches and per-player features. See [FlockConfigProvider].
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
var game_config: FlockConfigProvider

## Player data, the templates behind it, and the ban lookup. See
## [FlockPlayerProvider].
##
## Templates need no signed-in player; the reads that answer for "me" do, and
## say so rather than guessing at a player.
var player: FlockPlayerProvider

## Shops, what they sell, buying it and what a player owns. See
## [FlockShopProvider].
##
## Reading the catalogue needs no signed-in player; buying, consuming and
## reading an inventory do when no player is named.
var shop: FlockShopProvider

## Writing player data, granting currency and unlocking achievements, with the
## offline queue behind them. See [FlockCommandProvider].
##
## Reading those rows back is [member player]'s job; this one only changes them.
var commands: FlockCommandProvider

## Boards, standings and where the player stands. See [FlockLeaderboardProvider].
##
## Reading a board's configuration or its standings needs no signed-in player;
## the two reads that answer for "me" do. Nothing here writes a score — a score
## changes by writing the player-data field the board watches, through
## [member commands].
var leaderboard: FlockLeaderboardProvider

## The game's asset library and its bytes. See [FlockAssetProvider].
##
## Needs no signed-in player — the API key identifies the game, so a title
## screen can fetch its own artwork before anyone has signed in.
var assets: FlockAssetProvider

## Sessions, events, transactions and crash reports. See [FlockAnalyticsProvider].
##
## Recording is local and always safe to call — events are spooled to disk and
## drained on their own schedule, so a hot path never waits on the network and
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

var _http: FlockHttpClient
var _cache: FlockCache
var _asset_cache: FlockAssetCache
var _asset_downloader: FlockAssetDownloader
var _lifecycle_pump: FlockLifecyclePump
var _session: FlockSession
var _token_store: FlockTokenStore

## True once a game supplied its own store, which then survives re-initialization
## because the SDK has no business replacing something it did not choose.
var _token_store_injected: bool = false
var _initialized: bool = false


func _ready() -> void:
	# Deferred so the scan lands after the main scene's `_ready()` — this
	# autoload's runs first, so scanning inline would find no subscribers at all
	# and report nothing however badly a project had wired itself up.
	events.check_inert_subscribers.call_deferred()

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

	_http.configure(config.api_url, config.api_key, config.game_version_id)
	_http.timeout_seconds = config.request_timeout_seconds
	_http.max_attempts = config.max_attempts
	_http.max_concurrent_requests = config.max_concurrent_requests
	_http.retry_base_delay_seconds = config.retry_base_delay_seconds
	_http.retry_use_jitter = config.retry_use_jitter
	_http.retry_max_delay_seconds = config.retry_max_delay_seconds
	_http.retry_backoff_multiplier = config.retry_backoff_multiplier
	_http.verbose_logging = config.verbose_logging
	_http.offline_latch_seconds = config.offline_latch_seconds
	_http.clear_bearer()

	events.verbose_logging = config.verbose_logging

	# Rebuilt per initialize(), not reused: the cache directory and the enabled
	# flag both come from config, so an environment switch must not keep serving
	# the previous environment's snapshots.
	var snapshots: FlockSnapshotStore = null
	# Worked out once, here: the take-over, the spool and the crash marker must all
	# name the same game, even if the game edits its config resource afterwards.
	var game_key := config.game_key()
	if config.enable_offline_cache:
		snapshots = FlockSnapshotStore.new(
			config.resolved_offline_cache_directory(), config.verbose_logging)
		# Order matters and is the whole fix: rescue state out of the
		# version-scoped tree BEFORE pruning it. A queue left where 0.9.0 put it
		# would already be deleted by the time its provider went looking, which
		# is exactly how a version bump used to lose a player's unsent writes.
		snapshots.migrate_legacy_state([FlockCommandProvider.STATE_LEAF])
		if not config.game_version_id.is_empty():
			snapshots.prune_other_versions(config.game_version_id)
		# Analytics state is kept per game since 0.17.2. An earlier build kept one
		# spool, one termination marker and one session number for every game, and
		# nearly every project only ever had one, so the first game to start takes
		# them over — once, and never over its own.
		FlockAnalyticsState.take_over_earlier_state(snapshots, game_key)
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
	game_config = FlockConfigProvider.new(_http, _session, events, _cache)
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
	if analytics != null:
		analytics.shutdown()

	# Analytics owns three pieces of persisted state (the spool, the consent
	# decision, the crash marker) and one Node. The pump is parented here for the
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
	analytics = FlockAnalyticsProvider.new(
		_http, _session, events, _cache, config,
		FlockEventSpool.new(
			_cache,
			game_key,
			config.analytics_max_cached_events if config.analytics_cache_failed_events else 0,
			config.verbose_logging),
		FlockConsentStore.new(_cache, config.analytics_require_explicit_consent),
		FlockTerminationTracker.new(_cache, game_key),
		_lifecycle_pump)
	# Before anything can arm a marker of its own: a marker found after arming
	# would be this process's, and reporting it would invent a crash.
	analytics.report_lost_session()
	# Both are built after the player provider because both write through to it:
	# a command the server accepts, and the wallet a purchase reports, each
	# update a row that provider may be holding an older copy of.
	shop = FlockShopProvider.new(_http, _session, events, _cache, player, analytics)
	commands = FlockCommandProvider.new(_http, _session, events, _cache, player)
	leaderboard = FlockLeaderboardProvider.new(_http, _session, events, _cache)
	notifications = FlockNotificationProvider.new(_http, _session, events, _cache)
	_wire_sign_out()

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
		config.enable_asset_cache,
		config.asset_cache_max_size_mb,
		config.verbose_logging)
	if _asset_downloader == null:
		_asset_downloader = FlockAssetDownloader.new()
		_asset_downloader.name = "FlockAssetDownloader"
		add_child(_asset_downloader)
	_asset_downloader.timeout_seconds = config.asset_download_timeout_seconds
	# +1 because the two count different things, and the names say so: the config
	# field is a count of RETRIES (its range starts at 0, meaning "try once"),
	# while both transports here count TOTAL attempts. Mapping it straight
	# through would silently make the default 3 attempts where the field
	# promises 3 retries. Note this is the opposite convention from
	# `config.max_attempts`, which is already a total and maps directly.
	_asset_downloader.max_attempts = maxi(1, config.asset_download_retry_count + 1)
	_asset_downloader.max_concurrent_downloads = maxi(1, config.asset_max_concurrent_downloads)
	_asset_downloader.verbose_logging = config.verbose_logging
	assets = FlockAssetProvider.new(
		_http, _session, events, _cache, _asset_cache, _asset_downloader)


	_initialized = true
	events.raise(events.initialized)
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
## [method FlockAnalyticsProvider.shutdown] is idempotent, so both firing is fine.
func _exit_tree() -> void:
	if analytics != null:
		analytics.shutdown()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and analytics != null:
		analytics.shutdown()


## True once [method initialize] has succeeded at least once. Reads served from
## cache (once there is a cache — see F4) work before this; anything touching
## the network does not.
func is_initialized() -> bool:
	return _initialized


func sdk_version() -> String:
	return FlockVersion.SDK_VERSION


func is_beta() -> bool:
	return FlockVersion.IS_BETA_VERSION


## The transport, once initialized, or null before then. Internal — providers
## (once written) reach the network exclusively through this; nothing outside
## the SDK should need it.
func http() -> FlockHttpClient:
	return _http


## The snapshot cache, once initialized, or null before then. Internal — providers
## read through this instead of calling the transport directly whenever a route
## is worth caching.
##
## Always non-null after a successful [method initialize], even when the game
## disabled caching: a disabled [FlockCache] passes every call straight through,
## so a provider never has to branch on whether caching is on.
func cache() -> FlockCache:
	return _cache


## The signed-in session, once initialized. Internal — a game asks
## `Flock.auth.is_signed_in()` rather than reaching in here.
func session() -> FlockSession:
	return _session


## Replaces the token store. Call [b]before[/b] [method initialize]; A2's
## persistent store is installed through here, and tests inject a fake to
## exercise session restore without touching the disk. Called after it, the
## session starts over signed out.
func set_token_store(store: FlockTokenStore) -> void:
	_token_store = store
	_token_store_injected = store != null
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
		for provider in [game, game_config, player, shop, commands, leaderboard,
				assets, analytics, notifications]:
			if provider != null and "_session" in provider:
				provider._session = _session
		# A rebuilt auth starts with no sign-out steps, and a sign-out that forgot
		# to release the player's push tokens would still look like it worked.
		_wire_sign_out()


## Hands auth the steps other providers need run while a player is still signed
## in. One place, called wherever auth is (re)built, so a swap cannot drop a step.
func _wire_sign_out() -> void:
	if auth != null and notifications != null:
		auth._add_sign_out_step(notifications._release_device_tokens)


## The store [method initialize] builds when the game has not supplied one.
##
## Persistent by default — a player who signed in last launch expects to still be
## signed in, and [method FlockAuthProvider.restore_session] has nothing to
## restore otherwise.
func _build_token_store(config: FlockConfig) -> FlockTokenStore:
	if not config.persist_session:
		return FlockTokenStore.new()
	return FlockEncryptedTokenStore.new(
		config.resolved_session_file_path(), config.api_key)


## Reports a rejected initialization to both the caller and the hub, so the two
## can never disagree about what went wrong.
func _fail_initialization(code: String, message: String) -> FlockResult:
	var result := FlockResult.fail(code, message)
	events.raise(events.initialization_failed, [result.error])
	return result


## Republishes the transport's reachability latch on the hub.
##
## The transport is internal — nothing outside the SDK is meant to hold it — so
## without this a game has no supported way to hear that the server went away.
## Re-raising rather than exposing the transport signal also puts it under the
## hub's deferral rule, which the transport itself does not follow.
func _on_transport_offline_changed(is_offline: bool) -> void:
	events.raise(events.offline_changed, [is_offline])


func _load_config() -> FlockConfig:
	if not ResourceLoader.exists(CONFIG_PATH):
		return null
	return load(CONFIG_PATH) as FlockConfig
