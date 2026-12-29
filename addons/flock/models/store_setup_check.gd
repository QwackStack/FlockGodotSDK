class_name FlockStoreSetupCheck
extends RefCounted

## What [method FlockStoreProvider.check_setup] found, for a developer: what still has to be set
## up before the game can sell for real money. On a web checkout, the only way to pay this version can
## start, just [member not_checked] is filled.

## The real-money items whose product the phone's store does not have.
var not_found_in_store: Array[FlockShopItem] = []

## The real-money items with no product id for the phone's store in the Flock dashboard.
var missing_product_id: Array[FlockShopItem] = []

## Whether Flock's server can ask the store about a purchase with the game's keys.
var server_can_check_purchases: bool = false

## Why the server cannot, with its fix. Null when it can, or was not asked.
var server_problem: FlockError = null

## What could not be checked, and how to check it by hand. Empty when everything was.
var not_checked: String = ""


## True when everything was checked and nothing is missing.
func is_ready() -> bool:
	return not_checked.is_empty() and server_can_check_purchases \
		and not_found_in_store.is_empty() and missing_product_id.is_empty()
