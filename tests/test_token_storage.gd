extends RefCounted

## A2 — encrypted token storage.
##
## Works against real files under `user://`, because the whole point of this
## ticket is what survives a process boundary. A fake filesystem would prove
## nothing about it.
##
## [b]This suite prints warnings, and they are assertions passing.[/b] Reading a
## corrupt or foreign session file makes Godot complain about an MD5 mismatch and
## makes the store warn that it is discarding the file. Both are the designed
## behaviour for "this session is unusable, sign in again".

const ROOT := "user://flock_test/session"
const KEY_SEED := "flock_test_api_key"


func run(t) -> void:
	_round_trip(t)
	_failure_modes(t)
	_key_binding(t)
	_config_and_client(t)
	await _session_integration(t)


# ── Round trip ───────────────────────────────────────────────────────────────

func _round_trip(t) -> void:
	t.section("FlockEncryptedTokenStore (round trip)")

	var path := _fresh_path()
	var store := FlockEncryptedTokenStore.new(path, KEY_SEED)

	t.test("a store with nothing written reports no session")
	t.check(store.read_tokens().is_empty())

	t.test("it declares itself persistent, unlike the in-memory base")
	t.check(store.is_persistent())
	t.check(not FlockTokenStore.new().is_persistent())

	t.test("tokens written are read back intact")
	t.check(store.write_tokens(_tokens("p-1")))
	var read := store.read_tokens()
	t.equal(read[FlockTokenStore.KEY_PLAYER_ID], "p-1")
	t.equal(read[FlockTokenStore.KEY_ACCESS_TOKEN], "access-p-1")
	t.equal(read[FlockTokenStore.KEY_REFRESH_TOKEN], "refresh-p-1")
	t.equal(read[FlockTokenStore.KEY_AUTH_METHOD], FlockAuthInfo.METHOD_EMAIL)

	t.test("a second store at the same path reads the first one's session")
	# The actual requirement: this is what "still signed in next launch" means.
	var reopened := FlockEncryptedTokenStore.new(path, KEY_SEED)
	t.equal(reopened.read_tokens()[FlockTokenStore.KEY_PLAYER_ID], "p-1")

	t.test("writing again replaces the stored session")
	store.write_tokens(_tokens("p-2"))
	t.equal(FlockEncryptedTokenStore.new(path, KEY_SEED).read_tokens()[FlockTokenStore.KEY_PLAYER_ID], "p-2")

	t.test("no temporary file survives a write")
	var left := 0
	for name in DirAccess.get_files_at(path.get_base_dir()):
		if FlockTemporaryFiles.belongs_to(name, path.get_file()):
			left += 1
	t.equal(left, 0, "each write's own temporary file is renamed into place")

	t.test("clear removes the session from disk, not just from memory")
	store.clear_tokens()
	t.check(not FileAccess.file_exists(path))
	t.check(FlockEncryptedTokenStore.new(path, KEY_SEED).read_tokens().is_empty())

	t.test("clearing when nothing is stored is silent")
	store.clear_tokens()
	t.check(true, "reaching this line is the assertion")

	t.test("the file on disk is ciphertext, not readable JSON")
	# [b]Read with plain FileAccess on purpose.[/b] Checking through the store's
	# own API would be circular — a store that silently began writing plaintext
	# would read back perfectly and pass. The only honest test opens the bytes
	# the way anything else on the machine would.
	store.write_tokens(_tokens("p-secret"))
	var raw := FileAccess.open(path, FileAccess.READ)
	var bytes := raw.get_buffer(raw.get_length())
	raw.close()
	var as_text := bytes.get_string_from_utf8()
	for needle in ["p-secret", "access-p-secret", "refresh-p-secret",
			FlockTokenStore.KEY_ACCESS_TOKEN, FlockTokenStore.KEY_REFRESH_TOKEN,
			FlockTokenStore.KEY_PLAYER_ID, "eyJ"]:
		t.check(not as_text.contains(needle), "found in the clear on disk: " + needle)

	t.test("the file carries Godot's encrypted-file magic")
	# GDEC is what FileAccess.open_encrypted_with_pass writes. If the header
	# changes shape, the format changed and the envelope version should too.
	t.equal(bytes.slice(0, 4).get_string_from_ascii(), "GDEC")

	t.test("the ciphertext is longer than the plaintext it replaced")
	# A trivial guard against a "encryption" that is really a passthrough.
	t.check(bytes.size() > JSON.stringify(_tokens("p-secret")).length(),
		"ciphertext (%d bytes) should exceed the plaintext" % [bytes.size()])


