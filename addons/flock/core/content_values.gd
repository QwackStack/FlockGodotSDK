class_name FlockContentValues
extends RefCounted

## What the classes generated from a game's dashboard content call at runtime.
##
## A game does not call this itself: [b]Project > Tools > Flock > Generate content
## code[/b] writes a class per config and per player template, and those classes
## read and write their members through here. Keeping the conversions in one
## place means a generated file stays a readable list of members, and a rule about
## how a value is read is fixed once rather than in every game's generated code.
##
## [b]Reads never fail, like [FlockStructuredData]'s.[/b] A member that was not
## authored, or holds a value of another type, keeps its type's empty value
## (0, "", false), or null when the dashboard declares it may be null. A config
## value that has not been authored yet must not break a running game.


## The autoload's name. Looked up rather than named in code: under
## [code]--script[/code] an autoload is not an identifier, so a generated script
## that named it would not load there.
const AUTOLOAD_NAME := "Flock"


## Reads a config as [method FlockGameConfigProvider.resolve_config_data] does (the signed-in
## player's values, else its patch when there is one) and completes with what
## [param build] makes of its values.
##
## [param provider] defaults to the autoload's; a test hands one in.
static func read_config(config_id: String, build: Callable, provider: FlockGameConfigProvider = null) -> FlockRequest:
	if provider == null:
		provider = _provider("game_config")
	if provider == null:
		return _not_initialized()
	return _then(provider.resolve_config_data(config_id), func(data: FlockStructuredData) -> Object:
		return build.call(data.to_dictionary()))


## Reads the signed-in player's row for a template and completes with what
## [param build] makes of it, carrying the row's id so it can be saved back —
## or with a null value when the player has no row for that template yet.
static func read_my_row(template_id: String, build: Callable, provider: FlockPlayerProvider = null) -> FlockRequest:
	if provider == null:
		provider = _provider("player")
	if provider == null:
		return _not_initialized()
	return _then(provider.get_my_data_by_template(template_id), func(row: FlockPlayerData) -> Object:
		var typed: Object = build.call(row.data.to_dictionary())
		typed.player_data_id = row.id
		return typed)


## Writes a whole row back. Every declared field goes out, because the server
## refuses a write that leaves one out.
static func save_row(player_data_id: String, fields: Dictionary, provider: FlockPlayerProvider = null) -> FlockRequest:
	if provider == null:
		provider = _provider("player")
	if provider == null:
		return _not_initialized()
	if player_data_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"This has no player data row to save to. Read it with fetch_mine() first, then change and save it.")
	return provider.update_player_data(player_data_id, fields)


## The autoload's provider [param name], or null before it is initialized.
static func _provider(name: String) -> Object:
	var tree := Engine.get_main_loop() as SceneTree
	var client: Node = tree.root.get_node_or_null(NodePath(AUTOLOAD_NAME)) if tree != null else null
	return client.get(name) if client != null else null


## [param request]'s failure, or its value through [param transform]; a null
## value (no row yet) is passed on as it is.
static func _then(request: FlockRequest, transform: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	request.completed.connect(func(result: FlockResult) -> void:
		out._complete(result if not result.ok or result.value == null
			else FlockResult.success(transform.call(result.value))),
		CONNECT_ONE_SHOT)
	return out


## Before [method FlockClient.initialize] the providers do not exist yet.
static func _not_initialized() -> FlockRequest:
	return FlockRequest._failed(FlockError.NOT_INITIALIZED,
		"Flock is not initialized yet. Call Flock.initialize() (or let a flock_config.tres do it) first.")


# ── Reading one value ────────────────────────────────────────────────────────

## Every JSON number arrives as a float, so an integer field is read from either.
static func to_int(value: Variant, nullable: bool = false) -> Variant:
	if typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT:
		return int(value)
	return null if nullable else 0


static func to_float(value: Variant, nullable: bool = false) -> Variant:
	if typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT:
		return float(value)
	return null if nullable else 0.0


static func to_bool(value: Variant, nullable: bool = false) -> Variant:
	if typeof(value) == TYPE_BOOL:
		return value
	return null if nullable else false


## Text and dates. A date stays the text the server sent; nothing is parsed.
static func to_text(value: Variant, nullable: bool = false) -> Variant:
	if typeof(value) == TYPE_STRING:
		return value
	return null if nullable else ""


## The fields of a nested object, or none when [param value] is not one.
static func fields_of(value: Variant) -> Dictionary:
	return value if typeof(value) == TYPE_DICTIONARY else {}


## A list, each entry read by [param read_entry]. Not a list reads as empty.
static func to_list(value: Variant, read_entry: Callable) -> Array:
	var out: Array = []
	if typeof(value) == TYPE_ARRAY:
		for entry in value:
			out.append(read_entry.call(entry))
	return out


## A dictionary keyed by text, each value read by [param read_entry]. The keys are
## the author's own, kept exactly as written.
static func to_map(value: Variant, read_entry: Callable) -> Dictionary:
	var out: Dictionary = {}
	if typeof(value) == TYPE_DICTIONARY:
		for key in value:
			out[str(key)] = read_entry.call(value[key])
	return out


## [param read] applied to [param value], or null when the dashboard sent null.
## For a nested object, list or dictionary the dashboard declares may be null.
static func or_null(value: Variant, read: Callable) -> Variant:
	return null if value == null else read.call(value)


# ── Writing ──────────────────────────────────────────────────────────────────

## What a scalar member writes back: [param member], unless the row held a value
## this member could not read and the game has not changed it since. A save then
## sends what the row held rather than the empty value read in its place, so a
## field whose type changed in the dashboard keeps the player's data.
# shortcut: a member the game sets to the empty value on purpose looks untouched,
# so the unreadable stored value goes back instead; track assignments if a game
# needs to clear such a field.
static func kept(member: Variant, received: Variant, declared: String) -> Variant:
	if received == null or member != _empty(declared) or _readable(received, declared):
		return member
	return received


static func _readable(value: Variant, declared: String) -> bool:
	match FlockStructuredData.base_type(declared):
		FlockStructuredData.FIELD_TYPE_INTEGER, FlockStructuredData.FIELD_TYPE_FLOAT:
			return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT
		FlockStructuredData.FIELD_TYPE_BOOLEAN:
			return typeof(value) == TYPE_BOOL
	return typeof(value) == TYPE_STRING


## What a member reads as when its value could not be read.
static func _empty(declared: String) -> Variant:
	if FlockStructuredData.is_nullable(declared):
		return null
	match FlockStructuredData.base_type(declared):
		FlockStructuredData.FIELD_TYPE_INTEGER:
			return 0
		FlockStructuredData.FIELD_TYPE_FLOAT:
			return 0.0
		FlockStructuredData.FIELD_TYPE_BOOLEAN:
			return false
	return ""


## A member as the server takes it: a nested object becomes its fields, a list
## or dictionary is converted entry by entry, and anything else goes as it is.
static func to_wire(value: Variant) -> Variant:
	if typeof(value) == TYPE_OBJECT and value != null and value.has_method("to_dictionary"):
		return value.to_dictionary()
	if typeof(value) == TYPE_ARRAY:
		var list: Array = []
		for entry in value:
			list.append(to_wire(entry))
		return list
	if typeof(value) == TYPE_DICTIONARY:
		var map: Dictionary = {}
		for key in value:
			map[key] = to_wire(value[key])
		return map
	return value
