extends RefCounted

## P4 — game commands, the offline write queue and the money rules.
##
## [b]Every fixture here is copied off the running backend.[/b] Three of them
## carry something no invented fixture would have had:
##
## - [b]`leaderboard_refusals`[/b], which two of the four routes return and the
##   other two never send. An empty list after granting funds means "this route
##   does not report them", not "no board refused" — so the funds fixture omits
##   the member entirely rather than sending `[]`.
## - [b]An authored null.[/b] The achievement row's fields are `datetime?` and
##   are null until unlocked, so a body written from one contains a null that
##   [i]must[/i] survive encoding. The transport strips nulls by default; these
##   two routes opt out, and this suite pins that in both directions.
## - [b]Whole numbers.[/b] Godot parses every JSON number as a float, so a row
##   read and written back would send `1.0` where the template says integer —
##   and the server accepts it and stores the float.
##
## The two failures worth fearing, beyond those:
##
## - [b]Route shadowing, and this feature creates the worst case yet.[/b]
##   `/v1/game_command/update_player_data` is a strict prefix of
##   `…/update_player_data_key`, so a general-first route table swallows every
##   single-field write and reports it as a bulk one.
## - [b]A queue that replays under the wrong player.[/b] The server refuses a
##   row that is not the token's player's, and a refused write is dropped — so a
##   replay under another sign-in loses the first player's change. The scoping
##   here is what keeps it for them.
##
## The queue's store is real — a throwaway directory under `user://` — because
## persistence is the half most likely to be wrong. The network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/commands"


## A fake whose offline verdict the test drives directly.
##
## The latch itself is exercised for real in `_latch_arms_offline`; everywhere
## else the queue is the thing under test, and waiting on a 30-second window to
## arm and lapse would put wall-clock time into every run.
class CommandFake extends AuthSuite.RouteFake:
	## true/false forces the verdict; null defers to the transport's real latch.
	##
	## Forced by default, because a failed exchange arms the real 30-second
	## window — so a test that queues by way of a connection error would then
	## find every later flush refusing to run, and would be measuring the latch
	## instead of the queue.
	var offline_override: Variant = false

	## Every [route, body] sent, in order — the base keeps only each route's last
	## body, which cannot show two writes going out in the wrong order.
	var sent: Array = []

	func is_likely_offline() -> bool:
		return super() if offline_override == null else bool(offline_override)

	func _dispatch(state: Dictionary) -> void:
		sent.append([_match(str(state["url"])), str(state["body"])])
		super(state)


# Route substrings for the fake. Order matters and is asserted below: the
# single-field write must be registered before the bulk one, because the bulk
# route's path is a prefix of it.
const KEY_WRITE := "/v1/game_command/update_player_data_key"
const BULK_WRITE := "/v1/game_command/update_player_data"
const FUNDS := "/v1/game_command/add_game_funds"
const ACHIEVEMENT := "/v1/game_command/unlock_achievement"
const TEMPLATES := "/v1/player_template"
const ROW_ONE := "/v1/player_data/row-1"
const ROWS := "/v1/player_data"
const REFRESH := "/v1/player/token/refresh"


static func _routes() -> Array:
	return [
		{"key": "add_game_funds", "path": "/v1/game_command/add_game_funds",
			"retryable": false, "strip_nulls": true},
		{"key": "unlock_achievement", "path": "/v1/game_command/unlock_achievement",
			"retryable": true, "strip_nulls": true},
		{"key": "update_player_data", "path": "/v1/game_command/update_player_data",
			"retryable": true, "strip_nulls": false},
		{"key": "update_player_data_key", "path": "/v1/game_command/update_player_data_key",
			"retryable": true, "strip_nulls": false},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_models(t)
	await _guards(t)
	await _shadowing(t)
	await _bodies(t)
	await _nulls(t)
	await _numbers(t)
	await _decoding(t)
	await _write_through(t)
	await _queueing(t)
	await _money_rule(t)
	await _flushing(t)
	await _write_order(t)
	await _one_live_write_at_a_time(t)
	await _token_renewal(t)
	await _waiting_for_a_connection(t)
	await _player_change_during_row_read(t)
	_classifier(t)
	await _budget(t)
	await _player_scoping(t)
	await _triggers(t)
	await _not_a_cache(t)
	await _latch_arms_offline(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P4 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], "POST")

		t.test("%s answers its row at the root, not in an envelope" % [key])
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ROOT)

		# Measured: all four answer 200 with no Authorization header at all.
		t.equal(endpoint["bearer"], false, "the row is identified by player_data_id, not a bearer")

		t.test("%s carries the retry rule its side effects demand" % [key])
		t.equal(endpoint["retryable"], r["retryable"])

		t.test("%s says whether its body carries author-supplied nulls" % [key])
		t.equal(bool(endpoint.get("strip_nulls", true)), r["strip_nulls"])

	# By name rather than by count. A count would pass just as happily if some
	# *other* route had been flipped instead.
	t.test("add_game_funds is the one non-retryable command")
	t.check(not bool(FlockEndpoints.get_endpoint("add_game_funds")["retryable"]),
		"a re-sent grant can credit the player twice")
	for key in ["unlock_achievement", "update_player_data", "update_player_data_key"]:
		t.check(bool(FlockEndpoints.get_endpoint(key)["retryable"]),
			"%s writes a value; a second identical send is a no-op" % [key])

	t.test("only the writes of the game's own data opt out of null stripping: player data, and a session's data")
	var opted: Array = []
	for key in FlockEndpoints.ALL:
		if not bool((FlockEndpoints.ALL[key] as Dictionary).get("strip_nulls", true)):
			opted.append(key)
	opted.sort()
	t.equal(opted, ["create_multiplayer_session", "quick_join_multiplayer_session", "update_multiplayer_session",
		"update_player_data", "update_player_data_key"],
		"a route opting out sends nulls the API may read as values")


# ── Models ───────────────────────────────────────────────────────────────────

