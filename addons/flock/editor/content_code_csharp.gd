@tool
class_name FlockContentCodeCsharp
extends RefCounted

## Renders [method FlockContentCodeGenerator.plan]'s types as C#, for a project
## that builds C#.
##
## [b]Every type a generated file names is written in full from
## [code]global::[/code].[/b] A nested class takes its name from the dashboard, so
## one called [code]FlockClient[/code], [code]Godot[/code] or [code]List[/code]
## would otherwise change what the rest of the file means.

const _VALUES := "global::Flock.FlockContentValues"
const _VARIANT := "global::Godot.Variant"

## How each id class is used, shown in its doc comment.
const _ID_EXAMPLES := {
	"FlockShopItemId": "await FlockClient.Shop.PurchaseAsync(FlockShopItemId.%s);",
	"FlockCurrencyId": "await FlockClient.Player.AddGameFundsAsync(FlockCurrencyId.%s, 50);",
	"FlockAchievementId": "await FlockClient.Player.UnlockAchievementAsync(FlockAchievementId.%s);",
}

## Per declared type: the C# type, its nullable form, and the readers for each.
const _SCALAR := {
	"string": ["string", "string", "ToText", "ToNullableText"],
	"datetime": ["string", "string", "ToText", "ToNullableText"],
	"integer": ["long", "long?", "ToLong", "ToNullableLong"],
	"float": ["double", "double?", "ToDouble", "ToNullableDouble"],
	"boolean": ["bool", "bool?", "ToBool", "ToNullableBool"],
}

const _HEADER := [
	"#nullable disable",
	"",
	"namespace Flock.Generated",
	"{",
]


static func emit(planned: Dictionary) -> Dictionary:
	var files := {}
	for made in planned.types:
		files["csharp/%s.g.cs" % [made.name]] = _type(made)
	for id_class in FlockContentCodeGenerator.ID_CLASSES:
		files["csharp/%s.g.cs" % [id_class]] = _ids(id_class, planned.ids[id_class])
	return files


static func _ids(id_class: String, ids: Array) -> String:
	var example: String = ids[0].csharp if not ids.is_empty() else "Name"
	var lines := [FlockContentCodeGenerator.BANNER_CSHARP] + _HEADER + [
		"    /// <summary>%s</summary>" % [FlockContentCodeGenerator.ID_CLASSES[id_class]],
		"    /// <example><code>%s</code></example>" % [_xml(_ID_EXAMPLES[id_class] % [example])],
		"    public static class " + id_class,
		"    {",
	]
	for id in ids:
		lines.append_array(["        /// <summary>%s</summary>" % [_xml(id.about)],
			"        public const string %s = %s;" % [id.csharp, _quote(id.value)]])
	lines.append_array(["    }", "}"])
	return "\n".join(lines) + "\n"


static func _type(made: Dictionary) -> String:
	var is_config: bool = made.kind == "config"
	var full: String = "global::Flock.Generated." + made.name
	var lines := [FlockContentCodeGenerator.BANNER_CSHARP] + _HEADER + [
		"    /// <summary>The %s %s from the dashboard (tag %s), as typed members.</summary>" % [
			"config" if is_config else "player template", _xml(_quote(made.source_name)), _xml(_quote(made.source_tag))],
		"    /// <example><code>var result = await %s.%s();</code></example>" % [
			made.name, "FetchAsync" if is_config else "FetchMineAsync"],
		"    public sealed partial class %s : global::Flock.IFlockContent" % [made.name],
		"    {",
		"        public const string SourceId = %s;" % [_quote(made.source_id)],
		"        public const string SourceName = %s;" % [_quote(made.source_name)],
		"        public const string SourceTag = %s;" % [_quote(made.source_tag)],
	]
	if not is_config:
		lines.append_array(["",
			"        /// <summary>The player data row this was read from; <see cref=\"SaveAsync\"/> writes back to it.</summary>",
			"        public string PlayerDataId { get; private set; } = \"\";"])
	lines.append_array(_members(made, made.fields, "        "))
	lines.append("")
	if is_config:
		lines.append_array([
			"        /// <summary>Reads this config: for a signed-in player, their own values; otherwise its patch when there is one.</summary>",
			"        public static async global::System.Threading.Tasks.Task<global::Flock.FlockResult<%s>> FetchAsync(" % [full],
			"            global::System.Threading.CancellationToken cancellationToken = default)",
			"        {",
			"            var result = await global::Flock.FlockClient.GameConfig.ResolveConfigDataAsync(SourceId, cancellationToken);",
			"            return %s.Map(result, data => FromDictionary(data.ToDictionary()));" % [_VALUES],
			"        }"])
	else:
		lines.append_array([
			"        /// <summary>Reads the signed-in player's row; the value is null when the player has no row for this template yet.</summary>",
			"        public static async global::System.Threading.Tasks.Task<global::Flock.FlockResult<%s>> FetchMineAsync(" % [full],
			"            global::System.Threading.CancellationToken cancellationToken = default)",
			"        {",
			"            var result = await global::Flock.FlockClient.Player.GetMyDataByTemplateAsync(SourceId, cancellationToken);",
			"            return %s.Map(result, row =>" % [_VALUES],
			"            {",
			"                var value = FromDictionary(row.Data.ToDictionary());",
			"                value.PlayerDataId = row.Id;",
			"                return value;",
			"            });",
			"        }",
			"",
			"        /// <summary>Writes every member back to the row it was read from.</summary>",
			"        public global::System.Threading.Tasks.Task<global::Flock.FlockResult<global::Flock.FlockCommandResult>> SaveAsync(",
			"            global::System.Threading.CancellationToken cancellationToken = default) =>",
			"            %s.SaveAsync(PlayerDataId, ToDictionary(), cancellationToken);" % [_VALUES]])
	lines.append_array(_conversions(made, made.name, made.fields, "        "))

	for inner in made.inners:
		lines.append_array(["",
			"        /// <summary>The fields of the nested object %s.</summary>" % [_xml(_quote(inner.source))],
			"        public sealed partial class %s : global::Flock.IFlockContent" % [inner.name],
			"        {"])
		lines.append_array(_members(made, inner.fields, "            "))
		lines.append_array(_conversions(made, inner.name, inner.fields, "            "))
		lines.append("        }")
	lines.append_array(["    }", "}"])
	return "\n".join(lines) + "\n"


