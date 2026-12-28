class_name FlockShopProvider
extends FlockProviderBase

## Shops, what they sell, buying it and what the player owns — reached as
## [code]Flock.shop[/code].
##
## [codeblock]
## var shop: FlockResult = await Flock.shop.get_by_name("TestShop").completed
## if shop.ok:
##     var buying: FlockResult = await Flock.shop.purchase(shop.value.shop_items[0].id).completed
##     if buying.ok and buying.value.has_wallet():
##         print("balance now ", buying.value.wallet.data.get_int("game_currencies.Gold", 0))
## [/codeblock]
##
## [b]The catalogue is cached; the player's side never is.[/b] Shops and items
## are game-version content that changes when someone edits the dashboard, so
## they are kept in memory for the launch and snapshotted for offline reads. A
## cached shop or item is shared with the cache, so treat it as read-only: the
## next read of the same thing answers the same object.
## Inventory, purchases and consumes always go to the server — a stale "you own
## this" is the one answer this surface must never give, the same rule the ban
## lookup follows.
##
## [b]Buying and consuming are never retried.[/b] Both move currency, and a
## re-send after an ambiguous failure can charge or spend twice. The transport
## honours that from the endpoint table. The one failure either is sent again
## after is the player's expired token, once renewed: see [method _send_money].

## First segment of every scope this provider writes. The game version leads, as
## the snapshot store requires, so a build shipping a new version can drop the
## previous one's catalogue.
const _SCOPE_LEAF := "shop"

const _KEY_SHOPS := "shops_"
const _KEY_SHOP := "shop_"
const _KEY_SHOP_BY_NAME := "shop_name_"
const _KEY_ITEMS := "items_"
const _KEY_ITEM := "item_"

## What the listing reads ask for when the caller does not say.
##
## [b]Deliberately larger than the server's own default of 10.[/b] A game that
## reads one page and stops would silently see a fraction of what exists — no
## error, just a short list.
const DEFAULT_PAGE_SIZE := 100


## Refusals that say the wallet holds less than the SDK's copy of it may show.
const _CODES_WALLET_OUT_OF_DATE := [FlockError.SHOP_INSUFFICIENT_FUNDS, FlockError.SHOP_CURRENCY_NOT_HELD]

## The fix a purchase answers when it may have gone through: see [method _outcome_unknown].
const _FIX_PURCHASE_OUTCOME_UNKNOWN := "The outcome is unknown: the purchase may have gone through, " \
	+ "and it is never sent again on its own. Before offering the item again, read the player's wallet " \
	+ "with `Flock.player.get_my_data_by_tag(\"currency\")` and inventory with " \
	+ "`Flock.shop.get_my_inventory()` (`get_player_inventory()` for a player you named): both now " \
	+ "come from the server."

## The fix a consume answers when it may have gone through: see [method _outcome_unknown].
const _FIX_CONSUME_OUTCOME_UNKNOWN := "The outcome is unknown: the entry may have been used, and it " \
	+ "is never sent again on its own. Before offering it again, read the inventory with " \
	+ "`Flock.shop.get_my_inventory()`, where a used entry's `status` is no longer `unused`, and the " \
	+ "wallet with `Flock.player.get_my_data_by_tag(\"currency\")`: both now come from the server."

var _shops_by_id: Dictionary = {}
var _shop_id_by_name: Dictionary = {}
var _items_by_id: Dictionary = {}
var _item_ids_by_shop: Dictionary = {}

## "page_limit" -> the [FlockShopPage] that read answered.
##
## The listing is memoized like every other catalogue read here, and for the
## same reason: a game asks for it on a loading screen and should not pay again.
## Keyed by page and limit together, because two different pages are two
## different answers.
var _pages: Dictionary = {}


## Where a wallet the server sends back is handed on. Buying and consuming both
## move currency and both report the balance afterwards, and that balance is a
## player-data row the player surface may already be holding an older copy of.
var _player: FlockPlayerProvider = null


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null, player: FlockPlayerProvider = null,
		analytics: FlockAnalyticsProvider = null) -> void:
	super(http, session, events, cache)
	_player = player
	_analytics = analytics


## Where a purchase reports itself, or null when analytics is not built.
##
## Optional on purpose: a purchase must work whether or not telemetry does, and
## every call through this is guarded so the shop cannot fail for an analytics
## reason. See [method purchase].
var _analytics: FlockAnalyticsProvider = null


