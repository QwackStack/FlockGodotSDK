class_name FlockShopData
extends RefCounted

## The storefront settings attached to a shop.
##
## [b]Not the typed-field shape.[/b] Game configs, patches, player templates and
## player rows all carry their values as a flattened list of declared fields;
## a shop does not. This is a small fixed object with three known members, so it
## is read directly rather than through [FlockStructuredData].
##
## Every member is optional on the wire and absent by default — a shop that
## does not sell through a web page carries no URLs at all.

## Free-form counters the dashboard keeps against this shop.
##
## Kept as sent, with no declared shape: the API types it as an open object, so
## there is nothing to model and nothing to normalize toward.
var stats: Dictionary = {}

## Where a browser-based storefront for this shop lives, when there is one.
var web_shop_url: String = ""

## The installable-web-app storefront, when there is one.
var pwa_shop_url: String = ""


## True when the shop names a web storefront.
##
## Ask this rather than testing the string yourself: an absent URL is a
## documented, ordinary state — most shops sell in-game only — and a bare
## emptiness check at a call site reads as defending against a malformed
## response instead of handling the normal case.
func has_web_shop() -> bool:
	return not web_shop_url.is_empty()


## True when the shop names an installable-web-app storefront.
func has_pwa_shop() -> bool:
	return not pwa_shop_url.is_empty()


static func from_dict(dict: Dictionary) -> FlockShopData:
	var data := FlockShopData.new()

	# All three are declared nullable and arrive as an explicit null rather than
	# being omitted, so `get(key, default)` returns the stored null and never the
	# default. `str()` on a null Variant yields the non-empty "<null>".
	var stats_value: Variant = dict.get("stats")
	if typeof(stats_value) == TYPE_DICTIONARY:
		data.stats = stats_value

	var web: Variant = dict.get("web_shop_url")
	data.web_shop_url = str(web) if web != null else ""

	var pwa: Variant = dict.get("pwa_shop_url")
	data.pwa_shop_url = str(pwa) if pwa != null else ""

	return data


func _to_string() -> String:
	return "FlockShopData(web=%s, pwa=%s, %d stat(s))" % [has_web_shop(), has_pwa_shop(), stats.size()]
