extends RefCounted

## Paying real money on a gateway's web page: what opens a checkout and how often, how each
## ending reaches the game, and what a sign-out, a stop or an earlier launch leaves behind.

const Shop := preload("res://tests/test_shop.gd")
const Screen := preload("res://tests/test_wallet_and_shop_screen.gd")

const CHECKOUT := "/v1/shop/checkout"
const PENDING := "/v1/shop/purchases?"
const PURCHASE := "/v1/shop/purchases/pur-1"
const PAGE := "https://pay.example.test/c/1"

const _ITEM := '{"id":"si-1","name":"100 Gems","status":"active","type":"currency_pack","shop_id":"shop-1",' \
	+ '"price":399,"currency":"SAR","is_real_money":true,"rewards":[],"store_skus":{},"data":{}}'
const _OPENED := {"text": '{"purchase_id":"pur-1","provider":"stripe","payment_url":"' + PAGE \
	+ '","expires_at":"2026-12-29T11:10:59.242368Z"}'}
const _NONE_OPEN := {"text": '{"items":[],"total":0,"page":1,"limit":100}'}
const _NOT_FOUND := {"status": 404, "text": '{"detail":{"code":"shop.purchase_not_found","message":"Purchase not found"}}'}

var _screen := Screen.new()


func run(t) -> void:
	_endpoints(t)
	_prices(t)
	await _steps(t)
	await _starting(t)
	await _bought(t)
	await _endings(t)
	await _reads_that_fail(t)
	await _refused_checkouts(t)
	await _never_twice(t)
	await _cancelled_and_stopped(t)
	await _sign_in_changes(t)
	await _found_again(t)
	await _wallet_items_untouched(t)
	await _client(t)
	Shop.new()._delete_tree(Screen.ROOT)
	Shop.new()._cleanup()


# ── Fixtures ─────────────────────────────────────────────────────────────────

func _row(status: String, id: String = "pur-1", provider: String = "stripe") -> String:
	return ('{"id":"%s","shop_item_id":"si-1","item_type":"currency_pack","status":"%s","price_amount":399,'
		+ '"price_currency":"SAR","settlement_method":"external","payment_provider":"%s",'
		+ '"granted":%s,"player_inventory_id":null,"created_at":"2026-12-29T10:10:59.242368Z",'
		+ '"settled_at":null,"refunded_at":null,"expires_at":"2026-12-29T11:10:59.242368Z"}') % [id, status, provider,
		'[{"type":"currency","code":"Gems","amount":100}]' if status == "paid" else "[]"]


func _read(status: String) -> Dictionary:
	return {"text": _row(status)}


func _list(rows: Array, total: int = -1) -> Dictionary:
	return {"text": '{"items":[%s],"total":%d,"page":1,"limit":100}' % [",".join(rows), rows.size() if total < 0 else total]}


func _refusal(status: int, code: String) -> Dictionary:
	return {"status": status, "text": '{"detail":{"code":"%s","message":"said the server"}}' % [code]}


## A started store over a recording transport. [code]pages[/code] holds the payment pages it opened,
## [code]completed[/code] what `purchase_completed` carried.
func _kit(t, purchase_reads: Array, more: Dictionary = {}, signed_in: bool = true, start: bool = true) -> Dictionary:
	var routes := {Shop.ITEM_ONE: [{"text": _ITEM}], CHECKOUT: [_OPENED], PENDING: [_NONE_OPEN], PURCHASE: purchase_reads}
	routes.merge(more, true)
	var kit: Dictionary = _screen._kit(t, routes, signed_in)
	kit["http"].max_attempts = 1
	kit["events"] = kit["shop"]._events
	kit["store"] = FlockStoreProvider.new(kit["http"], kit["session"], kit["events"], kit["shop"])
	kit["store"]._platform = "Windows"
	kit["store"]._seldom_seconds = 0.01
	var pages: Array = []
	var completed: Array = []
	kit["pages"] = pages
	kit["completed"] = completed
	kit["events"].purchase_completed.connect(func(item: FlockShopItem, purchase: FlockPurchaseResult) -> void:
		completed.append([item, purchase]))
	if start:
		kit["store"].start(_settings(pages))
	return kit


func _settings(pages: Array) -> FlockStoreSettings:
	var settings := FlockStoreSettings.new()
	settings.check_every_seconds = 0.01
	settings.open_payment_page = func(address: String) -> void: pages.append(address)
	return settings


## What [code]get_wallet()[/code] reads, without the item and purchase routes that come with it.
func _wallet_rows() -> Dictionary:
	var routes: Dictionary = _screen._wallet_routes()
	for mine in [Shop.ITEM_ONE, Shop.TRANSACTION]:
		routes.erase(mine)
	return routes


## Waits until [param condition] holds, at most two seconds.
func _until(t, condition: Callable) -> bool:
	var stop_at := Time.get_ticks_msec() + 2000
	while not condition.call() and Time.get_ticks_msec() < stop_at:
		await t.settle()
	return condition.call()


## Starts a purchase and waits until its payment page opened.
func _buying(t, kit: Dictionary) -> FlockRequest:
	var opened: int = kit["pages"].size()
	var buying: FlockRequest = kit["shop"].purchase("si-1")
	t.check(await _until(t, func() -> bool: return kit["pages"].size() > opened), "the payment page never opened")
	return buying


