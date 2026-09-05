extends RefCounted

## P2 — remote config, patches and per-player features.
##
## [b]Every fixture in this file was copied off the live backend, not written
## from the spec.[/b] That matters more here than anywhere else so far: the
## `data` member is not a dictionary but a flattened list of typed fields, the
## nullable marker is a `?` appended to the type, and neither fact appears
## anywhere in the OpenAPI document. A fixture invented from the spec would have
## agreed with a wrong implementation.
##
## The envelope fixtures carry `{"error": {"code": null}}` for the same reason —
## that is what a real 200 sends, and reading it as an error is exactly the
## defect P1 shipped.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/config"

# Route substrings for the fake. Order matters where one is a prefix of another
# — see _route_table().
const CONFIG_BY_NAME := "/v1/game_config/by-name/"
const CONFIG_FEATURES := "/v1/game_config/player/"
const CONFIGS_VERSION := "/v1/game_config/version"
const CONFIG_ONE := "/v1/game_config/cfg-1"
const CONFIG_PATCHED := "/v1/game_config/cfg-patched"
const CONFIGS := "/v1/game_config"
const PATCHES_BY_CONFIG := "/v1/game_patch/config/"
const PATCH_ONE := "/v1/game_patch/patch-1"
const PATCHES := "/v1/game_patch"


