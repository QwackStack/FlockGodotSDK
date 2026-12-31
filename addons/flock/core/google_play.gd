class_name FlockGooglePlay
extends FlockProviderBase

## Google Play for [FlockStoreProvider], through the GodotGooglePlayBilling plugin the game installs.
##
## The order of a purchase is the point of this class: the item is read again, the player's account
## token is attached, Google takes the payment, Flock delivers the item, and only then is Google told
## the purchase is finished. Whatever stops it after the payment leaves the purchase unfinished in
## Google Play, which lists it again; [method catch_up] sends it.
##
## [b]The plugin is one object the whole game shares.[/b] Every answer reaches everyone who listens
## and none says who asked, so this only acts on products a Flock item sells.

const PLUGIN := "GodotGooglePlayBilling"

const _FIX_NO_PLUGIN := "Install GodotGooglePlayBilling 3.3.0 or later in `addons`, enable it under Project > " \
	+ "Project Settings > Plugins, and export with Use Gradle Build on. A phone's payments must go through its " \
	+ "own store, so Flock never opens a web page instead."
const _FIX_NO_ANSWER := "No payment was started. Check the phone is online, that Google Play is up to date and that a " \
	+ "Google account is signed in to it, and that Google Play has an app with this build's package name. While the " \
	+ "store is started, Flock tries again every 30 seconds."
const _FIX_CLOSED := "Nothing was charged. Offer it again if the player wants it."
const _FIX_MAY_BE_PAID := "If the payment went through, Flock finds it in Google Play and delivers the item, and " \
	+ "`purchase_completed` reports it. Read the inventory and the wallet before offering it again."
const _FIX_SOLD_TWICE := "Give each shop item its own Google Play product id in the Flock dashboard, then " \
	+ "restart the game: the purchase stays unfinished in Google Play and is sent again then."
const _FIX_NO_PRODUCT_ID := "Enter the item's Google Play product id under Store product IDs on the shop item in " \
	+ "the Flock dashboard, exactly as Google Play has it."

const _FIX_KIND_NOT_SOLD := "Update the SDK, or make the item a standard one, a consumable or a currency pack in the " \
	+ "Flock dashboard."
const _FIX_SENT_AGAIN := "The player paid. Flock keeps the purchase in Google Play and sends it again by itself while " \
	+ "the store is started and that player is signed in: do not redeem or consume it in your own code."
const _FIX_RESTORE_AGAIN := "The player bought it before and Google Play still lists it: call `Flock.store.restore()` again."
const _FIX_SERVER_FAILED := "Nothing was bought. Flock's server could not finish the check: check again in a moment."

const _STOPPED := "The store was stopped before this finished."

const _PURCHASED := 1
const _PENDING := 2

const _OK := 0
const _CLOSED_BY_THE_PLAYER := 1
const _PRODUCT_UNAVAILABLE := 4
const _ERROR := 6
const _ALREADY_OWNED := 7
## Google's answers after which the payment may still have gone through: an error, a lost network,
## a lost connection to Google Play, and one that took too long.
const _MAY_BE_PAID := [_ERROR, 12, -1, -3]

const _DEVELOPER_ERROR := 5
const _CONNECTING := 1
const _CLOSED := 3
const _PREPARED := &"flock_prepared"

const _SOLD_KEY := "google_play_products"
const _BEGUN_KEY := "google_play_deliveries"

## A product id no purchase has, for [method check_setup]: a server that can ask Google answers that it is unknown.
const _MADE_UP_PURCHASE := "flock-setup-check"


## The purchase call under way. Google shows one payment screen at a time.
class Buying extends RefCounted:
	var out: FlockRequest
	var sign_in: int
	var item: FlockShopItem
	var product: String = ""
	## True once Google's payment screen was asked for: only Google's answer ends it from then on.
	var opened: bool = false


## One paid purchase on its way to Flock.
class Delivery extends RefCounted:
	var token: String
	var product: String
	var acknowledged: bool
	var sign_in: int
	var item: FlockShopItem
	## The purchase call it answers, if one is waiting.
	var buying: Buying
	## Finished in Google Play before: only a restore sends it, and no event reports it.
	var was_finished: bool
	var done := FlockRequest.new()

	func key() -> String:
		return "%d %s" % [sign_in, token]


var _shop: FlockShopProvider
var _plugin: Object
var _stopped: bool = false

