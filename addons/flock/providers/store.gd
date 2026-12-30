class_name FlockStoreProvider
extends FlockProviderBase

## Taking real money: starts the way to pay, after which [method FlockShopProvider.purchase]
## buys real-money items too — reached as [code]Flock.store[/code].
##
## [codeblock]
## var started: FlockResult = await Flock.store.start().completed
## Flock.events.purchase_completed.connect(func(item: FlockShopItem, purchase: FlockPurchaseResult) -> void:
##     refresh_the_wallet_and_inventory())
##
## var buying: FlockResult = await Flock.shop.purchase(real_money_item_id).completed
## if buying.error_code() == FlockError.PAYMENT_DECLINED:
##     show_message("The payment did not go through.")
## [/codeblock]
##
## [b]On desktop and the web the player pays on a web page[/b] of the game's payment gateway
## (Stripe, Moyasar or Tap, connected in the Flock dashboard). The purchase opens that page and
## waits, reading the checkout until it is paid, declined or expired; Flock's server delivers the
## item. A checkout still open when the game closed is found again at the player's next sign-in.
##
## [b]On Android the player pays in Google Play[/b], through the GodotGooglePlayBilling plugin the
## game installs. Flock delivers the item and only then finishes the purchase in Google Play, so one
## cut off by a crash or a lost connection is sent again by itself, and
## [signal FlockEvents.purchase_completed] reports it.
##
## [b]On iOS [method start] is refused[/b] with [constant FlockError.STORE_NOT_AVAILABLE]: the App Store
## must take the payment there, never a web page. Deliver such purchases with
## [method FlockShopProvider.redeem_app_store_purchase].
##
## [b]A checkout is never opened twice for one call.[/b] A failure with
## [member FlockError.outcome_unknown] set may still be paid: its fix says what to read first.

const _WEB_GATEWAYS := [FlockShopItem.PAYMENT_PROVIDER_STRIPE, FlockShopItem.PAYMENT_PROVIDER_TAP,
	FlockShopItem.PAYMENT_PROVIDER_MOYASAR]
const _PHONE_STORES := [FlockShopItem.PAYMENT_PROVIDER_GOOGLE_PLAY, FlockShopItem.PAYMENT_PROVIDER_APPLE_APP_STORE]

## Currencies Flock's server counts in thousandths or in whole units; every other in hundredths.
const _THREE_DIGIT_CURRENCIES := ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]
const _WHOLE_UNIT_CURRENCIES := ["BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX",
	"VND", "VUV", "XAF", "XOF", "XPF"]

const _DEFAULT_CHECK_EVERY_SECONDS := 3.0

## How long a purchase call's checkout is read as often as the settings say, and how long one that
## failed or expired is still read, as its page may take another card.
const _HOUR_MSEC := 3_600_000

## The server saves a new checkout just after it answers, so one opened here may read as not found this long.
const _NEW_CHECKOUT_SAVED_WITHIN_MSEC := 30_000

## Failures that pass by themselves beside the transient ones: an answer from something else on the
## way, such as a Wi-Fi login page, and an expired token whose renewal got no answer (one the server
## refused signs the player out).
const _READ_AGAIN_AFTER := [FlockError.INVALID_RESPONSE, FlockError.PLAYER_EXPIRED_TOKEN]

const _FIX_MAY_STILL_BE_PAID := "The payment page may still be paid, and Flock delivers the item if it is. " \
	+ "Before offering it again, read the player's purchases with `Flock.shop.get_purchases()`: a pending one " \
	+ "is still open. `Flock.store.restore()` reads the open ones again, and `purchase_completed` reports one paid."
const _FIX_DECLINED := "The payment page may still take another card. Flock delivers the item if it does, and " \
	+ "`purchase_completed` reports it. Ask the player to close that page before buying again."
const _FIX_EXPIRED := "Let the player buy again: that opens a new checkout. If a payment for this one still arrives, " \
	+ "Flock delivers the item and `purchase_completed` reports it."
const _FIX_NOT_KEPT := "The player should not pay on the page that opened: Flock has no purchase to deliver it " \
	+ "to. Buy again to open a new checkout."
const _NOT_CHECKED_ON_THE_WEB := "The payment gateway: the server says whether one is connected only as a checkout " \
	+ "opens. Connect the gateway's test keys in the Flock dashboard, then buy a real-money item with its test card."