static func _routes() -> Array:
	return [
		{"key": "get_game_configs", "path": "/v1/game_config"},
		{"key": "get_game_configs_by_version", "path": "/v1/game_config/version"},
		{"key": "get_game_config", "path": "/v1/game_config/{game_config_id}"},
		{"key": "get_game_config_by_name", "path": "/v1/game_config/by-name/{name}"},
		{"key": "get_feature_config_by_player", "path": "/v1/game_config/player/{player_id}/features"},
		{"key": "get_game_patches", "path": "/v1/game_patch"},
		{"key": "get_game_patch", "path": "/v1/game_patch/{patch_id}"},
		{"key": "get_game_patches_by_config", "path": "/v1/game_patch/config/{game_config_id}"},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_config_data(t)
	await _guards(t)
	await _routing(t)
	await _decoding(t)
	await _resolution(t)
	await _memory_cache(t)
	await _in_flight(t)
	await _snapshot_cache(t)
	await _clear_cache(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P2 — endpoint table")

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

		# All eight are enveloped — three of them with a list in `result`, which
		# is what P1's dictionary-only read helper could not have handled.
		t.test("%s is enveloped and needs no bearer" % [key])
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ENVELOPED)
		t.equal(endpoint["bearer"], false, "the API key identifies the game, not a bearer")

		t.test("%s is retryable — a repeated read means nothing different" % [key])
		t.equal(endpoint["retryable"], true)

	# The ninth route in this family. It is a backend alias for
	# game_patch/config/{id} — verified byte-identical against the live server —
	# so the table keeps the row and the provider never calls it. Asserting the
	# row still exists stops someone "filling the gap" by adding it back.
	t.test("the {id}/patches alias is in the table but unused by the provider")
	t.check(FlockEndpoints.has_endpoint("get_game_config_patches"),
		"the alias row should stay in the seeded table")
	var source := FileAccess.get_file_as_string("res://addons/flock/providers/config.gd")
	t.check(not source.contains("\"get_game_config_patches\""),
		"the provider must call game_patch/config/{id}, never the alias")

	t.test("the config methods exist on FlockConfigProvider")
	var kit := _kit(t)
	var provider := FlockConfigProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	for name in [
		"get_configs", "get_configs_for_version", "get_config", "get_config_by_name",
		"get_player_features", "get_patches", "get_patch", "get_patches_for_config",
		"resolve_config_data", "clear_cache",
	]:
		t.check(provider.has_method(name), "missing " + name)


# ── FlockStructuredData ──────────────────────────────────────────────────────

func _config_data(t) -> void:
	t.section("P2 — FlockStructuredData, the flatten and the reads")

	# Copied verbatim off GET /v1/game_config on the live backend.
	var quest := FlockStructuredData.from_wire(_parse(_QUEST_DATA))

	t.test("a nested dict-of-object flattens to plain values")
	t.equal(quest.get_value("Quest.key_1.Name"), "idk")
	t.equal(quest.get_value("Quest.key_1.Requirement"), "idk")

	t.test("an author's dict key survives verbatim")
	# `key_1` is data the dashboard author typed; `QuestModel` is a field name.
	# Both are in this one payload, one level apart, which is exactly the case a
	# blanket key transform would corrupt.
	t.check((quest.get_dict("Quest")).has("key_1"), "the author's key was renamed or dropped")
	t.equal(quest.field_names(), ["Quest"])

	t.test("the object's own field names are not renamed either")
	var inner := quest.get_dict("Quest.key_1")
	t.check(inner.has("Name"), "PascalCase field name was rewritten")
	t.check(inner.has("Level"), "PascalCase field name was rewritten")

	t.test("an integer field reads back as an int, not the float JSON gave us")
	# Every JSON number parses to a float in this engine, so get_value answers
	# 1.0 here and only get_int can honour the schema's declared type.
	t.equal(typeof(quest.get_value("Quest.key_1.Level")), TYPE_FLOAT,
		"precondition: the raw value is a float")
	t.equal(quest.get_int("Quest.key_1.Level"), 1)
	t.equal(typeof(quest.get_int("Quest.key_1.Level")), TYPE_INT)

	# Also copied off the wire — the asset config, which is where the `?` types
	# and a list-of-objects both appear.
	var assets := FlockStructuredData.from_wire(_parse(_ASSET_DATA))

	t.test("a list of objects flattens, and indexes by position")
	t.equal(assets.get_value("assets.0.name"), "iconTest.jpg")
	t.equal(assets.get_array("assets").size(), 1)

	t.test("a nullable `integer?` field still reads as an int")
	t.equal(assets.get_int("assets.0.size_bytes"), 81081)

	t.test("a nullable `string?` field reads as its string")
	t.equal(assets.get_value("assets.0.extension_type"), "jpg")

	t.test("an out-of-range index is a miss, not an error")
	t.equal(assets.get_value("assets.7.name", "fallback"), "fallback")
	t.check(not assets.has_field("assets.7.name"))

	t.test("a non-numeric segment on a list is a miss")
	t.equal(assets.get_value("assets.name", "fallback"), "fallback")

	# ── null is data, which is where P1's envelope bug lived ──
	var nullable := FlockStructuredData.from_wire(_parse(
		'[{"type":"integer?","field_name":"lives","type_name":"t","value":null}]'))

	t.test("an authored null is present, not missing")
	t.check(nullable.has_field("lives"),
		"a stored null must not read as an absent field")

	t.test("get_value answers the authored null itself, not the fallback")
	# Dictionary.get(key, default) returns the STORED value when the key exists,
	# so this is the distinction the whole handle is built around.
	t.equal(nullable.get_value("lives", 99), null)

	t.test("a typed getter answers the fallback for a null, since null is not an int")
	t.equal(nullable.get_int("lives", 3), 3)

	t.test("a genuinely missing field is missing")
	t.check(not nullable.has_field("nope"))
	t.equal(nullable.get_value("nope", "fallback"), "fallback")

	# ── wrong type ──
	var typed := FlockStructuredData.from_wire(_parse(
		'[{"type":"string","field_name":"label","type_name":"t","value":"hello"},'
		+ '{"type":"boolean","field_name":"on","type_name":"t","value":true}]'))

	t.test("a wrong-type read answers the fallback rather than failing")
	t.equal(typed.get_int("label", 7), 7)
	t.equal(typed.get_bool("label", true), true)
	t.equal(typed.get_string("on", "fallback"), "fallback")
	t.equal(typed.get_array("label", ["fb"]), ["fb"])
	t.equal(typed.get_dict("label", {"k": 1}), {"k": 1})

	t.test("a right-type read answers the value")
	t.equal(typed.get_string("label"), "hello")
	t.check(typed.get_bool("on"))

	# ── the legacy shape ──
	var legacy := FlockStructuredData.from_wire({"features": "list", "Max": 4})

	t.test("a legacy dict payload is adopted verbatim")
	t.equal(legacy.get_string("features"), "list")
	t.equal(legacy.get_int("Max"), 4)
	t.check(not legacy.is_empty())

	t.test("a null data member is an empty handle, not a failure")
	var absent := FlockStructuredData.from_wire(null)
	t.check(absent.is_empty())
	t.equal(absent.get_int("anything", 5), 5)
	t.check(not absent.has_field("anything"))

	t.test("an empty path never resolves")
	t.check(not quest.has_field(""))

	# ── type normalisation ──
	t.test("the nullable marker is stripped from a declared type")
	t.equal(FlockStructuredData.base_type("integer?"), FlockStructuredData.FIELD_TYPE_INTEGER)
	t.equal(FlockStructuredData.base_type("string?"), FlockStructuredData.FIELD_TYPE_STRING)
	t.check(FlockStructuredData.is_nullable("integer?"))
	t.check(not FlockStructuredData.is_nullable("integer"))

	t.test("`int` normalises to `integer`, as the server does")
	t.equal(FlockStructuredData.base_type("int"), FlockStructuredData.FIELD_TYPE_INTEGER)
	t.equal(FlockStructuredData.base_type(" INT "), FlockStructuredData.FIELD_TYPE_INTEGER)

	t.test("an unknown type passes through as itself")
	# An open set: the server can add a type, and rejecting one it invented
	# would break a config that is otherwise perfectly readable.
	t.equal(FlockStructuredData.base_type("colour"), "colour")

	t.test("the FIELD_TYPE_* constants do not collide with Variant.Type globals")
	# TYPE_STRING, TYPE_FLOAT and TYPE_OBJECT are engine globals. A class
	# constant shadows a global, so naming these TYPE_* would have made every
	# typeof() comparison in this class compare an int against a String.
	t.equal(FlockStructuredData.FIELD_TYPE_STRING, "string")
	t.equal(FlockStructuredData.FIELD_TYPE_OBJECT, "object")
	t.check(TYPE_STRING is int, "Variant.Type must still be reachable as an int")


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P2 — guards")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], kit["cache"])

	t.test("an empty id or name is refused before anything is sent")
	for call in [
		provider.get_config(""), provider.get_config_by_name(""),
		provider.get_patch(""), provider.get_patches_for_config(""),
		provider.get_player_features(""), provider.resolve_config_data(""),
	]:
		var refused: FlockResult = await t.await_request(call)
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0, "a guard must not spend a request")

	t.test("none of the reads needs a signed-in player")
	t.check(not (kit["session"] as FlockSession).is_signed_in(), "precondition: signed out")
	http.routes = _route_table()
	var listed: FlockResult = await t.await_request(provider.get_configs())
	t.check(listed.ok, "a signed-out read should still succeed")

	# ── the two routes that need a game version ──
	var bare := _kit(t)
	var bare_http = bare["http"]
	bare_http.configure("https://api.example.test", "key-123", "")
	bare_http.routes = _route_table()
	var bare_provider := FlockConfigProvider.new(
		bare_http, bare["session"], bare["events"], bare["cache"])

	t.test("by-name is refused locally when no game version is configured")
	# Measured live: without the header the server answers
	# game_config.config_not_found, which is indistinguishable from a wrong
	# name. Spending a request to be told the wrong thing helps nobody.
	var unnamed: FlockResult = await t.await_request(bare_provider.get_config_by_name("gameplay"))
	t.check(not unnamed.ok)
	t.equal(unnamed.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(unnamed.error.message.contains("game_version_id"),
		"the error must name the field to set, got: " + unnamed.error.message)

	t.test("the version-scoped list is refused the same way")
	# Measured live: without the header this one answers 200 with an empty
	# list — a silent "no configs" that is really a missing setting.
	var unversioned: FlockResult = await t.await_request(bare_provider.get_configs_for_version())
	t.check(not unversioned.ok)
	t.equal(unversioned.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("neither guard spent a request")
	t.equal(bare_http.calls.size(), 0)

	t.test("the other six still work without a game version")
	# Measured live: they are indifferent to the header. Guarding them too would
	# refuse calls the server answers perfectly well.
	for call in [
		bare_provider.get_configs(), bare_provider.get_patches(),
		bare_provider.get_config("cfg-1"), bare_provider.get_patch("patch-1"),
		bare_provider.get_patches_for_config("cfg-1"),
		bare_provider.get_player_features("p-1"),
	]:
		var result: FlockResult = await t.await_request(call)
		t.check(result.ok, "should not need a game version: " + _describe(result))


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("P2 — routing")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("get_configs reads /v1/game_config")
	var listed: FlockResult = await t.await_request(provider.get_configs())
	t.check(listed.ok, _describe(listed))
	t.equal(http.count(CONFIGS), 1)

	t.test("a tag travels as a query parameter")
	var tagged: FlockResult = await t.await_request(provider.get_configs(FlockGameConfig.TAG_CURRENCY))
	t.check(tagged.ok, _describe(tagged))
	t.check(http.last_url.contains("tag=currency"), "got: " + http.last_url)

	t.test("no tag means no tag parameter at all, not an empty one")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	http2.routes = _route_table()
	var provider2 := FlockConfigProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	await t.await_request(provider2.get_configs())
	t.check(not http2.last_url.contains("tag="), "got: " + http2.last_url)

	# ── the shadowing checks ──
	# Six of these eight routes are prefixes of one another. The fake matches by
	# substring in insertion order, so a table registered general-first would
	# route every specific call to the list endpoint and every assertion below
	# would pass against a fiction. Each fixture carries a distinguishable name,
	# so these assert on content rather than on `ok`.
	t.test("by-name does not fall through to the config list")
	var named: FlockResult = await t.await_request(provider.get_config_by_name("gameplay"))
	t.check(named.ok, _describe(named))
	t.equal((named.value as FlockGameConfig).name, "by-name-hit")
	t.check(http.last_url.contains("/by-name/gameplay"), "got: " + http.last_url)

	t.test("the version-scoped list is not read as a config id")
	# "/v1/game_config/version" is a valid "{game_config_id}" as far as a
	# substring match can tell, and the backend itself only gets this right by
	# declaring the specific route first.
	var versioned: FlockResult = await t.await_request(provider.get_configs_for_version())
	t.check(versioned.ok, _describe(versioned))
	t.equal(http.count(CONFIGS_VERSION), 1)
	t.equal((versioned.value as Array).size(), 1)

	t.test("a config id routes to the single-config route")
	var one: FlockResult = await t.await_request(provider.get_config("cfg-1"))
	t.check(one.ok, _describe(one))
	t.equal((one.value as FlockGameConfig).name, "by-id-hit")

	t.test("player features route under /player/{id}/features")
	var features: FlockResult = await t.await_request(provider.get_player_features("p-1"))
	t.check(features.ok, _describe(features))
	t.check(http.last_url.contains("/player/p-1/features"), "got: " + http.last_url)

	t.test("patches by config do not fall through to the single-patch route")
	var by_config: FlockResult = await t.await_request(provider.get_patches_for_config("cfg-1"))
	t.check(by_config.ok, _describe(by_config))
	t.equal(http.count(PATCHES_BY_CONFIG), 1)

	t.test("a patch id routes to the single-patch route")
	var patch: FlockResult = await t.await_request(provider.get_patch("patch-1"))
	t.check(patch.ok, _describe(patch))
	t.equal((patch.value as FlockGamePatch).name, "by-id-patch")

	t.test("no read carries a body")
	for key in [CONFIGS, CONFIGS_VERSION, CONFIG_BY_NAME, PATCHES]:
		t.equal(http.bodies.get(key, ""), "", key + " is a GET")


# ── Decoding ─────────────────────────────────────────────────────────────────

func _decoding(t) -> void:
	t.section("P2 — decoding")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	var listed: Array = (await t.await_request(provider.get_configs())).value

	t.test("an enveloped list decodes to models")
	t.equal(listed.size(), 2)
	t.check(listed[0] is FlockGameConfig)

	var config: FlockGameConfig = listed[0]
	t.test("every member of FlockGameConfig is read")
	t.equal(config.id, "cfg-1")
	t.equal(config.name, "GameplayTest")
	t.equal(config.game_id, "game-1")
	t.equal(config.game_version_id, "gv-1")
	t.equal(config.tag, FlockGameConfig.TAG_GAMEPLAY)
	t.equal(config.created_at, "2026-06-18T00:00:00Z")

	t.test("data arrives as a usable handle")
	t.check(config.data is FlockStructuredData)
	t.equal(config.data.get_value("Quest.key_1.Name"), "idk")

	t.test("schema is kept verbatim and unparsed")
	# Inert today; it is what codegen consumes, and normalising it would rename
	# author-chosen fields and destroy the only description of them there is.
	t.check(config.has_schema())
	t.equal(typeof(config.schema), TYPE_ARRAY)
	t.equal(config.schema[0]["field_name"], "Quest")
	t.equal(config.schema[0]["schema"]["field_name"], "QuestModel")

	t.test("a null game_version_id reads as empty, not as \"<null>\"")
	var second: FlockGameConfig = listed[1]
	t.equal(second.game_version_id, "")

	t.test("a config with no schema says so rather than pretending")
	t.check(not second.has_schema())

	t.test("an asset config identifies itself")
	# Its download_url values are signed and short-lived — measured at 500
	# seconds — so a call site needs to be able to tell.
	t.check(not config.is_asset_config())
	var asset := FlockGameConfig.from_dict(_parse(_ASSET_CONFIG))
	t.check(asset.is_asset_config())
	t.equal(asset.data.get_int("assets.0.size_bytes"), 81081)

	t.test("a patch decodes, and carries no schema of its own")
	var patch: FlockGamePatch = (await t.await_request(provider.get_patch("patch-1"))).value
	t.equal(patch.id, "patch-1")
	t.equal(patch.game_config_id, "cfg-patched")
	t.check(patch.data is FlockStructuredData)
	t.check(not (patch as Object).has_method("has_schema"))

	t.test("a legacy dict `data` decodes as readily as the flattened list")
	var legacy := FlockGameConfig.from_dict(_parse(
		'{"id":"cfg-legacy","name":"old","game_id":"g","game_version_id":null,'
		+ '"tag":"gameplay","data":{"features":"list"},"schema":null,'
		+ '"created_at":"","updated_at":""}'))
	t.equal(legacy.data.get_string("features"), "list")

	# ── the shape the route does not declare ──
	t.test("a list route answering an object is reported, not silently accepted")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockConfigProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = {CONFIGS: [{"text": _enveloped_raw("{}")}]}
	var wrong: FlockResult = await t.await_request(provider2.get_configs())
	t.check(not wrong.ok)
	t.equal(wrong.error_code(), FlockError.INVALID_RESPONSE)

	t.test("an enveloped success carrying error.code null is NOT an error")
	# The exact shape a real 200 sends on all 48 enveloped routes. Reading the
	# stored null as a code is the defect P1 shipped and this pins it here too.
	var kit3 := _kit(t)
	var http3 = kit3["http"]
	var provider3 := FlockConfigProvider.new(http3, kit3["session"], kit3["events"], kit3["cache"])
	http3.routes = {CONFIGS: [{"text": _enveloped_raw("[]")}]}
	var empty: FlockResult = await t.await_request(provider3.get_configs())
	t.check(empty.ok, _describe(empty))
	t.equal((empty.value as Array).size(), 0)


# ── Resolution ───────────────────────────────────────────────────────────────

func _resolution(t) -> void:
	t.section("P2 — resolve_config_data, the codegen seam")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("a patched config resolves to the patch's values, not the base config's")
	# The live fixture this mirrors: TestConfig carries TestName "what" and its
	# TestPatch carries "whatPatched". Resolving to "what" means the patch was
	# silently ignored — the failure this seam exists to prevent.
	var patched: FlockResult = await t.await_request(provider.resolve_config_data("cfg-patched"))
	t.check(patched.ok, _describe(patched))
	t.check(patched.value is FlockStructuredData)
	t.equal((patched.value as FlockStructuredData).get_string("TestName"), "whatPatched")

	t.test("an unpatched config resolves to its own values")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockConfigProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _route_table()
	http2.routes[PATCHES_BY_CONFIG] = [{"text": _enveloped_raw("[]")}]
	var base: FlockResult = await t.await_request(provider2.resolve_config_data("cfg-1"))
	t.check(base.ok, _describe(base))
	t.equal((base.value as FlockStructuredData).get_value("Quest.key_1.Name"), "idk")

	t.test("a failed patch read is reported, not quietly answered from the base config")
	# Falling through here would hand a game unpatched values and call it
	# success, which is worse than an error it can see.
	var kit3 := _kit(t)
	var http3 = kit3["http"]
	var provider3 := FlockConfigProvider.new(http3, kit3["session"], kit3["events"], kit3["cache"])
	http3.routes = _route_table()
	http3.routes[PATCHES_BY_CONFIG] = [{"status": 500, "text": '{"detail":{"code":"x","message":"boom"}}'}]
	var failed: FlockResult = await t.await_request(provider3.resolve_config_data("cfg-1"))
	t.check(not failed.ok, "a patch failure must not resolve to base data")

	t.test("an empty config id is refused before either call")
	var kit4 := _kit(t)
	var http4 = kit4["http"]
	var provider4 := FlockConfigProvider.new(http4, kit4["session"], kit4["events"], kit4["cache"])
	var refused: FlockResult = await t.await_request(provider4.resolve_config_data(""))
	t.check(not refused.ok)
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http4.calls.size(), 0)


# ── The in-memory layer ──────────────────────────────────────────────────────

func _memory_cache(t) -> void:
	t.section("P2 — in-memory cache")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("a repeat read within a launch costs no request")
	await t.await_request(provider.get_config("cfg-1"))
	await t.await_request(provider.get_config("cfg-1"))
	t.equal(http.count(CONFIG_ONE), 1, "the second read should have been free")

	t.test("each tag is cached separately")
	await t.await_request(provider.get_configs(FlockGameConfig.TAG_CURRENCY))
	await t.await_request(provider.get_configs(FlockGameConfig.TAG_FEATURE))
	await t.await_request(provider.get_configs(FlockGameConfig.TAG_CURRENCY))
	t.equal(http.count(CONFIGS), 2, "two distinct tags, then a cached repeat")

	t.test("an unfiltered list does not collide with a tagged one")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockConfigProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _route_table()
	await t.await_request(provider2.get_configs())
	await t.await_request(provider2.get_configs(FlockGameConfig.TAG_GAMEPLAY))
	t.equal(http2.count(CONFIGS), 2)

	t.test("player features are memoized per player")
	await t.await_request(provider.get_player_features("p-1"))
	await t.await_request(provider.get_player_features("p-1"))
	t.equal(http.count(CONFIG_FEATURES), 1)


func _in_flight(t) -> void:
	t.section("P2 — concurrent reads share one exchange")

	# The in-memory maps are written when a read COMPLETES, so they cannot help
	# two callers who start on the same frame — both miss and both send. This is
	# the layer that catches that, and it is only testable because the fake
	# answers on a later frame rather than inline.
	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockConfigProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("two concurrent reads of the same config send one request")
	var first := provider.get_config("cfg-1")
	var second := provider.get_config("cfg-1")
	t.check(first == second, "the second caller should have joined the first's handle")
	var a: FlockResult = await t.await_request(first)
	var b: FlockResult = await t.await_request(second)
	t.check(a.ok, _describe(a))
	t.check(b.ok, _describe(b))
	t.equal(http.count(CONFIG_ONE), 1, "one exchange, not two")

	t.test("both callers get the same answer")
	t.equal((a.value as FlockGameConfig).id, (b.value as FlockGameConfig).id)

	t.test("different keys are not coalesced into one another")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockConfigProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _route_table()
	var configs := provider2.get_configs()
	var patches := provider2.get_patches()
	t.check(configs != patches, "two different reads must not share a handle")
	await t.await_request(configs)
	await t.await_request(patches)
	t.equal(http2.count(CONFIGS), 1)
	t.equal(http2.count(PATCHES), 1)

	t.test("the registry is released once the read settles, so a later read is free to run")
	# Left behind, the entry would hand every future caller a finished handle
	# holding an answer that never refreshes.
	var kit3 := _kit(t, false)
	var http3 = kit3["http"]
	var provider3 := FlockConfigProvider.new(kit3["http"], kit3["session"], kit3["events"], kit3["cache"])
	http3.routes = _route_table()
	await t.await_request(provider3.get_config("cfg-1"))
	provider3.clear_cache()
	await t.await_request(provider3.get_config("cfg-1"))
	t.equal(http3.count(CONFIG_ONE), 2, "a cleared provider must call again, not replay a stale handle")

	t.test("concurrent player-feature reads coalesce too")
	# Never snapshotted is no reason to fetch it twice.
	var kit4 := _kit(t)
	var http4 = kit4["http"]
	var provider4 := FlockConfigProvider.new(kit4["http"], kit4["session"], kit4["events"], kit4["cache"])
	http4.routes = _route_table()
	var f1 := provider4.get_player_features("p-1")
	var f2 := provider4.get_player_features("p-1")
	await t.await_request(f1)
	await t.await_request(f2)
	t.equal(http4.count(CONFIG_FEATURES), 1)


# ── The snapshot layer ───────────────────────────────────────────────────────

func _snapshot_cache(t) -> void:
	t.section("P2 — snapshot cache")

	var scope := "gv-1/config"

	# Online: the call is made and written through.
	var kit := _kit(t)
	var http = kit["http"]
	var cache: FlockCache = kit["cache"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], cache)
	http.routes = _route_table()
	await t.await_request(provider.get_config("cfg-1"))

	t.test("a successful read is written through to the snapshot store")
	t.check(cache.peek(scope, "game_config_cfg-1").found,
		"nothing was written for game_config_cfg-1")

	t.test("player features are NEVER written to disk")
	# They gate access, and a stale answer would grant or withhold it on the
	# strength of an old decision. The contrast with the line above is what
	# makes this assertion mean something.
	await t.await_request(provider.get_player_features("p-1"))
	var leaked := false
	for key in ["game_config_features_p-1", "game_config_player_p-1", "p-1"]:
		if cache.peek(scope, key).found:
			leaked = true
	t.check(not leaked, "a player's features reached the snapshot store")

	t.test("online, a second launch still calls rather than serving the snapshot")
	# The snapshot is not a freshness cache: read_through serves it only while
	# the transport believes it is offline, so a running game picks up a
	# dashboard edit instead of going stale.
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockConfigProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = _route_table()
	await t.await_request(provider2.get_config("cfg-1"))
	t.equal(http2.count(CONFIG_ONE), 1, "an online read must still call")

	t.test("offline, the snapshot answers with no call at all")
	var offline_kit := _kit(t, true, true)
	var offline_http = offline_kit["http"]
	var offline := FlockConfigProvider.new(
		offline_http, offline_kit["session"], offline_kit["events"], offline_kit["cache"])
	offline_http.routes = _route_table()
	var served: FlockResult = await t.await_request(offline.get_config("cfg-1"))
	t.check(served.ok, _describe(served))
	t.equal(offline_http.calls.size(), 0, "offline must not call")
	t.equal((served.value as FlockGameConfig).name, "by-id-hit")

	t.test("offline with nothing cached fails rather than hanging on a call")
	var cold := _kit(t, true, true)
	var cold_http = cold["http"]
	var cold_provider := FlockConfigProvider.new(
		cold_http, cold["session"], cold["events"], cold["cache"])
	cold_http.routes = _route_table()
	var missed: FlockResult = await t.await_request(cold_provider.get_config("cfg-never-fetched"))
	t.check(not missed.ok)
	t.equal(missed.error_code(), FlockError.NETWORK_UNREACHABLE)


