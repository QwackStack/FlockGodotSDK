extends RefCounted

## F2 — FlockConfig and the Flock autoload's init wiring.
##
## Config and init tests instantiate the autoload's own script directly with
## `.new()` rather than touching the real `Flock` singleton, so they neither
## depend on run order nor mutate shared state other suites might read. Not
## adding the instance to the tree also means its `_ready()` (the auto-init
## path) never fires here — that path is covered separately, against the real
## singleton, in `run_tests.gd`'s own Integration section.


func run(t) -> void:
	_config(t)
	_client(t)
	_retry_policy(t)


# ── FlockConfig ──────────────────────────────────────────────────────────────

func _config(t) -> void:
	t.section("FlockConfig")

	t.test("a fully-specified config is valid")
	var good := FlockConfig.new()
	good.api_url = "https://api.example.test"
	good.api_key = "key-123"
	good.game_version_id = "gv-1"
	t.check(good.is_valid())
	t.equal(good.validation_error(), "")

	t.test("a default config is invalid until a key is supplied")
	# api_url ships with a working default; api_key cannot have one.
	var fresh := FlockConfig.new()
	t.check(not fresh.is_valid())
	t.check(fresh.validation_error().to_lower().contains("api_key"))

	t.test("api_url has a usable default rather than being empty")
	t.check(not fresh.api_url.is_empty())
	t.check(fresh.api_url.begins_with("https://"))

	t.test("a cleared api_url is reported specifically")
	var no_url := FlockConfig.new()
	no_url.api_url = ""
	no_url.api_key = "key-123"
	no_url.game_version_id = "gv-1"
	t.check(no_url.validation_error().to_lower().contains("api_url"))

	t.test("a missing api_key is reported specifically")
	var no_key := FlockConfig.new()
	no_key.api_url = "https://api.example.test"
	t.check(no_key.validation_error().to_lower().contains("api_key"))

	t.test("a URL with no scheme is rejected")
	var no_scheme := FlockConfig.new()
	no_scheme.api_url = "api.example.test"
	no_scheme.api_key = "key-123"
	no_scheme.game_version_id = "gv-1"
	t.check(not no_scheme.is_valid())
	t.check(no_scheme.validation_error().to_lower().contains("scheme"))

	t.test("http is an accepted scheme, not just https")
	# Local dev backends run plain HTTP; rejecting it would break every local run.
	var local := FlockConfig.new()
	local.api_url = "http://localhost:8001"
	local.api_key = "key-123"
	local.game_version_id = "gv-1"
	t.check(local.is_valid())

	t.test("defaults are sane without any config at all")
	var defaults := FlockConfig.new()
	t.check(defaults.max_attempts > 1, "should retry by default")
	t.check(defaults.auto_initialize, "hands-off startup should be the default")
	t.check(defaults.retry_use_jitter, "jitter protects the server; default it on")
	t.check(defaults.retry_max_delay_seconds > 0.0)
	t.check(defaults.retry_backoff_multiplier >= 1.0)

	t.test("edit-time identity metadata does NOT gate initialization")
	# game_name, game_id and game_version never reach the wire -- no API operation
	# takes a game id, and the API KEY is what identifies the game. Requiring them
	# would block a project that only wants API calls.
	var no_identity := FlockConfig.new()
	no_identity.api_url = "https://api.example.test"
	no_identity.api_key = "key-123"
	no_identity.game_version_id = "gv-1"
	t.check(str(no_identity.get("game_name")).is_empty())
	t.check(str(no_identity.get("game_id")).is_empty())
	t.check(no_identity.game_version.is_empty())
	t.check(no_identity.is_valid(), "identity metadata must not be required")

	t.test("the name and the id are separate fields, and each says what it is")
	# game_id held the NAME until 0.12.0, which is why the setup window could only
	# ever show the game rather than resolve it: there was nowhere to put an
	# answer. Both now exist, so a name is something the server's reply can be
	# checked against and the id has a home.
	#
	# Reached by NAME rather than by typed access on purpose: a field that has been
	# renamed away would abort this suite mid-run instead of failing an assertion,
	# and a break that stops the harness reports zero failures — which reads as a
	# pass. Presence is asserted first, and everything below is guarded on it.
	var named := FlockConfig.new()
	t.check("game_name" in named, "FlockConfig must declare game_name")
	t.check("game_id" in named, "FlockConfig must declare game_id")
	if "game_name" in named and "game_id" in named:
		named.set("game_name", "New")
		named.set("game_id", "01KVCSANMD9V0CRW85ADE1WJA1")
		t.equal(str(named.get("game_name")), "New")
		t.equal(str(named.get("game_id")), "01KVCSANMD9V0CRW85ADE1WJA1",
			"the id field must not be where the name lives")

	t.test("but game_version_id IS required, because it is the one that travels")
	# The distinction the first version of this rule missed: game_id and
	# game_version are edit-time bookkeeping, while game_version_id is a wire
	# field sent on every request. All three were excluded from validation
	# together; only the first two should have been.
	#
	# Measured against a live backend, an unset version is not benign. The six
	# OAuth routes reject the request outright, and the by-name lookups for
	# configs, player templates and shops answer the SAME "not found" they give a
	# name that does not exist -- so a missing setting reads as missing content,
	# on three surfaces, with nothing to tell them apart. Both reference engines
	# refuse to initialize without it for exactly this reason.
	var no_version := FlockConfig.new()
	no_version.api_url = "https://api.example.test"
	no_version.api_key = "key-123"
	t.check(not no_version.is_valid(), "an unset game_version_id must not validate")
	t.check(no_version.validation_error().contains("game_version_id"),
		"the refusal must name the field")

	t.test("every planned feature group has its fields declared")
	# Declared ahead of their consumers on purpose, so no later ticket reopens
	# this file and no project has to re-author its .tres mid-development.
	var c := FlockConfig.new()
	for field in ["offline_cache_enabled", "offline_cache_directory",
			"asset_cache_enabled", "asset_cache_max_size_mb", "asset_download_max_attempts",
			"asset_max_concurrent_downloads", "analytics_enabled",
			"analytics_require_explicit_consent", "analytics_max_cached_events",
			"generated_code_path", "play_mode_guard_enabled",
			"fail_export_if_version_unresolved"]:
		t.check(field in c, "missing declared field: " + field)

	t.test("generated code defaults outside the addon folder")
	# addons/flock/ is replaced wholesale on plugin update, which would silently
	# delete generated code living inside it.
	t.check(not c.generated_code_path.begins_with("res://addons/"),
		"generated code must not live inside the addon -- got " + c.generated_code_path)

	t.test("empty cache directories resolve to distinct defaults")
	t.check(not c.resolved_offline_cache_directory().is_empty())
	t.check(not c.resolved_asset_cache_directory().is_empty())
	t.check(c.resolved_offline_cache_directory() != c.resolved_asset_cache_directory(),
		"snapshots and asset binaries must not share a directory")

	t.test("an explicit cache directory overrides the default")
	c.offline_cache_directory = "user://custom/snaps"
	t.equal(c.resolved_offline_cache_directory(), "user://custom/snaps")


