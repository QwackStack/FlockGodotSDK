class_name FlockUndeliveredPurchase
extends RefCounted

## A purchase the player paid a phone's store for that Flock could not deliver. It stays
## unfinished in the store and is sent again. Never made by a web checkout, which Flock's
## server delivers by itself, and so not made by this version, which cannot start a phone's store.

## The shop item. Null when no shop item sells the product any more.
var item: FlockShopItem = null

## The store's product id.
var product_id: String = ""

## Why it was not delivered, with its fix.
var error: FlockError = null
