extends RefCounted

## P3 — player data, templates and the ban lookup.
##
## [b]This is the SDK's first consumer of two response shapes.[/b] Every surface
## before it used `ROOT` or `ENVELOPED`; `list_player_data` is `PAGINATED` and
## `get_player_ban` is `ENVELOPED_NULLABLE`, and neither branch had ever been
## exercised by a provider. P1 was in exactly that position as the first
## `ENVELOPED` consumer and its first live call found a decoder defect affecting
## 48 routes — so both shapes here were checked against the running server
## before any of this was written, and the fixtures are copied off it.
##
## The two shapes carry the two failures worth fearing on this surface:
##
## - [b]Pagination is silent.[/b] The server's default page is 10 rows. A
##   provider that reads page one and stops answers a short list with no error.
## - [b]"Not banned" is a success carrying a null result.[/b] Treating that null
##   as a failure reports every well-behaved player as a problem.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/player"

# Route substrings for the fake. Order matters where one is a prefix of another
# — see _route_table().
const TEMPLATE_BY_NAME := "/v1/player_template/by-name/"
const TEMPLATE_DATA := "/v1/player_template/tpl-1/player-data"
const TEMPLATE_ONE := "/v1/player_template/tpl-1"
const TEMPLATES := "/v1/player_template"
const DATA_ONE := "/v1/player_data/pd-1"
const DATA_LIST := "/v1/player_data"
const BAN := "/v1/player-ban"
const REFRESH := "/v1/player/token/refresh"
const LOGIN := "/v1/player/login"


static func _routes() -> Array:
	return [
		{"key": "get_player_templates", "path": "/v1/player_template",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "get_player_template", "path": "/v1/player_template/{player_template_id}",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "get_player_template_by_name", "path": "/v1/player_template/by-name/{name}",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "get_player_template_player_data",
			"path": "/v1/player_template/{player_template_id}/player-data",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "list_player_data", "path": "/v1/player_data",
			"shape": FlockEndpoints.SHAPE_PAGINATED},
		{"key": "get_player_data", "path": "/v1/player_data/{player_data_id}",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "get_player_ban", "path": "/v1/player-ban",
			"shape": FlockEndpoints.SHAPE_ENVELOPED_NULLABLE},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_models(t)
	_whole_numbers(t)
	await _guards(t)
	await _routing(t)
	await _decoding(t)
	await _pagination(t)
	await _ban(t)
	await _memory_cache(t)
	await _in_flight(t)
	await _snapshot_cache(t)
	await _template_rows_per_player(t)
	await _clear_cache(t)
	await _walk_crossed_by_write(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P3 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], "GET")

		# Three different shapes across seven routes — picking one wrong passes
		# every fixture and fails only against a real backend.
		t.test("%s declares the shape the server actually sends" % [key])
		t.equal(endpoint["shape"], r["shape"])
		t.equal(endpoint["bearer"], false, "the API key identifies the game, not a bearer")

		t.test("%s is retryable — a repeated read means nothing different" % [key])
		t.equal(endpoint["retryable"], true)

	t.test("the two player-data WRITES are not part of this surface")
	# They live under game_command and belong to the commands feature, which is
	# also where the offline queue and the money rules are. Both reference
	# implementations split them the same way.
	var source := FileAccess.get_file_as_string("res://addons/flock/providers/player.gd")
	for key in ["update_player_data", "update_player_data_key"]:
		t.check(FlockEndpoints.has_endpoint(key), "the write should still be in the table")
		t.check(not source.contains('"%s"' % [key]),
			"the player provider must not call " + key)

	t.test("the player methods exist on FlockPlayerProvider")
	var kit := _kit(t)
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	for name in [
		"get_templates", "get_template", "get_template_by_name", "get_template_by_tag",
		"get_template_player_data", "get_data_by_id", "get_player_data", "get_my_data",
		"get_my_data_by_template", "get_my_data_by_tag", "get_my_ban", "get_player_ban",
		"update_player_data", "update_player_data_field", "add_game_funds", "unlock_achievement",
		"flush_pending_writes", "pending_write_count", "clear_pending_writes",
		"clear_cache", "clear_player_data_cache",
	]:
		t.check(provider.has_method(name), "missing " + name)


# ── Models ───────────────────────────────────────────────────────────────────

## Godot reads every JSON number as a float, and what a player saves is sent back
## with its whole numbers made whole again — but only those a float holds exactly.
func _whole_numbers(t) -> void:
	t.section("P3 — whole numbers sent back whole")

	t.test("a whole number a float holds exactly is sent as a whole number")
	var whole: Variant = FlockProviderBase._normalize({"score": 1310.0})["score"]
	t.equal(typeof(whole), TYPE_INT)
	t.equal(whole, 1310)

	t.test("a 64-bit id read back as a float, past 2^53, is sent whole")
	var id_read_back: Variant = FlockProviderBase._normalize({"id": 76561198012345680.0})["id"]
	t.equal(typeof(id_read_back), TYPE_INT)
	t.check(not JSON.stringify(id_read_back).contains("."), "sent as %s" % [JSON.stringify(id_read_back)])

	t.test("the largest 64-bit number read back as a float stays positive")
	# A float holds 9223372036854775807 as 2^63, one past the largest integer, and
	# int() of that wraps to -9223372036854775808.
	var largest: Variant = FlockProviderBase._normalize([9223372036854775807.0])[0]
	t.equal(typeof(largest), TYPE_FLOAT)
	t.check(largest > 0.0, "sent as %s" % [largest])


