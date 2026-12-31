class_name FlockPlayerInventory
extends RefCounted

## One thing a player owns, bought from a shop.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_my_inventory().completed
## for row in result.value.items:
##     if row.status == FlockPlayerInventory.STATUS_UNUSED:
##         print("can consume ", row.id)
## [/codeblock]
##
## [b][member rewards] is only sent on the purchase and consume routes.[/b] The
## API keeps two shapes for this record: the listing route answers a plain row
## with no rewards member at all, while buying or consuming answers a detail row
## that carries the reward snapshot taken when the row was created. So an empty
## [member rewards] on a row read from the listing means "not sent here", not
## "this item grants nothing" — ask the [FlockShopItem] if you need that.

## The row exists and has not been consumed.
const STATUS_UNUSED := "unused"

## The row has been consumed and its rewards granted.
const STATUS_USED := "used"

## The row was taken back by a refund. It cannot be consumed.
const STATUS_REVOKED := "revoked"

var id: String = ""

## Whose row this is.
var player_id: String = ""

## What was bought.
var shop_item_id: String = ""

## Where the row is in its lifecycle. See [constant STATUS_UNUSED],
## [constant STATUS_USED] and [constant STATUS_REVOKED].
##
## An open set, like every other server-chosen status string here: the API
## declares it as a plain required string with no vocabulary.
var status: String = ""

var created_at: String = ""

## When it was consumed. Empty while the row is still unused — the server sends
## an explicit null there rather than omitting the member.
var used_at: String = ""

## The reward snapshot taken when this row was bought.
##
## Empty on a row read from the inventory listing, which does not carry the
## member. See this class's own description.
var rewards: Array[FlockShopItemReward] = []


## True when this row has been consumed.
##
## Reads [member used_at] rather than comparing [member status] against a
## constant: the status vocabulary is the server's to widen, while a consumed
## row is exactly one that has a consumption time.
##
## [b]Not the same as "can still be consumed".[/b] A row taken back by a refund
## has the status [constant STATUS_REVOKED], and a consumption time only if it was
## consumed first, so one never consumed is not used and still cannot be consumed. Offer a row to consume only while [member status]
## is [constant STATUS_UNUSED].
func is_used() -> bool:
	return not used_at.is_empty()


## True when this record describes a row the server actually sent.
##
## An empty [member id] means there was no row — which is a meaningful answer on
## a purchase, not a malformed response. See
## [method FlockPurchaseResult.has_inventory_row], which is what a caller should
## normally ask.
func exists() -> bool:
	return not id.is_empty()


## An empty row, standing for "the server reported none".
static func none() -> FlockPlayerInventory:
	return FlockPlayerInventory.new()


static func from_dict(dict: Dictionary) -> FlockPlayerInventory:
	var row := FlockPlayerInventory.new()
	row.id = str(dict["id"]) if dict.get("id") != null else ""  # a null would read as the text "<null>"
	row.player_id = str(dict.get("player_id", ""))
	row.shop_item_id = str(dict.get("shop_item_id", ""))
	row.status = str(dict.get("status", ""))
	row.created_at = str(dict.get("created_at", ""))

	# Declared nullable and sent as an explicit null while the row is unused, so
	# the key exists and `get(key, default)` returns that null, not the default.
	var used: Variant = dict.get("used_at")
	row.used_at = str(used) if used != null else ""

	row.rewards = FlockShopItemReward.list_from_wire(dict.get("rewards"))
	return row


## Builds an inventory row from a member that is allowed to be null.
##
## Purchase answers a null row for an item that grants its contents outright, so
## this maps both a missing member and an explicit null onto an empty record
## rather than failing.
static func from_wire(raw: Variant) -> FlockPlayerInventory:
	if typeof(raw) != TYPE_DICTIONARY:
		return FlockPlayerInventory.none()
	return FlockPlayerInventory.from_dict(raw)


func _to_string() -> String:
	return "FlockPlayerInventory(%s item=%s status=%s)" % [id, shop_item_id, status]