# ── clear_cache ──────────────────────────────────────────────────────────────

func _clear_cache(t) -> void:
	t.section("P2 — clear_cache")

	var kit := _kit(t)
	var http = kit["http"]
	var cache: FlockCache = kit["cache"]
	var provider := FlockConfigProvider.new(http, kit["session"], kit["events"], cache)
	http.routes = _route_table()

	await t.await_request(provider.get_config("cfg-1"))
	await t.await_request(provider.get_configs())
	await t.await_request(provider.get_patches())
	await t.await_request(provider.get_player_features("p-1"))

	t.test("precondition: everything is cached")
	t.check(cache.peek("gv-1/config", "game_config_cfg-1").found)

	provider.clear_cache()

	t.test("the snapshot scope is gone")
	t.check(not cache.peek("gv-1/config", "game_config_cfg-1").found)
	t.check(not cache.peek("gv-1/config", "game_patch_all").found)

	t.test("the in-memory layer is gone too, so the next read calls again")
	var before: int = http.count(CONFIG_ONE)
	await t.await_request(provider.get_config("cfg-1"))
	t.equal(http.count(CONFIG_ONE), before + 1)

	t.test("the memoized player features are dropped as well")
	var features_before: int = http.count(CONFIG_FEATURES)
	await t.await_request(provider.get_player_features("p-1"))
	t.equal(http.count(CONFIG_FEATURES), features_before + 1)

	t.test("the all-patches latch is reset, not left claiming a fetch happened")
	var patches_before: int = http.count(PATCHES)
	await t.await_request(provider.get_patches())
	t.equal(http.count(PATCHES), patches_before + 1)


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("P2 — FlockClient -> Flock.game_config")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	t.test("game_config is null before initialize")
	t.check(client.game_config == null)

	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.enable_offline_cache = false

	t.test("initialize builds the provider")
	var result: FlockResult = client.initialize(config)
	t.check(result.ok, _describe(result))
	t.check(client.game_config is FlockConfigProvider)

	t.test("it is reachable as `game_config`, not as `config`")
	# `config` would collide with FlockConfig, the settings resource a project
	# authors — and this provider's own error text tells you to set a field on
	# that resource, so the two must not read as the same thing.
	t.check(not (client as Object).get_property_list().any(
		func(p: Dictionary) -> bool: return p["name"] == "config"),
		"a `config` member would be ambiguous with FlockConfig")

	client.free()


