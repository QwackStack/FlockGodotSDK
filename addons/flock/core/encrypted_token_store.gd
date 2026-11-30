class_name FlockEncryptedTokenStore
extends FlockTokenStore

## Keeps the signed-in session in an encrypted file under `user://`, so a player
## who signed in last launch is still signed in this one.
##
## This is the store the SDK uses by default. [FlockTokenStore] — the in-memory
## base — is what you get with [member FlockConfig.persist_session] turned off.
##
## [b]What this actually protects against, stated plainly.[/b] The file is real
## ciphertext: opening it in an editor shows nothing useful, and copying it to
## another machine makes it undecryptable because the key is derived partly from
## the device. That is the whole guarantee. It does [b]not[/b] protect a session
## from someone able to run code on the device, who can derive the same key the
## same way the SDK does. Treat it as protection against casual inspection and
## file theft, not as a secure enclave.
##
## [b]It is not platform-secure storage, and Godot cannot offer that today.[/b]
## Keychain, Keystore and DPAPI all need native bindings the engine does not ship
## and this SDK deliberately does not add (see the push-delivery decision for the
## same reasoning about vendor plugins). An access token is short-lived and a
## refresh token can be revoked server-side, which is what keeps the trade
## acceptable — document the real guarantee rather than implying a stronger one.
##
## [b]A wrong key prints an engine error, and that is expected.[/b] Godot reports
## an MD5 mismatch when a file cannot be decrypted; it cannot be suppressed. It
## fires only for a genuinely corrupt or foreign file, both of which this store
## treats as "no session" — see [method read_tokens].

## Mixed into the key so that a file lifted from another application using the
## same derivation cannot be read here. Not a secret; it is a domain separator.
const _KEY_SALT := "flock.godot.session.v1"

## Envelope version, so a future format change is a clean re-login rather than a
## misparse. Bumped only when the stored shape changes.
const _FORMAT_VERSION := 1

var _path: String
var _key: String
var _device_bound: bool


## [param path] is the file to write. [param key_seed] should be the game's API
## key — it makes two Flock games on one device unable to read each other's
## session, and costs nothing since the SDK already has it.
func _init(path: String, key_seed: String) -> void:
	_path = path

	var device_id := FlockAuthProvider.this_device_id()
	_device_bound = not device_id.is_empty()
	# Hashed rather than concatenated raw so the key is fixed-length and the
	# inputs are not recoverable from it.
	_key = (device_id + "|" + key_seed + "|" + _KEY_SALT).sha256_text()


func is_persistent() -> bool:
	return true


## Where the session file lives. Diagnostics only.
func path() -> String:
	return _path


## Whether the key includes this device's identifier.
##
## False on platforms where Godot reports no device id (web and iOS), where the
## file is therefore only game-bound: still ciphertext, but a copy would decrypt
## on another machine running the same game. Worth surfacing rather than hiding,
## because it is the difference between two different guarantees.
func is_device_bound() -> bool:
	return _device_bound


# ── FlockTokenStore ──────────────────────────────────────────────────────────

## The stored session, or an empty Dictionary when there is none to be had.
##
## [b]Every failure is the same answer.[/b] Absent file, wrong key, corruption,
## truncation, a format from another version — all of them mean "no session", and
## the file is removed so the next launch does not retry a file that cannot work.
## A player whose stored session is unreadable should see a login screen, never
## an error.
func read_tokens() -> Dictionary:
	if not FileAccess.file_exists(_path):
		return {}

	var file := FileAccess.open_encrypted_with_pass(_path, FileAccess.READ, _key)
	if file == null:
		# Wrong key or corrupt. Godot has already printed its MD5 complaint.
		_discard("could not decrypt (error %d)" % [FileAccess.get_open_error()])
		return {}

	var text := file.get_as_text()
	file.close()

	var parser := JSON.new()
	if parser.parse(text) != OK:
		_discard("decrypted but not valid JSON")
		return {}
	if typeof(parser.data) != TYPE_DICTIONARY:
		_discard("decrypted to something that is not an object")
		return {}

	var envelope: Dictionary = parser.data
	if envelope.get("v") != _FORMAT_VERSION:
		_discard("written by format v%s" % [envelope.get("v")])
		return {}

	var tokens: Variant = envelope.get("tokens")
	if typeof(tokens) != TYPE_DICTIONARY:
		_discard("carried no tokens")
		return {}
	# An entry with no access token is not a session, whatever else it holds.
	if str((tokens as Dictionary).get(KEY_ACCESS_TOKEN, "")).is_empty():
		_discard("carried no access token")
		return {}

	return tokens


## Persists [param tokens]. Returns false when they did not reach disk, so a
## caller can tell "signed in" from "signed in until the process exits".
func write_tokens(tokens: Dictionary) -> bool:
	var directory := _path.get_base_dir()
	if not directory.is_empty() and DirAccess.make_dir_recursive_absolute(directory) != OK:
		push_warning("Flock: could not create %s for the session file." % [directory])
		return false

	# Written to a temporary file and renamed over the destination, the same way
	# snapshots are: a crash mid-write would otherwise leave a half-encrypted
	# file, which decrypts to nothing and silently signs the player out.
	# A temporary file of this write's own, so two copies of the game saving at
	# once never rename each other's half-written bytes into place.
	FlockTemporaryFiles.delete_left_over_for(_path)
	var temp_path := FlockTemporaryFiles.path_for(_path)
	var file := FileAccess.open_encrypted_with_pass(temp_path, FileAccess.WRITE, _key)
	if file == null:
		push_warning("Flock: could not open the session file for writing (error %d)."
			% [FileAccess.get_open_error()])
		return false

	file.store_string(JSON.stringify({"v": _FORMAT_VERSION, "tokens": tokens}))
	file.close()

	if DirAccess.rename_absolute(temp_path, _path) != OK:
		push_warning("Flock: could not move the session file into place.")
		if FileAccess.file_exists(temp_path):
			DirAccess.remove_absolute(temp_path)
		return false

	return true


## Removes the stored session. Runs on sign-out, so it must leave nothing behind
## even if the file was already unreadable.
func clear_tokens() -> void:
	# Every temporary file first, however young: a sign-out outranks another
	# copy's save of the session finishing a moment later, and deleting the
	# session first would leave a moment for that save to land behind it.
	FlockTemporaryFiles.delete_all_for(_path)
	if FileAccess.file_exists(_path):
		DirAccess.remove_absolute(_path)


# ── Internals ────────────────────────────────────────────────────────────────

## Drops a file that cannot be used, so the next launch does not pay for it
## again — including the engine error a wrong key prints.
func _discard(reason: String) -> void:
	push_warning("Flock: discarding the stored session — %s." % [reason])
	clear_tokens()