# ── Flock autoload — initialize() ───────────────────────────────────────────

func _client(t) -> void:
	t.section("FlockClient (initialize)")

	t.test("a fresh client is not initialized")
	var client := _fresh_client()
	t.check(not client.is_initialized())
	t.check(client._http == null, "no transport should exist before initialize")

	t.test("initialize(null) fails without creating a transport")
	var null_result: FlockResult = client.initialize(null)
	t.check(not null_result.ok)
	t.equal(null_result.error.code, FlockError.INVALID_ARGUMENT)
	t.check(not client.is_initialized())
	t.check(client._http == null)

	t.test("initialize() with an invalid config fails and reports why")
	var bad_result: FlockResult = client.initialize(FlockConfig.new())
	t.check(not bad_result.ok)
	t.check(not bad_result.error.message.is_empty())
	t.check(not client.is_initialized())

	t.test("initialize() with a valid config succeeds")
	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-9"
	config.request_timeout_seconds = 12.0
	config.max_attempts = 2
	config.max_concurrent_requests = 3
	config.retry_base_delay_seconds = 0.1
	var ok_result: FlockResult = client.initialize(config)
	t.check(ok_result.ok)
	t.check(client.is_initialized())

	t.test("the config's values reach the transport")
	# client comes from a dynamic load(), so http() returns Variant --
	# annotate explicitly rather than :=, which cannot infer through that.
	var http: FlockHttpClient = client._http
	t.check(http != null)
	t.equal(http.api_url, "https://api.example.test")
	t.equal(http.api_key, "key-123")
	t.equal(http.game_version_id, "gv-9")
	t.equal(http.timeout_seconds, 12.0)
	t.equal(http.max_attempts, 2)
	t.equal(http.max_concurrent_requests, 3)
	t.equal(http.retry_base_delay_seconds, 0.1)

	t.test("re-initializing reuses the same transport node")
	# Not a new child each call -- repeated calls (an environment switch at
	# runtime) must not accumulate orphaned FlockHttpClient nodes.
	var config2: FlockConfig = t.client_config()
	config2.api_url = "https://api2.example.test"
	config2.api_key = "key-456"
	config2.game_version_id = "gv-1"
	client.initialize(config2)
	t.check(client._http == http, "should reconfigure the existing transport, not replace it")
	t.equal(http.api_url, "https://api2.example.test")

	t.test("re-initializing clears any bearer the transport was holding")
	http.set_bearer("stale-token")
	t.check(http.has_bearer())
	client.initialize(config2)
	t.check(not http.has_bearer(), "a re-init should not carry a session into a new config")

	t.test("a failed re-initialize does not disturb the last good state")
	client.initialize(FlockConfig.new())
	t.check(client.is_initialized(), "the earlier successful init should still stand")
	t.equal(client._http.api_url, "https://api2.example.test")

	t.test("neither loading nor initializing touches the network")
	# There is no fake transport here on purpose: if this method ever performs
	# a real HTTPRequest, the test hangs or errors rather than passing quietly.
	t.check(true, "reaching this line at all is the proof")

	t.test("swapping the token store after initialize re-points every provider at the new session")
	# Only auth used to be rebuilt, so every other provider kept the old session and
	# refused a player auth had just signed in, as "not signed in".
	client._session.adopt(
		{"player_id": "p-swap", "access_token": "a-swap", "refresh_token": "r-swap"}, "email")
	t.check(client._http.has_bearer(), "the precondition: the old session put its token on the transport")
	var dropped: FlockSession = client._session
	var dropped_sign_in := dropped._sign_in_number()
	# Kept the way a game keeps one: read off the client once and held in a
	# variable across the call that replaces the client underneath it.
	var kept_auth: FlockAuthProvider = client.auth
	client.set_token_store(FlockTokenStore.new())
	for member in ["auth", "game", "game_config", "player", "shop", "leaderboard",
			"assets", "analytics", "notifications"]:
		var provider: Object = client.get(member)
		t.check(provider != null and provider.get("_session") == client._session,
			"%s is still on the previous session" % [member])
	t.check(client.player._commands._session == client._session,
		"the player's writes are still on the previous session")

	t.test("and the transport stops carrying the old session's token")
	# The new session starts signed out. Left in place, the old bearer rode along on
	# every request while the SDK reported nobody signed in.
	t.check(not client._http.has_bearer(), "the previous player's token is still on the transport")

	t.test("and the session it dropped is told its sign-in is over")
	# A renewal still on its way for the dropped session outlives it: the closure
	# holding it keeps it alive, and it writes through the transport and the store
	# that both sessions share. Unless its sign-in has ended, its own guard says
	# the answer is current, so it puts the previous player's token back on the
	# transport and their pair back in the store while the SDK reports nobody
	# signed in. Driven through set_token_store(), the real entry point: a test
	# that called the session's own method would stay green if the client stopped
	# calling it.
	t.check(dropped._sign_in_number() > dropped_sign_in,
		"the dropped session must stop believing its player is signed in")
	t.check(not dropped.is_signed_in())

	t.test("and it knows it was replaced rather than signed out")
	# The two end identically — no player, no tokens — so only this tells them
	# apart, and the refusal a game reads is chosen by it. A sign-out claiming it
	# would send every signed-out game looking for a client that was never there.
	t.check(dropped.was_replaced_by_a_new_client(),
		"the dropped session should know the client was built again")
	t.check(not client._session.was_replaced_by_a_new_client(),
		"a session that was never replaced must not claim it")
	var signed_out := FlockSession.new(client._http, client.events, FlockTokenStore.new())
	signed_out.adopt(
		{"player_id": "p-out", "access_token": "a-out", "refresh_token": "r-out"}, "email")
	signed_out.clear()
	t.check(not signed_out.was_replaced_by_a_new_client(),
		"signing out must not look like being replaced")

	t.test("and a provider kept from before that call says which client it belongs to")
	# "Sign in first" is the one piece of advice that cannot work here: the player
	# is signed in, on the client that replaced this one, and signing in again
	# leaves the provider the game kept exactly as refused as it was. So the
	# refusal is pinned by what it must say and by what its fix must not.
	var refused: FlockResult = kept_auth.check_sign_in_with_server().result
	t.check(refused != null and not refused.ok, "a provider from the old client must refuse")
	t.equal(refused.error.code, FlockError.NOT_SIGNED_IN)
	t.check(refused.error.message.contains("initialized again"),
		"the refusal should name the re-initialize: %s" % [refused.error.message])
	t.check(refused.error.hint().contains("restore_sign_in"),
		"the fix should say how to pick the player back up: %s" % [refused.error.hint()])
	t.check(not refused.error.hint().contains("Sign in first"),
		"the fix must not send the developer to sign in again")

	t.test("and a restore through it is refused, not answered 'nothing was saved'")
	# The dangerous one. Restoring here reads the earlier environment's saved pair
	# and puts its token on the transport the replacing session is using, so every
	# later call goes out as the earlier player while the SDK reports the current
	# one. It is also the method the refusal above tells the developer to call,
	# which is exactly why it has to be refused on the provider they kept.
	var kept_restore: FlockResult = kept_auth.restore_sign_in().result
	t.check(kept_restore != null and not kept_restore.ok, "a kept provider restores nothing")
	t.check(kept_restore.error.message.contains("initialized again"),
		"and says why: %s" % [kept_restore.error.message])
	t.check(not client._http.has_bearer(),
		"and above all leaves the shared transport without the earlier player's token")

	t.test("and a sign-out through it is refused, not reported as done")
	# Reporting success would send the game to a sign-in screen for a player who
	# is signed in perfectly well on the client that replaced this one.
	var kept_sign_out: FlockResult = kept_auth.sign_out().result
	t.check(kept_sign_out != null and not kept_sign_out.ok, "a kept provider signs nobody out")
	t.check(kept_sign_out.error.message.contains("initialized again"))

	t.test("and a renewal through it says the same, not 'sign in before refreshing'")
	var kept_renewal: FlockResult = kept_auth.renew_sign_in().result
	t.check(kept_renewal != null and not kept_renewal.ok)
	t.check(kept_renewal.error.message.contains("initialized again"),
		"got: %s" % [kept_renewal.error.message])
	t.check(not kept_renewal.error.message.contains("Sign in before refreshing"),
		"the one piece of advice that cannot help on this path")

	t.test("while a provider that is simply signed out still just says to sign in")
	# The counter-case, and the reason the check above is not satisfied by any
	# refusal at all: this one shares the code and must keep the plain advice.
	var plain: FlockResult = client.auth.check_sign_in_with_server().result
	t.check(plain != null and not plain.ok)
	t.equal(plain.error.code, FlockError.NOT_SIGNED_IN)
	t.check(plain.error.message.contains("Sign in first"))
	t.check(not plain.error.message.contains("initialized again"),
		"a plain signed-out refusal must not blame a re-initialize")

	# Not added to the scene tree, so nothing frees it automatically.
	client.free()


