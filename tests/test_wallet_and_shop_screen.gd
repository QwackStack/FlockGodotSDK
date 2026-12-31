extends RefCounted

## The calls a shop screen needs: the wallet, what the player owns, using one of an
## item, and a purchase sent again under its key when no answer came.
##
## The server's part of the key is measured live, not here: a second send under a key
## answers the first purchase. This suite proves what the SDK sends and what it says.

const Shop := preload("res://tests/test_shop.gd")

const ROOT := "user://flock_test/wallet_and_shop_screen"
const TEMPLATES := "/v1/player_template"
const ROWS := "/v1/player_data"

const NO_ANSWER := {"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}
const SERVER_DOWN := {"status": 503, "text": "{}"}
const BOUGHT := {"text": Shop._PURCHASE_PLAIN}

const _TEMPLATES := '{"error":{"code":null},"response":{"message":null,"code":null},"result":[' + \
	'{"id":"tpl-c","name":"Currency","tag":"currency","game_id":"g-1","schema":[],"created_at":"","updated_at":""}]}'


func run(t) -> void:
	_wallet(t)
	await _get_wallet(t)
	await _balances(t)
	await _sent_again(t)
	await _settled_after_no_answer(t)
	await _sending_again_stops(t)
	await _outcome_unknown_flag(t)
	await _cut_short(t)
	await _owned(t)
	await _consume_one(t)
	Shop.new()._delete_tree(ROOT)


# ── FlockWallet ──────────────────────────────────────────────────────────────

func _wallet(t) -> void:
	t.section("Wallet — balances by currency code")
	var wallet := FlockWallet._from_row(_row('{"game_currencies":{"Gold":480.0,"Shard":0,"Note":"x","Off":null},"real_currencies":{"USD":5}}'))

	t.test("balances read as whole numbers, and anything else in the row is no balance")
	t.equal(wallet.game_currencies, {"Gold": 480, "Shard": 0} as Dictionary[String, int])
	t.equal(typeof(wallet.game_currencies["Gold"]), TYPE_INT)
	t.equal(wallet.real_currencies, {"USD": 5} as Dictionary[String, int])

	t.test("balance_of answers 0 for a currency not held, and holds tells that from an empty balance")
	t.equal(wallet.balance_of("Gold"), 480)
	t.equal(wallet.balance_of("USD"), 5)
	t.equal([wallet.balance_of("Shard"), wallet.holds("Shard")], [0, true])
	t.equal([wallet.balance_of("Gems"), wallet.holds("Gems")], [0, false])
	t.equal([wallet.balance_of("gold"), wallet.holds("gold")], [0, false], "codes are case-sensitive")
	t.check(wallet.holds("USD"))

	t.test("a code held as both answers the game currency, which is what a purchase spends")
	t.equal(FlockWallet._from_row(_row('{"game_currencies":{"X":1},"real_currencies":{"X":9}}')).balance_of("X"), 1)

	t.test("can_afford covers the price exactly, and only from a game currency the wallet holds")
	t.check(wallet.can_afford(_item(480, "Gold")), "the exact price")
	t.check(not wallet.can_afford(_item(481, "Gold")), "one short")
	t.check(wallet.can_afford(_item(0, "Shard")), "a free item in a held currency")
	t.check(not wallet.can_afford(_item(0, "Gems")), "the server refuses a currency the wallet does not hold, even at 0")
	t.check(not wallet.can_afford(_item(1, "USD")), "a real currency is never spent from the wallet")
	t.check(not wallet.can_afford(_item(1, "Gold", true)), "a real-money item is never bought from it")
	t.check(not wallet.can_afford(null))

	t.test("no row is an empty wallet")
	t.equal(FlockWallet._from_row(null).game_currencies.size() + FlockWallet._from_row(FlockPlayerData.new()).game_currencies.size(), 0)


func _get_wallet(t) -> void:
	t.section("Wallet — Flock.player.get_wallet()")

	t.test("it is read once, and the next call answers from memory")
	var kit := _kit(t, _wallet_routes())
	var first: FlockResult = await t.await_request(kit["player"].get_wallet())
	t.check(first.ok, str(first.error))
	t.equal((first.value as FlockWallet).balance_of("Gold"), 480)
	var reads: int = kit["http"].calls.size()
	await t.await_request(kit["player"].get_wallet())
	t.equal(kit["http"].calls.size(), reads, "no request")

	t.test("clear_player_data_cache() makes the next call ask the server")
	kit["player"].clear_player_data_cache()
	await t.await_request(kit["player"].get_wallet())
	t.equal(kit["http"].calls.size() - reads, 1)

	t.test("a purchase's wallet is what it answers next, and the wallet read before does not change")
	kit["http"].routes[Shop.TRANSACTION] = [{"text": Shop._PURCHASE_PACK}]
	await t.await_request(kit["shop"].purchase("si-1"))
	var rows_read: int = kit["http"].count(ROWS)
	var after: FlockResult = await t.await_request(kit["player"].get_wallet())
	t.equal((after.value as FlockWallet).balance_of("Gold"), 380)
	t.equal(kit["http"].count(ROWS), rows_read, "with no read of the server")
	t.equal((first.value as FlockWallet).balance_of("Gold"), 480)

	t.test("signed out it is refused, and nothing is sent")
	var nobody := _kit(t, _wallet_routes(), false)
	t.equal((await t.await_request(nobody["player"].get_wallet())).error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(nobody["http"].calls.size(), 0)

	t.test("the next player never reads the last one's balance")
	_sign_in_as(kit, "p-2")
	kit["http"].routes[ROWS] = [{"text": _page([Shop._WALLET.replace('"p-1"', '"p-2"').replace('"value":480', '"value":7')])}]
	t.equal(((await t.await_request(kit["player"].get_wallet())).value as FlockWallet).balance_of("Gold"), 7)

	t.test("a player who changes while it is read never gets the other one's balance")
	for held in [TEMPLATES, ROWS]:
		var switching := _kit(t, _wallet_routes())
		switching["http"].routes[held][0]["held"] = true
		var reading: Array[FlockRequest] = [switching["player"].get_wallet(), switching["player"].get_my_data_by_template("tpl-c")]
		for _frame in 20:
			await t.settle()
			if switching["http"].count(held) > 0:
				break
		t.equal(switching["http"].count(held), 1, "the precondition: it is waiting for %s" % [held])
		_sign_in_as(switching, "p-2")
		switching["http"].release()
		for read in reading if held == ROWS else [reading[0]]:
			t.equal((await t.await_request(read)).error_code(), FlockError.CANCELLED, held)

	t.test("a player with no wallet is a failure that says how one is made, not a wallet of zeros")
	for routes in [{TEMPLATES: [{"text": _TEMPLATES}], ROWS: [{"text": _page([])}]},
			{TEMPLATES: [{"text": _TEMPLATES.replace('"tag":"currency"', '"tag":"other"')}], ROWS: [{"text": _page([])}]}]:
		var none: FlockResult = await t.await_request(_kit(t, routes)["player"].get_wallet())
		t.equal(none.error_code(), FlockError.SHOP_WALLET_NOT_FOUND)
		t.equal(none.error.hint(), FlockErrorHints.PLAYER_HAS_NO_WALLET)

	t.test("a read that fails keeps its own failure")
	var down := _kit(t, {TEMPLATES: [{"status": 403, "text": "{}"}]})
	t.equal((await t.await_request(down["player"].get_wallet())).error_code(), FlockError.FORBIDDEN)


func _balances(t) -> void:
	t.section("Wallet — the balances a purchase and a consume report")
	var kit := _kit(t, {Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN}],
		Shop.TRANSACTION: [BOUGHT, {"text": Shop._PURCHASE_NO_WALLET}],
		Shop.CONSUME: [{"text": Shop._CONSUME_WITH_WALLET}, {"text": Shop._CONSUME}]})

	t.test("they are the wallet's, by code, and empty rather than null when nothing moved")
	t.equal((await t.await_request(kit["shop"].purchase("si-1"))).value.balances.balance_of("Gold"), 480)
	var free: FlockPurchaseResult = (await t.await_request(kit["shop"].purchase("si-1"))).value
	t.check(not free.has_wallet() and free.balances != null and not free.balances.holds("Gold"))
	t.equal((await t.await_request(kit["shop"].consume("inv-1"))).value.balances.balance_of("Gold"), 380)
	var plain: FlockConsumeResult = (await t.await_request(kit["shop"].consume("inv-1"))).value
	t.check(not plain.has_wallet() and plain.balances != null and not plain.balances.holds("Gold"))