## Every item sold for real money, and the items of each Google Play product.
var _real_money_items: Dictionary[String, FlockShopItem] = {}
var _items_by_product: Dictionary[String, Array] = {}
## Products this or an earlier launch sold, for a purchase whose item the shops no longer list: product
## id to [code]{"shop_item_id", "bought_again"}[/code]. What was paid for is still delivered.
var _sold_before: Dictionary = {}
## The item id of each purchase whose delivery was begun and not yet reported, by its player and token, hashed. The server
## acknowledges a purchase to Google before its answer arrives, so without this a one-time item whose
## answer was lost would read as finished.
var _begun: Dictionary = {}
## Google's price text of each product it knows.
var _prices: Dictionary[String, String] = {}

var _ready: bool = false
var _preparing: FlockRequest = null
var _connecting: FlockRequest = null
## The calls waiting for Google's product answers, and the products each asked for.
var _product_asks: Dictionary[FlockRequest, Array] = {}
var _purchase_asks: Array[FlockRequest] = []

var _buying: Buying = null
var _delivering: Dictionary[String, Delivery] = {}
## Delivered and reported in this launch, by player and purchase token: finished again if Google lists
## one again, not reported again.
var _delivered: Dictionary[String, Delivery] = {}
## Reported as not delivered, by sign-in and purchase token: true for a refusal that sending again would
## only repeat.
var _reported_undelivered: Dictionary[String, bool] = {}

var _try_again_seconds: float = 30.0
var _try_again_waits: bool = false
var _answer_within_seconds: float = 30.0


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents, cache: FlockCache,
		shop: FlockShopProvider, plugin: Object) -> void:
	super(http, session, events, cache)
	_shop = shop
	_plugin = plugin
	_begun = _kept(_BEGUN_KEY)
	for answer: String in _answers():
		# Later in the frame: a plugin may answer from another thread, or inside the call that asked.
		_plugin.connect(answer, _answers()[answer], CONNECT_DEFERRED)


func _answers() -> Dictionary[String, Callable]:
	return {"connected": _on_connected, "connect_error": _on_connect_error,
		"query_product_details_response": _on_products, "query_purchases_response": _on_purchases_listed,
		"on_purchase_updated": _on_purchase_updated}


func start() -> FlockRequest:
	var out := FlockRequest._following(_make_ready())
	catch_up()
	return out


func stop() -> void:
	_stopped = true
	for answer: String in _answers():
		_plugin.disconnect(answer, _answers()[answer])
	var stopped := _cancelled(_STOPPED, false)
	_answer_connecting(stopped)
	for ask: FlockRequest in _product_asks.keys() + _purchase_asks:
		ask._complete(stopped)
	_end_the_wait("The store was stopped while Google Play took the payment.")


func price_text(item: FlockShopItem) -> String:
	return _prices.get(_product_of(item), "")


static func _product_of(item: FlockShopItem) -> String:
	return item.store_product_ids.get(FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, "")


# ── Getting ready ────────────────────────────────────────────────────────────

## Connects to Google Play, reads the shops and asks Google for their products. Shared while under way.
func _make_ready() -> FlockRequest:
	if _preparing != null and not _preparing.is_done():
		return _preparing
	var out := FlockRequest.new()
	_preparing = out
	_if_ok(_connect_to_google(), out, func(_connected: Variant) -> void:
		if _ready:
			out._complete(FlockResult.success())
			return
		_if_ok(_read_shops([], 1), out, func(items: Variant) -> void:
			_learn(items)
			_if_ok(_ask_for_products(_items_by_product.keys()), out, func(_answered: Variant) -> void:
				_ready = true
				out._complete(FlockResult.success()))))
	return out


## Runs [param next] with [param request]'s value, or completes [param out] with its failure. A stopped
## store goes no further.
func _if_ok(request: FlockRequest, out: FlockRequest, next: Callable) -> void:
	_when_done(request, func(result: FlockResult) -> void:
		if out.is_done():
			return
		if _stopped:
			out._complete(_cancelled(_STOPPED, false))
		elif not result.ok:
			out._complete(result)
		else:
			next.call(result.value))


func _connect_to_google() -> FlockRequest:
	# Once a launch, as each call makes a new connection to Google and drops the one before it, and again
	# when the game's own code closed it: a closed one cannot be opened again.
	if not _plugin.has_meta(_PREPARED) or _plugin.call("getConnectionState") == _CLOSED:
		_plugin.set_meta(_PREPARED, true)
		_plugin.call("initPlugin")
	if _plugin.call("isReady"):
		return FlockRequest._succeeded()
	if _connecting == null or _connecting.is_done():
		_connecting = FlockRequest.new()
		_fail_without_an_answer(_connecting)
		_plugin.call("startConnection")
	return _connecting