# ── Failure modes ────────────────────────────────────────────────────────────

func _failure_modes(t) -> void:
	t.section("FlockEncryptedTokenStore (unusable files are no session)")

	t.test("a file written with a different key is discarded")
	# The device-bound case in the field: a session copied from another machine,
	# or a game whose API key changed. Prints an engine MD5 error on purpose.
	var path := _fresh_path()
	FlockEncryptedTokenStore.new(path, "one-key").write_tokens(_tokens("p-1"))
	var other := FlockEncryptedTokenStore.new(path, "another-key")
	t.check(other.read_tokens().is_empty(), "a foreign session must not be readable")

	t.test("...and the unusable file is removed rather than retried every launch")
	t.check(not FileAccess.file_exists(path))

	t.test("a corrupt file is discarded")
	var corrupt_path := _fresh_path()
	_write_raw(corrupt_path, "this is not an encrypted file")
	t.check(FlockEncryptedTokenStore.new(corrupt_path, KEY_SEED).read_tokens().is_empty())
	t.check(not FileAccess.file_exists(corrupt_path))

	t.test("a truncated file is discarded")
	var short_path := _fresh_path()
	var store := FlockEncryptedTokenStore.new(short_path, KEY_SEED)
	store.write_tokens(_tokens("p-1"))
	var whole := FileAccess.open(short_path, FileAccess.READ)
	var head := whole.get_buffer(20)
	whole.close()
	var truncated := FileAccess.open(short_path, FileAccess.WRITE)
	truncated.store_buffer(head)
	truncated.close()
	t.check(store.read_tokens().is_empty())

	t.test("an entry carrying no access token is not a session")
	# Half a session is worse than none: it would make is_signed_in() true with
	# nothing usable behind it.
	var partial_path := _fresh_path()
	var partial := FlockEncryptedTokenStore.new(partial_path, KEY_SEED)
	partial.write_tokens({FlockTokenStore.KEY_PLAYER_ID: "p-1"})
	t.check(partial.read_tokens().is_empty())

	t.test("a write into an impossible directory reports false")
	# A caller holding a session that exists nowhere else needs to know.
	var blocked_dir := ROOT.path_join("blocked")
	_write_raw(blocked_dir, "not a directory")
	var blocked := FlockEncryptedTokenStore.new(blocked_dir.path_join("deeper/session.dat"), KEY_SEED)
	t.check(not blocked.write_tokens(_tokens("p-1")))


# ── Key binding ──────────────────────────────────────────────────────────────

func _key_binding(t) -> void:
	t.section("FlockEncryptedTokenStore (key binding)")

	t.test("the key is bound to the device where one is available")
	var store := FlockEncryptedTokenStore.new(_fresh_path(), KEY_SEED)
	t.equal(store.is_device_bound(), not FlockAuthProvider.this_device_id().is_empty())

	t.test("two games on one device cannot read each other's session")
	# The API key is part of the derivation precisely for this.
	var shared_path := _fresh_path()
	FlockEncryptedTokenStore.new(shared_path, "game-a-key").write_tokens(_tokens("p-a"))
	t.check(FlockEncryptedTokenStore.new(shared_path, "game-b-key").read_tokens().is_empty())

	t.test("the same seed on the same device derives the same key every time")
	# Otherwise a session would be unreadable on the very next launch.
	var stable_path := _fresh_path()
	FlockEncryptedTokenStore.new(stable_path, KEY_SEED).write_tokens(_tokens("p-1"))
	for i in 3:
		t.equal(FlockEncryptedTokenStore.new(stable_path, KEY_SEED).read_tokens()
			[FlockTokenStore.KEY_PLAYER_ID], "p-1", "attempt %d" % [i])


# ── Config and client wiring ─────────────────────────────────────────────────