func _models(t) -> void:
	t.section("P3 — models")

	var template := FlockPlayerTemplate.from_dict(_parse(_TEMPLATE))
	t.test("a template decodes, including the members the wire actually carries")
	# Measured: the wire sends [data, game_version_id, id, name, schema, tag] —
	# no timestamps and no game_id, unlike a game config.
	t.equal(template.id, "tpl-1")
	t.equal(template.name, "currencies")
	t.equal(template.tag, "currency")
	t.equal(template.game_version_id, "gv-1")
	t.check(template.has_schema())
	t.check(template.data is FlockStructuredData)

	t.test("a template with no schema says so rather than pretending")
	var bare := FlockPlayerTemplate.from_dict(_parse(
		'{"id":"t","name":"n","game_version_id":null,"tag":"","data":[],"schema":null}'))
	t.check(not bare.has_schema())
	t.equal(bare.game_version_id, "", "a null version must not read as \"<null>\"")

	var row := FlockPlayerData.from_dict(_parse(_ROW))
	t.test("a player-data row decodes, and its values read like any other")
	t.equal(row.id, "pd-1")
	t.equal(row.player_id, "p-1")
	t.equal(row.player_template_id, "tpl-1")
	t.check(row.data is FlockStructuredData)
	t.equal(row.data.get_string("test"), "test")

	# ── the page ──
	var page := FlockPlayerDataPage.from_dict(_parse(_PAGE))
	t.test("a page decodes its rows and its counters")
	t.equal(page.page, 1)
	t.equal(page.limit, 10)
	t.equal(page.total, 64)
	t.equal(page.items.size(), 1)
	t.check(page.items[0] is FlockPlayerData)

	t.test("has_more is true while rows remain")
	# The live numbers: 64 rows at 10 a page is seven pages, and a caller that
	# stops after the first sees a sixth of the data with no error at all.
	t.check(page.has_more())
	t.equal(page.seen(), 10)

	t.test("has_more is false on the last page, even when it is exactly full")
	# 60 of 60 at page 6: full, but finished. Checking "did this page come back
	# full" instead would spend one empty request finding that out.
	var last := FlockPlayerDataPage.from_dict(_parse(
		'{"items":[],"page":6,"limit":10,"total":60}'))
	t.check(not last.has_more())
	t.equal(last.seen(), 60)

	t.test("a single short page is already whole")
	var short := FlockPlayerDataPage.from_dict(_parse(
		'{"items":[],"page":1,"limit":100,"total":4}'))
	t.check(not short.has_more())
	t.equal(short.seen(), 4)

	# ── the ban ──
	t.test("an empty ban record reports not-banned")
	var none := FlockPlayerBan.none()
	t.check(not none.is_banned())
	t.equal(none.features(), PackedStringArray())
	t.equal(typeof(none.features()), TYPE_PACKED_STRING_ARRAY)
	t.check(not none.is_banned_from("chat"))
	t.equal(none.ban_for("chat"), null)

	t.test("a real ban decodes, keeping its feature keys verbatim")
	var banned := FlockPlayerBan.from_dict(_parse(_BAN_RECORD))
	t.check(banned.is_banned())
	t.check(banned.is_banned_from("chat"))
	t.check(not banned.is_banned_from("Chat"), "feature keys must not be case-transformed")
	t.equal(banned.ban_for("chat").reason, "spam")
	t.equal(banned.features(), PackedStringArray(["chat"]))
	t.equal(banned.ban_for("chat").ban_duration, "7d")

	t.test("being banned from one feature is not being banned from all")
	t.check(banned.is_banned(), "the player is banned")
	t.check(not banned.is_banned_from("leaderboard"),
		"a per-feature check must not answer from the record's mere existence")


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P3 — guards")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("an empty id, name or tag is refused before anything is sent")
	for call in [
		provider.get_template(""), provider.get_template_by_name(""),
		provider.get_template_by_tag(""), provider.get_template_player_data(""),
		provider.get_data_by_id(""), provider.get_my_data_by_template(""),
		provider.get_my_data_by_tag(""),
	]:
		var refused: FlockResult = await t.await_request(call)
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0, "a guard must not spend a request")

	t.test("a nonsense page or limit, or no player, is refused rather than sent")
	for call in [provider.get_player_data("p-1", 0, 10), provider.get_player_data("p-1", 1, 0),
			provider.get_player_data(""), provider.get_player_ban("")]:
		var refused: FlockResult = await t.await_request(call)
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("the \"my\" reads refuse without a signed-in player, naming that")
	# They cannot guess a player, and the server would answer for whoever the
	# API key resolves to rather than erroring.
	t.check(not (kit["session"] as FlockSession).is_signed_in(), "precondition: signed out")
	for call in [
		provider.get_my_data(), provider.get_my_data_by_template("tpl-1"),
		provider.get_my_data_by_tag("currency"), provider.get_my_ban(),
	]:
		var refused: FlockResult = await t.await_request(call)
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(http.calls.size(), 0)

	t.test("the template reads need no signed-in player")
	# Game-wide content keyed by the API key — a loading screen reads these
	# before anyone signs in, which is most of the point.
	http.routes = _route_table()
	var listed: FlockResult = await t.await_request(provider.get_templates())
	t.check(listed.ok, "a signed-out template read should still succeed")

	t.test("get_player_ban names a player explicitly without needing a session")
	var explicit: FlockResult = await t.await_request(provider.get_player_ban("p-1"))
	t.check(explicit.ok, _describe(explicit))

	# ── the version is a client-wide requirement, not a per-route guard ──
	t.test("a config missing game_version_id will not validate")
	# get_template_by_name used to carry a local guard: without the header the
	# server answers player_template.not_found_by_name, which is
	# indistinguishable from a genuinely wrong name. The client now refuses to
	# initialize without a version, so that answer is unreachable.
	var no_version := FlockConfig.new()
	no_version.api_url = "https://api.example.test"
	no_version.api_key = "key-123"
	t.check(not no_version.is_valid())

	t.test("the provider therefore carries no per-route version guard")
	var guard_source := FileAccess.get_file_as_string("res://addons/flock/providers/player.gd")
	t.check(not guard_source.contains("_require_game_version"),
		"the guard is dead code once initialization requires a version")

	var bare := _kit(t)
	var bare_http = bare["http"]
	bare_http.routes = _route_table()
	var bare_provider := FlockPlayerProvider.new(
		bare_http, bare["session"], bare["events"], bare["cache"])

	t.test("the template reads need no signed-in player")
	for call in [
		bare_provider.get_templates(), bare_provider.get_template("tpl-1"),
		bare_provider.get_template_by_name("currencies"),
		bare_provider.get_template_player_data("tpl-1"), bare_provider.get_data_by_id("pd-1"),
	]:
		var result: FlockResult = await t.await_request(call)
		t.check(result.ok, "should work signed out: " + _describe(result))


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("P3 — routing")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	# `/v1/player_template` is a prefix of all three of its siblings and
	# `/v1/player_data` of its by-id route. The fake matches by substring in
	# insertion order, so a table registered general-first routes every specific
	# call to the list endpoint and every assertion below passes against a
	# fiction. Each fixture carries a distinguishable name, so these assert on
	# content rather than on `ok`.
	t.test("by-name does not fall through to the template list")
	var named: FlockResult = await t.await_request(provider.get_template_by_name("currencies"))
	t.check(named.ok, _describe(named))
	t.equal((named.value as FlockPlayerTemplate).name, "by-name-hit")
	t.check(http.last_url.contains("/by-name/currencies"), "got: " + http.last_url)

	t.test("a template id does not fall through either")
	# On its own provider: a by-name read legitimately warms the by-id map, so
	# reusing the one above would assert the cache rather than the route.
	var kit_id := _kit(t, true, false, true)
	var http_id = kit_id["http"]
	var provider_id := FlockPlayerProvider.new(
		http_id, kit_id["session"], kit_id["events"], kit_id["cache"])
	http_id.routes = _route_table()
	var one: FlockResult = await t.await_request(provider_id.get_template("tpl-1"))
	t.check(one.ok, _describe(one))
	t.equal((one.value as FlockPlayerTemplate).name, "by-id-hit")

	t.test("the /player-data suffix routes past the bare template id")
	# "/v1/player_template/tpl-1" is a strict prefix of this one, so the more
	# specific path has to be registered first or this silently reads a template.
	var rows: FlockResult = await t.await_request(provider.get_template_player_data("tpl-1"))
	t.check(rows.ok, _describe(rows))
	t.equal((rows.value as Array).size(), 2)
	t.check(http.last_url.ends_with("/player-data"), "got: " + http.last_url)

	t.test("a player-data id does not fall through to the listing")
	var row: FlockResult = await t.await_request(provider.get_data_by_id("pd-1"))
	t.check(row.ok, _describe(row))
	t.equal((row.value as FlockPlayerData).id, "pd-1")

	t.test("the listing carries page, limit and the player as query parameters")
	var page: FlockResult = await t.await_request(provider.get_player_data("p-1", 2, 25))
	t.check(page.ok, _describe(page))
	t.check(http.last_url.contains("page=2"), "got: " + http.last_url)
	t.check(http.last_url.contains("limit=25"), "got: " + http.last_url)
	t.check(http.last_url.contains("player_id=p-1"), "got: " + http.last_url)

	t.test("the ban carries the player as a QUERY parameter, not a path segment")
	# Measured live: the route takes player_id in the query and answers 422
	# naming it when the parameter is missing. Nothing in the endpoint table
	# records that, which is exactly why it is pinned here.
	await t.await_request(provider.get_player_ban("p-1"))
	t.check(http.last_url.contains("player_id=p-1"), "got: " + http.last_url)
	t.check(not http.last_url.contains("/player-ban/p-1"),
		"the player must not be a path segment: " + http.last_url)

	t.test("no read carries a body")
	for key in [TEMPLATES, DATA_LIST, BAN]:
		t.equal(http.bodies.get(key, ""), "", key + " is a GET")


