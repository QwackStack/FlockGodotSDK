class_name FlockScheduledNotificationPage
extends RefCounted

## One page of the signed-in player's schedules — what
## [method FlockNotificationProvider.get_scheduled] answers.
##
## The server orders them by delivery time, latest first.

## The schedules on this page. [Array] of [FlockScheduledNotification].
var items: Array[FlockScheduledNotification] = []

## How many schedules match the status that was read — across every page.
var total: int = 0

## Which page this is, 1-based, as the server echoed it.
var page: int = 1

## How many schedules a full page holds, as the server echoed it.
var limit: int = 0


## True when schedules exist beyond this page.
##
## Counts against [member total] rather than asking whether the page came back
## full, so a final page exactly [member limit] long does not look like more.
func has_more() -> bool:
	return limit > 0 and page * limit < total


## Builds a page from the route's payload, which sits at the root of the response.
static func from_dict(data: Dictionary) -> FlockScheduledNotificationPage:
	var listing := FlockScheduledNotificationPage.new()
	listing.items = FlockScheduledNotification.list_from(data.get("items"))
	listing.total = maxi(FlockEnvelope.count_in(data, "total"), 0)
	listing.page = maxi(FlockEnvelope.count_in(data, "page"), 1)
	listing.limit = maxi(FlockEnvelope.count_in(data, "limit"), 0)
	return listing


func _to_string() -> String:
	return "FlockScheduledNotificationPage(%d of %d, page %d)" % [items.size(), total, page]
