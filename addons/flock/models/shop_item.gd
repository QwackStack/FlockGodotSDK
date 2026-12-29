class_name FlockShopItem
extends RefCounted

## One thing a shop sells.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_item(item_id).completed
## if result.ok and not result.value.is_real_money:
##     print("%s costs %d %s" % [result.value.name, result.value.price, result.value.currency])
## [/codeblock]
##
## [b]What buying it does depends on [member type].[/b] A plain item creates a
## row the player then owns and can consume later; a consumable does the same and
## grants its rewards when consumed; a currency pack grants them during the
## purchase and creates no row.
## [method FlockPurchaseResult.has_inventory_row] is how a caller tells those
## apart without guessing from the type string.

## An item the player owns after buying, held in inventory until consumed.
const ITEM_TYPE_STANDARD := "standard"

## An item that grants currency during the purchase and creates no inventory row.
const ITEM_TYPE_CURRENCY_PACK := "currency_pack"

## An item the player owns after buying, whose rewards are granted when it is consumed.
const ITEM_TYPE_CONSUMABLE := "consumable"

## The App Store. A key of [member store_product_ids].
const PAYMENT_PROVIDER_APPLE_APP_STORE := "apple_app_store"

## Google Play. A key of [member store_product_ids].
const PAYMENT_PROVIDER_GOOGLE_PLAY := "google_play"

## Stripe, a web checkout, which has no product ids.
const PAYMENT_PROVIDER_STRIPE := "stripe"

## Tap, a web checkout, which has no product ids.
const PAYMENT_PROVIDER_TAP := "tap"

## Moyasar, a web checkout, which has no product ids.
const PAYMENT_PROVIDER_MOYASAR := "moyasar"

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

## What it costs in [member currency]. A game currency is counted in whole units; real
## money ([member is_real_money]) in the currency's smallest unit, so 199 in USD is $1.99.
var price: int = 0

## Which currency pays for it, as the game version's currency configuration
## names it. Not the same namespace a reward's [member FlockShopItemReward.code]
## is drawn from — an item is normally bought with a game currency and may grant
## a real one.
var currency: String = ""

## Whether the item is paid with real money instead of the player's wallet, as the
## server says. [method FlockShopProvider.purchase] buys such an item only once
## [method FlockStoreProvider.start] was called; before that the server refuses it with
## [constant FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT]. Show its price with
## [method FlockStoreProvider.get_price_text]. False when the server does not say.
var is_real_money: bool = false

## The item's product id in each store, by store name
## ([constant PAYMENT_PROVIDER_APPLE_APP_STORE], [constant PAYMENT_PROVIDER_GOOGLE_PLAY]).
## Empty when none is set; a store with no constant here is kept too. Having product ids
## does not mean the item costs real money: [member is_real_money] says that.
var store_product_ids: Dictionary[String, String] = {}

## What kind of item this is. See [constant ITEM_TYPE_STANDARD],
## [constant ITEM_TYPE_CURRENCY_PACK] and [constant ITEM_TYPE_CONSUMABLE].
##
## [b]An open set.[/b] The API declares this as a plain string with no
## vocabulary at all, so the constants above are the values seen in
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

	# Only a JSON true: an older server sends nothing, and an odd value must not fail the read.
	var real_money: Variant = dict.get("is_real_money")
	item.is_real_money = real_money is bool and real_money

	var product_ids: Variant = dict.get("store_skus")
	if typeof(product_ids) == TYPE_DICTIONARY:
		for store in product_ids:
			if typeof(product_ids[store]) == TYPE_STRING:
				item.store_product_ids[store] = product_ids[store]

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
