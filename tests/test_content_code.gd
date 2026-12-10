extends RefCounted

## G8 — content code: typed classes generated from a game's own dashboard content.
##
## Everything but the read from the server runs here: naming, planning, the
## GDScript the generator writes (loaded and run, not only read), what it does on
## disk, the drift check, and the runtime helper the generated classes call. The
## content is real: [constant FIXTURE] holds the local backend's own answers.
## The C# output is compiled and run by the consumer project's C# slice, since
## this project builds no C#.

const AuthSuite := preload("res://tests/test_auth.gd")

const FIXTURE := "res://tests/content_code_fixture.json"

## A dot folder: Godot does not import it, so a run leaves nothing in the project.
const FOLDER := "res://.content_code_test"


## The player provider's one read the helper uses, answered without a server.
class AnsweringPlayer extends FlockPlayerProvider:
	var answer: FlockResult

	func _init() -> void:
		super(null, null, null)

	func get_my_data_by_template(_template_id: String) -> FlockRequest:
		return FlockRequest._completed_with(answer)


## Records the write the helper hands over, without sending it.
class RecordingPlayer extends FlockPlayerProvider:
	var sent: Array = []

	func _init() -> void:
		super(null, null, null)

	func update_player_data(player_data_id: String, fields: Dictionary) -> FlockRequest:
		sent.append([player_data_id, fields])
		return FlockRequest._succeeded(null)


func run(t) -> void:
	_delete_folder()
	_names(t)
	_planning(t)
	_values(t)
	_nullable_and_unknown(t)
	_refusals(t)
	_names_that_meet(t)
	_kept_values(t)
	_hash(t)
	_generated_code(t)
	_csharp_text(t)
	_disk(t)
	_drift(t)
	await _runtime(t)
	_entry_point(t)
	_delete_folder()


# ── Names ────────────────────────────────────────────────────────────────────

func _names(t) -> void:
	t.section("G8 — names made from authored names")
	var gen = FlockContentCodeGenerator

	t.test("authored names become the language's own casing")
	t.equal(gen.snake_case("QuestModel"), "quest_model")
	t.equal(gen.snake_case("download_url"), "download_url")
	t.equal(gen.snake_case("ElapsedSeconds"), "elapsed_seconds")
	t.equal(gen.pascal_case("game_currencies"), "GameCurrencies")
	t.equal(gen.pascal_case("100 Gems"), "_100Gems")
	t.equal(gen.constant_case("100 Gems"), "_100_GEMS")
	t.equal(gen.constant_case("YouRock"), "YOU_ROCK")

	t.test("a name in another script keeps its letters, and an unusable one gets a name")
	t.equal(gen.pascal_case("ذهب"), "ذهب")
	t.equal(gen.pascal_case("--"), "Unnamed")
	t.equal(gen.snake_case(""), "unnamed")
	t.equal([gen.constant_case("١٠ gems"), gen.pascal_case("١٠ gems")], ["_١٠_GEMS", "_١٠Gems"],
		"a name starting with a digit of another script gets an underscore")

	t.test("names that clean up to the same identifier are numbered, ignoring case")
	var taken := {}
	var made := [gen.unique(gen.snake_case("player_name"), taken, "_"),
		gen.unique(gen.snake_case("player name"), taken, "_"),
		gen.unique(gen.snake_case("Player-Name"), taken, "_")]
	t.equal(made, ["player_name", "player_name_2", "player_name_3"])
	var classes := {}
	t.equal([gen.unique("GameplayTestConfig", classes, ""), gen.unique("GameplaytestConfig", classes, "")],
		["GameplayTestConfig", "GameplaytestConfig2"], "two files differing only in case are one file on Windows")


# ── Planning ─────────────────────────────────────────────────────────────────

func _planning(t) -> void:
	t.section("G8 — planning the real content")
	var planned := FlockContentCodeGenerator.plan(_content())

	t.test("every config and template with a field list gets a class, in id order")
	t.equal(planned.error, "")
	var names: Array = planned.types.map(func(made): return made.name)
	t.equal(names, ["GameplayTestConfig", "TestConfig", "FeaturesConfig", "CurrenciesConfig",
		"AchievementsConfig", "AssetsConfig", "PlayerLevelTemplate", "CurrenciesTemplate",
		"AchievementRecordTemplate", "TestTemplate", "MatchScoreTemplate", "MatchTimeTemplate"])

	t.test("a config already named ...Config does not get the word twice")
	t.check(names.has("TestConfig") and not names.has("TestConfigConfig"))

	t.test("a nested object named like a member of its class moves aside, not the member")
	var level: Dictionary = _type(planned, "PlayerLevelTemplate")
	t.equal(level.fields[0].csharp, "Level")
	t.equal(level.fields[0].inner, "LevelFields")

	t.test("currencies are the wallet's game_currencies balances, which is where a grant is looked up")
	t.equal(planned.ids.FlockCurrencyId.map(func(id): return id.value), ["Shard", "Gold", "Coins", "Gems"])
	t.equal(planned.ids.FlockCurrencyId[1].gdscript, "GOLD")

	t.test("achievements are the achievements template's fields")
	t.equal(planned.ids.FlockAchievementId.map(func(id): return id.value), ["YouRock", "YouSuck"])

	t.test("shop items are named by name and valued by id, across every shop")
	var items: Array = planned.ids.FlockShopItemId
	t.equal(items.size(), 7)
	var gems: Array = items.filter(func(id): return id.about == "100 Gems")
	t.equal(gems[0].gdscript, "_100_GEMS")
	t.equal(gems[0].value, "01M60SP66VVH2JDHSMPTRRR1H7")

	t.test("the same content in another order plans the same names")
	var shuffled := _content()
	shuffled.configs.reverse()
	shuffled.templates.reverse()
	t.equal(FlockContentCodeGenerator.plan(shuffled).types.map(func(made): return made.name), names)