# ── A purchase sent again under its key ──────────────────────────────────────

func _sent_again(t) -> void:
	t.section("Purchase — sent again under its key when no answer came")

	for failure in [NO_ANSWER, SERVER_DOWN, {"result_code": HTTPRequest.RESULT_CONNECTION_ERROR, "status": 0},
			{"status": 429, "text": "{}"}]:
		t.test("a purchase meeting %s is sent again with the same body, and its answer is the purchase" % [failure])
		var kit := _buying(t, [failure, failure, BOUGHT])
		var bought: FlockResult = await t.await_request(kit["shop"].purchase("si-1"))
		t.check(bought.ok, str(bought.error))
		t.equal(bought.value.purchase_id, "pur-1")
		var sent := _purchases_sent(kit)
		t.equal(sent.size(), 3)
		t.check(sent[0] == sent[1] and sent[1] == sent[2], "the same body, key included: %s" % [sent])
		t.equal(str(JSON.parse_string(sent[0])["idempotency_key"]).length(), 32, "the server takes 1 to 100 characters")

	t.test("every purchase has a key of its own")
	var two := _buying(t, [BOUGHT])
	await t.await_request(two["shop"].purchase("si-1"))
	await t.await_request(two["shop"].purchase("si-1"))
	await t.await_request(two["shop"].purchase_for_player("si-1", "p-1"))
	var keys := {}
	for body in _purchases_sent(two):
		keys[JSON.parse_string(body)["idempotency_key"]] = true
	t.equal(keys.size(), 3)

	t.test("it stops at max_attempts, with the outcome unknown")
	var never := _buying(t, [NO_ANSWER])
	never["http"].max_attempts = 3
	var lost: FlockResult = await t.await_request(never["shop"].purchase("si-1"))
	t.equal(lost.error_code(), FlockError.TIMEOUT)
	t.check(lost.error.outcome_unknown)
	t.equal(lost.error.hint(), FlockShopProvider._FIX_PURCHASE_OUTCOME_UNKNOWN)
	t.equal(_purchases_sent(never).size(), 3)

	t.test("the counter-case: a refusal, or an answer that cannot be read, is not sent again")
	for answer in [{"status": 422, "text": _refusal("shop.insufficient_funds")}, {"status": 200, "text": "<html>"}]:
		var once := _buying(t, [answer, BOUGHT])
		t.check(not (await t.await_request(once["shop"].purchase("si-1"))).ok)
		t.equal(_purchases_sent(once).size(), 1)

	t.test("the counter-case: a consume is still never sent again")
	var others := _kit(t, {Shop.CONSUME: [NO_ANSWER]})
	await t.await_request(others["shop"].consume("inv-1"))
	t.equal(others["http"].count(Shop.CONSUME), 1)

	t.test("a token that expires between two sends is renewed, under the same key")
	var expired := _buying(t, [NO_ANSWER, {"status": 401, "text": Shop._EXPIRED}, BOUGHT])
	expired["http"].routes[Shop.REFRESH] = [{"text": Shop._RENEWED}]
	t.check((await t.await_request(expired["shop"].purchase("si-1"))).ok)
	var renewed := _purchases_sent(expired)
	t.equal([renewed.size(), renewed[0] == renewed[2]], [3, true])


