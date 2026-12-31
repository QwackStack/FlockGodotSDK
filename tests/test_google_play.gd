extends RefCounted

## Paying real money in Google Play: what is asked of the plugin and in which order, how each answer
## of Google's reaches the game, and what a crash, a sign-out or another player leaves to deliver.

const Shop := preload("res://tests/test_shop.gd")
const Screen := preload("res://tests/test_wallet_and_shop_screen.gd")

const SHOP := "/v1/shop/shop-1"
const LIST := "/v1/shop?"
const TOKEN := "/v1/shop/account-token"
const REDEEM := "/v1/shop/validate-receipt"

const _NOT_FOR_SALE := '{"id":"shop-1","name":"Main","status":"active","shop_items":[]}'
const _INVALID := {"status": 400, "text": '{"detail":{"code":"payment_provider.receipt_invalid","message":"said the server"}}'}
const _OTHERS := {"status": 403, "text":
	'{"detail":{"code":"payment_provider.receipt_belongs_to_another_player","message":"said the server"}}'}
const _STORE_DOWN := {"status": 503, "text": '{"detail":{"code":"payment_provider.store_unavailable","message":"said the server"}}'}
const _NO_CONNECTION := {"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}

var _screen := Screen.new()


## Stands in for the plugin's singleton: records what it is asked, and answers as Google would.
class FakePlugin extends Object:
	signal connected
	signal disconnected
	signal connect_error(code: int, message: String)
	signal query_product_details_response(answer: Dictionary)
	signal query_purchases_response(answer: Dictionary)
	signal on_purchase_updated(answer: Dictionary)
	signal consume_purchase_response(answer: Dictionary)
	signal acknowledge_purchase_response(answer: Dictionary)

	## Every call in order, as "name argument".
	var calls: Array[String] = []
	var prices := {"gems_100": "SAR 4.59", "sword": "SAR 19.99", "potion": "SAR 1.99"}
	## What the Google account holds, as the plugin lists it.
	var purchases: Array[Dictionary] = []
	var ready := false
	var connection_errors: Array[int] = []
	## The game's own code ended the connection: only a new client can connect again.
	var closed := false
	## What the latest product query named and Google knows: the plugin sells nothing else.
	var known: Array = []
	var silent := false
	var products_code := 0
	var products_silent := false
	var list_code := 0
	## What `purchase()` itself answers: not zero opens no payment screen.
	var opens := 0

	func initPlugin() -> void:
		calls.append("initPlugin")
		closed = false

	func isReady() -> bool:
		return ready

	func getConnectionState() -> int:
		return 3 if closed else 2 if ready else 0

	func startConnection() -> void:
		calls.append("startConnection")
		if silent:
			return
		if closed:
			connect_error.emit(5, "said Google")
			return
		if connection_errors.is_empty():
			ready = true
			connected.emit()
		else:
			connect_error.emit(connection_errors.pop_front(), "said Google")

	func queryProductDetails(products: PackedStringArray, type: String) -> void:
		calls.append("queryProductDetails %s %s" % [",".join(products), type])
		if products_silent:
			return
		if products_code != 0:
			query_product_details_response.emit({"response_code": products_code, "debug_message": "said Google"})
			return
		var found: Array = []
		var missing: Array = []
		for product in products:
			if prices.has(product):
				found.append({"product_id": product,
					"one_time_purchase_offer_details_list": [{"formatted_price": prices[product]}]})
			else:
				missing.append({"product_id": product, "status_code": 3})
		known = found.map(func(product: Dictionary) -> String: return product.product_id)
		query_product_details_response.emit({"response_code": 0, "debug_message": "", "product_details": found,
			"unfetched_products": missing})

	func queryPurchases(type: String, _include_suspended: bool) -> void:
		calls.append("queryPurchases " + type)
		if list_code == 0:
			query_purchases_response.emit({"response_code": 0, "debug_message": "", "purchases": purchases.duplicate(true)})
		else:
			query_purchases_response.emit({"response_code": list_code, "debug_message": "said Google"})

	func setObfuscatedAccountId(id: String) -> void:
		calls.append("setObfuscatedAccountId " + id)

	func purchase(product: String, _option: String, _offer: String, _personalized: bool) -> Dictionary:
		calls.append("purchase " + product)
		if not product in known:
			return {"response_code": 5, "debug_message": "productId not found! You must query the product details"}
		return {"response_code": opens, "debug_message": "" if opens == 0 else "said Google"}

	func consumePurchase(token: String) -> void:
		calls.append("consumePurchase " + token)
		purchases = purchases.filter(func(held: Dictionary) -> bool: return held.purchase_token != token)
		consume_purchase_response.emit({"response_code": 0, "debug_message": "", "token": token})

	func acknowledgePurchase(token: String) -> void:
		calls.append("acknowledgePurchase " + token)
		for held in purchases:
			if held.purchase_token == token:
				held.is_acknowledged = true
		acknowledge_purchase_response.emit({"response_code": 0, "debug_message": "", "token": token})

	## The player paid, or left it to be paid, on the open payment screen.
	func pay(product: String, token: String, state: int = 1) -> void:
		purchases = purchases.filter(func(held: Dictionary) -> bool: return held.purchase_token != token)
		purchases.append(bought(product, token, state))
		on_purchase_updated.emit({"response_code": 0, "debug_message": "", "purchases": [purchases[-1].duplicate()]})

	## Google ended the payment screen without a purchase.
	func refuse(code: int) -> void:
		on_purchase_updated.emit({"response_code": code, "debug_message": "said Google"})

	static func bought(product: String, token: String, state: int = 1, acknowledged: bool = false) -> Dictionary:
		return {"order_id": "GPA.1", "purchase_token": token, "purchase_state": state, "is_acknowledged": acknowledged,
			"quantity": 1, "product_ids": PackedStringArray([product])}

	func count(name: String) -> int:
		return calls.filter(func(call: String) -> bool: return call.begins_with(name)).size()


func run(t) -> void:
	await _starting(t)
	await _buying_an_item(t)
	await _not_bought(t)
	await _analytics(t)
	await _one_at_a_time(t)
	await _not_delivered(t)
	await _unfinished(t)
	await _players(t)
	await _restoring(t)
	await _checking(t)
	await _stopping(t)
	await _client(t)
	Shop.new()._delete_tree(Screen.ROOT)
	Shop.new()._cleanup()


# ── Fixtures ─────────────────────────────────────────────────────────────────

func _item(id: String, type: String, product: String, real_money: bool = true) -> String:
	return ('{"id":"%s","name":"%s","status":"active","type":"%s","shop_id":"shop-1","price":399,"currency":"SAR",'
		+ '"is_real_money":%s,"rewards":[],"store_skus":%s,"data":{}}') % [id, id, type, real_money,
		'{"google_play":"%s"}' % [product] if not product.is_empty() else "{}"]


func _shop(items: Array) -> String:
	return '{"id":"shop-1","name":"Main","status":"active","shop_items":[%s]}' % [",".join(items)]


func _all_items() -> Array:
	return [_item("gems", "currency_pack", "gems_100"), _item("sword", "standard", "sword"),
		_item("potion", "consumable", "potion"), _item("hat", "standard", "", false)]


func _delivered(purchase_id: String = "pur-1") -> Dictionary:
	return {"text": '{"purchase_id":"%s","status":"paid","granted":[],"player_inventory_id":"inv-1"}' % [purchase_id]}


## A store on Android over a fake plugin and a recording transport. [param items] are what the shop
## sells. Holds what the two events carried.
func _kit(t, redeems: Array, items: Array = [], more: Dictionary = {}, signed_in: bool = true) -> Dictionary:
	var sold := items if not items.is_empty() else _all_items()
	var routes := {}
	for item: String in sold:
		routes["/v1/shop_item/" + JSON.parse_string(item).id] = [{"text": item}]
	routes.merge({SHOP: [{"text": _shop(sold)}], TOKEN: [{"text": '{"player_id":"p-1","account_token":"account-1"}'}],
		REDEEM: redeems, LIST: [{"text": '{"items":[%s],"total":1,"page":1,"limit":100}' % [_shop(sold)]}]})
	routes.merge(more, true)
	var kit: Dictionary = _screen._kit(t, routes, signed_in)
	kit["http"].max_attempts = 1
	kit["events"] = kit["shop"]._events
	kit["cache"] = kit["shop"]._cache
	var completed: Array = []
	var not_delivered: Array = []
	kit["completed"] = completed
	kit["not_delivered"] = not_delivered
	kit["events"].purchase_completed.connect(func(item: FlockShopItem, purchase: FlockPurchaseResult) -> void:
		completed.append([item.id if item != null else "", purchase.purchase_id]))
	kit["events"].purchase_not_delivered.connect(func(purchase: FlockUndeliveredPurchase) -> void:
		not_delivered.append(purchase))
	_new_plugin(kit)
	return kit


## A plugin of its own for this kit's store, in place of the last kit's.
func _new_plugin(kit: Dictionary) -> void:
	if Engine.has_singleton(FlockGooglePlay.PLUGIN):
		Engine.unregister_singleton(FlockGooglePlay.PLUGIN)
	kit["plugin"] = FakePlugin.new()
	Engine.register_singleton(FlockGooglePlay.PLUGIN, kit["plugin"])
	kit["store"] = FlockStoreProvider.new(kit["http"], kit["session"], kit["events"], kit["shop"], kit["cache"])
	kit["store"]._platform = "Android"


func _done(kit: Dictionary) -> void:
	kit["store"].stop()
	if Engine.has_singleton(FlockGooglePlay.PLUGIN):
		Engine.unregister_singleton(FlockGooglePlay.PLUGIN)
	kit["plugin"].free()


func _start(t, kit: Dictionary) -> void:
	var started: FlockResult = await t.await_request(kit["store"].start())
	t.check(started.ok, str(started.error))
	await _quiet(t, kit)


## Lets everything already under way finish.
func _quiet(t, kit: Dictionary) -> void:
	var seen := -1
	while seen != kit["http"].calls.size() + kit["plugin"].calls.size():
		seen = kit["http"].calls.size() + kit["plugin"].calls.size()
		for frame in 6:
			await t.settle()


func _until(t, condition: Callable) -> bool:
	var stop_at := Time.get_ticks_msec() + 2000
	while not condition.call() and Time.get_ticks_msec() < stop_at:
		await t.settle()
	return condition.call()


## Starts a purchase and waits until Google's payment screen opened.
func _buying(t, kit: Dictionary, item: String = "gems") -> FlockRequest:
	var opened: int = kit["plugin"].count("purchase ")
	var buying: FlockRequest = kit["shop"].purchase(item)
	t.check(await _until(t, func() -> bool: return kit["plugin"].count("purchase ") > opened),
		"the payment screen never opened: %s" % [buying.result.error if buying.is_done() else "still waiting"])
	return buying


func _leave(kit: Dictionary, player: String = "") -> void:
	if player.is_empty():
		kit["session"].clear()
		kit["events"]._raise(kit["events"].signed_out)
	else:
		_screen._sign_in_as(kit, player)
		kit["events"]._raise(kit["events"].signed_in, [FlockAuthInfo.make(player, "email")])


func _redeemed(kit: Dictionary) -> Array:
	var tokens: Array = []
	for body: String in kit["http"].sent:
		var parsed: Variant = JSON.parse_string(body) if not body.is_empty() else null
		if parsed is Dictionary and parsed.has("receipt"):
			tokens.append(parsed.receipt.purchase_token)
	return tokens


# ── Starting ─────────────────────────────────────────────────────────────────

func _starting(t) -> void:
	t.section("Google Play — starting the store")

	t.test("without the plugin it is refused with what to install, and is not started")
	var kit := _kit(t, [])
	Engine.unregister_singleton(FlockGooglePlay.PLUGIN)
	var refused: FlockResult = await t.await_request(kit["store"].start())
	t.equal(refused.error_code(), FlockError.STORE_NOT_AVAILABLE)
	t.check(refused.error.hint().contains("GodotGooglePlayBilling") and refused.error.hint().contains("Gradle"), refused.error.hint())
	t.check(not kit["store"].is_started())
	kit["plugin"].free()

	t.test("it completes once Google answered with the prices, whatever web gateway the settings name")
	kit = _kit(t, [], [], {}, false)
	var settings := FlockStoreSettings.new()
	settings.payment_provider = FlockShopItem.PAYMENT_PROVIDER_STRIPE
	var gems := FlockShopItem.from_dict(JSON.parse_string(_item("gems", "currency_pack", "gems_100")))
	t.equal(kit["store"].get_price_text(gems), "", "no price before it started")
	t.check((await t.await_request(kit["store"].start(settings))).ok)
	t.equal(kit["store"].get_price_text(gems), "SAR 4.59", "Google's own price, not the dashboard's 3.99")
	t.equal(kit["plugin"].calls.slice(0, 3), ["initPlugin", "startConnection", "queryProductDetails gems_100,sword,potion inapp"])
	t.check(kit["store"].is_started() and not kit["store"].is_web_checkout())

	t.test("an item Google does not sell has no price, and one for game currency keeps its own")
	var unknown := FlockShopItem.from_dict(JSON.parse_string(_item("x", "standard", "unknown")))
	var hat := FlockShopItem.from_dict(JSON.parse_string(_item("hat", "standard", "", false)))
	t.equal([kit["store"].get_price_text(unknown), kit["store"].get_price_text(hat)], ["", "399 SAR"])

	t.test("with nobody signed in no purchase is asked for, and a sign-in asks")
	await _quiet(t, kit)
	t.equal(kit["plugin"].count("queryPurchases"), 0)
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["plugin"].count("queryPurchases inapp") == 1))

	t.test("a second start is refused")
	t.equal((await t.await_request(kit["store"].start())).error_code(), FlockError.INVALID_ARGUMENT)
	_done(kit)

	t.test("with nothing to sell for real money Google is asked for no product")
	kit = _kit(t, [], [_item("hat", "standard", "", false)])
	await _start(t, kit)
	t.equal(kit["plugin"].count("queryProductDetails"), 0)
	_done(kit)

	t.test("the game's own product query, answered first, does not stand in for Flock's")
	kit = _kit(t, [])
	kit["plugin"].products_silent = true
	var asking: FlockRequest = kit["store"].start()
	t.check(await _until(t, func() -> bool: return kit["plugin"].count("queryProductDetails") == 1))
	kit["plugin"].products_silent = false
	kit["plugin"].queryProductDetails(PackedStringArray(["the_games_own"]), "inapp")
	await _quiet(t, kit)
	t.check(not asking.is_done(), "started with no prices")
	kit["plugin"].queryProductDetails(PackedStringArray(["gems_100", "sword", "potion"]), "inapp")
	t.check((await t.await_request(asking)).ok)
	_done(kit)

	t.test("every page of shops is read")
	kit = _kit(t, [], [], {LIST: [
		{"text": '{"items":[%s],"total":150,"page":1,"limit":100}' % [_shop([_item("gems", "currency_pack", "gems_100")])]},
		{"text": '{"items":[%s],"total":150,"page":2,"limit":100}' % [_shop([_item("sword", "standard", "sword")])]}]})
	await _start(t, kit)
	t.check(kit["plugin"].calls.has("queryProductDetails gems_100,sword inapp"), str(kit["plugin"].calls))
	_done(kit)

	for case in [["Google Play is out of reach", func(k: Dictionary) -> void: k["plugin"].connection_errors.append(3)],
			["Flock is out of reach", func(k: Dictionary) -> void: k["http"].routes[LIST].push_front(_NO_CONNECTION)],
			["Google gives no prices", func(k: Dictionary) -> void: k["plugin"].products_code = 12]]:
		t.test("%s: the start fails, stays started, and is tried again by itself" % [case[0]])
		kit = _kit(t, [_delivered()])
		case[1].call(kit)
		kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
		var starting: FlockRequest = kit["store"].start()
		kit["store"]._google_play._try_again_seconds = 0.05
		var failed: FlockResult = await t.await_request(starting)
		t.check(not failed.ok and not failed.error.hint().is_empty(), str(failed.error))
		t.check(kit["store"].is_started())
		kit["plugin"].products_code = 0
		t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1), "the paid purchase was never delivered")
		_done(kit)

	t.test("the game's own code connecting too, or closing the connection, does not stop Flock")
	kit = _kit(t, [_delivered()])
	kit["plugin"].silent = true
	var both: FlockRequest = kit["store"].start()
	kit["plugin"].ready = true
	kit["plugin"].connect_error.emit(5, "already connecting")
	t.check((await t.await_request(both)).ok)
	kit["plugin"].silent = false
	kit["plugin"].ready = false
	kit["plugin"].closed = true
	var reopened := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(reopened)).ok)
	t.equal(kit["plugin"].count("initPlugin"), 2)
	_done(kit)

	t.test("Google never answering ends the start, and a late answer is taken by the next try")
	kit = _kit(t, [])
	kit["plugin"].silent = true
	var unanswered: FlockRequest = kit["store"].start()
	kit["store"].stop()
	t.equal((await t.await_request(unanswered)).error_code(), FlockError.CANCELLED)
	var play := FlockGooglePlay.new(kit["http"], kit["session"], kit["events"], kit["cache"], kit["shop"], kit["plugin"])
	play._answer_within_seconds = 0.02
	play._try_again_seconds = 0.02
	var timed_out: FlockResult = await t.await_request(play.start())
	t.check(timed_out.error_code() == FlockError.STORE_NOT_AVAILABLE and timed_out.error.message.contains("did not answer"),
		str(timed_out.error))
	kit["plugin"].silent = false
	t.check(await _until(t, func() -> bool: return play._ready))
	t.equal(kit["plugin"].count("initPlugin"), 1, "a second start keeps the connection the first one made")
	play.stop()
	_done(kit)


