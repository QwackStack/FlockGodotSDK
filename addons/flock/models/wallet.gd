class_name FlockWallet
extends RefCounted
## What a player's wallet holds, by currency code.
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_wallet().completed
## if result.ok:
##     var wallet: FlockWallet = result.value
##     gold_label.text = str(wallet.balance_of("Gold"))
##     buy_button.disabled = not wallet.can_afford(item)
## [/codeblock]
##
## A purchase's and a consume's `balances` is one too. It is a copy of the balances
## as they were read: it does not change when the player buys something later, and
## changing it changes no balance.
##
## Currency codes are case-sensitive.

## Balances of the game's own currencies, which [method FlockShopProvider.purchase] spends.
var game_currencies: Dictionary[String, int] = {}

## Balances of real currencies. Never spent from the wallet.
var real_currencies: Dictionary[String, int] = {}


## The balance of a currency, or 0 when the wallet does not hold it: [method holds]
## tells the two apart. A code in both lists answers the game currency's.
func balance_of(currency_code: String) -> int:
	return game_currencies.get(currency_code, real_currencies.get(currency_code, 0))


## True when the wallet has a balance in this currency, 0 included.
func holds(currency_code: String) -> bool:
	return game_currencies.has(currency_code) or real_currencies.has(currency_code)


## True when [method FlockShopProvider.purchase] can pay for [param item] from this
## wallet. Always false for a real-money item, which no wallet pays for.
func can_afford(item: FlockShopItem) -> bool:
	return item != null and not item.is_real_money and game_currencies.has(item.currency) \
		and game_currencies[item.currency] >= item.price


## The balances in a wallet row. Empty for null, or a row that holds none.
static func _from_row(row: FlockPlayerData) -> FlockWallet:
	var wallet := FlockWallet.new()
	if row != null and row.data != null:
		_read_balances(row.data.get_dictionary("game_currencies"), wallet.game_currencies)
		_read_balances(row.data.get_dictionary("real_currencies"), wallet.real_currencies)
	return wallet


static func _read_balances(sent: Dictionary, into: Dictionary[String, int]) -> void:
	for code in sent:
		if typeof(sent[code]) in [TYPE_INT, TYPE_FLOAT]:
			into[str(code)] = int(sent[code])


func _to_string() -> String:
	return "FlockWallet(game=%s real=%s)" % [game_currencies, real_currencies]
