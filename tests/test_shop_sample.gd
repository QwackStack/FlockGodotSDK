extends RefCounted

## The shop sample (`samples/shop`): what its screen says and which calls its buttons make, over a
## recording transport and a stand-in for Google Play. No browser opens: the web checkout's page is
## offered on a button, as the sample does in a Web game.

const Shop := preload("res://tests/test_shop.gd")
const Screen := preload("res://tests/test_wallet_and_shop_screen.gd")
const Web := preload("res://tests/test_web_checkout.gd")
const Google := preload("res://tests/test_google_play.gd")

const LIST := "/v1/shop?"

const _HAT := '{"id":"hat","name":"Hat","status":"active","type":"standard","shop_id":"shop-1","price":20,"currency":"Gold","rewards":[],"data":{}}'
const _CROWN := '{"id":"crown","name":"Crown","status":"active","type":"standard","shop_id":"shop-1","price":9999,"currency":"Gold","rewards":[],"data":{}}'
const _POTION := '{"id":"potion","name":"Potion","status":"active","type":"consumable","shop_id":"shop-1","price":5,"currency":"Gold","rewards":[],"data":{}}'
const _GEMS := '{"id":"si-1","name":"100 Gems","status":"active","type":"currency_pack","shop_id":"shop-1","price":399,"currency":"SAR","is_real_money":true,"rewards":[],"store_skus":{},"data":{}}'

var _screen := Screen.new()
var _web := Web.new()
var _google := Google.new()

## What the autoload held before the sample was given a transport of its own.
var _before: Dictionary = {}


func run(t) -> void:
	await _shows(t)
	await _buys(t)
	await _uses(t)
	await _one_at_a_time(t)
	await _on_a_web_page(t)
	await _in_google_play(t)
	await _signing_in(t)
	Shop.new()._delete_tree(Screen.ROOT)
	Shop.new()._cleanup()


# ── Fixtures ─────────────────────────────────────────────────────────────────

func _shops(items: Array, total: int = 1, page: int = 1) -> Dictionary:
	return {"text": '{"items":[{"id":"shop-1","name":"Main","status":"active","shop_items":[%s]}],"total":%d,"page":%d,"limit":100}'
		% [",".join(items), total, page]}


func _held(entries: Array) -> Dictionary:
	return {"text": _screen._page(entries)}


## The routes of one screen: `Hat` (affordable), `Crown` (not), `Potion` (one held) and `100 Gems` (real money).
func _routes(more: Dictionary = {}) -> Dictionary:
	var routes: Dictionary = _web._wallet_rows()
	routes.merge({LIST: [_shops([_HAT, _CROWN, _POTION, _GEMS])], Shop.INVENTORY: [_held([_screen._entry("inv-1", "potion")])],
		"/v1/shop_item/hat": [{"text": _HAT}], "/v1/shop_item/potion": [{"text": _POTION}]})
	routes.merge(more, true)
	return routes


## The sample's scene, playing on [param kit]. [method _close] puts the autoload back.
func _open(t, kit: Dictionary, initialized: bool = true) -> Control:
	var flock: Node = t.root.get_node("Flock")
	for member in ["events", "auth", "shop", "player", "store", "_initialized"]:
		_before[member] = flock.get(member)
	flock.events = kit["events"]
	flock.auth = FlockAuthProvider.new(kit["http"], kit["session"], kit["events"])
	flock.shop = kit["shop"]
	flock.player = kit["player"]
	flock.store = kit["store"]
	flock._initialized = initialized
	var sample: Control = load("res://samples/shop/shop_sample.tscn").instantiate()
	t.root.add_child(sample)
	if initialized and kit["store"].is_web_checkout():
		kit["store"]._settings.open_payment_page = sample._offer_payment_page  # never a real browser
		kit["store"]._settings.check_every_seconds = 0.01
	await _quiet(t, kit)
	return sample