# ── Decoding ─────────────────────────────────────────────────────────────────

func _decoding(t) -> void:
	t.section("P3 — decoding")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	var templates: Array = (await t.await_request(provider.get_templates())).value
	t.test("an enveloped list of templates decodes to models")
	t.equal(templates.size(), 2)
	t.check(templates[0] is FlockPlayerTemplate)

	t.test("the template's schema is kept verbatim and unparsed")
	# Inert today; it is what code generation consumes, and normalising it would
	# rename author-chosen fields and destroy the only description of them.
	var currencies: FlockPlayerTemplate = templates[0]
	t.equal(typeof(currencies.schema), TYPE_ARRAY)
	t.equal(currencies.schema[0]["field_name"], "game_currencies")

	t.test("a template's nested defaults read through the shared handle")
	# Copied off the wire: an object field whose own field name is "200",
	# which a path walk has to treat as a key rather than an index.
	t.equal(currencies.data.get_int("real_currencies.200", -1), 5)
	t.equal(currencies.data.get_int("game_currencies.Gold", -1), 100)

	t.test("a paginated body decodes without an envelope around it")
	# The pagination wrapper is at the ROOT of the response, unlike every
	# enveloped route on this surface.
	var page: FlockPlayerDataPage = (await t.await_request(provider.get_player_data("p-1"))).value
	t.check(page is FlockPlayerDataPage)
	t.equal(page.total, 64)
	t.equal(page.items.size(), 1)

	t.test("a list route answering an object is reported, not silently accepted")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockPlayerProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = {TEMPLATES: [{"text": _enveloped_raw("{}")}]}
	var wrong: FlockResult = await t.await_request(provider2.get_templates())
	t.check(not wrong.ok)
	t.equal(wrong.error_code(), FlockError.INVALID_RESPONSE)

	t.test("get_template_by_tag matches on the tag and answers null for a miss")
	var tagged: FlockResult = await t.await_request(provider.get_template_by_tag("currency"))
	t.check(tagged.ok, _describe(tagged))
	t.equal((tagged.value as FlockPlayerTemplate).tag, "currency")

	var missing: FlockResult = await t.await_request(provider.get_template_by_tag("nothing-has-this"))
	t.check(missing.ok, "asking whether a tag exists is a question, not a mistake")
	t.equal(missing.value, null)


