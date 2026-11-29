# Shop and inventory

The catalogue, buying, consuming, and what a player owns.

← [Back to the README](../README.md)

```gdscript
var shops: FlockResult = await Flock.shop.get_all().completed
var items: FlockResult = await Flock.shop.get_items_by_shop(shop_id).completed

# shop_item_id is the shop item's id (FlockShopItem.id, from the shop's shop_items):
# not the item's name, and not the shop's id.
var bought: FlockResult = await Flock.shop.purchase(shop_item_id).completed
if not bought.ok:
    push_warning(bought.error.describe())   # what went wrong, then "Fix: ..."
if bought.ok:
    if bought.value.has_wallet():
        show_balance(bought.value.wallet)
    for grant in bought.value.granted:
        print("granted ", grant.amount, " ", grant.code)

await Flock.shop.consume(inventory_entry_id).completed
var inventory: FlockResult = await Flock.shop.get_my_inventory().completed
```

A purchase can legitimately create no inventory row (a currency pack) and move no currency, which is
why `has_inventory_row()` and `has_wallet()` exist rather than leaving you to test for an empty id.
The catalogue is cached; **nothing player-side is** — an inventory read while offline fails rather
than answering a stale one.

An item, or a shop, set to Inactive in the dashboard is left out of what `get_all()`, `get_by_name()`
and `get_items_by_shop()` list (`get_item()` still reads it), and buying it is refused with
`shop.item_not_for_sale`. That refusal also drops the cached catalogue, so read the shop again and
offer what it lists. While a player is signed in, `purchase()` buys for that
player only: a `player_id` naming anyone else is refused with `shop.player_mismatch`.

`purchase()` reads the item before buying it (the same read as `get_item()`, so an item already read
answers from memory). When that read fails, the purchase stops there: nothing is sent or bought, and
the read's failure is the answer. An id no item has answers `shop_item.shop_item_not_found` (an item
read earlier and deleted since still answers from memory, and the purchase then answers
`shop.item_not_found`), and a server that cannot be reached, with no copy of the item kept, answers
its network failure. A purchase cancelled while its item is read is never sent, and neither is one for
the signed-in player when that player signs out or changes during the read: it answers
`flock.cancelled`. A purchase that names its `player_id` is sent as named.

Offer an inventory row to consume while its `status` is `FlockPlayerInventory.STATUS_UNUSED`. A row
taken back by a refund reads `revoked`; if it was never consumed it has no consumption time, so
`is_used()` is false for it, and consuming it is still refused with `player_inventory.already_used`.
