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

`get_player_inventory(player_id)` reads another player's inventory, and `purchase_for_player(shop_item_id,
player_id)` buys for a player you name, which the server allows only while nobody else is signed in.

A purchase can legitimately create no inventory row (a currency pack) and move no currency, which is
why `has_inventory_row()` and `has_wallet()` exist rather than leaving you to test for an empty id.
The catalogue is cached; **nothing player-side is** — an inventory read while offline fails rather
than answering a stale one. `get_items_by_shop(shop_id, patch_id)` lists only the items set to that
game patch in the dashboard; leave `patch_id` empty for all of them.

A purchase or a consume is sent once. When it fails with no answer (a timeout, a lost connection),
a server failure or an answer that could not be read, it may still have gone through: its fix says
so, and the next wallet read comes from the server, so read the wallet and the inventory before
offering it again. The one refusal either is sent again after is `player.expired_token`, once the
sign-in is renewed: the server checks the token before it does anything.

An item, or a shop, set to Inactive in the dashboard is left out of what `get_all()`, `get_by_name()`
and `get_items_by_shop()` list (`get_item()` still reads it), and buying it is refused with
`shop.item_not_for_sale`. That refusal also drops the cached catalogue, so read the shop again and
offer what it lists. `purchase()` buys for the signed-in player. The server buys for whoever is signed in
when the purchase is sent, so `purchase_for_player()` naming anyone else then is refused with `shop.player_mismatch`
and buys nothing. With nobody signed in it buys for the player named, but only for a game the server still lets buy
without a sign-in: from 2027-01-31 it refuses that for every game, and already does for a game set to require one,
with `player.missing_token`.

`purchase()` reads the item before buying it (the same read as `get_item()`, so an item already read
answers from memory). When that read fails, the purchase stops there: nothing is sent or bought, and
the read's failure is the answer. An id no item has answers `shop_item.shop_item_not_found` (an item
read earlier and deleted since still answers from memory, and the purchase then answers
`shop.item_not_found`), and a server that cannot be reached, with no copy of the item kept, answers
its network failure. A purchase cancelled while its item is read is never sent, and neither is one for
the signed-in player when that player signs out or changes during the read: it answers
`flock.cancelled`. A `purchase_for_player()` is not cancelled when a player signs in or out during the read, but a
player signed in by the time it is sent must be the one it names.

Offer an inventory row to consume while its `status` is `FlockPlayerInventory.STATUS_UNUSED`. A row
taken back by a refund reads `revoked`; if it was never consumed it has no consumption time, so
`is_used()` is false for it, and consuming it is still refused with `player_inventory.already_used`.