# ── The routes and the models ────────────────────────────────────────────────

func _endpoints(t) -> void:
	t.section("Web checkout — the routes")
	t.test("a checkout is never sent again by the transport, and both reads are")
	for expected in [["start_checkout", "POST", CHECKOUT, FlockEndpoints.SHAPE_ROOT, false],
			["get_purchase", "GET", "/v1/shop/purchases/{purchase_id}", FlockEndpoints.SHAPE_ROOT, true],
			["get_purchases", "GET", "/v1/shop/purchases", FlockEndpoints.SHAPE_PAGINATED, true]]:
		var route := FlockEndpoints.get_endpoint(expected[0])
		t.equal([route["method"], route["path"], route["shape"], route["retryable"], route["bearer"]],
			[expected[1], expected[2], expected[3], expected[4], true])


func _prices(t) -> void:
	t.section("Web checkout — the price to show")
	var store := FlockStoreProvider.new(null, null, null)
	for priced in [[459, "SAR", "SAR 4.59"], [5, "usd", "USD 0.05"], [1250, "KWD", "KWD 1.250"], [500, "JPY", "JPY 500"],
			[900719925474099301, "USD", "USD 9007199254740993.01"], [0, "SAR", "SAR 0.00"]]:
		t.test("%d %s reads %s" % priced)
		var item := FlockShopItem.new()
		item.price = priced[0]
		item.currency = priced[1]
		item.is_real_money = true
		t.equal(store.get_price_text(item), priced[2])
	t.test("a game currency keeps its name and its whole units, and no item has no price")
	var gold := FlockShopItem.new()
	gold.price = 250
	gold.currency = "Gold"
	t.equal([store.get_price_text(gold), store.get_price_text(null)], ["250 Gold", ""])


func _steps(t) -> void:
	t.section("Web checkout — one step at a time")
	var kit := _kit(t, [_read("paid")], {}, true, false)
	var shop: FlockShopProvider = kit["shop"]

	t.test("start_checkout sends only what was given, and works with the store not started")
	var opened: FlockResult = await t.await_request(shop.start_checkout("si-1"))
	t.check(opened.ok)
	t.equal([opened.value.purchase_id, opened.value.provider, opened.value.payment_url], ["pur-1", "stripe", PAGE])
	t.equal(JSON.parse_string(kit["http"].sent[-1]), {"shop_item_id": "si-1"})
	t.equal(kit["http"].bearers[-1], "token-p-1")
	await t.await_request(shop.start_checkout("si-1", "tap", "https://a.test", "https://b.test"))
	t.equal(JSON.parse_string(kit["http"].sent[-1]), {"shop_item_id": "si-1", "provider": "tap",
		"return_url": "https://a.test", "cancel_url": "https://b.test"})
	t.check(not str(opened.value).contains(PAGE), "a printed checkout does not carry the page's address")

	t.test("get_purchase reads the purchase, its price and what it granted")
	var read: FlockResult = await t.await_request(shop.get_purchase("pur-1"))
	t.check(read.ok and read.value.is_paid() and not read.value.is_pending())
	t.equal([read.value.price_amount, read.value.price_currency, read.value.payment_provider, read.value.player_inventory_id],
		[399, "SAR", "stripe", ""])
	t.equal(read.value.granted[0].code, "Gems")

	t.test("an answer about another purchase, or with no status, is not taken for this one")
	for wrong in [_row("paid", "pur-2"), '{"id":"pur-1","status":null}']:
		kit["http"].routes[PURCHASE] = [{"text": wrong}]
		t.equal((await t.await_request(shop.get_purchase("pur-1"))).error_code(), FlockError.INVALID_RESPONSE)

	t.test("get_purchases asks for one status, or for all")
	kit["http"].routes[PENDING] = [_list([_row("pending")], 101)]
	var page: FlockResult = await t.await_request(shop.get_purchases(FlockPlayerPurchase.STATUS_PENDING))
	t.check(page.ok and page.value.has_more() and page.value.items[0].is_pending())
	t.check(kit["http"].last_url.contains("status=pending"), kit["http"].last_url)
	await t.await_request(shop.get_purchases())
	t.check(not kit["http"].last_url.contains("status"), kit["http"].last_url)

	t.test("bad arguments and a missing sign-in are refused before anything is sent")
	var nobody := _kit(t, [_read("paid")], {}, false, false)
	for refused in [[shop.start_checkout(""), FlockError.INVALID_ARGUMENT], [shop.get_purchase(""), FlockError.INVALID_ARGUMENT],
			[shop.get_purchases("", 0), FlockError.INVALID_ARGUMENT], [shop.get_purchases("", 1, 0), FlockError.INVALID_ARGUMENT],
			[shop.get_purchases("", 1, 101), FlockError.INVALID_ARGUMENT],
			[nobody["shop"].start_checkout("si-1"), FlockError.NOT_SIGNED_IN],
			[nobody["shop"].get_purchase("pur-1"), FlockError.NOT_SIGNED_IN],
			[nobody["shop"].get_purchases(), FlockError.NOT_SIGNED_IN]]:
		t.equal((await t.await_request(refused[0])).error_code(), refused[1])
	t.equal(nobody["http"].calls.size(), 0)


