class_name FlockMultiplayerSessionListPage
extends RefCounted

## One page of the public sessions [method FlockMultiplayerProvider.browse_sessions]
## lists, newest first, plus enough to know whether there are more.
##
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.browse_sessions("duel").completed
## if result.ok:
##     for listing in result.value.items:
##         print(listing.id, ": ", listing.players_seated, " of ", listing.max_players)
## [/codeblock]

## The sessions on this page, newest first.
var items: Array[FlockMultiplayerSessionListing] = []

## Which page this is, 1-based, as the server numbered it.
var page: int = 1

## How many sessions a full page holds: the limit the call asked for, echoed.
var limit: int = 0

## How many sessions are listed across every page, not just this one.
var total: int = 0


## True when sessions are listed beyond this page.
func has_more() -> bool:
	return page * limit < total


## Builds a page from the raw paginated body, which is at the root of the answer.
static func from_dict(body: Dictionary) -> FlockMultiplayerSessionListPage:
	var result := FlockMultiplayerSessionListPage.new()
	result.page = int(body.get("page", 1))
	result.limit = int(body.get("limit", 0))
	result.total = int(body.get("total", 0))
	var listed: Variant = body.get("items")
	if listed is Array:
		for entry in listed:
			if entry is Dictionary:
				result.items.append(FlockMultiplayerSessionListing.from_dict(entry))
	return result


func _to_string() -> String:
	return "FlockMultiplayerSessionListPage(page %d, %d of %d)" % [page, items.size(), total]