func _answer_connecting(result: FlockResult) -> void:
	if _connecting != null:
		_connecting._complete(result)  # ignored once answered


func _on_connected() -> void:
	_answer_connecting(FlockResult.success())


func _on_connect_error(code: int, message: String) -> void:
	if code == _DEVELOPER_ERROR:  # the game's own code asked too, and the first of the two is what counts
		if _plugin.call("isReady"):
			_on_connected()
			return
		if _plugin.call("getConnectionState") == _CONNECTING:
			return
	_answer_connecting(FlockResult.failure(_not_available(code, message)))


## Completes [param waiting] with a failure if Google Play never answers it.
func _fail_without_an_answer(waiting: FlockRequest) -> void:
	var tree := _tree()
	if tree == null:
		waiting._complete(FlockHttpClient._left_the_tree_failure())
		return
	tree.create_timer(_answer_within_seconds, true, false, true).timeout.connect(func() -> void:
		waiting._complete(FlockResult.failure(FlockError.make(FlockError.STORE_NOT_AVAILABLE,
			"Google Play did not answer within %d seconds." % [ceili(_answer_within_seconds)]).with_fix(_FIX_NO_ANSWER))),
		CONNECT_ONE_SHOT)


static func _not_available(code: int, message: String) -> FlockError:
	return FlockError.make(FlockError.STORE_NOT_AVAILABLE,
		"Google Play cannot be used right now (code %d: %s)." % [code, message]).with_fix(_FIX_NO_ANSWER)


## Every item of every shop, page after page.
func _read_shops(items: Array, page: int) -> FlockRequest:
	var out := FlockRequest.new()
	_if_ok(_shop.get_all(page, 100), out, func(shops: FlockShopPage) -> void:
		var all := items.duplicate()
		for shop: FlockShop in shops.items:
			all.append_array(shop.shop_items)
		if not shops.has_more() or shops.items.is_empty():
			out._complete(FlockResult.success(all))
			return
		_if_ok(_read_shops(all, page + 1), out, func(rest: Array) -> void: out._complete(FlockResult.success(rest))))
	return out


func _learn(items: Array) -> void:
	_real_money_items.clear()
	_items_by_product.clear()
	for item: FlockShopItem in items:
		_learn_item(item)
	_remember_products()


func _learn_item(item: FlockShopItem) -> void:
	if not item.is_real_money or not _is_a_kind_sold(item):
		return
	_real_money_items[item.id] = item
	var product := _product_of(item)
	if product.is_empty():
		return
	if not _items_by_product.has(product):
		_items_by_product[product] = []
	# In place of what was known of it: its kind may have changed, which decides how a purchase is finished.
	_items_by_product[product] = _items_by_product[product].filter(
		func(known: FlockShopItem) -> bool: return known.id != item.id) + [item]


## A kind added to the server later is not sold until this version knows whether it is bought once.
static func _is_a_kind_sold(item: FlockShopItem) -> bool:
	return item.type in [FlockShopItem.ITEM_TYPE_STANDARD, FlockShopItem.ITEM_TYPE_CURRENCY_PACK,
		FlockShopItem.ITEM_TYPE_CONSUMABLE]


## Keeps the products sold now beside those sold before, so a purchase paid just before its item
## was taken out of the dashboard is still delivered.
func _remember_products() -> void:
	_sold_before.merge(_kept(_SOLD_KEY))
	for product in _items_by_product:
		var item: FlockShopItem = _items_by_product[product][0]
		_sold_before[product] = {"shop_item_id": item.id, "bought_again": _is_bought_again(item)}
	_keep(_SOLD_KEY, _sold_before)


## This game's record under [param key] from an earlier launch. Nothing is kept with the offline cache off.
func _kept(key: String) -> Dictionary:
	if _cache == null or not _cache.is_enabled():
		return {}
	var kept := _cache.store().read(_state_scope(), key)
	return kept.data if kept.found and kept.data is Dictionary else {}


func _keep(key: String, value: Dictionary) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().write(_state_scope(), key, value)


func _state_scope() -> String:
	return "%s/store/%s" % [FlockSnapshotStore.STATE_SCOPE, FlockConfig.game_key_of(_http.api_url, _http.api_key)]


static func _is_bought_again(item: FlockShopItem) -> bool:
	return item.type != FlockShopItem.ITEM_TYPE_STANDARD