# ── Fixtures, copied off the live backend ────────────────────────────────────

## GET /v1/game_config -> result[0].data, verbatim.
const _QUEST_DATA := '[{"type": "dict", "value": {"key_1": {"type": "object", "value": [{"type": "string", "value": "idk", "type_name": "gameplay", "field_name": "Name"}, {"type": "string", "value": "idk", "type_name": "gameplay", "field_name": "Requirement"}, {"type": "integer", "value": 1, "type_name": "gameplay", "field_name": "Level"}], "type_name": "gameplay", "field_name": "QuestModel"}}, "type_name": "gameplay", "field_name": "Quest"}]'

## The same config's `schema` member, verbatim.
const _QUEST_SCHEMA := '[{"type": "dict", "schema": {"type": "object", "schema": [{"type": "string", "type_name": "gameplay", "field_name": "Name"}, {"type": "string", "type_name": "gameplay", "field_name": "Requirement"}, {"type": "integer", "type_name": "gameplay", "field_name": "Level"}], "type_name": "gameplay", "field_name": "QuestModel"}, "type_name": "gameplay", "field_name": "Quest"}]'

## The asset config's data — where `string?` and `integer?` actually appear.
const _ASSET_DATA := '[{"type": "list", "field_name": "assets", "type_name": "asset", "value": [{"type": "object", "field_name": "asset", "type_name": "asset", "value": [{"type": "string", "field_name": "id", "type_name": "asset", "value": "asset-1"}, {"type": "string", "field_name": "name", "type_name": "asset", "value": "iconTest.jpg"}, {"type": "string?", "field_name": "extension_type", "type_name": "asset", "value": "jpg"}, {"type": "integer?", "field_name": "size_bytes", "type_name": "asset", "value": 81081}, {"type": "string", "field_name": "download_url", "type_name": "asset", "value": "http://localhost:9002/x?X-Amz-Expires=500"}]}]}]'

