class_name FlockAsset
extends RefCounted

## One file uploaded to the game's asset library — its record, not its bytes.
##
## [codeblock]
## var listing: FlockResult = await Flock.assets.get_all().completed
## for asset in listing.value:
##     print(asset.name, " ", asset.extension_type, " ", asset.size_bytes)
## [/codeblock]
##
## [b]This is metadata.[/b] The bytes are fetched separately, through
## [method FlockAssetProvider.get_bytes] and its typed siblings, which handle
## caching and the download URL's expiry for you.
##
## [b][member download_url] is presigned and short-lived.[/b] The server signs a
## fresh URL on every read and it is valid for about eight minutes, so a record
## held across a scene change — or restored from an offline snapshot — may carry
## a URL that no longer works. Prefer the provider's download methods, which
## refetch the record and retry when that happens; reach for the raw URL only if
## you are driving your own transfer, and refetch the record first if you do.

## Server id for this asset. Stable across re-uploads of the same record.
var id: String = ""

## The uploaded file's name, including its extension (`"iconTest.jpg"`).
var name: String = ""

## The file extension without a dot (`"jpg"`, `"mp3"`), or empty when the server
## has none for this asset.
##
## [b]Declared nullable and sent as null[/b], so this is empty rather than
## absent. Use [method has_extension_type] rather than testing for `""`.
var extension_type: String = ""

## Size of the file in bytes, or `0` when the server did not send one.
##
## [b]Nullable on the wire, so this cannot be trusted as a budget.[/b] Use
## [method has_size] before treating it as a real figure — a `0` here means
## "not reported", not "an empty file". The cache measures what it actually
## wrote rather than believing this number.
var size_bytes: int = 0

## Presigned URL the bytes can be fetched from. Short-lived — see the note on
## this class.
var download_url: String = ""

## The game this asset belongs to.
var game_id: String = ""

## When the record was created, as the server sent it — an ISO-8601 timestamp
## with a microsecond fraction and [b]no timezone[/b]
## (`"2026-08-16T12:03:27.505007"`). Kept verbatim rather than parsed: the API
## declares no format, and the same convention already applies to every other
## timestamp on this SDK's surface.
var created_at: String = ""

## When the record last changed, in the same format as [member created_at].
##
## [b]This is half of the binary cache's key.[/b] Re-uploading a file moves this
## timestamp, which is what makes cached bytes for the old version unreachable
## instead of being served in place of the new ones.
var updated_at: String = ""


## Whether the server reported a file extension for this asset.
func has_extension_type() -> bool:
	return not extension_type.is_empty()


## Whether the server reported a size for this asset.
##
## Distinct from a size of zero: this answers whether the number is real, which
## `size_bytes > 0` cannot, because the member is nullable on the wire.
func has_size() -> bool:
	return _size_reported


## The extension in lower case with no dot, for matching against a known set.
## Empty when the server sent none.
func normalized_extension() -> String:
	return extension_type.to_lower().lstrip(".")


var _size_reported: bool = false


## Builds one asset from a wire row.
static func from_dict(data: Dictionary) -> FlockAsset:
	var asset := FlockAsset.new()
	asset.id = str(data.get("id", ""))
	asset.name = str(data.get("name", ""))
	asset.download_url = str(data.get("s3_download_url", ""))
	asset.game_id = str(data.get("game_id", ""))
	asset.created_at = str(data.get("created_at", ""))
	asset.updated_at = str(data.get("updated_at", ""))

	# Both are declared required AND nullable, so the key is present carrying a
	# null: `get(key, default)` hands back the stored null, and `str(null)` is
	# the non-empty "<null>".
	var extension_value: Variant = data.get("extension_type")
	asset.extension_type = str(extension_value) if extension_value != null else ""

	var size_value: Variant = data.get("size_bytes")
	asset._size_reported = size_value != null
	# Every JSON number reaches GDScript as a float, so this is 81081.0 on the
	# wire even though the schema calls it an integer.
	asset.size_bytes = int(size_value) if size_value != null else 0
	return asset


## Builds a list of assets from an array of wire rows.
##
## The single place that decides what is not a list of assets, so nothing above
## it has to pass a default.
static func list_from(value: Variant) -> Array[FlockAsset]:
	var out: Array[FlockAsset] = []
	if value is not Array:
		return out
	for row: Variant in value:
		if row is Dictionary:
			out.append(FlockAsset.from_dict(row))
	return out


func _to_string() -> String:
	return "FlockAsset(%s %s %d bytes)" % [id, name, size_bytes]