## One checkout being read until it ends, and the purchase call waiting for it, if one is.
class OpenCheckout extends RefCounted:
	var purchase_id: String
	var shop_item_id: String
	## Null for a checkout found in the player's list, which names its item by id alone.
	var item: FlockShopItem
	## Null when no call waits for it.
	var waiting: FlockRequest
	var sign_in: int
	## Until when it may read as not found. Zero for one found in the player's list, which the server already holds.
	var saved_by_msec: int = 0
	var opened_at_msec: int = Time.get_ticks_msec()
	## Until when it is still read after it failed or expired. Zero while it did neither.
	var read_until_msec: int = 0


var _shop: FlockShopProvider

## Null until [method start], and again after [method stop].
var _settings: FlockStoreSettings = null

## The checkouts being read, by purchase id: one read each, whoever started it.
var _open: Dictionary[String, OpenCheckout] = {}
## Purchases seen to end, so a list read before one ended does not report it twice.
var _ended: Dictionary[String, bool] = {}
## The purchase call waiting for each item, by sign-in number and item id.
var _buying: Dictionary[String, FlockRequest] = {}

## How often a checkout no call waits for is read, and one waited for longer than an hour.
var _seldom_seconds: float = 60.0

## How long after the open checkouts could not be listed they are looked for again.
var _look_again_seconds: float = 30.0

## The platform the game runs on. A test names another.
var _platform: String = OS.get_name()

## Google Play while started on Android; null on a web checkout.
var _google_play: FlockGooglePlay = null

var _pump: FlockLifecyclePump


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents, shop: FlockShopProvider = null,
		cache: FlockCache = null, pump: FlockLifecyclePump = null) -> void:
	super(http, session, events, cache)
	_shop = shop
	_pump = pump


# ── Starting and stopping ────────────────────────────────────────────────────

## Starts taking real money, once a launch, before or after sign-in: from then on
## [method FlockShopProvider.purchase] buys real-money items. [param settings] left null uses
## the game's one active payment gateway and opens its page in the player's browser. They are for a
## web checkout: on Android the player pays in Google Play whatever they say.
##
## Completes with nothing. Refused while already started, and with
## [constant FlockError.STORE_NOT_AVAILABLE] on iOS. On a web checkout nothing is asked of the server
## about the gateway: a game with none connected learns it at the first purchase.
##
## [b]On Android[/b] it completes once Google Play answered with the prices of the game's items.
## Without the GodotGooglePlayBilling plugin it is refused. When Google Play or Flock cannot
## be reached it fails with the reason and [b]stays started[/b], trying again every 30 seconds, so do
## not call it again.
##
## [code]Flock.initialize()[/code] stops it, so call this again after one.
func start(settings: FlockStoreSettings = null) -> FlockRequest:
	if _session.was_replaced_by_a_new_client():
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("Taking real money"))
	if _settings != null:
		return _refused(FlockError.INVALID_ARGUMENT, "The store is already started.",
			"Call `Flock.store.start()` once a launch, or `Flock.store.stop()` before starting it with other settings.")
	var chosen := settings if settings != null else FlockStoreSettings.new()
	var on_android := _platform == "Android"
	if _platform in ["iOS", "visionOS"] or (not on_android and chosen.payment_provider in _PHONE_STORES):
		return FlockRequest._failed(FlockError.STORE_NOT_AVAILABLE,
			"A phone's payments must go through its own store, and this version of the SDK starts only Google Play, on Android.")
	if on_android and not Engine.has_singleton(FlockGooglePlay.PLUGIN):
		return _refused(FlockError.STORE_NOT_AVAILABLE,
			"Google Play is reached through the GodotGooglePlayBilling plugin, which this build does not have.",
			FlockGooglePlay._FIX_NO_PLUGIN)
	if not on_android and not chosen.payment_provider.is_empty() and not chosen.payment_provider in _WEB_GATEWAYS:
		return _refused(FlockError.INVALID_ARGUMENT,
			"`%s` is not a payment gateway Flock pays through." % [chosen.payment_provider],
			"Leave `FlockStoreSettings.payment_provider` empty for the game's one active gateway, or name "
			+ "`stripe`, `tap` or `moyasar`, in lower case.")

	# Copied, so changing the game's object later changes nothing here.
	_settings = FlockStoreSettings.new()
	for setting in ["payment_provider", "return_url", "cancel_url", "open_payment_page", "check_every_seconds"]:
		_settings.set(setting, chosen.get(setting))
	if not is_finite(_settings.check_every_seconds) or _settings.check_every_seconds <= 0.0:
		_settings.check_every_seconds = _DEFAULT_CHECK_EVERY_SECONDS

	_events.signed_in.connect(_on_signed_in)
	_events.signed_out.connect(_end_earlier_sign_ins)
	_events.sign_in_expired.connect(_end_earlier_sign_ins)
	if not on_android:
		_shop._buy_with_real_money = _buy
		_look_for_open_checkouts()
		return FlockRequest._succeeded()
	_google_play = FlockGooglePlay.new(_http, _session, _events, _cache, _shop,
		Engine.get_singleton(FlockGooglePlay.PLUGIN))
	_shop._buy_with_real_money = _google_play.buy
	if _pump != null:
		_pump.resumed.connect(_on_resumed)
	return _google_play.start()


