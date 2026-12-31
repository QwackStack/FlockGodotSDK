extends SceneTree

## Headless test harness.
##
##     godot --headless --path . --script res://tests/run_tests.gd
##
## Dependency-free on purpose: no test addon to install before CI can run one.
## A framework is worth adding when the suite outgrows this, not before.
##
## [b]Why the suite runs from a deferred coroutine.[/b] `SceneTree._process` must
## return a bool synchronously, so it cannot `await`. Since every SDK call now
## completes through a signal on a later frame, the tests must be able to await —
## so `_process` only kicks off [method _run] and then idles until it calls
## [method quit].
##
## Add a feature suite by appending its script to [constant SUITES]. Each suite is
## a `RefCounted` exposing `run(t)`, where `t` is this harness.

const SUITES: Array = [
	preload("res://tests/test_wire_primitives.gd"),
	preload("res://tests/test_wire_transport.gd"),
	preload("res://tests/test_http_client.gd"),
	preload("res://tests/test_client_init.gd"),
	preload("res://tests/test_events.gd"),
	preload("res://tests/test_snapshot_store.gd"),
	preload("res://tests/test_cache.gd"),
	preload("res://tests/test_offline_answers.gd"),
	preload("res://tests/test_auth.gd"),
	preload("res://tests/test_token_storage.gd"),
	preload("res://tests/test_oauth.gd"),
	preload("res://tests/test_account_linking.gd"),
	preload("res://tests/test_account_recovery.gd"),
	preload("res://tests/test_game.gd"),
	preload("res://tests/test_config.gd"),
	preload("res://tests/test_player.gd"),
	preload("res://tests/test_shop.gd"),
	preload("res://tests/test_wallet_and_shop_screen.gd"),
	preload("res://tests/test_store_purchases.gd"),
	preload("res://tests/test_web_checkout.gd"),
	preload("res://tests/test_google_play.gd"),
	preload("res://tests/test_shop_sample.gd"),
	preload("res://tests/test_commands.gd"),
	preload("res://tests/test_leaderboard.gd"),
	preload("res://tests/test_local_players.gd"),
	preload("res://tests/test_assets.gd"),
	preload("res://tests/test_analytics.gd"),
	preload("res://tests/test_exception_capture.gd"),
	preload("res://tests/test_performance_window.gd"),
	preload("res://tests/test_launch_folders.gd"),
	preload("res://tests/test_notifications.gd"),
	preload("res://tests/test_notification_scheduling.gd"),
	preload("res://tests/test_live_updates.gd"),
	preload("res://tests/test_parties.gd"),
	preload("res://tests/test_sessions.gd"),
	preload("res://tests/test_session_features.gd"),
	preload("res://tests/test_matchmaking.gd"),
	preload("res://tests/test_match_rules.gd"),
	preload("res://tests/test_direct_connect.gd"),
	preload("res://tests/test_join_verification.gd"),
	preload("res://tests/test_relay_client.gd"),
	preload("res://tests/test_relay_networking.gd"),
	preload("res://tests/test_relay_direct_paths.gd"),
	preload("res://tests/test_player_scope_conformance.gd"),
	preload("res://tests/test_editor_setup.gd"),
	preload("res://tests/test_content_code.gd"),
	preload("res://tests/test_playtest_feedback.gd"),
]

## How long a single awaited request may take before the test fails. A handle
## that never completes must fail the build, not hang it — a silently un-emitted
## signal is exactly the failure mode the deferred-completion rule exists to
## prevent, so the harness has to be able to catch it.
const AWAIT_TIMEOUT_SECONDS := 5.0

var _passed: int = 0
var _failed: int = 0
## Every failure, printed again at the end, so a long log names them where it stops.
var _failures: Array[String] = []
var _current: String = ""
var _started: bool = false


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		Callable(self, "_run").call_deferred()
	return false


func _run() -> void:
	print("Flock SDK tests — SDK %s on Godot %s\n" % [
		FlockVersion.SDK_VERSION, Engine.get_version_info().get("string", "?")])

	_run_scaffolding_tests()
	_run_integration_tests()

	FlockLaunchFolder.delete_tree(ProjectSettings.globalize_path(CLIENT_FILES_ROOT))
	var game_files_before := _files_under(GAME_FILES_ROOT)
	var only := _suite_filter()
	if not only.is_empty():
		print("(only suites matching %s)\n" % [only])
	for suite_script in SUITES:
		if not only.is_empty() and not _matches(suite_script.resource_path, only):
			continue
		var suite = suite_script.new()
		await suite.run(self)

	section("Saved files")
	test("no test's client wrote to the folder a game's own client uses (%s)" % [GAME_FILES_ROOT])
	var written: Array = []
	var game_files_after := _files_under(GAME_FILES_ROOT)
	for path in game_files_after:
		if game_files_before.get(path, -1) != game_files_after[path]:
			written.append(path)
	check(written.is_empty(), "written: %s — build the test's config with t.client_config()" % [written])

	if not _failures.is_empty():
		print("\nFailed:")
		for failure in _failures:
			print("  FAIL  " + failure)
	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


## The suites named after `--suites=` on the command line, or empty for all of them:
##
##     godot --headless --path . --script res://tests/run_tests.gd -- --suites=notification,wire
##
## For iterating on one area — a deliberate break is re-run dozens of times. CI runs
## everything, and the scaffolding block always runs.
func _suite_filter() -> PackedStringArray:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--suites="):
			return arg.trim_prefix("--suites=").split(",", false)
	return PackedStringArray()