static func _members(made: Dictionary, fields: Array, indent: String) -> Array:
	var lines: Array = ["",
		indent + "/// <summary>The values this was read from, so <c>ToDictionary</c> can send back one it could not read.</summary>",
		indent + "private global::Godot.Collections.Dictionary _received = new global::Godot.Collections.Dictionary();"]
	for field in fields:
		lines.append_array(["",
			indent + "/// <summary>%s: %s.</summary>" % [_xml(_quote(field.wire)), _xml(FlockContentCodeGdscript._describe(field))],
			indent + "public %s %s { get; set; }%s" % [_type_of(made, field), field.csharp, _initial(made, field)]])
	return lines


static func _conversions(made: Dictionary, owner: String, fields: Array, indent: String) -> Array:
	var full := "global::Flock.Generated.%s%s" % ["" if owner == made.name else made.name + ".", owner]
	var lines: Array = ["",
		indent + "public static %s FromDictionary(%s values)" % [full, _VARIANT],
		indent + "{",
		indent + "    var fields = %s.FieldsOf(values);" % [_VALUES],
		indent + "    return new %s" % [full],
		indent + "    {",
		indent + "        _received = fields,"]
	for field in fields:
		lines.append(indent + "        %s = %s," % [field.csharp,
			_read(made, field, "%s.Get(fields, %s)" % [_VALUES, _quote(field.wire)])])
	lines.append_array([indent + "    };", indent + "}", "",
		indent + "public global::Godot.Collections.Dictionary ToDictionary() => new global::Godot.Collections.Dictionary",
		indent + "{"])
	for field in fields:
		var value := "%s.ToWire(%s)" % [_VALUES, field.csharp]
		if field.type in _SCALAR:
			value = "%s.Kept(%s, %s.Get(_received, %s), %s)" % [
				_VALUES, field.csharp, _VALUES, _quote(field.wire), _quote(field.declared)]
		lines.append(indent + "    { %s, %s }," % [_quote(field.wire), value])
	lines.append(indent + "};")
	return lines


# ── One value ────────────────────────────────────────────────────────────────

static func _inner(made: Dictionary, name: String) -> String:
	return "global::Flock.Generated.%s.%s" % [made.name, name]


static func _type_of(made: Dictionary, value: Dictionary) -> String:
	match value.type:
		"raw":
			return _VARIANT
		"object":
			return _inner(made, value.inner)
		"list":
			return "global::System.Collections.Generic.List<%s>" % [_type_of(made, value.entry)]
		"dict":
			return "global::System.Collections.Generic.Dictionary<string, %s>" % [_type_of(made, value.entry)]
	return _SCALAR[value.type][1 if value.nullable else 0]


static func _initial(made: Dictionary, value: Dictionary) -> String:
	if value.type == "raw" or value.nullable:
		return ""
	if value.type in ["string", "datetime"]:
		return " = \"\";"
	return "" if value.type in _SCALAR else " = new %s();" % [_type_of(made, value)]


static func _read(made: Dictionary, value: Dictionary, source: String) -> String:
	match value.type:
		"raw":
			return source
		"object":
			var build := _inner(made, value.inner) + ".FromDictionary"
			return "%s.OrNull(%s, %s)" % [_VALUES, source, build] if value.nullable else "%s(%s)" % [build, source]
		"list", "dict":
			var helper := "ToList" if value.type == "list" else "ToMap"
			var read := "%s.%s(%%s, %s)" % [_VALUES, helper, _reader(made, value.entry)]
			if value.nullable:
				return "%s.OrNull(%s, value => %s)" % [_VALUES, source, read % ["value"]]
			return read % [source]
	return "%s.%s(%s)" % [_VALUES, _SCALAR[value.type][3 if value.nullable else 2], source]


## A method reading one entry of a list or dictionary.
static func _reader(made: Dictionary, entry: Dictionary) -> String:
	if entry.type == "raw":
		return _VALUES + ".AsReceived"
	if entry.type == "object" and not entry.nullable:
		return _inner(made, entry.inner) + ".FromDictionary"
	if entry.type in _SCALAR:
		return "%s.%s" % [_VALUES, _SCALAR[entry.type][3 if entry.nullable else 2]]
	return "entry => %s" % [_read(made, entry, "entry")]


## A C# string literal.
static func _quote(text: String) -> String:
	var out := "\""
	for character in text:
		match character:
			"\\":
				out += "\\\\"
			"\"":
				out += "\\\""
			_:
				var code := character.unicode_at(0)
				out += "\\u%04x" % [code] if code < 0x20 or code in [0x85, 0x2028, 0x2029] \
					or code in FlockContentCodeGdscript.TEXT_DIRECTION_CHARACTERS else character
	return out + "\""


## Author-supplied text made safe inside an XML doc comment.
static func _xml(text: String) -> String:
	return FlockContentCodeGdscript._one_line(text).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