func _settled_after_no_answer(t) -> void:
	t.section("Purchase — what an answer after a send with no answer proves")

	for code in ["shop.insufficient_funds", "shop.currency_not_held", "shop.item_not_for_sale", "shop.real_currency_needs_checkout",
			"shop.pack_grants_nothing", "shop.malformed_reward", "shop.reward_currency_not_held"]:
		t.test("%s says no earlier send bought it either" % [code])
		var refused: FlockResult = await t.await_request(
			_buying(t, [NO_ANSWER, {"status": 422, "text": _refusal(code)}])["shop"].purchase("si-1"))
		t.equal(refused.error_code(), code)
		t.check(not refused.error.outcome_unknown)
		t.equal(refused.error.hint(), FlockErrorHints.for_code(code), "so it keeps its own fix")

	for code in ["shop.item_not_found", "shop.wallet_not_found", "shop.player_mismatch"]:
		t.test("%s does not: the server answers it before it looks the key up" % [code])
		var kit := _buying(t, [NO_ANSWER, {"status": 404, "text": _refusal(code)}])
		var unsure: FlockResult = await t.await_request(kit["shop"].purchase("si-1"))
		t.equal(unsure.error_code(), code)
		t.check(unsure.error.outcome_unknown)
		t.equal(unsure.error.hint(), FlockShopProvider._FIX_PURCHASE_OUTCOME_UNKNOWN)

		var first: FlockResult = await t.await_request(
			_buying(t, [{"status": 404, "text": _refusal(code)}])["shop"].purchase("si-1"))
		t.check(not first.error.outcome_unknown, "the counter-case: as the first answer it is a plain refusal")