# ── Pagination ───────────────────────────────────────────────────────────────

func _pagination(t) -> void:
	t.section("P3 — pagination, the silent failure")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	# Three pages of two rows against three templates plus a repeat. A provider
	# that reads page one and stops finds only the first template's row — and
	# reports success while doing it, which is the whole hazard.
	http.routes = _paged_table()

	t.test("the walk continues until the reported total is covered")
	var mine: FlockResult = await t.await_request(provider.get_my_data_by_template("tpl-3"))
	t.check(mine.ok, _describe(mine))
	t.check(mine.value != null, "the row on the LAST page was never reached")
	if mine.value != null:
		t.equal((mine.value as FlockPlayerData).player_template_id, "tpl-3")
	t.equal(http.count(DATA_LIST), 3, "three pages should have been walked")

	t.test("a row on the first page is found too")
	var first: FlockResult = await t.await_request(provider.get_my_data_by_template("tpl-1"))
	t.check(first.ok, _describe(first))
	t.check(first.value != null)

	t.test("the whole walk happens once, not once per template")
	t.equal(http.count(DATA_LIST), 3, "the second lookup should have been free")

	t.test("a template the player has no row for answers null, not a failure")
	# A row is created the first time something writes one, so its absence is an
	# ordinary state for a new player rather than an error.
	var absent: FlockResult = await t.await_request(provider.get_my_data_by_template("tpl-99"))
	t.check(absent.ok, "no row yet is not a failure: " + _describe(absent))
	t.equal(absent.value, null)

	t.test("the default page size asked for is larger than the server's own default")
	# The server defaults to 10. Inheriting that would make the short-read
	# hazard the common case rather than the rare one.
	t.check(FlockPlayerProvider.DEFAULT_PAGE_SIZE > 10)
	t.check(http.last_url.contains("limit=%d" % [FlockPlayerProvider.DEFAULT_PAGE_SIZE]),
		"got: " + http.last_url)


# ── The ban ──────────────────────────────────────────────────────────────────

