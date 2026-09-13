class_name FlockScheduledNotification
extends RefCounted

## One notification scheduled for a player — what
## [method FlockNotificationProvider.schedule_at],
## [method FlockNotificationProvider.schedule_in] and
## [method FlockNotificationProvider.cancel_scheduled] answer, and what a
## [FlockScheduledNotificationPage] holds.
##
## [b]Times are naive UTC strings, kept exactly as the server sent them[/b] —
## `2027-09-13T11:25:59.479810`, with a microsecond fraction only when the schedule
## was sent one. `Time.get_unix_time_from_datetime_string()` reads them, dropping
## the fraction.

## Waiting for its delivery time.
const STATUS_PENDING := "pending"
## Delivered — see [method has_notification] for whether a notification resulted.
const STATUS_DELIVERED := "delivered"
## Cancelled before it was delivered.
const STATUS_CANCELED := "canceled"

## Scheduled by a game through the SDK.
const SOURCE_SDK := "sdk"
## Scheduled by hand from the dashboard, for testing.
const SOURCE_DASHBOARD := "dashboard"

## The player's inbox.
const CHANNEL_IN_APP := "in_app"
## The player's email address, when the account has one.
const CHANNEL_EMAIL := "email"
## The player's registered push tokens.
const CHANNEL_PUSH := "push"

var id: String = ""
var game_id: String = ""
var studio_id: String = ""

## The player it will reach — always the one who scheduled it.
var player_id: String = ""

## The [member FlockNotificationTemplate.id] it renders.
var template_id: String = ""

## The values that fill the template's placeholders, as stored.
var variables: Dictionary = {}

## The channels it was scheduled on. Empty means the template's own channels.
var channels: PackedStringArray = PackedStringArray()

## When it is due, as naive UTC.
var deliver_at: String = ""

## One of the `STATUS_*` constants. Kept as sent, so a state the server adds later
## passes through rather than being read as one of these.
var status: String = ""

## One of the `SOURCE_*` constants, kept as sent.
var source: String = ""

## The inbox notification it produced, or empty — see [method has_notification].
var notification_id: String = ""

## When it was delivered, or empty.
var delivered_at: String = ""

## When it was cancelled, or empty.
var canceled_at: String = ""

var created_at: String = ""
var updated_at: String = ""


## True while it is waiting to be delivered — the only state that can be cancelled.
func is_pending() -> bool:
	return status == STATUS_PENDING


func is_delivered() -> bool:
	return status == STATUS_DELIVERED


func is_canceled() -> bool:
	return status == STATUS_CANCELED


## Whether delivery produced an inbox notification.
##
## [b]Delivered does not imply this.[/b] A schedule whose template was switched off,
## or whose player was deleted, before it fell due is marked delivered so it is never
## retried — with nothing produced. `notification_id` is present-as-null on the wire
## until then.
func has_notification() -> bool:
	return not notification_id.is_empty()


## True when no channels were chosen, so the template's own apply.
func uses_template_channels() -> bool:
	return channels.is_empty()


## Builds one from a row. `notification_id`, `delivered_at` and `canceled_at` are
## present-as-null, so a plain `get(key, "")` would hand back the stored null and
## `str(null)` is the non-empty `"<null>"`.
static func from_dict(row: Dictionary) -> FlockScheduledNotification:
	var scheduled := FlockScheduledNotification.new()
	scheduled.id = _text(row, "id")
	scheduled.game_id = _text(row, "game_id")
	scheduled.studio_id = _text(row, "studio_id")
	scheduled.player_id = _text(row, "player_id")
	scheduled.template_id = _text(row, "template_id")
	var stored: Variant = row.get("variables")
	if typeof(stored) == TYPE_DICTIONARY:
		scheduled.variables = stored
	var listed: Variant = row.get("channels")
	if typeof(listed) == TYPE_ARRAY:
		for channel in listed:
			if typeof(channel) == TYPE_STRING:
				scheduled.channels.append(channel)
	scheduled.deliver_at = _text(row, "deliver_at")
	scheduled.status = _text(row, "status")
	scheduled.source = _text(row, "source")
	scheduled.notification_id = _text(row, "notification_id")
	scheduled.delivered_at = _text(row, "delivered_at")
	scheduled.canceled_at = _text(row, "canceled_at")
	scheduled.created_at = _text(row, "created_at")
	scheduled.updated_at = _text(row, "updated_at")
	return scheduled


## Every row in [param rows] that is an object, in the order given.
static func list_from(rows: Variant) -> Array[FlockScheduledNotification]:
	var out: Array[FlockScheduledNotification] = []
	if typeof(rows) != TYPE_ARRAY:
		return out
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			out.append(FlockScheduledNotification.from_dict(row))
	return out


static func _text(row: Dictionary, key: String) -> String:
	var value: Variant = row.get(key)
	return "" if value == null else str(value)


func _to_string() -> String:
	return "FlockScheduledNotification(%s %s at %s)" % [id, status, deliver_at]