## Completes once one answer covers every one of [param products].
func _ask_for_products(products: Array) -> FlockRequest:
	if products.is_empty():  # Google's library throws on an empty list
		return FlockRequest._succeeded()
	var out := FlockRequest.new()
	_product_asks[out] = products
	_fail_without_an_answer(out)
	_plugin.call("queryProductDetails", PackedStringArray(products), "inapp")
	return out


func _on_products(answer: Dictionary) -> void:
	var code := int(answer.get("response_code", _ERROR))
	if code != _OK:
		var asks := _product_asks.duplicate()
		_product_asks.clear()
		for ask: FlockRequest in asks:
			ask._complete(FlockResult.failure(_not_available(code, str(answer.get("debug_message", "")))))
		return
	var answered := {}
	for found: Dictionary in answer.get("product_details", []):
		var offers: Array = found.get("one_time_purchase_offer_details_list", [])
		answered[found.product_id] = true
		if not offers.is_empty():
			_prices[found.product_id] = str(offers[0].get("formatted_price", ""))
	for missing: Dictionary in answer.get("unfetched_products", []):
		answered[missing.product_id] = true
		_prices.erase(missing.product_id)
	for ask: FlockRequest in _product_asks.keys():
		if ask.is_done() or answered.has_all(_product_asks[ask]):
			_product_asks.erase(ask)
			ask._complete(FlockResult.success())


# ── Buying ───────────────────────────────────────────────────────────────────

func buy(item: FlockShopItem, out: FlockRequest) -> void:
	if _buying != null and _is_over(_buying):
		_buying = null
	if _buying != null:
		out._complete(FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"Another purchase is under way, and Google Play shows one payment screen at a time.").with_fix(
			"Wait for the first `Flock.shop.purchase()` to finish and its payment screen to close. If no screen is "
			+ "open any more, call `Flock.store.stop()` and `Flock.store.start()`: a purchase paid meanwhile is found again.")))
		return
	var buying := Buying.new()
	buying.out = out
	buying.sign_in = _session._sign_in_number()
	_buying = buying
	_next_buying_step(buying, _make_ready(), func(_made: Variant) -> void:
		# Read again, so nothing switched off or changed in the dashboard since is paid for.
		_next_buying_step(buying, _shop._read_item_for_sale(item), func(now: FlockShopItem) -> void:
			buying.item = now
			buying.product = _product_of(now)
			if not _is_a_kind_sold(now):
				_answer(buying, FlockResult.failure(FlockError.make(FlockError.PRODUCT_NOT_IN_STORE,
					"`%s` is a kind of item this version of the SDK does not sell in Google Play." % [now.name])
					.with_fix(_FIX_KIND_NOT_SOLD)))
				return
			if buying.product.is_empty():
				_answer(buying, FlockResult.failure(FlockError.make(FlockError.PRODUCT_NOT_IN_STORE,
					"`%s` has no Google Play product to buy." % [now.name]).with_fix(_FIX_NO_PRODUCT_ID)))
				return
			_learn_item(now)
			_remember_products()
			_next_buying_step(buying, _shop.get_store_account_token(), func(account_token: String) -> void:
				# Asked last, every time: the plugin sells only what its latest product query named, whoever asked.
				_next_buying_step(buying, _ask_for_products([buying.product]), func(_answered: Variant) -> void:
					if _prices.has(buying.product):
						_open_the_payment_screen(buying, account_token)
						return
					_answer(buying, FlockResult.fail(FlockError.PRODUCT_NOT_IN_STORE,
						"Google Play has no product `%s`, which `%s` is sold as." % [buying.product, now.name]))))))


## One step of a purchase before the payment screen: goes on with the value, or ends the call.
func _next_buying_step(buying: Buying, request: FlockRequest, next: Callable) -> void:
	_when_done(request, func(result: FlockResult) -> void:
		if _buying != buying or _is_over(buying):
			return
		if not result.ok:
			_answer(buying, result)
			return
		next.call(result.value))


## Whether a call that has not reached the payment screen goes no further: cancelled by the game, or
## its player signed out or changed.
func _is_over(buying: Buying) -> bool:
	return not buying.opened and _stopped_for_cancel_or_player_change(buying.out, buying.sign_in)


func _answer(buying: Buying, result: FlockResult) -> void:
	if _buying == buying:
		_buying = null
	buying.out._complete(result)


func _open_the_payment_screen(buying: Buying, account_token: String) -> void:
	# Before every purchase: the plugin keeps one value for the whole game.
	_plugin.call("setObfuscatedAccountId", account_token)
	buying.opened = true
	# From here on it can be paid, so a cancel may come too late.
	buying.out._write_was_sent = true
	var opened: Dictionary = _plugin.call("purchase", buying.product, "", "", false)
	var code := int(opened.get("response_code", _ERROR))
	if code != _OK:
		_not_bought(buying, code, str(opened.get("debug_message", "")), false)


