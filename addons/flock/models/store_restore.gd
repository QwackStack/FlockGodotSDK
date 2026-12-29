class_name FlockStoreRestore
extends RefCounted

## What [method FlockStoreProvider.restore] brought back from a phone's store. Both lists are
## empty on a web checkout, whose purchases Flock's server already holds, the only way
## to pay this version can start.

## The one-time items the signed-in player holds from this store account's purchases.
var restored: Array[FlockShopItem] = []

## The purchases Flock did not deliver, such as one made on another Flock account.
var not_delivered: Array[FlockUndeliveredPurchase] = []
