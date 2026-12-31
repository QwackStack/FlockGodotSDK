## A shop screen: every item of the game's shops, bought with the player's wallet or real money.
##
## Sign in, then buy. A game-currency item is paid from the wallet; a real-money item is paid in
## Google Play on Android and on the payment gateway's web page on desktop and the Web, through the
## same [method FlockShopProvider.purchase]. After every purchase the wallet and what the player owns
## are read again, so the screen shows what Flock's server holds and never counts for itself.
##
## Needs Flock initialized (a `res://flock_config.tres`, or [method FlockClient.initialize]) and a
## shop in the Flock dashboard. Real money needs a payment gateway connected there, or on Android
## Google Play and the GodotGooglePlayBilling plugin: press Check the setup to see what is missing.
##
## The device name is enough of a sign-in to try the shop. A Web game needs another one: a browser gives
## no device name that lasts, and a player who loses theirs loses what they paid for.
extends Control

## The gateway of a web checkout, such as `stripe`. Needed only when several are active in the dashboard.
@export var payment_provider := ""
## Where the player's browser goes after paying. Empty sends it to Flock's dashboard site.
@export var return_url := ""

## Every item shown, in the order of the shops.
var items: Array[FlockShopItem] = []
## The player's balances as last read, or null.
var wallet: FlockWallet
## How many unused entries of each item the player holds, by shop item id.
var owned: Dictionary = {}
## The last call that failed, saying what is wrong and how to fix it; null while none has.
var last_error: FlockError

## Buying, using and restoring run one at a time: a second press while one runs does nothing.
var _busy := false
## The purchase waited for, so Stop waiting can cancel it.
var _buying: FlockRequest
var _payment_page := ""
## Counts the reads of the screen. One older than `_shown` answered too late, and is not shown.
var _reads := 0
var _shown := 0
## Whether `owned` is what the player holds now. While it is not, no one-time item is sold.
var _owned_known := false
## The real-money items that may be paid already, by shop item id: not sold again until they arrive or the player
## presses Restore purchases. True once the player was told it is paid.
var _waiting_for_delivery: Dictionary:
	get: return _waiting_by_player.get_or_add(Flock.auth.player_id(), {})
## Kept while the game runs: a payment goes on when this screen is closed or the sign-in ends.
static var _waiting_by_player: Dictionary = {}

@onready var _device_name: LineEdit = %DeviceName
@onready var _wallet_text: Label = %Wallet
@onready var _rows: VBoxContainer = %Items
@onready var _status: Label = %Status
@onready var _log: RichTextLabel = %Log


func _ready() -> void:
	if OS.has_feature("mobile"):
		var window := get_window()
		tree_exiting.connect(window.set_content_scale_factor.bind(window.content_scale_factor))
		window.content_scale_factor = maxf(1.0, DisplayServer.screen_get_scale())  # a phone's small pixels
	_device_name.text = OS.get_unique_id().left(12) if not OS.has_feature("web") else ""
	if _device_name.text.is_empty():
		_device_name.text = "player-%d" % [randi()]
	if not Flock.is_initialized():
		_show("Flock is not initialized: fill in res://flock_config.tres, then run this scene again.")
		return
	%SignIn.pressed.connect(sign_in)
	%Refresh.pressed.connect(_read_again)
	%Restore.pressed.connect(restore)
	%CheckSetup.pressed.connect(check_setup)
	%StopWaiting.pressed.connect(stop_waiting)
	%OpenPaymentPage.pressed.connect(_open_payment_page)
	Flock.events.purchase_completed.connect(_on_purchase_completed)
	Flock.events.purchase_not_delivered.connect(_on_purchase_not_delivered)
	_show("Sign in to see the shop.")
	_start_store()  # not awaited: the shop opens while Google Play is still answering
	if not Flock.auth.is_signed_in():
		await Flock.auth.restore_sign_in().completed
	if Flock.auth.is_signed_in():
		_show("Signed in as %s." % [Flock.auth.player_id()])
		await refresh()


## Signs in with the device name, registering it the first time, and shows the shop.
func sign_in() -> bool:
	if _busy:
		return false
	if Flock.auth.is_signed_in():  # signing in again would end a purchase under way
		_show("Already signed in as %s." % [Flock.auth.player_id()])
		return await refresh()
	_set_busy(true)
	var device := _device_name.text.strip_edges()
	var result: FlockResult = await Flock.auth.register_with_device(device).completed
	if result.error_code() == FlockError.PLAYER_DEVICE_ALREADY_REGISTERED:
		result = await Flock.auth.sign_in_with_device(device).completed
	var opened := false
	if result.ok:
		_log.clear()  # an earlier player's, as the wallet is
		wallet = null
		_show("Signed in as %s." % [Flock.auth.player_id()])
		_forget_what_is_owned()
		_show_items()
		opened = await refresh()
	else:
		_fail("Could not sign in", result.error)
	_set_busy(false)
	return opened