## Ends a purchase Google Play refused or the player closed. [param asked] is false when no payment
## screen opened, so nothing can have been paid.
func _not_bought(buying: Buying, code: int, message: String, asked: bool) -> void:
	var error: FlockError
	match code:
		_CLOSED_BY_THE_PLAYER:
			error = FlockError.make(FlockError.CANCELLED,
				"The player closed Google Play's payment screen.").with_fix(_FIX_CLOSED)
		_ALREADY_OWNED:
			error = FlockError.make(FlockError.ITEM_ALREADY_OWNED,
				"This Google account already owns `%s`." % [buying.product])
		_PRODUCT_UNAVAILABLE:
			error = FlockError.make(FlockError.PRODUCT_NOT_IN_STORE,
				"Google Play does not sell `%s` to this player (%s)." % [buying.product, message])
		_:
			error = _not_available(code, message)
			if asked and code in _MAY_BE_PAID:
				error.outcome_unknown = true
				error.with_fix(_FIX_MAY_BE_PAID)
				_shop._clear_player_rows()
	_answer(buying, FlockResult.failure(error))
	if code == _ALREADY_OWNED:
		for key in _reported_undelivered:
			_reported_undelivered[key] = false  # one refused before is worth another try: the player just asked for it
	if code != _CLOSED_BY_THE_PLAYER:
		catch_up()


func _on_purchase_updated(answer: Dictionary) -> void:
	if _stopped:
		return  # Google lists it again to the next start
	var purchases := Array(answer.get("purchases", []))
	var code := int(answer.get("response_code", _ERROR))
	if code == _OK and purchases.is_empty():
		code = _ERROR  # says neither that it was paid nor that it was not
	if code != _OK:
		# Google names no product here. Only one payment screen can be open, so it was this one.
		if _buying != null and _buying.opened:
			_record_not_paid(_buying, "cancelled" if code == _CLOSED_BY_THE_PLAYER else "failed")
			_not_bought(_buying, code, str(answer.get("debug_message", "")), true)
		return
	for purchase: Dictionary in purchases:
		var buying: Buying = null
		var token := str(purchase.get("purchase_token", ""))
		# One sent before was found in Google Play before this answer came: the screen open now did not sell it.
		if _is_on_the_payment_screen(_product_in(purchase)) and not _begun.has(_begun_key(token)) \
				and not _delivered.has(_reported_key(token)):
			buying = _buying
			_buying = null
		if _state_of(purchase) == _PURCHASED:
			if _deliver(purchase, buying) == null and buying != null:
				buying.out._complete(_cancelled("The player signed out or changed while Google Play took the payment.", true))
		elif buying != null:
			_answer_pending(buying)


func _answer_pending(buying: Buying) -> void:
	_record_not_paid(buying, "deferred")
	_answer(buying, FlockResult.fail(FlockError.PAYMENT_PENDING,
		"Google Play is waiting for the payment, such as cash at a shop or a parent's approval."))


## Whether [param product] is what the open payment screen sells.
func _is_on_the_payment_screen(product: String) -> bool:
	return _buying != null and _buying.opened and _buying.product == product


## Only the device sees a payment that was not made: the server records the paid ones itself.
func _record_not_paid(buying: Buying, outcome: String) -> void:
	if _shop._analytics == null or buying.sign_in != _session._sign_in_number():
		return
	_shop._analytics._record_default_event(FlockAnalyticsProvider.EVENT_STORE_PURCHASE, {"outcome": outcome,
		"store": FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, "item_id": buying.item.id, "product_id": buying.product},
		FlockAnalyticsProvider.CATEGORY_STORE, _session.player_id())


static func _product_in(purchase: Dictionary) -> String:
	var products: Array = Array(purchase.get("product_ids", []))
	return str(products[0]) if not products.is_empty() else ""


static func _state_of(purchase: Dictionary) -> int:
	return int(purchase.get("purchase_state", 0))


## A purchase call's wait belongs to the sign-in it began under. The payment screen stays Google's:
## what is paid there is found at the buyer's next sign-in.
func end_earlier_sign_ins() -> void:
	if _buying != null and _buying.sign_in != _session._sign_in_number():
		_end_the_wait("The player signed out or changed while Google Play took the payment.")