const _ASSET_CONFIG := '{"id":"cfg-assets","name":"assets","game_id":"game-1","game_version_id":"gv-1","tag":"asset","data":' + _ASSET_DATA + ',"schema":null,"created_at":"","updated_at":""}'


func _config_payload(id: String, name: String, tag: String, data: String, schema: String) -> String:
	return '{"id":"%s","name":"%s","game_id":"game-1","game_version_id":"gv-1","tag":"%s","data":%s,"schema":%s,"created_at":"2026-06-18T00:00:00Z","updated_at":"2026-06-18T00:00:00Z"}' % [
		id, name, tag, data, schema]


func _patch_payload(id: String, name: String, config_id: String, data: String) -> String:
	return '{"id":"%s","name":"%s","game_config_id":"%s","data":%s,"created_at":"","updated_at":""}' % [
		id, name, config_id, data]


## [b]Registered specific-first.[/b] `Dictionary` iteration is insertion-ordered
## and the fake matches by substring, so a general route declared before a
## specific one silently swallows every call to it — the same first-match-wins
## trap the `/v1/player/login` prefix already cost this repo once. The backend's
## own router declares these in the same order for the same reason.
func _route_table() -> Dictionary:
	var quest := _config_payload("cfg-1", "GameplayTest", "gameplay", _QUEST_DATA, _QUEST_SCHEMA)
	var patched := _config_payload("cfg-patched", "TestConfig", "gameplay",
		'[{"type":"string","value":"what","type_name":"gameplay","field_name":"TestName"}]', "null")
	return {
		CONFIG_BY_NAME: [{"text": _enveloped_raw(
			_config_payload("cfg-1", "by-name-hit", "gameplay", _QUEST_DATA, _QUEST_SCHEMA))}],
		CONFIG_FEATURES: [{"text": _enveloped_raw(
			_config_payload("cfg-feat", "features", "feature", "[]", "null"))}],
		CONFIGS_VERSION: [{"text": _enveloped_raw("[" + quest + "]")}],
		CONFIG_PATCHED: [{"text": _enveloped_raw(patched)}],
		CONFIG_ONE: [{"text": _enveloped_raw(
			_config_payload("cfg-1", "by-id-hit", "gameplay", _QUEST_DATA, _QUEST_SCHEMA))}],
		CONFIGS: [{"text": _enveloped_raw("[" + quest + "," + _config_payload(
			"cfg-2", "second", "currency", "[]", "null").replace(
				'"game_version_id":"gv-1"', '"game_version_id":null') + "]")}],
		PATCHES_BY_CONFIG: [{"text": _enveloped_raw("[" + _patch_payload(
			"patch-1", "TestPatch", "cfg-patched",
			'[{"type":"string","value":"whatPatched","type_name":"gameplay","field_name":"TestName"}]')
			+ "]")}],
		PATCH_ONE: [{"text": _enveloped_raw(_patch_payload(
			"patch-1", "by-id-patch", "cfg-patched", "[]"))}],
		PATCHES: [{"text": _enveloped_raw("[" + _patch_payload(
			"patch-1", "TestPatch", "cfg-patched", "[]") + "]")}],
	}


## [b]The envelope a real 200 actually sends.[/b] `error` is an object carrying a
## null `code`, not null itself — which is what made every enveloped success read
## as an error until P1 fixed the decoder. A fixture with `"error": null` would
## pass against the bug.
func _enveloped_raw(result_json: String) -> String:
	return '{"error": {"code": null}, "response": {"message": null, "code": null}, "result": %s}' % [
		result_json]


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


func _kit(t, caching: bool = true, offline: bool = false) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	return {
		"http": http,
		"events": events,
		"cache": cache,
		"session": FlockSession.new(http, events, FlockTokenStore.new()),
	}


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