## Reads the shops, the wallet and what the player owns, and shows them.
func refresh() -> bool:
	_reads += 1
	var this_read := _reads
	var read_items: Array[FlockShopItem] = []
	var page := 1
	while true:
		var shops: FlockResult = await Flock.shop.get_all(page).completed
		if not shops.ok:
			return _fail("Could not read the shops", shops.error)
		for shop: FlockShop in shops.value.items:
			read_items.append_array(shop.shop_items)
		if not shops.value.has_more():
			break
		page += 1
	var wallet_read: FlockResult = await Flock.player.get_wallet().completed
	var owned_read: FlockResult = await Flock.shop.get_owned_item_counts().completed
	if this_read < _shown:
		return true  # a newer read shows what is held now
	_shown = this_read
	items = read_items
	wallet = wallet_read.value if wallet_read.ok else null
	owned = owned_read.value if owned_read.ok else {}
	_owned_known = owned_read.ok
	_show_items()
	if not wallet_read.ok:
		return _fail("Could not read the wallet", wallet_read.error)
	if not owned_read.ok:
		return _fail("Could not read what the player owns", owned_read.error)
	return true


## Buys [param item]: from the wallet, in Google Play or on a payment page, whichever sells it.
func buy(item: FlockShopItem) -> bool:
	if _busy:
		return false
	var waiting := _waiting_for_delivery  # this player's, also when the sign-in ends meanwhile
	if item.is_real_money:
		waiting[item.id] = false
	_set_busy(true)
	_show("Buying %s..." % [item.name])
	_buying = Flock.shop.purchase(item.id)
	%StopWaiting.visible = item.is_real_money
	var result: FlockResult = await _buying.completed
	%StopWaiting.hide()
	%OpenPaymentPage.hide()
	_forget_what_is_owned()
	if result.ok or not (result.error.outcome_unknown or result.error_code() == FlockError.PAYMENT_PENDING):
		waiting.erase(item.id)
	if result.ok:
		_show("Bought %s%s." % [item.name, _granted(result.value.granted)])
	elif result.error_code() == FlockError.PAYMENT_PENDING:
		_show("%s arrives as soon as its payment goes through." % [item.name])
	elif result.error_code() == FlockError.CANCELLED and not result.error.outcome_unknown:
		_show("%s was not bought." % [item.name])
	elif item.is_real_money and result.error.outcome_unknown:
		if not waiting.get(item.id, false):  # or _on_purchase_not_delivered said that it is paid
			last_error = result.error
			var why := result.error.message + " " if result.error_code() != FlockError.CANCELLED else ""
			_show(why + ("It is not certain that %s was bought. If it was paid, it arrives by itself. If not, close the "
				+ "payment page and press Restore purchases to buy it again.") % [item.name])
	else:
		_fail("It is not certain that %s was bought" % [item.name] if result.error.outcome_unknown
			else "%s was not bought" % [item.name], result.error)
	# After an answer that never came too: what the player holds now says whether it went through.
	await refresh()
	_set_busy(false)
	return result.ok


## Uses up one [param item] the player holds; a consumable grants its rewards now.
func use(item: FlockShopItem) -> bool:
	if _busy:
		return false
	_set_busy(true)
	var result: FlockResult = await Flock.shop.consume_one(item.id).completed
	if result.ok:
		_show("Used %s%s." % [item.name, _granted(result.value.granted)])
	else:
		_fail("It is not certain that %s was used" % [item.name] if result.error.outcome_unknown
			else "Could not use %s" % [item.name], result.error)
	_forget_what_is_owned()
	await refresh()
	_set_busy(false)
	return result.ok


## Stops waiting for a payment the player gave up. Paid anyway, the item still arrives.
func stop_waiting() -> void:
	if _buying == null or _buying.is_done():
		return
	_buying.cancel()
	if not Flock.store.is_web_checkout():
		_start_store()  # Google Play sells nothing else until it answers for this one, or the store starts again


## Brings back what the player bought before, such as before installing the game again.
func restore() -> bool:
	if _busy:
		return false
	_set_busy(true)
	var result: FlockResult = await Flock.store.restore().completed
	if result.ok:
		var names: Array = result.value.restored.map(func(item: FlockShopItem) -> String: return item.name)
		if not names.is_empty():
			_show("Restored: %s." % [", ".join(names)])
		elif result.value.not_delivered.is_empty():
			_show("No earlier one-time purchase was found. A payment still on its way arrives by itself.")
		_waiting_for_delivery.clear()  # the player asked, told to close an unpaid payment page first
		for purchase: FlockUndeliveredPurchase in result.value.not_delivered:
			_on_purchase_not_delivered(purchase)
		_forget_what_is_owned()
		await refresh()
	else:
		_fail("Could not restore purchases", result.error)
	_set_busy(false)
	return result.ok


## For the developer: says what still has to be set up before real money can be taken. Buys nothing.
func check_setup() -> bool:
	var result: FlockResult = await Flock.store.check_setup().completed
	if not result.ok:
		return _fail("Could not check the setup", result.error)
	var check: FlockStoreSetupCheck = result.value
	if check.is_ready():
		_show("The store is set up: every real-money item can be bought.")
		return true
	if not check.not_checked.is_empty():
		_show("Not checked: " + check.not_checked)
	for item in check.missing_product_id:
		_show("%s has no product id for this store: enter it on the item in the Flock dashboard." % [item.name])
	for item in check.not_found_in_store:
		_show("The store does not sell %s: create and activate its product there, or correct the product id." % [item.name])
	if check.server_problem != null:
		_fail("Flock's server cannot ask the store about purchases", check.server_problem)
	return false