# ── Buying ───────────────────────────────────────────────────────────────────

func _buying_an_item(t) -> void:
	t.section("Google Play — buying")
	for case in [["gems", "gems_100", "consumePurchase"], ["potion", "potion", "consumePurchase"],
			["sword", "sword", "acknowledgePurchase"]]:
		t.test("%s: paid, delivered, then finished with %s, and reported once" % [case[0], case[2]])
		var kit := _kit(t, [_delivered().merged({"held": true})])
		await _start(t, kit)
		var buying := await _buying(t, kit, case[0])
		t.equal(kit["plugin"].calls.slice(-2), ["setObfuscatedAccountId account-1", "purchase " + case[1]],
			"the player's own account token, before the screen opens")
		kit["plugin"].pay(case[1], "token-1")
		t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
		t.equal(JSON.parse_string(kit["http"].bodies[REDEEM]), {"shop_item_id": case[0], "provider": "google_play",
			"receipt": {"product_id": case[1], "purchase_token": "token-1"}})
		t.equal(kit["plugin"].count(case[2]), 0, "never finished before Flock delivered")
		t.check(not buying.is_done())
		kit["http"].release()
		var bought: FlockResult = await t.await_request(buying)
		t.check(bought.ok and bought.value.purchase_id == "pur-1", str(bought.error))
		await _quiet(t, kit)
		t.equal(kit["plugin"].calls.filter(func(call: String) -> bool: return call.contains("token-1")), [case[2] + " token-1"])
		t.equal([kit["completed"], kit["not_delivered"]], [[[case[0], "pur-1"]], []])
		_done(kit)

	t.test("an item switched off, or moved to another product, since the game read it")
	var kit := _kit(t, [_delivered()])
	await _start(t, kit)
	kit["http"].routes[SHOP] = [{"text": _shop([_item("gems", "currency_pack", "potion")])}]
	var moved := await _buying(t, kit)
	t.equal(kit["plugin"].calls[-1], "purchase potion", "what the dashboard says now")
	kit["plugin"].pay("potion", "token-1")
	t.check((await t.await_request(moved)).ok)
	kit["http"].routes[SHOP] = [{"text": _NOT_FOR_SALE}]
	t.equal((await t.await_request(kit["shop"].purchase("gems"))).error_code(), FlockError.SHOP_ITEM_NOT_FOR_SALE)
	t.equal(kit["plugin"].count("purchase "), 1, "no payment screen for an item no longer sold")
	_done(kit)

	t.test("bought before the start finished, it waits for Google instead of failing")
	kit = _kit(t, [_delivered()])
	kit["store"].start()
	var early := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(early)).ok)
	_done(kit)

	t.test("a product added to Google Play since the start is asked for again")
	kit = _kit(t, [_delivered()])
	kit["plugin"].prices.erase("gems_100")
	await _start(t, kit)
	kit["plugin"].prices["gems_100"] = "SAR 4.59"
	var added := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(added)).ok)
	_done(kit)

	t.test("an item for game currency is still bought from the wallet")
	kit = _kit(t, [], [], {Shop.TRANSACTION: [Screen.BOUGHT]})
	kit["http"].routes = {Shop.TRANSACTION: [Screen.BOUGHT]}.merged(kit["http"].routes)
	await _start(t, kit)
	t.check((await t.await_request(kit["shop"].purchase("hat"))).ok)
	t.equal(kit["plugin"].count("purchase "), 0)
	_done(kit)