func _end_the_wait(why: String) -> void:
	if _buying != null:
		_buying.out._complete(_cancelled(why, _buying.opened))


## [param may_be_paid] once Google's payment screen had opened.
static func _cancelled(why: String, may_be_paid: bool) -> FlockResult:
	var stopped := FlockError.make(FlockError.CANCELLED, why)
	if may_be_paid:
		stopped.outcome_unknown = true
		stopped.with_fix("If it is paid, Flock finds it in Google Play and delivers it when the player who bought it "
			+ "signs in with the store started.")
	return FlockResult.failure(stopped)


# ── Delivering ───────────────────────────────────────────────────────────────

## Has Flock deliver one paid purchase, then finishes it in Google Play. Null when it is not Flock's to
## deliver, or its buyer is no longer the player signed in.
func _deliver(purchase: Dictionary, buying: Buying = null) -> Delivery:
	var product := _product_in(purchase)
	if buying == null and not _items_by_product.has(product) and not _sold_before.has(product):
		return null  # the game's own product
	var sign_in := _session._sign_in_number()
	if not _session.is_signed_in() or (buying != null and buying.sign_in != sign_in):
		return null
	var delivery := Delivery.new()
	delivery.token = str(purchase.get("purchase_token", ""))
	delivery.sign_in = sign_in
	var under_way: Delivery = _delivering.get(delivery.key())
	if under_way != null:
		return under_way
	delivery.product = product
	delivery.acknowledged = bool(purchase.get("is_acknowledged", false))
	delivery.buying = buying
	delivery.was_finished = _is_finished(purchase)
	if buying != null:
		delivery.item = buying.item
	elif _items_by_product.has(product):
		delivery.item = _items_by_product[product][0]
	var earlier: Delivery = _delivered.get(_reported_key(delivery.token))
	if earlier != null:
		delivery.item = earlier.item
		_finish(delivery)
		_answer_delivery(delivery, earlier.done.result)
		return delivery
	_delivering[delivery.key()] = delivery
	# What it was first sent as: the product may have moved to another item since.
	var begun_as := str(_begun.get(_begun_key(delivery.token), ""))
	# Google's answer to the payment screen can get lost. A purchase never seen before is then the one it sold.
	if buying == null and begun_as.is_empty() and not delivery.was_finished and _is_on_the_payment_screen(product):
		if _buying.sign_in == sign_in:
			buying = _buying
			_buying = null
			delivery.buying = buying
			delivery.item = buying.item
		else:
			_answer(_buying, _cancelled("The player signed out or changed while Google Play took the payment.", true))
	if buying == null and not begun_as.is_empty() and (delivery.item == null or delivery.item.id != begun_as):
		_send_as(delivery, begun_as)
	elif buying == null and begun_as.is_empty() and _items_by_product.get(product, []).size() > 1:
		delivery.item = null
		_on_sent(delivery, FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"Two shop items sell the Google Play product `%s`, so this purchase cannot be matched to one." % [product])
			.with_fix(_FIX_SOLD_TWICE)))
	elif delivery.item != null:
		_send_delivery(delivery)
	else:
		_send_as(delivery, _sold_before[product].shop_item_id)
	return delivery


func _send_as(delivery: Delivery, shop_item_id: String) -> void:
	_when_done(_shop.get_item(shop_item_id), func(found: FlockResult) -> void:
		if found.ok:
			delivery.item = found.value
			_send_delivery(delivery)
		else:
			_on_sent(delivery, found))


func _begun_key(token: String) -> String:
	return ("%s %s" % [_session.player_id(), token]).sha256_text()


func _forget_begun(delivery: Delivery) -> void:
	if _begun.erase(_begun_key(delivery.token)):
		_keep(_BEGUN_KEY, _begun)


func _reported_key(token: String) -> String:
	return "%s %s" % [_session.player_id(), token]


## Whether nothing is left to do for a purchase but show it as owned.
func _is_finished(purchase: Dictionary) -> bool:
	var product := _product_in(purchase)
	var bought_again: bool = _is_bought_again(_items_by_product[product][0]) if _items_by_product.has(product) \
		else _sold_before.get(product, {}).get("bought_again", true)
	return bool(purchase.get("is_acknowledged", false)) and not bought_again \
		and not _begun.has(_begun_key(str(purchase.get("purchase_token", ""))))


