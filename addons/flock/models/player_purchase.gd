class_name FlockPlayerPurchase
extends RefCounted

## One of the signed-in player's purchases as the server holds it: what it was for, where
## it got to and what it granted.
##
## [b]A web checkout's purchase starts [constant STATUS_PENDING][/b] and becomes paid, failed
## or expired. One that failed or expired can still turn paid later, if a payment for it
## goes through after all.

## Waiting to be paid.
const STATUS_PENDING := "pending"
## Paid, and its item delivered.
const STATUS_PAID := "paid"
## The gateway reported the payment failed.
const STATUS_FAILED := "failed"
## Not paid in time.
const STATUS_EXPIRED := "expired"
## Paid, then refunded.
const STATUS_REFUNDED := "refunded"

var id: String = ""
var shop_item_id: String = ""
## See [constant FlockShopItem.ITEM_TYPE_STANDARD].
var item_type: String = ""
## Where the purchase got to, such as [constant STATUS_PAID]. The server can add to these.
var status: String = ""
## The price, in the smallest unit of [member price_currency] for real money.
var price_amount: int = 0
var price_currency: String = ""
## How it was paid, such as [code]wallet[/code] or [code]external[/code].
var settlement_method: String = ""
## The store or gateway that took the payment. Empty for one paid from the wallet.
var payment_provider: String = ""
## What the purchase granted. Empty until it is paid.
var granted: Array[FlockShopItemReward] = []
## The inventory entry it created. Empty when it created none.
var player_inventory_id: String = ""
var created_at: String = ""
## When it was paid. Empty until then.
var settled_at: String = ""
## When it was refunded. Empty when it was not.
var refunded_at: String = ""
## Flock's deadline for a checkout, which stays pending past it until the gateway says how it ended. Empty for other purchases.
var expires_at: String = ""


func is_pending() -> bool:
	return status == STATUS_PENDING


func is_paid() -> bool:
	return status == STATUS_PAID


static func from_dict(dict: Dictionary) -> FlockPlayerPurchase:
	var purchase := FlockPlayerPurchase.new()
	for member in ["id", "shop_item_id", "item_type", "status", "price_currency", "settlement_method",
			"payment_provider", "player_inventory_id", "created_at", "settled_at", "refunded_at", "expires_at"]:
		purchase.set(member, FlockCheckout._text(dict.get(member)))
	var price: Variant = dict.get("price_amount")
	purchase.price_amount = int(price) if price is float or price is int else 0
	purchase.granted = FlockShopItemReward.list_from_wire(dict.get("granted"))
	return purchase


func _to_string() -> String:
	return "FlockPlayerPurchase(%s %s of %s)" % [id, status, shop_item_id]