## The store purchases this kit's analytics keeps, as the server would get them.
func _recorded(kit: Dictionary) -> Array:
	return kit["shop"]._analytics._spool.take(FlockSpooledEvent.KIND_EVENT, 1000).filter(
		func(entry: FlockSpooledEvent) -> bool: return entry.body.event_name == "store_purchase").map(
		func(entry: FlockSpooledEvent) -> Array: return [entry.body.event_category, entry.body.player_id,
			entry.body.properties.outcome, entry.body.properties.store, entry.body.properties.item_id,
			entry.body.properties.product_id])


func _with_analytics(kit: Dictionary, config: FlockConfig = FlockConfig.new()) -> void:
	config.analytics_heartbeat_interval_seconds = 0.0
	config.analytics_event_buffer_flush_interval_seconds = 0.0
	kit["shop"]._analytics = FlockAnalyticsProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"], config,
		FlockEventSpool.new(kit["cache"], "google-play-test", 100), FlockConsentStore.new(kit["cache"], false),
		FlockTerminationTracker.new(kit["cache"], "google-play-test", 6001), null)


func _analytics(t) -> void:
	t.section("Google Play — the store_purchase event")
	var kit := _kit(t, [_delivered()])
	_with_analytics(kit)
	await _start(t, kit)
	t.test("closed, failed and pending are recorded; a paid one is the server's")
	for code in [1, 12]:
		var refused := await _buying(t, kit)
		kit["plugin"].refuse(code)
		await t.await_request(refused)
	var pending := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1", 2)
	await t.await_request(pending)
	var bought := await _buying(t, kit, "potion")
	kit["plugin"].pay("potion", "token-2")
	t.check((await t.await_request(bought)).ok)
	t.equal(_recorded(kit), ["cancelled", "failed", "deferred"].map(func(outcome: String) -> Array:
		return ["store", "p-1", outcome, "google_play", "gems", "gems_100"]))

	t.test("a screen that never opened, or whose player left, is not recorded")
	kit["plugin"].opens = 6
	await t.await_request(kit["shop"].purchase("gems"))
	kit["plugin"].opens = 0
	var left := await _buying(t, kit)
	_leave(kit)
	kit["plugin"].refuse(1)
	await t.await_request(left)
	await _quiet(t, kit)
	t.equal(_recorded(kit).size(), 3)
	_leave(kit, "p-1")

	t.test("nor one after consent was withdrawn, or with the SDK's own events off")
	kit["shop"]._analytics.withdraw_consent()
	var unasked := await _buying(t, kit)
	kit["plugin"].refuse(1)
	await t.await_request(unasked)
	t.equal(_recorded(kit).size(), 3, "only the three from before")
	_done(kit)
	kit = _kit(t, [])
	var off := FlockConfig.new()
	off.analytics_send_default_events = false
	_with_analytics(kit, off)
	await _start(t, kit)
	var quiet := await _buying(t, kit)
	kit["plugin"].refuse(1)
	await t.await_request(quiet)
	t.equal(_recorded(kit).size(), 0)
	_done(kit)


