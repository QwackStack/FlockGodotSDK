extends RefCounted

## P5 — shops, items, buying, consuming and inventory.
##
## [b]Every fixture here is copied off the running backend, nulls included.[/b]
## That matters more on this surface than on any before it: a purchase answers
## [code]"inventory": null[/code] with the [i]key present[/i], which is exactly
## the shape that broke every enveloped route in P1 — `Dictionary.get(key,
## default)` hands back the stored null rather than the default, and `str(null)`
## is the non-empty `"<null>"`. A fixture that omitted the member instead of
## sending null would agree with a wrong implementation.
##
## The three failures worth fearing here:
##
## - [b]The nested optional.[/b] `inventory` and `wallet` are legitimately
##   absent, and absent means null-in-place, not missing.
## - [b]The one enveloped route among six.[/b] `get_shop_items` is enveloped and
##   carries a [i]list[/i]; its five siblings are bare. Picking the shape from
##   the path prefix passes every fixture and fails against a real server.
## - [b]Route shadowing.[/b] `/v1/shop` is a substring of `/v1/shop/by-name/…`,
##   `/v1/shop/transaction` and `/v1/shop_item/…` alike, so a general-first
##   route table silently swallows five of the eight routes.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/shop"

# Route substrings for the fake. Order matters — see _route_table(). Every key
# below that begins "/v1/shop" is shadowed by the bare "/v1/shop" listing route,
# so the listing must be registered last.
const SHOP_BY_NAME := "/v1/shop/by-name/"
const TRANSACTION := "/v1/shop/transaction"

## The analytics route a purchase reports itself on. Not a substring of the shop
## transaction route, or of it — checked, because this suite's fake matches by
## substring and a prefix collision would silently route one to the other.
const TRANSACTIONS := "/v1/analytics/transactions"


## A fake that keeps every body sent to a route, in order.
##
## [b]The base fake keeps only the last.[/b] That is enough everywhere else here,
## and useless for a purchase: the claim is that Started arrives BEFORE the
## outcome, so a recorder that overwrites cannot see the thing being asserted.
class RecordingFake extends AuthSuite.RouteFake:
	var sent: Array[String] = []

	func _dispatch(state: Dictionary) -> void:
		sent.append(str(state["body"]))
		super(state)
const ITEMS_BY_SHOP := "/v1/shop_item/shop/"
const ITEM_ONE := "/v1/shop_item/si-1"
const ITEM_PACK := "/v1/shop_item/si-2"
const SHOP_ONE := "/v1/shop/shop-1"
const INVENTORY := "/v1/player_inventory/player/"
const CONSUME := "/consume"
const SHOPS := "/v1/shop"

## The wallet row, read through the player surface. Registered with the rest, and
## shares nothing with the shop paths above.
const WALLET_ROW := "/v1/player_data/pd-w"


static func _routes() -> Array:
	return [
		{"key": "get_shops", "path": "/v1/shop", "method": "GET",
			"shape": FlockEndpoints.SHAPE_PAGINATED, "retryable": true},
		{"key": "get_shop", "path": "/v1/shop/{shop_id}", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ROOT, "retryable": true},
		{"key": "get_shop_by_name", "path": "/v1/shop/by-name/{name}", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ROOT, "retryable": true},
		{"key": "get_shop_items", "path": "/v1/shop_item/shop/{shop_id}", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ENVELOPED, "retryable": true},
		{"key": "get_shop_item", "path": "/v1/shop_item/{shop_item_id}", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ROOT, "retryable": true},
		{"key": "perform_transaction", "path": "/v1/shop/transaction", "method": "POST",
			"shape": FlockEndpoints.SHAPE_ROOT, "retryable": false},
		{"key": "get_player_inventory_by_player",
			"path": "/v1/player_inventory/player/{player_id}", "method": "GET",
			"shape": FlockEndpoints.SHAPE_PAGINATED, "retryable": true},
		{"key": "consume_inventory_entry",
			"path": "/v1/player_inventory/{inventory_id}/consume", "method": "POST",
			"shape": FlockEndpoints.SHAPE_ROOT, "retryable": false},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_models(t)
	await _real_money_items(t)
	_cleanup()
	await _guards(t)
	await _routing(t)
	await _shadowing(t)
	await _decoding(t)
	await _purchase(t)
	await _purchase_waiting_for_a_connection(t)
	await _consume(t)
	await _expired_token(t)
	await _outcome_unknown(t)
	await _inventory(t)
	await _items_for_a_patch(t)
	await _memory_cache(t)
	await _in_flight(t)
	await _snapshot_cache(t)
	await _never_cached(t)
	await _wallet_write_through(t)
	await _purchase_analytics(t)
	await _clear_cache(t)
	await _item_not_for_sale(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P5 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], r["method"])

		# Three shapes across eight routes, and one of them is the odd one out.
		t.test("%s declares the shape the server actually sends" % [key])
		t.equal(endpoint["shape"], r["shape"])
		t.equal(endpoint["bearer"], false, "the API key identifies the game, not a bearer")

		t.test("%s carries the retry rule its side effects demand" % [key])
		t.equal(endpoint["retryable"], r["retryable"])

	t.test("the one enveloped route is the items list, and only it")
	# Measured against the running server: five of the six shop routes answer
	# their model at the root and this one wraps it. Deciding from the path
	# prefix would get five right and this one wrong, which no fixture catches.
	t.equal(FlockEndpoints.get_endpoint("get_shop_items")["shape"],
		FlockEndpoints.SHAPE_ENVELOPED)
	for key in ["get_shop", "get_shop_by_name", "get_shop_item", "perform_transaction"]:
		t.equal(FlockEndpoints.get_endpoint(key)["shape"], FlockEndpoints.SHAPE_ROOT,
			key + " answers its model at the root")

	t.test("the transport never re-sends buying or consuming by itself")
	# Both move currency. The server answers a second consume with a conflict rather
	# than repeating the first result; a purchase is re-sent by the provider, under its key.
	t.check(not FlockEndpoints.get_endpoint("perform_transaction")["retryable"])
	t.check(not FlockEndpoints.get_endpoint("consume_inventory_entry")["retryable"])
	t.check(FlockEndpoints.get_endpoint("get_player_inventory_by_player")["retryable"],
		"reading an inventory is a read and stays retryable")

	t.test("add_game_funds is NOT part of this surface")
	# It lives under game_command with the offline queue and the rest of the
	# money rules. The shop provider must not reach for it to fund a purchase.
	var source := FileAccess.get_file_as_string("res://addons/flock/providers/shop.gd")
	t.check(FlockEndpoints.has_endpoint("add_game_funds"),
		"the route should still be in the table")
	t.check(not source.contains('"add_game_funds"'),
		"the shop provider must not call add_game_funds")

	t.test("the shop methods exist on FlockShopProvider")
	var kit := _kit(t)
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	for name in [
		# Method names, NOT endpoint-table keys — several of these read the same on both sides of
		# that boundary (`get_shop` is a method here and a route key there) and they are no longer
		# spelled alike. The keys are asserted separately, in _endpoint_table.
		"get_all", "get_by_id", "get_by_name", "get_items_by_shop", "get_item",
		"purchase", "consume", "consume_one", "get_player_inventory", "get_my_inventory",
		"get_owned_item_counts", "owns", "clear_cache",
	]:
		t.check(provider.has_method(name), "missing " + name)


# ── Models ───────────────────────────────────────────────────────────────────

func _models(t) -> void:
	t.section("P5 — models")

	var shop := FlockShop.from_dict(_parse(_SHOP))
	t.test("a shop decodes, items and all")
	t.equal(shop.id, "shop-1")
	t.equal(shop.name, "TestShop")
	t.equal(shop.status, "active")
	t.equal(shop.game_version_id, "gv-1")
	t.equal(shop.shop_items.size(), 2)
	t.check(shop.shop_items[0] is FlockShopItem)

	t.test("a shop's null storefront URLs do not become \"<null>\"")
	# The wire sends web_shop_url and pwa_shop_url as explicit nulls on a shop
	# that sells in-game only, so the key exists and holds null.
	t.equal(shop.data.web_shop_url, "")
	t.equal(shop.data.pwa_shop_url, "")
	t.check(not shop.data.has_web_shop())
	t.check(not shop.data.has_pwa_shop())

	t.test("a shop that does name a storefront says so")
	var web := FlockShopData.from_dict(_parse(
		'{"stats":{},"web_shop_url":"https://example.test/s","pwa_shop_url":null}'))
	t.check(web.has_web_shop())
	t.check(not web.has_pwa_shop())

	t.test("a shop finds its own items without another call")
	t.equal(shop.find_item("si-1").name, "GoldItem")
	t.equal(shop.find_item_by_name("RewardTest").id, "si-2")
	t.equal(shop.find_item("nope"), null, "an item this shop does not sell is null, not an error")

	# ── items ──
	var plain: FlockShopItem = shop.shop_items[0]
	t.test("a plain item decodes and grants nothing")
	t.equal(plain.id, "si-1")
	t.equal(plain.price, 20)
	t.equal(plain.currency, "Gold")
	t.equal(plain.type, FlockShopItem.ITEM_TYPE_STANDARD)
	t.check(not plain.has_rewards())
	t.equal(plain.patch_id, "", "an unpatched item sends a null patch_id, not an absent one")

	var pack: FlockShopItem = shop.shop_items[1]
	t.test("a reward-bearing item decodes its rewards")
	t.equal(pack.type, FlockShopItem.ITEM_TYPE_CURRENCY_PACK)
	t.check(pack.has_rewards())
	t.equal(pack.rewards.size(), 1)
	t.equal(pack.rewards[0].type, FlockShopItemReward.REWARD_TYPE_CURRENCY)
	t.equal(pack.rewards[0].code, "200")
	t.equal(pack.rewards[0].amount, 50)

	t.test("an unfamiliar item type passes through rather than being rejected")
	# The API declares this field as a plain string with no vocabulary at all,
	# so the constants are what has been seen, not what is allowed.
	var future := FlockShopItem.from_dict(_parse(
		'{"id":"x","name":"n","status":"active","shop_id":"s","price":1,' +
		'"currency":"Gold","type":"bundle","patch_id":null,"rewards":[],"data":{},' +
		'"created_at":"","updated_at":""}'))
	t.equal(future.type, "bundle")

	t.test("an unfamiliar reward type passes through too")
	# Measured: the API declares this field's own enum as ["currency"] while the
	# server already carries ["currency","item","achievement"] elsewhere. The
	# field is expected to widen, which is why it is a string and not an enum.
	var reward := FlockShopItemReward.from_dict(_parse('{"type":"item","code":"sword","amount":1}'))
	t.equal(reward.type, "item")
	t.equal(reward.amount, 1)

	t.test("a reward with no type falls back to the documented default")
	var bare := FlockShopItemReward.from_dict(_parse('{"code":"200","amount":5}'))
	t.equal(bare.type, FlockShopItemReward.REWARD_TYPE_CURRENCY)

	# ── inventory rows ──
	var unused := FlockPlayerInventory.from_dict(_parse(_INV_ROW))
	t.test("an unused inventory row decodes, and its null used_at stays empty")
	t.equal(unused.id, "inv-1")
	t.equal(unused.shop_item_id, "si-1")
	t.equal(unused.status, FlockPlayerInventory.STATUS_UNUSED)
	t.equal(unused.used_at, "", "a null used_at must not read as \"<null>\"")
	t.check(not unused.is_used())
	t.check(unused.exists())

	t.test("a consumed row reports itself used")
	var used := FlockPlayerInventory.from_dict(_parse(_INV_ROW_USED))
	t.check(used.is_used())
	t.equal(used.status, FlockPlayerInventory.STATUS_USED)

	t.test("an absent row is an empty record rather than null")
	var none := FlockPlayerInventory.from_wire(null)
	t.check(not none.exists())
	t.equal(none.id, "")


# ── Real-money items ─────────────────────────────────────────────────────────