func _models(t) -> void:
	t.section("P4 — models")

	# ── the refusal ──
	t.test("a refusal decodes, keeping a reason it does not recognise")
	var refusal := FlockLeaderboardRefusal.from_dict(_parse(
		'{"leaderboard_id":"lb-1","leaderboard_name":"bp_test","reason":"something_new","retryable":true,"retry_after_seconds":30}'))
	t.equal(refusal.leaderboard_name, "bp_test")
	t.equal(refusal.reason, "something_new", "an unfamiliar reason passes through verbatim")
	t.check(refusal.retryable)
	t.equal(refusal.retry_after_seconds, 30)
	t.check(refusal.has_retry_delay())

	t.test("a null retry delay is absence, not zero")
	var no_delay := FlockLeaderboardRefusal.from_dict(_parse(_REFUSAL))
	t.equal(no_delay.reason, FlockLeaderboardRefusal.REASON_GAIN_LIMIT)
	t.check(not no_delay.retryable)
	t.equal(no_delay.retry_after_seconds, null, "the server said nothing; zero would mean 'now'")
	t.check(not no_delay.has_retry_delay())

	# ── the result ──
	t.test("a bulk write decodes its row and its refusals")
	var bulk := FlockCommandResult.from_dict(_parse(_BULK_RESPONSE))
	t.equal(bulk.row.id, "row-1")
	t.equal(bulk.row.data.get_int("Level.Stage"), 1)
	t.check(bulk.has_refusals())
	t.equal(bulk.refusals.size(), 1)
	t.equal(bulk.refusals[0].leaderboard_name, "bp_test")
	t.check(not bulk.was_queued)

	t.test("a route that never sends refusals reports none")
	var funds := FlockCommandResult.from_dict(_parse(_FUNDS_RESPONSE))
	t.equal(funds.row.data.get_int("game_currencies.Gold"), 25)
	t.check(not funds.has_refusals())

	# The member is present-and-null on a write nothing refused, which is the
	# shape `get(key, default)` reads as the stored null rather than the default.
	t.test("an explicitly null refusals member is an empty list, not a crash")
	var none := FlockCommandResult.from_dict(_parse(
		'{"id":"row-1","game_id":"g","player_id":"p-1","data":[],"created_at":"","updated_at":"","leaderboard_refusals":null}'))
	t.check(not none.has_refusals())
	t.equal(none.refusals.size(), 0)

	# Where the defence actually lives, asserted directly. A default passed to
	# `get()` would not survive a stored null, so nothing above it may rely on
	# one — these are the shapes that reach it instead.
	t.test("anything that is not a list of refusals decodes to no refusals")
	t.equal(FlockLeaderboardRefusal.list_from(null).size(), 0)
	t.equal(FlockLeaderboardRefusal.list_from("nonsense").size(), 0)
	t.equal(FlockLeaderboardRefusal.list_from({}).size(), 0)
	t.equal(FlockLeaderboardRefusal.list_from([1, "two"]).size(), 0,
		"entries that are not objects are skipped, not decoded into empty refusals")

	t.test("a queued result says so and carries the local row")
	var local := FlockPlayerData.from_dict(_parse(_ROW))
	var queued := FlockCommandResult.queued(local)
	t.check(queued.was_queued, "a caller cannot otherwise tell 'saved' from 'queued'")
	t.equal(queued.row.id, "row-1")
	t.check(not queued.has_refusals(), "nothing has been applied yet")

	t.test("a queued result with nothing cached still answers a row")
	var empty := FlockCommandResult.queued(null)
	t.check(empty.row != null, "a null row would make every call site guard")
	t.equal(empty.row.id, "")

	# ── the queue entry ──
	t.test("a pending command round-trips through plain data")
	var entry := FlockPendingCommand.make(
		"update_player_data_key", {"player_data_id": "row-1", "key": "test", "value": null},
		"Update player data field", "row-1")
	entry.attempts = 3
	var back := FlockPendingCommand.from_dict(entry.to_dict())
	t.check(back != null)
	t.equal(back.endpoint_key, "update_player_data_key")
	t.equal(back.player_data_id, "row-1")
	t.equal(back.attempts, 3, "the count has to span a relaunch to bound anything")
	t.check(back.body.has("value") and back.body["value"] == null,
		"an authored null must survive the disk round trip")

	t.test("an entry naming an endpoint this build does not have is discarded")
	t.equal(FlockPendingCommand.from_dict({"endpoint_key": "no_such_route", "body": {}}), null)

	t.test("an entry whose body is not an object is discarded")
	t.equal(FlockPendingCommand.from_dict({"endpoint_key": "update_player_data", "body": "oops"}), null)

	t.test("entries are compared by what they would send, not by identity")
	var same := FlockPendingCommand.make("update_player_data", {"a": 1}, "c", "row-1")
	var twin := FlockPendingCommand.make("update_player_data", {"a": 1}, "c", "row-1")
	var other := FlockPendingCommand.make("update_player_data", {"a": 2}, "c", "row-1")
	t.check(same.matches(twin), "the head is re-identified after an await, not held by reference")
	t.check(not same.matches(other))
	t.check(not same.matches(null))


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P4 — guards")

	var kit := _kit(t)
	var provider := _provider(kit, null)

	t.test("a write with no row id is refused before anything is sent")
	var no_id: FlockResult = await t.await_request(provider.update_player_data("", {"a": 1}))
	t.equal(no_id.error_code(), FlockError.INVALID_ARGUMENT)
	var no_id_key: FlockResult = await t.await_request(provider.update_player_data_field("", "k", 1))
	t.equal(no_id_key.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a single-field write with no field name is refused")
	var no_key: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "", 1))
	t.equal(no_key.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a grant with no currency is refused")
	var no_currency: FlockResult = await t.await_request(provider.add_game_funds("", 10))
	t.equal(no_currency.error_code(), FlockError.INVALID_ARGUMENT)

	# Measured: the server answers game_command.invalid_amount, so this spends no
	# request to learn what the SDK already knows.
	t.test("a grant of nothing or less is refused locally")
	t.equal((await t.await_request(provider.add_game_funds("Gold", 0))).error_code(),
		FlockError.INVALID_ARGUMENT)
	t.equal((await t.await_request(provider.add_game_funds("Gold", -5))).error_code(),
		FlockError.INVALID_ARGUMENT)

	t.test("an unlock with no achievement name is refused")
	t.equal((await t.await_request(provider.unlock_achievement(""))).error_code(),
		FlockError.INVALID_ARGUMENT)

	t.test("no request was sent for any of them")
	t.equal(kit["http"].calls.size(), 0)

	# ── the sign-in guard, and where it does NOT apply ──
	var signed_out := _kit(t, false)
	signed_out["http"].routes = _route_table()
	var out_provider := _provider(signed_out, _player_of(signed_out))

	t.test("a command that has to resolve the player's own row needs a session")
	t.equal((await t.await_request(out_provider.add_game_funds("Gold", 10))).error_code(),
		FlockError.NOT_SIGNED_IN)
	t.equal((await t.await_request(out_provider.unlock_achievement("YouRock"))).error_code(),
		FlockError.NOT_SIGNED_IN)

	t.test("a write naming its own row is refused while signed out, and nothing is sent")
	var direct: FlockResult = await t.await_request(out_provider.update_player_data_field("row-1", "test", "v"))
	t.equal(direct.error_code(), FlockError.NOT_SIGNED_IN)
	var direct_fix: String = direct.error.hint() if direct.error != null else ""
	t.check(direct_fix.contains("Flock.auth.restore_sign_in()"), direct_fix)
	var whole: FlockResult = await t.await_request(out_provider.update_player_data("row-1", {"test": "v"}))
	t.equal(whole.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(signed_out["http"].calls.size(), 0)

	# Queued, nothing would ever replay it: replays belong to a signed-in player.
	t.test("a write made offline while signed out is refused, not queued")
	signed_out["http"].offline_override = true
	var offline: FlockResult = await t.await_request(out_provider.update_player_data_field("row-1", "test", "v"))
	t.equal(offline.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(out_provider.pending_write_count(), 0)
	t.equal(_files_in(_queue_dir("_")).size(), 0, "nothing is written under no player")

	t.test("the same write offline while signed in is queued")
	var queued_kit := _kit(t)
	queued_kit["http"].routes = _route_table()
	queued_kit["http"].offline_override = true
	var in_provider := _provider(queued_kit, null)
	var queued: FlockResult = await t.await_request(in_provider.update_player_data_field("row-1", "test", "v"))
	t.check(queued.ok and (queued.value as FlockCommandResult).was_queued)
	t.equal(in_provider.pending_write_count(), 1)


# ── Route shadowing ──────────────────────────────────────────────────────────

func _shadowing(t) -> void:
	t.section("P4 — route shadowing")

	# The trap, proved by building the table the wrong way round. The bulk path
	# is a strict prefix of the single-field one, so first-match-wins sends every
	# `_key` call to the bulk route.
	t.test("registered general-first, the bulk route swallows the single-field one")
	var wrong := _kit(t)
	wrong["http"].routes = {
		BULK_WRITE: [{"text": _BULK_RESPONSE}],
		KEY_WRITE: [{"text": _KEY_RESPONSE}],
	}
	var wrong_provider := _provider(wrong, null)
	await t.await_request(wrong_provider.update_player_data_field("row-1", "test", "v"))
	t.equal(wrong["http"].calls[0], BULK_WRITE,
		"this is the defect the ordering below prevents, demonstrated on purpose")

	t.test("registered specific-first, each write reaches its own route")
	var right := _kit(t)
	right["http"].routes = _route_table()
	var provider := _provider(right, null)
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	t.equal(right["http"].calls[0], KEY_WRITE)
	await t.await_request(provider.update_player_data("row-1", {"test": "v"}))
	t.equal(right["http"].calls[1], BULK_WRITE)


# ── Bodies ───────────────────────────────────────────────────────────────────

func _bodies(t) -> void:
	t.section("P4 — request bodies")

	var kit := _kit(t, true)
	kit["http"].routes = _route_table()
	var player := _player_of(kit)
	var provider := _provider(kit, player)

	t.test("a bulk write sends the row id and the fields as a flat object")
	await t.await_request(provider.update_player_data("row-1", {"Level": {"Stage": 3}, "test": "v"}))
	var bulk := _parse(kit["http"].bodies[BULK_WRITE])
	t.equal(bulk["player_data_id"], "row-1")
	t.equal((bulk["data"] as Dictionary)["test"], "v")
	t.equal(((bulk["data"] as Dictionary)["Level"] as Dictionary)["Stage"], 3)
	t.check(not bulk.has("key"), "the bulk route takes no field name")

	t.test("a single-field write sends key and value, not a data object")
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	var one := _parse(kit["http"].bodies[KEY_WRITE])
	t.equal(one["player_data_id"], "row-1")
	t.equal(one["key"], "test")
	t.equal(one["value"], "v")
	t.check(not one.has("data"), "the single-field route takes no data object")

	t.test("a grant sends the resolved wallet row, the currency and the amount")
	await t.await_request(provider.add_game_funds("Gold", 25))
	var grant := _parse(kit["http"].bodies[FUNDS])
	t.equal(grant["player_data_id"], "wallet-1", "the currency-tagged row, resolved for the caller")
	t.equal(grant["currency"], "Gold")
	t.equal(grant["amount"], 25)

	t.test("an unlock sends the resolved achievements row and the name")
	await t.await_request(provider.unlock_achievement("YouRock"))
	var unlock := _parse(kit["http"].bodies[ACHIEVEMENT])
	t.equal(unlock["player_data_id"], "ach-1")
	t.equal(unlock["achievement_name"], "YouRock")

	t.test("a known currency template id skips resolving it by tag")
	var direct := _kit(t, true)
	direct["http"].routes = _route_table()
	var direct_provider := _provider(direct, _player_of(direct))
	await t.await_request(direct_provider.add_game_funds("Gold", 5, "tpl-currency"))
	t.check(not direct["http"].calls.has(TEMPLATES),
		"the baked id is what codegen passes; looking it up anyway wastes a round trip")
	t.equal(_parse(direct["http"].bodies[FUNDS])["player_data_id"], "wallet-1")


# ── Nulls ────────────────────────────────────────────────────────────────────

func _nulls(t) -> void:
	t.section("P4 — authored nulls survive encoding")

	# Both directions. Measured against the server: dropping `value` answers
	# request.validation_failed, and dropping a nullable field from `data`
	# answers game_command.template_validation_failed naming it — every field a
	# template declares is required, nullable ones included.
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, null)

	t.test("a null value reaches the wire as null, not as an omitted member")
	await t.await_request(provider.update_player_data_field("ach-1", "YouSuck", null))
	var sent: String = kit["http"].bodies[KEY_WRITE]
	t.check(sent.contains("\"value\":null"), "encoded body was: " + sent)
	var decoded := _parse(sent)
	t.check(decoded.has("value") and decoded["value"] == null)

	t.test("a null field inside a bulk write survives too")
	await t.await_request(provider.update_player_data("ach-1",
		{"YouRock": "2026-09-05T12:49:23", "YouSuck": null}))
	var data: Dictionary = _parse(kit["http"].bodies[BULK_WRITE])["data"]
	t.check(data.has("YouSuck") and data["YouSuck"] == null,
		"the achievement row cannot be written at all if this is dropped")

	# The control. Without it this suite would pass just as happily if stripping
	# had been removed everywhere, which would change every other route's wire.
	t.test("a route that did not opt out still omits its nulls")
	var control := _kit(t)
	control["http"].routes = {"/v1/player/login": [{"text": '{"player_id":"p-1","access_token":"a","refresh_token":"r"}'}]}
	var auth := FlockAuthProvider.new(control["http"], control["session"], control["events"], control["cache"])
	await t.await_request(auth.register_with_email("a@b.test", "pw", ""))
	t.check(not str(control["http"].bodies.values()[0]).contains("null"),
		"the default convention omits members the caller did not supply")


# ── Numbers ──────────────────────────────────────────────────────────────────

func _numbers(t) -> void:
	t.section("P4 — whole numbers stay whole")

	# Godot parses every JSON number as a float, so a row read back and written
	# again carries 1.0 where the template declares an integer. Measured: the
	# server accepts that and stores the float, silently changing the type of
	# every whole number on the row.
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, null)

	t.test("an integral float is sent as an integer")
	await t.await_request(provider.update_player_data("row-1", {"Stage": 1.0}))
	t.check(str(kit["http"].bodies[BULK_WRITE]).contains("\"Stage\":1"),
		"encoded body was: " + str(kit["http"].bodies[BULK_WRITE]))
	t.check(not str(kit["http"].bodies[BULK_WRITE]).contains("1.0"))

	t.test("nested and listed numbers are normalized too")
	await t.await_request(provider.update_player_data("row-1",
		{"Level": {"Stage": 2.0}, "scores": [3.0, 4.0]}))
	var body: String = kit["http"].bodies[BULK_WRITE]
	t.check(body.contains("\"Stage\":2"), body)
	t.check(body.contains("[3,4]"), body)

	t.test("a single-field write normalizes its value the same way")
	await t.await_request(provider.update_player_data_field("row-1", "Stage", 7.0))
	t.check(str(kit["http"].bodies[KEY_WRITE]).contains("\"value\":7"))

	# The counter-case: a value with a real fractional part is not an integer
	# that Godot happened to widen, and rounding it would change what was written.
	t.test("a genuine fraction is left alone")
	await t.await_request(provider.update_player_data_field("row-1", "Ratio", 2.5))
	t.check(str(kit["http"].bodies[KEY_WRITE]).contains("2.5"))

	t.test("strings, bools and nulls are untouched")
	await t.await_request(provider.update_player_data("row-1",
		{"a": "1.0", "b": true, "c": null}))
	var mixed: Dictionary = _parse(kit["http"].bodies[BULK_WRITE])["data"]
	t.equal(mixed["a"], "1.0", "a numeric-looking string is still a string")
	t.equal(mixed["b"], true)
	t.check(mixed["c"] == null)


# ── Decoding ─────────────────────────────────────────────────────────────────

func _decoding(t) -> void:
	t.section("P4 — decoding")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))

	t.test("a bulk write completes with the row and the boards that refused it")
	var bulk: FlockResult = await t.await_request(provider.update_player_data("row-1", {"test": "v"}))
	t.check(bulk.ok, bulk.error_code())
	var result: FlockCommandResult = bulk.value
	t.equal(result.row.id, "row-1")
	t.check(result.has_refusals())
	t.equal(result.refusals[0].reason, FlockLeaderboardRefusal.REASON_GAIN_LIMIT)
	t.check(not result.was_queued, "this one reached the server")

	t.test("a grant completes with the wallet and no refusals")
	var grant: FlockResult = await t.await_request(provider.add_game_funds("Gold", 25))
	t.check(grant.ok, grant.error_code())
	t.equal((grant.value as FlockCommandResult).row.data.get_int("game_currencies.Gold"), 25)
	t.check(not (grant.value as FlockCommandResult).has_refusals())

	t.test("a body that is not a row is a failure, not an empty result")
	var broken := _kit(t)
	broken["http"].routes = {BULK_WRITE: [{"text": "[]"}]}
	var broken_provider := _provider(broken, null)
	var bad: FlockResult = await t.await_request(broken_provider.update_player_data("row-1", {"a": 1}))
	t.check(not bad.ok)
	t.equal(bad.error_code(), FlockError.INVALID_RESPONSE)