# ── Values ───────────────────────────────────────────────────────────────────

func _values(t) -> void:
	t.section("G8 — declared types")
	var planned := FlockContentCodeGenerator.plan(_content())

	t.test("a dict of objects is typed by its nested class")
	var quest: Dictionary = _type(planned, "GameplayTestConfig").fields[0]
	t.equal([quest.type, quest.entry.type, quest.entry.inner], ["dict", "object", "QuestModel"])

	t.test("a list of objects, with nullable members inside, is typed")
	var assets: Dictionary = _type(planned, "AssetsConfig")
	t.equal([assets.fields[0].type, assets.fields[0].entry.inner], ["list", "Asset"])
	var asset: Dictionary = assets.inners[0]
	t.equal(asset.fields.map(func(f): return [f.gdscript, f.type, f.nullable]), [
		["id", "string", false], ["name", "string", false], ["extension_type", "string", true],
		["size_bytes", "integer", true], ["download_url", "string", false]])

	t.test("two nested objects of one name in one file are told apart")
	var currencies: Dictionary = _type(planned, "CurrenciesConfig")
	t.equal(currencies.inners.map(func(inner): return inner.name), ["Currency", "Currency2"])


func _nullable_and_unknown(t) -> void:
	t.section("G8 — nullable containers and unknown types")
	var made: Dictionary = _plan_one("template", "Odd", [
		{"type": "list?", "field_name": "Tags", "schema": {"type": "string", "field_name": "tag"}},
		{"type": " Object? ", "field_name": "Pet", "schema": [{"type": "integer", "field_name": "Age"}]},
		{"type": "vector", "field_name": "Where"},
		{"type": "list", "field_name": "Grid", "schema": {"type": "list", "field_name": "row"}},
	])

	t.test("a nullable list is a list that may be null, not an unknown type, at any spacing or case")
	var tags: Dictionary = made.fields[0]
	t.equal([tags.type, tags.nullable, tags.entry.type], ["list", true, "string"])
	var pet: Dictionary = made.fields[1]
	t.equal([pet.type, pet.nullable, pet.inner], ["object", true, "PetFields"])

	t.test("an unknown type and a list of lists are carried as they arrived, never dropped")
	t.equal(made.fields[2].type, "raw")
	t.equal(made.fields[3].entry.type, "raw")
	t.check(made.fields.size() == 4, "a field the generator cannot type must still be saved back")


func _refusals(t) -> void:
	t.section("G8 — what the generator refuses")
	var gen = FlockContentCodeGenerator

	t.test("no content at all is refused rather than deleting every generated file")
	# Measured: a malformed X-Game-Version-ID answers 200 with empty lists.
	var empty := gen.plan({"configs": [], "templates": [], "shops": []})
	t.check(str(empty.error).contains("Check the game version"), str(empty.error))

	t.test("counter-case: one shop item alone is content, and plans")
	var one_item := {"configs": [], "templates": [], "shops": [FlockShop.from_dict(
		{"id": "s", "name": "S", "shop_items": [{"id": "i", "name": "Sword"}]})]}
	t.equal(gen.plan(one_item).error, "")

	t.test("a class the project already declares is refused, naming the script that declares it")
	var clash := gen.plan(_content(), {"gameplaytestconfig": "res://game/gameplay_test_config.gd"})
	t.check(str(clash.error).contains("res://game/gameplay_test_config.gd"), str(clash.error))
	t.test("a class Godot already has is refused")
	var engine := _content()
	engine.configs.append(FlockGameConfig.from_dict({"id": "zz", "name": "SceneReplication", "schema": []}))
	t.check(str(gen.plan(engine).error).contains("SceneReplicationConfig"))

	t.test("a config with no field list has no class, and says so")
	var bare := _content()
	bare.configs.append(FlockGameConfig.from_dict({"id": "zz", "name": "Bare", "schema": null}))
	var planned := gen.plan(bare)
	t.check(not planned.types.any(func(made): return made.name == "BareConfig"))
	t.check(planned.warnings.any(func(w): return w.contains("\"Bare\"")))

	t.test("member names that would break a script are changed")
	var words := [
		{"type": "string", "field_name": "class"}, {"type": "string", "field_name": "get"},
		{"type": "string", "field_name": "int"}, {"type": "string", "field_name": "save"},
		{"type": "string", "field_name": "Equals"}, {"type": "string", "field_name": "WordsTemplate"},
		{"type": "string", "field_name": "script"}]
	var made: Dictionary = _plan_one("template", "Words", words)
	t.equal(made.fields.map(func(f): return f.gdscript),
		["class_value", "get_value", "int_value", "save_2", "equals", "words_template", "script_2"])
	t.equal(made.fields.map(func(f): return f.csharp),
		["Class", "Get", "Int", "Save", "Equals2", "WordsTemplate2", "Script"])
	t.check(_emit_one(words) != null, "and the script loads")
	var reserved := gen.plan({"configs": [], "templates": [FlockPlayerTemplate.from_dict(
		{"id": "a", "name": "Words", "schema": words})], "shops": []})
	t.check(reserved.warnings.any(func(w): return w.contains("the generated class uses save itself")),
		"a reserved name is reported as the class's own, not as a second field")

	t.test("the output folder must be in the project and outside addons/")
	t.equal(gen.folder_error("res://flock/generated"), "")
	t.check(not gen.folder_error("res://addons/flock/generated").is_empty())
	t.check(not gen.folder_error("res://").is_empty())
	t.check(not gen.folder_error("user://generated").is_empty())
	t.check(not gen.folder_error("res://flock/../addons/flock").is_empty(), "a step back into addons/ is refused")
	t.check(not gen.folder_error("res://../outside").is_empty(), "a step out of the project is refused")
	t.check(not gen.folder_error("res://.").is_empty(), "the project root is refused")
	t.equal(gen.folder_error("res://flock//generated/"), "", "a doubled or trailing slash is the same folder")
	t.equal(gen.folder_error("res://content..gen"), "", "two dots inside a folder name are not a step back")