func _sending_again_stops(t) -> void:
	t.section("Purchase — when it is not sent again")

	var changes := {
		"cancelled": func(kit: Dictionary, buying: FlockRequest) -> void: buying.cancel(),
		"signed out": func(kit: Dictionary, _b: FlockRequest) -> void: kit["session"].clear(),
		"another player signed in": func(kit: Dictionary, _b: FlockRequest) -> void: _sign_in_as(kit, "p-2"),
		"configured again": func(kit: Dictionary, _b: FlockRequest) -> void: kit["http"].configure("https://other.example.test", "key-2", "gv-1"),
		"Flock freed": func(kit: Dictionary, _b: FlockRequest) -> void: kit["http"].free(),
		"nothing (the counter-case)": func(_k: Dictionary, _b: FlockRequest) -> void: pass,
	}
	for change in changes:
		t.test("%s while it waits to be sent again" % [change])
		var kit := _buying(t, [NO_ANSWER, BOUGHT])
		kit["http"].retry_base_delay_seconds = 1.0
		kit["http"].retry_use_jitter = false
		var buying: FlockRequest = kit["shop"].purchase("si-1")
		for _frame in 20:
			await t.settle()
			if _purchases_sent(kit).size() > 0:
				break
		await t.settle()
		t.equal(_purchases_sent(kit).size(), 1, "the precondition: one send, waiting for the next")
		changes[change].call(kit, buying)
		var answer: FlockResult = await t.await_request(buying)
		await t.wait(1.2)
		var expected_sends: int = 2 if change.begins_with("nothing") else 1
		if change != "Flock freed":
			t.equal(_purchases_sent(kit).size(), expected_sends)
		if change == "cancelled":
			t.equal(answer.error_code(), FlockError.CANCELLED)
		elif expected_sends == 1:
			t.check(answer.error.outcome_unknown, "the send already made may have bought it")
		else:
			t.check(answer.ok)