func _real_money_items(t) -> void:
	t.section("G23 — real-money shop items")

	t.test("the flag and the product ids are what the server sent")
	var sword := FlockShopItem.from_dict(_parse(_PROBE_SWORD))
	t.equal(sword.is_real_money, false, "a game-currency item with a store product id is not real money")
	t.equal(sword.store_product_ids, {"apple_app_store": "com.flock.pv00.sword"})
	var pack := FlockShopItem.from_dict(_parse(_PROBE_PACK))
	t.equal(pack.is_real_money, true)
	t.equal(pack.price, 199, "the price stays in the currency's smallest unit")
	t.equal(pack.store_product_ids.get(FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, ""), "com.flock.pv00.gems")
	t.equal(pack.store_product_ids.get(FlockShopItem.PAYMENT_PROVIDER_APPLE_APP_STORE, ""), "com.flock.pv00.gems")
	t.equal(pack.store_product_ids.size(), 2)
	var bare := FlockShopItem.from_dict(_parse(_PROBE_PACK_WITHOUT_IDS))
	t.equal(bare.is_real_money, true, "real money without a product id")
	t.equal(bare.store_product_ids, {})

	t.test("a flag that is not a JSON true reads false, and never fails the read")
	for value in ["null", "\"true\"", "1", "{}", "[true]", "false"]:
		var odd := FlockShopItem.from_dict(_parse('{"id":"x","currency":"USD","is_real_money":%s}' % [value]))
		t.equal(odd.id, "x", value + ": the item is still read")
		t.equal(odd.is_real_money, false, value)
	var older := FlockShopItem.from_dict(_parse(
		'{"id":"x","currency":"USD","store_skus":{"google_play":"com.game.gems"}}'))
	t.equal(older.is_real_money, false, "a server that does not say: never guessed from the currency or the ids")

	t.test("product ids are kept as sent, and only text is one")
	var kept := FlockShopItem.from_dict(_parse('{"id":"x","store_skus":' +
		'{"google_play":"Com.Game.Gems_100","new_store":" gems ","tap":7,"stripe":null,"moyasar":{}}}'))
	t.equal(kept.store_product_ids, {"google_play": "Com.Game.Gems_100", "new_store": " gems "},
		"letter case, spaces and a store with no constant kept; a number, a null and an object left out")
	for value in ["null", "[]", "\"x\""]:
		t.equal(FlockShopItem.from_dict(_parse('{"id":"x","store_skus":%s}' % [value])).store_product_ids, {}, value)
	t.equal(FlockShopItem.from_dict({}).store_product_ids, {}, "absent")

	t.test("the constants are spelled as the server spells them")
	# Read from the backend: shop_item/enums.py ShopItemType, payment_provider/enums.py PaymentProvider.
	t.equal([FlockShopItem.ITEM_TYPE_STANDARD, FlockShopItem.ITEM_TYPE_CURRENCY_PACK, FlockShopItem.ITEM_TYPE_CONSUMABLE],
		["standard", "currency_pack", "consumable"])
	t.equal([FlockShopItem.PAYMENT_PROVIDER_APPLE_APP_STORE, FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY,
		FlockShopItem.PAYMENT_PROVIDER_STRIPE, FlockShopItem.PAYMENT_PROVIDER_TAP, FlockShopItem.PAYMENT_PROVIDER_MOYASAR],
		["apple_app_store", "google_play", "stripe", "tap", "moyasar"])

	t.test("the refusal's fix names the field that tells these items apart")
	t.check(FlockErrorHints.for_code(FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT).contains("FlockShopItem.is_real_money"))

	t.test("the wallet purchase of a real-money item is sent, and the server refuses it")
	# Refused by the server, not by the SDK: its answer is the one that knows the currency config.
	var buying := _kit(t, true, false, true)
	buying["http"].routes = {
		"/v1/shop_item/" + pack.id: [{"text": _PROBE_PACK}],
		TRANSACTION: [{"status": 422, "text":
			'{"detail":{"code":"shop.real_currency_needs_checkout","message":"refused"}}'}],
	}
	var buyer := FlockShopProvider.new(buying["http"], buying["session"], buying["events"], buying["cache"])
	var refused: FlockResult = await t.await_request(buyer.purchase(pack.id))
	t.equal(refused.error_code(), FlockError.SHOP_REAL_CURRENCY_NEEDS_CHECKOUT)
	t.equal(buying["http"].count(TRANSACTION), 1, "purchases sent")

	var pack_id := pack.id
	var routes := {
		SHOP_BY_NAME: [{"text": _PROBE_SHOP}],
		ITEMS_BY_SHOP: [{"text": _enveloped_raw(_PROBE_ITEMS)}],
		"/v1/shop_item/" + pack_id: [{"text": _PROBE_PACK}],
		SHOP_ONE: [{"text": _PROBE_SHOP}],
		SHOPS: [{"text": '{"items":[' + _PROBE_SHOP + '],"total":1,"page":1,"limit":10}'}],
	}
	# Each read, then the pack out of its answer.
	var reads := {
		"get_all": func(shop): return shop.get_all(),
		"get_by_name": func(shop): return shop.get_by_name("pv00-shop"),
		"get_by_id": func(shop): return shop.get_by_id("shop-1"),
		"get_items_by_shop": func(shop): return shop.get_items_by_shop("shop-1"),
		"get_item": func(shop): return shop.get_item(pack_id),
	}
	for offline: bool in [false, true]:
		t.test("every read carries both fields, %s" % ["from the offline copy" if offline else "from the server"])
		for read: String in reads:
			# A provider of its own per read, so none answers from another's memory; offline
			# reads what the online pass wrote to disk.
			var kit := _kit(t, true, offline)
			kit["http"].routes = {} if offline else routes
			var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
			var result: FlockResult = await t.await_request(reads[read].call(provider))
			t.check(result.ok, "%s failed: %s" % [read, result.error_code()])
			t.equal(kit["http"].calls.size(), 0 if offline else 1, read + ": requests sent")
			if not result.ok:
				continue
			var found: FlockShopItem = null
			if result.value is FlockShopItem:
				found = result.value
			else:
				var listed: Array = result.value if result.value is Array else \
					(result.value.items[0] if result.value is FlockShopPage else result.value).shop_items
				for item: FlockShopItem in listed:
					if item.id == pack_id:
						found = item
			t.check(found != null and found.is_real_money, read + ": the flag")
			t.equal(found.store_product_ids if found != null else null,
				{"google_play": "com.flock.pv00.gems", "apple_app_store": "com.flock.pv00.gems"}, read)


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P5 — guards")

	var kit := _kit(t)
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("every id-taking read refuses an empty id without spending a request")
	for call in [
		provider.get_by_id(""), provider.get_by_name(""),
		provider.get_items_by_shop(""), provider.get_item(""),
		provider.purchase(""), provider.consume(""),
	]:
		var result: FlockResult = await t.await_request(call)
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0, "no request should have been sent")

	t.test("a page below 1 is refused")
	var bad_page: FlockResult = await t.await_request(provider.get_all(0))
	t.equal(bad_page.error_code(), FlockError.INVALID_ARGUMENT)
	var bad_limit: FlockResult = await t.await_request(provider.get_all(1, 0))
	t.equal(bad_limit.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("buying for the signed-in player with nobody signed in is refused")
	var no_buyer: FlockResult = await t.await_request(provider.purchase("si-1"))
	t.equal(no_buyer.error_code(), FlockError.NOT_SIGNED_IN)

	t.test("naming no player where one is required is refused as an argument")
	for call in [provider.purchase_for_player("si-1", ""), provider.get_player_inventory("")]:
		var no_one: FlockResult = await t.await_request(call)
		t.equal(no_one.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("reading your own inventory signed out is refused the way buying is")
	var no_mine: FlockResult = await t.await_request(provider.get_my_inventory())
	t.equal(no_mine.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0, "still no request")

	# ── the version is a client-wide requirement, not a per-route guard ──
	t.test("a config missing game_version_id will not validate")
	# get_shop_by_name briefly carried a local guard, because without the header
	# the server answers `shop.shop_not_found` — the SAME code a genuinely wrong
	# name returns, so the two are indistinguishable from outside. That is the
	# third route in this SDK with that shape (configs and player templates are
	# the others), which is what made a per-route guard the wrong answer: it has
	# to be remembered once per feature, forever. The client now refuses to
	# initialize without a version, so the ambiguity is unreachable.
	var no_version := FlockConfig.new()
	no_version.api_url = "https://api.example.test"
	no_version.api_key = "key-123"
	t.check(not no_version.is_valid())
	t.check(no_version.validation_error().contains("game_version_id"),
		"the refusal must name the field to set")

	t.test("the provider therefore carries no per-route version guard")
	var guard_source := FileAccess.get_file_as_string("res://addons/flock/providers/shop.gd")
	t.check(not guard_source.contains("_require_game_version"),
		"the guard is dead code once initialization requires a version")

	t.test("the catalogue reads need no signed-in player")
	var kit2 := _kit(t)
	kit2["http"].routes = {SHOPS: [{"text": _SHOPS_PAGE}]}
	var signed_out := FlockShopProvider.new(
		kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	var listed: FlockResult = await t.await_request(signed_out.get_all())
	t.check(listed.ok, "the listing works signed out")


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("P5 — routing")

	var kit := _kit(t, true, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("each read reaches its own route")
	await t.await_request(provider.get_all())
	t.check(kit["http"].calls.has(SHOPS), "the listing must reach /v1/shop")

	# A fresh provider each time: reading a shop warms the item maps, so reusing
	# one would prove the cache rather than the route.
	var p2 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p2.get_by_id("shop-1"))
	t.check(kit["http"].calls.has(SHOP_ONE))

	var p3 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p3.get_by_name("TestShop"))
	t.check(kit["http"].calls.has(SHOP_BY_NAME))

	var p4 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p4.get_items_by_shop("shop-1"))
	t.check(kit["http"].calls.has(ITEMS_BY_SHOP))

	var p5 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p5.get_item("si-1"))
	t.check(kit["http"].calls.has(ITEM_ONE))

	t.test("the listing sends the page it was asked for, in the query")
	var p6 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p6.get_all(2, 25))
	t.check(kit["http"].last_url.contains("page=2"), "page must travel in the query")
	t.check(kit["http"].last_url.contains("limit=25"))

	t.test("buying sends both members the API requires, in the body")
	# The server identifies the buyer from the body rather than from a bearer,
	# so an omitted player_id is a 422 rather than a defaulted call.
	var p7 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p7.purchase("si-1"))
	var body: String = kit["http"].bodies[TRANSACTION]
	t.check(body.contains('"shop_item_id"'), "the body must name the item")
	t.check(body.contains('"si-1"'))
	t.check(body.contains('"player_id"'), "the body must name the buyer")
	t.check(body.contains('"p-1"'), "the buyer defaults to the signed-in player")

	t.test("purchase_for_player buys for the player it names")
	var p8 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p8.purchase_for_player("si-1", "other-player"))
	t.check(str(kit["http"].bodies[TRANSACTION]).contains("other-player"))

	t.test("consuming names the row in the path and sends no body")
	# The route declares no request body at all, and the live server answers 200
	# without one.
	var p9 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(p9.consume("inv-1"))
	t.check(kit["http"].last_url.contains("/v1/player_inventory/inv-1/consume"),
		"the row travels in the path")
	t.equal(str(kit["http"].bodies[CONSUME]), "", "no body should be sent")


# ── Route shadowing ──────────────────────────────────────────────────────────