func _send_delivery(delivery: Delivery) -> void:
	if _stopped or _session._sign_in_number() != delivery.sign_in:
		_on_sent(delivery, FlockResult.fail(FlockError.CANCELLED, "The player signed out or changed before the purchase was sent."))
		return
	if not delivery.was_finished:
		_begun[_begun_key(delivery.token)] = delivery.item.id
		_keep(_BEGUN_KEY, _begun)
	_when_done(_shop.redeem_google_play_purchase(delivery.item.id, delivery.product, delivery.token),
		func(result: FlockResult) -> void: _on_sent(delivery, result))


func _on_sent(delivery: Delivery, result: FlockResult) -> void:
	_delivering.erase(delivery.key())
	if _stopped or _session._sign_in_number() != delivery.sign_in:
		# Left unfinished, so Google lists it again at the buyer's next sign-in.
		_answer_delivery(delivery, _cancelled(
			"The player signed out or changed, or the store was stopped, while Flock delivered the purchase.", true))
		return
	if result.ok:
		_finish(delivery)
		_forget_begun(delivery)
		if result.value.status == FlockPlayerPurchase.STATUS_REFUNDED:
			_answer_delivery(delivery, FlockResult.failure(FlockError.make(FlockError.PAYMENT_DECLINED,
				"The payment was refunded, so nothing was bought.").with_fix("Let the player buy it again.")))
			return
		_delivered[_reported_key(delivery.token)] = delivery
		if not delivery.was_finished:
			_events._raise(_events.purchase_completed, [delivery.item, result.value])
	else:
		# Paid, and sent again later: never an outcome to buy it again on.
		var known_cause := not result.error.outcome_unknown and result.error.reached_server()
		var cause: String = result.error.hint().replace(FlockErrorHints.SEND_THE_RECEIPT_AGAIN_LATER,
			"it is worth sending again.").replace(", with " + FlockErrorHints.REDEEM_CALLS, "") + " " if known_cause else ""
		result.error.with_fix(cause + (_FIX_RESTORE_AGAIN if delivery.was_finished else _FIX_SENT_AGAIN))
		if result.error.code == FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER:
			_forget_begun(delivery)  # its buyer has a record of their own
		result.error.outcome_unknown = true
		if not delivery.was_finished:
			if not _reported_undelivered.has(delivery.key()):
				_events._raise(_events.purchase_not_delivered, [_undelivered(delivery, result.error)])
			_reported_undelivered[delivery.key()] = not _may_pass_by_itself(result.error)
			_try_again_later(result.error)
	_answer_delivery(delivery, result)


func _answer_delivery(delivery: Delivery, result: FlockResult) -> void:
	delivery.done._complete(result)
	if delivery.buying != null:
		delivery.buying.out._complete(result)


static func _undelivered(delivery: Delivery, error: FlockError) -> FlockUndeliveredPurchase:
	var undelivered := FlockUndeliveredPurchase.new()
	undelivered.item = delivery.item
	undelivered.product_id = delivery.product
	undelivered.error = error
	return undelivered


## Only after Flock delivered. An answer that says it failed needs nothing here: Google lists the
## purchase again, and it is finished again then.
func _finish(delivery: Delivery) -> void:
	if _is_bought_again(delivery.item):
		_plugin.call("consumePurchase", delivery.token)
	elif not delivery.acknowledged:
		_plugin.call("acknowledgePurchase", delivery.token)


# ── Purchases left unfinished ────────────────────────────────────────────────

## Gets the store ready if it is not, and delivers what the signed-in player paid for and Flock has not
## delivered. Tried again later when something that passes stood in the way.
func catch_up() -> void:
	_when_done(_make_ready(), func(made: FlockResult) -> void:
		if _stopped:
			return
		if not made.ok:
			_try_again_later(made.error)
			return
		if not _session.is_signed_in():
			return
		_when_done(_ask_for_purchases(), func(listed: FlockResult) -> void:
			if _stopped:
				return
			if not listed.ok:
				_try_again_later(listed.error)
				return
			for purchase: Dictionary in listed.value:
				var refused: bool = _reported_undelivered.get("%d %s" % [_session._sign_in_number(),
					purchase.get("purchase_token", "")], false)
				if _state_of(purchase) == _PURCHASED and not _is_finished(purchase) and not refused:
					_deliver(purchase)
				elif _state_of(purchase) == _PENDING and _is_on_the_payment_screen(_product_in(purchase)):
					_answer_pending(_buying)))


static func _may_pass_by_itself(error: FlockError) -> bool:
	return error.is_transient() or error.code in FlockStoreProvider._READ_AGAIN_AFTER \
		or error.code in [FlockError.STORE_NOT_AVAILABLE, FlockError.PAYMENT_PROVIDER_RECEIPT_PENDING]