# ── Starting ─────────────────────────────────────────────────────────────────

func _starting(t) -> void:
	t.section("Web checkout — starting the store")

	t.test("a phone is refused, whatever gateway is named, and so is a phone's store anywhere")
	for case in [["Android", ""], ["iOS", ""], ["Android", "stripe"], ["Windows", "google_play"], ["Web", "apple_app_store"]]:
		var kit := _kit(t, [], {}, true, false)
		kit["store"]._platform = case[0]
		var settings := FlockStoreSettings.new()
		settings.payment_provider = case[1]
		var refused: FlockResult = await t.await_request(kit["store"].start(settings))
		t.equal(refused.error_code(), FlockError.STORE_NOT_AVAILABLE, str(case))
		t.check(refused.error.hint().contains("redeem_google_play_purchase"), refused.error.hint())
		t.check(not kit["store"].is_started())

	t.test("a name Flock does not pay through is refused, letter case included")
	for name in ["paypal", "Stripe"]:
		var kit := _kit(t, [], {}, true, false)
		var settings := FlockStoreSettings.new()
		settings.payment_provider = name
		t.equal((await t.await_request(kit["store"].start(settings))).error_code(), FlockError.INVALID_ARGUMENT)

	t.test("it starts on desktop and the web, once, and again after a stop")
	for platform in ["Windows", "macOS", "Linux", "Web"]:
		var kit := _kit(t, [], {}, true, false)
		kit["store"]._platform = platform
		t.check((await t.await_request(kit["store"].start())).ok, platform)
		t.check(kit["store"].is_started() and kit["store"].is_web_checkout())
		t.equal((await t.await_request(kit["store"].start())).error_code(), FlockError.INVALID_ARGUMENT)
		kit["store"].stop()
		t.check(not kit["store"].is_started() and not kit["store"].is_web_checkout())
		t.check((await t.await_request(kit["store"].start())).ok)
		kit["store"].stop()

	t.test("the game changing its settings afterwards changes nothing")
	var kept := _kit(t, [_read("paid")], {}, true, false)
	var settings := _settings(kept["pages"])
	settings.payment_provider = "moyasar"
	kept["store"].start(settings)
	settings.payment_provider = "tap"
	await t.await_request(await _buying(t, kept))
	t.equal(JSON.parse_string(kept["http"].bodies[CHECKOUT])["provider"], "moyasar")

	t.test("an interval that is not a time reads every 3 seconds")
	for odd in [0.0, -1.0, NAN, INF]:
		var kit := _kit(t, [], {}, true, false)
		var odd_settings := FlockStoreSettings.new()
		odd_settings.check_every_seconds = odd
		kit["store"].start(odd_settings)
		t.equal(kit["store"]._settings.check_every_seconds, 3.0)
		kit["store"].stop()

	t.test("restore and check_setup need a started store and a sign-in")
	var stopped := _kit(t, [], {}, true, false)
	t.equal((await t.await_request(stopped["store"].restore())).error_code(), FlockError.STORE_NOT_AVAILABLE)
	var unstarted: FlockResult = await t.await_request(stopped["store"].check_setup())
	t.equal(unstarted.error_code(), FlockError.STORE_NOT_AVAILABLE)
	t.check(unstarted.error.hint().contains("Flock.store.start()"), unstarted.error.hint())
	var nobody := _kit(t, [], {}, false)
	t.equal((await t.await_request(nobody["store"].restore())).error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(nobody["http"].calls.size(), 0, "started before sign-in, nothing is asked")

	t.test("the setup check says what it could not check, so it is never ready on a web checkout")
	var started := _kit(t, [])
	var checked: FlockResult = await t.await_request(started["store"].check_setup())
	t.check(checked.ok and not checked.value.is_ready() and checked.value.not_checked.contains("test card"))


# ── Buying ───────────────────────────────────────────────────────────────────

func _bought(t) -> void:
	t.section("Web checkout — bought")
	var kit := _kit(t, [_read("pending"), _read("pending"), _read("paid")], _wallet_rows())
	await t.await_request(kit["player"].get_wallet())
	var rows_read: int = kit["http"].count(Screen.ROWS)
	var buying := await _buying(t, kit)

	t.test("the page opens before the payment, and nothing completes until it is paid")
	t.equal(kit["pages"], [PAGE])
	t.check(not buying.is_done())

	t.test("it completes with what the purchase granted once it is paid")
	var bought: FlockResult = await t.await_request(buying)
	t.check(bought.ok and bought.value is FlockPurchaseResult)
	t.equal([bought.value.purchase_id, bought.value.item_type, bought.value.granted[0].amount], ["pur-1", "currency_pack", 100])
	t.check(not bought.value.has_wallet() and not bought.value.has_inventory_row())
	t.equal([kit["http"].count(CHECKOUT), kit["http"].count(PURCHASE)], [1, 3])

	t.test("purchase_completed reports it once, with its item, before the call answers")
	t.equal(kit["completed"].size(), 1)
	t.equal([kit["completed"][0][0].id, kit["completed"][0][1].purchase_id], ["si-1", "pur-1"])

	t.test("the wallet is read from the server afterwards, and the checkout is not read again")
	await t.await_request(kit["player"].get_wallet())
	t.check(kit["http"].count(Screen.ROWS) > rows_read)
	await t.wait(0.05)
	t.equal(kit["http"].count(PURCHASE), 3)

	t.test("the wallet route is never used, and no key is sent")
	t.equal(kit["http"].count(Shop.TRANSACTION), 0)
	t.check(not kit["http"].bodies[CHECKOUT].contains("idempotency_key"))

	t.test("an item the player owns names its inventory row")
	var owned := _kit(t, [{"text": _row("paid").replace('"player_inventory_id":null', '"player_inventory_id":"inv-9"')}])
	var own: FlockResult = await t.await_request(await _buying(t, owned))
	t.check(own.value.has_inventory_row())
	t.equal([own.value.inventory.id, own.value.inventory.shop_item_id], ["inv-9", "si-1"])


func _endings(t) -> void:
	t.section("Web checkout — ended unpaid")
	for ending in [["failed", FlockError.PAYMENT_DECLINED, "another card"], ["expired", FlockError.CHECKOUT_EXPIRED, "opens a new checkout"]]:
		t.test("%s completes with %s at once, and a payment that still goes through is reported" % ending.slice(0, 2))
		var kit := _kit(t, [_read("pending"), _read(ending[0])], _wallet_rows())
		await t.await_request(kit["player"].get_wallet())
		var ended: FlockResult = await t.await_request(await _buying(t, kit))
		t.equal(ended.error_code(), ending[1])
		t.check(ended.error.outcome_unknown and ended.error.hint().contains(ending[2]), ended.error.describe())
		t.equal(kit["completed"].size(), 0)
		await t.await_request(kit["player"].get_wallet())
		var rows_read: int = kit["http"].count(Screen.ROWS)
		kit["http"].routes[PURCHASE] = [_read("paid")]
		t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1), "paid afterwards, and not reported")
		await t.await_request(kit["player"].get_wallet())
		t.check(kit["http"].count(Screen.ROWS) > rows_read, "the wallet comes from the server again")

		t.test("%s and never paid, it is let go an hour later" % [ending[0]])
		var unpaid := _kit(t, [_read(ending[0])], _wallet_rows())
		await t.await_request(await _buying(t, unpaid))
		t.check(unpaid["store"]._open.has("pur-1"))
		await t.await_request(unpaid["player"].get_wallet())
		var unpaid_rows_read: int = unpaid["http"].count(Screen.ROWS)
		unpaid["store"]._open["pur-1"].read_until_msec = 1
		t.check(await _until(t, func() -> bool: return unpaid["store"]._open.is_empty()))
		await t.await_request(unpaid["player"].get_wallet())
		t.check(unpaid["http"].count(Screen.ROWS) > unpaid_rows_read, "paid after this, nobody would hear of it")

		t.test("%s, and then a read refused for good: the wallet comes from the server again" % [ending[0]])
		var refused := _kit(t, [_read(ending[0])], _wallet_rows())
		await t.await_request(await _buying(t, refused))
		await t.await_request(refused["player"].get_wallet())
		var refused_rows_read: int = refused["http"].count(Screen.ROWS)
		refused["http"].routes[PURCHASE] = [{"status": 403, "text": "{}"}]
		t.check(await _until(t, func() -> bool: return refused["store"]._open.is_empty()))
		await t.await_request(refused["player"].get_wallet())
		t.check(refused["http"].count(Screen.ROWS) > refused_rows_read)

	t.test("refunded completes as declined, certain that nothing was bought")
	var refunded := _kit(t, [_read("refunded")])
	var given_back: FlockResult = await t.await_request(await _buying(t, refunded))
	t.equal(given_back.error_code(), FlockError.PAYMENT_DECLINED)
	t.check(not given_back.error.outcome_unknown and refunded["store"]._open.is_empty())

	t.test("only a waiting call's checkout is read often, and only in its first hour")
	for case in [["waited for", true], ["cancelled", false], ["older than an hour", false], ["found again", false]]:
		var seldom := _kit(t, [_read("pending")], {PENDING: [_list([_row("pending")])] if case[0] == "found again" else [_NONE_OPEN]}, true, false)
		seldom["store"]._seldom_seconds = 60.0
		seldom["store"].start(_settings(seldom["pages"]))
		if case[0] != "found again":
			var waiting := await _buying(t, seldom)
			if case[0] == "cancelled":
				waiting.cancel()
			elif case[0] == "older than an hour":
				seldom["store"]._open["pur-1"].opened_at_msec -= 3_600_001
			await t.wait(0.05)
		else:
			t.check(await _until(t, func() -> bool: return seldom["store"]._open.has("pur-1")))
		var reads: int = seldom["http"].count(PURCHASE)
		await t.wait(0.1)
		t.equal(seldom["http"].count(PURCHASE) > reads, case[1], case[0])
		seldom["store"].stop()

	t.test("a game paused behind its payment page still learns how it ended")
	var paused := _kit(t, [_read("pending"), _read("paid")])
	var tree: SceneTree = t.root.get_tree()
	var time_scale := Engine.time_scale
	tree.paused = true
	Engine.time_scale = 0.0001
	var behind := await _buying(t, paused)
	t.check(await _until(t, behind.is_done), "a paused game stopped reading")
	tree.paused = false
	Engine.time_scale = time_scale

	t.test("a status added to the server later is not an ending")
	var kit := _kit(t, [_read("being_checked"), _read("paid")])
	t.check((await t.await_request(await _buying(t, kit))).ok)


