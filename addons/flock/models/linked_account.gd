class_name FlockLinkedAccount
extends RefCounted

## One credential attached to the signed-in player.
##
## A player can reach the same account through several credentials at once — a
## device id from anonymous play, an email and password added later, a Google
## account added after that. Each of those is one of these, and every linking
## call answers with the whole current list rather than with the single entry it
## just changed.
##
## [codeblock]
## var result: FlockResult = await Flock.auth.list_linked_accounts().completed
## for account in result.value:
##     print(account.provider, " ", account.provider_user_id)
## [/codeblock]

## The credential's kind, as the API's own `LoginType` vocabulary spells it:
## `device_id`, `email`, `google`, `apple`, `facebook`, `steam`, `discord`.
##
## [b]A plain String rather than an enum[/b], for the same reason
## [member FlockAuthInfo.method] is one: the server can widen this list, and an
## enum would have to be extended by hand before a game could even read a value
## the server had already started sending.
##
## Note `device_id` is the one value that is not simply the provider's lowercase
## name — [constant FlockAuthInfo.METHOD_DEVICE] carries it.
var provider: String = ""

## Who the player is [i]to that provider[/i] — a Google subject id, a Steam id, a
## device id, an email address. Not the Flock player id, which is the same across
## every entry in the list.
var provider_user_id: String = ""

## The email this credential carries, or an empty String when it carries none.
##
## [b]Empty is a documented answer, not a malformed response.[/b] A device
## credential has no email at all. Use [method has_email] rather than comparing
## to "" at the call site, so the check reads as handling the expected case
## rather than as defending against a broken server.
var email: String = ""

## Whether the provider has confirmed the address in [member email].
##
## Always false when there is no email. For an email credential this is what
## `/v1/player/email/verify` sets, so it is the field to read after a
## verification round trip rather than assuming success implies confirmation.
var email_verified: bool = false


## True when this credential carries an email address.
func has_email() -> bool:
	return not email.is_empty()


## Reads one entry. Missing members become their empty values rather than
## failing: a credential the SDK cannot fully describe is still one the player
## has, and dropping it would under-report what the account is reachable through.
static func from_dict(data: Dictionary) -> FlockLinkedAccount:
	var account := FlockLinkedAccount.new()
	account.provider = str(data.get("provider", ""))
	account.provider_user_id = str(data.get("provider_user_id", ""))
	# The wire type is `string | null`, and JSON null decodes to a null Variant —
	# str() on which would produce the literal "<null>".
	var raw_email: Variant = data.get("email")
	account.email = str(raw_email) if raw_email != null else ""
	account.email_verified = bool(data.get("email_verified", false))
	return account


## Reads the `accounts` array of a `PlayerAccountsResponse`.
##
## Entries that are not objects are skipped rather than turned into blank
## accounts, so a mangled element cannot masquerade as a credential the player
## does not have.
static func list_from(accounts: Array) -> Array[FlockLinkedAccount]:
	var list: Array[FlockLinkedAccount] = []
	for entry in accounts:
		if typeof(entry) == TYPE_DICTIONARY:
			list.append(FlockLinkedAccount.from_dict(entry))
	return list


func _to_string() -> String:
	var who := provider_user_id if not provider_user_id.is_empty() else "?"
	return "FlockLinkedAccount(%s: %s%s)" % [
		provider, who, " verified" if email_verified else ""]
