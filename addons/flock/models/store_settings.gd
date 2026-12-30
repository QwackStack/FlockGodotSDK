class_name FlockStoreSettings
extends RefCounted

## How [method FlockStoreProvider.start] takes real money on a web page. Every setting can be left as it
## is, and none changes anything on Android, where the player pays in Google Play.
## [codeblock]
## var settings := FlockStoreSettings.new()
## settings.return_url = "https://example.com/thanks"
## var started: FlockResult = await Flock.store.start(settings).completed
## [/codeblock]

## The web gateway to pay through ([constant FlockShopItem.PAYMENT_PROVIDER_STRIPE],
## [constant FlockShopItem.PAYMENT_PROVIDER_TAP] or [constant FlockShopItem.PAYMENT_PROVIDER_MOYASAR]).
## Empty uses the game's one active gateway; name one when several are active.
var payment_provider: String = ""

## Where the player's browser goes after paying. Set a page of your own: empty sends the player to
## Flock's dashboard site.
var return_url: String = ""

## Where the player's browser goes after giving up. Empty uses [member return_url], and Tap always does.
var cancel_url: String = ""

## Opens the payment page: called with its address, a [String]. Unset opens it in the
## player's browser. In a Web game the browser blocks a page opened too long after the player's
## click (Chrome after about 5 seconds, others sooner), and the SDK cannot see that it did: show a
## button here instead, and open the page when the player clicks it.
var open_payment_page: Callable = Callable()

## How often the checkout of a waiting purchase call is read in its first hour, in seconds. Zero or
## less reads every 3 seconds. One no call waits for is read once a minute.
var check_every_seconds: float = 3.0