func _close(t, kit: Dictionary, sample: Control) -> void:
	kit["store"].stop()
	await _quiet(t, kit)
	sample._waiting_by_player.clear()  # kept for as long as the game runs
	sample.queue_free()
	await t.settle()
	var flock: Node = t.root.get_node("Flock")
	for member in _before:
		flock.set(member, _before[member])
	kit["http"].queue_free()


func _quiet(t, kit: Dictionary) -> void:
	var seen := -1
	while seen != kit["http"].calls.size():
		seen = kit["http"].calls.size()
		for frame in 6:
			await t.settle()


func _web_kit(t, more: Dictionary = {}, reads: Array = [], signed_in: bool = true) -> Dictionary:
	return _web._kit(t, reads, _routes(more), signed_in, false)


## Presses a button of the screen as a player does: one that is off or hidden does nothing.
func _press(t, kit: Dictionary, sample: Control, name: String) -> void:
	var button: Button = sample.get_node("%" + name)
	t.check(button.visible and not button.disabled, "%s cannot be pressed" % [name])
	button.pressed.emit()
	await _quiet(t, kit)


## Presses the button saying [param text] in the row of [param item].
func _press_in_row(t, kit: Dictionary, sample: Control, item: String, text: String) -> void:
	for row in sample.get_node("%Items").get_children():
		if not row.get_child(0).text.begins_with(item):
			continue
		for part in row.get_children():
			if part is Button and part.text == text and not part.disabled:
				part.pressed.emit()
				await _quiet(t, kit)
				return
	t.check(false, "%s has no button `%s` to press: %s" % [item, text, _rows(sample)])


## Each row as its label, then its buttons; a button that cannot be pressed is in brackets.
func _rows(sample: Control) -> Array:
	return sample.get_node("%Items").get_children().map(func(row: Node) -> Array:
		return row.get_children().map(func(part: Node) -> String:
			return "[%s]" % [part.text] if part is Button and part.disabled else part.text))


func _status(sample: Control) -> String:
	return sample.get_node("%Status").text


func _said(sample: Control) -> String:
	return sample.get_node("%Log").get_parsed_text()


func _item(sample: Control, name: String) -> FlockShopItem:
	return sample.items.filter(func(item: FlockShopItem) -> bool: return item.name == name)[0]


# ── The screen ───────────────────────────────────────────────────────────────