func _not_bought(t) -> void:
	t.section("Google Play — nothing bought")
	# What Google answered, the code the game gets, whether it may still be paid.
	for case in [[1, FlockError.CANCELLED, false], [4, FlockError.PRODUCT_NOT_IN_STORE, false],
			[7, FlockError.ITEM_ALREADY_OWNED, false], [2, FlockError.STORE_NOT_AVAILABLE, false],
			[3, FlockError.STORE_NOT_AVAILABLE, false], [6, FlockError.STORE_NOT_AVAILABLE, true],
			[12, FlockError.STORE_NOT_AVAILABLE, true], [-1, FlockError.STORE_NOT_AVAILABLE, true]]:
		t.test("Google's answer %d after the screen opened" % [case[0]])
		var kit := _kit(t, [_delivered()])
		await _start(t, kit)
		var buying := await _buying(t, kit)
		kit["plugin"].refuse(case[0])
		var ended: FlockResult = await t.await_request(buying)
		t.equal([ended.error_code(), ended.error.outcome_unknown], [case[1], case[2]])
		t.check(not ended.error.hint().is_empty())
		t.equal(kit["http"].count(REDEEM), 0)

		t.test("... and the next purchase opens the screen again")
		var again := await _buying(t, kit)
		kit["plugin"].pay("gems_100", "token-1")
		t.check((await t.await_request(again)).ok)
		_done(kit)

	t.test("a screen that never opened cannot have been paid")
	var kit := _kit(t, [])
	await _start(t, kit)
	kit["plugin"].opens = 6
	var unopened: FlockResult = await t.await_request(kit["shop"].purchase("gems"))
	t.equal([unopened.error_code(), unopened.error.outcome_unknown], [FlockError.STORE_NOT_AVAILABLE, false])
	_done(kit)

	t.test("already owned: a purchase never delivered is delivered now, and reported")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var owned := await _buying(t, kit)
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-old"))
	kit["plugin"].refuse(7)
	t.equal((await t.await_request(owned)).error_code(), FlockError.ITEM_ALREADY_OWNED)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.check(kit["plugin"].calls.has("consumePurchase token-old"))
	_done(kit)

	t.test("pending is a failure that hands nothing over, and is reported once paid")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var waiting := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1", 2)
	var pending: FlockResult = await t.await_request(waiting)
	t.equal([pending.ok, pending.error_code()], [false, FlockError.PAYMENT_PENDING])
	kit["store"]._on_resumed(5.0)
	await _quiet(t, kit)
	t.equal([kit["http"].count(REDEEM), kit["completed"].size()], [0, 0], "never sent before it is paid")
	kit["plugin"].pay("gems_100", "token-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	_done(kit)

	t.test("paid while the game was in the background, it is found when the game comes back")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	kit["store"]._on_resumed(5.0)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	_done(kit)

	t.test("an item with no Google Play product, or one Google does not have, opens no screen")
	kit = _kit(t, [], [_item("bare", "standard", ""), _item("typo", "standard", "swrod")])
	await _start(t, kit)
	for item in ["bare", "typo"]:
		var refused: FlockResult = await t.await_request(kit["shop"].purchase(item))
		t.equal(refused.error_code(), FlockError.PRODUCT_NOT_IN_STORE)
		t.check(refused.error.hint().contains("Store product IDs"), refused.error.hint())
	t.equal(kit["plugin"].count("purchase "), 0)
	_done(kit)

	t.test("one Google does not have does not stop the next item from being bought")
	kit = _kit(t, [_delivered()], [_item("gems", "currency_pack", "gems_100"), _item("typo", "standard", "swrod")])
	await _start(t, kit)
	await t.await_request(kit["shop"].purchase("typo"))
	var fine := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(fine)).ok)
	_done(kit)

	t.test("a kind of item this version does not know is not sold, and says so")
	kit = _kit(t, [], [_item("pass", "season_pass", "gems_100")])
	await _start(t, kit)
	var not_sold: FlockResult = await t.await_request(kit["shop"].purchase("pass"))
	t.equal(not_sold.error_code(), FlockError.PRODUCT_NOT_IN_STORE)
	t.check(not_sold.error.hint().contains("Update the SDK"), not_sold.error.hint())
	_done(kit)

	t.test("moved to a game currency since the game read it: no real money is taken")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	kit["http"].routes[SHOP] = [{"text": _shop([_item("gems", "currency_pack", "gems_100", false)])}]
	t.equal((await t.await_request(kit["shop"].purchase("gems"))).error_code(), FlockError.SHOP_NOT_A_REAL_CURRENCY_ITEM)

	t.test("the whole shop switched off: not for sale, and the shops are read again")
	kit["shop"].get_all()
	await _quiet(t, kit)
	kit["http"].routes[SHOP] = [{"status": 404, "text": '{"detail":{"code":"shop.shop_not_found","message":"gone"}}'}]
	t.equal((await t.await_request(kit["shop"].purchase("gems"))).error_code(), FlockError.SHOP_ITEM_NOT_FOR_SALE)
	t.check(kit["shop"]._pages.is_empty())
	t.equal(kit["plugin"].count("purchase "), 0)
	_done(kit)

	t.test("an answer that names no purchase ends the call as maybe paid")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var nameless := await _buying(t, kit)
	kit["plugin"].refuse(0)
	var maybe: FlockResult = await t.await_request(nameless)
	t.check(not maybe.ok and maybe.error.outcome_unknown)
	_done(kit)

	t.test("without the player's account token no screen opens")
	kit = _kit(t, [], [], {TOKEN: [_NO_CONNECTION]})
	await _start(t, kit)
	t.check(not (await t.await_request(kit["shop"].purchase("gems"))).ok)
	t.equal(kit["plugin"].count("purchase "), 0, "nobody could tell whose purchase it is")
	_done(kit)