func _reads_that_fail(t) -> void:
	t.section("Web checkout — reads that fail")
	for passing in [Screen.NO_ANSWER, Screen.SERVER_DOWN, {"status": 429, "text": "{}"}, {"text": "<html>Sign in to the Wi-Fi</html>"},
			{"text": _row("paid", "pur-2")}, _NOT_FOUND]:
		t.test("after %s it is read again" % [str(passing).left(60)])
		var kit := _kit(t, [passing, passing, _read("paid")])
		var bought: FlockResult = await t.await_request(await _buying(t, kit))
		t.check(bought.ok and bought.value.purchase_id == "pur-1")
		t.equal(kit["completed"].size(), 1)

	t.test("a token whose renewal got no answer is tried again, the player being still signed in")
	var renewing := _kit(t, [{"status": 401, "text": Shop._EXPIRED}, _read("paid")], {Shop.REFRESH: [Screen.SERVER_DOWN]})
	t.check((await t.await_request(await _buying(t, renewing))).ok)
	t.equal(renewing["completed"].size(), 1)

	t.test("a read refused for good leaves it unknown whether the player paid")
	var refused := _kit(t, [{"status": 403, "text": "{}"}], _wallet_rows())
	await t.await_request(refused["player"].get_wallet())
	var rows_read: int = refused["http"].count(Screen.ROWS)
	var unknown: FlockResult = await t.await_request(await _buying(t, refused))
	t.check(unknown.error.outcome_unknown and unknown.error.hint().contains("get_purchases"), unknown.error.describe())
	await t.await_request(refused["player"].get_wallet())
	t.check(refused["http"].count(Screen.ROWS) > rows_read, "the wallet comes from the server again")

	t.test("still not found once a new checkout is saved, the player is told not to pay on that page")
	var lost := _kit(t, [_NOT_FOUND])
	var buying := await _buying(t, lost)
	lost["store"]._open["pur-1"].saved_by_msec = 1
	var not_kept: FlockResult = await t.await_request(buying)
	t.equal(not_kept.error_code(), FlockError.SHOP_PURCHASE_NOT_FOUND)
	t.check(not_kept.error.outcome_unknown and not_kept.error.hint().contains("should not pay"))


