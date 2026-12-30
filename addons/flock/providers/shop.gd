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
##         print("balance now ", buying.value.balances.balance_of("Gold"))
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
## [b]One call never spends twice.[/b] A purchase carries a key of its own, so one
## that got no answer is sent again and the server answers with the purchase it
## already made: see [method _send_purchase]. A consume has no such key and is never
## sent again, except once the player's expired token is renewed: see [method _send_money].

## First segment of every scope this provider writes. The game version leads, as
## the snapshot store requires, so a build shipping a new version can drop the
## previous one's catalogue.
const _SCOPE_LEAF := "shop"

const _KEY_SHOPS := "shops_"
const _KEY_SHOP := "shop_"
const _KEY_SHOP_BY_NAME := "shop_name_"
const _KEY_ITEMS := "items_"
const _KEY_ITEM := "item_"
const _KEY_ACCOUNT_TOKEN := "account_token_"

## What the listing reads ask for when the caller does not say.
##
## [b]Deliberately larger than the server's own default of 10.[/b] A game that
## reads one page and stops would silently see a fraction of what exists — no
## error, just a short list.
const DEFAULT_PAGE_SIZE := 100


## Refusals that also say no earlier send bought anything: the server makes them after it
## looked for the purchase and found none, or they are true of the store's purchase itself.
const _CODES_NOTHING_WAS_BOUGHT := [FlockError.SHOP_INSUFFICIENT_FUNDS, FlockError.SHOP_CURRENCY_NOT_HELD,
	FlockError.SHOP_ITEM_NOT_FOR_SALE, FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT,
	FlockError.SHOP_PACK_GRANTS_NOTHING, FlockError.SHOP_MALFORMED_REWARD, FlockError.SHOP_REWARD_CURRENCY_NOT_HELD,
	# A store purchase not paid yet, or another player's, was never delivered to this one.
	FlockError.PAYMENT_PROVIDER_RECEIPT_PENDING, FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER]

## Refusals that say the wallet holds less than the SDK's copy of it may show.
const _CODES_WALLET_OUT_OF_DATE := [FlockError.SHOP_INSUFFICIENT_FUNDS, FlockError.SHOP_CURRENCY_NOT_HELD]

## The fix a purchase answers when it may have gone through: see [method _outcome_unknown].
const _FIX_PURCHASE_OUTCOME_UNKNOWN := "The outcome is unknown: the purchase may have gone through, " \
	+ "and calling `Flock.shop.purchase()` again is a new purchase. Before offering the item again, read " \
	+ "the player's wallet with `Flock.player.get_wallet()` and inventory with " \
	+ "`Flock.shop.get_my_inventory()` (for a player you named: `Flock.player.get_player_data()` and " \
	+ "`Flock.shop.get_player_inventory()`): both now come from the server."

## The fix a store purchase's redemption answers when it may have gone through.
const _FIX_REDEEM_OUTCOME_UNKNOWN := "The outcome is unknown: the item may have been delivered. " \
	+ "Leave the store's purchase unfinished and redeem it again while the player who paid is signed in: " \
	+ "it cannot be paid for twice."

## The fix a consume answers when it may have gone through: see [method _outcome_unknown].
const _FIX_CONSUME_OUTCOME_UNKNOWN := "The outcome is unknown: the entry may have been used, and it " \
	+ "is never sent again on its own. Before offering it again, read the inventory with " \
	+ "`Flock.shop.get_my_inventory()`, where a used entry's `status` is no longer `unused`, and the " \
	+ "wallet with `Flock.player.get_wallet()`: both now come from the server."

## Refusals that say the cached shops are out of date: an item switched off, or its
## currency made real money or a game currency, in the dashboard.
const _CODES_CATALOG_OUT_OF_DATE := [FlockError.SHOP_ITEM_NOT_FOR_SALE,
	FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT, FlockError.SHOP_NOT_A_REAL_CURRENCY_ITEM]

## Buys a real-money item, set while [FlockStoreProvider] is started: called with the
## [FlockShopItem] and the [FlockRequest] to complete.
var _buy_with_real_money: Callable = Callable()

## The signed-in player's store account token, and the sign-in it was read for.
var _account_token: String = ""
var _account_token_sign_in: int = -1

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