func _one_at_a_time(t) -> void:
	t.section("Google Play — one payment screen at a time")
	t.test("a second purchase is refused while one is open, of any item")
	var kit := _kit(t, [_delivered()])
	await _start(t, kit)
	var first := await _buying(t, kit)
	t.equal((await t.await_request(kit["shop"].purchase("sword"))).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["plugin"].count("purchase "), 1)

	t.test("... still so once the game cancelled the first, whose screen is open; paid, it is delivered and reported")
	first.cancel()
	t.check(first.result.error.outcome_unknown)
	t.equal((await t.await_request(kit["shop"].purchase("sword"))).error_code(), FlockError.INVALID_ARGUMENT)
	kit["plugin"].pay("gems_100", "token-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	var next := await _buying(t, kit, "sword")
	kit["plugin"].refuse(1)
	t.equal((await t.await_request(next)).error_code(), FlockError.CANCELLED)
	_done(kit)

	t.test("cancelled before the screen opened, it never opens, and the next purchase goes ahead")
	kit = _kit(t, [_delivered()], [], {TOKEN: [{"text": '{"account_token":"account-1"}', "held": true}]})
	await _start(t, kit)
	var early: FlockRequest = kit["shop"].purchase("gems")
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	early.cancel()
	t.check(not early.result.error.outcome_unknown)
	kit["http"].release()
	await _quiet(t, kit)
	t.equal(kit["plugin"].count("purchase "), 0)
	kit["plugin"].refuse(1)
	var after := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(after)).ok)
	_done(kit)

	t.test("Google's answer to the payment screen got lost: found paid when the game is back, the purchase ends")
	kit = _kit(t, [_delivered(), _delivered("pur-2")])
	await _start(t, kit)
	var unanswered := await _buying(t, kit)
	kit["plugin"].purchases.assign([FakePlugin.bought("the_games_own", "token-own"), FakePlugin.bought("gems_100", "token-1")])
	kit["store"]._on_resumed(1.0)
	var found: FlockResult = await t.await_request(unanswered)
	t.check(found.ok, str(found.error))
	await _quiet(t, kit)
	t.equal([kit["completed"], _redeemed(kit)], [[["gems", "pur-1"]], ["token-1"]])

	t.test("... the next purchase opens, and the answer coming after all delivers and reports nothing twice")
	var following := await _buying(t, kit, "sword")
	kit["plugin"].on_purchase_updated.emit({"response_code": 0, "debug_message": "",
		"purchases": [FakePlugin.bought("gems_100", "token-1")]})
	await _quiet(t, kit)
	t.equal([kit["completed"].size(), _redeemed(kit)], [1, ["token-1"]])

	t.test("... and one of another product, found then, does not end it")
	kit["plugin"].purchases.assign([FakePlugin.bought("potion", "token-2")])
	kit["store"]._on_resumed(1.0)
	await _quiet(t, kit)
	t.check(not following.is_done())
	t.equal(kit["completed"].size(), 2)

	t.test("... a payment still to come, found that way, ends it as pending")
	kit["plugin"].purchases.assign([FakePlugin.bought("sword", "token-3", 2)])
	kit["store"]._on_resumed(1.0)
	t.equal((await t.await_request(following)).error_code(), FlockError.PAYMENT_PENDING)
	await _buying(t, kit, "potion")
	_done(kit)

	t.test("... one paid before this screen opened, sent once already or finished, does not end it")
	kit = _kit(t, [{"status": 503, "text": "{}"}, _delivered()])
	await _start(t, kit)
	var earlier := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check(not (await t.await_request(earlier)).ok)
	var newer := await _buying(t, kit)
	kit["store"]._on_resumed(1.0)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.check(not newer.is_done())
	kit["plugin"].refuse(1)
	t.equal((await t.await_request(newer)).error_code(), FlockError.CANCELLED)
	kit["plugin"].purchases.assign([FakePlugin.bought("sword", "token-2", 1, true)])
	var owned_already := await _buying(t, kit, "sword")
	t.check((await t.await_request(kit["store"].restore())).ok)
	t.check(not owned_already.is_done())
	_done(kit)

	t.test("... nor does one found for another player")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var first_players := await _buying(t, kit)
	_screen._sign_in_as(kit, "p-2")
	kit["plugin"].purchases.assign([FakePlugin.bought("gems_100", "token-1")])
	kit["store"]._on_resumed(1.0)
	await _quiet(t, kit)
	var ended: FlockResult = await t.await_request(first_players)
	t.equal([ended.error_code(), ended.error != null and ended.error.outcome_unknown], [FlockError.CANCELLED, true])
	await _buying(t, kit, "sword")
	_done(kit)

	t.test("... and Google's late answer for one already found does not end the next purchase, delivered or on its way")
	for on_its_way in [false, true]:
		var answer := _delivered()
		answer["held"] = on_its_way
		kit = _kit(t, [answer, _delivered("pur-2")])
		await _start(t, kit)
		var paid := await _buying(t, kit)
		kit["plugin"].purchases.assign([FakePlugin.bought("gems_100", "token-1")])
		kit["store"]._on_resumed(1.0)
		await _quiet(t, kit)
		t.equal(paid.is_done(), not on_its_way)
		var not_paid := await _buying(t, kit)
		kit["plugin"].on_purchase_updated.emit({"response_code": 0, "debug_message": "",
			"purchases": [FakePlugin.bought("gems_100", "token-1")]})
		await _quiet(t, kit)
		t.check(not not_paid.is_done())
		kit["http"].release()
		t.check((await t.await_request(paid)).ok)
		kit["plugin"].pay("gems_100", "token-2")
		t.equal((await t.await_request(not_paid)).value.purchase_id, "pur-2")
		_done(kit)

	t.test("the game's own product, bought while Flock's screen is open, answers nothing here")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var ours := await _buying(t, kit)
	kit["plugin"].pay("the_games_own", "token-own")
	await _quiet(t, kit)
	t.check(not ours.is_done())
	t.equal([kit["http"].count(REDEEM), kit["plugin"].count("consumePurchase")], [0, 0], "nor is it sent or used up")
	kit["plugin"].pay("gems_100", "token-1")
	t.check((await t.await_request(ours)).ok)

	t.test("... and its product query, which the plugin then sells alone, does not stop the next purchase")
	kit["plugin"].queryProductDetails(PackedStringArray(["the_games_own"]), "inapp")
	await _quiet(t, kit)
	t.equal(kit["store"].get_price_text(kit["shop"]._items_by_id["gems"]), "SAR 4.59")
	var after_theirs := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-2")
	t.check((await t.await_request(after_theirs)).ok)
	_done(kit)


# ── Paid and not delivered ───────────────────────────────────────────────────