func _refused_checkouts(t) -> void:
	t.section("Web checkout — the checkout does not open")
	for refusal in [_refusal(502, "payment_provider.checkout_failed"), _refusal(503, "shop.real_currency_settlement_unavailable"),
			_refusal(422, "shop.webhook_provider_unknown"), Screen.NO_ANSWER, Screen.SERVER_DOWN,
			{"text": '{"purchase_id":"pur-1","payment_url":null}'}, {"text": '{"purchase_id":null,"payment_url":"' + PAGE + '"}'}]:
		t.test("%s: sent once, no page, and certain that nothing was bought" % [str(refusal).left(70)])
		var kit := _kit(t, [_read("paid")], {CHECKOUT: [refusal, _OPENED]})
		kit["http"].max_attempts = 3
		var refused: FlockResult = await t.await_request(kit["shop"].purchase("si-1"))
		t.check(not refused.ok and not refused.error.outcome_unknown, str(refused.error))
		t.equal([kit["http"].count(CHECKOUT), kit["pages"].size()], [1, 0])

	for stale in ["shop.item_not_for_sale", "shop.not_a_real_currency_item"]:
		t.test("%s forgets the cached shops" % [stale])
		var kit := _kit(t, [], {CHECKOUT: [_refusal(409, stale)]})
		await t.await_request(kit["shop"].purchase("si-1"))
		await t.await_request(kit["shop"].get_item("si-1"))
		t.equal(kit["http"].count(Shop.ITEM_ONE), 2)

	t.test("Flock leaving the scene tree while it is opened: certain that nothing was bought")
	var leaving := _kit(t, [], {CHECKOUT: [_OPENED.merged({"held": true})]})
	var opening: FlockRequest = leaving["shop"].start_checkout("si-1")
	t.check(await _until(t, func() -> bool: return leaving["http"].held.size() == 1))
	t.root.remove_child(leaving["http"])
	var left: FlockResult = await t.await_request(opening)
	t.check(left.error_code() == FlockError.CANCELLED and not left.error.outcome_unknown, str(left.error))
	leaving["http"].free()

	t.test("an expired token is renewed, and the checkout is then sent once more")
	var expired := _kit(t, [_read("paid")], {CHECKOUT: [{"status": 401, "text": Shop._EXPIRED}, _OPENED],
		Shop.REFRESH: [{"text": Shop._RENEWED}]})
	t.check((await t.await_request(expired["shop"].purchase("si-1"))).ok)
	t.equal(expired["pages"].size(), 1)