## Reads [param item]'s shop from the server, never from the cache, and completes with the item as it is
## sold now: a store is about to take real money for it. Fails, and drops the cached shops, when the
## shop is switched off or no longer lists it, or sells it for a game currency.
func _read_item_for_sale(item: FlockShopItem) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(_send("get_shop", null, {"shop_id": item.shop_id}, {}, false), func(read: FlockResult) -> void:
		if not read.ok and read.error_code() != FlockError.SHOP_SHOP_NOT_FOUND:
			out._complete(read)
			return
		if read.ok and not read.value is Dictionary:
			out._complete(FlockResult.fail(FlockError.INVALID_RESPONSE, "The server's answer held no shop."))
			return
		var listed: Array = _remember(FlockShop.from_dict(read.value)).shop_items if read.ok else []
		var now: Array = listed.filter(func(other: FlockShopItem) -> bool: return other.id == item.id)
		if not now.is_empty() and now[0].is_real_money:
			out._complete(FlockResult.success(now[0]))
			return
		clear_cache()
		out._complete(FlockResult.fail(FlockError.SHOP_ITEM_NOT_FOR_SALE,
			"The shop no longer sells `%s`, so nothing was bought." % [item.name]) if now.is_empty()
			else FlockResult.fail(FlockError.SHOP_NOT_A_REAL_CURRENCY_ITEM,
			"`%s` is now sold for a game currency, so no payment was started." % [item.name])))
	return out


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
## [b]Sent again when no answer came, and charged once.[/b] Every purchase paid from the wallet
## carries a key of its own; the server answers a second send under it with the purchase the first
## one made. So a lost answer or a server failure is tried again, up to
## [member FlockConfig.max_attempts] sends with a growing wait. It stops when the game
## cancels it or the player signs out or changes, except that a send already waiting for
## a free connection still goes out, for the player who asked. Calling this again is a new
## purchase, with a new key. Never queued offline.
##
## A failure that may still have gone through has [member FlockError.outcome_unknown]
## set and says so in its fix, and drops the player's cached rows so the wallet a
## game reads next comes from the server.
##
## [b]A real-money item ([member FlockShopItem.is_real_money])[/b] is bought once
## [method FlockStoreProvider.start] was called. The server records the sale itself, so nothing is
## recorded in analytics here. Before the store is started the server refuses it with
## [code]shop.real_currency_needs_checkout[/code].
##
## [i]On Android[/i] the player pays in Google Play, one purchase at a time. This completes once Flock
## delivered the item, or with [constant FlockError.CANCELLED] when the player closed the payment
## screen, [constant FlockError.PAYMENT_PENDING], [constant FlockError.ITEM_ALREADY_OWNED] or
## [constant FlockError.PRODUCT_NOT_IN_STORE].
##
## [i]Elsewhere[/i] the player pays on the gateway's web page, and
## this completes when they did, or with [constant FlockError.PAYMENT_DECLINED] or
## [constant FlockError.CHECKOUT_EXPIRED]. For a page the player left that takes an hour at least
## and up to seven days, until the gateway says how it ended: let the player cancel it, and
## [signal FlockEvents.purchase_completed] still reports one paid afterwards. Its checkout is sent
## once, and one item is bought once at a time.
##
## [b]Not cached itself, and it invalidates nothing here but for a few refusals.[/b]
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
		if for_signed_in_player and item.is_real_money and _buy_with_real_money.is_valid():
			_buy_with_real_money.call(item, out)
			return
		_report_purchase(item, shop_item_id, FlockAnalyticsProvider.STATUS_STARTED, buyer, buyer_session)

		# Both members are required by the API; the server identifies the buyer
		# from the body rather than from a bearer, so an omitted player id is a 422.
		_when_done(_uncached(TYPE_DICTIONARY,
			func() -> FlockRequest:
				return _send_purchase("perform_transaction", {"shop_item_id": shop_item_id, "player_id": buyer,
					"idempotency_key": FlockTemporaryFiles.random_hex(16)}, out),
			_read_purchase),
			func(result: FlockResult) -> void:
				var unknown := _outcome_unknown(result.error)
				if result.error_code() in _CODES_CATALOG_OUT_OF_DATE:
					clear_cache()
				# Spent elsewhere (another device, the dashboard): the balance a game reads
				# before offering the item must come from the server next time.
				elif result.error_code() in _CODES_WALLET_OUT_OF_DATE and _player != null:
					_player.clear_player_data_cache()
				elif unknown:
					_mark_outcome_unknown(result.error, _FIX_PURCHASE_OUTCOME_UNKNOWN)
				# A purchase that may have gone through is not recorded as failed, and
				# neither is one the game cancelled: it was never sent, its outcome is as
				# unknown as a timeout's, or its send again after a renewal was stopped.
				if result.ok or not (unknown or out.was_cancelled()
						or result.error_code() == FlockError.CANCELLED):
					_report_purchase(item, shop_item_id,
						FlockAnalyticsProvider.STATUS_PURCHASED if result.ok
						else FlockAnalyticsProvider.STATUS_FAILED, buyer, buyer_session)
				out._complete(result)))
	return out