func _config_and_client(t) -> void:
	t.section("FlockClient -> token storage")

	t.test("persistence is on by default")
	# Off by default would make restore_sign_in() pointless out of the box.
	t.check(FlockConfig.new().persist_sign_in)

	t.test("the session file defaults outside the caches")
	# A session is state, not cache: clearing cached responses must not sign a
	# player out.
	var config := FlockConfig.new()
	var session_path := config.resolved_sign_in_file_path()
	t.check(not session_path.is_empty())
	t.check(not session_path.begins_with(config.resolved_offline_cache_directory()))
	t.check(not session_path.begins_with(config.resolved_asset_cache_directory()))

	t.test("an explicit path overrides the default")
	config.sign_in_file_path = "user://custom/where.dat"
	t.equal(config.resolved_sign_in_file_path(), "user://custom/where.dat")

	t.test("initialize() builds a persistent store by default")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	var live: FlockConfig = t.client_config()
	live.api_url = "https://api.example.test"
	live.api_key = "key-123"
	live.game_version_id = "gv-1"
	live.sign_in_file_path = _fresh_path()
	client.initialize(live)
	t.check(client._session.store().is_persistent())

	t.test("persist_sign_in = false falls back to the in-memory store")
	live.persist_sign_in = false
	client.initialize(live)
	t.check(not client._session.store().is_persistent())

	t.test("re-initializing rebuilds the store from the new config")
	# The encrypted store derives its key from the API key, so a store kept from
	# a previous call would read and write the previous environment's session.
	live.persist_sign_in = true
	client.initialize(live)
	t.check(client._session.store().is_persistent())

	t.test("an injected store survives re-initialization")
	# The SDK has no business replacing something the game chose.
	var injected := FlockTokenStore.new()
	client.set_token_store(injected)
	client.initialize(live)
	t.check(client._session.store() == injected)

	t.test("setting no store after initialize goes back to the one initialize builds")
	client.set_token_store(null)
	t.check(client._session.store() != null and client._session.store().is_persistent(),
		"the session was built over no store at all")

	client.free()


# ── Session integration ──────────────────────────────────────────────────────

func _session_integration(t) -> void:
	t.section("FlockSession -> encrypted storage")

	var path := _fresh_path()
	var http := FlockHttpClient.new()
	http.configure("https://api.example.test", "key-123")
	t.root.add_child(http)
	var events := FlockEvents.new()

	t.test("signing in writes an encrypted session to disk")
	var store := FlockEncryptedTokenStore.new(path, KEY_SEED)
	var session := FlockSession.new(http, events, store)
	session.adopt({
		FlockTokenStore.KEY_PLAYER_ID: "p-7",
		FlockTokenStore.KEY_ACCESS_TOKEN: "access-7",
		FlockTokenStore.KEY_REFRESH_TOKEN: "refresh-7",
	}, FlockAuthInfo.METHOD_DEVICE)
	t.check(FileAccess.file_exists(path))

	t.test("a fresh session restores it — the cross-launch path")
	var next_launch := FlockSession.new(http, events, FlockEncryptedTokenStore.new(path, KEY_SEED))
	t.check(next_launch.restore_from_store())
	t.equal(next_launch.player_id(), "p-7")
	t.equal(next_launch.auth_method(), FlockAuthInfo.METHOD_DEVICE)
	t.check(http.has_bearer(), "the restored token should be armed on the transport")

	t.test("signing out removes the file, so the next launch starts signed out")
	next_launch.clear()
	t.check(not FileAccess.file_exists(path))
	var after_signout := FlockSession.new(http, events, FlockEncryptedTokenStore.new(path, KEY_SEED))
	t.check(not after_signout.restore_from_store())

	http.queue_free()
	await t.settle()


# ── Helpers ──────────────────────────────────────────────────────────────────

var _counter: int = 0

## A path nothing else in this run uses, wiped before use.
func _fresh_path() -> String:
	_counter += 1
	DirAccess.make_dir_recursive_absolute(ROOT)
	var path := ROOT.path_join("s%d.dat" % [_counter])
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	return path


func _tokens(player_id: String) -> Dictionary:
	return {
		FlockTokenStore.KEY_PLAYER_ID: player_id,
		FlockTokenStore.KEY_ACCESS_TOKEN: "access-" + player_id,
		FlockTokenStore.KEY_REFRESH_TOKEN: "refresh-" + player_id,
		FlockTokenStore.KEY_AUTH_METHOD: FlockAuthInfo.METHOD_EMAIL,
	}


func _write_raw(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.flush()
	file.close()
