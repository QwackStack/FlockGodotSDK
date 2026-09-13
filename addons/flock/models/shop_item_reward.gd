class_name FlockShopItemReward
extends RefCounted

## One thing a shop item grants — currency today, more later.
##
## [codeblock]
## for reward in result.value.granted:
##     if reward.type == FlockShopItemReward.REWARD_TYPE_CURRENCY:
##         print("+%d %s" % [reward.amount, reward.code])
## [/codeblock]
##
## [b][member type] is an open set, not an enum.[/b] The API declares this
## field's own vocabulary as [code]currency[/code] alone, but the server already
## carries a wider one elsewhere — [code]currency[/code], [code]item[/code] and
## [code]achievement[/code] — so the field is expected to widen. A closed enum
## would throw or silently collapse onto a known value the first time a reward
## of a new kind arrives; an unfamiliar string simply passes through here.

## The only reward kind this field currently carries.
##
## Compare against it rather than writing [code]"currency"[/code] at a call
## site: a typo in a literal reads as "not a currency reward" and silently skips
## the grant, which is the failure this constant exists to prevent.
const REWARD_TYPE_CURRENCY := "currency"

## What kind of reward this is. See [constant REWARD_TYPE_CURRENCY].
var type: String = REWARD_TYPE_CURRENCY

## Which currency, as the game version's currency configuration names it.
##
## [b]Kept verbatim, and not necessarily what you would expect.[/b] A code is
## whatever the dashboard author called the currency, so it can read as a name
## or as a bare number depending on how the game was set up.
var code: String = ""

## How much of it. Never negative on the wire; a grant, not a charge.
var amount: int = 0


static func from_dict(dict: Dictionary) -> FlockShopItemReward:
	var reward := FlockShopItemReward.new()

	# Declared optional with a default, so an absent member is the default kind
	# rather than an empty string. `str()` on a null Variant yields "<null>".
	var kind: Variant = dict.get("type")
	reward.type = str(kind) if kind != null and str(kind) != "" else REWARD_TYPE_CURRENCY

	reward.code = str(dict.get("code", ""))
	reward.amount = int(dict.get("amount", 0))
	return reward


## Builds a reward list from a wire array, skipping anything that is not an
## object. An absent or null array is an empty list, never null — a caller
## iterating [code]granted[/code] should not have to check first.
static func list_from_wire(raw: Variant) -> Array[FlockShopItemReward]:
	var rewards: Array[FlockShopItemReward] = []
	if typeof(raw) != TYPE_ARRAY:
		return rewards
	for entry in raw:
		if typeof(entry) == TYPE_DICTIONARY:
			rewards.append(FlockShopItemReward.from_dict(entry))
	return rewards


func _to_string() -> String:
	return "FlockShopItemReward(%d x %s, type=%s)" % [amount, code, type]
