class_name FlockNotificationTemplate
extends RefCounted

## A notification template this game can schedule — what
## [method FlockNotificationProvider.get_templates] and
## [method FlockNotificationProvider.get_template_by_name] answer.
##
## Only enough to pick one. The title, body and data stay on the server, and the
## notification a template renders reaches the player through the inbox.

## The template's id — what a schedule records as
## [member FlockScheduledNotification.template_id].
var id: String = ""

## The name as authored in the dashboard. Matched exactly by
## [method FlockNotificationProvider.get_template_by_name]: case and whitespace
## count.
var name: String = ""

## The category the template was authored under. An open set — whatever the
## dashboard allows — so it is kept as sent.
var category: String = ""


static func from_dict(row: Dictionary) -> FlockNotificationTemplate:
	var template := FlockNotificationTemplate.new()
	template.id = _text(row, "id")
	template.name = _text(row, "name")
	template.category = _text(row, "category")
	return template


## Every row in [param rows] that is an object, in the order given. Anything else
## in the array is skipped rather than turned into an empty template.
static func list_from(rows: Variant) -> Array[FlockNotificationTemplate]:
	var out: Array[FlockNotificationTemplate] = []
	if typeof(rows) != TYPE_ARRAY:
		return out
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			out.append(FlockNotificationTemplate.from_dict(row))
	return out


static func _text(row: Dictionary, key: String) -> String:
	var value: Variant = row.get(key)
	return "" if value == null else str(value)


func _to_string() -> String:
	return "FlockNotificationTemplate(%s '%s')" % [id, name]