func _not_delivered(t) -> void:
	t.section("Google Play — paid, and Flock did not deliver")
	t.test("a refusal answers the call, is reported once, and leaves the purchase unfinished")
	var kit := _kit(t, [_INVALID])
	await _start(t, kit)
	var buying := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	var refused: FlockResult = await t.await_request(buying)
	t.equal([refused.error_code(), refused.error.outcome_unknown], [FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, true])
	await _quiet(t, kit)
	t.equal([kit["completed"].size(), kit["not_delivered"].size(), kit["plugin"].count("consumePurchase")], [0, 1, 0])
	var undelivered: FlockUndeliveredPurchase = kit["not_delivered"][0]
	t.equal([undelivered.item.id, undelivered.product_id, undelivered.error.code],
		["gems", "gems_100", FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID])

	t.test("... its fix keeps the server's reason, and says not to redeem it by hand")
	t.check(undelivered.error.hint().begins_with("The store did not confirm this purchase"), undelivered.error.hint())
	t.check(undelivered.error.hint().contains("do not redeem or consume it"), undelivered.error.hint())

	t.test("... coming back to the game does not send it again, the player's next sign-in does")
	kit["store"]._on_resumed(5.0)
	await _quiet(t, kit)
	t.equal(kit["http"].count(REDEEM), 1)
	kit["http"].routes[REDEEM] = [_delivered()]
	_leave(kit)
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.check(kit["plugin"].calls.has("consumePurchase token-1"))
	_done(kit)

	t.test("a store that was down for a moment: sent again by itself, reported as not delivered once")
	kit = _kit(t, [_STORE_DOWN, _STORE_DOWN, _STORE_DOWN, _delivered()])
	await _start(t, kit)
	kit["store"]._google_play._try_again_seconds = 0.02
	var down := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check(not (await t.await_request(down)).ok)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.equal([kit["not_delivered"].size(), _redeemed(kit).size()], [1, 4])
	_done(kit)


	t.test("already owned: one refused earlier is sent once more, as the player asked for the item again")
	kit = _kit(t, [_INVALID, _delivered()])
	await _start(t, kit)
	var first := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	await t.await_request(first)
	var second := await _buying(t, kit)
	kit["plugin"].refuse(7)
	await t.await_request(second)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	_done(kit)

	# The server acknowledges a purchase to Google before its answer arrives, so Google lists it as finished.
	for lost in ["the answer", "the player", "the game"]:
		t.test("a one-time item whose delivery lost %s is sent again and reported once" % [lost])
		kit = _kit(t, [Screen.NO_ANSWER if lost == "the answer" else _delivered().merged({"held": true}), _delivered()])
		await _start(t, kit)
		kit["store"]._google_play._try_again_seconds = 0.02
		var losing := await _buying(t, kit, "sword")
		var plugin: FakePlugin = kit["plugin"]
		plugin.pay("sword", "token-1")
		plugin.purchases[0].is_acknowledged = true
		if lost != "the answer":
			t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
		if lost == "the player":
			_leave(kit)
			kit["http"].release()
			await t.await_request(losing)
			_leave(kit, "p-1")
		elif lost == "the game":
			kit["store"].stop()
			_new_plugin(kit)
			kit["plugin"].purchases = plugin.purchases
			plugin.free()
			kit["store"].start()
		t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1), "never reported")
		kit["store"]._on_resumed(5.0)
		await _quiet(t, kit)
		t.equal([_redeemed(kit).size(), kit["completed"].size()], [2, 1])
		_done(kit)

	t.test("a one-time item delivered and reported is not sent again at the next launch")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var once := await _buying(t, kit, "sword")
	kit["plugin"].pay("sword", "token-1")
	t.check((await t.await_request(once)).ok)
	kit["store"].stop()
	var held: Array[Dictionary] = kit["plugin"].purchases
	kit["plugin"].free()
	_new_plugin(kit)
	kit["plugin"].purchases = held
	await _start(t, kit)
	t.equal([held.size(), _redeemed(kit).size(), kit["completed"].size()], [1, 1, 1])
	_done(kit)

	t.test("made a one-time item since the start: a delivery sent again never uses it up")
	kit = _kit(t, [_STORE_DOWN, _delivered()], [_item("sword", "consumable", "sword")])
	await _start(t, kit)
	kit["store"]._google_play._try_again_seconds = 0.02
	kit["http"].routes[SHOP] = [{"text": _shop([_item("sword", "standard", "sword")])}]
	var changed := await _buying(t, kit, "sword")
	kit["plugin"].pay("sword", "token-1")
	await t.await_request(changed)
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.equal([kit["plugin"].count("consumePurchase"), kit["plugin"].count("acknowledgePurchase")], [0, 1])
	_done(kit)

	for restarted in [false, true]:
		t.test("its product moved to another item: sent again as the item that was bought, restarted %s" % [restarted])
		var pearls := _item("pearls", "currency_pack", "gems_100")
		kit = _kit(t, [_STORE_DOWN, _delivered()], [], {"/v1/shop_item/pearls": [{"text": pearls}]})
		await _start(t, kit)
		var moved := await _buying(t, kit)
		kit["plugin"].pay("gems_100", "token-1")
		await t.await_request(moved)
		if restarted:
			kit["store"].stop()
			var unfinished: Array[Dictionary] = kit["plugin"].purchases
			kit["plugin"].free()
			_new_plugin(kit)
			kit["plugin"].purchases = unfinished
			kit["shop"].clear_cache()
			kit["http"].routes[LIST] = [{"text": '{"items":[%s],"total":1,"page":1,"limit":100}' % [_shop([pearls])]}]
			await _start(t, kit)
		else:
			kit["store"]._google_play._learn_item(FlockShopItem.from_dict(JSON.parse_string(pearls)))
			kit["store"]._on_resumed(5.0)
		t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
		t.equal(kit["completed"], [["gems", "pur-1"]])
		_done(kit)

	t.test("already owned tries a refused one again, but reports it once a sign-in")
	kit = _kit(t, [_INVALID])
	await _start(t, kit)
	for time in 3:
		var tried := await _buying(t, kit)
		if time == 0:
			kit["plugin"].pay("gems_100", "token-1")
		else:
			kit["plugin"].refuse(7)
		await t.await_request(tried)
		await _quiet(t, kit)
	t.equal([_redeemed(kit).size(), kit["not_delivered"].size()], [3, 1])
	_done(kit)

	t.test("no fix tells the game to redeem what Flock sends again, nor promises that for a restore")
	for answer: Dictionary in [_STORE_DOWN, _INVALID, _OTHERS,
			{"status": 400, "text": '{"detail":{"code":"payment_provider.receipt_pending","message":"said the server"}}'},
			{"status": 422, "text": '{"detail":{"code":"payment_provider.receipt_product_mismatch","message":"said the server"}}'}]:
		kit = _kit(t, [answer])
		await _start(t, kit)
		var told := await _buying(t, kit)
		kit["plugin"].pay("gems_100", "token-1")
		var fix: String = (await t.await_request(told)).error.hint()
		t.check(not fix.contains("Flock.shop.redeem_") and fix.contains("sends it again by itself"), fix)
		kit["plugin"].purchases.assign([FakePlugin.bought("sword", "owned", 1, true)])
		fix = (await t.await_request(kit["store"].restore())).value.not_delivered[0].error.hint()
		t.check(not fix.contains("by itself") and fix.contains("`Flock.store.restore()` again"), fix)
		_done(kit)

	t.test("stopped while an item no longer sold is read: nothing is sent")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	kit["store"].stop()
	kit["plugin"].free()
	_new_plugin(kit)
	kit["shop"].clear_cache()
	kit["http"].routes[LIST] = [{"text": '{"items":[%s],"total":1,"page":1,"limit":100}' % [_shop([_item("sword", "standard", "sword")])]}]
	kit["http"].routes["/v1/shop_item/gems"] = [{"text": _item("gems", "currency_pack", "gems_100"), "held": true}]
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	kit["store"].start()
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	kit["store"].stop()
	kit["http"].release()
	await _quiet(t, kit)
	t.equal(kit["http"].count(REDEEM), 0)
	_done(kit)

	t.test("the result says it was paid")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var paid := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.equal((await t.await_request(paid)).value.status, FlockPlayerPurchase.STATUS_PAID)
	_done(kit)

	t.test("refunded before it was delivered: finished, and handed to nobody")
	kit = _kit(t, [{"text": '{"purchase_id":"pur-1","status":"refunded","granted":[]}'}])
	await _start(t, kit)
	var refunded := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.equal((await t.await_request(refunded)).error_code(), FlockError.PAYMENT_DECLINED)
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "owned", 1, true))
	var brought: FlockResult = await t.await_request(kit["store"].restore())
	await _quiet(t, kit)
	t.equal([brought.value.restored.size(), brought.value.not_delivered.size(), kit["completed"].size(),
		kit["not_delivered"].size(), kit["plugin"].count("consumePurchase")], [0, 0, 0, 0, 1])
	_done(kit)