func _outcome_unknown_flag(t) -> void:
	t.section("outcome_unknown — on a purchase, a consume and a grant, and nothing else")

	t.test("a purchase or consume whose answer names nothing is not a success")
	var kit := _buying(t, [{"text": "{}"}, {"text": '{"purchase_id":null}'}])
	kit["http"].routes[Shop.CONSUME] = [{"text": "{}"}, {"text": '{"inventory":{"id":null}}'}]
	for call in [kit["shop"].purchase("si-1"), kit["shop"].consume("inv-1"), kit["shop"].purchase("si-1"), kit["shop"].consume("inv-1")]:
		var unnamed: FlockResult = await t.await_request(call)
		t.equal(unnamed.error_code(), FlockError.INVALID_RESPONSE)
		t.check(unnamed.error.outcome_unknown)

	t.test("a consume with no answer sets it, and a refused one does not")
	kit["http"].routes[Shop.CONSUME] = [NO_ANSWER, {"status": 409, "text": _refusal("player_inventory.already_used")}]
	t.check((await t.await_request(kit["shop"].consume("inv-1"))).error.outcome_unknown)
	t.check(not (await t.await_request(kit["shop"].consume("inv-1"))).error.outcome_unknown)

	t.test("a grant with no answer sets it, and a refused one does not")
	var granting := _kit(t, _wallet_routes().merged({"/v1/game_command/add_game_funds": [SERVER_DOWN]}))
	t.check((await t.await_request(granting["player"].add_game_funds("Gold", 5))).error.outcome_unknown)
	t.equal(granting["http"].count("/v1/game_command/add_game_funds"), 1)
	granting["http"].routes["/v1/game_command/add_game_funds"] = [{"status": 404, "text": _refusal("game_command.currency_not_found")}]
	t.check(not (await t.await_request(granting["player"].add_game_funds("Gold", 5))).error.outcome_unknown)

	t.test("a read with no answer never sets it")
	kit["http"].routes[Shop.INVENTORY] = [NO_ANSWER]
	t.check(not (await t.await_request(kit["shop"].get_my_inventory())).error.outcome_unknown)


# ── What the player owns ─────────────────────────────────────────────────────

func _cut_short(t) -> void:
	t.section("Money calls cut short by Flock leaving the scene tree")
	var calls := {
		"purchase": [Shop.TRANSACTION, func(kit: Dictionary) -> FlockRequest: return kit["shop"].purchase("si-1")],
		"consume": ["/consume", func(kit: Dictionary) -> FlockRequest: return kit["shop"].consume("entry-1")],
		"grant": ["/v1/game_command/add_game_funds", func(kit: Dictionary) -> FlockRequest: return kit["player"].add_game_funds("Gold", 5)],
	}
	for call in calls:
		t.test("a %s on the wire has an unknown outcome, and is sent once" % [call])
		var route: String = calls[call][0]
		var kit := _kit(t, _wallet_routes().merged({route: [{"text": "{}", "held": true}]}))
		var under_way: FlockRequest = calls[call][1].call(kit)
		for _frame in 20:
			await t.settle()
			if kit["http"].count(route) > 0:
				break
		t.equal(kit["http"].count(route), 1, "the precondition: it is on the wire")
		t.root.remove_child(kit["http"])
		var ended: FlockResult = await t.await_request(under_way)
		t.equal(ended.error_code(), FlockError.CANCELLED)
		t.check(ended.error.outcome_unknown, "it may have gone through")
		t.equal(kit["http"].count(route), 1)
		kit["http"].free()

	for call in calls:
		t.test("a %s the game cancels once it was sent has an unknown outcome" % [call])
		var cancelling := _kit(t, _wallet_routes().merged({calls[call][0]: [{"text": "{}", "held": true}]}))
		var sent: FlockRequest = calls[call][1].call(cancelling)
		for _frame in 20:
			await t.settle()
			if cancelling["http"].count(calls[call][0]) > 0:
				break
		sent.cancel()
		t.equal(sent.result.error_code(), FlockError.CANCELLED)
		t.check(sent.result.error.outcome_unknown, "it may have gone through")
		cancelling["http"].release()
		await t.settle()

	t.test("the counter-cases: cancelled before anything was sent, or a read, is not unknown")
	var unsent := _kit(t, {Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN, "held": true}]})
	var buying: FlockRequest = unsent["shop"].purchase("si-1")
	var reading := FlockRequest.new()
	unsent["http"].send("get_shop_item", null, {"shop_item_id": "si-1"}, {}, 0, reading)
	await t.settle()
	for early in [buying, reading]:
		early.cancel()
		t.check(not early.result.error.outcome_unknown)
	unsent["http"].release()
	await t.settle()

	t.test("two saves in a row both end when Flock is freed")
	var freed := _kit(t, {"/v1/game_command": [{"text": "{}", "held": true}]})
	var first: FlockRequest = freed["player"].update_player_data("row-1", {"a": 1})
	var second: FlockRequest = freed["player"].update_player_data("row-1", {"a": 2})
	await t.settle()
	freed["http"].free()
	t.equal((await t.await_request(first)).error_code(), FlockError.CANCELLED)
	t.equal((await t.await_request(second)).error_code(), FlockError.CANCELLED)


