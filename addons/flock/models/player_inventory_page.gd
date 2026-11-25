class_name FlockPlayerInventoryPage
extends RefCounted

## One page of a player's inventory, plus enough to know whether there are more.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_my_inventory().completed
## if result.ok:
##     for row in result.value.items:
##         print(row.shop_item_id, " ", row.status)
## [/codeblock]
##
## [b]The rows here carry no rewards.[/b] The listing route answers a plain
## record; only buying or consuming returns the detail record with its reward
## snapshot. See [FlockPlayerInventory].
##
## [b]This route pages, and the server's own default page is 10.[/b] A player
## with a long purchase history would otherwise appear to own only the first ten
## things they bought — silently, with no error. [method has_more] is the test.

## The rows on this page, in the order the server sent them.
var items: Array[FlockPlayerInventory] = []

## Which page this is, 1-based, as the server numbered it.
var page: int = 1

## How many rows a full page holds — the value the server applied, which may be
## smaller than the one requested.
var limit: int = 0

## How many rows the player owns across every page, not just this one.
var total: int = 0


## True when rows exist beyond this page.
##
## Compares what has been seen against [member total] rather than asking whether
## this page came back full — see [method FlockShopPage.has_more] for why.
func has_more() -> bool:
	return page * limit < total


## How many rows have been seen by the end of this page.
func seen() -> int:
	return mini(page * limit, total)


## Builds a page from the raw paginated body, which sits at the root of the
## response rather than inside an envelope.
static func from_dict(dict: Dictionary) -> FlockPlayerInventoryPage:
	var result := FlockPlayerInventoryPage.new()
	result.page = int(dict.get("page", 1))
	result.limit = int(dict.get("limit", 0))
	result.total = int(dict.get("total", 0))

	var rows: Variant = dict.get("items")
	if typeof(rows) == TYPE_ARRAY:
		for row in rows:
			if typeof(row) == TYPE_DICTIONARY:
				result.items.append(FlockPlayerInventory.from_dict(row))
	return result


func _to_string() -> String:
	return "FlockPlayerInventoryPage(page %d, %d of %d)" % [page, items.size(), total]