func _shows(t) -> void:
	t.section("Shop sample — the screen")
	var kit := _web_kit(t)
	var sample := await _open(t, kit)
	t.test("a player already signed in sees the shop at once, and is not signed in again")
	t.equal([_rows(sample).size(), kit["http"].count("/v1/player/")], [4, 0])
	t.check(_said(sample).begins_with("Sign in to see the shop.\nSigned in as p-1."), _said(sample))

	t.test("each item shows its price, what the player holds, and why it cannot be bought")
	t.equal(_rows(sample), [["Hat", "20 Gold"], ["Crown", "[Not enough Gold]"], ["Potion (you have 1)", "Use", "5 Gold"],
		["100 Gems", "SAR 3.99"]])
	t.equal(sample.get_node("%Wallet").text, "Wallet: 0 Shard, 480 Gold, 0 Coins")

	t.test("a one-time item the player holds is not offered again")
	kit["http"].routes[Shop.INVENTORY] = [_held([_screen._entry("inv-2", "hat")])]
	await sample.refresh()
	t.equal(_rows(sample)[0], ["Hat (you have 1)", "[Owned]"])

	t.test("a one-time item is not sold while what the player owns cannot be read; the others are")
	kit["http"].routes[Shop.INVENTORY] = [{"status": 500, "text": "{}"}]
	t.check(not await sample.refresh())
	t.equal([_rows(sample)[0], _rows(sample)[2]], [["Hat", "[Press Refresh]"], ["Potion", "5 Gold"]])
	kit["http"].routes[Shop.INVENTORY] = [_held([_screen._entry("inv-2", "hat")])]
	await sample.refresh()

	t.test("Refresh asks the server for the wallet and the shops again")
	kit["http"].routes[Screen.ROWS] = [{"text": _screen._page([Shop._WALLET.replace("480", "99999")])}]
	kit["http"].routes[LIST] = [_shops([_HAT, _CROWN.replace("Crown", "Big Crown"), _POTION, _GEMS])]
	await _press(t, kit, sample, "Refresh")
	t.equal(_rows(sample)[1], ["Big Crown", "9999 Gold"])
	kit["http"].routes[LIST] = [_shops([_HAT, _CROWN, _POTION, _GEMS])]
	await _press(t, kit, sample, "Refresh")

	t.test("a wallet that cannot be read leaves the decision to the server, and says why")
	kit["player"].clear_player_data_cache()
	kit["http"].routes[Screen.ROWS] = [{"status": 500, "text": "{}"}]
	t.check(not await sample.refresh())
	t.equal([_rows(sample)[1], sample.get_node("%Wallet").text], [["Crown", "9999 Gold"], "Wallet: not read"])
	t.check(_status(sample).begins_with("Could not read the wallet: "), _status(sample))

	t.test("an inventory or shops that cannot be read are said")
	kit["http"].routes[Screen.ROWS] = [{"text": _screen._page([Shop._WALLET])}]
	kit["http"].routes[Shop.INVENTORY] = [{"status": 500, "text": "{}"}]
	t.check(not await sample.refresh())
	t.check(_status(sample).begins_with("Could not read what the player owns: "), _status(sample))
	kit["shop"].clear_cache()
	kit["http"].routes[LIST] = [{"status": 500, "text": "{}"}]
	t.check(not await sample.refresh())
	t.check(_status(sample).begins_with("Could not read the shops: "), _status(sample))
	t.equal(_rows(sample).size(), 4, "the items read before stay")

	t.test("every page of the shops is read")
	kit["http"].routes[LIST] = [_shops([_HAT], 101), _shops([_CROWN], 101, 2)]
	kit["http"].routes[Shop.INVENTORY] = [_held([])]
	t.check(await sample.refresh())
	t.equal(sample.items.map(func(item: FlockShopItem) -> String: return item.name), ["Hat", "Crown"])

	t.test("an older read that answers late does not replace a newer one")
	var older := _held([])
	older["held"] = true
	kit["http"].routes[Shop.INVENTORY] = [older, _held([_screen._entry("inv-2", "hat")])]
	sample.refresh()
	await _quiet(t, kit)
	await sample.refresh()
	kit["http"].release()
	await _quiet(t, kit)
	t.equal(_rows(sample)[0], ["Hat (you have 1)", "[Owned]"])
	await _close(t, kit, sample)

	t.test("without Flock initialized it says so, and asks nothing")
	var idle := _web_kit(t)
	var unready := await _open(t, idle, false)
	t.check(_status(unready).contains("flock_config.tres"), _status(unready))
	for name in ["SignIn", "Refresh", "Restore", "CheckSetup"]:
		await _press(t, idle, unready, name)
	t.equal([idle["http"].calls.size(), unready._busy], [0, false])
	await _close(t, idle, unready)

	t.test("opened a second time in one launch, the shop starts its store again")
	var twice := _web_kit(t)
	t.check((await t.await_request(twice["store"].start())).ok)
	var second := await _open(t, twice)
	t.check(not _said(second).contains("did not start"), _said(second))
	t.check(twice["store"].is_started())

	t.test("the gateway and the address set on the scene reach the store")
	second.payment_provider = "tap"
	second.return_url = "https://game.example/back"
	await second._start_store()
	t.equal([twice["store"]._settings.payment_provider, twice["store"]._settings.return_url], ["tap", "https://game.example/back"])
	await _close(t, twice, second)


# ── Buying ───────────────────────────────────────────────────────────────────

