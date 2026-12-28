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
        show_balance(bought.value.balances.balance_of("Gold"))
    for grant in bought.value.granted:
        print("granted ", grant.amount, " ", grant.code)

await Flock.shop.consume(inventory_entry_id).completed
var inventory: FlockResult = await Flock.shop.get_my_inventory().completed
```

## A shop screen

```gdscript
var wallet_read: FlockResult = await Flock.player.get_wallet().completed
var owned_read: FlockResult = await Flock.shop.get_owned_item_counts().completed
if wallet_read.ok and owned_read.ok:
    var wallet: FlockWallet = wallet_read.value
    var owned: Dictionary = owned_read.value
    for item in shop.shop_items:   # a FlockShop, such as the value of Flock.shop.get_by_name()
        show_item(item, wallet.can_afford(item), owned.get(item.id, 0))
```

```csharp
var wallet = await FlockClient.Player.GetWalletAsync();
var owned = await FlockClient.Shop.GetOwnedItemCountsAsync();
if (wallet.Ok && owned.Ok)
    foreach (FlockShopItem item in shop.ShopItems)
        ShowItem(item, wallet.Value.CanAfford(item), owned.Value.TryGetValue(item.Id, out long held) ? held : 0);
```

| Call | What it answers |
|---|---|
| `Flock.player.get_wallet()` | A `FlockWallet`: `game_currencies` and `real_currencies` by code, `balance_of(code)`, `holds(code)` and `can_afford(item)`, which is false for a real-money item. Codes are case-sensitive. |
| `Flock.shop.get_owned_item_counts()` | How many unused entries of each shop item the player holds, by shop item id. An item they hold none of is not in it. |
| `Flock.shop.owns(shop_item_id)` | Whether they hold one. It reads the whole inventory, so for a screen of items use the counts. |
| `Flock.shop.consume_one(shop_item_id)` | Uses up one, without reading the inventory yourself. With none left it uses nothing and answers `FlockError.ITEM_NOT_OWNED`. |

The wallet is read once per launch and kept: this game's purchases, consumes and grants of funds update it. For a
balance changed elsewhere (another device, the dashboard, a dashboard trigger), call `Flock.player.clear_player_data_cache()` first.
A `FlockWallet` you hold does not change; ask again after buying, or read the purchase's own
`balances`. The inventory calls always ask the server.

## Items that cost real money

`is_real_money` says an item is paid with real money instead of the player's wallet. `purchase()` cannot
buy such an item: the server refuses it with `shop.real_currency_needs_checkout`. That refusal also drops the
cached catalogue, so the next read carries the item's current `is_real_money`.

```gdscript
# shop is a FlockShop, such as the value of Flock.shop.get_by_name().
for item in shop.shop_items:
    if item.is_real_money:
        # "" when the item has no Google Play product id in the dashboard.
        var product_id: String = item.store_product_ids.get(FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, "")
        print(item.name, " costs real money, Google Play product: ", product_id)
    else:
        print(item.name, " costs ", item.price, " ", item.currency)
```

```csharp
foreach (FlockShopItem item in shop.ShopItems)
{
    if (!item.IsRealMoney)
        GD.Print($"{item.Name} costs {item.Price} {item.Currency}");
    else if (item.StoreProductIds.TryGetValue(FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, out var productId))
        GD.Print($"{item.Name} costs real money, Google Play product: {productId}");
}
```

| Field | What it holds |
|---|---|
| `is_real_money` | The server's answer, from the real currencies in the game version's currency config. False when the server does not say (an older one). |
| `store_product_ids` | The item's product id by store name, as entered in the dashboard: `PAYMENT_PROVIDER_APPLE_APP_STORE`, `PAYMENT_PROVIDER_GOOGLE_PLAY`. An item can have product ids without costing real money. |
| `price` | For real money, the amount in the currency's smallest unit: 199 in USD is $1.99. For a game currency, whole units. |
| `type` | `ITEM_TYPE_STANDARD` and `ITEM_TYPE_CONSUMABLE` are owned after buying, a consumable granting its rewards when consumed; `ITEM_TYPE_CURRENCY_PACK` grants them during the purchase. Other values can come later. |

The payment providers' names are constants on `FlockShopItem` too: the two stores above, and
`PAYMENT_PROVIDER_STRIPE`, `PAYMENT_PROVIDER_TAP` and `PAYMENT_PROVIDER_MOYASAR` for web checkout. The
server does not list which of them an item can be paid with. This version reads real-money items; it has
no call that buys one yet.

## Buying, consuming and the inventory

`get_player_inventory(player_id)` reads another player's inventory, and `purchase_for_player(shop_item_id,
player_id)` buys for a player you name, which the server allows only while nobody else is signed in.

A purchase can legitimately create no inventory row (a currency pack) and move no currency, which is
why `has_inventory_row()` and `has_wallet()` exist rather than leaving you to test for an empty id.
The catalogue is cached; **nothing player-side is** — an inventory read while offline fails rather
than answering a stale one. `get_items_by_shop(shop_id, patch_id)` lists only the items set to that
game patch in the dashboard; leave `patch_id` empty for all of them.

**A purchase is sent again when no answer comes or the server fails, and the player is charged once.** Each call to
`purchase()` carries a key of its own, and the server answers a repeat of a key with the purchase it
already made. Up to `max_attempts` sends are made, with a growing wait (about two minutes with the default settings
when nothing answers), and fewer when the game cancels the
call or the player signs out or changes. Calling `purchase()` again is a new purchase with a new key.

**A consume is sent once.** The one refusal it is sent again after is `player.expired_token`, once the
sign-in is renewed: the server checks the token before it does anything.

When a purchase or a consume fails and may still have gone through (no answer, a server failure, an
answer that could not be read), `error.outcome_unknown` is true (`OutcomeUnknown` in C#) and the next
wallet read comes from the server. Read the wallet and the inventory before offering it again:

```gdscript
var bought: FlockResult = await Flock.shop.purchase(shop_item_id).completed
if not bought.ok and bought.error.outcome_unknown:
    refresh_shop_screen()   # it may have been bought: show what the server says now
```

A call the game cancels itself answers `flock.cancelled` at once. `outcome_unknown` is true when the purchase,
consume or grant had already been sent, and false when nothing was. When it is true, call
`Flock.player.clear_player_data_cache()`, then read the wallet and the inventory before offering it again.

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
taken back by a refund reads `FlockPlayerInventory.STATUS_REVOKED`; if it was never consumed it has no consumption time, so
`is_used()` is false for it, and consuming it is still refused with `player_inventory.already_used`.