## Reads the purchase the server answered, and hands its wallet to the player surface.
func _read_purchase(dict: Dictionary) -> Variant:
	var bought := FlockPurchaseResult.from_dict(dict)
	if bought.purchase_id.is_empty():
		return FlockResult.fail(FlockError.INVALID_RESPONSE,
			"The server's answer named no purchase, so whether it went through is unknown.")
	if bought.has_wallet():
		_apply_wallet(bought.wallet)
	return bought


## Sends a purchase, and again with the same body while no answer said what became
## of it: the server answers a repeat of a key, or of a store's purchase, with the
## purchase it made.
##
## Once one send went unanswered, only success or one of [constant _CODES_NOTHING_WAS_BOUGHT]
## settles the purchase. Any other failure comes back with its outcome unknown,
## whatever it says itself: an expired sign-in refuses this send, not the earlier one.
##
## The transport never re-sends these routes by itself (the endpoint table): a purchase
## sent without a key could charge twice, and its retries would lose what an earlier
## send left unknown.
func _send_purchase(endpoint_key: String, body: Dictionary, caller: FlockRequest) -> FlockRequest:
	if not is_instance_valid(_http):
		return FlockRequest._completed_with(FlockHttpClient._left_the_tree_failure())
	var out := FlockRequest.new()
	_send_purchase_attempt(out, endpoint_key, body, caller, _session._sign_in_number(), _http._configuration, 1, false)
	return out


func _send_purchase_attempt(out: FlockRequest, endpoint_key: String, body: Dictionary, caller: FlockRequest,
		sign_in: int, configuration: int, attempt: int, earlier_unanswered: bool) -> void:
	_when_done(_send_money(endpoint_key, body, {}, caller), func(result: FlockResult) -> void:
		if result.ok:
			out._complete(result)
			return
		# A payment provider's code is the server's own word that this send delivered nothing, a 503 too.
		var unanswered := earlier_unanswered or (_outcome_unknown(result.error)
			and not result.error.code.begins_with("payment_provider."))
		result.error.outcome_unknown = unanswered and not result.error.code in _CODES_NOTHING_WAS_BOUGHT
		var tree := _tree()
		if tree == null or not result.error.is_transient() or attempt >= _http.max_attempts:
			out._complete(result)
			return
		# Real time: a game paused with Engine.time_scale = 0 still gets its answer.
		tree.create_timer(_http.compute_retry_delay(attempt), true, false, true).timeout.connect(func() -> void:
			# Never for another player, on other settings, for a game told it was cancelled, or once Flock is freed.
			if not is_instance_valid(_http) or caller.was_cancelled() or _session._sign_in_number() != sign_in \
					or _http._configuration != configuration:
				out._complete(result)
				return
			_send_purchase_attempt(out, endpoint_key, body, caller, sign_in, configuration, attempt + 1, unanswered),
			CONNECT_ONE_SHOT))


## The value to attach to a store purchase [i]before the player pays[/i], so the store keeps
## whose it is: Google Play's obfuscated account id, or the App Store's app account token
## (it is a UUID). Redeeming the purchase as anyone else is then refused with
## [constant FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER].
##
## Completes with a [String], the same for a player every time, so the server is asked once
## per sign-in. Kept in memory only. Needs a signed-in player.
func get_store_account_token() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading the store account token")
	var sign_in := _session._sign_in_number()
	if _account_token_sign_in == sign_in:
		return FlockRequest._succeeded(_account_token)
	var key := _KEY_ACCOUNT_TOKEN + str(sign_in)
	var joined := _joining(key)
	if joined != null:
		return joined
	var out := FlockRequest.new()
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("get_account_token"),
		func(dict: Dictionary) -> Variant:
			var token: Variant = dict.get("account_token")
			if not token is String or token.is_empty():
				return FlockResult.fail(FlockError.INVALID_RESPONSE, "The server's answer had no account token.")
			return token),
		func(read: FlockResult) -> void:
			# Never one player's token to a game that now has another signed in.
			if _stopped_for_cancel_or_player_change(out, sign_in):
				return
			if read.ok:
				_account_token = read.value
				_account_token_sign_in = sign_in
			out._complete(read))
	return _share(key, out)