# ── Names that meet ──────────────────────────────────────────────────────────

func _names_that_meet(t) -> void:
	t.section("G8 — names that meet other names")
	var gen = FlockContentCodeGenerator

	t.test("a nested class named like a class of the project moves aside, and the script loads")
	var content := _content()
	var planned := gen.plan(content, {"asset": "res://game/asset.gd"})
	t.equal(_type(planned, "AssetsConfig").inners[0].name, "AssetFields")
	t.test("counter-case: without that class it keeps its name")
	t.equal(_type(gen.plan(_content()), "AssetsConfig").inners[0].name, "Asset")

	t.test("an autoload is a name taken too, top level and nested")
	var outside := gen.classes_outside("res://flock/generated")
	t.check(outside.has("flock"), "this host's Flock autoload is listed: " + str(outside.get("flock")))
	var game := {"configs": [FlockGameConfig.from_dict({"id": "a", "name": "Game", "schema": []})],
		"templates": [], "shops": []}
	t.check(str(gen.plan(game, {"gameconfig": "the autoload GameConfig"}).error).contains("the autoload GameConfig"))

	t.test("a nested class named like a generated class moves aside")
	var two := {"configs": [
		FlockGameConfig.from_dict({"id": "a", "name": "Holder", "schema": [
			{"type": "object", "field_name": "test_config", "schema": [{"type": "integer", "field_name": "N"}]}]}),
		FlockGameConfig.from_dict({"id": "b", "name": "TestConfig", "schema": []})], "templates": [], "shops": []}
	t.equal(_type(gen.plan(two), "HolderConfig").inners[0].name, "TestConfigFields")

	t.test("an object inside an object, named in a script without capitals, loads")
	var arabic := [{"type": "object", "field_name": "خارج", "schema": [
		{"type": "object", "field_name": "مستوى", "schema": [{"type": "integer", "field_name": "رقم"}]}]}]
	var script := _emit_one(arabic)
	t.check(script != null, "a nested class must not share a name with the member holding it")
	if script != null:
		var full := {"خارج": {"مستوى": {"رقم": 3}}}
		t.equal(_numbers(script.from_dictionary(full).to_dictionary()), _numbers(full))

	t.test("a field declared twice is written once, and the run says so")
	var twice := gen.plan({"configs": [], "templates": [FlockPlayerTemplate.from_dict({"id": "a", "name": "Twice",
		"schema": [{"type": "integer", "field_name": "A"}, {"type": "string", "field_name": "A"}]})], "shops": []})
	t.equal(twice.types[0].fields.size(), 1)
	t.check(twice.warnings.any(func(w): return w.contains("twice")))

	t.test("two authored names that meet are numbered, and the run says which")
	var swords := {"configs": [], "templates": [], "shops": [FlockShop.from_dict({"id": "s", "name": "S",
		"shop_items": [{"id": "i1", "name": "Sword"}, {"id": "i2", "name": "sword"}]})]}
	var numbered := gen.plan(swords)
	t.equal(numbered.ids.FlockShopItemId.map(func(id): return id.gdscript), ["SWORD", "SWORD_2"])
	t.check(numbered.warnings.any(func(w): return w.contains("SWORD_2")))

	t.test("an item with no name has no constant, and one listed in two shops has one")
	var shared := {"configs": [], "templates": [], "shops": [
		FlockShop.from_dict({"id": "s1", "name": "A", "shop_items": [{"id": "i1", "name": "Gem"}, {"id": "i2", "name": " "}]}),
		FlockShop.from_dict({"id": "s2", "name": "B", "shop_items": [{"id": "i1", "name": "Gem"}]})]}
	t.equal(gen.plan(shared).ids.FlockShopItemId.map(func(id): return id.value), ["i1"])

	t.test("a constant may not be a built-in type or a constant of RefCounted, and still loads")
	var odd_names := {"configs": [], "templates": [], "shops": [FlockShop.from_dict({"id": "s", "name": "S",
		"shop_items": [{"id": "i1", "name": "RID"}, {"id": "i2", "name": "Connect Deferred"},
			{"id": "i3", "name": "Flock Shop Item Id"}]})]}
	var odd_plan := gen.plan(odd_names)
	t.equal(odd_plan.ids.FlockShopItemId.map(func(id): return id.gdscript),
		["RID_VALUE", "CONNECT_DEFERRED_VALUE", "FLOCK_SHOP_ITEM_ID"])
	t.equal(odd_plan.ids.FlockShopItemId[2].csharp, "FlockShopItemId2", "a C# member may not take its class's name")
	t.check(_load(gen.emit(odd_plan, false, "v", "t")["flock_shop_item_id.gd"]) != null)

	t.test("no wallet template says the currencies are empty and how to fix it")
	var no_wallet := gen.plan({"configs": [], "templates": [], "shops": swords.shops})
	t.check(no_wallet.warnings.any(func(w): return w.contains("tagged \"currency\"")))
	t.test("counter-case: the real content has a wallet and says nothing about it")
	t.check(not gen.plan(_content()).warnings.any(func(w): return w.contains("tagged \"currency\"")))

	t.test("a line break in a name or tag cannot end a generated comment")
	var broken := {"configs": [FlockGameConfig.from_dict({"id": "a", "name": "Two\nLines x",
		"tag": "a\nb\u0085c", "schema": [{"type": "integer", "field_name": "N\nM"}]})], "templates": [],
		"shops": [FlockShop.from_dict({"id": "s", "name": "S", "shop_items": [{"id": "i", "name": "Gem\u0085Pack"}]})]}
	var broken_files := gen.emit(gen.plan(broken), true, "v", "t")
	var broken_script: Array = broken_files.keys().filter(func(path): return path.begins_with("configs/"))
	t.check(broken_script.size() == 1 and _load(broken_files[broken_script[0]]) != null, str(broken_files.keys()))
	t.check(not broken_files["csharp/FlockShopItemId.g.cs"].contains("\u0085"), "C# reads U+0085 as a line end")

	t.test("a name typed right to left keeps its direction marks, escaped, and the script loads")
	var marked := {"configs": [FlockGameConfig.from_dict({"id": "a", "name": "ذهب\u200f", "tag": "\u202bوسم",
		"schema": [{"type": "integer", "field_name": "عدد\u200f"}]})], "templates": [],
		"shops": [FlockShop.from_dict({"id": "s", "name": "S", "shop_items": [{"id": "i", "name": "١٠ gems"}]})]}
	var marked_files := gen.emit(gen.plan(marked), true, "v", "t")
	var marked_script: Array = marked_files.keys().filter(func(path): return path.begins_with("configs/"))
	t.check(marked_script.size() == 1 and _load(marked_files[marked_script[0]]) != null, str(marked_files.keys()))
	t.check(_load(marked_files["flock_shop_item_id.gd"]) != null, "a constant named after \"١٠ gems\" loads")
	if marked_script.size() == 1:
		var loaded := _load(marked_files[marked_script[0]])
		if loaded != null:
			t.equal(loaded.SOURCE_NAME, "ذهب\u200f", "the mark is kept in the value")
	t.check(not marked_files.values().any(func(text): return text.contains("\u200f") or text.contains("\u202b")),
		"no generated file carries a raw direction mark")