## Stops taking real money. A purchase still waiting for its payment completes with
## [constant FlockError.CANCELLED]. Paid afterwards on a web page, it is still delivered, but
## [signal FlockEvents.purchase_completed] does not report it; paid in Google Play, it is
## delivered and reported once the store is started again with the same player signed in.
func stop() -> void:
	if _settings == null:
		return
	_settings = null
	_shop._buy_with_real_money = Callable()
	if _google_play != null:
		_google_play.stop()
		_google_play = null
		if _pump != null:
			_pump.resumed.disconnect(_on_resumed)
	_events.signed_in.disconnect(_on_signed_in)
	_events.signed_out.disconnect(_end_earlier_sign_ins)
	_events.sign_in_expired.disconnect(_end_earlier_sign_ins)
	for checkout: OpenCheckout in _open.values():
		_stop_waiting(checkout, "The store was stopped while the payment was waited for.")
	_open.clear()
	_buying.clear()


## True after [method start] succeeded, until [method stop].
func is_started() -> bool:
	return _settings != null


## True while started and paying on a gateway's web page, rather than in a phone's own store.
func is_web_checkout() -> bool:
	return is_started() and _google_play == null


# ── What the shop screen shows ───────────────────────────────────────────────

## The price of [param item] to show the player: [code]SAR 4.59[/code] for real money, which
## [member FlockShopItem.price] counts in the currency's smallest unit, and [code]250 Gold[/code]
## for a game currency. Empty for null.
##
## [b]On Android a real-money price is Google Play's own[/b], in the player's currency, as that is what
## the player pays: empty until the store started, and for an item Google Play does not sell.
func get_price_text(item: FlockShopItem) -> String:
	if item == null:
		return ""
	if not item.is_real_money:
		return "%d %s" % [item.price, item.currency]
	if _platform == "Android":
		return _google_play.price_text(item) if _google_play != null else ""
	var currency := item.currency.to_upper()
	if currency in _WHOLE_UNIT_CURRENCIES:
		return "%s %d" % [currency, item.price]
	var digits := 3 if currency in _THREE_DIGIT_CURRENCIES else 2
	# Whole numbers only: a float would round a large price.
	var units := 1000 if digits == 3 else 100
	return "%s %d.%s" % [currency, item.price / units, str(item.price % units).pad_zeros(digits)]


# ── Finding purchases again ──────────────────────────────────────────────────

## Looks for purchases the player paid for that the game has not heard about, such as from a
## "Restore purchases" button. On a web checkout it reads the player's open checkouts again;
## one that is paid is reported by [signal FlockEvents.purchase_completed]. The same happens by
## itself at every sign-in.
##
## On Android it asks Google Play what the player's Google account bought. A purchase Flock had not
## delivered yet is delivered and reported by the event; a one-time item bought earlier, such as before
## the game was installed again, is in [member FlockStoreRestore.restored].
##
## Completes with a [FlockStoreRestore]: on a web checkout once the open checkouts are found, not
## once they end.
func restore() -> FlockRequest:
	var refused := _refusal("Restoring purchases")
	if refused != null:
		return refused
	if _google_play != null:
		return _google_play.restore()
	var out := FlockRequest.new()
	_list_open_checkouts(out, _session._sign_in_number(), 1)
	return out