## Delivers a shop item the signed-in player bought in Google Play: Flock asks Google
## whether [param purchase_token] is a paid purchase of [param product_id], then grants
## the item. Both are the store's, exactly as it gave them; [param shop_item_id] is the
## shop item's ([member FlockShopItem.id]).
##
## Completes with a [FlockPurchaseResult], as [method purchase] does.
##
## [b]One-time products only, one at a time.[/b] Sell no subscriptions this way and leave
## multi-quantity purchases off in the store: a renewal or a second unit is not delivered.
##
## [b]Finish the store's purchase only once this succeeds.[/b] After any failure leave it
## unfinished, whatever [method FlockError.is_permanently_refused] says: the player has
## paid the store, and [method FlockError.hint] says what to do. Flock acknowledges the
## purchase to Google; consuming it, so the player can buy the product again, is the game's.
##
## [b]Safe to call again:[/b] one store purchase is delivered once, and a repeat answers
## what the first delivered. So it is also sent again by itself when no answer came or the
## server failed, up to [member FlockConfig.max_attempts] sends, until the game cancels it
## or the player signs out or changes. Never queued offline.
##
## A failure that may still have delivered has [member FlockError.outcome_unknown] set: redeem
## it again while the player who paid is signed in. The server records the sale itself, so do not
## record it with [code]Flock.analytics.record_transaction()[/code].
func redeem_google_play_purchase(shop_item_id: String, product_id: String, purchase_token: String) -> FlockRequest:
	return _redeem(shop_item_id, FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY,
		{"product_id": product_id, "purchase_token": purchase_token})


## Delivers a shop item the signed-in player bought in the App Store, by the store's
## [param transaction_id], exactly as it gave it. Everything else is as
## [method redeem_google_play_purchase] describes, but finishing the transaction is all
## the game's: do it once this succeeds.
##
## Completes with a [FlockPurchaseResult].
func redeem_app_store_purchase(shop_item_id: String, transaction_id: String) -> FlockRequest:
	return _redeem(shop_item_id, FlockShopItem.PAYMENT_PROVIDER_APPLE_APP_STORE, {"transaction_id": transaction_id})


## The redemption both calls make. [param receipt] holds the store's ids by wire name.
func _redeem(shop_item_id: String, store: String, receipt: Dictionary) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	for id: String in receipt:
		# Refused, never trimmed: the store would not know a changed id.
		if receipt[id].is_empty() or receipt[id] != receipt[id].strip_edges():
			return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
				"The %s is empty or has spaces around it. Pass it exactly as the store gave it." % [id.replace("_", " ")])
	if not _session.is_signed_in():
		return _require_sign_in("Redeeming a store purchase")

	var out := FlockRequest.new()
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send_purchase("validate_receipt", {"shop_item_id": shop_item_id, "provider": store, "receipt": receipt}, out),
		_read_purchase),
		func(result: FlockResult) -> void:
			# Not _outcome_unknown(): a send answered 503 with the server's own reason delivered nothing.
			if not result.ok and (result.error.outcome_unknown or result.error.code == FlockError.INVALID_RESPONSE):
				_mark_outcome_unknown(result.error, _FIX_REDEEM_OUTCOME_UNKNOWN)
			out._complete(result))
	return out


# ── Web checkouts, one step at a time ────────────────────────────────────────

## Opens a web checkout for a real-money item, for a game that shows the payment page and
## follows the payment itself. [method purchase] does all of it once
## [method FlockStoreProvider.start] was called.
##
## Completes with a [FlockCheckout]. Nothing is paid or delivered yet: open
## [member FlockCheckout.payment_url] for the player, then read [method get_purchase] until its
## status is no longer pending. An older server saves a checkout just after it answers, so the
## first read can say [code]shop.purchase_not_found[/code] for a moment.
##
## [param provider] names the gateway ([constant FlockShopItem.PAYMENT_PROVIDER_STRIPE] and the
## like); empty uses the game's one active gateway. The player's browser goes to [param return_url]
## after paying and to [param cancel_url] after giving up, as [FlockStoreSettings] explains.
##
## [b]Sent once.[/b] After a failure nothing can be paid, as no page was handed over: call it again.
func start_checkout(shop_item_id: String, provider: String = "", return_url: String = "",
		cancel_url: String = "") -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Buying with real money")
	var body := {"shop_item_id": shop_item_id}
	for optional in [["provider", provider], ["return_url", return_url], ["cancel_url", cancel_url]]:
		if not optional[1].is_empty():
			body[optional[0]] = optional[1]
	var sign_in := _session._sign_in_number()
	var out := FlockRequest.new()
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest: return _send_money("start_checkout", body),
		func(dict: Dictionary) -> Variant:
			var checkout := FlockCheckout.from_dict(dict)
			if checkout.purchase_id.is_empty() or checkout.payment_url.is_empty():
				return FlockResult.fail(FlockError.INVALID_RESPONSE,
					"The server's answer had no purchase id or no payment page.")
			return checkout),
		func(result: FlockResult) -> void:
			if result.error_code() in _CODES_CATALOG_OUT_OF_DATE:
				clear_cache()
			# Without its page nothing can be paid, whatever became of the checkout.
			if not result.ok:
				result.error.outcome_unknown = false
			# Never one player's payment page to a game that now has another signed in.
			if not _stopped_for_cancel_or_player_change(out, sign_in):
				out._complete(result))
	return out