func _kept_values(t) -> void:
	t.section("G8 — a save never loses a value it could not read")
	var script := _emit_one([{"type": "integer", "field_name": "Score"}, {"type": "boolean?", "field_name": "Seen"},
		{"type": "string", "field_name": "Name"}])

	t.test("a value of another type is sent back as the row held it")
	var row: Object = script.from_dictionary({"Score": "5", "Seen": 1, "Name": 7})
	t.equal([row.score, row.seen, row.name], [0, null, ""], "it reads as empty")
	t.equal(row.to_dictionary(), {"Score": "5", "Seen": 1, "Name": 7})

	t.test("counter-case: a value the game changed is sent as changed")
	row.score = 9
	row.name = "Sara"
	t.equal(row.to_dictionary(), {"Score": 9, "Seen": 1, "Name": "Sara"})

	t.test("counter-case: a value that was read is sent as the member holds it")
	var read: Object = script.from_dictionary({"Score": 4.0, "Seen": true, "Name": ""})
	t.equal(read.to_dictionary(), {"Score": 4, "Seen": true, "Name": ""})


# ── The hash ─────────────────────────────────────────────────────────────────

func _hash(t) -> void:
	t.section("G8 — the content hash")
	var gen = FlockContentCodeGenerator
	var base := gen.content_hash(gen.emit(gen.plan(_content()), true, "v", "t"))

	t.test("the same content hashes the same, whatever the time or the order it arrived in")
	var shuffled := _content()
	shuffled.templates.reverse()
	t.equal(gen.content_hash(gen.emit(gen.plan(shuffled), true, "v", "another time")), base)

	t.test("a price change is not a content change: no price is written into the code")
	var priced := _content()
	priced.shops[0].shop_items[0].price = 9999
	t.equal(gen.content_hash(gen.emit(gen.plan(priced), true, "v", "t")), base)

	t.test("counter-case: a new field is a content change")
	var grown := _content()
	(grown.templates[0].schema as Array).append({"type": "integer", "field_name": "Extra"})
	t.check(gen.content_hash(gen.emit(gen.plan(grown), true, "v", "t")) != base)

	t.test("counter-case: a project that adds C# no longer matches")
	t.check(gen.content_hash(gen.emit(gen.plan(_content()), false, "v", "t")) != base)


