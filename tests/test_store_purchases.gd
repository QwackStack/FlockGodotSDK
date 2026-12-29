extends RefCounted

## Redeeming what a player bought in Google Play or the App Store: what is sent, what is
## sent again, and what a failure says about a player who has already paid the store.
##
## That a repeat answers the first delivery is the server's part, not proved here.

const Shop := preload("res://tests/test_shop.gd")
const Screen := preload("res://tests/test_wallet_and_shop_screen.gd")

const REDEEM := "/v1/shop/validate-receipt"

var _screen := Screen.new()


func run(t) -> void:
	_endpoint(t)
	await _what_is_sent(t)
	await _refused_before_sending(t)
	await _delivered(t)
	await _sent_again(t)
	await _refusals(t)
	await _outcome_unknown(t)
	await _player_changes(t)
	await _no_analytics(t)
	await _account_token(t)
	Shop.new()._delete_tree(Screen.ROOT)
	Shop.new()._cleanup()


func _endpoint(t) -> void:
	t.section("Store purchases — the route")
	t.test("it answers its model at the root, and the shop, not the transport, sends it again")
	t.check(FlockEndpoints.has_endpoint("validate_receipt"))
	if FlockEndpoints.has_endpoint("validate_receipt"):
		var route := FlockEndpoints.get_endpoint("validate_receipt")
		t.equal([route["method"], route["path"], route["shape"], route["retryable"], route["bearer"]],
			["POST", REDEEM, FlockEndpoints.SHAPE_ROOT, false, true])


func _what_is_sent(t) -> void:
	t.section("Store purchases — what is sent")
	var kit := _kit(t, [Screen.BOUGHT])

	t.test("Google Play sends its product id and purchase token, and names no player")
	t.check((await t.await_request(_google(kit))).ok)
	t.equal(JSON.parse_string(kit["http"].sent[-1]), {"shop_item_id": "si-1", "provider": "google_play",
		"receipt": {"product_id": "com.game.gems", "purchase_token": "token.AO-J1Oz"}})
	t.equal(kit["http"].bearers[-1], "token-p-1", "the server redeems for the player of the token")

	t.test("the App Store sends its transaction id")
	t.check((await t.await_request(_apple(kit))).ok)
	t.equal(JSON.parse_string(kit["http"].sent[-1]), {"shop_item_id": "si-1", "provider": "apple_app_store",
		"receipt": {"transaction_id": "2000000999999999"}})

	t.test("nothing else is asked: the item is not read first")
	t.equal(kit["http"].calls.size(), 2)


