class_name FlockCheckout
extends RefCounted

## A web checkout Flock opened for a real-money item. Nothing is paid or delivered yet:
## the player pays on [member payment_url], and [method FlockShopProvider.get_purchase]
## says how it ended. [method FlockShopProvider.purchase] does all of this by itself once
## [method FlockStoreProvider.start] was called.

## The purchase the checkout pays for, as [method FlockShopProvider.get_purchase] takes it.
var purchase_id: String = ""

## The gateway it was opened with, such as [constant FlockShopItem.PAYMENT_PROVIDER_STRIPE].
var provider: String = ""

## The gateway's payment page, to open in the player's browser.
var payment_url: String = ""

## Flock's deadline for it. It stays pending past this until the gateway says how it ended. Empty when the server sent none.
var expires_at: String = ""


static func from_dict(dict: Dictionary) -> FlockCheckout:
	var checkout := FlockCheckout.new()
	checkout.purchase_id = _text(dict.get("purchase_id"))
	checkout.provider = _text(dict.get("provider"))
	checkout.payment_url = _text(dict.get("payment_url"))
	checkout.expires_at = _text(dict.get("expires_at"))
	return checkout


static func _text(value: Variant) -> String:
	return value if value is String else ""


# The payment page is left out: whoever holds its address can open it.
func _to_string() -> String:
	return "FlockCheckout(%s with %s)" % [purchase_id, provider]