# ── The GDScript it writes, loaded and run ───────────────────────────────────

func _generated_code(t) -> void:
	t.section("G8 — the generated GDScript, loaded and run")
	var files := FlockContentCodeGenerator.emit(FlockContentCodeGenerator.plan(_content()), false, "v", "t")
	var content := _content()

	t.test("every generated script loads")
	for path in files:
		if path.ends_with(".gd"):
			t.check(_load(files[path]) != null, path)

	t.test("every config reads its real values and writes back exactly what it read")
	for config in content.configs:
		_round_trip(t, files, "configs", config)
	t.test("every template reads its real defaults and writes back exactly what it read")
	for template in content.templates:
		_round_trip(t, files, "templates", template)

	t.test("typed members hold typed values")
	var quest: Object = _load(files["configs/gameplay_test_config.gd"]).from_dictionary(content.configs[0].data.to_dictionary())
	t.equal(quest.quest["key_1"].level, 1)
	t.equal(typeof(quest.quest["key_1"].level), TYPE_INT, "a JSON number arrives as a float and is read as an int")
	var asset: Object = _load(files["configs/assets_config.gd"]).from_dictionary(_config(content, "assets").data.to_dictionary())
	t.equal(asset.assets[0].size_bytes, 81081)

	t.test("a value of the wrong type, or missing, reads as the type's empty value; a nullable one as null")
	var empty: Object = _load(files["configs/assets_config.gd"]).from_dictionary(
		{"assets": [{"id": 7, "size_bytes": "lots"}]})
	t.equal([empty.assets[0].id, empty.assets[0].size_bytes, empty.assets[0].name], ["", null, ""])
	t.equal(_load(files["configs/gameplay_test_config.gd"]).from_dictionary("not an object").quest, {})

	t.test("a nullable list, a nullable object and an unknown type survive a round trip, null or not")
	var odd := _emit_one([
		{"type": "list?", "field_name": "Tags", "schema": {"type": "string", "field_name": "tag"}},
		{"type": "object?", "field_name": "Pet", "schema": [{"type": "integer", "field_name": "Age"}]},
		{"type": "vector", "field_name": "Where"},
		{"type": "dict", "field_name": "Counts", "schema": {"type": "integer?", "field_name": "count"}}])
	var full := {"Tags": ["a", "b"], "Pet": {"Age": 3}, "Where": {"x": 1}, "Counts": {"a": 1, "b": null}}
	t.equal(odd.from_dictionary(full).to_dictionary(), full)
	var nulls := {"Tags": null, "Pet": null, "Where": null, "Counts": {}}
	t.equal(odd.from_dictionary(nulls).to_dictionary(), nulls)

	t.test("the id classes hold the wire values")
	var ids: Object = _load(files["flock_currency_id.gd"])
	t.equal(ids.GOLD, "Gold")
	t.equal(_load(files["flock_achievement_id.gd"]).YOU_ROCK, "YouRock")
	t.equal(_load(files["flock_shop_item_id.gd"])._100_GEMS, "01M60SP66VVH2JDHSMPTRRR1H7")

	t.test("every file but the manifest is covered by the manifest's hash")
	t.check(files[FlockContentCodeGenerator.MANIFEST_FILE].contains(FlockContentCodeGenerator.content_hash(files)))


func _round_trip(t, files: Dictionary, folder: String, source: Object) -> void:
	var path := "%s/%s.gd" % [folder, FlockContentCodeGenerator.snake_case(
		FlockContentCodeGenerator.pascal_case(source.name) + ("Config" if folder == "configs" else "Template"))]
	if source.name == "TestConfig":
		path = "configs/test_config.gd"
	var script := _load(files.get(path, ""))
	if script == null:
		t.check(false, "no script at " + path)
		return
	var values: Dictionary = source.data.to_dictionary()
	var written: Dictionary = script.from_dictionary(values).to_dictionary()
	# Every declared field goes out, authored or not: the server refuses a save
	# that leaves one out. What was authored comes back unchanged.
	var declared: Array = (source.schema as Array).map(func(entry): return entry.field_name)
	t.equal(written.keys(), declared, source.name + " writes every declared field")
	for key in values:
		t.equal(_numbers(written.get(key)), _numbers(values[key]), "%s.%s" % [source.name, key])


## Every number as a float, at any depth. JSON hands an integer over as 1.0 and
## the generated class writes it back as 1, which is what the server declares.
func _numbers(value: Variant) -> Variant:
	if typeof(value) == TYPE_INT:
		return float(value)
	if typeof(value) == TYPE_ARRAY:
		return (value as Array).map(_numbers)
	if typeof(value) == TYPE_DICTIONARY:
		var out := {}
		for key in value:
			out[key] = _numbers(value[key])
		return out
	return value