func _unfinished(t) -> void:
	t.section("Google Play — left by an earlier launch")
	t.test("a paid one is delivered at the start; pending, finished and the game's own are left alone")
	var kit := _kit(t, [_delivered()])
	kit["plugin"].purchases.append_array([FakePlugin.bought("gems_100", "paid"), FakePlugin.bought("potion", "pending", 2),
		FakePlugin.bought("sword", "finished", 1, true), FakePlugin.bought("the_games_own", "own")])
	await _start(t, kit)
	t.equal([_redeemed(kit), kit["completed"]], [["paid"], [["gems", "pur-1"]]])

	t.test("acknowledged and not consumed, an item bought again and again is still sent")
	kit["plugin"].purchases.append(FakePlugin.bought("potion", "half-done", 1, true))
	kit["store"]._on_resumed(5.0)
	t.check(await _until(t, func() -> bool: return kit["plugin"].calls.has("consumePurchase half-done")))
	_done(kit)

	t.test("one Google lists again though Flock delivered it is finished again, not reported again")
	kit = _kit(t, [_delivered()])
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	await _start(t, kit)
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	kit["store"]._on_resumed(5.0)
	await _quiet(t, kit)
	t.equal([_redeemed(kit).size(), kit["completed"].size(), kit["plugin"].count("consumePurchase")], [1, 1, 2])
	_done(kit)

	t.test("an item taken out of the shop since is still delivered to the player who paid")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	kit["store"].stop()
	kit["plugin"].free()
	kit["http"].routes[LIST] = [{"text": '{"items":[],"total":0,"page":1,"limit":100}'}]
	kit["shop"].clear_cache()
	_new_plugin(kit)
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	await _start(t, kit)
	t.equal(kit["completed"], [["gems", "pur-1"]])
	t.check(kit["plugin"].calls.has("consumePurchase token-1"))

	t.test("... and a one-time one is restored as often as the player asks, never used up")
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "owned", 1, true))
	for time in 2:
		var back: FlockResult = await t.await_request(kit["store"].restore())
		t.equal(back.value.restored.map(func(item: FlockShopItem) -> String: return item.id if item != null else "none"), ["sword"])
	t.check(not kit["plugin"].calls.has("consumePurchase owned"))
	_done(kit)

	t.test("an item added since the start, bought, then taken out, is still known at the next launch")
	kit = _kit(t, [_delivered()], [_item("sword", "standard", "sword")])
	await _start(t, kit)
	kit["http"].routes["/v1/shop_item/potion"] = [{"text": _item("potion", "consumable", "potion")}]
	kit["http"].routes[SHOP] = [{"text": _shop([_item("potion", "consumable", "potion")])}]
	await _buying(t, kit, "potion")
	kit["store"].stop()
	kit["plugin"].free()
	_new_plugin(kit)
	kit["plugin"].purchases.append(FakePlugin.bought("potion", "token-1"))
	await _start(t, kit)
	t.equal(kit["completed"], [["potion", "pur-1"]])
	_done(kit)

	t.test("a product two items sell is not guessed at")
	kit = _kit(t, [_delivered()], [_item("gems", "currency_pack", "gems_100"), _item("copy", "currency_pack", "gems_100")])
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	await _start(t, kit)
	t.equal([kit["http"].count(REDEEM), kit["not_delivered"].size(), kit["plugin"].count("consumePurchase")], [0, 1, 0])
	t.check(kit["not_delivered"][0].item == null and kit["not_delivered"][0].error.hint().contains("its own"))

	t.test("... but bought now, it is the item the player chose")
	kit["plugin"].purchases.clear()
	var chosen := await _buying(t, kit, "copy")
	kit["plugin"].pay("gems_100", "token-2")
	t.check((await t.await_request(chosen)).ok)
	t.equal(JSON.parse_string(kit["http"].bodies[REDEEM]).shop_item_id, "copy")
	_done(kit)


# ── Players ──────────────────────────────────────────────────────────────────

func _players(t) -> void:
	t.section("Google Play — the player signs out or changes")
	t.test("signed out with the screen open: the call ends, and a payment waits for the buyer")
	var kit := _kit(t, [_delivered()])
	await _start(t, kit)
	var buying := await _buying(t, kit)
	_leave(kit)
	var ended: FlockResult = await t.await_request(buying)
	t.equal([ended.error_code(), ended.error != null and ended.error.outcome_unknown], [FlockError.CANCELLED, true])
	kit["plugin"].pay("gems_100", "token-1")
	await _quiet(t, kit)
	t.equal([kit["http"].count(REDEEM), kit["not_delivered"].size()], [0, 0], "nobody is signed in to deliver it to")
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	_done(kit)

	t.test("a one-time item another player bought, whose answer was lost, is not sent for the next player")
	kit = _kit(t, [Screen.NO_ANSWER, _OTHERS])
	await _start(t, kit)
	var theirs := await _buying(t, kit, "sword")
	kit["plugin"].pay("sword", "token-1")
	kit["plugin"].purchases[0].is_acknowledged = true
	await t.await_request(theirs)
	for time in 2:
		_leave(kit)
		_leave(kit, "p-2")
		await _quiet(t, kit)
	t.equal([_redeemed(kit).size(), kit["not_delivered"].size()], [1, 1], "only the buyer's own")
	kit["http"].routes[REDEEM] = [_delivered()]
	_leave(kit)
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1), "its buyer hears of it")
	_done(kit)

	t.test("... nor is one this player was refused, once it is acknowledged for its buyer")
	kit = _kit(t, [_OTHERS], [], {}, false)
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "token-1"))
	await _start(t, kit)
	for time in 2:
		_leave(kit, "p-2")
		await _quiet(t, kit)
		_leave(kit)
		kit["plugin"].purchases[0].is_acknowledged = true
	t.equal([_redeemed(kit).size(), kit["not_delivered"].size()], [1, 1])
	_done(kit)

	t.test("paid and signed out at the same moment: the call still ends")
	kit = _kit(t, [_delivered()])
	await _start(t, kit)
	var both := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	kit["session"].clear()
	var together: FlockResult = await t.await_request(both)
	t.equal([together.error_code(), together.error.outcome_unknown], [FlockError.CANCELLED, true])
	_done(kit)

	t.test("signed out while Flock delivers: nothing is finished or reported until the buyer is back")
	kit = _kit(t, [_delivered().merged({"held": true}), _delivered()])
	await _start(t, kit)
	var cut := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	_leave(kit)
	kit["http"].release()
	t.equal((await t.await_request(cut)).error_code(), FlockError.CANCELLED)
	await _quiet(t, kit)
	t.equal([kit["plugin"].count("consumePurchase"), kit["completed"].size(), kit["not_delivered"].size()], [0, 0, 0])
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.equal(kit["plugin"].count("consumePurchase"), 1)
	_done(kit)

	t.test("another player's purchase is refused to this one, and delivered when its buyer signs in")
	kit = _kit(t, [_OTHERS, _delivered()], [], {}, false)
	kit["plugin"].purchases.append(FakePlugin.bought("gems_100", "token-1"))
	await _start(t, kit)
	kit["plugin"].pay("gems_100", "token-1")
	await _quiet(t, kit)
	t.equal([kit["http"].count(REDEEM), kit["not_delivered"].size()], [0, 0], "nobody is signed in yet")
	_leave(kit, "p-2")
	t.check(await _until(t, func() -> bool: return kit["not_delivered"].size() == 1))
	await _quiet(t, kit)
	t.equal(kit["plugin"].count("consumePurchase"), 0)
	_leave(kit, "p-1")
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.equal(kit["http"].bearers[-1], "token-p-1")
	_done(kit)

	t.test("changed before the screen opened: it never opens for the next player")
	kit = _kit(t, [], [], {TOKEN: [{"text": '{"account_token":"account-1"}', "held": true}]})
	await _start(t, kit)
	var early: FlockRequest = kit["shop"].purchase("gems")
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	_leave(kit, "p-2")
	kit["http"].release()
	t.equal((await t.await_request(early)).error_code(), FlockError.CANCELLED)
	t.equal(kit["plugin"].count("purchase "), 0)
	_done(kit)


# ── Restoring and checking ───────────────────────────────────────────────────