func _buys(t) -> void:
	t.section("Shop sample — buying from the wallet")
	var kit := _web_kit(t, {Shop.TRANSACTION: [{"text": Shop._PURCHASE_PACK}]})
	var sample := await _open(t, kit)
	await sample.refresh()

	t.test("a bought item says what it granted, and what the player holds is read again")
	var reads: int = kit["http"].count(Shop.INVENTORY)
	await _press_in_row(t, kit, sample, "Hat", "20 Gold")
	t.check(_said(sample).contains("Bought Hat, got 50 200."), _said(sample))
	t.equal(kit["http"].count(Shop.INVENTORY), reads + 1)

	t.test("a refusal says it was not bought, with its fix")
	kit["http"].routes[Shop.TRANSACTION] = [{"status": 422, "text": _screen._refusal("shop.insufficient_funds")}]
	t.check(not await sample.buy(_item(sample, "Hat")))
	t.check(_status(sample).begins_with("Hat was not bought: ") and _status(sample).contains("Fix: "), _status(sample))
	t.equal(sample.last_error.code, FlockError.SHOP_INSUFFICIENT_FUNDS)

	t.test("with no answer it never says the item was not bought")
	kit["http"].routes[Shop.TRANSACTION] = [Screen.NO_ANSWER]
	t.check(not await sample.buy(_item(sample, "Hat")))
	t.check(_status(sample).begins_with("It is not certain that Hat was bought: "), _status(sample))
	t.equal(_rows(sample)[0], ["Hat", "20 Gold"], "what the player owns was read again, and it is not among it")

	t.test("... and with the reads failing too, a one-time item is not sold a second time")
	for route in [Shop.INVENTORY, LIST]:
		var works: Array = kit["http"].routes[route]
		kit["shop"].clear_cache()
		kit["http"].routes[route] = [{"status": 500, "text": "{}"}]
		await sample.buy(_item(sample, "Hat"))
		t.equal(_rows(sample)[0], ["Hat", "[Press Refresh]"], route)
		kit["http"].routes[route] = works
		await _press(t, kit, sample, "Refresh")
		t.equal(_rows(sample)[0], ["Hat", "20 Gold"], route)

	t.test("a read begun before a purchase ended does not put the item back on sale")
	kit["http"].routes[Shop.TRANSACTION] = [{"text": Shop._PURCHASE_PACK, "held": true}]
	sample.buy(_item(sample, "Hat"))
	await _quiet(t, kit)
	var before := _held([])
	before["held"] = true
	kit["http"].routes[Shop.INVENTORY] = [before]
	sample.refresh()
	await _quiet(t, kit)
	kit["shop"].clear_cache()
	kit["http"].routes[LIST] = [{"status": 500, "text": "{}"}]
	for answer in 2:  # the purchase, then the older read
		kit["http"].release_oldest()
		await _quiet(t, kit)
	t.equal(_rows(sample)[0], ["Hat", "[Press Refresh]"])
	await _close(t, kit, sample)


func _uses(t) -> void:
	t.section("Shop sample — using a consumable")
	var kit := _web_kit(t, {Shop.CONSUME: [{"text": Shop._CONSUME}]})
	var sample := await _open(t, kit)
	await sample.refresh()

	t.test("Use uses one up and reads what is left")
	kit["http"].routes[Shop.INVENTORY] = [_held([_screen._entry("inv-1", "potion")]), _held([])]
	await _press_in_row(t, kit, sample, "Potion", "Use")
	t.check(_said(sample).contains("Used Potion"), _said(sample))
	t.equal(_rows(sample)[2], ["Potion", "5 Gold"])

	t.test("used up, it is not offered again when the screen cannot be read")
	kit["http"].routes[Shop.INVENTORY] = [_held([_screen._entry("inv-1", "potion")])]
	await sample.refresh()
	kit["shop"].clear_cache()
	var shops: Array = kit["http"].routes[LIST]
	kit["http"].routes[LIST] = [{"status": 500, "text": "{}"}]
	t.check(await sample.use(_item(sample, "Potion")))
	t.equal(_rows(sample)[2], ["Potion", "5 Gold"])
	kit["http"].routes[LIST] = shops
	kit["http"].routes[Shop.INVENTORY] = [_held([])]

	t.test("with none left it says so and uses nothing")
	var used: int = kit["http"].count(Shop.CONSUME)
	t.check(not await sample.use(_item(sample, "Potion")))
	t.equal([sample.last_error.code, kit["http"].count(Shop.CONSUME)], [FlockError.ITEM_NOT_OWNED, used])

	t.test("with no answer it never says the item was not used")
	kit["http"].routes[Shop.INVENTORY] = [_held([_screen._entry("inv-1", "potion")])]
	kit["http"].routes[Shop.CONSUME] = [Screen.NO_ANSWER]
	t.check(not await sample.use(_item(sample, "Potion")))
	t.check(_status(sample).begins_with("It is not certain that Potion was used: "), _status(sample))
	await _close(t, kit, sample)