func _csharp_text(t) -> void:
	t.section("G8 — the generated C#, as text")
	var files := FlockContentCodeGenerator.emit(FlockContentCodeGenerator.plan(_content()), true, "v", "t")

	t.test("C# is written only when asked, one file per class")
	t.check(files.has("csharp/GameplayTestConfig.g.cs") and files.has("csharp/FlockShopItemId.g.cs"))
	t.check(not FlockContentCodeGenerator.emit(FlockContentCodeGenerator.plan(_content()), false, "v", "t")
		.keys().any(func(path): return path.begins_with("csharp/")))

	t.test("a C# string literal escapes what the author typed")
	t.equal(FlockContentCodeCsharp._quote("a\"b\\c\nd"), "\"a\\\"b\\\\c\\u000ad\"")

	t.test("every type a C# file names is written in full, so a nested class cannot change its meaning")
	var level: String = files["csharp/PlayerLevelTemplate.g.cs"]
	t.check(level.contains("public global::Flock.Generated.PlayerLevelTemplate.LevelFields Level { get; set; }"))
	t.check(level.contains("global::Flock.FlockClient.Player.GetMyDataByTemplateAsync"))

	t.test("a row's and a config's values are read with the conversion method ToDictionary()")
	t.check(level.contains("FromDictionary(row.Data.ToDictionary());"))
	t.check(files["csharp/GameplayTestConfig.g.cs"].contains("FromDictionary(data.ToDictionary()));"))

	t.test("whether a project builds C# is read from a .csproj beside project.godot")
	# A folder of its own, never res://: CI's .NET jobs write a .csproj into this test host.
	DirAccess.make_dir_recursive_absolute(FOLDER)
	for file in DirAccess.get_files_at(FOLDER):
		DirAccess.remove_absolute(FOLDER + "/" + file)
	_write(FOLDER + "/project.godot", "")
	t.check(not FlockContentCodeGenerator.project_has_csharp(FOLDER), "a folder with no .csproj builds no C#")
	DirAccess.remove_absolute(FOLDER + "/project.godot")
	_write(FOLDER + "/Game.csproj", "<Project />")
	t.check(FlockContentCodeGenerator.project_has_csharp(FOLDER))
	DirAccess.remove_absolute(FOLDER + "/Game.csproj")


# ── Disk ─────────────────────────────────────────────────────────────────────

func _disk(t) -> void:
	t.section("G8 — writing the folder")
	var gen = FlockContentCodeGenerator
	var files := gen.emit(gen.plan(_content()), true, "v", "t")
	_delete_folder()

	t.test("a first run writes every file")
	var first := gen.write(FOLDER, files)
	t.equal([first.error, first.written, first.removed], ["", files.size(), 0])

	t.test("a second run of the same content touches nothing, the manifest's time included")
	var again := gen.write(FOLDER, gen.emit(gen.plan(_content()), true, "v", "a later time"))
	t.equal([again.error, again.written, again.removed], ["", 0, 0])
	t.check(FileAccess.get_file_as_string(FOLDER + "/flock_content.gd").contains("\"t\""))

	t.test("a file the dashboard no longer has is removed, with its .uid; the game's own files stay")
	_write(FOLDER + "/configs/gone_config.gd", gen.BANNER_GDSCRIPT + "\nextends RefCounted\n")
	_write(FOLDER + "/configs/gone_config.gd.uid", "uid://x")
	_write(FOLDER + "/configs/my_own.gd", "extends RefCounted\n")
	_write(FOLDER + "/configs/deeper/my_notes.cs", "// mine\n")
	var cleaned := gen.write(FOLDER, files)
	t.equal(cleaned.removed, 1)
	t.check(not FileAccess.file_exists(FOLDER + "/configs/gone_config.gd"))
	t.check(not FileAccess.file_exists(FOLDER + "/configs/gone_config.gd.uid"))
	t.check(FileAccess.file_exists(FOLDER + "/configs/my_own.gd"))
	t.check(FileAccess.file_exists(FOLDER + "/configs/deeper/my_notes.cs"))

	t.test("a game's own file where a generated one goes stops the run before anything is written")
	_write(FOLDER + "/flock_shop_item_id.gd", "# my own ids\nextends RefCounted\n")
	var changed := gen.emit(gen.plan(_content()), false, "v", "t")
	var refused := gen.write(FOLDER, changed)
	t.check(str(refused.error).contains("flock_shop_item_id.gd"), str(refused.error))
	t.equal(FileAccess.get_file_as_string(FOLDER + "/flock_shop_item_id.gd"), "# my own ids\nextends RefCounted\n")
	t.check(FileAccess.file_exists(FOLDER + "/csharp/GameplayTestConfig.g.cs"), "nothing was removed either")

	t.test("renaming only the capitals of a name keeps the file the run wrote")
	var lower_case := {"csharp/XpBoostConfig.g.cs": gen.BANNER_CSHARP + "\n// one\n", gen.MANIFEST_FILE: gen.BANNER_GDSCRIPT + "\nconst CONTENT_HASH := \"a\"\n"}
	var upper_case := {"csharp/XPBoostConfig.g.cs": gen.BANNER_CSHARP + "\n// two\n", gen.MANIFEST_FILE: gen.BANNER_GDSCRIPT + "\nconst CONTENT_HASH := \"b\"\n"}
	_delete_folder()
	gen.write(FOLDER, lower_case)
	var renamed := gen.write(FOLDER, upper_case)
	# Where the disk tells capitals apart the old spelling is another file, and is removed; elsewhere it is the same file.
	var case_sensitive := DirAccess.open(FOLDER).is_case_sensitive(ProjectSettings.globalize_path(FOLDER))
	t.equal([renamed.error, renamed.get("removed")], ["", 1 if case_sensitive else 0])
	t.check(FileAccess.file_exists(FOLDER + "/csharp/XPBoostConfig.g.cs"), "the C# file is still there")
	_delete_folder()
	gen.write(FOLDER, files)
	_write(FOLDER + "/flock_shop_item_id.gd", "# my own ids\nextends RefCounted\n")

	t.test("counter-case: the same file carrying the banner is replaced")
	_write(FOLDER + "/flock_shop_item_id.gd", gen.BANNER_GDSCRIPT + "\n")
	t.equal(gen.write(FOLDER, files).error, "")

	t.test("renaming only the capitals removes the old file where the file system tells them apart")
	var present: Array[String] = ["r/csharp/XpBoostConfig.g.cs", "r/flock_content.gd"]
	t.equal(gen.left_over_of(present, "r", upper_case, true), ["r/csharp/XpBoostConfig.g.cs"])
	t.equal(gen.left_over_of(present, "r", upper_case, false), [], "counter-case: where it ignores case, it is kept")

	t.test("a file that cannot be removed is named, and not counted as removed")
	var stuck := FOLDER + "/configs/stuck_config.gd"
	_write(stuck, gen.BANNER_GDSCRIPT + "\n")
	if FileAccess.set_read_only_attribute(ProjectSettings.globalize_path(stuck), true) == OK:
		var blocked := gen.write(FOLDER, files)
		FileAccess.set_read_only_attribute(ProjectSettings.globalize_path(stuck), false)
		t.check(str(blocked.error).contains("stuck_config.gd") and str(blocked.error).contains("then generate again"),
			str(blocked.error))
		t.equal(blocked.get("removed"), 0)
	else:
		print("    (this file system cannot mark a file read-only, so the refused removal is not exercised)")
	t.equal([gen.write(FOLDER, files).error, FileAccess.file_exists(stuck)], ["", false],
		"counter-case: once it can be removed, it is")