func _try_again_later(error: FlockError) -> void:
	var tree := _tree()
	if not _may_pass_by_itself(error) or _try_again_waits or tree == null:
		return
	_try_again_waits = true
	tree.create_timer(_try_again_seconds, true, false, true).timeout.connect(func() -> void:
		_try_again_waits = false
		if not _stopped:
			catch_up(), CONNECT_ONE_SHOT)


## Every purchase the Google account still holds, as the plugin describes them.
# shortcut: the game's own query for subscriptions answers on the same signal and names no type, so one landing
# just before this one's answer reads as an empty list; tell them apart once the plugin says what it was asked.
func _ask_for_purchases() -> FlockRequest:
	var out := FlockRequest.new()
	_purchase_asks.append(out)
	_fail_without_an_answer(out)
	_plugin.call("queryPurchases", "inapp", false)
	return out


func _on_purchases_listed(answer: Dictionary) -> void:
	var asks := _purchase_asks.duplicate()
	_purchase_asks.clear()
	var code := int(answer.get("response_code", _ERROR))
	var result := FlockResult.success(Array(answer.get("purchases", []))) if code == _OK \
		else FlockResult.failure(_not_available(code, str(answer.get("debug_message", ""))))
	for ask: FlockRequest in asks:
		ask._complete(result)


func restore() -> FlockRequest:
	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	_if_ok(_make_ready(), out, func(_made: Variant) -> void:
		_if_ok(_ask_for_purchases(), out, func(purchases: Array) -> void:
			if _stopped_for_cancel_or_player_change(out, sign_in):
				return
			var restored := FlockStoreRestore.new()
			var deliveries: Array[Delivery] = []
			for purchase: Dictionary in purchases:
				var delivery := _deliver(purchase) if _state_of(purchase) == _PURCHASED else null
				if delivery != null:
					deliveries.append(delivery)
			_collect(out, sign_in, deliveries, restored)))
	return out


## Waits for each delivery in turn and sorts it into [param restored].
func _collect(out: FlockRequest, sign_in: int, deliveries: Array[Delivery], restored: FlockStoreRestore) -> void:
	if deliveries.is_empty():
		out._complete(FlockResult.success(restored))
		return
	var delivery: Delivery = deliveries.pop_front()
	_when_done(delivery.done, func(result: FlockResult) -> void:
		if _stopped:
			out._complete(_cancelled(_STOPPED, false))
			return
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		if result.error_code() == FlockError.PAYMENT_DECLINED:
			pass  # refunded: the player neither has it nor is owed it
		elif not result.ok:
			restored.not_delivered.append(_undelivered(delivery, result.error))
		elif not _is_bought_again(delivery.item):
			restored.restored.append(delivery.item)
		_collect(out, sign_in, deliveries, restored))


# ── Checking the setup ───────────────────────────────────────────────────────

func check_setup() -> FlockRequest:
	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	# A developer checks again after a change in the dashboard, so nothing kept is used.
	_shop.clear_cache()
	_ready = false
	_if_ok(_make_ready(), out, func(_made: Variant) -> void:
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		var check := FlockStoreSetupCheck.new()
		var ask_about: FlockShopItem = null
		for item: FlockShopItem in _real_money_items.values():
			var product := _product_of(item)
			if product.is_empty():
				check.missing_product_id.append(item)
				continue
			if not _prices.has(product):
				check.not_found_in_store.append(item)
			ask_about = item
		if ask_about == null:
			check.not_checked = "Whether Flock's server can ask Google about a purchase: no real-money item has a " \
				+ "Google Play product id yet. Enter one under Store product IDs in the Flock dashboard, then check again."
			out._complete(FlockResult.success(check))
			return
		_when_done(_shop.redeem_google_play_purchase(ask_about.id, _product_of(ask_about), _MADE_UP_PURCHASE),
			func(answer: FlockResult) -> void:
				if _stopped_for_cancel_or_player_change(out, sign_in):
					return
				check.server_can_check_purchases = answer.error_code() == FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID
				if answer.ok:
					check.server_problem = FlockError.make(FlockError.INVALID_RESPONSE,
						"Flock's server accepted a purchase Google never made, so it does not check purchases.").with_fix(
						"Check Google Play's settings under Monetization > Payments in the Flock dashboard.")
				elif not check.server_can_check_purchases:
					check.server_problem = answer.error
					if answer.error.outcome_unknown:  # its fix is about a purchase, and there is none
						answer.error.with_fix(_FIX_SERVER_FAILED)
				out._complete(FlockResult.success(check))))
	return out
