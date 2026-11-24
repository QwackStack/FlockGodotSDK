class_name FlockNotificationSummary
extends RefCounted

## The bell-icon payload: how many notifications are unread, plus the newest few —
## what [method FlockNotificationProvider.get_summary] answers.
##
## [codeblock]
## var result: FlockResult = await Flock.notifications.get_summary().completed
## if result.ok:
##     badge.text = str(result.value.unread_count)
##     for n in result.value.items:
##         preview(n)
## [/codeblock]
##
## One call instead of a count and a first page, which matters because the
## inbox routes are metered.

## How many notifications the player has not read — across the whole inbox, not
## within [member items]. [method FlockNotificationProvider.get_summary] refuses an
## answer that carries none, so a summary it completes with always holds a real one.
var unread_count: int = 0

## The newest notifications, read or not, up to the limit that was asked for.
## [Array] of [FlockNotification].
var items: Array[FlockNotification] = []


## Builds a summary from the envelope's payload.
static func from_dict(data: Dictionary) -> FlockNotificationSummary:
	var summary := FlockNotificationSummary.new()
	summary.unread_count = maxi(FlockEnvelope.count_in(data, "unread_count"), 0)
	summary.items = FlockNotification.list_from(data.get("items"))
	return summary


func _to_string() -> String:
	return "FlockNotificationSummary(%d unread, %d shown)" % [unread_count, items.size()]