# ── Write-through ────────────────────────────────────────────────────────────

func _write_through(t) -> void:
	t.section("P4 — write-through to the player surface")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var player := _player_of(kit)
	var provider := _provider(kit, player)

	t.test("the row a command answers replaces the one the player surface holds")
	var before: FlockResult = await t.await_request(player.get_data_by_id("row-1"))
	t.equal((before.value as FlockPlayerData).data.get_string("test"), "test")

	await t.await_request(provider.update_player_data_field("row-1", "test", "written"))
	var after: FlockResult = await t.await_request(player.get_data_by_id("row-1"))
	t.equal((after.value as FlockPlayerData).data.get_string("test"), "written",
		"a read after a write must not answer with what the row held before it")

	t.test("evicting a row makes the next read fetch it again")
	var reads: int = kit["http"].count(ROW_ONE)
	player._evict_player_cache_by_row("row-1")
	await t.await_request(player.get_data_by_id("row-1"))
	t.check(kit["http"].count(ROW_ONE) > reads, "the evicted row was still served from memory")

	# The seam is reached by the shop surface too, which hands it the wallet a
	# purchase reports — and that wallet is legitimately absent, arriving as a row
	# with no id. Nothing may be recorded for it: not in memory, and not as a
	# snapshot file keyed on an empty id.
	t.test("a row with no id is not something to record")
	var seam := _kit(t)
	seam["http"].routes = _route_table()
	var seam_player := _player_of(seam)
	var files_before := _files_in(_player_dir()).size()

	seam_player._apply_server_player_data(null)
	seam_player._apply_server_player_data(FlockPlayerData.from_dict({}))

	t.equal(seam_player._try_get_cached_row(""), null,
		"an id-less row must not become a cache entry keyed on nothing")
	t.equal(_files_in(_player_dir()).size(), files_before,
		"and must not reach disk as a snapshot named after an empty id")

	t.test("a single row is never seeded into the walked all-or-nothing map")
	var fresh := _kit(t)
	fresh["http"].routes = _route_table()
	var fresh_player := _player_of(fresh)
	var row := FlockPlayerData.from_dict(_parse(_ROW))
	fresh_player._apply_server_player_data(row)
	var walked: FlockResult = await t.await_request(fresh_player.get_my_data_by_template("tpl-currency"))
	t.check(walked.ok and walked.value != null,
		"seeding one row would make a partial set look complete and hide the rest")
	t.equal((walked.value as FlockPlayerData).id, "wallet-1")


# ── Queueing ─────────────────────────────────────────────────────────────────

func _queueing(t) -> void:
	t.section("P4 — the offline queue")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var player := _player_of(kit)
	var provider := _provider(kit, player)

	# Warm the row so there is something to overlay.
	await t.await_request(player.get_data_by_id("row-1"))
	kit["http"].offline_override = true

	t.test("a write with no reachable server is queued rather than failed")
	var queued: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "test", "offline-1"))
	t.check(queued.ok, "a queued write is a success the caller can act on")
	t.check((queued.value as FlockCommandResult).was_queued)
	t.equal(provider.pending_write_count(), 1)
	t.check(not kit["http"].calls.has(KEY_WRITE), "nothing should have been sent")

	t.test("the queued change is visible to a read that follows it")
	t.equal((queued.value as FlockCommandResult).row.data.get_string("test"), "offline-1")
	var read: FlockResult = await t.await_request(player.get_data_by_id("row-1"))
	t.equal((read.value as FlockPlayerData).data.get_string("test"), "offline-1",
		"a read-after-write must show the player what they just did")

	t.test("queued writes keep the order they were made in")
	await t.await_request(provider.update_player_data_field("row-1", "test", "offline-2"))
	await t.await_request(provider.unlock_achievement("YouRock"))
	t.equal(provider.pending_write_count(), 3)
	t.equal(provider._pending[0].body["value"], "offline-1")
	t.equal(provider._pending[1].body["value"], "offline-2")
	t.equal(provider._pending[2].endpoint_key, "unlock_achievement")

	t.test("two writes to the same field are two writes, not one")
	t.equal(provider._pending.size(), 3,
		"collapsing them would drop a value the game asked to be saved")

	# The point of the queue: it has to survive the process, not just the object.
	t.test("the queue reaches disk and a fresh provider reads it back")
	var reborn := _provider(kit, player)
	t.equal(reborn.pending_write_count(), 3)
	t.equal(reborn._pending[0].body["value"], "offline-1")
	t.equal(reborn._pending[2].endpoint_key, "unlock_achievement")

	t.test("the queue is on disk under the game version and the player")
	var files := _files_in(_queue_dir("p-1"))
	t.equal(files.size(), 1, "expected exactly the pending-writes file, saw " + str(files))

	t.test("clearing the queue empties it in memory and on disk")
	reborn.clear_pending_writes()
	t.equal(reborn.pending_write_count(), 0)
	t.equal(_provider(kit, player).pending_write_count(), 0)

	t.test("clearing the queue takes the discarded values off the rows that showed them")
	var cleared := _kit(t)
	cleared["http"].routes = _route_table()
	var cleared_player := _player_of(cleared)
	var cleared_provider := _provider(cleared, cleared_player)
	await t.await_request(cleared_player.get_data_by_id("row-1"))
	cleared["http"].offline_override = true
	await t.await_request(cleared_provider.update_player_data_field("row-1", "test", "discarded"))
	var shown: FlockResult = await t.await_request(cleared_player.get_data_by_id("row-1"))
	t.equal((shown.value as FlockPlayerData).data.get_string("test"), "discarded", "precondition: the queued value shows")
	cleared_provider.clear_pending_writes()
	cleared["http"].offline_override = false
	var after_clear: FlockResult = await t.await_request(cleared_player.get_data_by_id("row-1"))
	t.equal((after_clear.value as FlockPlayerData).data.get_string("test"), "test",
		"a write that will never be sent must not keep showing as the row's value")


# ── Money ────────────────────────────────────────────────────────────────────

func _money_rule(t) -> void:
	t.section("P4 — money is never queued")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var player := _player_of(kit)
	var provider := _provider(kit, player)

	# Resolved while still reachable, so the failure below is the money rule
	# rather than the wallet lookup failing for want of a network.
	await t.await_request(player.get_my_data_by_template("tpl-currency"))
	kit["http"].offline_override = true

	t.test("granting funds with no reachable server fails")
	var offline: FlockResult = await t.await_request(provider.add_game_funds("Gold", 25))
	t.check(not offline.ok, "a grant must never be promised for later")
	t.equal(offline.error_code(), FlockError.NETWORK_UNREACHABLE)

	t.test("and nothing was queued")
	t.equal(provider.pending_write_count(), 0,
		"a replayed grant may credit a player who was already credited")
	t.check(not kit["http"].calls.has(FUNDS))

	t.test("the other three still queue while it does not")
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	await t.await_request(provider.update_player_data("row-1", {"test": "v"}))
	await t.await_request(provider.unlock_achievement("YouRock"))
	t.equal(provider.pending_write_count(), 3)
	for entry in provider._pending:
		t.check(entry.endpoint_key != "add_game_funds", "money reached the queue")

	t.test("a grant is refused while earlier writes wait, and says to send them first")
	kit["http"].offline_override = false
	var behind: FlockResult = await t.await_request(provider.add_game_funds("Gold", 25))
	t.equal(behind.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(behind.error.hint().contains("flush_pending_writes"), "the fix names the call: " + behind.error.hint())
	t.check(not kit["http"].calls.has(FUNDS), "the grant was not sent ahead of them")
	t.equal(provider.pending_write_count(), 3, "and the waiting writes are untouched")

	t.test("the counter-case: once the waiting writes are sent, the same grant goes")
	var sent_first: FlockResult = await t.await_request(provider.flush_pending_writes())
	t.equal(sent_first.value.sent, 3)
	var granted: FlockResult = await t.await_request(provider.add_game_funds("Gold", 25))
	t.check(granted.ok, "granted (%s)" % [granted.error_code()])
	t.check(kit["http"].calls.has(FUNDS))


# ── Flushing ─────────────────────────────────────────────────────────────────

func _flushing(t) -> void:
	t.section("P4 — flushing")

	# ── everything deliverable ──
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "a"))
	await t.await_request(provider.update_player_data_field("row-1", "test", "b"))
	kit["http"].offline_override = false

	t.test("a flush delivers every queued write, oldest first")
	var flushed: FlockResult = await t.await_request(provider.flush_pending_writes())
	t.check(flushed.ok)
	t.equal(flushed.value.sent, 2)
	t.equal(flushed.value.refused, 0)
	t.equal(provider.pending_write_count(), 0)
	t.equal(_parse(kit["http"].bodies[KEY_WRITE])["value"], "b", "the last one sent was the newest")

	t.test("a flush with an empty queue is a no-op")
	t.equal((await t.await_request(provider.flush_pending_writes())).value.sent, 0)

	# ── halting ──
	var halt := _kit(t)
	halt["http"].routes = _route_table()
	var halt_provider := _provider(halt, _player_of(halt))
	halt["http"].offline_override = true
	await t.await_request(halt_provider.update_player_data_field("row-1", "test", "first"))
	await t.await_request(halt_provider.update_player_data("row-1", {"test": "second"}))
	halt["http"].offline_override = false
	halt["http"].routes[KEY_WRITE] = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]

	t.test("a flush stops at a write the server never answered, keeping the order")
	var halted: FlockResult = await t.await_request(halt_provider.flush_pending_writes())
	t.equal(halted.value.sent, 0)
	t.equal(halted.value.refused, 0, "kept, not dropped")
	t.equal(halt_provider.pending_write_count(), 2, "nothing may be dropped or reordered")
	t.equal(halt_provider._pending[0].endpoint_key, "update_player_data_key")
	t.check(not halt["http"].calls.has(BULK_WRITE),
		"the second write must not overtake the first")

	# ── dropping ──
	var drop := _kit(t)
	drop["http"].routes = _route_table()
	var drop_player := _player_of(drop)
	var drop_provider := _provider(drop, drop_player)
	await t.await_request(drop_player.get_data_by_id("row-1"))
	drop["http"].offline_override = true
	await t.await_request(drop_provider.update_player_data_field("row-1", "test", "doomed"))
	await t.await_request(drop_provider.unlock_achievement("YouRock"))
	drop["http"].offline_override = false
	# Measured: an unknown field answers 422 game_command.template_validation_failed.
	drop["http"].routes[KEY_WRITE] = [{"status": 422, "text": _VALIDATION_ERROR}]

	t.test("a write the server refused is dropped so it cannot block the queue")
	var dropped: FlockResult = await t.await_request(drop_provider.flush_pending_writes())
	t.equal(dropped.value.sent, 1, "the refused one was not delivered; the one behind it was")
	t.equal(dropped.value.refused, 1)
	t.check(dropped.value.first_refusal.contains("Update player data field")
		and dropped.value.first_refusal.contains("422"), "and says which write went, and why: %s"
		% [dropped.value.first_refusal])
	t.equal(drop_provider.pending_write_count(), 0)
	t.check(drop["http"].calls.has(ACHIEVEMENT), "the queue kept moving past the rejection")

	t.test("the optimistic value a refused write showed is evicted")
	var refetched: int = drop["http"].count(ROW_ONE)
	await t.await_request(drop_player.get_data_by_id("row-1"))
	t.check(drop["http"].count(ROW_ONE) > refetched,
		"a value the server refused must not keep being served from memory")