func _one_at_a_time(t) -> void:
	t.section("Shop sample — one thing at a time")
	var held := {"text": Shop._PURCHASE_PACK, "held": true}
	var kit := _web_kit(t, {Shop.TRANSACTION: [held]})
	var sample := await _open(t, kit)
	await sample.refresh()

	t.test("while a purchase runs every button is off, and a second press buys, uses and restores nothing")
	sample.buy(_item(sample, "Hat"))
	await _quiet(t, kit)
	t.equal(_rows(sample)[0], ["Hat", "[20 Gold]"])
	t.equal(_rows(sample)[2], ["Potion (you have 1)", "[Use]", "[5 Gold]"])
	t.equal([sample.get_node("%SignIn").disabled, sample.get_node("%Restore").disabled], [true, true])
	var calls: int = kit["http"].calls.size()
	t.equal([await sample.buy(_item(sample, "Hat")), await sample.use(_item(sample, "Potion")), await sample.restore(),
		await sample.sign_in()], [false, false, false, false])
	t.equal(kit["http"].calls.size(), calls)

	t.test("the buttons are back once it ended")
	kit["http"].release()
	await _quiet(t, kit)
	t.equal(_rows(sample)[0], ["Hat", "20 Gold"])
	t.equal([sample.get_node("%SignIn").disabled, sample.get_node("%Restore").disabled], [false, false])
	await _close(t, kit, sample)


# ── Real money ───────────────────────────────────────────────────────────────

