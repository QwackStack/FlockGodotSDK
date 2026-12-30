class_name FlockPurchaseResult
extends RefCounted

## What one purchase produced: the row it created, what it granted outright, and
## the wallet afterwards.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.purchase(item_id).completed
## if result.ok:
##     var purchase: FlockPurchaseResult = result.value
##     if purchase.has_inventory_row():
##         print("now owns ", purchase.inventory.id)
##     for reward in purchase.granted:
##         print("+%d %s" % [reward.amount, reward.code])
##     if purchase.has_wallet():
##         print("balance now ", purchase.balances.balance_of("Gold"))
## [/codeblock]
##
## [b]Both [member inventory] and [member wallet] are legitimately absent.[/b]
## An item that hands its contents over during the purchase creates no row, and
## a purchase that moved no currency reports no wallet. The server sends an
## explicit null in each case rather than omitting the member, so the key is
## present and holds null. [method has_inventory_row] and [method has_wallet]
## are the tests — checking the members for emptiness at a call site reads as
## defending against a malformed answer rather than handling the documented one.

## Identifies this purchase server-side. Always sent.
var purchase_id: String = ""

## What kind of item was bought, echoed from the item. See
## [constant FlockShopItem.ITEM_TYPE_STANDARD].
var item_type: String = ""

## The row the purchase created. Never null; an empty record when the item
## granted its contents outright. Ask [method has_inventory_row] first. After a real-money
## purchase paid on a web page only its [member FlockPlayerInventory.id] and
## [member FlockPlayerInventory.shop_item_id] are filled: read the rest from
## [method FlockShopProvider.get_my_inventory].
var inventory: FlockPlayerInventory = null

## What the purchase granted immediately. Empty for a plain item, never null.
var granted: Array[FlockShopItemReward] = []

## Balances after the charge and any grant. Never null; an empty record when the
## purchase moved no currency. Ask [method has_wallet] first.
##
## Carrying it is what lets a shop show the new balance without a second call. A real-money
## purchase paid on a web page never reports it, whatever it granted: read
## [method FlockPlayerProvider.get_wallet].
var wallet: FlockPlayerData = null

## Where the purchase got to, such as [constant FlockPlayerPurchase.STATUS_PAID]. A store purchase sent
## again after it was refunded answers [constant FlockPlayerPurchase.STATUS_REFUNDED] with what it once
## delivered, which the player no longer has. Empty when the server does not say (an older one).
var status: String = ""

## The balances in [member wallet], by currency code. Never null; empty when
## [method has_wallet] is false, which says nothing moved, not that the player has nothing.
var balances: FlockWallet = null


## True when the purchase created a row the player now owns.
##
## Ask this rather than testing [member inventory] yourself: an empty row is a
## [b]meaningful[/b] answer — the item handed its contents over outright — and
## nothing about a bare emptiness check says so at the call site.
func has_inventory_row() -> bool:
	return inventory != null and inventory.exists()


## True when the server reported the wallet, which it does only when currency
## actually moved.
func has_wallet() -> bool:
	return wallet != null and not wallet.id.is_empty()


## True when the purchase granted anything immediately.
func has_grants() -> bool:
	return not granted.is_empty()


## The result of a purchase paid on a web page, which the server reports as one of the player's
## purchases: its wallet is not part of that, and of its inventory row only the ids are.
static func _from_paid(purchase: FlockPlayerPurchase) -> FlockPurchaseResult:
	var result := FlockPurchaseResult.new()
	result.purchase_id = purchase.id
	result.item_type = purchase.item_type
	result.status = purchase.status
	result.granted = purchase.granted
	result.inventory = FlockPlayerInventory.none()
	if not purchase.player_inventory_id.is_empty():
		result.inventory.id = purchase.player_inventory_id
		result.inventory.shop_item_id = purchase.shop_item_id
	result.wallet = FlockPlayerData.new()
	result.balances = FlockWallet._from_row(result.wallet)
	return result


static func from_dict(dict: Dictionary) -> FlockPurchaseResult:
	var result := FlockPurchaseResult.new()
	# A null id would read as the text "<null>", a purchase that seems to have a name.
	result.purchase_id = str(dict["purchase_id"]) if dict.get("purchase_id") != null else ""
	result.item_type = str(dict.get("item_type", ""))
	result.status = str(dict["status"]) if dict.get("status") != null else ""

	# `inventory` and `wallet` are declared nullable and arrive as explicit
	# nulls, so `get(key, default)` returns the stored null and never the
	# default. Both are mapped onto empty records rather than being left null.
	result.inventory = FlockPlayerInventory.from_wire(dict.get("inventory"))

	var wallet_value: Variant = dict.get("wallet")
	result.wallet = FlockPlayerData.from_dict(wallet_value) \
		if typeof(wallet_value) == TYPE_DICTIONARY else FlockPlayerData.new()
	result.balances = FlockWallet._from_row(result.wallet)

	result.granted = FlockShopItemReward.list_from_wire(dict.get("granted"))
	return result


func _to_string() -> String:
	return "FlockPurchaseResult(%s type=%s row=%s grants=%d wallet=%s)" \
		% [purchase_id, item_type, has_inventory_row(), granted.size(), has_wallet()]