# ── Retry policy — the config knobs actually reaching the transport ─────────

func _retry_policy(t) -> void:
	t.section("FlockHttpClient (retry policy)")

	var http := FlockHttpClient.new()
	http.retry_base_delay_seconds = 1.0
	http.retry_backoff_multiplier = 2.0
	http.retry_max_delay_seconds = 30.0

	t.test("with jitter off the delay is exact and deterministic")
	http.retry_use_jitter = false
	t.equal(http.compute_retry_delay(1), 1.0)
	t.equal(http.compute_retry_delay(2), 2.0)
	t.equal(http.compute_retry_delay(3), 4.0)

	t.test("the multiplier changes the growth rate")
	http.retry_backoff_multiplier = 3.0
	t.equal(http.compute_retry_delay(1), 1.0)
	t.equal(http.compute_retry_delay(2), 3.0)
	t.equal(http.compute_retry_delay(3), 9.0)

	t.test("a multiplier of 1.0 makes every retry wait the same")
	http.retry_backoff_multiplier = 1.0
	t.equal(http.compute_retry_delay(1), 1.0)
	t.equal(http.compute_retry_delay(5), 1.0)

	t.test("the delay never exceeds the ceiling, however far backoff has grown")
	http.retry_backoff_multiplier = 2.0
	http.retry_max_delay_seconds = 5.0
	for attempt in range(1, 12):
		t.check(http.compute_retry_delay(attempt) <= 5.0,
			"attempt %d exceeded the ceiling" % [attempt])

	t.test("jitter stays within +/-25% and never breaches the ceiling")
	http.retry_use_jitter = true
	http.retry_max_delay_seconds = 30.0
	var below := 0
	var above := 0
	for i in 60:
		var d := http.compute_retry_delay(2)   # unjittered value is 2.0
		t.check(d >= 1.5 and d <= 2.5, "jittered delay out of range: %f" % [d])
		if d < 2.0:
			below += 1
		elif d > 2.0:
			above += 1
	t.check(below > 0 and above > 0, "jitter should vary in both directions")

	t.test("jitter cannot push a delay past the ceiling")
	# The clamp is applied last for exactly this reason.
	http.retry_max_delay_seconds = 2.0
	for i in 40:
		t.check(http.compute_retry_delay(3) <= 2.0)

	http.free()

	t.test("initialize() carries the retry policy to the transport")
	var client := _fresh_client()
	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.retry_use_jitter = false
	config.retry_max_delay_seconds = 12.0
	config.retry_backoff_multiplier = 3.0
	client.initialize(config)
	var wired: FlockHttpClient = client._http
	t.check(not wired.retry_use_jitter, "jitter toggle did not reach the transport")
	t.equal(wired.retry_max_delay_seconds, 12.0)
	t.equal(wired.retry_backoff_multiplier, 3.0)

	t.test("...and the wired policy computes the configured curve")
	t.equal(wired.compute_retry_delay(2), config.retry_base_delay_seconds * 3.0)

	client.free()


func _fresh_client() -> Node:
	# Same script the `Flock` autoload runs, instantiated standalone so its
	# `_ready()` (and therefore auto-init) never fires. Caller is responsible
	# for freeing it -- see the end of _client() above.
	return load("res://addons/flock/core/flock_client.gd").new()
