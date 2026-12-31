class_name FlockPlayerPurchasePage
extends RefCounted

## One page of the signed-in player's purchases, newest first.

var items: Array[FlockPlayerPurchase] = []

## Which page this is, 1-based, as the server numbered it.
var page: int = 1

## How many purchases a full page holds.
var limit: int = 0

## How many purchases match across every page, not just this one.
var total: int = 0


## True when purchases exist beyond this page.
func has_more() -> bool:
	return page * limit < total


static func from_dict(dict: Dictionary) -> FlockPlayerPurchasePage:
	var result := FlockPlayerPurchasePage.new()
	result.page = int(dict.get("page", 1))
	result.limit = int(dict.get("limit", 0))
	result.total = int(dict.get("total", 0))
	var rows: Variant = dict.get("items")
	if typeof(rows) == TYPE_ARRAY:
		for row in rows:
			if typeof(row) == TYPE_DICTIONARY:
				result.items.append(FlockPlayerPurchase.from_dict(row))
	return result


func _to_string() -> String:
	return "FlockPlayerPurchasePage(page %d, %d of %d)" % [page, items.size(), total]