func _ban(t) -> void:
	t.section("P3 — the ban lookup, where null is a success")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("a null result reads as not-banned, not as a failure")
	# Copied off the wire: the server answers a clean 200 carrying
	# {"result": null} for a player with no ban. Reporting that as an error
	# would flag every well-behaved player.
	var clear: FlockResult = await t.await_request(provider.get_player_ban("p-1"))
	t.check(clear.ok, "an unbanned player must not read as an error: " + _describe(clear))
	t.check(clear.value is FlockPlayerBan)
	t.check(not (clear.value as FlockPlayerBan).is_banned())

	t.test("a real ban record decodes")
	var kit2 := _kit(t, true, false, true)
	var http2 = kit2["http"]
	var provider2 := FlockPlayerProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = {BAN: [{"text": _enveloped_raw(_BAN_RECORD)}]}
	var banned: FlockResult = await t.await_request(provider2.get_player_ban("p-1"))
	t.check(banned.ok, _describe(banned))
	t.check((banned.value as FlockPlayerBan).is_banned())
	t.check((banned.value as FlockPlayerBan).is_banned_from("chat"))

	t.test("get_my_ban asks about the signed-in player")
	await t.await_request(provider.get_my_ban())
	t.check(http.last_url.contains("player_id=p-1"), "got: " + http.last_url)

	t.test("the ban is NEVER cached — every call reaches the server")
	# Security state the server can change at any moment. A stale "not banned"
	# is the one answer this surface must never give.
	var before: int = http.count(BAN)
	await t.await_request(provider.get_player_ban("p-1"))
	await t.await_request(provider.get_player_ban("p-1"))
	t.equal(http.count(BAN), before + 2, "a repeat ban check must not be served from memory")

	t.test("and it never reaches disk either")
	var cache: FlockCache = kit["cache"]
	var leaked := false
	for key in ["player_ban_p-1", "ban_p-1", "p-1"]:
		if cache.peek("gv-1/player_template", key).found:
			leaked = true
	t.check(not leaked, "a ban reached the snapshot store")


# ── The in-memory layer ──────────────────────────────────────────────────────

func _memory_cache(t) -> void:
	t.section("P3 — in-memory cache")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("a repeat template read within a launch costs no request")
	await t.await_request(provider.get_template("tpl-1"))
	await t.await_request(provider.get_template("tpl-1"))
	t.equal(http.count(TEMPLATE_ONE), 1, "the second read should have been free")

	t.test("the template list warms the by-id and by-name maps")
	# One list answers every later lookup without another request, which is what
	# makes the by-tag scan cheap after the first call.
	var kit2 := _kit(t, true, false, true)
	var http2 = kit2["http"]
	var provider2 := FlockPlayerProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _route_table()
	await t.await_request(provider2.get_templates())
	await t.await_request(provider2.get_template("tpl-1"))
	await t.await_request(provider2.get_template_by_name("currencies"))
	t.equal(http2.count(TEMPLATE_ONE), 0, "an id already in the list should not be refetched")
	t.equal(http2.count(TEMPLATE_BY_NAME), 0, "a name already in the list should not be refetched")

	t.test("a listing page is never cached — it is a moving set")
	await t.await_request(provider.get_player_data("p-1", 1, 10))
	await t.await_request(provider.get_player_data("p-1", 1, 10))
	t.equal(http.count(DATA_LIST), 2, "a listing must not be memoized")


func _in_flight(t) -> void:
	t.section("P3 — concurrent reads share one exchange")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("two concurrent template reads send one request")
	var first := provider.get_template("tpl-1")
	var second := provider.get_template("tpl-1")
	t.check(first != second, "each caller has a handle of its own")
	var a: FlockResult = await t.await_request(first)
	var b: FlockResult = await t.await_request(second)
	t.check(a.ok, _describe(a))
	t.check(b.ok, _describe(b))
	t.equal(http.count(TEMPLATE_ONE), 1, "one exchange, not two")

	t.test("two concurrent \"my rows\" walks share one paging run")
	# The costliest read on this surface — without coalescing, two callers on
	# the same frame each walk every page.
	var kit2 := _kit(t, true, false, true)
	var http2 = kit2["http"]
	var provider2 := FlockPlayerProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _paged_table()
	var m1 := provider2.get_my_data_by_template("tpl-1")
	var m2 := provider2.get_my_data_by_template("tpl-3")
	await t.await_request(m1)
	await t.await_request(m2)
	t.equal(http2.count(DATA_LIST), 3, "one walk of three pages, not two")


# ── The snapshot layer ───────────────────────────────────────────────────────

func _snapshot_cache(t) -> void:
	t.section("P3 — snapshot cache")

	var scope := "gv-1/player_template"

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var cache: FlockCache = kit["cache"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], cache)
	http.routes = _paged_table()

	await t.await_request(provider.get_templates())
	t.test("the template list is written through to the snapshot store")
	t.check(cache.peek(scope, "all").found, "nothing was written for the template list")

	t.test("a player's own rows are NEVER written to disk")
	# One player's save is not game-wide content, and the next player to sign in
	# on this device must never be served it.
	await t.await_request(provider.get_my_data_by_template("tpl-1"))
	var leaked := false
	for key in ["my_rows_p-1", "player_data_p-1", "p-1"]:
		if cache.peek(scope, key).found:
			leaked = true
	t.check(not leaked, "a player's rows reached the snapshot store")

	t.test("offline, the template list answers from the snapshot with no call")
	var offline := _kit(t, true, true, true)
	var offline_http = offline["http"]
	var served_by := FlockPlayerProvider.new(
		offline_http, offline["session"], offline["events"], offline["cache"])
	offline_http.routes = _route_table()
	var served: FlockResult = await t.await_request(served_by.get_templates())
	t.check(served.ok, _describe(served))
	t.equal(offline_http.calls.size(), 0, "offline must not call")