## Reads everything from Flock's server again, a balance or a price changed elsewhere included.
func _read_again() -> void:
	Flock.player.clear_player_data_cache()
	Flock.shop.clear_cache()
	await refresh()


## What was read before now no longer says what the player owns.
func _forget_what_is_owned() -> void:
	_owned_known = false
	owned = {}
	_shown = _reads + 1


## A game that starts the store elsewhere leaves this out.
func _start_store() -> void:
	Flock.store.stop()  # started by this screen when it was open before
	var settings := FlockStoreSettings.new()
	settings.payment_provider = payment_provider
	settings.return_url = return_url
	if OS.has_feature("web"):
		# A browser blocks a page opened too long after the player's click, so a button of its own opens it.
		settings.open_payment_page = _offer_payment_page
	var started: FlockResult = await Flock.store.start(settings).completed
	if not started.ok:
		_fail("The store did not start", started.error)
	if not items.is_empty():
		_show_items()  # Google Play's prices are known now


func _offer_payment_page(address: String) -> void:
	_payment_page = address
	%OpenPaymentPage.show()


func _open_payment_page() -> void:
	OS.shell_open(_payment_page)


## Paid and delivered, a purchase an earlier launch left included. [param item] is null when it can no longer be read.
func _on_purchase_completed(item: FlockShopItem, _purchase: FlockPurchaseResult) -> void:
	_show("Delivered: %s." % [item.name if item != null else "an item no longer in the shop"])
	if item != null:
		_waiting_for_delivery.erase(item.id)
	_forget_what_is_owned()
	_show_items()
	refresh()


func _on_purchase_not_delivered(purchase: FlockUndeliveredPurchase) -> void:
	if purchase.item != null:
		_waiting_for_delivery[purchase.item.id] = true
	_fail("%s is paid but not delivered" % [purchase.item.name if purchase.item != null else purchase.product_id], purchase.error)
	_show_items()


func _show_items() -> void:
	_wallet_text.text = "Wallet: " + _describe_wallet()
	for row in _rows.get_children():
		_rows.remove_child(row)
		row.queue_free()
	for item in items:
		var held: int = owned.get(item.id, 0)
		var row := HBoxContainer.new()
		var text := Label.new()
		text.text = item.name if held == 0 else "%s (you have %d)" % [item.name, held]
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.add_child(text)
		if item.type == FlockShopItem.ITEM_TYPE_CONSUMABLE and held > 0:
			row.add_child(_button("Use", use.bind(item), _busy))
		var why_not := why_not_for_sale(item)
		row.add_child(_button(Flock.store.get_price_text(item) if why_not.is_empty() else why_not,
			buy.bind(item), _busy or not why_not.is_empty()))
		_rows.add_child(row)


## Why [param item] cannot be bought now, or an empty String when it can.
func why_not_for_sale(item: FlockShopItem) -> String:
	if item.type == FlockShopItem.ITEM_TYPE_STANDARD and owned.get(item.id, 0) > 0:
		return "Owned"  # a wallet would buy a one-time item twice
	if item.type == FlockShopItem.ITEM_TYPE_STANDARD and not _owned_known:
		return "Press Refresh"
	if _waiting_for_delivery.has(item.id):
		return "Waiting for delivery"
	if item.is_real_money:
		# No price: Google Play does not sell it, or has not answered yet. Refresh shows it once it has.
		return "" if Flock.store.is_started() and not Flock.store.get_price_text(item).is_empty() else "Not available"
	# With no wallet read, the server decides and says why.
	return "" if wallet == null or wallet.can_afford(item) else "Not enough %s" % [item.currency]


func _button(text: String, pressed: Callable, disabled: bool) -> Button:
	var button := Button.new()
	button.text = text
	button.disabled = disabled
	button.pressed.connect(pressed)
	return button


func _describe_wallet() -> String:
	if wallet == null:
		return "not read"
	var balances: Array = wallet.game_currencies.keys().map(func(code: String) -> String:
		return "%d %s" % [wallet.balance_of(code), code])
	return ", ".join(balances) if not balances.is_empty() else "empty"


func _granted(rewards: Array) -> String:
	if rewards.is_empty():
		return ""
	return ", got " + ", ".join(rewards.map(func(reward: FlockShopItemReward) -> String:
		return "%s %s" % [reward.amount, reward.code]))


func _set_busy(busy: bool) -> void:
	_busy = busy
	%SignIn.disabled = busy
	%Restore.disabled = busy
	_show_items()


func _fail(what: String, error: FlockError) -> bool:
	last_error = error
	_show("%s: %s" % [what, error.describe()])
	return false


func _show(text: String) -> void:
	_status.text = text
	_log.add_text(text + "\n")