func _on_a_web_page(t) -> void:
	t.section("Shop sample — paying on a web page")
	var kit := _web_kit(t, {Shop.ITEM_ONE: [{"text": _GEMS}]}, [_web._read("pending")])
	var sample := await _open(t, kit)
	await sample.refresh()
	var page: Button = sample.get_node("%OpenPaymentPage")
	var stop: Button = sample.get_node("%StopWaiting")

	t.test("the page is offered on a button, beside one that stops waiting")
	t.equal([page.visible, stop.visible], [false, false])
	sample.buy(_item(sample, "100 Gems"))
	t.check(await _web._until(t, func() -> bool: return page.visible))
	t.equal([sample._payment_page, stop.visible], [Web.PAGE, true])

	t.test("Stop waiting ends the wait, and does not say the item was not bought: the page may still be paid")
	stop.pressed.emit()
	t.check(await _web._until(t, func() -> bool: return not sample._busy))
	t.equal([page.visible, stop.visible], [false, false])
	t.check(_said(sample).contains("It is not certain that 100 Gems was bought. If it was paid, it arrives"), _said(sample))
	t.equal(sample.last_error.code, FlockError.CANCELLED)

	t.test("... and it is not sold again while that page can be paid, until the player presses Restore purchases")
	# Not `_quiet`: the store keeps reading a page still open.
	t.equal(_rows(sample)[3], ["100 Gems", "[Waiting for delivery]"])
	sample.get_node("%Restore").pressed.emit()
	t.check(await _web._until(t, func() -> bool: return not sample._busy))
	t.equal(_rows(sample)[3], ["100 Gems", "SAR 3.99"])
	t.check(_said(sample).contains("No earlier one-time purchase was found. A payment still on its way"), _said(sample))

	t.test("a second wait outlives the screen and the sign-in: opened again, or signed in again, it is still not sold twice")
	sample.buy(_item(sample, "100 Gems"))
	t.check(await _web._until(t, func() -> bool: return page.visible))
	var opened: int = kit["http"].count(Web.CHECKOUT)
	kit["http"].routes[Web.PENDING] = [_web._list([_web._row("pending")])]
	var reopened: Control = load("res://samples/shop/shop_sample.tscn").instantiate()
	sample.queue_free()
	sample = reopened
	t.root.add_child(sample)
	kit["store"]._settings.check_every_seconds = 0.01
	t.check(await _web._until(t, func() -> bool: return _rows(sample).size() == 4 and sample._owned_known))
	t.equal([_rows(sample)[3], kit["http"].count(Web.CHECKOUT)], [["100 Gems", "[Waiting for delivery]"], opened])
	page = sample.get_node("%OpenPaymentPage")
	stop = sample.get_node("%StopWaiting")

	t.test("paid afterwards, it is announced and the screen is read again")
	var reads: int = kit["http"].count(Shop.INVENTORY)
	kit["http"].routes[Web.PURCHASE] = [_web._read("paid")]
	t.check(await _web._until(t, func() -> bool: return _said(sample).contains("Delivered: 100 Gems.")), _said(sample))
	await _quiet(t, kit)
	t.equal(kit["http"].count(Shop.INVENTORY), reads + 1)
	t.equal(_rows(sample)[3], ["100 Gems", "SAR 3.99"], "delivered, it can be bought again")

	t.test("an item bought from the wallet offers no payment buttons")
	kit["http"].routes[Shop.TRANSACTION] = [{"text": Shop._PURCHASE_PACK, "held": true}]
	sample.buy(_item(sample, "Hat"))
	await _quiet(t, kit)
	t.equal([page.visible, stop.visible], [false, false])
	kit["http"].release()
	await _quiet(t, kit)

	t.test("the setup check says how to check a gateway by hand")
	await _press(t, kit, sample, "CheckSetup")
	t.check(_status(sample).begins_with("Not checked: "), _status(sample))
	await _close(t, kit, sample)

	t.test("where the store cannot start, real-money items are off and wallet items still sell")
	var phone := _web_kit(t)
	phone["store"]._platform = "iOS"
	var on_ios := await _open(t, phone)
	await on_ios.refresh()
	t.equal([_rows(on_ios)[0], _rows(on_ios)[3]], [["Hat", "20 Gold"], ["100 Gems", "[Not available]"]])
	t.check(_said(on_ios).contains("The store did not start: "), _said(on_ios))
	await _close(t, phone, on_ios)


