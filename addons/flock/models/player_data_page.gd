class_name FlockPlayerDataPage
extends RefCounted

## One page of player-data rows, plus enough to know whether there are more.
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_all_data("", 1, 100).completed
## if result.ok and result.value.has_more():
##     # ask for result.value.page + 1
## [/codeblock]
##
## [b]This route pages, and the default page is small.[/b] The server answers
## with [code]limit = 10[/code] unless told otherwise, so a game that reads the
## first page and stops can silently see a fraction of what exists — no error,
## no warning, just a short list. [method has_more] exists so that question has
## an answer on the type instead of arithmetic at every call site.
##
## The SDK asks for a larger page than the server's default (see
## [method FlockPlayerProvider.get_all_data]), which makes the common case one
## request without pretending paging has gone away.

## The rows on this page, in the order the server sent them.
var items: Array[FlockPlayerData] = []

## Which page this is, 1-based, as the server numbered it.
var page: int = 1

## How many rows a full page holds — the value the request asked for, echoed.
var limit: int = 0

## How many rows match the query across every page, not just this one.
var total: int = 0


## True when rows exist beyond this page.
##
## Compares what has been seen so far against [member total] rather than
## checking whether this page came back full: a final page that happens to be
## exactly [member limit] long would otherwise look like there is more, and a
## caller would spend one empty request finding out.
func has_more() -> bool:
	return page * limit < total


## How many rows have been seen by the end of this page.
func seen() -> int:
	return mini(page * limit, total)


## Builds a page from the raw paginated body.
##
## The pagination wrapper is at the [b]root[/b] of the response rather than
## inside an envelope, which is why this takes the body itself.
static func from_dict(dict: Dictionary) -> FlockPlayerDataPage:
	var result := FlockPlayerDataPage.new()
	result.page = int(dict.get("page", 1))
	result.limit = int(dict.get("limit", 0))
	result.total = int(dict.get("total", 0))

	var rows: Variant = dict.get("items")
	if typeof(rows) == TYPE_ARRAY:
		for row in rows:
			if typeof(row) == TYPE_DICTIONARY:
				result.items.append(FlockPlayerData.from_dict(row))
	return result


func _to_string() -> String:
	return "FlockPlayerDataPage(page %d, %d of %d)" % [page, items.size(), total]
