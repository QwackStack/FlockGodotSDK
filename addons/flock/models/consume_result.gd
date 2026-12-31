class_name FlockConsumeResult
extends RefCounted

## What consuming an owned item produced: the updated row, what it granted, and
## the wallet afterwards.
##
## [codeblock]
## var result: FlockResult = await Flock.shop.consume(inventory_id).completed
## if result.ok:
##     for reward in result.value.granted:
##         print("+%d %s" % [reward.amount, reward.code])
## [/codeblock]
##
## [b][member inventory] is always sent here, unlike on a purchase.[/b] The API
## declares it required and non-nullable on this route — consuming acts on a row
## that must already exist, so there is no "no row" case to model. That is why
## this type has no [code]has_inventory_row()[/code] counterpart while
## [FlockPurchaseResult] does.

## The row as it now stands: consumed, with its consumption time set.
var inventory: FlockPlayerInventory = null

## What consuming it granted. Empty when the item carried no rewards, never null.
var granted: Array[FlockShopItemReward] = []

## Balances after the grant. Never null; an empty record when consuming moved no
## currency — which is the ordinary case for an item that grants nothing.
var wallet: FlockPlayerData = null

## The balances in [member wallet], by currency code. Never null; empty when
## [method has_wallet] is false, which says nothing moved, not that the player has nothing.
var balances: FlockWallet = null


## True when the server reported the wallet, which it does only when currency
## actually moved.
func has_wallet() -> bool:
	return wallet != null and not wallet.id.is_empty()


## True when consuming granted anything.
func has_grants() -> bool:
	return not granted.is_empty()


static func from_dict(dict: Dictionary) -> FlockConsumeResult:
	var result := FlockConsumeResult.new()

	result.inventory = FlockPlayerInventory.from_wire(dict.get("inventory"))

	# Declared nullable and sent as an explicit null when nothing moved, so the
	# key exists and holds null rather than being absent.
	var wallet_value: Variant = dict.get("wallet")
	result.wallet = FlockPlayerData.from_dict(wallet_value) \
		if typeof(wallet_value) == TYPE_DICTIONARY else FlockPlayerData.new()
	result.balances = FlockWallet._from_row(result.wallet)

	result.granted = FlockShopItemReward.list_from_wire(dict.get("granted"))
	return result


func _to_string() -> String:
	return "FlockConsumeResult(row=%s grants=%d wallet=%s)" \
		% [inventory.id if inventory != null else "", granted.size(), has_wallet()]