func _in_google_play(t) -> void:
	t.section("Shop sample — paying in Google Play")
	var routes: Dictionary = _web._wallet_rows()
	routes[Shop.INVENTORY] = [_held([])]
	routes.erase(Shop.ITEM_ONE)
	var items: Array = _google._all_items()
	items.append(_google._item("typo", "standard", "swrod"))
	items.append(_google._item("bare", "standard", ""))
	var kit: Dictionary = _google._kit(t, [Google._INVALID], items, routes)
	kit["http"].routes = _list_first(kit["http"].routes)
	var sample := await _open(t, kit)
	await _google._quiet(t, kit)
	await sample.refresh()

	t.test("Google's own price is on the button, and an item it does not sell is off")
	var buttons := _rows(sample)
	t.equal(buttons[0], ["gems", kit["store"].get_price_text(_item(sample, "gems"))])
	t.equal([buttons[0][1], buttons[4], buttons[5]], ["SAR 4.59", ["typo", "[Not available]"], ["bare", "[Not available]"]])

	t.test("a payment still to come is not a failure on the screen, and no web page buttons are shown")
	sample.last_error = null
	sample.buy(_item(sample, "gems"))
	t.check(await _google._until(t, func() -> bool: return kit["plugin"].count("purchase ") == 1))
	t.check(not sample.get_node("%OpenPaymentPage").visible)
	kit["plugin"].pay("gems_100", "token-1", 2)
	await _google._quiet(t, kit)
	t.check(_said(sample).contains("gems arrives as soon as its payment goes through."), _said(sample))
	t.equal(sample.last_error, null)
	t.equal(_rows(sample)[0], ["gems", "[Waiting for delivery]"])

	t.test("a closed payment screen says the item was not bought, with nothing to fix")
	sample.buy(_item(sample, "potion"))
	t.check(await _google._until(t, func() -> bool: return kit["plugin"].count("purchase ") == 2))
	kit["plugin"].refuse(1)
	await _google._quiet(t, kit)
	t.check(_said(sample).contains("potion was not bought.\n"), _said(sample))
	t.equal(_rows(sample)[2], ["potion", "SAR 1.99"], "it can be bought again")
	t.equal(sample.last_error, null)

	t.test("a paid purchase Flock could not deliver is said by its name")
	kit["plugin"].pay("gems_100", "token-1")
	await _google._quiet(t, kit)
	t.check(_said(sample).contains("gems is paid but not delivered: "), _said(sample))
	t.check(not _said(sample).contains("token-1"), "a purchase token is never shown")

	t.test("... and that stays the last word when it was bought just now")
	sample._waiting_for_delivery.clear()
	kit["plugin"].purchases.assign([])
	sample.buy(_item(sample, "gems"))
	t.check(await _google._until(t, func() -> bool: return kit["plugin"].count("purchase ") == 3))
	kit["plugin"].pay("gems_100", "token-3")
	await _google._quiet(t, kit)
	t.check(_status(sample).begins_with("gems is paid but not delivered: "), _status(sample))
	t.equal(_rows(sample)[0], ["gems", "[Waiting for delivery]"])

	t.test("Google Play never answering, Stop waiting lets the next purchase open")
	sample.buy(_item(sample, "potion"))
	t.check(await _google._until(t, func() -> bool: return kit["plugin"].count("purchase ") == 4))
	await _press(t, kit, sample, "StopWaiting")
	t.check(await _google._until(t, func() -> bool: return not sample._busy))
	await _google._quiet(t, kit)
	sample.buy(_item(sample, "sword"))
	t.check(await _google._until(t, func() -> bool: return kit["plugin"].count("purchase ") == 5), _said(sample))
	kit["plugin"].refuse(1)
	await _google._quiet(t, kit)
	t.equal([sample._busy, _rows(sample)[2]], [false, ["potion", "[Waiting for delivery]"]])

	t.test("a restore that fails says why, and the screen works again")
	kit["plugin"].list_code = 6
	await _press(t, kit, sample, "Restore")
	t.check(await _google._until(t, func() -> bool: return not sample._busy))
	t.check(_status(sample).begins_with("Could not restore purchases: "), _status(sample))
	kit["plugin"].list_code = 0

	t.test("a restore says what is paid and could not be delivered")
	kit["plugin"].purchases.assign([Google.FakePlugin.bought("sword", "token-4", 1, true)])
	var said := _said(sample).length()
	t.check(await sample.restore())
	t.check(_said(sample).substr(said).contains("sword is paid but not delivered: "), _said(sample).substr(said))

	t.equal(_rows(sample)[1], ["sword", "[Waiting for delivery]"])
	t.check(not _said(sample).substr(said).contains("No earlier"), _said(sample).substr(said))

	t.test("one refused by itself, with the shop on the screen, is taken off sale at once")
	await sample.restore()
	sample._waiting_for_delivery.clear()
	sample._show_items()
	var refused := FlockUndeliveredPurchase.new()
	refused.item = _item(sample, "gems")
	refused.error = FlockError.make(FlockError.STORE_NOT_AVAILABLE, "said the server")
	kit["events"]._raise(kit["events"].purchase_not_delivered, [refused])
	await _google._quiet(t, kit)
	t.equal(_rows(sample)[0], ["gems", "[Waiting for delivery]"])

	t.test("Check the setup names what is missing, item by item")
	t.check(not await sample.check_setup())
	t.check(_said(sample).contains("bare has no product id for this store") and _said(sample).contains("The store does not sell typo"),
		_said(sample))
	t.check(not _said(sample).contains("cannot ask the store"), "the made-up purchase was refused as unknown: the keys work")

	t.test("Restore names what came back, or says nothing did")
	kit["plugin"].purchases.assign([])
	t.check(await sample.restore())
	t.check(_said(sample).contains("No earlier one-time purchase was found."), _said(sample))
	kit["plugin"].purchases.append(Google.FakePlugin.bought("sword", "token-2", 1, true))
	kit["http"].routes[Google.REDEEM] = [_google._delivered()]
	t.check(await sample.restore())
	t.check(_said(sample).contains("Restored: sword."), _said(sample))
	t.equal(sample._busy, false)
	await _close(t, kit, sample)
	_google._done(kit)

	t.test("Google's prices arriving after the shop was shown are put on the buttons")
	var late: Dictionary = _google._kit(t, [_google._delivered()], items, routes)
	late["http"].routes = _list_first(late["http"].routes)
	late["plugin"].silent = true
	var opened := await _open(t, late)
	await opened.refresh()
	t.equal(_rows(opened)[0], ["gems", "[Not available]"])
	late["plugin"].silent = false
	late["plugin"].ready = true
	late["plugin"].connected.emit()
	await _google._quiet(t, late)
	t.equal(_rows(opened)[0], ["gems", "SAR 4.59"])
	await _close(t, late, opened)
	_google._done(late)