func _never_twice(t) -> void:
	t.section("Web checkout — one purchase of an item at a time")
	var kit := _kit(t, [_read("pending")])
	var first := await _buying(t, kit)

	t.test("a second purchase of the item is refused while the first waits, and opens nothing")
	var second: FlockResult = await t.await_request(kit["shop"].purchase("si-1"))
	t.equal(second.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal([kit["http"].count(CHECKOUT), kit["pages"].size()], [1, 1])

	t.test("cancelling the first lets the player buy it again")
	first.cancel()
	kit["http"].routes[CHECKOUT] = [{"text": _OPENED["text"].replace("pur-1", "pur-2")}]
	kit["http"].routes["/v1/shop/purchases/pur-2"] = [{"text": _row("paid", "pur-2")}]
	t.check((await t.await_request(kit["shop"].purchase("si-1"))).ok)

	t.test("one bought as the sign-in lands, before the store hears of it, still counts")
	var landing := _kit(t, [_read("pending")], {}, false)
	_screen._sign_in_as(landing, "p-1")
	var at_once: FlockRequest = landing["shop"].purchase("si-1")
	landing["events"]._raise(landing["events"].signed_in, [FlockAuthInfo.make("p-1", "email")])
	t.check(await _until(t, func() -> bool: return landing["pages"].size() == 1))
	t.equal((await t.await_request(landing["shop"].purchase("si-1"))).error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not at_once.is_done())
	t.equal(landing["http"].count(CHECKOUT), 1)

	t.test("a checkout the sign-in's list names before its own answer arrives still completes the call")
	var raced := _kit(t, [_read("pending"), _read("paid")], {CHECKOUT: [_OPENED.merged({"held": true})]})
	raced["store"]._seldom_seconds = 60.0
	var racing: FlockRequest = raced["shop"].purchase("si-1")
	t.check(await _until(t, func() -> bool: return raced["http"].held.size() == 1))
	raced["http"].routes[PENDING] = [_list([_row("pending")])]
	await t.await_request(raced["store"].restore())
	t.check(raced["store"]._open.has("pur-1"))
	raced["http"].release()
	t.check((await t.await_request(racing)).ok)
	t.equal(raced["completed"].size(), 1)

	t.test("two started on one frame open one checkout")
	var together := _kit(t, [_read("paid")])
	var one: FlockRequest = together["shop"].purchase("si-1")
	var other: FlockRequest = together["shop"].purchase("si-1")
	var results := [await t.await_request(one), await t.await_request(other)]
	t.equal([results[0].ok, results[1].ok, together["http"].count(CHECKOUT)], [true, false, 1])


# ── Stopping the wait ────────────────────────────────────────────────────────

func _cancelled_and_stopped(t) -> void:
	t.section("Web checkout — cancelled or stopped")

	t.test("cancelled while its page is open: it may be paid, and is still reported if it is")
	var kit := _kit(t, [_read("pending")])
	var buying := await _buying(t, kit)
	buying.cancel()
	var cancelled: FlockResult = await t.await_request(buying)
	t.check(cancelled.error_code() == FlockError.CANCELLED and cancelled.error.outcome_unknown)
	kit["http"].routes[PURCHASE] = [_read("paid")]
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))

	t.test("cancelled while the checkout is being opened: its page never opens")
	var early := _kit(t, [_read("pending")], {CHECKOUT: [_OPENED.merged({"held": true})]})
	var unopened: FlockRequest = early["shop"].purchase("si-1")
	t.check(await _until(t, func() -> bool: return early["http"].held.size() == 1))
	unopened.cancel()
	t.check(not unopened.result.error.outcome_unknown, "a page never shown cannot be paid")
	early["http"].release()
	await t.wait(0.05)
	t.equal([early["pages"].size(), early["http"].count(PURCHASE)], [0, 0])

	t.test("stopping the store ends the wait as cancelled and the reads with it")
	var stopped := _kit(t, [_read("pending")])
	var waiting := await _buying(t, stopped)
	var waiting_reads: int = stopped["http"].count(PURCHASE)
	stopped["store"].stop()
	var ended: FlockResult = await t.await_request(waiting)
	t.check(ended.error_code() == FlockError.CANCELLED and ended.error.outcome_unknown)
	stopped["store"].start(_settings(stopped["pages"]))
	await t.wait(0.03)
	stopped["store"].stop()
	var reads: int = stopped["http"].count(PURCHASE)
	t.equal(reads, waiting_reads, "started again, the store went on reading a checkout it had let go")
	await t.wait(0.05)
	t.equal(stopped["http"].count(PURCHASE), reads)

	t.test("the wallet read after a stop is the server's, as the page may be paid with nobody reading")
	var spent := _kit(t, [_read("pending")], _wallet_rows())
	await t.await_request(spent["player"].get_wallet())
	var rows_read: int = spent["http"].count(Screen.ROWS)
	await _buying(t, spent)
	spent["store"].stop()
	await t.await_request(spent["player"].get_wallet())
	t.check(spent["http"].count(Screen.ROWS) > rows_read)

	t.test("after a stop a real-money item goes to the wallet route, whose refusal names the store")
	stopped["http"].routes[Shop.TRANSACTION] = [_refusal(422, "shop.real_currency_needs_checkout")]
	var refused: FlockResult = await t.await_request(stopped["shop"].purchase("si-1"))
	t.equal(refused.error_code(), FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT)
	t.check(refused.error.hint().contains("Flock.store.start()"))

	t.test("stopped while the checkout is being opened: its page never opens")
	var closing := _kit(t, [_read("pending")], {CHECKOUT: [_OPENED.merged({"held": true})]})
	var opening: FlockRequest = closing["shop"].purchase("si-1")
	t.check(await _until(t, func() -> bool: return closing["http"].held.size() == 1))
	closing["store"].stop()
	closing["http"].release()
	t.equal((await t.await_request(opening)).error_code(), FlockError.CANCELLED)
	t.equal(closing["pages"].size(), 0)