func _drift(t) -> void:
	t.section("G8 — the drift check")
	var gen = FlockContentCodeGenerator
	var files := gen.emit(gen.plan(_content()), true, "v", "t")
	_delete_folder()

	t.test("a folder never generated says so")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_NEVER_GENERATED)

	gen.write(FOLDER, files)
	t.test("the folder just written is current")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_CURRENT)
	t.test("another game version is reported as that")
	t.equal(gen.compare(FOLDER, "other", files), gen.STATUS_VERSION_CHANGED)
	t.test("changed content is reported as that")
	var grown := _content()
	(grown.configs[0].schema as Array).append({"type": "integer", "field_name": "Extra"})
	t.equal(gen.compare(FOLDER, "v", gen.emit(gen.plan(grown), true, "v", "t")), gen.STATUS_CONTENT_CHANGED)

	t.test("a generated file edited by hand is reported, and so is one deleted")
	var edited := FOLDER + "/configs/gameplay_test_config.gd"
	var original := FileAccess.get_file_as_string(edited)
	_write(edited, original + "\n# a line of mine\n")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_FILES_CHANGED)
	_write(edited, original)
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_CURRENT, "counter-case: put back, it is current again")
	DirAccess.remove_absolute(FOLDER + "/csharp/TestConfig.g.cs")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_FILES_CHANGED)

	t.test("a generated file the content no longer has is reported")
	gen.write(FOLDER, files)
	_write(FOLDER + "/configs/gone_config.gd", gen.BANNER_GDSCRIPT + "\nextends RefCounted\n")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_FILES_LEFT_OVER)
	DirAccess.remove_absolute(FOLDER + "/configs/gone_config.gd")
	t.equal(gen.compare(FOLDER, "v", files), gen.STATUS_CURRENT, "counter-case: once it is gone, it is current")
	t.check(not FlockContentCodeGenerator.STATUS_FILES_LEFT_OVER.is_empty()
		and load("res://addons/flock/editor/content_code.gd")._changed_message(gen.STATUS_FILES_LEFT_OVER, FOLDER)
			.contains("Generate it again"), "the headless check has words for it")


# ── Runtime ──────────────────────────────────────────────────────────────────