# ── The catalogue ────────────────────────────────────────────────────────────

## A page of this game's shops.
##
## Each shop arrives with its items nested inside it, so this one call is
## normally the whole catalogue. Completes with a [FlockShopPage]; check
## [method FlockShopPage.has_more] before assuming the list is whole.
func get_all(page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if page < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one shop.")

	var key := "%s%d_%d" % [_KEY_SHOPS, page, limit]
	if _pages.has(key):
		return FlockRequest._succeeded(_pages[key])

	return _read(key, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_shops", null, {}, {"page": page, "limit": limit}, false),
		func(dict: Dictionary) -> Variant:
			var answer := FlockShopPage.from_dict(dict)
			for shop in answer.items:
				_remember(shop)
			_pages[key] = answer
			return answer)


## One shop by its dashboard id, with everything it sells.
func get_by_id(shop_id: String) -> FlockRequest:
	if shop_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop id is required.")
	if _shops_by_id.has(shop_id):
		return FlockRequest._succeeded(_shops_by_id[shop_id])

	return _read(_KEY_SHOP + shop_id, TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("get_shop", null, {"shop_id": shop_id}, {}, false),
		func(dict: Dictionary) -> Variant: return _remember(FlockShop.from_dict(dict)))


## One shop by the name the dashboard shows.
##
## [b]Resolved against [member FlockConfig.game_version_id].[/b] Shop names are unique per
## version rather than per game, so the server resolves this against the version
## header — and without one it answers [code]shop.shop_not_found[/code], which
## is the [i]same[/i] code a genuinely wrong name returns. The two are
## indistinguishable from the outside. The SDK refuses to initialize without a
## version, so that ambiguity is unreachable rather than guarded here.
func get_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop name is required.")
	if _shop_id_by_name.has(name) and _shops_by_id.has(_shop_id_by_name[name]):
		return FlockRequest._succeeded(_shops_by_id[_shop_id_by_name[name]])

	return _read(_KEY_SHOP_BY_NAME + name, TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("get_shop_by_name", null, {"name": name}, {}, false),
		func(dict: Dictionary) -> Variant: return _remember(FlockShop.from_dict(dict)))


## Everything one shop sells.
##
## A shop read through [method get_by_id] already carries its items, so this is
## for refreshing the list on its own or for a caller that holds only an id.
##
## [param patch_id], when given, lists only the items set to that game patch in the
## dashboard (an id from [code]Flock.game_config.get_patches()[/code]); an empty one
## lists them all. An id no item is set to lists nothing.
##
## Completes with an [Array] of [FlockShopItem].
func get_items_by_shop(shop_id: String, patch_id: String = "") -> FlockRequest:
	if shop_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop id is required.")
	# A shop's whole list is filed under its id, which is what reading the shop fills
	# in; a patch's list is a different answer and is filed apart from it.
	var listed := shop_id if patch_id.is_empty() else "%s|%s" % [shop_id, patch_id]
	if _item_ids_by_shop.has(listed):
		return FlockRequest._succeeded(_resolve_items(_item_ids_by_shop[listed]))

	var query := {} if patch_id.is_empty() else {"patch_id": patch_id}
	# The one enveloped route on this surface, and its payload is a list rather
	# than an object — which is why the expected type is passed in per read.
	return _read(_KEY_ITEMS + listed, TYPE_ARRAY,
		func() -> FlockRequest:
			return _send("get_shop_items", null, {"shop_id": shop_id}, query, false),
		func(rows: Array) -> Variant:
			var items := FlockShopItem.list_from_wire(rows)
			var ids: Array = []
			for item in items:
				_items_by_id[(item as FlockShopItem).id] = item
				ids.append((item as FlockShopItem).id)
			_item_ids_by_shop[listed] = ids
			return items)


## One item by its dashboard id.
func get_item(shop_item_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if _items_by_id.has(shop_item_id):
		return FlockRequest._succeeded(_items_by_id[shop_item_id])

	return _read(_KEY_ITEM + shop_item_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_shop_item", null, {"shop_item_id": shop_item_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var item := FlockShopItem.from_dict(dict)
			_items_by_id[item.id] = item
			return item)


# ── Buying ───────────────────────────────────────────────────────────────────

## Buys a shop item for the signed-in player. [method purchase_for_player] names
## the buyer, which the server allows only while nobody else is signed in.
##
## Completes with a [FlockPurchaseResult] carrying the row the purchase created,
## anything it granted outright, and the wallet afterwards. Which of those are
## present depends on what was bought — see
## [method FlockPurchaseResult.has_inventory_row] and
## [method FlockPurchaseResult.has_wallet].
##
## [b]The item is read first, and a failed read ends the purchase.[/b] It is the
## same read as [method get_item], so an item already read answers without asking
## the server. When the read fails, nothing is sent, nothing is recorded in
## analytics, and the read's failure is the answer: an id no item has completes
## with [code]shop_item.shop_item_not_found[/code], and a server that cannot be
## reached, with no copy of the item kept, completes with that network failure.
## A purchase cancelled while its item is read is never sent, and neither is one
## for the signed-in player when that player signs out or changes during the read:
## it completes with [code]flock.cancelled[/code].
##
## [b]Its analytics records go to the buyer[/b], and to the buyer's analytics
## session when one is live as the purchase starts — whoever is signed in when it
## answers. A purchase whose outcome is unknown records no failure.
##
## [b]Never retried and never queued offline.[/b] A purchase is not idempotent:
## a re-send after a failure the SDK could not classify may charge the player
## twice, so an ambiguous failure is surfaced rather than repeated. This is the
## money rule, and it is enforced by the endpoint table rather than here. A
## failure that may still have gone through (no answer, a server failure, an
## answer that could not be read) says so in its fix, and drops the player's
## cached rows so the wallet a game reads next comes from the server. The one
## refusal it is sent again after is [code]player.expired_token[/code], once the
## sign-in is renewed: the server checks the token before it does anything. A
## purchase the game cancels while its sign-in is renewed is not sent again.
##
## [b]Not cached itself, and it invalidates nothing here but for two refusals.[/b]
## The catalogue is unchanged by a purchase, and nothing on the player's side of
## this provider is cached. A refusal with [code]shop.item_not_for_sale[/code] means
## the item or its shop was set to Inactive in the dashboard after the catalogue was
## read, and one with [code]shop.real_currency_needs_checkout[/code] that the cached
## [member FlockShopItem.is_real_money] may be out of date, so both call
## [method clear_cache]: the next read lists what is sold now, and for what.
## It does update one thing elsewhere: the wallet it reports is handed to the
## player surface, which does cache it — so a balance read after a purchase is
## the balance after the purchase.
func purchase(shop_item_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Buying for the signed-in player")
	return _purchase(shop_item_id, _session.player_id(), true)


## Buys a shop item for [param player_id]. Everything else is as [method purchase]
## describes, and its analytics records go to that player even when nobody is
## signed in.
##
## [b]The server buys for whoever is signed in when the purchase is sent.[/b] Naming
## anyone else then is refused with [code]shop.player_mismatch[/code] (403) and buys
## nothing. With nobody signed in it buys for [param player_id], but only for a game
## the server still lets buy without a sign-in: from 2027-01-31 it refuses that for
## every game, and already does for a game set to require one, with
## [code]player.missing_token[/code] (401).
##
## Completes with a [FlockPurchaseResult].
func purchase_for_player(shop_item_id: String, player_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if player_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A player id is required. To buy for the signed-in player, call purchase().")
	return _purchase(shop_item_id, player_id, false)


## The purchase both calls make. [param for_signed_in_player] cancels it when that
## player signs out or changes while the item is read.
func _purchase(shop_item_id: String, buyer: String, for_signed_in_player: bool) -> FlockRequest:
	var sign_in := _session._sign_in_number()
	# Taken now, so the records go to the buyer's session, not to whoever's is live
	# when the purchase answers.
	var buyer_session := _analytics._session_of(buyer) if _analytics != null else ""

	# The item is read first for its price and currency, which are what the
	# transaction records carry. A read that fails ends the purchase there: nothing
	# is sent or recorded, and the read's own failure is the answer.
	var out := FlockRequest.new()
	_when_done(get_item(shop_item_id), func(found: FlockResult) -> void:
		# Cancelled while the item was read: the game was told nothing was bought.
		if out.is_done():
			return
		# Bought for the signed-in player, never for one who signed out or changed meanwhile.
		if for_signed_in_player and _session._sign_in_number() != sign_in:
			out._complete(FlockResult.fail(FlockError.CANCELLED,
				"The player signed out or changed while the item was read, so nothing was bought."))
			return
		if not found.ok:
			out._complete(found)
			return
		var item: FlockShopItem = found.value
		_report_purchase(item, shop_item_id, FlockAnalyticsProvider.STATUS_STARTED, buyer, buyer_session)

		# Both members are required by the API; the server identifies the buyer
		# from the body rather than from a bearer, so an omitted player id is a 422.
		_when_done(_uncached(TYPE_DICTIONARY,
			func() -> FlockRequest:
				return _send_money("perform_transaction",
					{"shop_item_id": shop_item_id, "player_id": buyer}, {}, out),
			func(dict: Dictionary) -> Variant:
				var bought := FlockPurchaseResult.from_dict(dict)
				if bought.has_wallet():
					_apply_wallet(bought.wallet)
				return bought),
			func(result: FlockResult) -> void:
				# Switched off, or its currency made real money, in the dashboard: the cached shops
				# still say otherwise, so forget them.
				if result.error_code() in [FlockError.SHOP_ITEM_NOT_FOR_SALE,
						FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT]:
					clear_cache()
				# Spent elsewhere (another device, the dashboard): the balance a game reads
				# before offering the item must come from the server next time.
				elif result.error_code() in _CODES_WALLET_OUT_OF_DATE and _player != null:
					_player.clear_player_data_cache()
				elif not result.ok and _outcome_unknown(result.error):
					_mark_outcome_unknown(result.error, _FIX_PURCHASE_OUTCOME_UNKNOWN)
				# A purchase that may have gone through is not recorded as failed, and
				# neither is one the game cancelled: it was never sent, its outcome is as
				# unknown as a timeout's, or its send again after a renewal was stopped.
				if result.ok or not (_outcome_unknown(result.error) or out.was_cancelled()
						or result.error_code() == FlockError.CANCELLED):
					_report_purchase(item, shop_item_id,
						FlockAnalyticsProvider.STATUS_PURCHASED if result.ok
						else FlockAnalyticsProvider.STATUS_FAILED, buyer, buyer_session)
				out._complete(result)))
	return out


## Consumes something the player owns, granting whatever it carries.
##
## Completes with a [FlockConsumeResult]. The row comes back updated rather than
## removed — consuming marks it used and stamps the time.
##
## [b]Never retried.[/b] Consuming grants currency, so it carries the same
## double-spend risk as a purchase, and the same exceptions: a failure that may
## still have gone through says so in its fix, and an expired token is renewed and
## the consume sent once more. A second consume of the same row answers
## [code]player_inventory.already_used[/code] rather than repeating the grant.
##
## [b]The route takes no request body.[/b] The row is named in the path and
## there is nothing else to send.
func consume(inventory_id: String) -> FlockRequest:
	if inventory_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "An inventory id is required.")

	var out := FlockRequest.new()
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send_money("consume_inventory_entry", null, {"inventory_id": inventory_id}, out),
		func(dict: Dictionary) -> Variant:
			var eaten := FlockConsumeResult.from_dict(dict)
			if eaten.has_wallet():
				_apply_wallet(eaten.wallet)
			return eaten),
		func(result: FlockResult) -> void:
			if not result.ok and _outcome_unknown(result.error):
				_mark_outcome_unknown(result.error, _FIX_CONSUME_OUTCOME_UNKNOWN)
			out._complete(result))
	return out


## Records one stage of a purchase, and can never make the purchase fail.
##
## [b]The wrapping is the point, not the calls.[/b] Every one of these is
## fire-and-forget, guarded on the provider existing, and its result is never
## read — so telemetry being unavailable, refused or slow cannot change what a
## buyer sees. Each one is guarded on its own for exactly this reason, which is
## kept on purpose.
##
## [b]The null check is a NOISE gate, not a correctness one, and a break proves
## it by coming back green.[/b] Removing it changes no result — calling a method
## on null in this engine logs an error and answers null, and `not null` is true,
## so the early return happens anyway and the purchase still succeeds. What it
## actually costs is measured: 28 engine errors across one suite run versus 0.
## A game that ships without analytics would print a red line per purchase.
## Asserted as a predicate rather than through behaviour, for that reason.
func _report_purchase(item: FlockShopItem, shop_item_id: String, status: String,
		buyer: String, buyer_session: String) -> void:
	if _analytics == null or not _analytics.is_collecting():
		return
	_analytics._record_transaction_for(buyer, buyer_session, item.price, item.currency, {
		"shop_item_id": shop_item_id,
		"quantity": 1,
		"transaction_type": FlockAnalyticsProvider.TRANSACTION_PURCHASE,
		"status": status,
	})


# ── Inventory ────────────────────────────────────────────────────────────────

## A page of what a player owns. [method get_my_inventory] is the signed-in player's.
##
## Completes with a [FlockPlayerInventoryPage].
##
## [b]Never cached, in memory or on disk.[/b] Inventory changes on every purchase
## and every consume, and serving a stale copy would tell a game the player owns
## something they have already spent. Same rule as the ban lookup.
##
## The rows here carry no rewards — that member is only sent by the purchase and
## consume routes. See [FlockPlayerInventory].
func get_player_inventory(player_id: String, page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if player_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A player id is required. For the signed-in player's inventory, call get_my_inventory().")
	if page < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one row.")

	var owner := player_id

	return _uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_inventory_by_player", null,
				{"player_id": owner}, {"page": page, "limit": limit}, false),
		func(dict: Dictionary) -> Variant: return FlockPlayerInventoryPage.from_dict(dict))


