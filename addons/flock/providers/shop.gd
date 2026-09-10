class_name FlockShopProvider
extends FlockProviderBase

## Shops, what they sell, buying it and what the player owns — reached as
## [code]Flock.shop[/code].
##
## [codeblock]
## var shop := await Flock.shop.get_by_name("TestShop").completed
## if shop.ok:
##     var buying := await Flock.shop.purchase(shop.value.shop_items[0].id).completed
##     if buying.ok and buying.value.has_wallet():
##         print("balance now ", buying.value.wallet.data.get_int("game_currencies.Gold", 0))
## [/codeblock]
##
## [b]The catalogue is cached; the player's side never is.[/b] Shops and items
## are game-version content that changes when someone edits the dashboard, so
## they are kept in memory for the launch and snapshotted for offline reads.
## Inventory, purchases and consumes always go to the server — a stale "you own
## this" is the one answer this surface must never give, the same rule the ban
## lookup follows.
##
## [b]Buying and consuming are never retried.[/b] Both move currency, and a
## re-send after an ambiguous failure can charge or spend twice. The transport
## honours that from the endpoint table; nothing here has to remember it.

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
## error, just a short list. The reference implementations pick the same number
## for the same reason.
const DEFAULT_PAGE_SIZE := 100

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

## Read key -> the handle already fetching it, so concurrent callers share one
## exchange rather than racing to the same answer.
var _in_flight: Dictionary = {}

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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one shop.")

	var key := "%s%d_%d" % [_KEY_SHOPS, page, limit]
	if _pages.has(key):
		return FlockRequest.succeeded(_pages[key])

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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A shop id is required.")
	if _shops_by_id.has(shop_id):
		return FlockRequest.succeeded(_shops_by_id[shop_id])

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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A shop name is required.")
	if _shop_id_by_name.has(name) and _shops_by_id.has(_shop_id_by_name[name]):
		return FlockRequest.succeeded(_shops_by_id[_shop_id_by_name[name]])

	return _read(_KEY_SHOP_BY_NAME + name, TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("get_shop_by_name", null, {"name": name}, {}, false),
		func(dict: Dictionary) -> Variant: return _remember(FlockShop.from_dict(dict)))


## Everything one shop sells.
##
## A shop read through [method get_by_id] already carries its items, so this is
## for refreshing the list on its own or for a caller that holds only an id.
##
## Completes with an [Array] of [FlockShopItem].
func get_items_by_shop(shop_id: String) -> FlockRequest:
	if shop_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A shop id is required.")
	if _item_ids_by_shop.has(shop_id):
		return FlockRequest.succeeded(_resolve_items(_item_ids_by_shop[shop_id]))

	# The one enveloped route on this surface, and its payload is a list rather
	# than an object — which is why the expected type is passed in per read.
	return _read(_KEY_ITEMS + shop_id, TYPE_ARRAY,
		func() -> FlockRequest:
			return _send("get_shop_items", null, {"shop_id": shop_id}, {}, false),
		func(rows: Array) -> Variant:
			var items := FlockShopItem.list_from_wire(rows)
			var ids: Array = []
			for item in items:
				_items_by_id[(item as FlockShopItem).id] = item
				ids.append((item as FlockShopItem).id)
			_item_ids_by_shop[shop_id] = ids
			return items)