func _runtime(t) -> void:
	t.section("G8 — what generated classes call at runtime")
	var values = FlockContentValues

	t.test("numbers read as the declared type; anything else as empty, or null when allowed")
	t.equal([values.to_int(2.0), values.to_int("2"), values.to_int(null, true)], [2, 0, null])
	t.equal([values.to_float(1), values.to_bool(1), values.to_text(3, true)], [1.0, false, null])

	t.test("a nested object, list and dictionary go to the server as plain values")
	var script := _emit_one([{"type": "integer", "field_name": "Age"}])
	var inner: Object = script.from_dictionary({"Age": 4})
	t.equal(values.to_wire({"pets": [inner], "n": 1}), {"pets": [{"Age": 4}], "n": 1})

	t.test("a config read hands the generated class the resolved values")
	var kit := _kit(t)
	var provider := FlockGameConfigProvider.new(kit.http, kit.session, kit.events, kit.cache)
	kit.http.routes = {
		"/v1/game_patch/config/cfg-1": [{"text": _enveloped("[]")}],
		"/v1/game_config/cfg-1": [{"text": _enveloped(JSON.stringify({"id": "cfg-1", "name": "N", "tag": "gameplay",
			"data": [{"type": "integer", "field_name": "Age", "value": 9}]}))}],
	}
	var read: FlockResult = await t.await_request(values.read_config("cfg-1", script.from_dictionary, provider))
	t.check(read.ok, str(read.error))
	t.equal(read.value.age if read.ok else null, 9)

	t.test("a failed config read is passed on, not turned into empty values")
	kit.http.routes["/v1/game_patch/config/cfg-2"] = [{"status": 500, "text": '{"detail":{"code":"x","message":"boom"}}'}]
	var failed: FlockResult = await t.await_request(values.read_config("cfg-2", script.from_dictionary, provider))
	t.check(not failed.ok)

	t.test("a row read carries the row id, so save writes back to that row")
	var player := AnsweringPlayer.new()
	player.answer = FlockResult.success(FlockPlayerData.from_dict({"id": "row-7",
		"data": [{"type": "integer", "field_name": "Age", "value": 5}]}))
	var row: FlockResult = await t.await_request(values.read_my_row("tpl", script.from_dictionary, player))
	t.equal([row.value.player_data_id, row.value.age], ["row-7", 5])

	t.test("no row yet is a success with no value")
	player.answer = FlockResult.success(null)
	var none: FlockResult = await t.await_request(values.read_my_row("tpl", script.from_dictionary, player))
	t.check(none.ok and none.value == null)

	t.test("save sends every member to the row it was read from")
	var writer := RecordingPlayer.new()
	await t.await_request(values.save_row("row-7", row.value.to_dictionary(), writer))
	t.equal(writer.sent, [["row-7", {"Age": 5}]])

	t.test("counter-case: saving something never read is refused, and nothing is sent")
	var unread: FlockResult = await t.await_request(values.save_row("", {"Age": 1}, writer))
	t.equal(unread.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(writer.sent.size(), 1)

	t.test("before the SDK is initialized, a generated read finds the autoload and says so")
	# The production path: no provider handed in, so the autoload is looked up.
	var autoload: Node = t.root.get_node_or_null(^"Flock")
	t.check(autoload != null and autoload.game_config == null, "this host's autoload is present and not initialized")
	var early: FlockResult = await t.await_request(values.read_config("cfg-1", script.from_dictionary))
	t.equal(early.error_code(), FlockError.NOT_INITIALIZED)


func _entry_point(t) -> void:
	t.section("G8 — the headless entry point")
	t.test("the script a game's CI runs loads")
	t.check(load("res://addons/flock/editor/content_code.gd") != null)


# ── Helpers ──────────────────────────────────────────────────────────────────

func _content() -> Dictionary:
	var raw: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	return {
		"configs": raw.configs.map(func(row): return FlockGameConfig.from_dict(row)),
		"templates": raw.templates.map(func(row): return FlockPlayerTemplate.from_dict(row)),
		"shops": raw.shops.map(func(row): return FlockShop.from_dict(row)),
	}


func _config(content: Dictionary, name: String) -> FlockGameConfig:
	for config in content.configs:
		if config.name == name:
			return config
	return null


func _type(planned: Dictionary, name: String) -> Dictionary:
	for made in planned.types:
		if made.name == name:
			return made
	return {}


func _plan_one(kind: String, name: String, schema: Array) -> Dictionary:
	var row := {"id": "only", "name": name, "tag": "gameplay", "schema": schema}
	var content := {"configs": [], "templates": [], "shops": []}
	if kind == "config":
		content.configs = [FlockGameConfig.from_dict(row)]
	else:
		content.templates = [FlockPlayerTemplate.from_dict(row)]
	return FlockContentCodeGenerator.plan(content).types[0]


## A one-template generation, loaded.
func _emit_one(schema: Array) -> GDScript:
	var row := {"id": "only", "name": "Odd", "tag": "gameplay", "schema": schema}
	var files := FlockContentCodeGenerator.emit(FlockContentCodeGenerator.plan(
		{"configs": [], "templates": [FlockPlayerTemplate.from_dict(row)], "shops": []}), false, "v", "t")
	return _load(files["templates/odd_template.gd"])


## Loads generated source the way the project would, minus the class name: a
## test that registered global classes would leave them behind in this project.
func _load(source: String) -> GDScript:
	if source.is_empty():
		return null
	var script := GDScript.new()
	script.source_code = source.replace("\nclass_name ", "\n# class_name ")
	return script if script.reload() == OK else null


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _enveloped(result_json: String) -> String:
	return '{"error": {"code": null}, "response": {"message": null, "code": null}, "result": %s}' % [result_json]


func _kit(t) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	return {"http": http, "events": events, "cache": FlockCache.new(null, func() -> bool: return false),
		"session": FlockSession.new(http, events, FlockTokenStore.new())}


func _delete_folder() -> void:
	_delete_tree(ProjectSettings.globalize_path(FOLDER))


func _delete_tree(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for file_name in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in DirAccess.get_directories_at(path):
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)