func _sign_in_changes(t) -> void:
	t.section("Web checkout — the player signs out or changes")
	for change in ["signed out", "another player"]:
		t.test("%s: the wait ends as cancelled, and nothing is read for the next player" % [change])
		var kit := _kit(t, [_read("pending")])
		var buying := await _buying(t, kit)
		_leave(kit, change)
		var ended: FlockResult = await t.await_request(buying)
		t.check(ended.error_code() == FlockError.CANCELLED and ended.error.outcome_unknown, str(ended.error))
		kit["http"].routes[PURCHASE] = [_read("paid")]
		var reads: int = kit["http"].count(PURCHASE)
		await t.wait(0.05)
		t.equal([kit["http"].count(PURCHASE), kit["completed"].size()], [reads, 0])

		t.test("%s while the checkout is being opened: its page never opens" % [change])
		var early := _kit(t, [_read("pending")], {CHECKOUT: [_OPENED.merged({"held": true})]})
		var opening: FlockRequest = early["shop"].purchase("si-1")
		t.check(await _until(t, func() -> bool: return early["http"].held.size() == 1))
		_leave(early, change)
		early["http"].release()
		var unopened: FlockResult = await t.await_request(opening)
		t.equal([unopened.error_code(), early["pages"].size()], [FlockError.CANCELLED, 0])
		t.check(not unopened.error.outcome_unknown, "a page never shown cannot be paid")

		if change == "another player":
			t.test("the next player buys the item without waiting for the last one's checkout to answer")
			var next := _kit(t, [_read("paid")], {CHECKOUT: [_OPENED.merged({"held": true}), _OPENED]})
			next["shop"].purchase("si-1")
			t.check(await _until(t, func() -> bool: return next["http"].held.size() == 1))
			_leave(next, change)
			await t.settle()
			t.check((await t.await_request(next["shop"].purchase("si-1"))).ok)
			next["http"].release()

		t.test("%s while a read is on its way: a paid answer is not reported" % [change])
		var late := _kit(t, [_read("paid").merged({"held": true})])
		var reading := await _buying(t, late)
		t.check(await _until(t, func() -> bool: return late["http"].held.size() == 1))
		_leave(late, change)
		late["http"].release()
		t.equal((await t.await_request(reading)).error_code(), FlockError.CANCELLED)
		await t.settle()
		t.equal(late["completed"].size(), 0)


func _leave(kit: Dictionary, change: String) -> void:
	if change == "signed out":
		kit["session"].clear()
		kit["events"]._raise(kit["events"].signed_out)
	else:
		_screen._sign_in_as(kit, "p-2")
		kit["events"]._raise(kit["events"].signed_in, [FlockAuthInfo.make("p-2", "email")])


# ── An earlier launch's checkouts ────────────────────────────────────────────

