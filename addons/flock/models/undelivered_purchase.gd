class_name FlockUndeliveredPurchase
extends RefCounted

## A purchase the player paid a phone's store for that Flock could not deliver. It stays
## unfinished in the store and is sent again, at the latest at the player's next sign-in. Never made by
## a web checkout, which Flock's server delivers by itself. A one-time item another Flock player bought
## and holds, which [method FlockStoreProvider.restore] lists here too, is not sent again.

## The shop item. Null when it can no longer be read, or when two items sell the product.
var item: FlockShopItem = null

## The store's product id.
var product_id: String = ""

## Why it was not delivered, with its fix.
var error: FlockError = null