func _restoring(t) -> void:
	t.section("Google Play — restoring purchases")
	t.test("a one-time item owned from before comes back, and no event reports it")
	var kit := _kit(t, [_delivered()])
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "owned", 1, true))
	await _start(t, kit)
	var restored: FlockResult = await t.await_request(kit["store"].restore())
	t.equal(restored.value.restored.map(func(item: FlockShopItem) -> String: return item.id), ["sword"])
	t.equal([restored.value.not_delivered.size(), kit["completed"].size(), kit["plugin"].count("acknowledgePurchase")], [0, 0, 0])

	t.test("an unfinished one is delivered, reported by the event, and not listed as restored")
	kit["plugin"].purchases = [FakePlugin.bought("gems_100", "token-1")] as Array[Dictionary]
	restored = await t.await_request(kit["store"].restore())
	await _quiet(t, kit)
	t.equal([restored.value.restored.size(), kit["completed"]], [0, [["gems", "pur-1"]]])
	_done(kit)

	t.test("one bought on another Flock account is listed as not delivered")
	kit = _kit(t, [_OTHERS])
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "owned", 1, true))
	await _start(t, kit)
	restored = await t.await_request(kit["store"].restore())
	t.equal([restored.value.restored.size(), restored.value.not_delivered[0].product_id, kit["not_delivered"].size()], [0, "sword", 0])

	t.test("the player who restores an item another one restored is asked about anew")
	kit["http"].routes[REDEEM] = [_delivered(), _OTHERS]
	t.equal((await t.await_request(kit["store"].restore())).value.restored.size(), 1)
	_leave(kit, "p-2")
	await _quiet(t, kit)
	restored = await t.await_request(kit["store"].restore())
	t.equal([restored.value.restored.size(), restored.value.not_delivered.size()], [0, 1])

	t.test("Google not answering, a sign-out and nobody signed in fail it")
	kit["plugin"].list_code = 12
	t.equal((await t.await_request(kit["store"].restore())).error_code(), FlockError.STORE_NOT_AVAILABLE)
	kit["plugin"].list_code = 0
	kit["http"].routes[REDEEM] = [_delivered().merged({"held": true})]
	var leaving: FlockRequest = kit["store"].restore()
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	_leave(kit)
	kit["http"].release()
	t.equal((await t.await_request(leaving)).error_code(), FlockError.CANCELLED)
	t.check(not (await t.await_request(kit["store"].restore())).ok)
	_done(kit)


func _checking(t) -> void:
	t.section("Google Play — checking the setup")
	var items := [_item("gems", "currency_pack", "gems_100"), _item("typo", "standard", "swrod"),
		_item("bare", "standard", ""), _item("hat", "standard", "", false)]
	t.test("what is missing is listed, and a made-up purchase refused as unknown means the keys work")
	var kit := _kit(t, [_INVALID], items)
	await _start(t, kit)
	var check: FlockStoreSetupCheck = (await t.await_request(kit["store"].check_setup())).value
	t.equal([check.not_found_in_store.map(func(item: FlockShopItem) -> String: return item.id),
		check.missing_product_id.map(func(item: FlockShopItem) -> String: return item.id)], [["typo"], ["bare"]])
	t.check(check.server_can_check_purchases and check.server_problem == null and check.not_checked.is_empty())
	t.check(not check.is_ready())
	await _quiet(t, kit)
	t.equal([kit["completed"].size(), kit["not_delivered"].size()], [0, 0])

	t.test("checked again after the dashboard was corrected, it reads what the dashboard says now")
	kit["http"].routes[LIST] = [{"text": '{"items":[%s],"total":1,"page":1,"limit":100}' % [_shop([items[0]])]}]
	t.check((await t.await_request(kit["store"].check_setup())).value.is_ready())

	t.test("keys Google refuses, and a server that checks nothing, are a problem with its fix")
	for answer in [{"status": 400, "text": '{"detail":{"code":"payment_provider.store_credentials_rejected","message":"no"}}'}, _delivered()]:
		kit["http"].routes[REDEEM] = [answer]
		check = (await t.await_request(kit["store"].check_setup())).value
		t.check(not check.server_can_check_purchases and not check.is_ready())
		t.check(check.server_problem != null and not check.server_problem.hint().is_empty())
	_done(kit)

	t.test("a server that fails is not told as a purchase to redeem")
	kit = _kit(t, [Screen.SERVER_DOWN], items)
	await _start(t, kit)
	check = (await t.await_request(kit["store"].check_setup())).value
	t.check(check.server_problem.hint().contains("Nothing was bought") and not check.server_problem.hint().contains("redeem"),
		check.server_problem.hint())
	_done(kit)

	t.test("with no product id anywhere it says what could not be checked")
	kit = _kit(t, [], [items[2]])
	await _start(t, kit)
	check = (await t.await_request(kit["store"].check_setup())).value
	t.check(check.not_checked.contains("Store product IDs") and not check.is_ready())
	t.equal(kit["http"].count(REDEEM), 0)
	_done(kit)


# ── Stopping ─────────────────────────────────────────────────────────────────

func _stopping(t) -> void:
	t.section("Google Play — stopping the store")
	t.test("a waiting call ends, and a payment made meanwhile is delivered at the next start")
	var kit := _kit(t, [_delivered()])
	await _start(t, kit)
	var buying := await _buying(t, kit)
	kit["store"].stop()
	var ended: FlockResult = await t.await_request(buying)
	t.equal([ended.error_code(), ended.error != null and ended.error.outcome_unknown], [FlockError.CANCELLED, true])
	kit["plugin"].pay("gems_100", "token-1")
	await _quiet(t, kit)
	t.equal([kit["http"].count(REDEEM), kit["store"].is_started()], [0, false])
	await _start(t, kit)
	t.equal(kit["completed"].size(), 1)

	t.test("stopped while Flock delivers a restored item, the restore ends as cancelled")
	kit["plugin"].purchases.append(FakePlugin.bought("sword", "owned", 1, true))
	kit["http"].routes[REDEEM] = [_delivered().merged({"held": true}), _delivered()]
	var restoring: FlockRequest = kit["store"].restore()
	t.check(await _until(t, func() -> bool: return kit["http"].held.size() == 1))
	kit["store"].stop()
	kit["http"].release()
	t.equal((await t.await_request(restoring)).error_code(), FlockError.CANCELLED)
	kit["plugin"].purchases.clear()
	kit["http"].sent.clear()
	await _start(t, kit)

	t.test("nothing is heard twice after a second start")
	var again := await _buying(t, kit)
	kit["plugin"].pay("gems_100", "token-2")
	t.check((await t.await_request(again)).ok)
	await _quiet(t, kit)
	t.equal([_redeemed(kit), kit["completed"].size()], [["token-2"], 2])
	_done(kit)

	t.test("stopped while a try again waits, nothing more is asked")
	kit = _kit(t, [])
	kit["plugin"].connection_errors.append(3)
	var failing: FlockRequest = kit["store"].start()
	kit["store"]._google_play._try_again_seconds = 0.02
	await t.await_request(failing)
	kit["store"].stop()
	await t.wait(0.06)
	t.equal(kit["plugin"].count("startConnection"), 1)
	_done(kit)


func _client(t) -> void:
	t.section("Google Play — in the client")
	var client: Node = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	client.initialize(config)
	var plugin := FakePlugin.new()
	plugin.silent = true
	Engine.register_singleton(FlockGooglePlay.PLUGIN, plugin)
	client.store._platform = "Android"

	t.test("the shop buys through Google Play, and coming back to the game looks for purchases")
	client.store.start()
	t.equal(client.shop._buy_with_real_money, Callable(client.store._google_play, "buy"))
	t.check(client._lifecycle_pump.resumed.is_connected(client.store._on_resumed))
	t.check(client.store._google_play._cache != null, "without it, a removed item's purchase is not remembered")

	t.test("another token store reaches it")
	client.set_token_store(FlockTokenStore.new())
	t.check(client.store._google_play._session == client.shop._session)

	t.test("initialize() again leaves nothing listening to the plugin")
	client.initialize(config)
	t.equal(plugin.on_purchase_updated.get_connections().size(), 0)
	t.equal(client._lifecycle_pump.resumed.get_connections().filter(
		func(to: Dictionary) -> bool: return to.callable.get_object() is FlockStoreProvider).size(), 0)
	client.queue_free()
	await t.settle()
	Engine.unregister_singleton(FlockGooglePlay.PLUGIN)
	plugin.free()