## The shops' list route before a single shop's, as the transport answers the first route that matches.
func _list_first(routes: Dictionary) -> Dictionary:
	var ordered := {Google.LIST: routes[Google.LIST]}
	ordered.merge(routes)
	return ordered


# ── Signing in ───────────────────────────────────────────────────────────────

func _signing_in(t) -> void:
	t.section("Shop sample — signing in")
	var signed := '{"player_id":"p-1","access_token":"token-p-1","refresh_token":"refresh"}'
	var kit := _web_kit(t, {"/v1/player/": [{"text": signed}]}, [], false)
	var sample := await _open(t, kit)

	t.test("before a sign-in the screen asks for one, and shows no items")
	t.equal([_status(sample), _rows(sample)], ["Sign in to see the shop.", []])

	t.test("a device seen for the first time is registered, and the shop opens")
	await _press(t, kit, sample, "SignIn")
	t.equal(_rows(sample).size(), 4)
	t.equal(kit["http"].count("/v1/player/"), 1)

	t.test("pressed again while signed in, it signs nobody in, which would end a purchase under way")
	await _press(t, kit, sample, "SignIn")
	t.equal(kit["http"].count("/v1/player/"), 1)
	t.check(_said(sample).contains("Already signed in as p-1."), _said(sample))

	t.test("the next player sees nothing of the one before while the shop is read, or when it cannot be")
	sample.owned = {"hat": 1}
	sample._waiting_for_delivery["potion"] = true
	kit["session"].clear()
	kit["shop"].clear_cache()
	kit["http"].routes[LIST] = [{"status": 500, "text": "{}"}]
	kit["http"].routes["/v1/player/"] = [{"text": signed.replace("p-1", "p-2")}]
	await _press(t, kit, sample, "SignIn")
	t.equal([sample.get_node("%Wallet").text, _rows(sample)[0]], ["Wallet: not read", ["Hat", "[Press Refresh]"]])
	t.equal(_rows(sample)[2], ["Potion", "5 Gold"], "what an earlier player waited for is not this one's")
	t.check(not _said(sample).contains("p-1"), _said(sample))
	await _close(t, kit, sample)

	t.test("a device registered before is signed in")
	var known := _web_kit(t, {"/v1/player/": [{"status": 409, "text": _screen._refusal("player.device_already_registered")},
		{"text": signed}]}, [], false)
	var again := await _open(t, known)
	t.check(await again.sign_in(), _status(again))
	t.equal([known["http"].count("/v1/player/"), _rows(again).size()], [2, 4])
	await _close(t, known, again)

	t.test("a refused sign-in says why")
	var refused := _web_kit(t, {"/v1/player/": [{"status": 500, "text": "{}"}]}, [], false)
	var nobody := await _open(t, refused)
	t.check(not await nobody.sign_in())
	t.check(_status(nobody).begins_with("Could not sign in: "), _status(nobody))
	await _close(t, refused, nobody)