## One of the signed-in player's purchases, read now from the server: a web checkout's says
## whether it was paid. Another player's answers [code]shop.purchase_not_found[/code].
##
## Completes with a [FlockPlayerPurchase].
func get_purchase(purchase_id: String) -> FlockRequest:
	if purchase_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A purchase id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading one of your purchases")
	return _read_purchases("get_purchase", {"purchase_id": purchase_id}, {}, func(dict: Dictionary) -> Variant:
		var purchase := FlockPlayerPurchase.from_dict(dict)
		# Another purchase's answer would report this one paid.
		if purchase.id != purchase_id or purchase.status.is_empty():
			return FlockResult.fail(FlockError.INVALID_RESPONSE,
				"The server's answer was not about the purchase asked for, or had no status.")
		return purchase)


## Forgets the player's cached rows, so the wallet a game reads next is the server's.
func _clear_player_rows() -> void:
	if _player != null:
		_player.clear_player_data_cache()


## A page of the signed-in player's purchases, newest first, read now from the server.
## [param status] keeps only those with it, such as [constant FlockPlayerPurchase.STATUS_PENDING]
## for checkouts still open; empty lists every purchase. A page holds at most 100.
##
## Completes with a [FlockPlayerPurchasePage].
func get_purchases(status: String = "", page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if page < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1 or limit > 100:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A page holds 1 to 100 purchases.")
	if not _session.is_signed_in():
		return _require_sign_in("Listing your purchases")
	var query := {"page": page, "limit": limit}
	if not status.is_empty():
		query["status"] = status
	return _read_purchases("get_purchases", {}, query,
		func(dict: Dictionary) -> Variant: return FlockPlayerPurchasePage.from_dict(dict))


## A read of the signed-in player's purchases, never answered to a game that has another
## player signed in by then.
func _read_purchases(endpoint_key: String, path_params: Dictionary, query: Dictionary, build: Callable) -> FlockRequest:
	var sign_in := _session._sign_in_number()
	var out := FlockRequest.new()
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest: return _send(endpoint_key, null, path_params, query, true, 0, out), build),
		func(result: FlockResult) -> void:
			if not _stopped_for_cancel_or_player_change(out, sign_in):
				out._complete(result))
	return out


# ── Using what was bought ────────────────────────────────────────────────────

## Consumes one entry the player owns, granting whatever it carries. To use one of an
## item without reading the inventory first, call [method consume_one].
##
## Completes with a [FlockConsumeResult]. The row comes back updated rather than
## removed — consuming marks it used and stamps the time.
##
## [b]Sent once.[/b] A consume that got no answer is never sent again: a failure
## that may still have gone through sets [member FlockError.outcome_unknown] and says
## so in its fix. The one refusal it is sent again after is an expired token, once renewed. A second consume of the same row answers
## [code]player_inventory.already_used[/code] rather than repeating the grant.
##
## [b]The route takes no request body.[/b] The row is named in the path and
## there is nothing else to send.
func consume(inventory_id: String) -> FlockRequest:
	if inventory_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "An inventory id is required.")

	return _consume_entry(inventory_id)


