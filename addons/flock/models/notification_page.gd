class_name FlockNotificationPage
extends RefCounted

## One page of the signed-in player's inbox, newest first — what
## [method FlockNotificationProvider.get_inbox] answers.
##
## [codeblock]
## var page := 1
## while true:
##     var result: FlockResult = await Flock.notifications.get_inbox(false, page).completed
##     if not result.ok:
##         break
##     for n in result.value.items:
##         show(n)
##     if not result.value.has_more():
##         break
##     page += 1
## [/codeblock]

## The notifications on this page, newest first. [Array] of [FlockNotification].
var items: Array[FlockNotification] = []

## How many notifications the inbox holds for the filter that was read — across
## every page, not the size of [member items].
var total: int = 0

## Which page this is, 1-based, as the server echoed it.
var page: int = 0

## How many notifications a full page holds, as the server echoed it.
var limit: int = 0


## True when notifications exist beyond this page.
##
## Counts against [member total] rather than asking whether the page came back
## full: a final page that is exactly [member limit] long would otherwise look
## like there is more, and a caller would spend an empty request finding out.
func has_more() -> bool:
	return limit > 0 and page * limit < total


## Builds a page from the route's payload, which sits at the root of the
## response rather than inside an envelope.
static func from_dict(data: Dictionary) -> FlockNotificationPage:
	var inbox := FlockNotificationPage.new()
	inbox.items = FlockNotification.list_from(data.get("items"))
	inbox.total = maxi(FlockEnvelope.count_in(data, "total"), 0)
	inbox.page = maxi(FlockEnvelope.count_in(data, "page"), 0)
	inbox.limit = maxi(FlockEnvelope.count_in(data, "limit"), 0)
	return inbox


func _to_string() -> String:
	return "FlockNotificationPage(%d of %d, page %d)" % [items.size(), total, page]
