class_name FlockStructuredData
extends RefCounted

## A bag of typed values off the wire, ready to read.
##
## [codeblock]
## var result: FlockResult = await Flock.game_config.resolve_config_data(id).completed
## if result.ok:
##     var damage := result.value.get_int("Enemy.damage", 10)
## [/codeblock]
##
## [b]Shared, not config-specific.[/b] A game config's values, a patch's
## overrides, a player template's defaults and a player's own saved row all
## arrive in the identical typed-field shape, so they all read through this one
## handle. That is a property of the API rather than a convenience: the server
## builds every one of them from the same field type.
##
## [b]The wire shape is not a dictionary, and this is what hides that.[/b] The
## server sends a flattened list of typed fields — each carrying its own
## [code]type[/code], [code]field_name[/code] and [code]value[/code], recursing
## through [code]value[/code] for lists, dicts and objects. Older configs still
## answer with a plain key/value dictionary. Both arrive here and both come out
## the same way, so a call site never learns which one it got.
##
## [b]Flattened once, at parse.[/b] Walking the tree on every read would pay the
## expensive part — telling an object's field names apart from a dictionary's
## author-supplied keys — over and over, for an answer that cannot change.
##
## [b]Nothing is renamed, at any depth.[/b] Field names are authored in the
## dashboard and follow no convention: a real config carries [code]Level[/code]
## and [code]QuestModel[/code] beside [code]download_url[/code] and
## [code]size_bytes[/code]. There is no casing rule to normalize toward, so a
## transform could only mangle what the author chose — and it would be unable to
## tell a dictionary's keys from an object's fields while doing it.
##
## [b]Reads never fail.[/b] A missing field and a field of the wrong type both
## answer with the fallback the caller supplied, because a config value that has
## not been authored yet must not break a running game. The fallback lives at the
## call site: the schema can say a field may be absent, but only the game knows
## what to use instead.

## The eight types the server declares, as string constants rather than an enum:
## the vocabulary is the server's and can widen, and an unfamiliar type must
## reach a call site as itself rather than be rejected or collapsed onto a
## known one.
##
## A type may also arrive with a [code]?[/code] suffix ([code]"integer?"[/code]),
## meaning the value is allowed to be null. [method base_type] strips it.
##
## [b]Prefixed [code]FIELD_[/code] because the obvious names are taken.[/b]
## [code]TYPE_STRING[/code], [code]TYPE_FLOAT[/code] and [code]TYPE_OBJECT[/code]
## are global [enum Variant.Type] values, and a class constant shadows a global —
## so a bare [code]TYPE_STRING[/code] here would silently mean [code]"string"[/code]
## in a [code]typeof()[/code] comparison that expects an int, and every such test
## would be false forever.
const FIELD_TYPE_STRING := "string"
const FIELD_TYPE_INTEGER := "integer"
const FIELD_TYPE_FLOAT := "float"
const FIELD_TYPE_BOOLEAN := "boolean"
const FIELD_TYPE_DATETIME := "datetime"
const FIELD_TYPE_LIST := "list"
const FIELD_TYPE_DICT := "dict"
const FIELD_TYPE_OBJECT := "object"

## Separator for the paths [method get_value] and friends accept.
const PATH_SEPARATOR := "."

## The flattened values. Never null; empty when the config carries no data.
var _flat: Dictionary = {}


## Builds a handle from whatever the [code]data[/code] member carried.
##
## Accepts the flattened field list, the legacy dictionary, and null — the last
## of which is an empty handle rather than an error, because a config with no
## values is a config, not a malformed response.
static func from_wire(raw: Variant) -> FlockStructuredData:
	var out := FlockStructuredData.new()
	match typeof(raw):
		TYPE_ARRAY:
			out._flat = _fields_to_plain(raw)
		TYPE_DICTIONARY:
			# Legacy rows are already flat — adopt verbatim, transforming
			# nothing. Duplicated rather than referenced so a later mutation of
			# the decoded response cannot reach into a stored handle.
			out._flat = (raw as Dictionary).duplicate(true)
	return out


## The value at [param path], or [param fallback] when nothing is there.
##
## [param path] walks nested objects and dictionaries by name and arrays by
## index — [code]"Quest.key_1.Level"[/code], [code]"assets.0.name"[/code].
##
## [b]A stored null is returned as null, not as the fallback.[/b] Nullable fields
## are declared that way on purpose, so their null is an authored answer rather
## than an absence. Use [method has_field] to tell the two apart; the typed
## getters below return the fallback for a null, since null is not an int.
func get_value(path: String, fallback: Variant = null) -> Variant:
	var found := _walk(path)
	return found[1] if found[0] else fallback


## True when [param path] resolves to something — including an authored null.
func has_field(path: String) -> bool:
	return _walk(path)[0]


## The top-level field names, in the order the server sent them.
func field_names() -> PackedStringArray:
	return PackedStringArray(_flat.keys())


## The whole flattened structure.
##
## For the cases a path cannot reach: a dictionary key containing a
## [code]"."[/code], or code that wants to iterate rather than look up.
func to_dictionary() -> Dictionary:
	return _flat.duplicate(true)


## True when this config carries no values at all.
func is_empty() -> bool:
	return _flat.is_empty()


# ── Typed reads ──────────────────────────────────────────────────────────────