## Uses up one entry of a shop item the signed-in player owns, granting whatever it
## carries. [param shop_item_id] is the item's ([member FlockShopItem.id]).
##
## Completes with a [FlockConsumeResult].
##
## Reads the inventory for an unused entry and consumes it as [method consume] does.
## An entry used meanwhile on another device is passed over for the next one; any
## other failure is the answer, so one call never uses two. When the player holds
## none, nothing is used and it completes with [constant FlockError.ITEM_NOT_OWNED].
## A call the game cancels, or whose player signs out or changes, while the inventory is
## read uses nothing.
func consume_one(shop_item_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Using one of your items")

	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	_read_unused_entries(out, sign_in, func(unused: Array) -> void:
		_consume_first_unused(unused.filter(func(entry: FlockPlayerInventory) -> bool:
			return entry.shop_item_id == shop_item_id), out, sign_in))
	return out


func _consume_first_unused(entries: Array, out: FlockRequest, sign_in: int) -> void:
	if entries.is_empty():
		out._complete(FlockResult.fail(FlockError.ITEM_NOT_OWNED,
			"The signed-in player holds no unused entry of that shop item, so nothing was used."))
		return
	var entry: FlockPlayerInventory = entries.pop_front()
	_when_done(_consume_entry(entry.id, out), func(result: FlockResult) -> void:
		if result.error_code() != FlockError.PLAYER_INVENTORY_ALREADY_USED:
			out._complete(result)
		elif not _stopped_for_cancel_or_player_change(out, sign_in):
			_consume_first_unused(entries, out, sign_in))


## The one exchange both consume calls make. [param caller] is the handle the game
## holds, when that is not the one this answers.
func _consume_entry(inventory_id: String, caller: FlockRequest = null) -> FlockRequest:
	var out := FlockRequest.new()
	var held_by_game := caller if caller != null else out
	_when_done(_uncached(TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send_money("consume_inventory_entry", null, {"inventory_id": inventory_id}, held_by_game),
		func(dict: Dictionary) -> Variant:
			var eaten := FlockConsumeResult.from_dict(dict)
			if not eaten.inventory.exists():
				return FlockResult.fail(FlockError.INVALID_RESPONSE,
					"The server's answer named no inventory entry, so whether it was used is unknown.")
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
	}, true)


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


## How many unused entries of each shop item the signed-in player holds, by shop item
## id. An item they hold none of is left out; used and refunded entries do not count.
##
## Completes with a [code]Dictionary[String, int][/code].
##
## Reads every page of the inventory, which is never cached, so each call asks the
## server: for a screen of items, read this once rather than calling [method owns] for each.
func get_owned_item_counts() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Counting your own items")
	var out := FlockRequest.new()
	_read_unused_entries(out, _session._sign_in_number(), func(unused: Array) -> void:
		var counts: Dictionary[String, int] = {}
		for entry: FlockPlayerInventory in unused:
			counts[entry.shop_item_id] = counts.get(entry.shop_item_id, 0) + 1
		out._complete(FlockResult.success(counts)))
	return out


## Whether the signed-in player holds an unused entry of a shop item, such as a
## standard item they bought. Reads the inventory as [method get_owned_item_counts] does.
##
## Completes with a [bool].
func owns(shop_item_id: String) -> FlockRequest:
	if shop_item_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A shop item id is required.")
	var out := FlockRequest.new()
	_when_done(get_owned_item_counts(), func(counted: FlockResult) -> void:
		out._complete(FlockResult.success((counted.value as Dictionary).has(shop_item_id)) if counted.ok else counted))
	return out


## Reads every page of the signed-in player's inventory and calls [param then] with
## the unused entries, in the server's order. Any failure completes [param out].
func _read_unused_entries(out: FlockRequest, sign_in: int, then: Callable,
		page: int = 1, unused: Dictionary = {}) -> void:
	_when_done(get_my_inventory(page), func(read: FlockResult) -> void:
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		if not read.ok:
			out._complete(read)
			return
		var entries: FlockPlayerInventoryPage = read.value
		for entry in entries.items:
			# By id: something bought while the pages are read moves an entry onto the next page too.
			if entry.exists() and not entry.shop_item_id.is_empty() and entry.status == FlockPlayerInventory.STATUS_UNUSED:
				unused[entry.id] = entry
		if entries.has_more() and not entries.items.is_empty():
			_read_unused_entries(out, sign_in, then, page + 1, unused)
		else:
			then.call(unused.values()))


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
	error.outcome_unknown = true
	_clear_player_rows()


## A read that never touches either cache layer, and never coalesces.
##
## Used for everything player-side. Coalescing is deliberately absent: two
## purchases issued on the same frame are two purchases, and sharing one handle
## between them would silently drop a charge the caller asked for.
func _uncached(expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _finish_read(fetch.call(), expected, build)