func _found_again(t) -> void:
	t.section("Web checkout — found again")

	t.test("one left open earlier is read when the store starts, and reported once with its item")
	var kit := _kit(t, [_read("pending"), _read("paid")], {PENDING: [_list([_row("pending")])]})
	t.check(await _until(t, func() -> bool: return kit["completed"].size() == 1))
	t.equal([kit["completed"][0][0].id, kit["completed"][0][1].purchase_id], ["si-1", "pur-1"])
	t.equal([kit["http"].count(CHECKOUT), kit["pages"].size()], [0, 0])

	t.test("a list answered before it ended does not report it again")
	t.check((await t.await_request(kit["store"].restore())).ok)
	await t.wait(0.05)
	t.equal([kit["completed"].size(), kit["http"].count(PURCHASE)], [1, 2])

	t.test("one is read when the player signs in after the start")
	var later := _kit(t, [_read("paid")], {PENDING: [_list([_row("pending")])]}, false)
	t.equal(later["http"].calls.size(), 0)
	_screen._sign_in_as(later, "p-1")
	later["events"]._raise(later["events"].signed_in, [FlockAuthInfo.make("p-1", "email")])
	t.check(await _until(t, func() -> bool: return later["completed"].size() == 1))

	for change in ["signed out", "another player", "stopped"]:
		t.test("%s while a found one's item is read: not reported" % [change])
		var late := _kit(t, [_read("paid")], {PENDING: [_list([_row("pending")])], Shop.ITEM_ONE: [{"text": _ITEM, "held": true}]})
		t.check(await _until(t, func() -> bool: return late["http"].held.size() == 1))
		if change == "stopped":
			late["store"].stop()
		else:
			_leave(late, change)
		late["http"].release()
		await t.wait(0.03)
		t.equal(late["completed"].size(), 0)

	t.test("a launch with no connection finds them once the list answers")
	var offline := _kit(t, [_read("paid")], {PENDING: [Screen.SERVER_DOWN, {"text": "<html>Sign in to the Wi-Fi</html>"}, _list([_row("pending")])]}, true, false)
	offline["store"]._look_again_seconds = 0.02
	offline["store"].start(_settings(offline["pages"]))
	t.check(await _until(t, func() -> bool: return offline["completed"].size() == 1))

	t.test("an item that can no longer be read is reported as null")
	var gone := _kit(t, [_read("paid")], {PENDING: [_list([_row("pending")])], Shop.ITEM_ONE: [_refusal(404, "shop_item.shop_item_not_found")]})
	t.check(await _until(t, func() -> bool: return gone["completed"].size() == 1))
	t.equal(gone["completed"][0][0], null)

	t.test("a purchase that is not a web checkout is left alone")
	var store_bought := _kit(t, [_read("paid")], {PENDING: [_list([_row("pending", "pur-1", "google_play")])]})
	await t.wait(0.05)
	t.equal(store_bought["http"].count(PURCHASE), 0)

	t.test("every page of them is read, and a found one that is not found is let go")
	var pages := _kit(t, [_read("paid")], {"/v1/shop/purchases/pur-9": [_NOT_FOUND],
		PENDING: [_list([_row("pending")], 101), _list([_row("pending", "pur-9")], 101).merged({"text":
			_list([_row("pending", "pur-9")], 101)["text"].replace('"page":1', '"page":2')}, true)]})
	t.check(await _until(t, func() -> bool: return pages["http"].count("/v1/shop/purchases/pur-9") == 1 and pages["completed"].size() == 1))
	await t.wait(0.05)
	t.equal([pages["http"].count(PENDING), pages["http"].count("/v1/shop/purchases/pur-9"), pages["store"]._open.size()], [2, 1, 0])

	t.test("restore looks again for one the game stopped following, and answers empty lists")
	var restored := _kit(t, [_read("pending")])
	await t.wait(0.02)
	restored["http"].routes[PENDING] = [_list([_row("pending")])]
	restored["http"].routes[PURCHASE] = [_read("paid")]
	var found: FlockResult = await t.await_request(restored["store"].restore())
	t.check(found.ok and found.value.restored.is_empty() and found.value.not_delivered.is_empty())
	t.check(await _until(t, func() -> bool: return restored["completed"].size() == 1))

	t.test("a restore whose list fails says why")
	restored["http"].routes[PENDING] = [Screen.SERVER_DOWN]
	t.equal((await t.await_request(restored["store"].restore())).error_code(), FlockError.SERVER_ERROR)


func _wallet_items_untouched(t) -> void:
	t.section("Web checkout — items for game currency")
	t.test("they are still paid from the wallet while the store is started")
	var kit := _kit(t, [], {Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN}], Shop.TRANSACTION: [Screen.BOUGHT]})
	t.check((await t.await_request(kit["shop"].purchase("si-1"))).ok)
	t.equal([kit["http"].count(Shop.TRANSACTION), kit["http"].count(CHECKOUT), kit["completed"].size()], [1, 0, 0])

	t.test("buying a real-money item for a named player never opens a page here")
	var named := _kit(t, [], {Shop.TRANSACTION: [_refusal(422, "shop.real_currency_needs_checkout")]})
	t.equal((await t.await_request(named["shop"].purchase_for_player("si-1", "p-1"))).error_code(),
		FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT)
	t.equal([named["http"].count(CHECKOUT), named["pages"].size()], [0, 0])


func _client(t) -> void:
	t.section("Web checkout — in the client")
	var client: Node = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	client.initialize(config)

	t.test("Flock.store is there after initialize(), off until started")
	t.check(client.store != null and not client.store.is_started())
	client.store._platform = "Windows"
	t.check((await t.await_request(client.store.start())).ok)

	t.test("the shop buys through it, and initialize() again stops it")
	t.check(client.shop._buy_with_real_money.is_valid())
	var earlier: FlockStoreProvider = client.store
	client.initialize(config)
	t.check(client.store != earlier and not earlier.is_started() and not client.store.is_started())
	t.check(not client.shop._buy_with_real_money.is_valid())
	t.check(not (await t.await_request(earlier.start())).ok, "the store of the client replaced cannot be started again")

	t.test("another token store ends the wait, and the store goes on with the new sign-in")
	client.store._platform = "Windows"
	client.store.start()
	var held := FlockRequest.new()
	client.store._read_until_it_ends("pur-2", "si-1", null, held)
	client.set_token_store(FlockTokenStore.new())
	t.check(held.is_done(), "at once, not at the next read")
	t.equal((await t.await_request(held)).error_code(), FlockError.CANCELLED)
	t.check(client.store._session == client.shop._session and client.store.is_started())
	client.store.stop()

	t.test("Flock leaving the scene tree ends the wait")
	client.store._platform = "Windows"
	client.store.start()
	var waiting := FlockRequest.new()
	client.store._read_until_it_ends("pur-1", "si-1", null, waiting)
	client.queue_free()
	t.equal((await t.await_request(waiting)).error_code(), FlockError.CANCELLED)
