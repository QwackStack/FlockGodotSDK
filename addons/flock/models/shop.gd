class_name FlockShop
extends RefCounted

## One storefront and everything it sells.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.get_by_name("TestShop").completed
## if result.ok:
##     for item in result.value.shop_items:
##         if not item.is_real_money:
##             print(item.name, " ", item.price, " ", item.currency)
## [/codeblock]
##
## [b][member shop_items] arrives inline and is kept whole.[/b] Every route that
## answers with a shop sends its items nested inside it, and the API declares
## the member required. The content code generator reads a shop's items from
## here rather than making a second call per shop, so this list must not be
## normalized away into a side lookup.

var id: String = ""
var name: String = ""

## Whether the dashboard is offering this shop. Kept verbatim; the API declares
## no vocabulary for it.
var status: String = ""

var game_id: String = ""

## Which game version this shop belongs to. Shop names are unique per version
## rather than per game, which is why looking one up by name needs the version
## header — see [method FlockShopProvider.get_by_name].
var game_version_id: String = ""

## Storefront settings. Never null; an empty [FlockShopData] when the server
## sent none.
var data: FlockShopData = null

## Everything this shop sells, as sent. Empty when the shop lists nothing.
var shop_items: Array[FlockShopItem] = []

var created_at: String = ""
var updated_at: String = ""


## The item with this id, or null when this shop does not sell it.
##
## A local lookup over [member shop_items] — no request. Returning null rather
## than failing keeps "does this shop carry X" a question a caller can ask.
func find_item(shop_item_id: String) -> FlockShopItem:
	for item in shop_items:
		if (item as FlockShopItem).id == shop_item_id:
			return item
	return null


## The first item with this name, or null when this shop sells nothing by it.
##
## Names are author-chosen and the API does not promise they are unique within a
## shop, so this answers the first match rather than pretending there is only
## one.
func find_item_by_name(item_name: String) -> FlockShopItem:
	for item in shop_items:
		if (item as FlockShopItem).name == item_name:
			return item
	return null


static func from_dict(dict: Dictionary) -> FlockShop:
	var shop := FlockShop.new()
	shop.id = str(dict.get("id", ""))
	shop.name = str(dict.get("name", ""))
	shop.status = str(dict.get("status", ""))
	shop.game_id = str(dict.get("game_id", ""))
	shop.game_version_id = str(dict.get("game_version_id", ""))
	shop.created_at = str(dict.get("created_at", ""))
	shop.updated_at = str(dict.get("updated_at", ""))

	var settings: Variant = dict.get("data")
	shop.data = FlockShopData.from_dict(settings) if typeof(settings) == TYPE_DICTIONARY \
		else FlockShopData.new()

	shop.shop_items = FlockShopItem.list_from_wire(dict.get("shop_items"))
	return shop


## Builds a shop list from a wire array, skipping anything that is not an object.
static func list_from_wire(raw: Variant) -> Array[FlockShop]:
	var shops: Array[FlockShop] = []
	if typeof(raw) != TYPE_ARRAY:
		return shops
	for entry in raw:
		if typeof(entry) == TYPE_DICTIONARY:
			shops.append(FlockShop.from_dict(entry))
	return shops


func _to_string() -> String:
	return "FlockShop(%s '%s', %d item(s))" % [id, name, shop_items.size()]
