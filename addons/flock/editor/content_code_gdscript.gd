@tool
class_name FlockContentCodeGdscript
extends RefCounted

## Renders [method FlockContentCodeGenerator.plan]'s types as GDScript.
##
## [b]A generated script never names its own class.[/b] Until the editor has
## scanned the folder, a [code]class_name[/code] is not known to the project, and
## a script referring to its own name would fail to load; [code]new()[/code] and
## nested class names need no registration.

## How each id class is used, shown in its doc comment.
const _ID_EXAMPLES := {
	"FlockShopItemId": "Flock.shop.purchase(FlockShopItemId.%s)",
	"FlockCurrencyId": "Flock.player.add_game_funds(FlockCurrencyId.%s, 50)",
	"FlockAchievementId": "Flock.player.unlock_achievement(FlockAchievementId.%s)",
}

const _SCALAR := {
	"string": ["String", "\"\"", "to_text"],
	"datetime": ["String", "\"\"", "to_text"],
	"integer": ["int", "0", "to_int"],
	"float": ["float", "0.0", "to_float"],
	"boolean": ["bool", "false", "to_bool"],
}


static func emit(planned: Dictionary) -> Dictionary:
	var files := {}
	for made in planned.types:
		var folder := "configs" if made.kind == "config" else "templates"
		files["%s/%s.gd" % [folder, made.file]] = _type(made)
	for id_class in FlockContentCodeGenerator.ID_CLASSES:
		files[FlockContentCodeGenerator.snake_case(id_class) + ".gd"] = _ids(id_class, planned.ids[id_class])
	return files


static func manifest(version_id: String, hash: String, generated_at: String, counts: Dictionary) -> String:
	var lines := [
		FlockContentCodeGenerator.BANNER_GDSCRIPT,
		"class_name FlockContent",
		"extends RefCounted",
		"",
		"## Which dashboard content the generated classes beside this file were made from.",
		"",
		"const GAME_VERSION_ID := %s" % [_quote(version_id)],
		"const CONTENT_HASH := %s" % [_quote(hash)],
		"const GENERATED_AT_UTC := %s" % [_quote(generated_at)],
	]
	for name in counts:
		lines.append("const %s := %d" % [name, counts[name]])
	return "\n".join(lines) + "\n"


static func _ids(id_class: String, ids: Array) -> String:
	var example: String = ids[0].gdscript if not ids.is_empty() else "NAME"
	var lines := [
		FlockContentCodeGenerator.BANNER_GDSCRIPT,
		"class_name " + id_class,
		"extends RefCounted",
		"",
		"## " + FlockContentCodeGenerator.ID_CLASSES[id_class],
		"##",
		"## [codeblock]",
		"## " + (_ID_EXAMPLES[id_class] % [example]),
		"## [/codeblock]",
	]
	for id in ids:
		lines.append_array(["", "## " + _one_line(id.about), "const %s := %s" % [id.gdscript, _quote(id.value)]])
	return "\n".join(lines) + "\n"


static func _type(made: Dictionary) -> String:
	var is_config: bool = made.kind == "config"
	var example := "fetch()" if is_config else "fetch_mine()"
	var lines := [
		FlockContentCodeGenerator.BANNER_GDSCRIPT,
		"class_name " + made.name,
		"extends RefCounted",
		"",
		"## The %s %s from the dashboard (tag %s), as typed members." % [
			"config" if is_config else "player template", _quote(_one_line(made.source_name)),
			_quote(_one_line(made.source_tag))],
		"##",
		"## [codeblock]",
		"## var result: FlockResult = await %s.%s.completed" % [made.name, example],
		"## if result.ok%s:" % ["" if is_config else " and result.value != null"],
		"##     var %s: %s = result.value" % ["config" if is_config else "row", made.name],
		"## [/codeblock]",
		"",
		"const SOURCE_ID := " + _quote(made.source_id),
		"const SOURCE_NAME := " + _quote(made.source_name),
		"const SOURCE_TAG := " + _quote(made.source_tag),
	]
	if not is_config:
		lines.append_array(["", "## The player data row this was read from; [method save] writes back to it.",
			"var player_data_id: String = \"\""])
	lines.append_array(_members(made.fields))

	if is_config:
		lines.append_array(["", "",
			"## Reads this config: for a signed-in player, their own values; otherwise its patch when",
			"## there is one. Completes with %s." % [_with_article(made.name)],
			"static func fetch() -> FlockRequest:",
			"\treturn FlockContentValues.read_config(SOURCE_ID, from_dictionary)"])
	else:
		lines.append_array(["", "",
			"## Reads the signed-in player's row. Completes with %s, or a null value" % [_with_article(made.name)],
			"## when the player has no row for this template yet.",
			"static func fetch_mine() -> FlockRequest:",
			"\treturn FlockContentValues.read_my_row(SOURCE_ID, from_dictionary)",
			"", "",
			"## Writes every member back to the row it was read from. Completes with a [FlockCommandResult].",
			"func save() -> FlockRequest:",
			"\treturn FlockContentValues.save_row(player_data_id, to_dictionary())"])

	lines.append_array(_conversions(made.fields, "RefCounted"))
	for inner in made.inners:
		lines.append_array(["", "", "## The fields of the nested object %s." % [_quote(_one_line(inner.source))],
			"class %s extends RefCounted:" % [inner.name]])
		var body: Array = _members(inner.fields) + _conversions(inner.fields, inner.name)
		for line in body:
			lines.append("\t" + line if not line.is_empty() else "")
	return "\n".join(lines) + "\n"