# ── A template's rows, per player ────────────────────────────────────────────

func _template_rows_per_player(t) -> void:
	t.section("P3 — a template's rows belong to the player who read them")

	# The server answers the bearer's rows only, so each player's answer differs.
	_cleanup()
	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()
	http.routes[TEMPLATE_DATA] = [
		{"text": _enveloped_raw("[" + _row("pd-1", "tpl-1") + "]")},
		{"text": _enveloped_raw("[" + _row("pd-9", "tpl-1") + "]")},
	]

	t.test("the next player to sign in is sent for their own rows, not handed the last one's")
	var first: FlockResult = await t.await_request(provider.get_template_player_data("tpl-1"))
	t.equal(((first.value as Array)[0] as FlockPlayerData).id, "pd-1")
	kit["session"].adopt({"player_id": "p-2", "access_token": "a2", "refresh_token": "r2"}, "email")
	var second: FlockResult = await t.await_request(provider.get_template_player_data("tpl-1"))
	t.equal(http.count(TEMPLATE_DATA), 2, "the second player was answered from the first one's memory")
	t.equal(((second.value as Array)[0] as FlockPlayerData).id, "pd-9")

	t.test("the same player reading again is still answered from memory")
	await t.await_request(provider.get_template_player_data("tpl-1"))
	t.equal(http.count(TEMPLATE_DATA), 2)

	t.test("offline, a player is served their own snapshot and never another's")
	var offline := _kit(t, true, true, true)
	var offline_provider := FlockPlayerProvider.new(
		offline["http"], offline["session"], offline["events"], offline["cache"])
	offline["http"].routes = _route_table()
	var own: FlockResult = await t.await_request(offline_provider.get_template_player_data("tpl-1"))
	t.check(own.ok, _describe(own))
	t.equal(((own.value as Array)[0] as FlockPlayerData).id, "pd-1")
	offline["session"].adopt({"player_id": "p-3", "access_token": "a3", "refresh_token": "r3"}, "email")
	var stranger: FlockResult = await t.await_request(offline_provider.get_template_player_data("tpl-1"))
	t.check(not stranger.ok, "a player who never read it was served someone else's rows")
	t.equal(offline["http"].calls.size(), 0, "offline must not call")

	t.test("an expired token is renewed and the read sent once more")
	var expiring := _kit(t, false, false, true)
	var expiring_provider := FlockPlayerProvider.new(
		expiring["http"], expiring["session"], expiring["events"], expiring["cache"])
	expiring["http"].routes = _route_table()
	expiring["http"].routes[TEMPLATE_DATA] = [
		{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Token expired"}}'},
		{"text": _enveloped_raw("[" + _row("pd-1", "tpl-1") + "]")},
	]
	expiring["http"].routes[REFRESH] = [{"text": '{"player_id":"p-1","access_token":"access-2","refresh_token":"refresh-2"}'}]
	var renewed: FlockResult = await t.await_request(expiring_provider.get_template_player_data("tpl-1"))
	t.check(renewed.ok, _describe(renewed))
	t.equal(expiring["http"].count(TEMPLATE_DATA), 2)
	t.equal(expiring["http"].count(REFRESH), 1)

	# The renewal and another player's sign-in can answer on one frame. Sent again
	# then, the read carries the next player's token and their rows are kept as the
	# first player's.
	for signs_in in [true, false]:
		t.test("a read whose renewal answers %s is %s" % [
			["alone", "beside another player's sign-in"][int(signs_in)],
			["sent again", "not sent again, and keeps no rows"][int(signs_in)]])
		var beside := _kit(t, false, false, true)
		var beside_http = beside["http"]
		var beside_provider := FlockPlayerProvider.new(
			beside_http, beside["session"], beside["events"], beside["cache"])
		var auth := FlockAuthProvider.new(beside_http, beside["session"], beside["events"])
		beside_http.max_attempts = 1
		beside_http.routes = _route_table()
		beside_http.routes[TEMPLATE_DATA] = [
			{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Token expired"}}'},
			{"text": _enveloped_raw("[" + _row("pd-9", "tpl-1").replace('"p-1"', '"p-2"') + "]")
				if signs_in else _enveloped_raw("[" + _row("pd-1", "tpl-1") + "]")},
		]
		beside_http.routes[REFRESH] = [{"held": true,
			"text": '{"player_id":"p-1","access_token":"access-2","refresh_token":"refresh-2"}'}]
		beside_http.routes[LOGIN] = [{"held": true,
			"text": '{"player_id":"p-2","access_token":"access-p2","refresh_token":"refresh-p2"}'}]
		var reading := beside_provider.get_template_player_data("tpl-1")
		for _frame in 20:
			if beside_http.count(REFRESH) > 0:
				break
			await t.settle()
		if signs_in:
			auth.sign_in_with_email("p2@example.test", "secret")
			for _frame in 20:
				if beside_http.count(LOGIN) > 0:
					break
				await t.settle()
			t.equal(beside_http.held.size(), 2, "the precondition: the renewal and the sign-in answer together")
		beside_http.release()
		var answered: FlockResult = await t.await_request(reading)
		for _frame in 3:
			await t.settle()
		t.check(not beside_http.bearers_of(TEMPLATE_DATA).has("access-p2"), "the next player's token was never sent")
		if signs_in:
			t.equal(beside_http.count(TEMPLATE_DATA), 1)
			t.check(not answered.ok, "the read answers the refusal it met")
			for key in beside_provider._template_data:
				for row in beside_provider._template_data[key]:
					t.check(str(key).ends_with("_" + row.player_id),
						"%s holds a row of %s" % [key, row.player_id])
		else:
			t.equal(beside_http.count(TEMPLATE_DATA), 2, "the counter-case: sent again with the renewed token")
			t.check(answered.ok, _describe(answered))
		beside_http.queue_free()


# ── clear_cache ──────────────────────────────────────────────────────────────

func _clear_cache(t) -> void:
	t.section("P3 — clear_cache and clear_player_data_cache")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var cache: FlockCache = kit["cache"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], cache)
	http.routes = _paged_table()

	await t.await_request(provider.get_templates())
	await t.await_request(provider.get_my_data_by_template("tpl-1"))

	t.test("precondition: both layers hold something")
	t.check(cache.peek("gv-1/player_template", "all").found)

	# ── the narrow one first ──
	provider.clear_player_data_cache()

	t.test("clearing player data leaves the templates alone")
	# Templates are game-version content and stay valid across a change of
	# player; the rows must not.
	var templates_before: int = http.count(TEMPLATES)
	await t.await_request(provider.get_templates())
	t.equal(http.count(TEMPLATES), templates_before, "templates should still be cached")

	t.test("but the rows are refetched")
	var pages_before: int = http.count(DATA_LIST)
	await t.await_request(provider.get_my_data_by_template("tpl-1"))
	t.check(http.count(DATA_LIST) > pages_before, "the player's rows should have been re-walked")

	# ── the wide one ──
	provider.clear_cache()

	t.test("clear_cache drops the snapshot scope too")
	t.check(not cache.peek("gv-1/player_template", "all").found)

	t.test("and the in-memory layer, so the next read calls again")
	var before: int = http.count(TEMPLATES)
	await t.await_request(provider.get_templates())
	t.equal(http.count(TEMPLATES), before + 1)


# ── A write landing while the player's rows are being walked ─────────────────

func _walk_crossed_by_write(t) -> void:
	t.section("P3 — a write lands while the player's rows are on the way")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	var provider := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	var table := _route_table()
	# The first walk's page is held back until after the write; a later walk reads what the
	# server holds once the write is in.
	table[DATA_LIST] = [
		{"held": true, "text": '{"items":[' + _row_with("pd-1", "tpl-1", "old") + '],"page":1,"limit":10,"total":1}'},
		{"text": '{"items":[' + _row_with("pd-1", "tpl-1", "new") + '],"page":1,"limit":10,"total":1}'},
	]
	http.routes = table

	var walking := provider.get_my_data_by_template("tpl-1")
	await t.settle()
	provider._apply_server_player_data(FlockPlayerData.from_dict(_parse(_row_with("pd-1", "tpl-1", "new"))))
	http.release()
	var during: FlockResult = await t.await_request(walking)

	t.test("the walk that crossed the write answers with the written row, not the one before it")
	t.check(during.ok and during.value != null, _describe(during))
	if during.ok and during.value != null:
		t.equal((during.value as FlockPlayerData).data.get_string("test"), "new")

	t.test("the next read does not serve the rows from before the write")
	var after: FlockResult = await t.await_request(provider.get_my_data_by_template("tpl-1"))
	t.check(after.ok and after.value != null, _describe(after))
	if after.ok and after.value != null:
		t.equal((after.value as FlockPlayerData).data.get_string("test"), "new")
	t.equal(http.count(DATA_LIST), 2, "the rows from before the write were kept, so nothing was walked again")


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("P3 — FlockClient -> Flock.player")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	t.test("player is null before initialize")
	t.check(client.player == null)

	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.offline_cache_enabled = false

	t.test("initialize builds the provider")
	var result: FlockResult = client.initialize(config)
	t.check(result.ok, _describe(result))
	t.check(client.player is FlockPlayerProvider)

	client.free()


# ── Fixtures, copied off the live backend ────────────────────────────────────

## A real player template. Note the member list: the wire carries no timestamps
## and no game_id, and the `real_currencies` object has a field literally named
## "200" — an author-supplied name a path walk has to treat as a key.
const _TEMPLATE := '{"id": "tpl-1", "name": "currencies", "game_version_id": "gv-1", "tag": "currency", "schema": [{"type": "object", "schema": [{"type": "integer", "type_name": "currency", "field_name": "Gold"}], "type_name": "wallet", "field_name": "game_currencies"}, {"type": "object", "schema": [{"type": "integer", "type_name": "currency", "field_name": "200"}], "type_name": "wallet", "field_name": "real_currencies"}], "data": [{"type": "object", "type_name": "wallet", "field_name": "game_currencies", "value": [{"type": "integer", "type_name": "currency", "field_name": "Gold", "value": 100}]}, {"type": "object", "type_name": "wallet", "field_name": "real_currencies", "value": [{"type": "integer", "type_name": "currency", "field_name": "200", "value": 5}]}]}'

## A real player-data row.
const _ROW := '{"id": "pd-1", "player_template_id": "tpl-1", "game_id": "game-1", "player_id": "p-1", "data": [{"type": "string", "value": "test", "type_name": "player", "field_name": "test"}], "created_at": "2026-09-02T06:18:25.664476", "updated_at": "2026-09-02T06:18:25.664477"}'

## A real paginated body — root-level, with the server's own default limit.
const _PAGE := '{"items": [' + _ROW + '], "limit": 10, "page": 1, "total": 64}'

## A ban record. The live server has no banned player to copy, so this mirrors
## the documented schema rather than a captured response — the one fixture here
## that is not off the wire, and it is called out so nobody assumes otherwise.
const _BAN_RECORD := '{"id": "ban-1", "player_id": "p-1", "game_id": "game-1", "data": {"chat": {"reason": "spam", "ban_duration": "7d", "effective_datetime": "2026-09-01T00:00:00"}}, "created_at": "", "updated_at": ""}'


func _template(id: String, name: String, tag: String) -> String:
	return '{"id":"%s","name":"%s","game_version_id":"gv-1","tag":"%s","schema":null,"data":[]}' % [
		id, name, tag]


func _row(id: String, template_id: String) -> String:
	return '{"id":"%s","player_template_id":"%s","game_id":"game-1","player_id":"p-1","data":[],"created_at":"","updated_at":""}' % [
		id, template_id]


func _row_with(id: String, template_id: String, value: String) -> String:
	return '{"id":"%s","player_template_id":"%s","game_id":"game-1","player_id":"p-1","data":[{"type":"string","value":"%s","type_name":"player","field_name":"test"}],"created_at":"","updated_at":""}' % [
		id, template_id, value]


## [b]Registered specific-first.[/b] `Dictionary` iteration is insertion-ordered
## and the fake matches by substring, so a general route declared before a
## specific one silently swallows every call to it. `/v1/player_template` is a
## prefix of three siblings here and `/v1/player_data` of one.
func _route_table() -> Dictionary:
	return {
		TEMPLATE_BY_NAME: [{"text": _enveloped_raw(_template("tpl-1", "by-name-hit", "currency"))}],
		TEMPLATE_DATA: [{"text": _enveloped_raw(
			"[" + _row("pd-1", "tpl-1") + "," + _row("pd-2", "tpl-1") + "]")}],
		TEMPLATE_ONE: [{"text": _enveloped_raw(_template("tpl-1", "by-id-hit", "currency"))}],
		TEMPLATES: [{"text": _enveloped_raw("[" + _TEMPLATE + "," +
			_template("tpl-2", "progress", "gameplay") + "]")}],
		DATA_ONE: [{"text": _enveloped_raw(_ROW)}],
		DATA_LIST: [{"text": _PAGE}],
		# The wire shape for "not banned": a clean 200 whose result is null.
		BAN: [{"text": _enveloped_raw("null")}],
	}


## Three pages of one row each, so the walk has to continue past page one to
## find `tpl-3`. Queued responses are consumed in order.
func _paged_table() -> Dictionary:
	var table := _route_table()
	# The limit echoed back is the server's, not the one asked for — a backend
	# capping the page is exactly the case that makes `has_more` load-bearing,
	# and trusting the requested size instead would stop after page one.
	table[DATA_LIST] = [
		{"text": '{"items":[' + _row("pd-1", "tpl-1") + '],"page":1,"limit":1,"total":3}'},
		{"text": '{"items":[' + _row("pd-2", "tpl-2") + '],"page":2,"limit":1,"total":3}'},
		{"text": '{"items":[' + _row("pd-3", "tpl-3") + '],"page":3,"limit":1,"total":3}'},
	]
	return table


## [b]The envelope a real 200 actually sends.[/b] `error` is an object carrying a
## null `code`, not null itself.
func _enveloped_raw(result_json: String) -> String:
	return '{"error": {"code": null}, "response": {"message": null, "code": null}, "result": %s}' % [
		result_json]


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


func _kit(t, caching: bool = true, offline: bool = false, signed_in: bool = false) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if signed_in:
		session.adopt({
			"player_id": "p-1",
			"access_token": "access-token",
			"refresh_token": "refresh-token",
		}, "email")
	return {"http": http, "events": events, "cache": cache, "session": session}


func _describe(result: FlockResult) -> String:
	return "" if result.ok else str(result.error)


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