## One item by its dashboard id.
func get_item(shop_item_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if _items_by_id.has(shop_item_id):
		return FlockRequest.succeeded(_items_by_id[shop_item_id])

	return _read(_KEY_ITEM + shop_item_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_shop_item", null, {"shop_item_id": shop_item_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var item := FlockShopItem.from_dict(dict)
			_items_by_id[item.id] = item
			return item)


# ── Buying ───────────────────────────────────────────────────────────────────

## Buys a shop item.
##
## [param player_id] defaults to the signed-in player.
##
## Completes with a [FlockPurchaseResult] carrying the row the purchase created,
## anything it granted outright, and the wallet afterwards. Which of those are
## present depends on what was bought — see
## [method FlockPurchaseResult.has_inventory_row] and
## [method FlockPurchaseResult.has_wallet].
##
## [b]Never retried and never queued offline.[/b] A purchase is not idempotent:
## a re-send after a failure the SDK could not classify may charge the player
## twice, so an ambiguous failure is surfaced rather than repeated. This is the
## money rule, and it is enforced by the endpoint table rather than here.
##
## [b]Not cached itself, and it invalidates nothing here.[/b] The catalogue is
## unchanged by a purchase, and nothing on the player's side of this provider is
## cached. It does update one thing elsewhere: the wallet it reports is handed to
## the player surface, which does cache it — so a balance read after a purchase
## is the balance after the purchase.
func purchase(shop_item_id: String, player_id: String = "") -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")

	var buyer := player_id
	if buyer.is_empty():
		if not _session.is_signed_in():
			return _require_sign_in("Buying without naming a player")
		buyer = _session.player_id()

	# The item is read first for its price and currency, which are what the
	# transaction records carry — the same reason the canonical SDK fetches it.
	# P5 dropped this call while there was no analytics provider to spend it on,
	# and noted it would come back with one.
	var out := FlockRequest.new()
	_when(get_item(shop_item_id), func(found: FlockResult) -> void:
		var item: FlockShopItem = found.value if found.ok else null
		_report_purchase(item, shop_item_id, FlockAnalyticsProvider.STATUS_STARTED)

		# Both members are required by the API; the server identifies the buyer
		# from the body rather than from a bearer, so an omitted player id is a 422.
		_when(_uncached(TYPE_DICTIONARY,
			func() -> FlockRequest:
				return _send("perform_transaction",
					{"shop_item_id": shop_item_id, "player_id": buyer}, {}, {}, false),
			func(dict: Dictionary) -> Variant:
				var bought := FlockPurchaseResult.from_dict(dict)
				if bought.has_wallet():
					_apply_wallet(bought.wallet)
				return bought),
			func(result: FlockResult) -> void:
				_report_purchase(item, shop_item_id,
					FlockAnalyticsProvider.STATUS_PURCHASED if result.ok
					else FlockAnalyticsProvider.STATUS_FAILED)
				out.complete(result)))
	return out


## Consumes something the player owns, granting whatever it carries.
##
## Completes with a [FlockConsumeResult]. The row comes back updated rather than
## removed — consuming marks it used and stamps the time.
##
## [b]Never retried.[/b] Consuming grants currency, so it carries the same
## double-spend risk as a purchase. A second consume of the same row answers
## [code]player_inventory.already_used[/code] rather than repeating the grant.
##
## [b]The route takes no request body.[/b] The row is named in the path and
## there is nothing else to send.
func consume(inventory_id: String) -> FlockRequest:
	if inventory_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "An inventory id is required.")

	return _uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("consume_inventory_entry", null, {"inventory_id": inventory_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var eaten := FlockConsumeResult.from_dict(dict)
			if eaten.has_wallet():
				_apply_wallet(eaten.wallet)
			return eaten)


## Records one stage of a purchase, and can never make the purchase fail.
##
## [b]The wrapping is the point, not the calls.[/b] Every one of these is
## fire-and-forget, guarded on the provider existing, and its result is never
## read — so telemetry being unavailable, refused or slow cannot change what a
## buyer sees. The canonical SDK wraps each of its three in its own try/catch for
## exactly this reason, and that shape is what P5 said to copy.
##
## A purchase whose item could not be read still reports: losing the price is
## better than losing the record that a purchase happened.
## [b]The null check is a NOISE gate, not a correctness one, and a break proves
## it by coming back green.[/b] Removing it changes no result — calling a method
## on null in this engine logs an error and answers null, and `not null` is true,
## so the early return happens anyway and the purchase still succeeds. What it
## actually costs is measured: 28 engine errors across one suite run versus 0.
## A game that ships without analytics would print a red line per purchase.
## Asserted as a predicate rather than through behaviour, for that reason.
func _report_purchase(item: FlockShopItem, shop_item_id: String, status: String) -> void:
	if _analytics == null or not _analytics.is_collecting():
		return
	var price := item.price if item != null else 0.0
	var currency := item.currency if item != null else ""
	_analytics.record_transaction(
		price, currency, shop_item_id, 1,
		FlockAnalyticsProvider.TRANSACTION_PURCHASE, status)


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure completes before anything can
## connect, and connecting to a signal that has already fired would wait forever.
func _when(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)


# ── Inventory ────────────────────────────────────────────────────────────────

## A page of what a player owns.
##
## [param player_id] defaults to the signed-in player.
##
## [b]Never cached, in memory or on disk.[/b] Inventory changes on every purchase
## and every consume, and serving a stale copy would tell a game the player owns
## something they have already spent. Same rule as the ban lookup.
##
## The rows here carry no rewards — that member is only sent by the purchase and
## consume routes. See [FlockPlayerInventory].
func get_player_inventory(player_id: String = "", page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if page < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one row.")

	var owner := player_id
	if owner.is_empty():
		if not _session.is_signed_in():
			return _require_sign_in("Reading an inventory without naming a player")
		owner = _session.player_id()

	return _uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_inventory_by_player", null,
				{"player_id": owner}, {"page": page, "limit": limit}, false),
		func(dict: Dictionary) -> Variant: return FlockPlayerInventoryPage.from_dict(dict))


## A page of what the signed-in player owns.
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
	_shops_by_id.clear()
	_shop_id_by_name.clear()
	_items_by_id.clear()
	_item_ids_by_shop.clear()
	_pages.clear()
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())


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


## One cached read: cache policy, payload check, then [param build] turns the
## payload into models and records it in memory.
func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()
	return _share(key, _finish(reading, expected, build))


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


## A read that never touches either cache layer, and never coalesces.
##
## Used for everything player-side. Coalescing is deliberately absent: two
## purchases issued on the same frame are two purchases, and sharing one handle
## between them would silently drop a charge the caller asked for.
func _uncached(expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _finish(fetch.call(), expected, build)


## Registers [param request] as the one in flight for [param key], releasing it
## when it settles. A handle already done is never registered — there is nothing
## left to join, and it would hand out a stale answer while it sat there.
func _share(key: String, request: FlockRequest) -> FlockRequest:
	if request.is_done():
		return request
	_in_flight[key] = request
	request.completed.connect(
		func(_result: FlockResult) -> void: _in_flight.erase(key), CONNECT_ONE_SHOT)
	return request


func _finish(reading: FlockRequest, expected: int, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != expected:
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected %s."
					% ["list" if expected == TYPE_ARRAY else "object"]))
			return
		out.complete(FlockResult.success(build.call(result.value))))
	return out


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure or an in-memory hit completes
## before anything can connect, and connecting to a signal that has already
## fired would wait forever.
func _when_done(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)