# ── Write order ──────────────────────────────────────────────────────────────

func _write_order(t) -> void:
	t.section("P4 — a write never overtakes the ones queued before it")

	# Queued offline, then a replay the server answers 503: it stays queued.
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "Level", "level-5"))
	kit["http"].offline_override = false
	kit["http"].routes[KEY_WRITE] = [{"status": 503, "text": '{"detail":"busy"}'}]
	await t.await_request(provider.flush_pending_writes())

	t.test("a write made while an earlier one is still queued is queued behind it")
	t.equal(provider.pending_write_count(), 1, "precondition: the 503 kept the first write")
	kit["http"].routes[KEY_WRITE] = [{"text": _KEY_RESPONSE}]
	kit["http"].sent.clear()
	var later: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "Level", "level-6"))
	t.check(later.ok and (later.value as FlockCommandResult).was_queued,
		"sent at once it lands first, and the older value replayed after it overwrites it")
	await _until_queue_settles(t, provider)
	t.equal(_values_sent(kit, KEY_WRITE), ["level-5", "level-6"], "both go out, oldest first")
	t.equal(provider.pending_write_count(), 0)

	t.test("a write made while a replay is in flight waits for it too")
	var mid := _kit(t)
	mid["http"].routes = _route_table()
	var mid_provider := _provider(mid, _player_of(mid))
	mid["http"].offline_override = true
	await t.await_request(mid_provider.update_player_data_field("row-1", "test", "first"))
	mid["http"].offline_override = false
	mid["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}]
	var replaying := mid_provider.flush_pending_writes()
	await t.settle()
	mid["http"].routes[KEY_WRITE] = [{"text": _KEY_RESPONSE}]
	var during: FlockResult = await t.await_request(mid_provider.update_player_data_field("row-1", "test", "second"))
	t.check(during.ok and (during.value as FlockCommandResult).was_queued)
	t.equal(mid["http"].count(KEY_WRITE), 1, "only the replay's write may be out")
	t.test("a flush asked for while one runs joins it, with a handle of its own")
	var joined := mid_provider.flush_pending_writes()
	var given_up := mid_provider.flush_pending_writes()
	given_up.cancel()
	mid["http"].release()
	t.equal((await t.await_request(replaying)).value.sent, 2, "the running replay delivers the new write after its own")
	t.equal((await t.await_request(joined)).value.sent, 2, "the one that joined reads the replay that happened")
	t.equal((await t.await_request(given_up)).error_code(), FlockError.CANCELLED,
		"cancelling one caller's handle ends only that handle")
	t.equal(_values_sent(mid, KEY_WRITE), ["first", "second"])

	t.test("the player provider's writes reach its command provider")
	var through := _kit(t)
	through["http"].routes = _route_table()
	var through_player := _player_of(through)
	var written: FlockResult = await t.await_request(through_player.update_player_data_field("row-1", "test", "via player"))
	t.check(written.ok and written.value is FlockCommandResult, _describe_result(written))
	t.equal(_parse(through["http"].bodies[KEY_WRITE])["value"], "via player")
	t.equal(through_player.pending_write_count(), 0)

	# The counter-case: nothing queued and a server to reach is a live write.
	t.test("with nothing queued, a write is sent at once")
	var clear := _kit(t)
	clear["http"].routes = _route_table()
	var clear_provider := _provider(clear, _player_of(clear))
	var live: FlockResult = await t.await_request(clear_provider.update_player_data_field("row-1", "test", "now"))
	t.check(live.ok and not (live.value as FlockCommandResult).was_queued)
	t.equal(clear["http"].count(KEY_WRITE), 1)
	t.equal(clear_provider.pending_write_count(), 0)


## A write the transport retries must not land after a newer one and overwrite it.
func _one_live_write_at_a_time(t) -> void:
	t.section("P4 — a player's live writes go out one at a time")

	t.test("a write made while an earlier one is retried goes out after it, and a cancelled one never")
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].routes[KEY_WRITE] = [{"held": true, "status": 503, "text": '{"detail":"busy"}'},
		{"text": _KEY_RESPONSE}]
	var first := provider.update_player_data_field("row-1", "Level", "level-5")
	await t.settle()
	var second := provider.update_player_data_field("row-1", "Level", "level-6")
	var given_up := provider.update_player_data("row-1", {"Level": "level-7"})
	given_up.cancel()
	await t.settle()
	t.equal(kit["http"].count(KEY_WRITE) + kit["http"].count(BULK_WRITE), 1, "only the first write is out")
	kit["http"].release()
	var newest: FlockResult = await t.await_request(second)
	t.check((await t.await_request(first)).ok, "the first write is answered once retried")
	t.check(newest.ok and not (newest.value as FlockCommandResult).was_queued, _describe_result(newest))
	t.equal(_values_sent(kit, KEY_WRITE), ["level-5", "level-5", "level-6"],
		"the retried older write is sent before the newer one, never after it")
	for _frame in 5:
		await t.settle()
	t.equal(kit["http"].count(BULK_WRITE), 0, "the write cancelled while it waited is never sent")

	t.test("a write made offline is on the device at once, after the one that waited, and both go out after the live one")
	var dropping := _kit(t)
	dropping["http"].routes = _route_table()
	var dropping_provider := _provider(dropping, _player_of(dropping))
	dropping["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}, {"text": _KEY_RESPONSE}]
	var live := dropping_provider.update_player_data_field("row-1", "Level", "live")
	await t.settle()
	var waited := dropping_provider.update_player_data_field("row-1", "Level", "waited")
	t.equal(dropping_provider.pending_write_count(), 0, "precondition: online, the second waits its turn")
	dropping["http"].offline_override = true
	var offline := dropping_provider.update_player_data_field("row-1", "Level", "offline")
	t.check(not live.is_done(), "precondition: the first is still being sent")
	t.equal(dropping_provider.pending_write_count(), 2)
	t.equal(_provider(dropping, _player_of(dropping)).pending_write_count(), 2, "a relaunch finds both on the device")
	t.check((await t.await_request(waited)).value.was_queued)
	t.check((await t.await_request(offline)).value.was_queued)
	dropping["http"].offline_override = false
	var flushing := dropping_provider.flush_pending_writes()
	var after := dropping_provider.update_player_data_field("row-1", "Level", "after")
	await t.settle()
	t.equal(dropping["http"].count(KEY_WRITE), 1, "the queue waits for the write still being sent")
	dropping["http"].release()
	t.check((await t.await_request(live)).ok)
	t.equal((await t.await_request(flushing)).value.sent, 3)
	t.check((await t.await_request(after)).ok)
	t.equal(_values_sent(dropping, KEY_WRITE), ["live", "waited", "offline", "after"])
	t.equal(dropping_provider.pending_write_count(), 0)

	t.test("the answer to an older write does not hide a newer one that was queued")
	var hiding := _kit(t)
	hiding["http"].routes = _route_table()
	var hiding_player := _player_of(hiding)
	var hiding_provider := _provider(hiding, hiding_player)
	hiding["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}]
	var older := hiding_provider.update_player_data_field("row-1", "Level", "live")
	await t.settle()
	hiding["http"].offline_override = true
	hiding_provider.update_player_data_field("row-1", "Level", "queued")
	hiding["http"].release()
	t.check((await t.await_request(older)).ok)
	t.equal(str(hiding_player._try_get_cached_row("row-1").data.get_value("Level")), "queued")

	t.test("a write made after the queue is cleared goes out after the queued one still being sent again")
	var cleared := _kit(t)
	cleared["http"].routes = _route_table()
	var cleared_provider := _provider(cleared, _player_of(cleared))
	cleared["http"].offline_override = true
	await t.await_request(cleared_provider.update_player_data_field("row-1", "Level", "old"))
	cleared["http"].offline_override = false
	cleared["http"].routes[KEY_WRITE] = [{"held": true, "status": 503, "text": '{"detail":"busy"}'}, {"text": _KEY_RESPONSE}]
	var replay := cleared_provider.flush_pending_writes()
	await t.settle()
	cleared_provider.clear_pending_writes()
	var fresh := cleared_provider.update_player_data_field("row-1", "Level", "new")
	cleared["http"].release()
	await t.await_request(replay)
	await t.await_request(fresh)
	await _until_queue_settles(t, cleared_provider)
	t.equal(_values_sent(cleared, KEY_WRITE), ["old", "old", "new"])
	t.equal(cleared_provider.pending_write_count(), 0)

	t.test("a queued write shows while the one before it is taken and it is not")
	var behind := _kit(t)
	behind["http"].routes = _route_table()
	var behind_player := _player_of(behind)
	var behind_provider := _provider(behind, behind_player)
	await t.await_request(behind_provider.update_player_data_field("row-1", "Level", "first"))
	behind["http"].offline_override = true
	behind_provider.update_player_data_field("row-1", "Level", "older")
	behind_provider.update_player_data_field("row-1", "Level", "newer")
	behind["http"].offline_override = false
	behind["http"].routes[KEY_WRITE] = [{"text": _KEY_RESPONSE}, {"status": 401, "text": "{}"}]
	await t.await_request(behind_provider.flush_pending_writes())
	t.equal(behind_provider.pending_write_count(), 1, "precondition: the newer one is still queued")
	t.equal(str(behind_player._try_get_cached_row("row-1").data.get_value("Level")), "newer")

	t.test("a player's write waits for their older one also when someone else played between")
	var between := _kit(t)
	between["http"].routes = _route_table()
	var between_provider := _provider(between, _player_of(between))
	between["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}, {"text": _KEY_RESPONSE}]
	between_provider.update_player_data_field("row-1", "Level", "p1-old")
	await t.settle()
	between["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
	await t.await_request(between_provider.update_player_data_field("row-2", "Level", "p2"))
	between["session"].adopt({"player_id": "p-1", "access_token": "access-p1", "refresh_token": "r1"}, "email")
	var newer_of_the_first := between_provider.update_player_data_field("row-1", "Level", "p1-new")
	await t.settle()
	t.equal(_values_sent(between, KEY_WRITE), ["p1-old", "p2"], "the first player's new write waits")
	between["http"].release()
	t.check((await t.await_request(newer_of_the_first)).ok)
	t.equal(_values_sent(between, KEY_WRITE), ["p1-old", "p2", "p1-new"])

	t.test("the next player's queue does not wait for the last player's queue")
	var two := _kit(t)
	two["http"].routes = _route_table()
	var two_provider := _provider(two, _player_of(two))
	two["http"].offline_override = true
	two_provider.update_player_data_field("row-1", "Level", "p1")
	two["http"].offline_override = false
	two["http"].routes[KEY_WRITE] = [{"held": true, "status": 401, "text": "{}"}, {"text": _KEY_RESPONSE}]
	two_provider.flush_pending_writes()
	await t.settle()
	two["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
	two["http"].offline_override = true
	two_provider.update_player_data_field("row-2", "Level", "p2")
	two["http"].offline_override = false
	t.equal((await t.await_request(two_provider.flush_pending_writes())).value.sent, 1)
	t.equal(_values_sent(two, KEY_WRITE), ["p1", "p2"])
	two["session"].adopt({"player_id": "p-1", "access_token": "access-p1", "refresh_token": "r1"}, "email")
	two["http"].release()
	await _until_queue_settles(t, two_provider)
	t.equal(two_provider.pending_write_count(), 0)
	t.equal(_values_sent(two, KEY_WRITE), ["p1", "p2", "p1"])

	t.test("a queue whose replay stopped after its player signed in again is sent by itself")
	var again := _kit(t)
	again["http"].routes = _route_table()
	var again_provider := _provider(again, _player_of(again))
	again["http"].offline_override = true
	again_provider.update_player_data_field("row-1", "Level", "kept")
	again["http"].offline_override = false
	again["http"].routes[KEY_WRITE] = [{"held": true, "status": 401, "text": "{}"}, {"text": _KEY_RESPONSE}]
	again_provider.flush_pending_writes()
	await t.settle()
	again["session"].adopt({"player_id": "p-1", "access_token": "access-new", "refresh_token": "r1"}, "email")
	again["http"].release()
	await _until_queue_settles(t, again_provider)
	t.equal(again_provider.pending_write_count(), 0)

	t.test("many writes waiting when the player signs out are all answered")
	var many := _kit(t)
	many["http"].routes = _route_table()
	var many_provider := _provider(many, _player_of(many))
	many["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}]
	var all: Array[FlockRequest] = []
	for index in 2000:
		all.append(many_provider.update_player_data_field("row-1", "Level", "x"))
	await t.settle()
	many["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
	many["http"].release()
	await t.await_request(all[-1])
	t.check(all.all(func(request: FlockRequest) -> bool: return request.is_done()))
	t.equal(many["http"].count(KEY_WRITE), 1)

	t.test("the next player's queue does not wait for the last player's write")
	var next_up := _kit(t)
	next_up["http"].routes = _route_table()
	var next_provider := _provider(next_up, _player_of(next_up))
	next_up["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}, {"text": _KEY_RESPONSE}]
	next_provider.update_player_data_field("row-1", "Level", "p1-live")
	await t.settle()
	next_up["http"].offline_override = true
	next_provider.update_player_data_field("row-1", "Level", "p1-queued")
	next_up["http"].offline_override = false
	next_provider.flush_pending_writes()
	next_up["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
	next_up["http"].offline_override = true
	next_provider.update_player_data_field("row-2", "Level", "p2-queued")
	next_up["http"].offline_override = false
	t.equal((await t.await_request(next_provider.flush_pending_writes())).value.sent, 1)
	t.equal(_values_sent(next_up, KEY_WRITE), ["p1-live", "p2-queued"])
	next_up["http"].release()
	await t.settle()

	t.test("a waiting write is on the device as soon as the connection drops, a cancelled one is not")
	var lost := _kit(t)
	lost["http"].routes = _route_table()
	var lost_provider := _provider(lost, _player_of(lost))
	lost["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}, {"text": _KEY_RESPONSE}]
	lost_provider.update_player_data_field("row-1", "Level", "live")
	await t.settle()
	lost_provider.update_player_data_field("row-1", "Level", "waited")
	lost_provider.update_player_data_field("row-1", "Level", "cancelled").cancel()
	lost["http"].offline_override = true
	lost_provider._on_offline_changed(true)
	t.equal(lost_provider.pending_write_count(), 1)

	t.test("a write still waiting when its player changes is not sent as the next player")
	var switching := _kit(t)
	switching["http"].routes = _route_table()
	var switching_provider := _provider(switching, _player_of(switching))
	switching["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}, {"text": _KEY_RESPONSE}]
	switching_provider.update_player_data_field("row-1", "Level", "p1-first")
	await t.settle()
	var waiting := switching_provider.update_player_data_field("row-1", "Level", "p1-second")
	switching["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
	switching["http"].release()
	t.equal((await t.await_request(waiting)).error_code(), FlockError.CANCELLED)
	t.equal(_values_sent(switching, KEY_WRITE), ["p1-first"])


# ── Token renewal ────────────────────────────────────────────────────────────

func _token_renewal(t) -> void:
	t.section("P4 — an expired token is renewed and the write sent once more")

	# The routes check a token that is sent, and the transport always sends one.
	t.test("a write refused for an expired token is renewed and sent again")
	var kit := _kit(t)
	kit["http"].routes = _route_table()
	kit["http"].routes[KEY_WRITE] = [{"status": 401, "text": _EXPIRED}, {"text": _KEY_RESPONSE}]
	kit["http"].routes[REFRESH] = [{"text": _RENEWED}]
	var provider := _provider(kit, _player_of(kit))
	var renewed: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	t.check(renewed.ok, "" if renewed.ok else str(renewed.error))
	t.equal(kit["http"].count(KEY_WRITE), 2, "one refused write, one after the renewal")
	t.equal(kit["http"].count(REFRESH), 1)

	t.test("a refused renewal answers the token's refusal, and the write went out once")
	var refused := _kit(t)
	refused["http"].routes = _route_table()
	refused["http"].routes[KEY_WRITE] = [{"status": 401, "text": _EXPIRED}]
	refused["http"].routes[REFRESH] = [{"status": 401, "text": _REFRESH_REJECTED}]
	var refused_provider := _provider(refused, _player_of(refused))
	var answer: FlockResult = await t.await_request(refused_provider.update_player_data_field("row-1", "test", "v"))
	t.equal(answer.error_code(), "player.expired_token")
	t.equal(refused["http"].count(KEY_WRITE), 1)
	t.equal(refused["http"].count(REFRESH), 1)

	# The token is checked before the route does anything, so this refusal is the one
	# a grant is known not to have been applied under.
	t.test("a grant refused for an expired token is renewed and sent once more")
	var money := _kit(t)
	money["http"].routes = _route_table()
	money["http"].routes[FUNDS] = [{"status": 401, "text": _EXPIRED}, {"text": _FUNDS_RESPONSE}]
	money["http"].routes[REFRESH] = [{"text": _RENEWED}]
	var money_provider := _provider(money, _player_of(money))
	var grant: FlockResult = await t.await_request(money_provider.add_game_funds("Gold", 25))
	t.check(grant.ok, "" if grant.ok else str(grant.error))
	t.equal(money["http"].count(FUNDS), 2, "one refused grant, one after the renewal")
	t.equal(money["http"].count(REFRESH), 1)

	t.test("a grant whose renewal is refused answers the token's refusal, sent once")
	var stale := _kit(t)
	stale["http"].routes = _route_table()
	stale["http"].routes[FUNDS] = [{"status": 401, "text": _EXPIRED}, {"text": _FUNDS_RESPONSE}]
	stale["http"].routes[REFRESH] = [{"status": 401, "text": _REFRESH_REJECTED}]
	var stale_provider := _provider(stale, _player_of(stale))
	var refused_grant: FlockResult = await t.await_request(stale_provider.add_game_funds("Gold", 25))
	t.equal(refused_grant.error_code(), "player.expired_token")
	t.equal(stale["http"].count(FUNDS), 1)
	t.equal(stale["http"].count(REFRESH), 1)

	t.test("a grant that fails any other way is sent once and never renewed for")
	var other_failures := [
		["a server failure", {"status": 500, "text": "{}"}],
		["a timeout", {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}],
		["an unreadable token", {"status": 401, "text": _INVALID_TOKEN}],
	]
	for failure in other_failures:
		var once := _kit(t)
		once["http"].routes = _route_table()
		once["http"].routes[FUNDS] = [failure[1], {"text": _FUNDS_RESPONSE}]
		once["http"].routes[REFRESH] = [{"text": _RENEWED}]
		var once_provider := _provider(once, _player_of(once))
		var failed: FlockResult = await t.await_request(once_provider.add_game_funds("Gold", 25))
		t.check(not failed.ok, "%s: answered as it came" % [failure[0]])
		t.equal(once["http"].count(FUNDS), 1, "%s: a grant that may have landed is not sent again" % [failure[0]])
		t.equal(once["http"].count(REFRESH), 0, "%s: no renewal" % [failure[0]])

	for failure in [["a timeout", {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}, FlockError.TIMEOUT],
			["a server failure", {"status": 503, "text": "{}"}, FlockError.SERVER_ERROR],
			["an unreadable answer", {"status": 200, "text": "<html>sign in</html>"}, FlockError.INVALID_RESPONSE]]:
		t.test("a grant meeting %s says the outcome is unknown and drops the cached wallet" % [failure[0]])
		var unknown := _kit(t)
		unknown["http"].routes = _route_table()
		unknown["http"].routes[FUNDS] = [failure[1]]
		var unknown_player := _player_of(unknown)
		var unknown_provider := _provider(unknown, unknown_player)
		var lost: FlockResult = await t.await_request(unknown_provider.add_game_funds("Gold", 25))
		t.equal(lost.error_code(), failure[2])
		t.equal(lost.error.hint(), FlockCommandProvider._FIX_GRANT_OUTCOME_UNKNOWN)
		t.check(lost.error.hint().contains("`Flock.player.get_wallet()`"),
			"the fix names the read a game makes")
		t.equal(unknown["http"].count(FUNDS), 1, "and it was not sent again")
		var reads: int = unknown["http"].count(ROWS)
		await t.await_request(unknown_player.get_my_data_by_tag("currency"))
		t.equal(unknown["http"].count(ROWS) - reads, 1, "the wallet read next comes from the server")

	t.test("the counter-case: a grant the server refused keeps its own fix and the cached wallet")
	var no_grant := _kit(t)
	no_grant["http"].routes = _route_table()
	no_grant["http"].routes[FUNDS] = [{"status": 422, "text": _VALIDATION_ERROR}]
	var no_grant_player := _player_of(no_grant)
	var refused_funds: FlockResult = await t.await_request(
		_provider(no_grant, no_grant_player).add_game_funds("Gold", 25))
	t.equal(refused_funds.error.hint(), FlockErrorHints.for_failure(refused_funds.error))
	t.check(refused_funds.error.hint() != FlockCommandProvider._FIX_GRANT_OUTCOME_UNKNOWN)
	var kept_reads: int = no_grant["http"].count(ROWS)
	await t.await_request(no_grant_player.get_my_data_by_tag("currency"))
	t.equal(no_grant["http"].count(ROWS), kept_reads, "nothing moved, so the wallet stays cached")

	for cancelled in [true, false]:
		t.test("a grant %s while its renewal is held is %s" % [
			["not cancelled", "cancelled"][int(cancelled)],
			["sent again once", "not sent again"][int(cancelled)]])
		var held := _kit(t)
		held["http"].routes = _route_table()
		held["http"].routes[FUNDS] = [{"status": 401, "text": _EXPIRED}, {"text": _FUNDS_RESPONSE}]
		held["http"].routes[REFRESH] = [{"held": true, "text": _RENEWED}]
		var granting := _provider(held, _player_of(held)).add_game_funds("Gold", 25)
		for _frame in 20:
			if held["http"].count(REFRESH) > 0:
				break
			await t.settle()
		t.equal(held["http"].count(REFRESH), 1, "the precondition: the renewal is on its way")
		if cancelled:
			granting.cancel()
		held["http"].release()
		await t.await_request(granting)
		await t.settle()
		await t.settle()
		t.equal(held["http"].count(FUNDS), 1 if cancelled else 2,
			"funds are never granted for a call the game was told was cancelled")

	for cancelled in [true, false]:
		t.test("a grant %s while its wallet is read is %s" % [
			["not cancelled", "cancelled"][int(cancelled)], ["sent", "not sent"][int(cancelled)]])
		var reading := _kit(t)
		reading["http"].routes = _route_table()
		reading["http"].routes[ROWS] = [{"held": true, "text": _PAGE}]
		var waiting := _provider(reading, _player_of(reading)).add_game_funds("Gold", 25)
		for _frame in 20:
			if reading["http"].count(ROWS) > 0:
				break
			await t.settle()
		if cancelled:
			waiting.cancel()
		reading["http"].release()
		await t.await_request(waiting)
		for _frame in 5:
			await t.settle()
		t.equal(reading["http"].count(FUNDS), 0 if cancelled else 1)

	for kind in ["write", "achievement"]:
		for cancelled in [true, false]:
			t.test("%s %s while its renewal is held is %s" % [{"write": "a write", "achievement": "an achievement"}[kind],
				["not cancelled", "cancelled"][int(cancelled)],
				["sent again once", "not sent again"][int(cancelled)]])
			var renewing := _kit(t)
			var route := KEY_WRITE if kind == "write" else ACHIEVEMENT
			renewing["http"].routes = _route_table()
			renewing["http"].routes[route] = [{"status": 401, "text": _EXPIRED},
				{"text": _KEY_RESPONSE if kind == "write" else _ACH_RESPONSE}]
			renewing["http"].routes[REFRESH] = [{"held": true, "text": _RENEWED}]
			var renewing_provider := _provider(renewing, _player_of(renewing))
			var sending := renewing_provider.update_player_data_field("row-1", "test", "v") if kind == "write" \
				else renewing_provider.unlock_achievement("YouRock")
			for _frame in 20:
				if renewing["http"].count(REFRESH) > 0:
					break
				await t.settle()
			t.equal(renewing["http"].count(REFRESH), 1, "the precondition: the renewal is on its way")
			if cancelled:
				sending.cancel()
			renewing["http"].release()
			await t.await_request(sending)
			for _frame in 3:
				await t.settle()
			t.equal(renewing["http"].count(route), 1 if cancelled else 2,
				"nothing is sent for a call the game was told was cancelled")

	for cancelled in [true, false]:
		t.test("an achievement %s while its row is read is %s" % [
			["not cancelled", "cancelled"][int(cancelled)], ["sent", "not sent"][int(cancelled)]])
		var row_read := _kit(t)
		row_read["http"].routes = _route_table()
		row_read["http"].routes[ROWS] = [{"held": true, "text": _PAGE}]
		var unlocking := _provider(row_read, _player_of(row_read)).unlock_achievement("YouRock")
		for _frame in 20:
			if row_read["http"].count(ROWS) > 0:
				break
			await t.settle()
		if cancelled:
			unlocking.cancel()
		row_read["http"].release()
		await t.await_request(unlocking)
		for _frame in 5:
			await t.settle()
		t.equal(row_read["http"].count(ACHIEVEMENT), 0 if cancelled else 1)

	t.test("a queued write whose replay is refused for the token keeps its attempt count")
	var queued := _kit(t)
	queued["http"].routes = _route_table()
	var queued_provider := _provider(queued, _player_of(queued))
	queued["http"].offline_override = true
	await t.await_request(queued_provider.update_player_data_field("row-1", "test", "v"))
	queued["http"].offline_override = false
	queued["http"].routes[KEY_WRITE] = [{"status": 401, "text": _EXPIRED}]
	queued["http"].routes[REFRESH] = [{"status": 401, "text": _REFRESH_REJECTED}]
	await t.await_request(queued_provider.flush_pending_writes())
	queued["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	t.equal(queued_provider.pending_write_count(), 1, "the write is kept for the next sign-in")
	t.equal(queued_provider._pending[0].attempts, 0,
		"a sign-in that ended is not the server refusing the write, and must not spend its budget")


## The transport holds a call beyond its connection limit until a slot frees, and the
## game holds a handle of its own for the call, not the transport's.
func _waiting_for_a_connection(t) -> void:
	t.section("P4 — a command cancelled while it waits for a connection is not sent")

	for kind in ["grant", "write"]:
		for cancelled in [true, false]:
			t.test("a %s %s while it waits for a free connection is %s" % [kind,
				["not cancelled", "cancelled"][int(cancelled)], ["sent", "not sent"][int(cancelled)]])
			var kit := _kit(t)
			kit["http"].routes = _route_table()
			var player := _player_of(kit)
			var provider := _provider(kit, player)
			# The wallet is read now, so the grant needs no read of its own.
			await t.await_request(player.get_my_data_by_tag("currency"))
			kit["http"].max_concurrent_requests = 1
			kit["http"].routes[ROW_ONE] = [{"held": true, "text": _ENVELOPED_ROW}]
			var occupying: FlockRequest = kit["http"].send("get_player_data", null, {"player_data_id": "row-1"})
			var asking := provider.add_game_funds("Gold", 25) if kind == "grant" \
				else provider.update_player_data_field("row-1", "test", "v")
			t.equal(kit["http"].queued_count(), 1, "the precondition: it waits for the only connection")
			if cancelled:
				asking.cancel()
			kit["http"].release()
			await t.await_request(occupying)
			for _frame in 5:
				await t.settle()
			t.equal(kit["http"].count(FUNDS if kind == "grant" else KEY_WRITE), 0 if cancelled else 1,
				"nothing is sent for a call the game was told was cancelled")


## A grant or achievement reads the player's rows first; the player can change before
## that read answers.
func _player_change_during_row_read(t) -> void:
	t.section("P4 — a command goes out for the player it was asked for")

	for kind in ["a grant", "an achievement", "an achievement made offline"]:
		for switched in [true, false]:
			t.test("%s whose player %s while the row is read is %s" % [kind,
				["stays", "changes"][int(switched)], ["sent for them", "not sent at all"][int(switched)]])
			var kit := _kit(t)
			kit["http"].routes = _route_table()
			kit["http"].routes[ROWS] = [{"held": true, "text": _PAGE}]
			var provider := _provider(kit, _player_of(kit))
			var asking := provider.add_game_funds("Gold", 25) if kind == "a grant" \
				else provider.unlock_achievement("YouRock")
			for _frame in 20:
				if kit["http"].count(ROWS) > 0:
					break
				await t.settle()
			if switched:
				kit["session"].adopt({"player_id": "p-2", "access_token": "access-p2", "refresh_token": "r2"}, "email")
			if kind == "an achievement made offline":
				kit["http"].offline_override = true
			kit["http"].release()
			var answer: FlockResult = await t.await_request(asking)
			for _frame in 5:
				await t.settle()
			var sent_or_queued: int = kit["http"].count(FUNDS if kind == "a grant" else ACHIEVEMENT) \
				+ provider.pending_write_count()
			if switched:
				t.equal(answer.error_code(), FlockError.CANCELLED)
				t.equal(sent_or_queued, 0, "the first player's command went out, or was queued, as the second")
			else:
				t.check(answer.ok, _describe_result(answer))
				t.equal(sent_or_queued, 1, "the command went out, or was queued, once for its own player")


# ── The classifier ───────────────────────────────────────────────────────────

func _classifier(t) -> void:
	t.section("P4 — what counts as a refusal")

	# The invariant this exists for: an unreadable response says nothing about
	# whether the server applied the write. Judged permanent, it discards a
	# change the server may never have seen.
	t.test("an unreadable response is not a refusal")
	t.check(not FlockCommandProvider._is_permanent_failure(
		FlockError.make(FlockError.INVALID_RESPONSE, "captive portal HTML", 200)),
		"a portal answering HTML with a 200 arrives exactly like this")

	t.test("401 is not a refusal — it clears on the next sign-in")
	t.check(not FlockCommandProvider._is_permanent_failure(FlockError.from_status(401)))

	t.test("a bare 403 is not a refusal — nothing says the backend saw it")
	t.check(not FlockCommandProvider._is_permanent_failure(FlockError.from_status(403)))

	t.test("a coded 403 is the backend refusing")
	t.check(FlockCommandProvider._is_permanent_failure(
		FlockError.make("player.forbidden", "no", 403)))

	t.test("a permanent 4xx is a refusal")
	for status in [400, 409, 422]:
		t.check(FlockCommandProvider._is_permanent_failure(FlockError.from_status(status)),
			"HTTP %d will never succeed on a replay" % [status])
	t.check(FlockCommandProvider._is_permanent_failure(
		FlockError.make("player_data.not_found", "no such row", 404)),
		"a 404 Flock answered with its own code is about the write")

	t.test("a refusal of the game's setup is not a refusal of the write")
	# A build shipped with another game's version, a wrong key, or an address no
	# Flock route answers refuses every write alike; dropping the queue for it would
	# lose a player's offline writes to a typo the next build fixes.
	for setup in [
		FlockError.make("game_version.game_version_not_found", "Game version not found", 404),
		FlockError.make("game.invalid_api_key", "Invalid API key", 403),
		FlockError.from_status(404),
	]:
		t.check(not FlockCommandProvider._is_permanent_failure(setup), "%s keeps the write" % setup.code)

	t.test("the two retryable 4xx and every 5xx are not refusals")
	for status in [408, 429, 500, 503]:
		t.check(not FlockCommandProvider._is_permanent_failure(FlockError.from_status(status)),
			"HTTP %d may succeed later" % [status])

	t.test("a failure that never reached the server is not a refusal")
	t.check(not FlockCommandProvider._is_permanent_failure(
		FlockError.make(FlockError.NETWORK_UNREACHABLE, "no route")))
	t.check(not FlockCommandProvider._is_permanent_failure(
		FlockError.make(FlockError.TIMEOUT, "timed out")))
	t.check(not FlockCommandProvider._is_permanent_failure(null))


# ── The attempt budget ───────────────────────────────────────────────────────

func _budget(t) -> void:
	t.section("P4 — the replay budget")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	kit["http"].offline_override = false

	# The premise, re-measured for this engine rather than borrowed: the offline
	# latch lapses every 30 seconds and a flush fires on that edge, so a game
	# left open with no network retries on its own. Counting those would aim the
	# backstop at exactly the case it exists to protect.
	t.test("a failure the server never answered does not spend budget")
	kit["http"].routes[KEY_WRITE] = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]
	for i in 3:
		await t.await_request(provider.flush_pending_writes())
	t.equal(provider._pending.size(), 1)
	t.equal(provider._pending[0].attempts, 0,
		"a plane journey would otherwise discard the player's change")

	t.test("a failure the server did answer, and that will not pass on its own, does spend budget")
	# Not a refusal of the write (an address the server does not have), so the classifier
	# keeps it: the budget is all that stops it holding up the queue forever.
	kit["http"].routes[KEY_WRITE] = [{"status": 404, "text": ""}]
	await t.await_request(provider.flush_pending_writes())
	t.equal(provider._pending[0].attempts, 1)
	await t.await_request(provider.flush_pending_writes())
	t.equal(provider._pending[0].attempts, 2)

	t.test("the count survives a relaunch, or it bounds nothing")
	var relaunched := _provider(kit, null)
	t.equal(relaunched.pending_write_count(), 1)
	t.equal(relaunched._pending[0].attempts, 2)

	t.test("a write that never becomes deliverable is eventually dropped")
	provider._pending[0].attempts = FlockCommandProvider._MAX_REPLAY_ATTEMPTS - 1
	await t.await_request(provider.flush_pending_writes())
	t.equal(provider.pending_write_count(), 0,
		"one verdict the classifier got wrong must not wedge the queue forever")

	t.test("a refused key or game version spends none of a queued write's budget, and it is sent once fixed")
	var setup := _kit(t)
	setup["http"].routes = _route_table()
	var setup_provider := _provider(setup, _player_of(setup))
	setup["http"].offline_override = true
	await t.await_request(setup_provider.update_player_data_field("row-1", "test", "kept"))
	setup["http"].offline_override = false
	# One try left: a refusal that spent it would drop the write.
	setup_provider._pending[0].attempts = FlockCommandProvider._MAX_REPLAY_ATTEMPTS - 1
	for code in ["game_version.game_version_not_found", "game.game_not_found"]:
		setup["http"].routes[KEY_WRITE] = [{"status": 404,
			"text": '{"detail":{"code":"%s","message":"not found"}}' % [code]}]
		for i in 2:
			var refused: FlockFlushResult = (await t.await_request(setup_provider.flush_pending_writes())).value
			t.equal(refused.refused, 0, code)
		t.check(setup_provider.pending_write_count() == 1
			and setup_provider._pending[0].attempts == FlockCommandProvider._MAX_REPLAY_ATTEMPTS - 1,
			"%s: kept, and no try spent" % [code])
	setup["http"].routes[KEY_WRITE] = _route_table()[KEY_WRITE]
	var fixed: FlockFlushResult = (await t.await_request(setup_provider.flush_pending_writes())).value
	t.equal(fixed.sent, 1, "sent once the version is right")
	t.equal(setup_provider.pending_write_count(), 0)

	# Every write replays the queue, so a game saving through minutes of a server
	# answering 503 replays the head far more often than the budget allows.
	t.test("a server failing for minutes spends none of a queued write's budget")
	var outage := _kit(t)
	outage["http"].routes = _route_table()
	outage["http"].max_attempts = 1
	var outage_provider := _provider(outage, _player_of(outage))
	outage["http"].offline_override = true
	await t.await_request(outage_provider.update_player_data_field("row-1", "test", "made offline"))
	outage["http"].offline_override = false
	outage["http"].routes[KEY_WRITE] = [{"status": 503, "text": '{"detail":"busy"}'}]
	var saves := FlockCommandProvider._MAX_REPLAY_ATTEMPTS + 10
	for i in saves:
		await t.await_request(outage_provider.update_player_data_field("row-1", "test", i))
		for _frame in 20:
			if outage_provider._running_flushes.is_empty():
				break
			await t.settle()
	t.check(outage["http"].count(KEY_WRITE) >= saves, "the precondition: every save replayed the queue")
	t.equal(str(outage_provider._pending[0].body["value"]), "made offline", "the write made offline is still first")
	t.equal(outage_provider._pending[0].attempts, 0)
	t.equal(outage_provider.pending_write_count(), saves + 1, "nothing was dropped")


# ── Player scoping ───────────────────────────────────────────────────────────

func _player_scoping(t) -> void:
	t.section("P4 — one player's writes never replay under another")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "player-a"))
	t.equal(provider.pending_write_count(), 1)

	t.test("signing in as someone else shows their queue, not the first player's")
	kit["session"].adopt({"player_id": "p-2", "access_token": "a", "refresh_token": "r"}, "email")
	t.equal(provider.pending_write_count(), 0,
		"sent under this player's token, the first player's write would be refused and dropped")

	t.test("the first player's writes are still on disk, waiting for them")
	await t.await_request(provider.update_player_data_field("row-2", "test", "player-b"))
	kit["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	t.equal(provider.pending_write_count(), 1)
	t.equal(provider._pending[0].body["value"], "player-a")

	t.test("each player's queue is its own file")
	t.equal(_files_in(_queue_dir("p-1")).size(), 1)
	t.equal(_files_in(_queue_dir("p-2")).size(), 1)

	t.test("signing out shows no queue at all")
	kit["session"].clear()
	t.equal(provider.pending_write_count(), 0)

	# Nothing on the sign-out/sign-in path reloads the queue, and the sign-in
	# trigger returns early while a flush is running — so the head can still
	# match while the session underneath it has changed.
	t.test("a player switch during a flush abandons it rather than sending on")
	var mid := _kit(t)
	mid["http"].routes = _route_table()
	var mid_provider := _provider(mid, _player_of(mid))
	mid["http"].offline_override = true
	await t.await_request(mid_provider.update_player_data_field("row-1", "test", "one"))
	await t.await_request(mid_provider.update_player_data("row-1", {"test": "two"}))
	mid["http"].offline_override = false
	mid["http"].routes[KEY_WRITE] = [{"text": _KEY_RESPONSE}]
	mid["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")

	var flushing := mid_provider.flush_pending_writes()
	mid["session"].adopt({"player_id": "p-9", "access_token": "a", "refresh_token": "r"}, "email")
	await t.await_request(flushing)
	t.check(not mid["http"].calls.has(BULK_WRITE),
		"the entry behind the head must not be posted during someone else's session")

	# The sign-in's own trigger finds the replay still running and does nothing,
	# and that trigger has already loaded the new player's queue in its place.
	t.test("a sign-in during a replay has the new player's writes replayed once it lands")
	var swap := _kit(t)
	swap["http"].routes = _route_table()
	var swap_provider := _provider(swap, _player_of(swap))
	swap["http"].offline_override = true
	await t.await_request(swap_provider.update_player_data_field("row-1", "test", "first-player"))
	swap["session"].adopt({"player_id": "p-2", "access_token": "a", "refresh_token": "r"}, "email")
	await t.await_request(swap_provider.update_player_data_field("row-2", "test", "second-player"))
	swap["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	swap["http"].offline_override = false
	swap["http"].routes[KEY_WRITE] = [{"held": true, "text": _KEY_RESPONSE}]
	var replaying := swap_provider.flush_pending_writes()
	await t.settle()
	swap["session"].adopt({"player_id": "p-2", "access_token": "a", "refresh_token": "r"}, "email")
	swap["events"]._raise(swap["events"].signed_in, [null])
	swap["http"].routes[KEY_WRITE] = [{"text": _KEY_RESPONSE}]
	swap["http"].release()
	await t.await_request(replaying)
	await _until_queue_settles(t, swap_provider)
	t.equal(_values_sent(swap, KEY_WRITE), ["first-player", "second-player"])
	t.equal(swap_provider.pending_write_count(), 0, "the second player's write waited for a trigger that never came")

	t.test("and the first player's delivered write is off their disk, not sent again later")
	swap["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	t.equal(swap_provider.pending_write_count(), 0,
		"left there, it is replayed over whatever the player saved since")


# ── Triggers ─────────────────────────────────────────────────────────────────

func _triggers(t) -> void:
	t.section("P4 — replay triggers")

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var provider := _provider(kit, _player_of(kit))
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	kit["http"].offline_override = false

	t.test("the transport reporting it is back online replays the queue")
	kit["events"]._raise(kit["events"].offline_changed, [false])
	await t.settle()
	await t.settle()
	t.equal(provider.pending_write_count(), 0)
	t.check(kit["http"].calls.has(KEY_WRITE))

	t.test("going offline does not")
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "v2"))
	kit["events"]._raise(kit["events"].offline_changed, [true])
	await t.settle()
	t.equal(provider.pending_write_count(), 1)

	t.test("a player signing in replays theirs")
	kit["http"].offline_override = false
	kit["events"]._raise(kit["events"].signed_in, [null])
	await t.settle()
	await t.settle()
	t.equal(provider.pending_write_count(), 0)

	t.test("nothing is replayed while signed out")
	var out := _kit(t)
	out["http"].routes = _route_table()
	var out_provider := _provider(out, null)
	out["http"].offline_override = true
	await t.await_request(out_provider.update_player_data_field("row-1", "test", "v"))
	out["session"].clear()
	out["http"].offline_override = false
	out["events"]._raise(out["events"].offline_changed, [false])
	await t.settle()
	await t.settle()
	t.check(not out["http"].calls.has(KEY_WRITE), "replays are scoped to a player")
	out["session"].adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	t.equal(out_provider.pending_write_count(), 1, "the write waits for its player")


# ── Not a cache ──────────────────────────────────────────────────────────────

func _not_a_cache(t) -> void:
	t.section("P4 — the queue is state, not cache")

	# F4 withheld a game-facing clear precisely because a feature would one day
	# keep something that is not refetchable. This is that feature, and the
	# answer is that the surface has no cache-shaped way to drop it.
	t.test("the provider exposes nothing called clear_cache")
	var source := FileAccess.get_file_as_string("res://addons/flock/providers/commands.gd")
	t.check(not source.contains("func clear_cache"),
		"dropping queued writes under a cache-shaped name would silently lose them")
	t.check(source.contains("func clear_pending_writes"))

	var kit := _kit(t)
	kit["http"].routes = _route_table()
	var player := _player_of(kit)
	var provider := _provider(kit, player)
	kit["http"].offline_override = true
	await t.await_request(provider.update_player_data_field("row-1", "test", "v"))

	t.test("clearing the player surface's cache leaves the queue alone")
	player.clear_cache()
	player.clear_player_data_cache()
	t.equal(_files_in(_queue_dir("p-1")).size(), 1, "the queue file was collateral")
	t.equal(_provider(kit, player).pending_write_count(), 1)


# ── The real latch ───────────────────────────────────────────────────────────

func _latch_arms_offline(t) -> void:
	t.section("P4 — a real connection failure queues the next write")

	# Everywhere above drives the offline verdict directly. Here the transport's
	# own latch does it, so the wiring between them is proved rather than assumed.
	var kit := _kit(t)
	kit["http"].offline_override = null
	kit["http"].routes = _route_table()
	kit["http"].routes[KEY_WRITE] = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]
	var provider := _provider(kit, null)

	t.test("the first write fails and arms the latch")
	var failed: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "test", "v"))
	t.check(not failed.ok)
	t.check(kit["http"].is_likely_offline(), "a connection failure must arm the offline window")
	t.equal(provider.pending_write_count(), 0, "a write already in flight is not queued behind itself")

	t.test("the next one is queued instead of sent")
	var sends: int = kit["http"].count(KEY_WRITE)
	var queued: FlockResult = await t.await_request(provider.update_player_data_field("row-1", "test", "v2"))
	t.check(queued.ok and (queued.value as FlockCommandResult).was_queued)
	t.equal(kit["http"].count(KEY_WRITE), sends, "nothing should have left the client")
	t.equal(provider.pending_write_count(), 1)


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("P4 — FlockClient -> Flock.player's writes")

	var client := preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.offline_cache_enabled = false

	t.test("initialize builds the command provider, inside the player provider")
	t.check(client.initialize(config).ok)
	t.check(not "commands" in client, "the writes are the player provider's, with no provider of their own")
	t.check(client.player._commands is FlockCommandProvider)

	t.test("it is wired to the player surface it writes through to")
	t.check(client.player._commands._player == client.player,
		"a command that lands must update the row the player surface holds")

	t.test("the player provider and its command provider are freed together")
	var owning := FlockPlayerProvider.new(null, null, null)
	var owned: WeakRef = weakref(owning._commands)
	owning = null
	t.check(owned.get_ref() == null, "the two held each other and were never freed")

	client.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

func _kit(t, signed_in: bool = true) -> Dictionary:
	# Each kit starts from an empty store. The queue is persisted under a fixed
	# root and player id, so without this one section's leftovers become the
	# next one's starting count.
	_cleanup()
	var http = CommandFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(FlockSnapshotStore.new(ROOT), func() -> bool: return false)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if signed_in:
		session.adopt({
			"player_id": "p-1",
			"access_token": "access-token",
			"refresh_token": "refresh-token",
		}, "email")
	return {"http": http, "events": events, "cache": cache, "session": session}


## The command provider [param player] owns, kept alive by the kit (it holds the
## player only weakly), or one of its own when there is no player.
func _provider(kit: Dictionary, player: FlockPlayerProvider) -> FlockCommandProvider:
	if player == null:
		return FlockCommandProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"], null)
	kit["player"] = player
	return player._commands


func _player_of(kit: Dictionary) -> FlockPlayerProvider:
	return FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])


## Waits, a bounded number of frames, for a replay started for the test to finish.
func _until_queue_settles(t, provider: FlockCommandProvider) -> void:
	for i in 50:
		if provider._running_flushes.is_empty() and provider._pending.is_empty():
			return
		await t.settle()


## The `value` of each body sent to [param route], in the order they went out.
func _values_sent(kit: Dictionary, route: String) -> Array:
	var values: Array = []
	for entry in kit["http"].sent:
		if entry[0] == route:
			values.append(_parse(entry[1]).get("value"))
	return values


## Specific routes before general ones — `/v1/game_command/update_player_data` is
## a strict prefix of `…_key`, and `/v1/player_template` would otherwise never be
## reached past nothing at all.
func _route_table() -> Dictionary:
	return {
		KEY_WRITE: [{"text": _KEY_RESPONSE}],
		BULK_WRITE: [{"text": _BULK_RESPONSE}],
		FUNDS: [{"text": _FUNDS_RESPONSE}],
		ACHIEVEMENT: [{"text": _ACH_RESPONSE}],
		TEMPLATES: [{"text": _TEMPLATES}],
		ROW_ONE: [{"text": _ENVELOPED_ROW}],
		ROWS: [{"text": _PAGE}],
	}


## Where the player surface writes its snapshots, so a stray one is visible.
func _player_dir() -> String:
	return ProjectSettings.globalize_path(ROOT).path_join("gv-1").path_join("player_template")


## Where the queue lives on disk.
##
## [b]Outside the version-scoped tree, which is the point.[/b] Up to 0.9.0 this
## read `.../gv-1/command/{player}`, and a build shipping a new game version had
## the pruner delete it. State does not live under a version.
func _queue_dir(player_id: String) -> String:
	return ProjectSettings.globalize_path(ROOT) \
		.path_join(FlockSnapshotStore.STATE_SCOPE).path_join("command").path_join(player_id)


func _files_in(absolute: String) -> Array:
	if not DirAccess.dir_exists_absolute(absolute):
		return []
	var names: Array = []
	var dir := DirAccess.open(absolute)
	if dir == null:
		return names
	for entry in dir.get_files():
		names.append(entry)
	return names


func _parse(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return {}
	return json.data


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)


# ── Fixtures, copied off the running backend ─────────────────────────────────

## A player-data row. The live PlayerLevel row, nesting and all.
const _ROW := '{"id":"row-1","player_template_id":"tpl-level","game_id":"game-1","player_id":"p-1","data":[{"type":"object","value":[{"type":"string","value":"defaulted","type_name":"player","field_name":"Map"},{"type":"integer","value":1,"type_name":"player","field_name":"Stage"}],"type_name":"player","field_name":"Level"},{"type":"string","value":"test","type_name":"player","field_name":"test"}],"created_at":"2026-09-02T06:18:25.664394","updated_at":"2026-09-02T06:18:25.664397"}'

## One refusal, exactly as the server sends it — `retry_after_seconds` present
## and null, which is the shape a naive `get(key, default)` misreads.
const _REFUSAL := '{"leaderboard_id":"01KZR92PTX0BPBVEE0KH7T1R7T","leaderboard_name":"bp_test","reason":"gain_limit","retryable":false,"retry_after_seconds":null}'

## The bulk write's answer: the row plus the boards that turned it away.
const _BULK_RESPONSE := '{"id":"row-1","player_template_id":"tpl-level","game_id":"game-1","player_id":"p-1","data":[{"type":"object","value":[{"type":"string","value":"defaulted","type_name":"player","field_name":"Map"},{"type":"integer","value":1,"type_name":"player","field_name":"Stage"}],"type_name":"player","field_name":"Level"},{"type":"string","value":"written","type_name":"player","field_name":"test"}],"created_at":"","updated_at":"","leaderboard_refusals":[' + _REFUSAL + ']}'

const _KEY_RESPONSE := _BULK_RESPONSE

## The wallet after a grant. [b]No `leaderboard_refusals` member at all[/b] — the
## API does not declare one here, and sending `[]` instead would let an
## implementation that reports refusals from the wrong routes pass.
const _FUNDS_RESPONSE := '{"id":"wallet-1","player_template_id":"tpl-currency","game_id":"game-1","player_id":"p-1","data":[{"type":"object","value":[{"type":"integer","value":0,"type_name":"currency","field_name":"Shard"},{"type":"integer","value":25,"type_name":"currency","field_name":"Gold"}],"type_name":"wallet","field_name":"game_currencies"}],"created_at":"","updated_at":""}'

## The achievements row after an unlock. Nullable fields, one still null.
const _ACH_RESPONSE := '{"id":"ach-1","player_template_id":"tpl-achievement","game_id":"game-1","player_id":"p-1","data":[{"type":"datetime?","value":"2026-09-05T12:49:23.451978","type_name":"achievement","field_name":"YouRock"},{"type":"datetime?","value":null,"type_name":"achievement","field_name":"YouSuck"}],"created_at":"","updated_at":""}'

## The server's answers for an expired access token and a refused renewal, and a renewal.
const _EXPIRED := '{"detail":{"code":"player.expired_token","message":"Token expired"}}'
const _REFRESH_REJECTED := '{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}'
const _INVALID_TOKEN := '{"detail":{"code":"player.invalid_token","message":"Invalid token."}}'
const _RENEWED := '{"player_id":"p-1","access_token":"access-token-2","refresh_token":"refresh-token-2"}'

const _VALIDATION_ERROR :='{"detail":{"code":"game_command.template_validation_failed","message":"Validation error: Additional properties are not allowed"}}'

## The template list, enveloped, carrying the two tags the commands resolve by.
const _TEMPLATES := '{"error":{"code":null},"response":{"message":null,"code":null},"result":[{"id":"tpl-currency","name":"currencies","game_version_id":"gv-1","tag":"currency","schema":null,"data":[]},{"id":"tpl-achievement","name":"achievement record","game_version_id":"gv-1","tag":"achievement","schema":null,"data":[]},{"id":"tpl-level","name":"PlayerLevel","game_version_id":"gv-1","tag":null,"schema":null,"data":[]}]}'

## One row by id — enveloped, which is what that route answers and the paginated
## listing does not. Registered ahead of the listing, whose path it extends.
const _ENVELOPED_ROW := '{"error":{"code":null},"response":{"message":null,"code":null},"result":' + _ROW + '}'

## A page of the signed-in player's rows, root-level as the server sends it.
const _PAGE := '{"items":[' + _ROW + ',{"id":"wallet-1","player_template_id":"tpl-currency","game_id":"game-1","player_id":"p-1","data":[],"created_at":"","updated_at":""},{"id":"ach-1","player_template_id":"tpl-achievement","game_id":"game-1","player_id":"p-1","data":[],"created_at":"","updated_at":""}],"limit":100,"page":1,"total":3}'


func _describe_result(result: FlockResult) -> String:
	return "ok" if result.ok else str(result.error)
