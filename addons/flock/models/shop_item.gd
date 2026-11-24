class_name FlockShopItem
extends RefCounted

## One thing a shop sells.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_item(item_id).completed
## if result.ok:
##     print("%s costs %d %s" % [result.value.name, result.value.price, result.value.currency])
## [/codeblock]
##
## [b]What buying it does depends on [member type].[/b] A plain item creates a
## row the player then owns and can consume later; an item that grants its
## contents outright hands them over during the purchase and creates no row.
## [method FlockPurchaseResult.has_inventory_row] is how a caller tells those
## apart without guessing from the type string.

## An item the player owns after buying, held in inventory until consumed.
const ITEM_TYPE_STANDARD := "standard"

## An item that grants currency during the purchase and creates no inventory row.
const ITEM_TYPE_CURRENCY_PACK := "currency_pack"

var id: String = ""
var name: String = ""

## Whether the dashboard is offering this item. Kept verbatim — the API declares
## no vocabulary for it, so it is read as an open set like every other
## server-chosen status string in this SDK.
var status: String = ""

## Which shop sells it.
var shop_id: String = ""

## The config patch this item's pricing came from, when one applied. Empty when
## the item is priced as authored.
var patch_id: String = ""

## What it costs, in whole units of [member currency].
var price: int = 0

## Which currency pays for it, as the game version's currency configuration
## names it. Not the same namespace a reward's [member FlockShopItemReward.code]
## is drawn from — an item is normally bought with a game currency and may grant
## a real one.
var currency: String = ""

## What kind of item this is. See [constant ITEM_TYPE_STANDARD] and
## [constant ITEM_TYPE_CURRENCY_PACK].
##
## [b]An open set.[/b] The API declares this as a plain string with no
## vocabulary at all, so the two constants above are the values seen in
## practice rather than the values allowed. An unfamiliar type passes through
## verbatim and must not be treated as an error.
var type: String = ""

## What buying or consuming this item grants. Empty for a plain item.
var rewards: Array[FlockShopItemReward] = []

## Free-form data the dashboard attached to the item. Kept as sent — the API
## types it as an open object, so there is no shape to model.
var data: Dictionary = {}

var created_at: String = ""
var updated_at: String = ""


## True when buying or consuming this item grants something.
func has_rewards() -> bool:
	return not rewards.is_empty()


static func from_dict(dict: Dictionary) -> FlockShopItem:
	var item := FlockShopItem.new()
	item.id = str(dict.get("id", ""))
	item.name = str(dict.get("name", ""))
	item.status = str(dict.get("status", ""))
	item.shop_id = str(dict.get("shop_id", ""))
	item.price = int(dict.get("price", 0))
	item.currency = str(dict.get("currency", ""))
	item.created_at = str(dict.get("created_at", ""))
	item.updated_at = str(dict.get("updated_at", ""))

	# Declared nullable and sent as an explicit null on an unpatched item, so the
	# key exists and `get(key, default)` hands back the null rather than "".
	var patch: Variant = dict.get("patch_id")
	item.patch_id = str(patch) if patch != null else ""

	var kind: Variant = dict.get("type")
	item.type = str(kind) if kind != null else ""

	item.rewards = FlockShopItemReward.list_from_wire(dict.get("rewards"))

	var extra: Variant = dict.get("data")
	if typeof(extra) == TYPE_DICTIONARY:
		item.data = extra

	return item


## Builds an item list from a wire array, skipping anything that is not an
## object. An absent or null array is an empty list.
static func list_from_wire(raw: Variant) -> Array[FlockShopItem]:
	var items: Array[FlockShopItem] = []
	if typeof(raw) != TYPE_ARRAY:
		return items
	for entry in raw:
		if typeof(entry) == TYPE_DICTIONARY:
			items.append(FlockShopItem.from_dict(entry))
	return items


func _to_string() -> String:
	return "FlockShopItem(%s '%s' %d %s type=%s)" % [id, name, price, currency, type]