func _refused_before_sending(t) -> void:
	t.section("Store purchases — refused before anything is sent")
	var kit := _kit(t, [Screen.BOUGHT])
	var shop: FlockShopProvider = kit["shop"]
	var bad := {
		"shop item id": [shop.redeem_google_play_purchase("", "p", "tok"), shop.redeem_app_store_purchase("", "1")],
		"product id": [shop.redeem_google_play_purchase("si-1", "", "tok"), shop.redeem_google_play_purchase("si-1", "p ", "tok")],
		"purchase token": [shop.redeem_google_play_purchase("si-1", "p", ""), shop.redeem_google_play_purchase("si-1", "p", "tok\n")],
		"transaction id": [shop.redeem_app_store_purchase("si-1", ""), shop.redeem_app_store_purchase("si-1", " 1")],
	}
	for named in bad:
		t.test("an empty %s, or a store's id with spaces around it, is refused by name" % [named])
		for call in bad[named]:
			var refused: FlockResult = await t.await_request(call)
			t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
			t.check(refused.error.message.contains(named), refused.error.message)
	t.equal(kit["http"].calls.size(), 0)

	t.test("with nobody signed in it is refused, and nothing is sent")
	var nobody := _kit(t, [Screen.BOUGHT], false)
	for call in [_google(nobody), _apple(nobody)]:
		t.equal((await t.await_request(call)).error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(nobody["http"].calls.size(), 0)


func _delivered(t) -> void:
	t.section("Store purchases — what a redeemed purchase answers")

	t.test("it answers the purchase, and its wallet is what get_wallet() answers next")
	var kit: Dictionary = _screen._kit(t, _screen._wallet_routes().merged({REDEEM: [{"text": Shop._PURCHASE_PACK}]}))
	await t.await_request(kit["player"].get_wallet())
	var rows_read: int = kit["http"].count(Screen.ROWS)
	var redeemed: FlockResult = await t.await_request(_google(kit))
	t.check(redeemed.ok and redeemed.value is FlockPurchaseResult and not redeemed.value.purchase_id.is_empty())
	t.equal((await t.await_request(kit["player"].get_wallet())).value.balance_of("Gold"), 380)
	t.equal(kit["http"].count(Screen.ROWS), rows_read, "with no read of the server")


func _sent_again(t) -> void:
	t.section("Store purchases — sent again when no answer came")

	for failure in [Screen.NO_ANSWER, Screen.SERVER_DOWN, {"status": 429, "text": "{}"},
			_refusal(503, "payment_provider.store_unavailable")]:
		t.test("one meeting %s is sent again with the same body" % [failure])
		var kit := _kit(t, [failure, failure, Screen.BOUGHT])
		t.check((await t.await_request(_google(kit))).ok)
		t.equal(kit["http"].sent.size(), 3)
		t.check(kit["http"].sent[0] == kit["http"].sent[2])

	t.test("it stops at max_attempts")
	var never := _kit(t, [Screen.NO_ANSWER])
	never["http"].max_attempts = 3
	t.equal((await t.await_request(_google(never))).error_code(), FlockError.TIMEOUT)
	t.equal(never["http"].sent.size(), 3)

	t.test("an expired token is renewed and it is sent again")
	var expired := _kit(t, [{"status": 401, "text": Shop._EXPIRED}, Screen.BOUGHT])
	expired["http"].routes[Shop.REFRESH] = [{"text": Shop._RENEWED}]
	t.check((await t.await_request(_google(expired))).ok)
	t.equal(expired["http"].count(REDEEM), 2)


func _refusals(t) -> void:
	t.section("Store purchases — a refusal is sent once and keeps its own fix")
	for refusal in [[422, "payment_provider.receipt_invalid"], [422, "payment_provider.receipt_pending"],
			[422, "payment_provider.store_credentials_rejected"], [422, "payment_provider.receipt_product_mismatch"],
			[403, "payment_provider.receipt_belongs_to_another_player"], [404, "payment_provider.provider_not_found"],
			[503, "payment_provider.credentials_unreadable"], [404, "shop.item_not_found"]]:
		t.test("%s" % [refusal[1]])
		var kit := _kit(t, [_refusal(refusal[0], refusal[1]), Screen.BOUGHT])
		var refused: FlockResult = await t.await_request(_google(kit))
		t.equal(refused.error_code(), refusal[1])
		t.equal(kit["http"].sent.size(), 1)
		t.check(not refused.error.outcome_unknown, "the server said nothing was delivered")
		t.equal(refused.error.hint(), FlockErrorHints.for_code(refusal[1]))

	t.test("a store that stays out of reach is not an unknown outcome: the server said nothing was delivered")
	var busy := _kit(t, [_refusal(503, "payment_provider.store_unavailable")])
	var unavailable: FlockResult = await t.await_request(_google(busy))
	t.check(not unavailable.error.outcome_unknown)
	t.equal(unavailable.error.hint(), FlockErrorHints.for_code("payment_provider.store_unavailable"))

	for code in ["payment_provider.receipt_pending", "payment_provider.receipt_belongs_to_another_player"]:
		t.test("%s after a send with no answer says that send delivered nothing either" % [code])
		var sure: FlockResult = await t.await_request(_google(_kit(t, [Screen.NO_ANSWER, _refusal(422, code)])))
		t.equal([sure.error_code(), sure.error.outcome_unknown], [code, false])
		t.equal(sure.error.hint(), FlockErrorHints.for_code(code))

	t.test("a fix that says to redeem again names the calls that do")
	for code in ["payment_provider.receipt_pending", "payment_provider.store_unavailable", "payment_provider.receipt_invalid",
			"payment_provider.provider_not_found", "shop.real_currency_needs_checkout"]:
		for call in ["Flock.shop.redeem_google_play_purchase()", "Flock.shop.redeem_app_store_purchase()"]:
			t.check(FlockErrorHints.for_code(code).contains(call), "%s names %s" % [code, call])


func _outcome_unknown(t) -> void:
	t.section("Store purchases — an outcome nobody knows")
	var cases := {
		"no answer": [Screen.NO_ANSWER],
		"a server failure with no code": [Screen.SERVER_DOWN],
		"an answer that cannot be read": [{"text": "<html>"}],
		"an answer that names no purchase": [{"text": "{}"}],
		"a refusal after a send with no answer": [Screen.NO_ANSWER, _refusal(422, "payment_provider.receipt_invalid")],
		"the store out of reach after a send with no answer": [Screen.NO_ANSWER, _refusal(503, "payment_provider.store_unavailable")],
	}
	for case in cases:
		t.test("%s: the fix keeps the store's purchase unfinished, and the next wallet is the server's" % [case])
		var kit: Dictionary = _screen._kit(t, _screen._wallet_routes().merged({REDEEM: cases[case]}))
		await t.await_request(kit["player"].get_wallet())
		var rows_read: int = kit["http"].count(Screen.ROWS)
		var unknown: FlockResult = await t.await_request(_google(kit))
		t.check(not unknown.ok and unknown.error.outcome_unknown)
		t.check(unknown.error.hint().contains("Leave the store's purchase unfinished and redeem it again while the player who paid is signed in: it cannot be paid for twice."),
			unknown.error.hint())
		await t.await_request(kit["player"].get_wallet())
		t.equal(kit["http"].count(Screen.ROWS), rows_read + 1)


func _player_changes(t) -> void:
	t.section("Store purchases — never redeemed for another player")
	var changes := {
		"cancelled": func(kit: Dictionary, redeeming: FlockRequest) -> void: redeeming.cancel(),
		"another player signed in": func(kit: Dictionary, _r: FlockRequest) -> void: _screen._sign_in_as(kit, "p-2"),
		"nothing (the counter-case)": func(_k: Dictionary, _r: FlockRequest) -> void: pass,
	}
	for change in changes:
		var goes_on: bool = change.begins_with("nothing")
		t.test("%s while it waits to be sent again" % [change])
		var kit := _kit(t, [Screen.NO_ANSWER, Screen.BOUGHT])
		kit["http"].retry_base_delay_seconds = 1.0
		kit["http"].retry_use_jitter = false
		var redeeming := _google(kit)
		for _frame in 5:
			await t.settle()
		t.equal(kit["http"].sent.size(), 1, "the precondition: one send, waiting for the next")
		changes[change].call(kit, redeeming)
		var answer: FlockResult = await t.await_request(redeeming)
		await t.wait(1.2)
		t.equal(kit["http"].sent.size(), 2 if goes_on else 1)
		t.equal(answer.ok, goes_on)

	t.test("one waiting for a free connection when the player changes is redeemed for no one but its buyer")
	var waiting := _kit(t, [Screen.BOUGHT])
	waiting["http"].max_concurrent_requests = 1
	waiting["http"].routes[Shop.SHOPS] = [{"held": true, "text": Shop._SHOPS_PAGE}]
	var occupying: FlockRequest = waiting["http"].send("get_shops")
	var queued := _google(waiting)
	t.equal(waiting["http"].queued_count(), 1, "the precondition: it waits for the only connection")
	_screen._sign_in_as(waiting, "p-2")
	waiting["http"].release()
	await t.await_request(occupying)
	t.check((await t.await_request(queued)).ok)
	t.equal(waiting["http"].count(REDEEM), 1)
	for index in waiting["http"].calls.size():
		if waiting["http"].calls[index] == REDEEM:
			t.equal(waiting["http"].bearers[index], "token-p-1")

	t.test("one made after Flock was freed still answers")
	var freed := _kit(t, [Screen.BOUGHT])
	freed["http"].free()
	t.equal((await t.await_request(_google(freed))).error_code(), FlockError.CANCELLED)

	t.test("and so does a purchase whose item is already read")
	var left: Dictionary = Shop.new()._analytics_kit(t, {Shop.ITEM_ONE: [{"text": Shop._ITEM_PLAIN}]}, false)
	t.check((await t.await_request(left["shop"].get_item("si-1"))).ok)
	left["http"].free()
	t.equal((await t.await_request(left["shop"].purchase("si-1"))).error_code(), FlockError.CANCELLED)


func _no_analytics(t) -> void:
	t.section("Store purchases — the server records the sale, not the SDK")
	var kit: Dictionary = Shop.new()._analytics_kit(t, {REDEEM: [Screen.BOUGHT], Shop.TRANSACTIONS: [{"text": "{}"}]})
	t.check(kit["analytics"].is_collecting(), "the precondition: a purchase would be recorded")
	t.check((await t.await_request(kit["shop"].redeem_app_store_purchase("si-1", "1"))).ok)
	await t.settle()
	t.equal(kit["http"].count(Shop.TRANSACTIONS), 0)


func _account_token(t) -> void:
	t.section("Store purchases — the account token a purchase is started with")
	const TOKEN := "/v1/shop/account-token"
	var answer := {"text": '{"player_id":"p-1","account_token":"6f1c"}'}

	t.test("it is the player's, asked for once per sign-in, two callers at once included")
	var kit: Dictionary = _screen._kit(t, {TOKEN: [answer]})
	var together: Array = [kit["shop"].get_store_account_token(), kit["shop"].get_store_account_token()]
	for asked in together:
		t.equal((await t.await_request(asked)).value, "6f1c")
	t.equal((await t.await_request(kit["shop"].get_store_account_token())).value, "6f1c")
	t.equal(kit["http"].count(TOKEN), 1)

	t.test("the next player is asked for anew")
	kit["session"].adopt({"player_id": "p-2", "access_token": "token-p-2", "refresh_token": "r"}, "email")
	await t.await_request(kit["shop"].get_store_account_token())
	t.equal(kit["http"].count(TOKEN), 2)

	t.test("an answer for a player who has since changed is never handed over")
	var changed: Dictionary = _screen._kit(t, {TOKEN: [answer]})
	var late: FlockRequest = changed["shop"].get_store_account_token()
	changed["session"].adopt({"player_id": "p-2", "access_token": "token-p-2", "refresh_token": "r"}, "email")
	t.equal((await t.await_request(late)).error_code(), FlockError.CANCELLED)

	t.test("one of two callers cancelling leaves the other its answer")
	var two: Dictionary = _screen._kit(t, {TOKEN: [answer]})
	var stopped: FlockRequest = two["shop"].get_store_account_token()
	var waiting: FlockRequest = two["shop"].get_store_account_token()
	stopped.cancel()
	t.equal((await t.await_request(waiting)).value, "6f1c")

	t.test("a player who left and came back while it was read gets an answer of their own")
	var back: Dictionary = _screen._kit(t, {TOKEN: [answer]})
	var first: FlockRequest = back["shop"].get_store_account_token()
	for player in ["p-2", "p-1"]:
		back["session"].adopt({"player_id": player, "access_token": "token-" + player, "refresh_token": "r"}, "email")
	var second: FlockRequest = back["shop"].get_store_account_token()
	t.equal((await t.await_request(first)).error_code(), FlockError.CANCELLED)
	t.equal((await t.await_request(second)).value, "6f1c")

	t.test("an answer with no token fails, and is not kept")
	for bad in ['{"player_id":"p-1"}', '{"account_token":""}', '{"account_token":null}']:
		var without: Dictionary = _screen._kit(t, {TOKEN: [{"text": bad}, answer]})
		t.equal((await t.await_request(without["shop"].get_store_account_token())).error_code(), FlockError.INVALID_RESPONSE)
		t.equal((await t.await_request(without["shop"].get_store_account_token())).value, "6f1c")

	t.test("with nobody signed in it is refused, and nothing is sent")
	var nobody := _kit(t, [], false)
	t.equal((await t.await_request(nobody["shop"].get_store_account_token())).error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(nobody["http"].calls.size(), 0)


# ── Helpers ──────────────────────────────────────────────────────────────────

func _kit(t, answers: Array, signed_in: bool = true) -> Dictionary:
	return _screen._kit(t, {REDEEM: answers}, signed_in)


func _google(kit: Dictionary) -> FlockRequest:
	return kit["shop"].redeem_google_play_purchase("si-1", "com.game.gems", "token.AO-J1Oz")


func _apple(kit: Dictionary) -> FlockRequest:
	return kit["shop"].redeem_app_store_purchase("si-1", "2000000999999999")


func _refusal(status: int, code: String) -> Dictionary:
	return {"status": status, "text": _screen._refusal(code)}