static func _members(fields: Array) -> Array:
	var lines: Array = ["",
		"## The values this was read from, so [method to_dictionary] can send back one it could not read.",
		"var _received: Dictionary = {}"]
	for field in fields:
		lines.append_array(["", "## %s: %s." % [_quote(_one_line(field.wire)), _describe(field)],
			"var %s: %s = %s" % [field.gdscript, _declared_type(field), _default(field)]])
	return lines


static func _conversions(fields: Array, returns: String) -> Array:
	var lines: Array = ["", "",
		"static func from_dictionary(_values: Variant) -> %s:" % [returns],
		"\tvar _fields := FlockContentValues.fields_of(_values)",
		"\tvar _out := new()",
		"\t_out._received = _fields"]
	for field in fields:
		lines.append("\t" + _assign(field, "_fields.get(%s)" % [_quote(field.wire)]))
	lines.append_array(["\treturn _out", "", "",
		"func to_dictionary() -> Dictionary:",
		"\treturn {"])
	for field in fields:
		var value: String = field.gdscript
		if field.type in _SCALAR:
			value = "FlockContentValues.kept(%s, _received.get(%s), %s)" % [
				field.gdscript, _quote(field.wire), _quote(field.declared)]
		elif field.type != "raw":
			value = "FlockContentValues.to_wire(%s)" % [field.gdscript]
		lines.append("\t\t%s: %s," % [_quote(field.wire), value])
	lines.append("\t}")
	return lines


# ── One value ────────────────────────────────────────────────────────────────

static func _declared_type(value: Dictionary) -> String:
	if value.nullable or value.type == "raw":
		return value.inner if value.type == "object" else "Variant"
	if value.type in _SCALAR:
		return _SCALAR[value.type][0]
	if value.type == "object":
		return value.inner
	var entry := _entry_type(value.entry)
	if value.type == "list":
		return "Array[%s]" % [entry] if not entry.is_empty() else "Array"
	return "Dictionary[String, %s]" % [entry] if not entry.is_empty() else "Dictionary"


## The element type a typed list or dictionary can declare, or empty when its
## entries may be null or are carried as they arrived.
static func _entry_type(entry: Dictionary) -> String:
	if entry.nullable or entry.type == "raw":
		return ""
	return _SCALAR[entry.type][0] if entry.type in _SCALAR else entry.inner


static func _default(value: Dictionary) -> String:
	if value.nullable or value.type == "raw":
		return "null"
	if value.type in _SCALAR:
		return _SCALAR[value.type][1]
	if value.type == "object":
		return value.inner + ".new()"
	return "[]" if value.type == "list" else "{}"


static func _assign(field: Dictionary, source: String) -> String:
	var expression := _read(field, source)
	if field.type in ["list", "dict"] and not field.nullable and not _entry_type(field.entry).is_empty():
		return "_out.%s.assign(%s)" % [field.gdscript, expression]
	return "_out.%s = %s" % [field.gdscript, expression]


## The expression reading [param source] into the value's type.
static func _read(value: Dictionary, source: String) -> String:
	match value.type:
		"raw":
			return source
		"object":
			if value.nullable:
				return "FlockContentValues.or_null(%s, %s.from_dictionary)" % [source, value.inner]
			return "%s.from_dictionary(%s)" % [value.inner, source]
		"list", "dict":
			var helper := "to_list" if value.type == "list" else "to_map"
			if value.nullable:
				return "FlockContentValues.or_null(%s, func(_value): return FlockContentValues.%s(_value, %s))" \
					% [source, helper, _reader(value.entry)]
			return "FlockContentValues.%s(%s, %s)" % [helper, source, _reader(value.entry)]
	var scalar: String = "FlockContentValues." + _SCALAR[value.type][2]
	return "%s(%s, true)" % [scalar, source] if value.nullable else "%s(%s)" % [scalar, source]


## A Callable reading one entry of a list or dictionary.
static func _reader(entry: Dictionary) -> String:
	if entry.type == "raw":
		return "func(_entry): return _entry"
	if entry.type == "object" and not entry.nullable:
		return entry.inner + ".from_dictionary"
	if entry.type in _SCALAR and not entry.nullable:
		return "FlockContentValues." + _SCALAR[entry.type][2]
	return "func(_entry): return " + _read(entry, "_entry")


static func _describe(value: Dictionary) -> String:
	var text: String
	match value.type:
		"object":
			text = _with_article(value.inner)
		"list", "dict":
			var entries := "values kept as they arrived" if value.entry.type == "raw" \
				else _describe(value.entry).trim_prefix("a ").trim_prefix("an ")
			text = "a %s of %s" % ["list" if value.type == "list" else "dictionary", entries]
		"raw":
			text = "kept as it arrived (declared %s)" % [_quote(value.declared)] if not value.declared.is_empty() \
				else "kept as it arrived"
		_:
			text = _with_article(value.type)
	return text + (", or null" if value.nullable and value.type != "raw" else "")


## [param word] with "a" or "an" before it.
static func _with_article(word: String) -> String:
	return ("an " if word.substr(0, 1).to_lower() in ["a", "e", "i", "o", "u"] else "a ") + word


## Characters that change the direction text is shown in. GDScript refuses
## them in a string literal, and a name typed in Arabic often carries one.
const TEXT_DIRECTION_CHARACTERS := [0x200e, 0x200f, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e,
	0x2066, 0x2067, 0x2068, 0x2069]


static func _quote(text: String) -> String:
	var out := var_to_str(text)
	for code in TEXT_DIRECTION_CHARACTERS:
		out = out.replace(String.chr(code), "\\u%04x" % [code])
	return out


## Author-supplied text made safe for a one-line comment.
static func _one_line(text: String) -> String:
	for line_end in ["\r", "\n", "\u0085", "\u2028", "\u2029"]:
		text = text.replace(line_end, " ")
	return text
