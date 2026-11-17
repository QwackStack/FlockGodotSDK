class_name FlockNotification
extends RefCounted

## One notification in the signed-in player's inbox.
##
## [codeblock]
## var inbox: FlockResult = await Flock.notifications.get_inbox().completed
## if inbox.ok:
##     for n in inbox.value.items:
##         print(n.title, " (read)" if n.is_read() else "")
##         var link := n.get_data_string("deep_link")
## [/codeblock]
##
## [b][member type] and [member severity] are plain strings over open sets.[/b]
## `type` is the dashboard template's own category, authored per game, so there
## is no vocabulary to hold constants for; `severity` is typed as a plain string
## by the API. An unfamiliar value passes through verbatim.

var id: String = ""
var studio_id: String = ""

## The game this notification belongs to. Always set on a player's inbox — the
## server selects the inbox by game — so it has no empty case to name.
var game_id: String = ""

var recipient_type: String = ""
var recipient_id: String = ""

## The template's category as authored on the dashboard, e.g. `"reward"`.
var type: String = ""

## Usually `info`, `warning` or `critical`, but not constrained by the API.
var severity: String = ""

var title: String = ""
var body: String = ""

## What the sender attached, with its author-chosen keys kept verbatim — the hook
## for a deep link or an in-game action. A trigger-delivered notification carries
## `trigger_id` here.
##
## Read it through the typed getters rather than casting: [b]every JSON number
## reaches this engine as a float[/b], so a `7` the sender wrote is `7.0` here.
var data: Dictionary = {}

## When the player read it, as the server sent it, or empty while unread. Ask
## [method is_read] rather than testing this.
var read_at: String = ""

## The campaign that produced this notification, or empty when it came from a
## trigger or a scheduled reminder. See [method has_campaign].
var campaign_id: String = ""

## When the server created it, as sent — naive UTC with a microsecond fraction
## and no zone suffix, e.g. `2026-09-12T19:33:37.408567`.
var created_at: String = ""

var updated_at: String = ""


## Whether the player has read this notification.
##
## [b]The only test.[/b] The API has no read flag: `read_at` is present-as-null
## until the server stamps it, so reading the member naively would hand back the
## stored null rather than an empty string.
func is_read() -> bool:
	return not read_at.is_empty()


## Whether this notification came from a dashboard campaign. False for one
## delivered by a trigger or a scheduled reminder, which is the documented absent
## case rather than a missing value.
func has_campaign() -> bool:
	return not campaign_id.is_empty()


## Whether [member data] carries a non-null value under [param key].
func has_data(key: String) -> bool:
	return data.has(key) and data[key] != null


## A [member data] entry as a [String], or [param fallback] when it is absent or
## not a string. Numbers are not converted: a float rendered as text would read
## `7.0` where the sender wrote `7`.
func get_data_string(key: String, fallback: String = "") -> String:
	if not has_data(key):
		return fallback
	var value: Variant = data[key]
	return value if typeof(value) == TYPE_STRING else fallback


## A [member data] entry as an [int], or [param fallback] when it is absent or not
## a whole number.
##
## A JSON integer arrives as a float here and is accepted when it is integral. A
## genuine fraction is [i]not[/i] truncated — `2.5` is not a count of anything —
## and answers the fallback instead. A string holding a whole number is accepted.
func get_data_int(key: String, fallback: int = 0) -> int:
	if not has_data(key):
		return fallback
	var value: Variant = data[key]
	match typeof(value):
		TYPE_INT:
			return value
		TYPE_FLOAT:
			return int(value) if is_finite(value) and value == floor(value) else fallback
		TYPE_STRING:
			return (value as String).to_int() if (value as String).is_valid_int() else fallback
	return fallback


## A [member data] entry as a [float], or [param fallback] when it is absent or
## not numeric.
func get_data_float(key: String, fallback: float = 0.0) -> float:
	if not has_data(key):
		return fallback
	var value: Variant = data[key]
	match typeof(value):
		TYPE_INT, TYPE_FLOAT:
			return float(value)
		TYPE_STRING:
			return (value as String).to_float() if (value as String).is_valid_float() else fallback
	return fallback


## A [member data] entry as a [bool], or [param fallback] when it is absent or not
## a boolean.
func get_data_bool(key: String, fallback: bool = false) -> bool:
	if not has_data(key):
		return fallback
	var value: Variant = data[key]
	return value if typeof(value) == TYPE_BOOL else fallback


## Builds a notification from one inbox row.
##
## [b]`read_at` and `campaign_id` are present-as-null on the wire[/b], so
## `get(key, "")` would hand back the stored null and `str(null)` is the non-empty
## `"<null>"` — which would make every unread notification read as read.
static func from_dict(row: Dictionary) -> FlockNotification:
	var notification := FlockNotification.new()
	notification.id = _text(row, "id")
	notification.studio_id = _text(row, "studio_id")
	notification.game_id = _text(row, "game_id")
	notification.recipient_type = _text(row, "recipient_type")
	notification.recipient_id = _text(row, "recipient_id")
	notification.type = _text(row, "type")
	notification.severity = _text(row, "severity")
	notification.title = _text(row, "title")
	notification.body = _text(row, "body")
	notification.read_at = _text(row, "read_at")
	notification.campaign_id = _text(row, "campaign_id")
	notification.created_at = _text(row, "created_at")
	notification.updated_at = _text(row, "updated_at")
	var payload: Variant = row.get("data")
	if typeof(payload) == TYPE_DICTIONARY:
		notification.data = payload
	return notification


## Every row in [param rows] that is an object, in the order given. Anything else
## in the array is skipped rather than turned into an empty notification.
static func list_from(rows: Variant) -> Array[FlockNotification]:
	var out: Array[FlockNotification] = []
	if typeof(rows) != TYPE_ARRAY:
		return out
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			out.append(FlockNotification.from_dict(row))
	return out


static func _text(row: Dictionary, key: String) -> String:
	var value: Variant = row.get(key)
	return "" if value == null else str(value)


func _to_string() -> String:
	return "FlockNotification(%s '%s'%s)" % [id, title, " read" if is_read() else ""]