## A page of what the signed-in player owns.
##
## Completes with a [FlockPlayerInventoryPage].
func get_my_inventory(page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own inventory")
	return get_player_inventory(_session.player_id(), page, limit)


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets the catalogue this provider has cached, in memory and on disk.
##
## There is no player-side counterpart because nothing player-side is ever
## cached — sign-out needs no call here.
func clear_cache() -> void:
	_clear_cached_content(_scope())


func _forget_in_memory() -> void:
	_shops_by_id.clear()
	_shop_id_by_name.clear()
	_items_by_id.clear()
	_item_ids_by_shop.clear()
	_pages.clear()


# ── Internals ────────────────────────────────────────────────────────────────

func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## Files a shop and its items in memory, and answers it.
##
## A shop arrives with its items nested, so reading one shop warms the item maps
## too — which is what makes a later [method get_item] free.
func _remember(shop: FlockShop) -> FlockShop:
	_shops_by_id[shop.id] = shop
	_shop_id_by_name[shop.name] = shop.id
	var ids: Array = []
	for item in shop.shop_items:
		_items_by_id[(item as FlockShopItem).id] = item
		ids.append((item as FlockShopItem).id)
	_item_ids_by_shop[shop.id] = ids
	return shop


func _resolve_items(ids: Array) -> Array:
	var items: Array = []
	for id in ids:
		if _items_by_id.has(id):
			items.append(_items_by_id[id])
	return items


func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _cached_read(_scope(), key, expected, fetch, build)


## Hands a wallet the server just sent to the player surface.
##
## [b]Buying is the one thing that changes a row this provider does not own.[/b]
## The wallet is a player-data row, the player surface caches those, and nothing
## else tells it that a purchase moved the balance — so without this a game that
## reads the balance after buying something is told what it was beforehand. The
## server's own copy is used rather than a locally adjusted one: it is
## authoritative, and it arrived in the response anyway.
##
## Only called when the wallet is actually present. A purchase that moved no
## currency reports none, and treating that absence as an empty wallet would
## replace a real balance with a blank one.
func _apply_wallet(wallet: FlockPlayerData) -> void:
	if _player == null:
		return
	_player._apply_server_player_data(wallet)


## Gives [param error] the fix for a call that may have gone through, and drops the
## player's cached rows, so the wallet the fix tells the game to read is the server's.
func _mark_outcome_unknown(error: FlockError, fix: String) -> void:
	error.fix = fix
	if _player != null:
		_player.clear_player_data_cache()


## A read that never touches either cache layer, and never coalesces.
##
## Used for everything player-side. Coalescing is deliberately absent: two
## purchases issued on the same frame are two purchases, and sharing one handle
## between them would silently drop a charge the caller asked for.
func _uncached(expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _finish_read(fetch.call(), expected, build)