## Checks, for a developer, what still has to be set up before the game can sell for real
## money. Buys nothing.
##
## Completes with a [FlockStoreSetupCheck]. On a web checkout nothing can be asked without
## opening one, so its [member FlockStoreSetupCheck.not_checked] says how to try the gateway. On
## Android it looks every real-money item up in Google Play, and has Flock's server ask Google about a
## made-up purchase, which shows whether the keys in the Flock dashboard work.
func check_setup() -> FlockRequest:
	var refused := _refusal("Checking the store's setup")
	if refused != null:
		return refused
	if _google_play != null:
		return _google_play.check_setup()
	var check := FlockStoreSetupCheck.new()
	check.not_checked = _NOT_CHECKED_ON_THE_WEB
	return FlockRequest._succeeded(check)


## Why a call that needs a started store and a signed-in player cannot go ahead, or null.
func _refusal(action: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in(action)
	if _settings == null:
		return _refused(FlockError.STORE_NOT_AVAILABLE, "%s needs the store, which is not started." % [action],
			"Call `Flock.store.start()` first, once a launch.")
	return null


static func _refused(code: String, message: String, fix: String) -> FlockRequest:
	return FlockRequest._completed_with(FlockResult.failure(FlockError.make(code, message).with_fix(fix)))


# ── Buying ───────────────────────────────────────────────────────────────────

## [method FlockShopProvider.purchase] for a real-money item: opens a checkout and its payment
## page, and completes [param out], the handle the game holds, once the checkout ends.
func _buy(item: FlockShopItem, out: FlockRequest) -> void:
	var sign_in := _session._sign_in_number()
	var key := "%d %s" % [sign_in, item.id]
	var earlier: FlockRequest = _buying.get(key)
	if earlier != null and not earlier.is_done():
		out._complete(FlockResult.failure(FlockError.make(FlockError.INVALID_ARGUMENT,
			"This item is already being bought.").with_fix(
			"Wait for the first `Flock.shop.purchase()` of it to finish, or cancel it, before starting another.")))
		return
	_buying[key] = out
	var settings := _settings
	_when_done(_shop.start_checkout(item.id, settings.payment_provider, settings.return_url,
			settings.cancel_url), func(opened: FlockResult) -> void:
		# Its page is never shown, so nobody can pay it: the server closes it unpaid.
		if out.is_done():
			return
		if _settings != settings or _session._sign_in_number() != sign_in:
			out._complete(FlockResult.fail(FlockError.CANCELLED, "The player signed out or changed, or the store "
				+ "was stopped, while the checkout was opened. Its page was not shown, so nothing was bought."))
			return
		if not opened.ok:
			out._complete(opened)
			return
		var checkout: FlockCheckout = opened.value
		var reading := _read_until_it_ends(checkout.purchase_id, item.id, item, out)
		reading.saved_by_msec = Time.get_ticks_msec() + _NEW_CHECKOUT_SAVED_WITHIN_MSEC
		# From here on it can be paid, so a cancel may come too late.
		out._write_was_sent = true
		if settings.open_payment_page.is_valid():
			settings.open_payment_page.call(checkout.payment_url)
		elif OS.shell_open(checkout.payment_url) != OK:
			out._complete(FlockResult.failure(FlockError.make(FlockError.STORE_NOT_AVAILABLE,
				"The payment page could not be opened: this device has no browser to open it in. Nothing was bought.")
				.with_fix("Set `FlockStoreSettings.open_payment_page` to show the page's address another way, "
				+ "such as a QR code or a link to copy."))))


## Reads a checkout until it ends: one read each, whoever found it.
func _read_until_it_ends(purchase_id: String, shop_item_id: String, item: FlockShopItem = null,
		waiting: FlockRequest = null) -> OpenCheckout:
	var checkout: OpenCheckout = _open.get(purchase_id)
	# A list can name a checkout before its own answer arrives: the purchase call then takes it over.
	if checkout == null or waiting != null:
		checkout = OpenCheckout.new()
		checkout.purchase_id = purchase_id
		checkout.shop_item_id = shop_item_id
		checkout.sign_in = _session._sign_in_number()
		checkout.item = item
		checkout.waiting = waiting
		_open[purchase_id] = checkout
		_read_in_a_moment(checkout)
	return checkout


func _read_in_a_moment(checkout: OpenCheckout) -> void:
	var tree := _tree()
	if tree == null:
		_end_unread(checkout, FlockHttpClient._left_the_tree_failure().error)
		return
	var often := checkout.waiting != null and not checkout.waiting.is_done() \
		and Time.get_ticks_msec() < checkout.opened_at_msec + _HOUR_MSEC
	var seconds := _settings.check_every_seconds if often else maxf(_settings.check_every_seconds, _seldom_seconds)
	# Real time: a game paused behind its payment page still learns how it ended.
	tree.create_timer(seconds, true, false, true).timeout.connect(
		_read.bind(checkout), CONNECT_ONE_SHOT)


## Whether [param checkout] is still being read, for the player it was read for.
func _is_still_followed(checkout: OpenCheckout) -> bool:
	if _open.get(checkout.purchase_id) != checkout:
		return false
	_end_earlier_sign_ins()
	return _open.has(checkout.purchase_id)


func _read(checkout: OpenCheckout) -> void:
	if not _is_still_followed(checkout):
		return
	_when_done(_shop.get_purchase(checkout.purchase_id), func(read: FlockResult) -> void:
		if not _is_still_followed(checkout):
			return
		if read.ok:
			var purchase: FlockPlayerPurchase = read.value
			match purchase.status:
				FlockPlayerPurchase.STATUS_PAID, FlockPlayerPurchase.STATUS_REFUNDED:
					_end(checkout, purchase)
				FlockPlayerPurchase.STATUS_FAILED, FlockPlayerPurchase.STATUS_EXPIRED:
					_ended_unpaid(checkout, purchase.status)
				_:  # Pending, or a status added to the server since.
					_read_in_a_moment(checkout)
			return
		var not_saved_yet := read.error_code() == FlockError.SHOP_PURCHASE_NOT_FOUND \
			and Time.get_ticks_msec() < checkout.saved_by_msec
		if not_saved_yet or read.error.is_transient() or read.error_code() in _READ_AGAIN_AFTER:
			_read_in_a_moment(checkout)
		else:
			_end_unread(checkout, read.error))


func _end(checkout: OpenCheckout, purchase: FlockPlayerPurchase) -> void:
	_open.erase(checkout.purchase_id)
	_ended[checkout.purchase_id] = true
	if purchase.is_paid():
		# The server delivered it, so the wallet a game reads next must be the server's.
		_shop._clear_player_rows()
		var bought := FlockPurchaseResult._from_paid(purchase)
		if checkout.item != null:
			_events._raise(_events.purchase_completed, [checkout.item, bought])
		else:
			_when_done(_shop.get_item(checkout.shop_item_id), func(found: FlockResult) -> void:
				if _settings != null and _session._sign_in_number() == checkout.sign_in:
					_events._raise(_events.purchase_completed, [found.value if found.ok else null, bought]))
		if checkout.waiting != null:
			checkout.waiting._complete(FlockResult.success(bought))
		return
	if checkout.waiting != null:
		checkout.waiting._complete(FlockResult.failure(FlockError.make(FlockError.PAYMENT_DECLINED,
			"The payment was refunded, so nothing was bought.").with_fix(
			"Let the player buy again: that opens a new checkout.")))


## Answers the call waiting for a checkout that failed or expired, and goes on reading it for an
## hour: the server still turns it paid when a payment for it goes through after all.
func _ended_unpaid(checkout: OpenCheckout, status: String) -> void:
	if checkout.read_until_msec == 0:
		checkout.read_until_msec = Time.get_ticks_msec() + _HOUR_MSEC
		if checkout.waiting != null and not checkout.waiting.is_done():
			var declined := status == FlockPlayerPurchase.STATUS_FAILED
			var error := FlockError.make(FlockError.PAYMENT_DECLINED, "The payment failed.") if declined \
				else FlockError.make(FlockError.CHECKOUT_EXPIRED, "The checkout ended without being paid.")
			_shop._mark_outcome_unknown(error, _FIX_DECLINED if declined else _FIX_EXPIRED)
			checkout.waiting._complete(FlockResult.failure(error))
	if Time.get_ticks_msec() < checkout.read_until_msec:
		_read_in_a_moment(checkout)
	else:
		# Paid later than this, nobody hears of it: the next wallet read must be the server's.
		_shop._clear_player_rows()
		_open.erase(checkout.purchase_id)
		_ended[checkout.purchase_id] = true


## Reading [param checkout] stopped before it ended, for good: [param failure] says why.
func _end_unread(checkout: OpenCheckout, failure: FlockError) -> void:
	_open.erase(checkout.purchase_id)
	_shop._clear_player_rows()
	if checkout.waiting == null or checkout.waiting.is_done():
		return
	# Past the time a new checkout takes to be saved: the server never kept the one it opened here.
	var not_kept := failure.code == FlockError.SHOP_PURCHASE_NOT_FOUND
	failure.message = ("Flock did not keep the checkout it opened: %s" if not_kept
		else "The checkout could no longer be read, so whether it was paid is unknown: %s") % [failure.message]
	_shop._mark_outcome_unknown(failure, _FIX_NOT_KEPT if not_kept else _FIX_MAY_STILL_BE_PAID)
	checkout.waiting._complete(FlockResult.failure(failure))


func _stop_waiting(checkout: OpenCheckout, why: String) -> void:
	# It may be paid with nobody reading it, so the next wallet read must come from the server.
	_shop._clear_player_rows()
	if checkout.waiting == null:
		return
	var stopped := FlockError.make(FlockError.CANCELLED, why).with_fix(
		"The payment page may still be paid, and Flock delivers the item if it is. A checkout still open is found "
		+ "again at the player's next sign-in; read the wallet and inventory again then for one already paid.")
	stopped.outcome_unknown = true
	checkout.waiting._complete(FlockResult.failure(stopped))


# ── Sign-ins ─────────────────────────────────────────────────────────────────

func _on_signed_in(_info: FlockAuthInfo) -> void:
	if _google_play != null:
		_end_earlier_sign_ins()
		_google_play.catch_up()
	else:
		_look_for_open_checkouts()


## A payment left pending can be paid while the game is in the background.
func _on_resumed(_away_seconds: float) -> void:
	_google_play.catch_up()


## A sign-in that ended takes its waits and reads with it.
func _end_earlier_sign_ins() -> void:
	if _google_play != null:
		_google_play._session = _session  # a game that sets a token store replaces it
		_google_play.end_earlier_sign_ins()
	var sign_in := _session._sign_in_number()
	for checkout: OpenCheckout in _open.values():
		if checkout.sign_in != sign_in:
			_open.erase(checkout.purchase_id)
			_stop_waiting(checkout, "The player signed out or changed while the payment was waited for.")


## Reads the signed-in player's open checkouts until they end: from an earlier launch, another
## device, or a purchase the game stopped waiting for.
func _look_for_open_checkouts() -> void:
	_end_earlier_sign_ins()
	if not _session.is_signed_in():
		return
	var settings := _settings
	var sign_in := _session._sign_in_number()
	_when_done(restore(), func(found: FlockResult) -> void:
		if found.ok or found.error_code() == FlockError.CANCELLED:
			return
		var tree := _tree()
		if tree != null and (found.error.is_transient() or found.error_code() in _READ_AGAIN_AFTER):
			# Such as a launch with no connection: looked for again until the list answers.
			tree.create_timer(_look_again_seconds, true, false, true).timeout.connect(func() -> void:
				if _settings == settings and _session._sign_in_number() == sign_in:
					_look_for_open_checkouts(), CONNECT_ONE_SHOT)
			return
		push_warning(("[Flock] The player's open checkouts could not be listed, so `purchase_completed` reports "
			+ "none of them. Flock still delivers one that is paid. %s") % [found.error.describe()]))


func _list_open_checkouts(out: FlockRequest, sign_in: int, page: int) -> void:
	_when_done(_shop.get_purchases(FlockPlayerPurchase.STATUS_PENDING, page), func(listed: FlockResult) -> void:
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		if _settings == null:
			out._complete(FlockResult.fail(FlockError.CANCELLED, "The store was stopped before this finished."))
			return
		if not listed.ok:
			out._complete(listed)
			return
		_end_earlier_sign_ins()
		var purchases: FlockPlayerPurchasePage = listed.value
		for purchase in purchases.items:
			if purchase.is_pending() and purchase.payment_provider in _WEB_GATEWAYS and not _ended.has(purchase.id):
				_read_until_it_ends(purchase.id, purchase.shop_item_id)
		if purchases.has_more() and not purchases.items.is_empty():
			_list_open_checkouts(out, sign_in, page + 1)
		else:
			out._complete(FlockResult.success(FlockStoreRestore.new())))
