class_name FlockShopPage
extends RefCounted

## One page of shops, plus enough to know whether there are more.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_all().completed
## if result.ok and result.value.has_more():
##     # ask for result.value.page + 1
## [/codeblock]
##
## [b]This route pages, and the server's own default page is 10.[/b] A game that
## reads the first page and stops can silently see a fraction of what exists —
## no error, no warning, just a short list. [method has_more] puts that question
## on the type rather than leaving arithmetic at every call site.
##
## The SDK asks for a larger page than the server's default, which makes the
## common case one request without pretending paging has gone away.

## The shops on this page, in the order the server sent them.
var items: Array[FlockShop] = []

## Which page this is, 1-based, as the server numbered it.
var page: int = 1

## How many rows a full page holds — the value the server applied, which may be
## smaller than the one requested.
var limit: int = 0

## How many shops match across every page, not just this one.
var total: int = 0


## True when shops exist beyond this page.
##
## Compares what has been seen against [member total] rather than asking whether
## this page came back full: a final page that happens to be exactly
## [member limit] long would otherwise look like there is more, costing one
## empty request to disprove.
func has_more() -> bool:
	return page * limit < total


## How many shops have been seen by the end of this page.
func seen() -> int:
	return mini(page * limit, total)


## Builds a page from the raw paginated body.
##
## The pagination wrapper sits at the [b]root[/b] of the response rather than
## inside an envelope, which is why this takes the body itself.
static func from_dict(dict: Dictionary) -> FlockShopPage:
	var result := FlockShopPage.new()
	result.page = int(dict.get("page", 1))
	result.limit = int(dict.get("limit", 0))
	result.total = int(dict.get("total", 0))
	result.items = FlockShop.list_from_wire(dict.get("items"))
	return result


func _to_string() -> String:
	return "FlockShopPage(page %d, %d of %d)" % [page, items.size(), total]