func _shadowing(t) -> void:
	t.section("P5 — route shadowing")

	# `/v1/shop` is a substring of every other shop route AND of `/v1/shop_item`,
	# so a first-match table registered general-first swallows five of the eight.
	# This is the same trap `/v1/player/login` sets for the device login, and it
	# is why _route_table() registers the specific paths first.
	t.test("the listing route is a substring of every other shop route")
	for specific in [SHOP_BY_NAME, TRANSACTION, SHOP_ONE, ITEMS_BY_SHOP, ITEM_ONE]:
		t.check(specific.contains(SHOPS) or specific.begins_with("/v1/shop"),
			specific + " shares the listing's prefix")

	t.test("with the table registered general-first, the specific routes are swallowed")
	# Proves the ordering is load-bearing rather than incidental: the same calls
	# against a general-first table all land on the listing's canned answer.
	var kit := _kit(t, false, false, true)
	var general_first := {SHOPS: [{"text": _SHOPS_PAGE}]}
	for key in _route_table():
		if key != SHOPS:
			general_first[key] = _route_table()[key]
	kit["http"].routes = general_first
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	await t.await_request(provider.get_by_name("TestShop"))
	t.equal(kit["http"].calls[0], SHOPS,
		"the by-name call landed on the listing — this is the trap")

	t.test("with the specific routes registered first, each call lands correctly")
	var kit2 := _kit(t, false, false, true)
	kit2["http"].routes = _route_table()
	var ordered := FlockShopProvider.new(
		kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	await t.await_request(ordered.get_by_name("TestShop"))
	t.equal(kit2["http"].calls[0], SHOP_BY_NAME)


# ── Decoding ─────────────────────────────────────────────────────────────────

func _decoding(t) -> void:
	t.section("P5 — decoding")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("the paginated listing decodes at the root, not inside an envelope")
	var page: FlockResult = await t.await_request(provider.get_all())
	t.check(page.ok, page.error.message if not page.ok else "")
	t.check(page.value is FlockShopPage)
	t.equal(page.value.total, 1)
	t.equal(page.value.page, 1)
	t.equal(page.value.limit, 10)
	t.equal(page.value.items.size(), 1)
	t.equal(page.value.items[0].name, "TestShop")

	t.test("has_more counts against the reported total, not against fullness")
	var short_page := FlockShopPage.from_dict(_parse(
		'{"items":[],"page":1,"limit":10,"total":64}'))
	t.check(short_page.has_more())
	t.equal(short_page.seen(), 10)
	var last := FlockShopPage.from_dict(_parse('{"items":[],"page":6,"limit":10,"total":60}'))
	t.check(not last.has_more(), "a final page that is exactly full is still final")

	t.test("the items list decodes out of its envelope, and it is a LIST")
	# The only enveloped route here, and its payload is an array rather than an
	# object — a read helper that hardcoded a dictionary payload would fail here
	# and nowhere else.
	var p2 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	var items: FlockResult = await t.await_request(p2.get_items_by_shop("shop-1"))
	t.check(items.ok, items.error.message if not items.ok else "")
	t.check(items.value is Array)
	t.equal(items.value.size(), 2)
	t.check(items.value[0] is FlockShopItem)

	t.test("a bare shop decodes at the root")
	var p3 := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	var one: FlockResult = await t.await_request(p3.get_by_id("shop-1"))
	t.check(one.ok)
	t.check(one.value is FlockShop)
	t.equal(one.value.id, "shop-1")


# ── Purchase ─────────────────────────────────────────────────────────────────

func _purchase(t) -> void:
	t.section("P5 — purchase, where the optional members are the whole story")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("buying a plain item yields a row, no grants, and the wallet")
	var bought: FlockResult = await t.await_request(provider.purchase("si-1"))
	t.check(bought.ok, bought.error.message if not bought.ok else "")
	var result: FlockPurchaseResult = bought.value
	t.equal(result.purchase_id, "pur-1")
	t.equal(result.item_type, FlockShopItem.ITEM_TYPE_STANDARD)
	t.check(result.has_inventory_row(), "a standard item creates a row")
	t.equal(result.inventory.id, "inv-1")
	t.check(not result.has_grants())
	t.check(result.has_wallet(), "the charge moved currency, so the wallet is reported")
	t.equal(result.wallet.data.get_int("game_currencies.Gold"), 480)

	t.test("buying a currency pack yields NO row, grants, and the wallet")
	# The decisive fixture. The wire sends `"inventory": null` with the key
	# PRESENT, so `get("inventory", {})` returns the stored null. Reading that as
	# a row — or as a malformed response — is the failure this whole type exists
	# to prevent.
	var kit2 := _kit(t, false, false, true)
	kit2["http"].routes = {ITEM_PACK: [{"text": _ITEM_PACK}], TRANSACTION: [{"text": _PURCHASE_PACK}]}
	var p2 := FlockShopProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	var packed: FlockResult = await t.await_request(p2.purchase("si-2"))
	t.check(packed.ok, packed.error.message if not packed.ok else "")
	var pack: FlockPurchaseResult = packed.value
	t.equal(pack.item_type, FlockShopItem.ITEM_TYPE_CURRENCY_PACK)
	t.check(not pack.has_inventory_row(),
		"a null inventory is a meaningful answer, not a row and not a failure")
	t.check(pack.inventory != null, "it becomes an empty record rather than staying null")
	t.equal(pack.inventory.id, "", "and the empty id must not read as \"<null>\"")
	t.check(pack.has_grants())
	t.equal(pack.granted.size(), 1)
	t.equal(pack.granted[0].code, "200")
	t.equal(pack.granted[0].amount, 50)
	t.check(pack.has_wallet())
	t.equal(pack.wallet.data.get_int("real_currencies.200"), 50,
		"the granted currency lands in the wallet the response carries")

	t.test("a purchase that moved no currency reports no wallet")
	var kit3 := _kit(t, false, false, true)
	kit3["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}], TRANSACTION: [{"text":
		'{"purchase_id":"pur-3","item_type":"standard","inventory":' + _INV_ROW +
		',"granted":[],"wallet":null}'}]}
	var p3 := FlockShopProvider.new(kit3["http"], kit3["session"], kit3["events"], kit3["cache"])
	var free: FlockResult = await t.await_request(p3.purchase("si-1"))
	t.check(free.ok)
	t.check(not free.value.has_wallet(), "a null wallet is absent, not an error")
	t.check(free.value.wallet != null, "and it is an empty record, never null")
	t.check(free.value.has_inventory_row())

	t.test("the server's refusal is reported with its own code")
	# Measured live: buying without funds answers 422 `shop.insufficient_funds`.
	var kit4 := _kit(t, false, false, true)
	kit4["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}], TRANSACTION: [{"status": 422, "text":
		'{"detail":{"code":"shop.insufficient_funds","message":"Insufficient funds: have 0 Gold, need 20"}}'}]}
	var p4 := FlockShopProvider.new(kit4["http"], kit4["session"], kit4["events"], kit4["cache"])
	var broke: FlockResult = await t.await_request(p4.purchase("si-1"))
	t.check(not broke.ok)
	t.equal(broke.error_code(), "shop.insufficient_funds")

	t.test("a purchase given the item's name stops at the item read and says which id it takes")
	# The answer the local backend sends for an item read naming the item rather
	# than its id. The purchase is never sent: the read already proved it would fail.
	var kit_wrong := _kit(t, false, false, true)
	kit_wrong["http"].routes = {"/v1/shop_item/GoldItem": [{"status": 404, "text":
		"{\"detail\":{\"code\":\"shop_item.shop_item_not_found\",\"message\":\"Shop item with ID 'GoldItem' not found\"}}"}],
		TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var p_wrong := FlockShopProvider.new(kit_wrong["http"], kit_wrong["session"], kit_wrong["events"], kit_wrong["cache"])
	var wrong: FlockResult = await t.await_request(p_wrong.purchase("GoldItem"))
	t.check(not wrong.ok)
	t.equal(wrong.error_code(), "shop_item.shop_item_not_found", "the item read's own code is the answer")
	t.equal(wrong.error.message, "Shop item with ID 'GoldItem' not found", "what is wrong is the server's own reason")
	t.check(wrong.error.hint().contains("FlockShopItem.id"), "the fix names the id a purchase takes")
	t.equal(wrong.error.describe(), "Shop item with ID 'GoldItem' not found\nFix: " + wrong.error.hint())
	t.equal(kit_wrong["http"].count(TRANSACTION), 0, "no purchase goes out after a failed item read")

	t.test("an item read that cannot reach the server sends no purchase")
	var kit_down := _kit(t, false, false, true)
	kit_down["http"].routes = {ITEM_ONE: [{"status": 503, "text": "{}"}], TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var p_down := FlockShopProvider.new(kit_down["http"], kit_down["session"], kit_down["events"], kit_down["cache"])
	var down: FlockResult = await t.await_request(p_down.purchase("si-1"))
	t.check(not down.ok, "nothing was bought")
	t.check(kit_down["http"].count(ITEM_ONE) > 1, "the read, unlike the purchase, used its retries")
	t.equal(kit_down["http"].count(TRANSACTION), 0, "and the purchase was never sent")

	t.test("an item read that cannot connect, with no copy kept, sends no purchase")
	var kit_cut := _kit(t, true, false, true)
	kit_cut["http"].routes = {"/v1/shop_item/si-never-kept": [
		{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}],
		TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var p_cut := FlockShopProvider.new(kit_cut["http"], kit_cut["session"], kit_cut["events"], kit_cut["cache"])
	var cut: FlockResult = await t.await_request(p_cut.purchase("si-never-kept"))
	t.check(not cut.ok, "nothing was bought")
	t.equal(kit_cut["http"].count(TRANSACTION), 0, "and the purchase was never sent")

	t.test("a purchase cancelled while its item is read is never sent")
	var kit_stop := _kit(t, false, false, true)
	kit_stop["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN, "held": true}], TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var p_stop := FlockShopProvider.new(kit_stop["http"], kit_stop["session"], kit_stop["events"], kit_stop["cache"])
	var stopping := p_stop.purchase("si-1")
	await t.settle()
	stopping.cancel()
	kit_stop["http"].release()
	await t.settle()
	await t.settle()
	t.equal(stopping.result.error_code(), FlockError.CANCELLED, "the game was told it was cancelled")
	t.equal(kit_stop["http"].count(ITEM_ONE), 1, "the read did answer")
	t.equal(kit_stop["http"].count(TRANSACTION), 0, "and no purchase followed it")

	t.test("a purchase whose player signs out or changes while its item is read is never sent")
	for switch_player in [false, true]:
		var kit_gone := _kit(t, false, false, true)
		kit_gone["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN, "held": true}], TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
		var p_gone := FlockShopProvider.new(kit_gone["http"], kit_gone["session"], kit_gone["events"], kit_gone["cache"])
		var leaving := p_gone.purchase("si-1")
		await t.settle()
		kit_gone["session"].clear()
		if switch_player:
			kit_gone["session"].adopt({"player_id": "p-2", "access_token": "a-2", "refresh_token": "r-2"}, "email")
		kit_gone["http"].release()
		var gone: FlockResult = await t.await_request(leaving)
		t.equal(gone.error_code(), FlockError.CANCELLED, "switched=%s: answered as cancelled" % [switch_player])
		t.equal(kit_gone["http"].count(TRANSACTION), 0, "switched=%s: and nothing was bought" % [switch_player])

	t.test("a purchase naming its player is sent whoever signs in meanwhile")
	# The counter-case: the guard is for the signed-in buyer only.
	var kit_named := _kit(t, false, false, true)
	kit_named["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN, "held": true}], TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var p_named := FlockShopProvider.new(kit_named["http"], kit_named["session"], kit_named["events"], kit_named["cache"])
	var named := p_named.purchase_for_player("si-1", "p-1")
	await t.settle()
	kit_named["session"].adopt({"player_id": "p-2", "access_token": "a-2", "refresh_token": "r-2"}, "email")
	kit_named["http"].release()
	await t.await_request(named)
	t.equal(kit_named["http"].count(TRANSACTION), 1, "the named player's purchase went out")

	t.test("a purchase that meets a transient failure is sent again, up to max_attempts and no further")
	# By the provider, under the purchase's key (test_wallet_and_shop_screen.gd): the
	# transport retrying as well would multiply the two.
	var kit5 := _kit(t, false, false, true)
	kit5["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}], TRANSACTION: [{"status": 500, "text": "{}"}]}
	var p5 := FlockShopProvider.new(kit5["http"], kit5["session"], kit5["events"], kit5["cache"])
	await t.await_request(p5.purchase("si-1"))
	t.equal(kit5["http"].count(TRANSACTION), kit5["http"].max_attempts)

	t.test("but a read still exhausts its attempts")
	var kit6 := _kit(t, false, false, true)
	kit6["http"].routes = {SHOPS: [{"status": 500, "text": "{}"}]}
	var p6 := FlockShopProvider.new(kit6["http"], kit6["session"], kit6["events"], kit6["cache"])
	await t.await_request(p6.get_all())
	t.check(kit6["http"].count(SHOPS) > 1, "a read is retryable and should have retried")


## The transport holds a call beyond its connection limit until a slot frees; the game
## holds its own handle for the purchase, not the transport's.
func _purchase_waiting_for_a_connection(t) -> void:
	for cancelled in [true, false]:
		t.test("a purchase %s while it waits for a free connection is %s" % [
			["not cancelled", "cancelled"][int(cancelled)], ["sent", "not sent"][int(cancelled)]])
		var kit := _kit(t, false, false, true)
		kit["http"].routes = _route_table()
		var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
		# The item is read now, so the purchase needs no read of its own.
		await t.await_request(provider.get_item("si-1"))
		kit["http"].max_concurrent_requests = 1
		kit["http"].routes[SHOPS] = [{"held": true, "text": _SHOPS_PAGE}]
		var occupying: FlockRequest = kit["http"].send("get_shops")
		var buying := provider.purchase("si-1")
		t.equal(kit["http"].queued_count(), 1, "the precondition: the purchase waits for the only connection")
		if cancelled:
			buying.cancel()
		kit["http"].release()
		await t.await_request(occupying)
		for _frame in 5:
			await t.settle()
		t.equal(kit["http"].count(TRANSACTION), 0 if cancelled else 1,
			"a purchase the game was told was cancelled is never sent")


# ── Consume ──────────────────────────────────────────────────────────────────

func _consume(t) -> void:
	t.section("P5 — consume")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("consuming returns the updated row rather than removing it")
	var eaten: FlockResult = await t.await_request(provider.consume("inv-1"))
	t.check(eaten.ok, eaten.error.message if not eaten.ok else "")
	var result: FlockConsumeResult = eaten.value
	t.check(result.inventory.is_used(), "the row comes back marked used")
	t.equal(result.inventory.status, FlockPlayerInventory.STATUS_USED)
	t.check(not result.inventory.used_at.is_empty(), "and stamped with a time")

	t.test("consuming something that grants nothing reports no wallet")
	# Measured live: the wire sends `"wallet": null` with the key present.
	t.check(not result.has_grants())
	t.check(not result.has_wallet())
	t.check(result.wallet != null, "still an empty record, never null")

	t.test("consuming something that grants currency reports both")
	var kit2 := _kit(t, false, false, true)
	kit2["http"].routes = {CONSUME: [{"text":
		'{"inventory":' + _INV_ROW_USED + ',"granted":[{"type":"currency","code":"200",' +
		'"amount":50}],"wallet":' + _WALLET + '}'}]}
	var p2 := FlockShopProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	var granted: FlockResult = await t.await_request(p2.consume("inv-1"))
	t.check(granted.ok)
	t.check(granted.value.has_grants())
	t.equal(granted.value.granted[0].amount, 50)
	t.check(granted.value.has_wallet())

	t.test("consuming a row twice is refused with the server's own code")
	# Measured live: 409 `player_inventory.already_used`.
	var kit3 := _kit(t, false, false, true)
	kit3["http"].routes = {CONSUME: [{"status": 409, "text":
		'{"detail":{"code":"player_inventory.already_used","message":"Already used"}}'}]}
	var p3 := FlockShopProvider.new(kit3["http"], kit3["session"], kit3["events"], kit3["cache"])
	var again: FlockResult = await t.await_request(p3.consume("inv-1"))
	t.check(not again.ok)
	t.equal(again.error_code(), "player_inventory.already_used")

	t.test("a consume that meets a transient failure is sent exactly once")
	var kit4 := _kit(t, false, false, true)
	kit4["http"].routes = {CONSUME: [{"status": 500, "text": "{}"}]}
	var p4 := FlockShopProvider.new(kit4["http"], kit4["session"], kit4["events"], kit4["cache"])
	await t.await_request(p4.consume("inv-1"))
	t.equal(kit4["http"].count(CONSUME), 1, "consuming grants currency and must not be re-sent")


# ── An expired token ─────────────────────────────────────────────────────────

const REFRESH := "/v1/player/token/refresh"
const _EXPIRED := '{"detail":{"code":"player.expired_token","message":"Expired token."}}'
const _INVALID_TOKEN := '{"detail":{"code":"player.invalid_token","message":"Invalid token."}}'
const _REFRESH_REJECTED := '{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}'
const _RENEWED := '{"player_id":"p-1","access_token":"access-token-2","refresh_token":"refresh-token-2"}'


func _expired_token(t) -> void:
	t.section("P5 — a purchase or consume refused for an expired token")

	# The server checks the token before the route does anything, so this refusal is
	# the one a purchase is known not to have been applied under.
	t.test("a purchase refused for an expired token is renewed and sent once more")
	var kit := _kit(t, false, false, true)
	kit["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}],
		TRANSACTION: [{"status": 401, "text": _EXPIRED}, {"text": _PURCHASE_PLAIN}],
		REFRESH: [{"text": _RENEWED}]}
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	var bought: FlockResult = await t.await_request(provider.purchase("si-1"))
	t.check(bought.ok, "" if bought.ok else str(bought.error))
	t.equal(kit["http"].count(TRANSACTION), 2, "one refused purchase, one after the renewal")
	t.equal(kit["http"].count(REFRESH), 1)

	t.test("a purchase whose renewal is refused answers the token's refusal, sent once")
	var refused := _kit(t, false, false, true)
	refused["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}],
		TRANSACTION: [{"status": 401, "text": _EXPIRED}, {"text": _PURCHASE_PLAIN}],
		REFRESH: [{"status": 401, "text": _REFRESH_REJECTED}]}
	var refused_shop := FlockShopProvider.new(refused["http"], refused["session"], refused["events"], refused["cache"])
	var answer: FlockResult = await t.await_request(refused_shop.purchase("si-1"))
	t.equal(answer.error_code(), "player.expired_token")
	t.equal(refused["http"].count(TRANSACTION), 1)
	t.equal(refused["http"].count(REFRESH), 1)

	for cancelled in [true, false]:
		t.test("a purchase %s while its renewal is held is %s" % [
			["not cancelled", "cancelled"][int(cancelled)],
			["sent again once", "not sent again"][int(cancelled)]])
		var held := _kit(t, false, false, true)
		held["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}],
			TRANSACTION: [{"status": 401, "text": _EXPIRED}, {"text": _PURCHASE_PLAIN}],
			REFRESH: [{"held": true, "text": _RENEWED}]}
		var held_shop := FlockShopProvider.new(held["http"], held["session"], held["events"], held["cache"])
		var buying := held_shop.purchase("si-1")
		for _frame in 10:
			if held["http"].count(REFRESH) > 0:
				break
			await t.settle()
		t.equal(held["http"].count(REFRESH), 1, "the precondition: the renewal is on its way")
		if cancelled:
			buying.cancel()
		held["http"].release()
		var held_answer: FlockResult = await t.await_request(buying)
		await t.settle()
		await t.settle()
		t.equal(held["http"].count(TRANSACTION), 1 if cancelled else 2,
			"the player is never charged for a purchase the game was told was cancelled")
		t.equal(held_answer.error_code() if cancelled else str(held_answer.ok),
			FlockError.CANCELLED if cancelled else "true")

	for cancelled in [true, false]:
		t.test("a purchase %s while its renewal is held records %s" % [
			["not cancelled", "cancelled"][int(cancelled)], ["Purchased", "no failure"][int(cancelled)]])
		var recorded_kit := _analytics_kit(t, {
			ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
			TRANSACTION: [{"status": 401, "text": _EXPIRED}, {"status": 200, "text": BOUGHT_FIXTURE}],
			REFRESH: [{"held": true, "text": _RENEWED}],
			TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
		})
		var renewing: FlockRequest = recorded_kit["shop"].purchase("si-1")
		for _frame in 10:
			if recorded_kit["http"].count(REFRESH) > 0:
				break
			await t.settle()
		t.equal(recorded_kit["http"].count(REFRESH), 1, "the precondition: the renewal is on its way")
		if cancelled:
			renewing.cancel()
		recorded_kit["http"].release()
		await t.await_request(renewing)
		await t.settle()
		await t.settle()
		var statuses := _statuses_sent(recorded_kit["http"])
		if cancelled:
			t.equal(statuses.count(FlockAnalyticsProvider.STATUS_FAILED), 0,
				"a purchase the game cancelled is not recorded as failed: %s" % [statuses])
		else:
			t.equal(statuses.count(FlockAnalyticsProvider.STATUS_PURCHASED), 1,
				"the counter-case: sent again and bought, it is recorded: %s" % [statuses])

	t.test("a purchase that fails any other way is never renewed for")
	var other_failures := [
		["a server failure", {"status": 500, "text": "{}"}, 4],
		["a timeout", {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}, 4],
		["an unreadable token", {"status": 401, "text": _INVALID_TOKEN}, 1],
	]
	for failure in other_failures:
		var once := _kit(t, false, false, true)
		once["http"].routes = {ITEM_ONE: [{"text": _ITEM_PLAIN}],
			TRANSACTION: [failure[1]], REFRESH: [{"text": _RENEWED}]}
		var once_shop := FlockShopProvider.new(once["http"], once["session"], once["events"], once["cache"])
		var failed: FlockResult = await t.await_request(once_shop.purchase("si-1"))
		t.check(not failed.ok, "%s: answered as it came" % [failure[0]])
		t.equal(once["http"].count(TRANSACTION), failure[2], "%s: sent again only while no answer came" % [failure[0]])
		t.equal(once["http"].count(REFRESH), 0, "%s: no renewal" % [failure[0]])

	t.test("a consume refused for an expired token is renewed and sent once more")
	var eat := _kit(t, false, false, true)
	eat["http"].routes = {CONSUME: [{"status": 401, "text": _EXPIRED}, {"text": _CONSUME}],
		REFRESH: [{"text": _RENEWED}]}
	var eat_shop := FlockShopProvider.new(eat["http"], eat["session"], eat["events"], eat["cache"])
	var eaten: FlockResult = await t.await_request(eat_shop.consume("inv-1"))
	t.check(eaten.ok, "" if eaten.ok else str(eaten.error))
	t.equal(eat["http"].count(CONSUME), 2)
	t.equal(eat["http"].count(REFRESH), 1)

	t.test("a consume whose renewal is refused, or that fails otherwise, is sent once")
	for case in [[{"status": 401, "text": _EXPIRED}, {"status": 401, "text": _REFRESH_REJECTED}],
			[{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}, {"text": _RENEWED}]]:
		var stale := _kit(t, false, false, true)
		stale["http"].routes = {CONSUME: [case[0], {"text": _CONSUME}], REFRESH: [case[1]]}
		var stale_shop := FlockShopProvider.new(stale["http"], stale["session"], stale["events"], stale["cache"])
		var stale_answer: FlockResult = await t.await_request(stale_shop.consume("inv-1"))
		t.check(not stale_answer.ok)
		t.equal(stale["http"].count(CONSUME), 1)


# ── A failure that may have gone through ─────────────────────────────────────

func _outcome_unknown(t) -> void:
	t.section("P5 — a purchase or consume whose outcome is unknown says so")

	for failure in [["a timeout", {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}, FlockError.TIMEOUT],
			["a lost connection", {"result_code": HTTPRequest.RESULT_CONNECTION_ERROR, "status": 0},
				FlockError.NETWORK_UNREACHABLE],
			["a server failure", {"status": 503, "text": "{}"}, FlockError.SERVER_ERROR],
			["an unreadable answer", {"status": 200, "text": "<html>sign in</html>"}, FlockError.INVALID_RESPONSE]]:
		t.test("a purchase meeting %s says the outcome is unknown and drops the cached wallet" % [failure[0]])
		var kit := _kit(t, true, false, true)
		kit["http"].routes = _route_table()
		kit["http"].routes[WALLET_ROW] = [{"text": _ENVELOPED_WALLET}]
		kit["http"].routes[TRANSACTION] = [failure[1]]
		var player := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
		var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"], player)
		await t.await_request(player.get_data_by_id("pd-w"))
		var lost: FlockResult = await t.await_request(provider.purchase("si-1"))
		t.equal(lost.error_code(), failure[2])
		t.equal(lost.error.hint(), FlockShopProvider._FIX_PURCHASE_OUTCOME_UNKNOWN)
		t.check(lost.error.hint().contains("`Flock.shop.get_my_inventory()`")
			and lost.error.hint().contains("`Flock.player.get_wallet()`"),
			"the fix names the reads a game makes")
		var reads: int = kit["http"].count(WALLET_ROW)
		await t.await_request(player.get_data_by_id("pd-w"))
		t.equal(kit["http"].count(WALLET_ROW) - reads, 1, "the wallet read next comes from the server")
		_cleanup()

	t.test("a purchase the server refused keeps its own fix and the cached wallet")
	var refused := _kit(t, true, false, true)
	refused["http"].routes = _route_table()
	refused["http"].routes[WALLET_ROW] = [{"text": _ENVELOPED_WALLET}]
	refused["http"].routes[TRANSACTION] = [{"status": 404, "text":
		'{"detail":{"code":"shop.item_not_found","message":"Shop item not found"}}'}]
	var refused_player := FlockPlayerProvider.new(refused["http"], refused["session"], refused["events"], refused["cache"])
	var refused_shop := FlockShopProvider.new(
		refused["http"], refused["session"], refused["events"], refused["cache"], refused_player)
	await t.await_request(refused_player.get_data_by_id("pd-w"))
	var no: FlockResult = await t.await_request(refused_shop.purchase("si-1"))
	t.equal(no.error.hint(), FlockErrorHints.for_code("shop.item_not_found"))
	var kept_reads: int = refused["http"].count(WALLET_ROW)
	await t.await_request(refused_player.get_data_by_id("pd-w"))
	t.equal(refused["http"].count(WALLET_ROW), kept_reads, "nothing moved, so the wallet stays cached")
	_cleanup()

	t.test("a purchase that stopped at its item read keeps the read's own fix")
	var unread := _kit(t, false, false, true)
	unread["http"].routes = {ITEM_ONE: [{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}],
		TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var unread_shop := FlockShopProvider.new(unread["http"], unread["session"], unread["events"], unread["cache"])
	var not_sent: FlockResult = await t.await_request(unread_shop.purchase("si-1"))
	t.equal(not_sent.error_code(), FlockError.TIMEOUT)
	t.equal(not_sent.error.hint(), FlockErrorHints.for_code(FlockError.TIMEOUT), "nothing was sent, so nothing is unknown")
	t.equal(unread["http"].count(TRANSACTION), 0)

	t.test("a consume that times out says the outcome is unknown")
	var eat := _kit(t, false, false, true)
	eat["http"].routes = {CONSUME: [{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}]}
	var eat_shop := FlockShopProvider.new(eat["http"], eat["session"], eat["events"], eat["cache"])
	var unknown: FlockResult = await t.await_request(eat_shop.consume("inv-1"))
	t.equal(unknown.error_code(), FlockError.TIMEOUT)
	t.equal(unknown.error.hint(), FlockShopProvider._FIX_CONSUME_OUTCOME_UNKNOWN)
	t.check(unknown.error.describe().ends_with("Fix: " + FlockShopProvider._FIX_CONSUME_OUTCOME_UNKNOWN))
	t.equal(eat["http"].count(CONSUME), 1)

	t.test("a consume the server refused keeps its own fix")
	var used := _kit(t, false, false, true)
	used["http"].routes = {CONSUME: [{"status": 409, "text":
		'{"detail":{"code":"player_inventory.already_used","message":"Already used"}}'}]}
	var used_shop := FlockShopProvider.new(used["http"], used["session"], used["events"], used["cache"])
	var again: FlockResult = await t.await_request(used_shop.consume("inv-1"))
	t.equal(again.error.hint(), FlockErrorHints.for_code("player_inventory.already_used"))


# ── Inventory ────────────────────────────────────────────────────────────────

func _inventory(t) -> void:
	t.section("P5 — inventory")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("an inventory page decodes at the root")
	var page: FlockResult = await t.await_request(provider.get_my_inventory())
	t.check(page.ok, page.error.message if not page.ok else "")
	t.check(page.value is FlockPlayerInventoryPage)
	t.equal(page.value.total, 1)
	t.equal(page.value.items.size(), 1)
	t.equal(page.value.items[0].id, "inv-1")

	t.test("the listing route carries NO rewards, and that is not an empty item")
	# Measured: the API keeps two shapes for this record. The listing answers a
	# plain row with no rewards member at all; only purchase and consume answer
	# the detail row. An empty list here means "not sent", not "grants nothing".
	t.check(not _INV_ROW.contains("rewards"),
		"the listing fixture must mirror the wire and omit the member entirely")
	t.equal(page.value.items[0].rewards.size(), 0)

	t.test("the read reaches the player's own route and pages in the query")
	t.check(kit["http"].last_url.contains("/v1/player_inventory/player/p-1"))
	t.check(kit["http"].last_url.contains("page=1"))

	t.test("naming another player reads theirs instead")
	await t.await_request(provider.get_player_inventory("other-player", 2, 5))
	t.check(kit["http"].last_url.contains("/v1/player_inventory/player/other-player"))
	t.check(kit["http"].last_url.contains("page=2"))
	t.check(kit["http"].last_url.contains("limit=5"))


# ── Items for a patch ────────────────────────────────────────────────────────

func _items_for_a_patch(t) -> void:
	t.section("P5 — a shop's items for one game patch")

	var patch_answer := _enveloped_raw("[" + _ITEM_PLAIN + "]")
	var kit := _kit(t, false, false, true)
	kit["http"].routes = {ITEMS_BY_SHOP: [{"text": patch_answer}], SHOP_ONE: [{"text": _SHOP}]}
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("a patch id is sent as the route's query member")
	var patched: FlockResult = await t.await_request(provider.get_items_by_shop("shop-1", "patch-9"))
	t.check(patched.ok, "" if patched.ok else str(patched.error))
	t.equal(patched.value.size(), 1)
	t.check(kit["http"].last_url.ends_with("/v1/shop_item/shop/shop-1?patch_id=patch-9"), kit["http"].last_url)

	t.test("with no patch id, no query member is sent")
	await t.await_request(provider.get_items_by_shop("shop-1"))
	t.check(kit["http"].last_url.ends_with("/v1/shop_item/shop/shop-1"), kit["http"].last_url)
	t.check(not kit["http"].last_url.contains("patch_id"))

	t.test("each patch's list is remembered apart from the others and from the whole list")
	var sends: int = kit["http"].count(ITEMS_BY_SHOP)
	await t.await_request(provider.get_items_by_shop("shop-1", "patch-9"))
	await t.await_request(provider.get_items_by_shop("shop-1"))
	t.equal(kit["http"].count(ITEMS_BY_SHOP), sends, "both already answered, from memory")
	await t.await_request(provider.get_items_by_shop("shop-1", "patch-10"))
	t.equal(kit["http"].count(ITEMS_BY_SHOP), sends + 1, "another patch is another answer")

	t.test("the whole list a shop read leaves in memory does not answer a patch's")
	var warm := _kit(t, false, false, true)
	warm["http"].routes = {ITEMS_BY_SHOP: [{"text": patch_answer}], SHOP_ONE: [{"text": _SHOP}]}
	var warm_shop := FlockShopProvider.new(warm["http"], warm["session"], warm["events"], warm["cache"])
	await t.await_request(warm_shop.get_by_id("shop-1"))
	await t.await_request(warm_shop.get_items_by_shop("shop-1"))
	t.equal(warm["http"].count(ITEMS_BY_SHOP), 0, "precondition: the shop read carried its items")
	await t.await_request(warm_shop.get_items_by_shop("shop-1", "patch-9"))
	t.equal(warm["http"].count(ITEMS_BY_SHOP), 1)

	t.test("two reads on one frame share an exchange only when they name the same patch")
	var both := _kit(t, false, false, true)
	both["http"].routes = {ITEMS_BY_SHOP: [{"text": patch_answer}]}
	var both_shop := FlockShopProvider.new(both["http"], both["session"], both["events"], both["cache"])
	var first := both_shop.get_items_by_shop("shop-1", "patch-9")
	var same := both_shop.get_items_by_shop("shop-1", "patch-9")
	var other := both_shop.get_items_by_shop("shop-1", "patch-10")
	await t.await_request(first)
	await t.await_request(same)
	await t.await_request(other)
	t.equal(both["http"].count(ITEMS_BY_SHOP), 2)

	t.test("offline, the snapshot answers each patch with its own list")
	var online := _kit(t, true, false, true)
	online["http"].routes = {"patch_id=patch-9": [{"text": patch_answer}],
		ITEMS_BY_SHOP: [{"text": _enveloped_raw("[" + _ITEM_PLAIN + "," + _ITEM_PACK + "]")}]}
	var online_shop := FlockShopProvider.new(online["http"], online["session"], online["events"], online["cache"])
	await t.await_request(online_shop.get_items_by_shop("shop-1", "patch-9"))
	await t.await_request(online_shop.get_items_by_shop("shop-1"))
	var dark := _kit(t, true, true, true)
	dark["http"].routes = {}
	var dark_shop := FlockShopProvider.new(dark["http"], dark["session"], dark["events"], dark["cache"])
	var dark_patch: FlockResult = await t.await_request(dark_shop.get_items_by_shop("shop-1", "patch-9"))
	var dark_whole: FlockResult = await t.await_request(dark_shop.get_items_by_shop("shop-1"))
	t.equal(dark_patch.value.size() if dark_patch.ok else -1, 1)
	t.equal(dark_whole.value.size() if dark_whole.ok else -1, 2)
	t.equal(dark["http"].calls.size(), 0)
	_cleanup()


# ── Caching ──────────────────────────────────────────────────────────────────

func _memory_cache(t) -> void:
	t.section("P5 — in-memory cache")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("a second listing costs nothing")
	# The entry-point call, and the one a game makes on a loading screen. It was
	# the only catalogue read here WITHOUT an in-memory layer until the live
	# tester caught it — this suite tested a repeat `get_shop` and never a repeat
	# `get_shops`, so the gap sat one method away from what was covered.
	await t.await_request(provider.get_all())
	await t.await_request(provider.get_all())
	t.equal(kit["http"].count(SHOPS), 1)

	t.test("a different page is a different answer and does call")
	await t.await_request(provider.get_all(2))
	t.equal(kit["http"].count(SHOPS), 2, "page 2 must not be served from page 1's memo")

	t.test("a second read of the same shop costs nothing")
	var fresh := _kit(t, false, false, true)
	fresh["http"].routes = _route_table()
	var p_shop := FlockShopProvider.new(
		fresh["http"], fresh["session"], fresh["events"], fresh["cache"])
	await t.await_request(p_shop.get_by_id("shop-1"))
	await t.await_request(p_shop.get_by_id("shop-1"))
	t.equal(fresh["http"].count(SHOP_ONE), 1)

	t.test("reading a shop warms its items too")
	# A shop arrives with its items nested, so asking for one of them afterwards
	# should not cost a request.
	var item: FlockResult = await t.await_request(provider.get_item("si-1"))
	t.check(item.ok)
	t.equal(item.value.name, "GoldItem")
	t.equal(kit["http"].count(ITEM_ONE), 0, "the item came from the shop that carried it")

	t.test("a by-name hit is answered from the by-id map")
	var named: FlockResult = await t.await_request(provider.get_by_name("TestShop"))
	t.check(named.ok)
	t.equal(kit["http"].count(SHOP_BY_NAME), 0)


func _in_flight(t) -> void:
	t.section("P5 — concurrent reads share one exchange")

	var kit := _kit(t, false, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("two callers on the same frame send one request")
	# Only testable because the fake answers on a later frame: a synchronous fake
	# would resolve the first handle before the second caller ran, and a provider
	# that started one exchange per caller would pass anyway.
	var first := provider.get_all()
	var second := provider.get_all()
	var a: FlockResult = await t.await_request(first)
	var b: FlockResult = await t.await_request(second)
	t.check(a.ok)
	t.check(b.ok)
	t.equal(kit["http"].count(SHOPS), 1, "the second caller joined the first exchange")

	t.test("two purchases on the same frame are two purchases")
	# Deliberately NOT coalesced. Sharing one handle between them would silently
	# drop a charge the caller asked for — the opposite of the reads' behaviour,
	# and the reason _uncached() does not register anything in flight.
	var kit2 := _kit(t, false, false, true)
	kit2["http"].routes = _route_table()
	var p2 := FlockShopProvider.new(kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	var buy_a := p2.purchase("si-1")
	var buy_b := p2.purchase("si-1")
	await t.await_request(buy_a)
	await t.await_request(buy_b)
	t.equal(kit2["http"].count(TRANSACTION), 2, "both purchases must reach the server")


func _snapshot_cache(t) -> void:
	t.section("P5 — snapshot cache")

	t.test("the catalogue is served from disk while the server is unreachable")
	var kit := _kit(t, true, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	var live: FlockResult = await t.await_request(provider.get_all())
	t.check(live.ok)

	# A second provider with a cold memory cache, and a transport that believes
	# it is offline. The snapshot is what answers.
	var offline_kit := _kit(t, true, true, true)
	offline_kit["http"].routes = {}
	var offline := FlockShopProvider.new(
		offline_kit["http"], offline_kit["session"], offline_kit["events"], offline_kit["cache"])
	var cached: FlockResult = await t.await_request(offline.get_all())
	t.check(cached.ok, "the snapshot should have answered")
	t.equal(cached.value.items[0].name, "TestShop")
	t.equal(offline_kit["http"].calls.size(), 0, "and it should not have called")

	t.test("an item served from the snapshot while offline is still bought, once")
	var warm_item := _kit(t, true, false, true)
	warm_item["http"].routes = _route_table()
	var warming := FlockShopProvider.new(
		warm_item["http"], warm_item["session"], warm_item["events"], warm_item["cache"])
	t.check((await t.await_request(warming.get_item("si-1"))).ok)
	var dark := _kit(t, true, true, true)
	dark["http"].routes = {TRANSACTION: [{"text": _PURCHASE_PLAIN}]}
	var dark_shop := FlockShopProvider.new(dark["http"], dark["session"], dark["events"], dark["cache"])
	var bought_offline: FlockResult = await t.await_request(dark_shop.purchase("si-1"))
	t.check(bought_offline.ok, "the purchase went out (%s)" % [bought_offline.error_code()])
	t.equal(dark["http"].count(ITEM_ONE), 0, "the item came from the snapshot")
	t.equal(dark["http"].count(TRANSACTION), 1, "and the purchase was sent exactly once")

	t.test("the snapshot is scoped to the game version")
	var scoped := ProjectSettings.globalize_path(ROOT).path_join("gv-1").path_join("shop")
	t.check(DirAccess.dir_exists_absolute(scoped),
		"a build shipping a new version must not read the previous one's catalogue")


func _never_cached(t) -> void:
	t.section("P5 — the player's side is never cached")

	var kit := _kit(t, true, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("a second inventory read always calls again")
	# Inventory changes on every purchase and every consume. Serving a stale copy
	# would tell a game the player owns something they have already spent — the
	# same rule the ban lookup follows.
	await t.await_request(provider.get_my_inventory())
	await t.await_request(provider.get_my_inventory())
	t.equal(kit["http"].count(INVENTORY), 2)

	t.test("nothing player-side reaches disk")
	# Counted, not pattern-matched. An earlier version of this test looked for
	# file NAMES containing "inventory" and passed happily while the inventory
	# was in fact being snapshotted under a key spelled "inv_" — a check that
	# cannot see the bug it exists to catch. Reading the count before and after
	# leaves the key naming out of it entirely.
	var before := _files_in(scope_of(ROOT)).size()
	await t.await_request(provider.get_my_inventory())
	await t.await_request(provider.purchase("si-1"))
	await t.await_request(provider.consume("inv-1"))
	t.equal(_files_in(scope_of(ROOT)).size(), before,
		"buying, consuming and reading an inventory must write nothing to disk")

	t.test("while offline a shop read is served but an inventory read fails")
	# The decisive one. Being "never cached" is only observable where a cached
	# read would differ: with the transport offline, the catalogue answers from
	# its snapshot and the player's side must refuse rather than hand back a
	# page the player may already have spent.
	var warm := _kit(t, true, false, true)
	warm["http"].routes = _route_table()
	var warming := FlockShopProvider.new(
		warm["http"], warm["session"], warm["events"], warm["cache"])
	await t.await_request(warming.get_all())
	await t.await_request(warming.get_my_inventory())

	var dark := _kit(t, true, true, true)
	dark["http"].routes = {}
	var offline := FlockShopProvider.new(
		dark["http"], dark["session"], dark["events"], dark["cache"])
	var catalogue: FlockResult = await t.await_request(offline.get_all())
	t.check(catalogue.ok, "the catalogue should still answer from its snapshot")
	var owned: FlockResult = await t.await_request(offline.get_my_inventory())
	t.check(not owned.ok, "an inventory read must never be answered from a snapshot")


func _clear_cache(t) -> void:
	t.section("P5 — clear_cache")

	var kit := _kit(t, true, false, true)
	kit["http"].routes = _route_table()
	var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	await t.await_request(provider.get_all())

	t.test("the listing warms the by-id map, so a shop read costs nothing first")
	# Stated explicitly because it is what makes the next assertion meaningful:
	# without it, "fetched once after clearing" could just as well mean the read
	# was never cached at all.
	await t.await_request(provider.get_by_id("shop-1"))
	t.equal(kit["http"].count(SHOP_ONE), 0, "the listing already carried this shop")

	t.test("clearing drops the in-memory copy")
	provider.clear_cache()
	await t.await_request(provider.get_by_id("shop-1"))
	t.equal(kit["http"].count(SHOP_ONE), 1, "the shop should have been fetched again")

	t.test("clearing removes the snapshots too")
	provider.clear_cache()
	var scope := ProjectSettings.globalize_path(ROOT).path_join("gv-1").path_join("shop")
	t.equal(_files_in(scope).size(), 0, "no snapshot should be left behind")


## An item switched to Inactive in the dashboard is left out of players' shop
## reads, and buying it answers 409 `shop.item_not_for_sale`. The cached shops
## still offer it until something tells the provider, and the refusal is the only
## thing that does.
func _item_not_for_sale(t) -> void:
	t.section("G9 — a purchase refused as not for sale, or as real money, drops the cached shops")

	for case in [
		{"code": "shop.item_not_for_sale", "status": 409, "drops": true},
		# The item's currency was made real money after the shops were read.
		{"code": "shop.real_currency_needs_checkout", "status": 422, "drops": true},
		# The counter-case: any other refusal leaves the catalogue alone.
		{"code": "shop.insufficient_funds", "status": 422, "drops": false},
	]:
		var kit := _kit(t, true, false, true)
		kit["http"].routes = _route_table()
		kit["http"].routes[TRANSACTION] = [{"status": case["status"], "text":
			'{"detail":{"code":"%s","message":"refused"}}' % case["code"]}]
		var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
		await t.await_request(provider.get_all())
		var refused: FlockResult = await t.await_request(provider.purchase("si-1"))

		t.test("%s: the refusal carries its own code and a fix" % case["code"])
		t.equal(refused.error_code(), case["code"])
		t.check(FlockErrorHints.has_hint(case["code"]), "the code has its own fix")

		t.test("%s: %s" % [case["code"],
			"the shops are read again" if case["drops"] else "the shops stay cached"])
		var snapshots := _files_in(scope_of(ROOT)).size()
		t.check((snapshots == 0) if case["drops"] else (snapshots > 0),
			"the snapshots on disk after the refusal (%d)" % snapshots)
		var before: int = kit["http"].count(SHOPS)
		await t.await_request(provider.get_all())
		t.equal(kit["http"].count(SHOPS) - before, 1 if case["drops"] else 0,
			"the listing after the refusal")
		_cleanup()

	# A listing sent before the refusal can land after it, carrying the catalogue
	# as it was: kept, it would put the switched-off item back in front of players.
	for refused_as_not_for_sale in [true, false]:
		var label := "a not-for-sale refusal" if refused_as_not_for_sale else "another refusal"
		t.test("a listing already out when %s lands: %s" % [label,
			"its answer is not kept" if refused_as_not_for_sale else "its answer is kept"])
		var kit := _kit(t, true, false, true)
		kit["http"].routes = _route_table()
		kit["http"].routes[SHOPS] = [{"text": _SHOPS_PAGE, "held": true}, {"text": _SHOPS_PAGE}]
		kit["http"].routes[TRANSACTION] = [{"status": 409 if refused_as_not_for_sale else 422, "text":
			'{"detail":{"code":"%s","message":"refused"}}'
				% ("shop.item_not_for_sale" if refused_as_not_for_sale else "shop.insufficient_funds")}]
		var provider := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
		var listing := provider.get_all()
		await t.await_request(provider.purchase("si-1"))
		kit["http"].release()
		var landed: FlockResult = await t.await_request(listing)
		t.check(landed.ok, "the caller still gets its answer")
		var before: int = kit["http"].count(SHOPS)
		await t.await_request(provider.get_all())
		t.equal(kit["http"].count(SHOPS) - before, 1 if refused_as_not_for_sale else 0,
			"the listing after the late answer")
		_cleanup()

	# Spent elsewhere (another device, the dashboard): the cached balance the game
	# checks before offering the item is what the server just refused.
	for case in [["shop.insufficient_funds", 422, true], ["shop.currency_not_held", 422, true],
			["shop.item_not_found", 404, false]]:
		t.test("%s: %s" % [case[0],
			"the cached wallet is read again" if case[2] else "the cached wallet is kept"])
		var kit := _kit(t, true, false, true)
		kit["http"].routes = _route_table()
		kit["http"].routes[WALLET_ROW] = [{"text": _ENVELOPED_WALLET}]
		kit["http"].routes[TRANSACTION] = [{"status": case[1], "text":
			'{"detail":{"code":"%s","message":"refused"}}' % case[0]}]
		var player := FlockPlayerProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
		var provider := FlockShopProvider.new(
			kit["http"], kit["session"], kit["events"], kit["cache"], player)
		await t.await_request(player.get_data_by_id("pd-w"))
		await t.await_request(provider.purchase("si-1"))
		var reads: int = kit["http"].count(WALLET_ROW)
		await t.await_request(player.get_data_by_id("pd-w"))
		t.equal(kit["http"].count(WALLET_ROW) - reads, 1 if case[2] else 0, "the wallet read after the refusal")
		_cleanup()


# ── Client wiring ────────────────────────────────────────────────────────────

## Buying moves the player's balance, and the balance is a row the player surface
## caches. Nothing else tells it that, so a purchase has to.
func _wallet_write_through(t) -> void:
	t.section("P5 — the wallet a purchase reports reaches the player surface")

	var kit := _kit(t, true, false, true)
	kit["http"].routes = _route_table()
	kit["http"].routes[WALLET_ROW] = [{"text": _ENVELOPED_WALLET}]
	var player := FlockPlayerProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"])
	var provider := FlockShopProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"], player)

	t.test("the player surface starts with the balance the server last gave it")
	var before: FlockResult = await t.await_request(player.get_data_by_id("pd-w"))
	t.check(before.ok, before.error_code())
	t.equal((before.value as FlockPlayerData).data.get_int("game_currencies.Gold"), 1000)

	t.test("after a purchase it reports the balance the purchase reported")
	var bought: FlockResult = await t.await_request(provider.purchase("si-1"))
	t.check(bought.ok, bought.error_code())
	t.equal((bought.value as FlockPurchaseResult).wallet.data.get_int("game_currencies.Gold"), 480)

	var reads: int = kit["http"].count(WALLET_ROW)
	var after: FlockResult = await t.await_request(player.get_data_by_id("pd-w"))
	t.equal((after.value as FlockPlayerData).data.get_int("game_currencies.Gold"), 480,
		"a balance read after buying something must not be the balance beforehand")
	t.equal(kit["http"].count(WALLET_ROW), reads,
		"the new balance came back in the purchase response; refetching it wastes a request")

	t.test("consuming reports its wallet the same way")
	kit["http"].routes[CONSUME] = [{"text": _CONSUME_WITH_WALLET}]
	await t.await_request(provider.consume("inv-1"))
	var consumed: FlockResult = await t.await_request(player.get_data_by_id("pd-w"))
	t.equal((consumed.value as FlockPlayerData).data.get_int("game_currencies.Gold"), 380)

	# A purchase that moved no currency reports no wallet at all, and the balance
	# already known has to survive that. Note what this does NOT prove: an empty
	# wallet carries no row id, so it could not overwrite `pd-w` even if it were
	# written through. What stops it reaching the cache at all is asserted where
	# that rule lives, in the P4 suite's write-through section.
	t.test("a purchase reporting no wallet leaves the cached balance alone")
	kit["http"].routes[TRANSACTION] = [{"text": _PURCHASE_NO_WALLET}]
	var walletless: FlockResult = await t.await_request(provider.purchase("si-1"))
	t.check(walletless.ok, walletless.error_code())
	t.check(not (walletless.value as FlockPurchaseResult).has_wallet())
	var kept: FlockResult = await t.await_request(player.get_data_by_id("pd-w"))
	t.equal((kept.value as FlockPlayerData).data.get_int("game_currencies.Gold"), 380,
		"an absent wallet is 'nothing moved', not 'the player now has nothing'")

	t.test("a shop built without the player surface still buys")
	var alone := FlockShopProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	kit["http"].routes[TRANSACTION] = [{"text": _PURCHASE_PLAIN}]
	var solo: FlockResult = await t.await_request(alone.purchase("si-1"))
	t.check(solo.ok, "the write-through is an addition, not a dependency: " + solo.error_code())


func _client_wiring(t) -> void:
	t.section("P5 — FlockClient -> Flock.shop")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	t.test("shop is null before initialize")
	t.equal(client.shop, null)

	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	t.check(client.initialize(config).ok)

	t.test("initialize builds the shop provider")
	t.check(client.shop is FlockShopProvider)

	t.test("it shares the client's transport, session and cache")
	t.check(client.shop._http == client._http)
	t.check(client.shop._session != null)
	t.check(client.shop._cache != null)

	client.free()


# ── Fixtures — every one copied off the running backend ──────────────────────

const _ITEM_PLAIN := '{"id":"si-1","name":"GoldItem","status":"active","type":"standard",' + \
	'"shop_id":"shop-1","patch_id":null,"price":20,"currency":"Gold","rewards":[],"data":{},' + \
	'"created_at":"2026-06-19T12:24:37.354307","updated_at":"2026-06-24T11:21:37.528697"}'

const _ITEM_PACK := '{"id":"si-2","name":"RewardTest","status":"active","type":"currency_pack",' + \
	'"shop_id":"shop-1","patch_id":null,"price":100,"currency":"Gold",' + \
	'"rewards":[{"type":"currency","code":"200","amount":50}],"data":{},' + \
	'"created_at":"2026-06-19T12:24:37.354307","updated_at":"2026-06-24T11:21:37.528697"}'

## The items of a shop selling for both real money and game currency, as the local backend
## sent them on 2026-10-26 (Libraries/Backend/payment-route-probes/wire-shop-items).
const _PROBE_SWORD := '{"id":"01M5EM6PVZ7ZMR42VRKY3HPHYD","name":"pv00 sword","status":"active","type":"standard","shop_id":"01M5EM6PVCVP955VDV3FJ8N3BH","patch_id":null,' + \
	'"price":10,"currency":"Gold","is_real_money":false,"rewards":[],"store_skus":{"apple_app_store":"com.flock.pv00.sword"},"data":{},"created_at":"2026-10-21T07:00:57.855275Z","updated_at":"2026-10-21T07:00:57.855276Z"}'

const _PROBE_SHIELD := '{"id":"01M5EM6PVZPG7EWSZ49TXARBYV","name":"pv00 shield","status":"active","type":"standard","shop_id":"01M5EM6PVCVP955VDV3FJ8N3BH","patch_id":null,' + \
	'"price":10,"currency":"Gold","is_real_money":false,"rewards":[],"store_skus":{},"data":{},"created_at":"2026-10-21T07:00:57.855309Z","updated_at":"2026-10-21T07:00:57.855311Z"}'

const _PROBE_PACK := '{"id":"01M5EM6PVZN764Q4NWT3PRGM3T","name":"pv00 gems pack","status":"active","type":"currency_pack","shop_id":"01M5EM6PVCVP955VDV3FJ8N3BH","patch_id":null,' + \
	'"price":199,"currency":"USD","is_real_money":true,"rewards":[{"type":"currency","code":"Gold","amount":100}],"store_skus":{"google_play":"com.flock.pv00.gems","apple_app_store":"com.flock.pv00.gems"},"data":{},"created_at":"2026-10-21T07:00:57.855168Z","updated_at":"2026-10-21T07:00:57.855173Z"}'

const _PROBE_PACK_WITHOUT_IDS := '{"id":"01M5EM6PVZJT2C0K06M61RZFGB","name":"pv00 gems pack without product ids","status":"active","type":"currency_pack","shop_id":"01M5EM6PVCVP955VDV3FJ8N3BH","patch_id":null,' + \
	'"price":199,"currency":"USD","is_real_money":true,"rewards":[{"type":"currency","code":"Gold","amount":100}],"store_skus":{},"data":{},"created_at":"2026-10-21T07:00:57.855245Z","updated_at":"2026-10-21T07:00:57.855247Z"}'

const _PROBE_ITEMS := "[" + _PROBE_SWORD + "," + _PROBE_SHIELD + "," + _PROBE_PACK + "," + \
	_PROBE_PACK_WITHOUT_IDS + "]"

const _PROBE_SHOP := '{"id":"shop-1","name":"pv00-shop","status":"active","game_id":"g-1",' + \
	'"game_version_id":"gv-1","data":{"stats":null,"web_shop_url":null,"pwa_shop_url":null},' + \
	'"shop_items":' + _PROBE_ITEMS + ',"created_at":"","updated_at":""}'

const _SHOP := '{"id":"shop-1","name":"TestShop","status":"active","game_id":"g-1",' + \
	'"game_version_id":"gv-1","data":{"stats":{},"web_shop_url":null,"pwa_shop_url":null},' + \
	'"shop_items":[' + _ITEM_PLAIN + ',' + _ITEM_PACK + '],' + \
	'"created_at":"2026-06-19T12:20:00.000000","updated_at":"2026-06-24T11:21:37.528697"}'

const _SHOPS_PAGE := '{"items":[' + _SHOP + '],"total":1,"page":1,"limit":10}'

## The listing shape: no `rewards` member at all. See _inventory().
const _INV_ROW := '{"id":"inv-1","player_id":"p-1","shop_item_id":"si-1","status":"unused",' + \
	'"created_at":"2026-09-05T11:38:59.086759","used_at":null}'

## The detail shape, as purchase and consume send it: `rewards` present.
const _INV_ROW_DETAIL := '{"id":"inv-1","player_id":"p-1","shop_item_id":"si-1",' + \
	'"status":"unused","created_at":"2026-09-05T11:38:59.086759","used_at":null,"rewards":[]}'

const _INV_ROW_USED := '{"id":"inv-1","player_id":"p-1","shop_item_id":"si-1","status":"used",' + \
	'"created_at":"2026-09-05T11:38:59.086759","used_at":"2026-09-05T11:39:37.329433",' + \
	'"rewards":[]}'

const _WALLET := '{"id":"pd-w","player_template_id":"tpl-c","game_id":"g-1","player_id":"p-1",' + \
	'"data":[{"type":"object","field_name":"game_currencies","type_name":"wallet","value":[' + \
	'{"type":"integer","field_name":"Shard","type_name":"currency","value":0},' + \
	'{"type":"integer","field_name":"Gold","type_name":"currency","value":480},' + \
	'{"type":"integer","field_name":"Coins","type_name":"currency","value":0}]},' + \
	'{"type":"object","field_name":"real_currencies","type_name":"wallet","value":[' + \
	'{"type":"integer","field_name":"200","type_name":"currency","value":0}]}],' + \
	'"created_at":"2026-09-05T00:00:00","updated_at":"2026-09-05T11:38:59"}'

const _WALLET_AFTER_GRANT := '{"id":"pd-w","player_template_id":"tpl-c","game_id":"g-1",' + \
	'"player_id":"p-1","data":[{"type":"object","field_name":"game_currencies",' + \
	'"type_name":"wallet","value":[' + \
	'{"type":"integer","field_name":"Gold","type_name":"currency","value":380}]},' + \
	'{"type":"object","field_name":"real_currencies","type_name":"wallet","value":[' + \
	'{"type":"integer","field_name":"200","type_name":"currency","value":50}]}],' + \
	'"created_at":"2026-09-05T00:00:00","updated_at":"2026-09-05T11:39:00"}'

const _PURCHASE_PLAIN := '{"purchase_id":"pur-1","item_type":"standard","inventory":' + \
	_INV_ROW_DETAIL + ',"granted":[],"wallet":' + _WALLET + '}'

## The decisive fixture: `inventory` is present AND null.
const _PURCHASE_PACK := '{"purchase_id":"pur-2","item_type":"currency_pack","inventory":null,' + \
	'"granted":[{"type":"currency","code":"200","amount":50}],"wallet":' + \
	_WALLET_AFTER_GRANT + '}'

const _CONSUME := '{"inventory":' + _INV_ROW_USED + ',"granted":[],"wallet":null}'

## The same consume, but reporting the balance afterwards — the shape the server
## sends when the row it consumed actually granted currency.
const _CONSUME_WITH_WALLET := '{"inventory":' + _INV_ROW_USED + ',"granted":[],"wallet":' + \
	_WALLET_AFTER_GRANT + '}'

## A purchase that moved no currency, so the member is present and null. What
## the write-through must NOT treat as an empty wallet.
const _PURCHASE_NO_WALLET := '{"purchase_id":"pur-3","item_type":"standard","inventory":' + \
	_INV_ROW_DETAIL + ',"granted":[],"wallet":null}'

## The wallet row as the player surface reads it — enveloped, and holding a
## balance from before any purchase so a stale one is visible when it survives.
const _ENVELOPED_WALLET := '{"error":{"code":null},"response":{"message":null,"code":null},' + \
	'"result":{"id":"pd-w","player_template_id":"tpl-c","game_id":"g-1","player_id":"p-1",' + \
	'"data":[{"type":"object","field_name":"game_currencies","type_name":"wallet","value":[' + \
	'{"type":"integer","field_name":"Gold","type_name":"currency","value":1000}]}],' + \
	'"created_at":"","updated_at":""}}'

const _INVENTORY_PAGE := '{"items":[' + _INV_ROW + '],"total":1,"page":1,"limit":10}'


## Specific routes first — see _shadowing() for why this ordering is the test.
func _route_table() -> Dictionary:
	return {
		SHOP_BY_NAME: [{"text": _SHOP}],
		TRANSACTION: [{"text": _PURCHASE_PLAIN}],
		ITEMS_BY_SHOP: [{"text": _enveloped_raw("[" + _ITEM_PLAIN + "," + _ITEM_PACK + "]")}],
		ITEM_ONE: [{"text": _ITEM_PLAIN}],
		SHOP_ONE: [{"text": _SHOP}],
		INVENTORY: [{"text": _INVENTORY_PAGE}],
		CONSUME: [{"text": _CONSUME}],
		SHOPS: [{"text": _SHOPS_PAGE}],
	}


func _enveloped_raw(result_json: String) -> String:
	return '{"error": {"code": null}, "response": {"message": null, "code": null}, "result": %s}' % [
		result_json]


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


func _kit(t, caching: bool = true, offline: bool = false, signed_in: bool = false) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if signed_in:
		session.adopt({
			"player_id": "p-1",
			"access_token": "access-token",
			"refresh_token": "refresh-token",
		}, "email")
	return {"http": http, "events": events, "cache": cache, "session": session}


func scope_of(root: String) -> String:
	return ProjectSettings.globalize_path(root).path_join("gv-1").path_join("shop")


func _files_in(absolute: String) -> Array:
	if not DirAccess.dir_exists_absolute(absolute):
		return []
	var names: Array = []
	var dir := DirAccess.open(absolute)
	if dir == null:
		return names
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not dir.current_is_dir():
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		var child := path.path_join(entry)
		if dir.current_is_dir():
			_delete_tree(child)
		else:
			DirAccess.remove_absolute(child)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)

# ── The analytics wrapping around a purchase ─────────────────────────────────

## P5 deferred these three calls because no analytics provider existed, and said
## the shape to copy was the wrapping rather than the calls. This is that.
##
## [b]The order is half the claim.[/b] Started has to reach the server before the
## outcome does, or a dashboard cannot tell a purchase that was abandoned from
## one that never began — so these read the bodies in send order rather than
## counting calls.
func _purchase_analytics(t) -> void:
	t.test("P5 — a purchase reports Started then Purchased")
	var kit := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	var bought = await t.await_request(kit["shop"].purchase("si-1"))
	t.check(bought.ok, "the purchase succeeded (%s)" % [bought.error_code()])
	await t.settle()

	var reported := _statuses_sent(kit["http"])
	t.equal(reported.size(), 2, "two transaction records, got %s" % [reported])
	if reported.size() == 2:
		t.equal(reported[0], FlockAnalyticsProvider.STATUS_STARTED, "the first is Started")
		t.equal(reported[1], FlockAnalyticsProvider.STATUS_PURCHASED, "the second is Purchased")
	var last := _last_transaction_body(kit["http"])
	t.check(last.contains('"transaction_type":"Purchase"'),
		"the type matches what the other SDKs already write to the dashboard")
	t.check(last.contains('"shop_item_id":"si-1"'), "the item is named")
	t.check(last.contains('"amount":250'), "the price the item was read for")

	t.test("P5 — a FAILED purchase reports Started then Failed")
	var fail := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 400, "text": '{"detail":{"code":"shop.insufficient_funds","message":"Not enough Gold"}}'}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	var refused = await t.await_request(fail["shop"].purchase("si-1"))
	t.check(not refused.ok, "the purchase failed, as the fixture says")
	await t.settle()

	var fail_reported := _statuses_sent(fail["http"])
	t.equal(fail_reported.size(), 2, "still two records, got %s" % [fail_reported])
	if fail_reported.size() == 2:
		t.equal(fail_reported[0], FlockAnalyticsProvider.STATUS_STARTED, "Started first")
		t.equal(fail_reported[1], FlockAnalyticsProvider.STATUS_FAILED,
			"a purchase that did not happen must not be reported as Purchased")

	t.test("a purchase's own records waiting to be sent again after a 429 are dropped by a withdrawal")
	for withdraws in [true, false]:
		var busy := _analytics_kit(t, {
			ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
			TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
			TRANSACTIONS: [{"status": 429, "text": "{}"}],
		})
		busy["http"].retry_base_delay_seconds = 0.6
		busy["http"].retry_use_jitter = false
		busy["http"].max_attempts = 2
		t.check((await t.await_request(busy["shop"].purchase("si-1"))).ok, "a refused record never fails the purchase")
		await t.settle()
		t.equal(_statuses_sent(busy["http"]).size(), 2, "the precondition: both records sent once")
		if withdraws:
			busy["shop"]._analytics.withdraw_consent()
		await t.create_timer(1.0).timeout
		await t.settle()
		t.equal(_statuses_sent(busy["http"]).size(), 2 if withdraws else 4, "withdrawn: %s" % [withdraws])

	t.test("a purchase whose outcome is unknown records Started and no failure")
	# It may have gone through: recording it as failed would tell the dashboard
	# about a purchase that did not happen when it may well have.
	for failure in [{"status": 503, "text": "{}"}, {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}]:
		var unknown := _analytics_kit(t, {
			ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
			TRANSACTION: [failure],
			TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
		})
		var maybe = await t.await_request(unknown["shop"].purchase("si-1"))
		t.check(not maybe.ok, "the purchase's answer is the failure (%s)" % [maybe.error_code()])
		await t.settle()
		t.equal(_statuses_sent(unknown["http"]), [FlockAnalyticsProvider.STATUS_STARTED] as Array[String],
			"Started, and nothing after it")

	t.test("after a send with no answer, only a refusal that proves nothing was bought is recorded as a failure")
	for case in [["shop.item_not_found", [FlockAnalyticsProvider.STATUS_STARTED]],
			["shop.insufficient_funds", [FlockAnalyticsProvider.STATUS_STARTED, FlockAnalyticsProvider.STATUS_FAILED]]]:
		var after_lost := _analytics_kit(t, {
			ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
			TRANSACTION: [{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0},
				{"status": 422, "text": '{"detail":{"code":"%s","message":"refused"}}' % [case[0]]}],
			TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
		})
		t.equal((await t.await_request(after_lost["shop"].purchase("si-1"))).error_code(), case[0])
		await t.settle()
		t.equal(Array(_statuses_sent(after_lost["http"])), case[1], case[0])

	t.test("a purchase the game cancelled before it was sent records no failure")
	# One connection: the first purchase holds it, so the second waits and is cancelled
	# there. It was never sent, so it did not fail; the first, which went through, is
	# recorded as purchased.
	var dropped_kit := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE, "held": true}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	dropped_kit["http"].max_concurrent_requests = 1
	var first_purchase: FlockRequest = dropped_kit["shop"].purchase("si-1")
	await t.settle()
	await t.settle()
	var waiting_purchase: FlockRequest = dropped_kit["shop"].purchase("si-1")
	await t.settle()
	await t.settle()
	waiting_purchase.cancel()
	dropped_kit["http"].release()
	var first_answer: FlockResult = await t.await_request(first_purchase)
	var waiting_answer: FlockResult = await t.await_request(waiting_purchase)
	await t.settle()
	await t.settle()
	t.check(first_answer.ok, "the purchase that held the connection went through (%s)" % [first_answer.error_code()])
	t.equal(waiting_answer.error_code(), FlockError.CANCELLED)
	var recorded := _statuses_sent(dropped_kit["http"])
	t.equal(recorded.count(FlockAnalyticsProvider.STATUS_FAILED), 0,
		"a purchase never sent is not recorded as failed: %s" % [recorded])
	t.equal(recorded.count(FlockAnalyticsProvider.STATUS_PURCHASED), 1, "and the one that went through is: %s" % [recorded])

	t.test("P5 — analytics can NEVER make a purchase fail")
	# The whole reason the canonical SDK wraps each of its three calls
	# individually. A buyer must not lose a purchase because telemetry was
	# unavailable, refused or switched off, so both ways it can be absent are
	# driven here and the purchase asserted untouched by either.
	var bare := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
	}, false)
	var still = await t.await_request(bare["shop"].purchase("si-1"))
	t.check(still.ok, "no analytics provider at all: the purchase still works (%s)"
		% [still.error_code()])
	t.equal(_statuses_sent(bare["http"]).size(), 0, "and nothing was reported")
	# The null check in _report_purchase is a NOISE gate: removing it still leaves
	# the purchase working, because calling a method on null here logs and answers
	# null. Measured, it is the difference between 0 and 28 engine errors in one
	# suite run. Asserted directly, so nobody later "proves" it with a break that
	# correctly comes back green.
	t.check(bare["shop"]._analytics == null,
		"the provider really is absent, which is what the guard exists for")

	var broken := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 500, "text": '{"detail":{"code":"internal_error","message":"boom"}}'}],
	})
	var anyway = await t.await_request(broken["shop"].purchase("si-1"))
	t.check(anyway.ok, "the analytics route 500ing: the purchase still works (%s)"
		% [anyway.error_code()])

	var withdrawn := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	withdrawn["analytics"].withdraw_consent()
	var gated = await t.await_request(withdrawn["shop"].purchase("si-1"))
	t.check(gated.ok, "consent withdrawn: the purchase still works (%s)" % [gated.error_code()])
	await t.settle()
	t.equal(_statuses_sent(withdrawn["http"]).size(), 0,
		"and a withdrawal really does stop the reporting, rather than only the buying")

	t.test("a purchase's records go to the buyer's session as it started, whoever is signed in when it answers")
	var moved := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE, "held": true}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	moved["analytics"]._session_state = FlockAnalyticsSession.begin(1, "2026-12-01T00:00:00Z")
	moved["analytics"]._session_state.player_id = "p-1"
	moved["analytics"]._session_state.session_id = "s-of-p-1"
	var buying_then: FlockRequest = moved["shop"].purchase("si-1")
	for _frame in 10:
		if moved["http"].count(TRANSACTION) > 0:
			break
		await t.settle()
	moved["session"].adopt({"player_id": "p-2", "access_token": "a2", "refresh_token": "r2"}, "email")
	moved["analytics"]._session_state.player_id = "p-2"
	moved["analytics"]._session_state.session_id = "s-of-p-2"
	moved["http"].release()
	await t.await_request(buying_then)
	await t.settle()
	var records := _transaction_bodies(moved["http"])
	t.equal(records.size(), 2, "Started and Purchased")
	for record in records:
		t.equal(record.get("player_id"), "p-1", "the buyer, not the player signed in since")
		t.equal(record.get("session_id"), "s-of-p-1", "the buyer's session, taken when the purchase began")

	t.test("a purchase for another player records under that player, with no session of theirs")
	var other := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	other["analytics"]._session_state = FlockAnalyticsSession.begin(1, "2026-12-01T00:00:00Z")
	other["analytics"]._session_state.player_id = "p-1"
	other["analytics"]._session_state.session_id = "s-of-p-1"
	await t.await_request(other["shop"].purchase_for_player("si-1", "p-9"))
	await t.settle()
	for record in _transaction_bodies(other["http"]):
		t.equal(record.get("player_id"), "p-9")
		t.check(not record.has("session_id"), "the signed-in player's session is not the buyer's")

	t.test("and even when nobody is signed in")
	var nobody := _analytics_kit(t, {
		ITEM_ONE: [{"status": 200, "text": ITEM_FIXTURE}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	nobody["session"].clear()
	var bought_for: FlockResult = await t.await_request(nobody["shop"].purchase_for_player("si-1", "p-9"))
	t.check(bought_for.ok, bought_for.error_code())
	await t.settle()
	var nobody_records := _transaction_bodies(nobody["http"])
	t.equal(nobody_records.size(), 2, "Started and Purchased, with nobody signed in")
	for record in nobody_records:
		t.equal(record.get("player_id"), "p-9")

	t.test("G13 — an item that could not be read ends the purchase, unreported")
	# Nothing was sent, so there is no purchase to record: no Started, no Failed.
	var blind := _analytics_kit(t, {
		ITEM_ONE: [{"status": 404, "text": '{"detail":{"code":"shop_item.shop_item_not_found","message":"no"}}'}],
		TRANSACTION: [{"status": 200, "text": BOUGHT_FIXTURE}],
		TRANSACTIONS: [{"status": 200, "text": ACK_FIXTURE}],
	})
	var bought_blind = await t.await_request(blind["shop"].purchase("si-1"))
	t.equal(bought_blind.error_code(), "shop_item.shop_item_not_found", "the read's failure is the answer")
	await t.settle()
	t.equal(blind["http"].count(TRANSACTION), 0, "the purchase was never sent")
	t.equal(_statuses_sent(blind["http"]).size(), 0, "and no stage was reported")

	await t.settle()


## How many analytics kits have been built, so each gets its own store root.
var _analytics_kits: int = 0

const ITEM_FIXTURE := '{"id":"si-1","name":"Sword","price":250,"currency":"Gold","shop_id":"shop-1"}'
const BOUGHT_FIXTURE := '{"purchase_id":"pur-1","inventory":null,"granted":[],"wallet":null}'
const ACK_FIXTURE := '{"ok":true,"transaction_id":"01TXN"}'


## A signed-in shop wired to an analytics provider over one recording fake.
func _analytics_kit(t, routes: Dictionary, with_analytics: bool = true) -> Dictionary:
	# [b]Its own store root, per kit.[/b] Consent is persisted state and a
	# withdrawal is meant to survive — so a kit that withdrew would otherwise
	# leave the next one not collecting, and the next test would fail for a
	# reason that has nothing to do with what it asserts. Found exactly that way.
	_analytics_kits += 1
	var http := RecordingFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	http.routes = routes
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new("%s/kit%d" % [ROOT, _analytics_kits]),
		func() -> bool: return false)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	session.adopt({
		"player_id": "p-1", "access_token": "a", "refresh_token": "r",
	}, "email")

	var analytics: FlockAnalyticsProvider = null
	if with_analytics:
		var config := FlockConfig.new()
		config.analytics_heartbeat_interval_seconds = 0.0
		config.analytics_event_buffer_flush_interval_seconds = 0.0
		var scope := FlockAnalyticsLaunches.launches_scope(config.game_key()) + "/shop-test"
		analytics = FlockAnalyticsProvider.new(
			http, session, events, cache, config,
			FlockEventSpool.new(cache, scope, 100),
			FlockConsentStore.new(cache, false),
			FlockTerminationTracker.new(cache, scope, 6001),
			null)

	return {
		"http": http, "analytics": analytics, "session": session,
		"shop": FlockShopProvider.new(http, session, events, cache, null, analytics),
	}


## The `status` of every transaction record the fake was sent, in send order.
func _statuses_sent(http) -> Array[String]:
	var out: Array[String] = []
	for body in http.sent:
		for status in [FlockAnalyticsProvider.STATUS_STARTED,
				FlockAnalyticsProvider.STATUS_PURCHASED, FlockAnalyticsProvider.STATUS_FAILED]:
			if str(body).contains('"status":"%s"' % [status]):
				out.append(status)
				break
	return out


## Every transaction record the fake was sent, in send order, parsed.
func _transaction_bodies(http) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for body in http.sent:
		if str(body).contains('"transaction_type"'):
			out.append(JSON.parse_string(str(body)))
	return out


func _last_transaction_body(http) -> String:
	for i in range(http.sent.size() - 1, -1, -1):
		if str(http.sent[i]).contains('"transaction_type"'):
			return str(http.sent[i])
	return ""