## [b]Every JSON number reaches GDScript as a float[/b] — [code]1[/code] parses
## to [code]1.0[/code] — so an `integer` field never arrives as an int and this
## is where that is absorbed. Reading one through [method get_value] would hand
## a call site a float where its schema promised an int.
func get_int(path: String, fallback: int = 0) -> int:
	var value: Variant = get_value(path)
	if typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT:
		return int(value)
	return fallback


func get_float(path: String, fallback: float = 0.0) -> float:
	var value: Variant = get_value(path)
	if typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT:
		return float(value)
	return fallback


## Returns the fallback for a number or a bool rather than stringifying it — a
## value of the wrong type is an authoring mistake, and hiding it behind a
## coercion makes it harder to find, not easier.
func get_string(path: String, fallback: String = "") -> String:
	var value: Variant = get_value(path)
	return value if typeof(value) == TYPE_STRING else fallback


func get_bool(path: String, fallback: bool = false) -> bool:
	var value: Variant = get_value(path)
	return value if typeof(value) == TYPE_BOOL else fallback


func get_array(path: String, fallback: Array = []) -> Array:
	var value: Variant = get_value(path)
	return value if typeof(value) == TYPE_ARRAY else fallback


func get_dictionary(path: String, fallback: Dictionary = {}) -> Dictionary:
	var value: Variant = get_value(path)
	return value if typeof(value) == TYPE_DICTIONARY else fallback


# ── Types ────────────────────────────────────────────────────────────────────

## Strips the nullable marker and normalizes the spellings the server accepts.
##
## [code]"integer?"[/code] and [code]"int"[/code] both answer
## [constant FIELD_TYPE_INTEGER]. An unknown type is returned as itself.
static func base_type(declared: String) -> String:
	var normalized := declared.strip_edges().to_lower()
	if normalized.ends_with("?"):
		normalized = normalized.substr(0, normalized.length() - 1).strip_edges()
	return FIELD_TYPE_INTEGER if normalized == "int" else normalized


## True when [param declared] carries the nullable marker.
static func is_nullable(declared: String) -> bool:
	return declared.strip_edges().ends_with("?")


# ── Internals ────────────────────────────────────────────────────────────────

## Resolves a path to [code][found, value][/code].
##
## Two return values rather than one, because a found null and a missing field
## are different answers that a single Variant cannot distinguish.
func _walk(path: String) -> Array:
	if path.is_empty():
		return [false, null]

	var current: Variant = _flat
	for segment in path.split(PATH_SEPARATOR):
		if typeof(current) == TYPE_DICTIONARY:
			# `has` rather than `get(segment, default)`: a Dictionary returns the
			# STORED value when the key exists, so an authored null would come
			# back as the default and read as "missing".
			if not (current as Dictionary).has(segment):
				return [false, null]
			current = (current as Dictionary)[segment]
		elif typeof(current) == TYPE_ARRAY:
			if not segment.is_valid_int():
				return [false, null]
			var array := current as Array
			var index := int(segment)
			if index < 0 or index >= array.size():
				return [false, null]
			current = array[index]
		else:
			return [false, null]
	return [true, current]


## Turns a flattened field list into [code]{field_name: value}[/code].
##
## A malformed entry is skipped rather than raised on: this is wire data, and a
## config that is mostly readable is more useful than none of it.
static func _fields_to_plain(fields: Array) -> Dictionary:
	var out := {}
	for field in fields:
		if typeof(field) != TYPE_DICTIONARY:
			continue
		var entry := field as Dictionary
		var name := str(entry.get("field_name", ""))
		if name.is_empty():
			continue
		out[name] = _field_to_plain(entry)
	return out


## One field's value, recursing through the three container types.
static func _field_to_plain(field: Dictionary) -> Variant:
	# Read with `has` first — a nullable field's authored null is stored, and
	# `get("value", null)` could not tell it from an absent member anyway.
	var value: Variant = field["value"] if field.has("value") else null
	if value == null:
		return null

	var kind := base_type(str(field.get("type", "")))

	if kind == FIELD_TYPE_OBJECT and typeof(value) == TYPE_ARRAY:
		# An object's children are named fields, so they become a dictionary.
		return _fields_to_plain(value)

	if kind == FIELD_TYPE_LIST and typeof(value) == TYPE_ARRAY:
		# A list's children keep their order and drop their names.
		var items := []
		for item in value:
			items.append(_unwrap(item))
		return items

	if kind == FIELD_TYPE_DICT and typeof(value) == TYPE_DICTIONARY:
		var mapped := {}
		# These keys are author-supplied data, not field names. They are copied
		# through exactly as sent — this is the case a blanket key transform
		# would corrupt, and the reason there is no key transform anywhere here.
		for key in (value as Dictionary):
			mapped[key] = _unwrap((value as Dictionary)[key])
		return mapped

	# A primitive, or a container whose value did not match its declared type —
	# in which case the raw value is more useful than an empty container.
	return value


## A nested entry is itself a field when it carries the field shape, and a plain
## value otherwise.
static func _unwrap(item: Variant) -> Variant:
	if typeof(item) == TYPE_DICTIONARY and (item as Dictionary).has("value"):
		return _field_to_plain(item)
	return item


func _to_string() -> String:
	return "FlockStructuredData(%d field%s)" % [_flat.size(), "" if _flat.size() == 1 else "s"]