static func _matches(path: String, filters: PackedStringArray) -> bool:
	for filter in filters:
		if path.contains(filter):
			return true
	return false


# ── Saved files ──────────────────────────────────────────────────────────────

## The folder a game's own client saves into when its config names no other.
const GAME_FILES_ROOT := "user://flock"

## Where the clients tests start keep their saved files, emptied at the start of a run.
const CLIENT_FILES_ROOT := "user://flock_test/clients"

var _client_folders_made: int = 0


## A config whose sign-in, caches, consent, spool and launch folders live in a folder
## of this config's own (Godot-26). A test that starts a client builds its config here:
## on the default folder it would take over the launches another run left, and a
## sign-in or consent answer left there would change what it measures.
func client_config() -> FlockConfig:
	_client_folders_made += 1
	var folder := CLIENT_FILES_ROOT.path_join(str(_client_folders_made))
	var config := FlockConfig.new()
	config.offline_cache_directory = folder.path_join("snapshots")
	config.asset_cache_directory = folder.path_join("assets")
	config.sign_in_file_path = folder.path_join("session.dat")
	return config


## Every file under [param root] with the time it was last changed.
static func _files_under(root: String) -> Dictionary:
	var found := {}
	if not DirAccess.dir_exists_absolute(root):
		return found
	for name in DirAccess.get_files_at(root):
		found[root.path_join(name)] = FileAccess.get_modified_time(root.path_join(name))
	for name in DirAccess.get_directories_at(root):
		found.merge(_files_under(root.path_join(name)))
	return found


# ── Assertions ───────────────────────────────────────────────────────────────

func section(name: String) -> void:
	print(name)


func test(name: String) -> void:
	_current = name


func check(condition: bool, detail: String = "") -> void:
	if condition:
		_passed += 1
	else:
		_failed += 1
		_failures.append("%s%s" % [_current, (" — " + detail) if detail else ""])
		printerr("  FAIL  " + _failures[-1])


## [param detail] is optional and mirrors [method check], so passing one is never
## a silent no-op. Without it an extra argument raises at runtime and the
## assertion is skipped entirely — a test that quietly stops asserting.
func equal(actual: Variant, expected: Variant, detail: String = "") -> void:
	var message := "expected %s, got %s" % [expected, actual]
	check(actual == expected, message if detail.is_empty() else "%s — %s" % [detail, message])


# ── Async helpers ────────────────────────────────────────────────────────────

## Awaits a [FlockRequest] and returns its [FlockResult], failing the test rather
## than hanging if the handle never completes.
func await_request(request: FlockRequest, timeout_seconds: float = AWAIT_TIMEOUT_SECONDS) -> FlockResult:
	# A handle that already finished will never emit again, so read its retained
	# result instead of waiting for a signal that has been and gone.
	if request.is_done() and request.result != null:
		return request.result

	var state := {"done": false, "result": null, "expired": false}

	request.completed.connect(func(r: FlockResult) -> void:
		state["done"] = true
		state["result"] = r, CONNECT_ONE_SHOT)

	var timer := create_timer(timeout_seconds)
	timer.timeout.connect(func() -> void: state["expired"] = true, CONNECT_ONE_SHOT)

	while not state["done"] and not state["expired"]:
		await process_frame

	if not state["done"]:
		check(false, "request never completed within %.1fs" % [timeout_seconds])
		return FlockResult.fail(FlockError.TIMEOUT, "test await timed out")
	return state["result"]


## Yields once so any deferred completion scheduled this frame can land.
func settle() -> void:
	await process_frame
	await process_frame


## Waits real time, for the few behaviours that turn on a clock rather than on a
## frame — the offline window expiring, for one. Keep the durations small: this
## is wall-clock time added to every CI run. The timer alone is not enough: after one
## slow frame it ends up to 0.15 s early by the clock the behaviours are timed on.
func wait(seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	await create_timer(seconds).timeout
	while Time.get_ticks_msec() < until:
		await process_frame


# ── Scaffolding — the wiring every feature assumes ───────────────────────────

func _run_scaffolding_tests() -> void:
	section("Scaffolding")

	test("SDK version is set")
	check(not FlockVersion.SDK_VERSION.is_empty())

	test("SDK version matches plugin.cfg")
	var cfg := ConfigFile.new()
	check(cfg.load("res://addons/flock/plugin.cfg") == OK, "could not read plugin.cfg")
	var declared := str(cfg.get_value("plugin", "version", ""))
	check(declared == FlockVersion.SDK_VERSION,
		"plugin.cfg says %s, FlockVersion says %s" % [declared, FlockVersion.SDK_VERSION])

	test("the autoload script exists where the plugin points")
	check(ResourceLoader.exists("res://addons/flock/core/flock_client.gd"))


func _run_integration_tests() -> void:
	section("Integration")

	test("the Flock autoload resolves")
	var flock: Node = root.get_node_or_null("Flock")
	check(flock != null, "no /root/Flock — is the plugin enabled and project.godot saved?")
	if flock == null:
		return

	test("the autoload reports the SDK version")
	check(flock.sdk_version() == FlockVersion.SDK_VERSION)

	test("the autoload starts uninitialized — offline-safe, no committed config")
	# Runs before any suite touches Flock.initialize(), so this proves _ready()
	# ran and correctly found no res://flock_config.tres in this dev project.
	check(not flock.is_initialized())
	check(flock._http == null, "no transport should exist before initialize")