func _owned(t) -> void:
	t.section("Owned items — counted over every page")

	# Page 2 repeats inv-2: a row bought between the two reads moved it there.
	var pages := [{"text": _page([_entry("inv-1", "sword"), _entry("inv-2", "sword"),
			_entry("inv-3", "potion", "used"), _entry("inv-4", "potion", "revoked")], 6, 1, 4)},
		{"text": _page([_entry("inv-2", "sword"), _entry("inv-5", "shield")], 6, 2, 4)}]

	t.test("unused entries are counted by item, each entry once; used and refunded ones are not")
	var kit := _kit(t, {Shop.INVENTORY: pages.duplicate()})
	var counted: FlockResult = await t.await_request(kit["shop"].get_owned_item_counts())
	t.equal(counted.value, {"sword": 2, "shield": 1} as Dictionary[String, int])
	t.equal(kit["http"].count(Shop.INVENTORY), 2)
	t.check(kit["http"].last_url.contains("page=2"))

	t.test("owns answers for one item, and is never served from an earlier read")
	for case in [["shield", true], ["potion", false], ["gem", false]]:
		kit["http"].routes[Shop.INVENTORY] = pages.duplicate()
		var before: int = kit["http"].count(Shop.INVENTORY)
		var owned: FlockResult = await t.await_request(kit["shop"].owns(case[0]))
		t.equal([typeof(owned.value), owned.value], [TYPE_BOOL, case[1]], case[0])
		t.equal(kit["http"].count(Shop.INVENTORY) - before, 2)

	t.test("a player who owns nothing has no counts, and a total larger than the rows sent cannot page for ever")
	kit["http"].routes[Shop.INVENTORY] = [{"text": _page([])}]
	t.equal((await t.await_request(kit["shop"].get_owned_item_counts())).value.size(), 0)
	kit["http"].routes[Shop.INVENTORY] = [{"text": _page([], 50, 1, 4)}]
	t.check((await t.await_request(kit["shop"].get_owned_item_counts())).ok)

	t.test("a page that fails is the answer: a partial count is never given")
	for call in ["get_owned_item_counts", "owns"]:
		kit["http"].routes[Shop.INVENTORY] = [pages[0], {"status": 403, "text": "{}"}]
		var partial: FlockResult = await t.await_request(
			kit["shop"].owns("sword") if call == "owns" else kit["shop"].get_owned_item_counts())
		t.equal(partial.error_code(), FlockError.FORBIDDEN, call)

	t.test("signed out, or with no item named, nothing is sent")
	var nobody := _kit(t, {Shop.INVENTORY: pages}, false)
	for call in [nobody["shop"].get_owned_item_counts(), nobody["shop"].owns("sword"), nobody["shop"].consume_one("sword")]:
		t.equal((await t.await_request(call)).error_code(), FlockError.NOT_SIGNED_IN)
	for call in [nobody["shop"].owns(""), nobody["shop"].consume_one("")]:
		t.equal((await t.await_request(call)).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(nobody["http"].calls.size(), 0)

	t.test("a player who changes while the pages are read is never mixed with the next one")
	var held := _kit(t, {Shop.INVENTORY: [{"text": pages[0]["text"], "held": true}, pages[1]]})
	var counting: FlockRequest = held["shop"].get_owned_item_counts()
	await t.settle()
	_sign_in_as(held, "p-2")
	held["http"].release()
	t.equal((await t.await_request(counting)).error_code(), FlockError.CANCELLED)
	t.equal(held["http"].count(Shop.INVENTORY), 1, "the second page is not asked for")


func _consume_one(t) -> void:
	t.section("consume_one — one entry, or none")
	var two_potions := {"text": _page([_entry("inv-0", "sword"), _entry("inv-7", "potion", "used"),
		_entry("inv-1", "potion"), _entry("inv-2", "potion")])}
	var already_used := {"status": 409, "text": _refusal("player_inventory.already_used")}
	var eaten := {"text": Shop._CONSUME}

	t.test("it uses the first unused entry of that item, and no other")
	var kit := _kit(t, {Shop.CONSUME: [eaten], Shop.INVENTORY: [two_potions]})
	var used: FlockResult = await t.await_request(kit["shop"].consume_one("potion"))
	t.check(used.ok, str(used.error))
	t.check(used.value is FlockConsumeResult)
	t.check(kit["http"].last_url.contains("/inv-1/consume"), kit["http"].last_url)
	t.equal(kit["http"].count(Shop.CONSUME), 1)

	t.test("an entry used meanwhile is passed over for the next")
	kit = _kit(t, {Shop.CONSUME: [already_used, eaten], Shop.INVENTORY: [two_potions]})
	t.check((await t.await_request(kit["shop"].consume_one("potion"))).ok)
	t.equal(kit["http"].count(Shop.CONSUME), 2)
	t.check(kit["http"].last_url.contains("/inv-2/consume"), kit["http"].last_url)

	t.test("with none left it answers ITEM_NOT_OWNED and how to avoid it")
	kit = _kit(t, {Shop.CONSUME: [already_used], Shop.INVENTORY: [two_potions]})
	var none: FlockResult = await t.await_request(kit["shop"].consume_one("potion"))
	t.equal(none.error_code(), FlockError.ITEM_NOT_OWNED)
	t.check(none.error.hint().contains("get_owned_item_counts()") and not none.error.outcome_unknown)
	t.equal(kit["http"].count(Shop.CONSUME), 2)

	t.test("an item never held uses nothing")
	kit = _kit(t, {Shop.CONSUME: [eaten], Shop.INVENTORY: [two_potions]})
	t.equal((await t.await_request(kit["shop"].consume_one("shield"))).error_code(), FlockError.ITEM_NOT_OWNED)
	t.equal(kit["http"].count(Shop.CONSUME), 0)

	t.test("any other failure stops it, so one call never uses two")
	for failure in [NO_ANSWER, SERVER_DOWN, {"status": 422, "text": _refusal("shop.malformed_reward")}]:
		kit = _kit(t, {Shop.CONSUME: [failure, eaten], Shop.INVENTORY: [two_potions]})
		var stopped: FlockResult = await t.await_request(kit["shop"].consume_one("potion"))
		t.check(not stopped.ok)
		t.equal(stopped.error.outcome_unknown, failure.get("status") != 422)
		t.equal(kit["http"].count(Shop.CONSUME), 1)

	t.test("cancelled, or its player changed, while the inventory is read: nothing is used")
	for change in ["cancel", "sign in", "nothing (the counter-case)"]:
		kit = _kit(t, {Shop.CONSUME: [eaten], Shop.INVENTORY: [{"text": two_potions["text"], "held": true}]})
		var using: FlockRequest = kit["shop"].consume_one("potion")
		await t.settle()
		if change == "cancel":
			using.cancel()
		elif change == "sign in":
			_sign_in_as(kit, "p-2")
		kit["http"].release()
		var answer: FlockResult = await t.await_request(using)
		await t.settle()
		await t.settle()
		var stays: bool = change.begins_with("nothing")
		t.equal([answer.error_code(), kit["http"].count(Shop.CONSUME)], ["", 1] if stays else [FlockError.CANCELLED, 0], change)

	t.test("cancelled, or its player changed, while an entry is consumed: the next is left alone")
	for change in ["cancel", "sign in"]:
		kit = _kit(t, {Shop.CONSUME: [already_used.merged({"held": true}), eaten], Shop.INVENTORY: [two_potions]})
		var using: FlockRequest = kit["shop"].consume_one("potion")
		for _frame in 20:
			await t.settle()
			if kit["http"].held.size() > 0:
				break
		if change == "cancel":
			using.cancel()
		else:
			_sign_in_as(kit, "p-2")
		kit["http"].release()
		t.equal((await t.await_request(using)).error_code(), FlockError.CANCELLED, change)
		await t.settle()
		await t.settle()
		t.equal(kit["http"].count(Shop.CONSUME), 1, change)


# ── Helpers ──────────────────────────────────────────────────────────────────

var _kits := 0


func _kit(t, routes: Dictionary, signed_in: bool = true) -> Dictionary:
	var http := Shop.RecordingFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	http.routes = routes
	t.root.add_child(http)
	_kits += 1
	var cache := FlockCache.new(FlockSnapshotStore.new("%s/%d" % [ROOT, _kits]), func() -> bool: return false)
	var events := FlockEvents.new()
	var kit := {"http": http, "session": FlockSession.new(http, events, FlockTokenStore.new())}
	if signed_in:
		_sign_in_as(kit, "p-1")
	kit["player"] = FlockPlayerProvider.new(http, kit["session"], events, cache)
	kit["shop"] = FlockShopProvider.new(http, kit["session"], events, cache, kit["player"])
	return kit


func _sign_in_as(kit: Dictionary, player_id: String) -> void:
	kit["session"].adopt({"player_id": player_id, "access_token": "token-" + player_id, "refresh_token": "refresh"}, "email")


func _buying(t, answers: Array) -> Dictionary:
	return _kit(t, {Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN}], Shop.TRANSACTION: answers})


func _wallet_routes() -> Dictionary:
	return {TEMPLATES: [{"text": _TEMPLATES}], ROWS: [{"text": _page([Shop._WALLET])}],
		Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN}]}


func _purchases_sent(kit: Dictionary) -> Array:
	return kit["http"].sent.filter(func(body: String) -> bool: return body.contains('"idempotency_key"'))


func _page(rows: Array, total: int = -1, page: int = 1, limit: int = 100) -> String:
	return '{"items":[%s],"total":%d,"page":%d,"limit":%d}' % [",".join(rows), total if total >= 0 else rows.size(), page, limit]


func _entry(id: String, shop_item_id: String, status: String = "unused") -> String:
	return '{"id":"%s","player_id":"p-1","shop_item_id":"%s","status":"%s","created_at":"","used_at":null}' % [id, shop_item_id, status]


func _refusal(code: String) -> String:
	return '{"detail":{"code":"%s","message":"refused"}}' % [code]


func _row(data: String) -> FlockPlayerData:
	return FlockPlayerData.from_dict({"id": "pd-w", "data": JSON.parse_string(data)})


func _item(price: int, currency: String, real_money: bool = false) -> FlockShopItem:
	return FlockShopItem.from_dict({"id": "si", "price": price, "currency": currency, "is_real_money": real_money})
