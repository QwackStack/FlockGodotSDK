@tool
class_name FlockConfig
extends Resource

## SDK configuration.
##
## A [Resource] rather than a bespoke settings object, so it is editable in the
## inspector, saveable as `.tres`, and swappable per build the way any other
## Godot asset is — no custom tooling needed to point a build at staging.
##
## [b]Declared ahead of the features that read it.[/b] Every group was declared
## before its feature was built, with the defaults that feature uses, so no
## project had to re-author its `.tres` mid-way through the SDK's development.
## Every field is read today.
##
## [b]`@tool` is required, not decorative.[/b] The editor loads this resource to
## show it in the Flock tab, and a resource whose script is not tool-mode is
## handed to the editor as a [i]placeholder[/i]: its properties are readable and
## its methods are not callable at all. So [method validation_error] — which the
## setup checklist is built from — fails with "Attempt to call a method on a
## placeholder instance" and takes the whole panel down with it. Anything the
## editor must be able to ask this resource depends on this line.
##
## [b]Do not commit a production API key.[/b] A `.tres` under `res://` ships
## inside the exported package and is readable. Keep the committed resource
## pointed at development, and override the key at build time or from the
## environment for anything that matters.

# ── Connection ───────────────────────────────────────────────────────────────

@export_group("Connection")

## Base URL of the Flock API, including scheme. No trailing slash.
@export var api_url: String = "https://api-flock.qwacks.com"

## Public API key for the game. Identifies the game, not the player.
##
## Sent as `X-Flock-API-Key` on [b]every[/b] request — all 92 operations require
## it, so a missing key fails validation rather than producing a 401 per call.
@export var api_key: String = ""

## The game's name, as it appears in the Flock dashboard.
##
## [b]Edit-time metadata — never sent on the wire.[/b] It is what the setup
## window resolves [member game_id] from, and it is the only thing that can catch
## an API key pointing at the wrong game: every call succeeds against the wrong
## project, and neither the key nor [member game_version_id] says which game it
## belongs to. Leaving it empty does not block initialization.
@export var game_name: String = ""

## The resolved game id.
##
## [b]Edit-time metadata — never sent on the wire.[/b] No API operation takes a
## game id — the API key is what identifies the game — so this is bookkeeping:
## the id the dashboard addresses this game by, resolved from the key in the
## setup window and written here. Leaving it empty does not block initialization.
## The game's name is [member game_name].
@export var game_id: String = ""

## Human-readable game version name, e.g. `"1.4.0"`.
##
## [b]Edit-time metadata — never sent on the wire.[/b] Editor tooling resolves it
## to [member game_version_id], which is what actually travels. Leaving it empty
## does not block initialization.
@export var game_version: String = ""

## The resolved game version id.
##
## [b]Required.[/b] This is the only one of the three identity fields that
## reaches the server, sent as `X-Game-Version-ID` on [b]every[/b] request, and
## [method validation_error] refuses without it. Resolved from
## [member game_version] at edit time and baked here; runtime initialization
## never contacts the server to find it.
##
## [b]The spec calls this header optional, and the server does not agree.[/b]
## Measured against a live backend: all six OAuth routes reject a request
## without it outright, and the by-name lookups for configs, player templates
## and shops answer the same "not found" they give a name that genuinely does
## not exist — so a missing version reads as missing content, on three surfaces,
## with nothing to distinguish the two. Requiring it once here is what keeps
## every route honest, rather than guarding each one and hoping the next feature
## remembers to.
@export var game_version_id: String = ""

# ── HTTP ─────────────────────────────────────────────────────────────────────

@export_group("HTTP")

## Seconds before a single HTTP attempt is abandoned. Applies per attempt, not
## to the whole retry sequence.
@export_range(1.0, 120.0, 0.5) var request_timeout_seconds: float = 30.0

## Total attempts per request, [b]including the first[/b].
##
## Note this counts total attempts rather than retries-after-the-first: `4` here
## means one initial call plus up to three retries. Set to `1` to disable
## retrying entirely.
@export_range(1, 10) var max_attempts: int = 4

## Delay before the first retry. Each subsequent attempt multiplies it by
## [member retry_backoff_multiplier].
@export_range(0.05, 5.0, 0.05) var retry_base_delay_seconds: float = 0.5

## Spread each retry delay by ±25%.
##
## Without it, every client that failed during an outage retries in lockstep and
## recreates the outage the moment the server returns. Leave on unless you have a
## specific reason.
@export var retry_use_jitter: bool = true

## Upper bound on a retry delay, however far backoff has grown. Also bounds the
## jittered value, so a delay can never exceed this.
@export_range(1.0, 300.0, 1.0) var retry_max_delay_seconds: float = 30.0

## Growth factor applied to the delay on each successive retry. `2.0` doubles it
## each time; `1.0` makes every retry wait the same.
@export_range(1.0, 5.0, 0.1) var retry_backoff_multiplier: float = 2.0

## API requests allowed in flight at once. Beyond this, requests queue.
##
## Distinct from [member asset_max_concurrent_downloads], which governs asset
## transfers only — a large download should not be able to starve API calls.
@export_range(1, 32) var max_concurrent_requests: int = 6

# ── Offline cache ────────────────────────────────────────────────────────────

@export_group("Offline Cache")

## Snapshot read-only API responses to disk and serve them when the server is
## unreachable, so a game that has been online once still starts offline.
##
## Off means no snapshot is ever written or read; every call goes to the network.
## [b]It also turns off everything else the SDK keeps on disk:[/b] analytics events
## and the quit and crash marker are not recorded, the consent answer and the
## session number are not saved, and the offline write queue is not kept, so
## queued writes are lost when the game closes.
@export var offline_cache_enabled: bool = true

## Where snapshots are written. Empty means `user://flock/snapshots`.
@export_dir var offline_cache_directory: String = ""

## How long the SDK treats the server as unreachable after one request failed to
## reach it.
##
## [b]This window is what lets the SDK recover.[/b] While it is open, cached
## reads are served without a call — which means no call can prove the server is
## back. The window lapsing is what allows exactly one request through to
## re-probe. Setting it to `0` disables the shortcut entirely: every read then
## attempts the network first and falls back to cache on failure, which is more
## correct and much slower on a device with no connectivity.
@export_range(0.0, 300.0, 1.0) var offline_grace_seconds: float = 30.0

# ── Assets ───────────────────────────────────────────────────────────────────

@export_group("Assets")

## Cache downloaded assets on disk, keyed by asset id and last-updated time.
##
## Keying on `updated_at` as well as the id is what makes a replaced file
## correct rather than merely fresh: new bytes land under a new key, so the old
## ones become unreachable instead of being served in their place.
##
## Turning this off does not stop downloads — it only stops them being kept, so
## every read costs a transfer and nothing is available offline.
@export var asset_cache_enabled: bool = true

## Where cached asset binaries are written. Empty means `user://flock/assets`.
##
## Deliberately separate from the snapshot store: that one holds JSON API
## responses, this one holds arbitrary binaries with a size budget.
@export_dir var asset_cache_directory: String = ""

## Maximum on-disk size of the asset cache, in MB. `0` means unlimited;
## otherwise least-recently-used entries are evicted at the cap.
@export_range(0, 4096) var asset_cache_max_size_mb: int = 100

## How long an asset download may go without receiving anything, in seconds,
## before it fails as a timeout. `0` means no limit.
##
## [b]Not a limit on the whole download.[/b] A large asset on a slow connection
## keeps receiving and is never cut off, however long it takes; a download that has
## stopped receiving is. This is intentionally different from
## [member request_timeout_seconds]: an API call that hangs for 30s is broken, a
## 200 MB download that takes longer is not. Time the game did not run (a long
## load, the app in the background) is not counted.
@export_range(0, 3600) var asset_download_timeout_seconds: int = 30

## Attempts for an asset download, [b]including the first[/b], as
## [member max_attempts] counts them. `1` means try once and report.
##
## Independent of the API retry policy, because the failure modes differ: only
## transient failures retry, while a permanent 4xx such as an expired presigned
## URL fails immediately so the record can be refetched — see
## [constant FlockError.ASSET_URL_EXPIRED], which the asset provider handles by
## re-reading the record for a freshly signed URL and retrying once.
@export_range(1, 11) var asset_download_max_attempts: int = 4

## Asset downloads allowed in flight at once; the rest queue.
@export_range(1, 16) var asset_max_concurrent_downloads: int = 4

# ── Analytics ────────────────────────────────────────────────────────────────

@export_group("Analytics")

## Master switch. When off, no session, event, device or FPS data is collected,
## written to disk, or sent.
@export var analytics_enabled: bool = true

## Start an analytics session automatically once a player signs in (or agrees
## to collection while signed in).
@export var analytics_auto_start_session: bool = true

## End the current session when the application quits; with
## [member analytics_persist_session] on, the next launch sends the end. Off, a
## quit ends nothing and reports nothing: the session stays open on the server.
## A crash is still reported.
@export var analytics_auto_end_on_quit: bool = true

## How long the game may be backgrounded before returning starts a new session
## rather than resuming the old one.
@export_range(0.0, 3600.0, 1.0) var analytics_session_timeout_seconds: float = 30.0

## How often a live session's crash marker is brought up to date, so a crash loses
## at most this much play. `0` keeps it only at start, backgrounding and end.
@export_range(0.0, 3600.0, 1.0) var analytics_heartbeat_interval_seconds: float = 60.0

## Sessions shorter than this are flagged as bounces.
@export_range(0.0, 600.0, 1.0) var analytics_bounce_threshold_seconds: float = 10.0

## Keep the live session on disk: its number between launches, the marker that
## reports a quit or a crash on the next launch, and the ends not sent yet. Off, none
## is kept, so a session ended by a quit or a crash stays open on the server.
@export var analytics_persist_session: bool = true

## Sample and report frame-rate metrics.
@export var analytics_track_fps: bool = true

## How often FPS is sampled while tracking is on.
@export_range(0.1, 60.0, 0.1) var analytics_fps_sample_interval_seconds: float = 1.0

## Record the SDK's own events: `session_end`, `app_open`, `first_launch`,
## `app_update`, `screen_view` and `store_purchase`. Off, it
## records none of them (sessions are still started and ended, and screens still
## counted); the game's own events still carry the `flock_` parameters.
@export var analytics_send_default_events: bool = true

## Record how the game runs: a `performance_window` event for every 10 seconds of
## play (frame times, hitches, memory) and a `level_loaded` event when the current
## scene changes. Off by default: about 360 events per hour of play.
@export var analytics_track_performance: bool = false

## With [member analytics_track_performance] on, a frame that takes this many
## milliseconds or longer is counted as a hitch in `performance_window`. Read when
## each window closes; under 1 it counts as 1.
@export_range(1.0, 1000.0, 0.5, "or_greater") var analytics_hitch_frame_time_ms: float = 60.0

## Report the game's script and engine errors as exception log events, without a
## call to [method FlockAnalyticsProvider.log_exception]. Needs Godot 4.5 or later;
## on 4.4 it reports nothing and says so once.
@export var analytics_capture_exceptions: bool = true

## How long repeats of one error are counted before they are reported as one
## summary; the first is reported at once. `0` reports every occurrence.
@export_range(0.0, 3600.0, 1.0) var analytics_exception_repeat_window_seconds: float = 60.0

## Require the game to grant consent explicitly before anything is collected —
## not even locally.
##
## Off by default, matching the rest of the SDK's behaviour. Turn on for a
## GDPR-style opt-in flow, where nothing may be recorded until the player agrees.
@export var analytics_require_explicit_consent: bool = false

## Keep analytics events and log entries on disk until the server takes them.
## Off, nothing is kept, so they are not recorded at all.
@export var analytics_cache_failed_events: bool = true

## Cap on the events kept on disk waiting to be sent. Oldest are dropped once the
## cap is reached, so a long offline stretch cannot grow them without bound.
@export_range(0, 100000) var analytics_max_cached_events: int = 1000

## How many waiting events are sent per batch.
@export_range(1, 1000) var analytics_cache_flush_batch_size: int = 50

## Interval for the periodic event-buffer flush. `0` disables interval flushing,
## leaving the buffer to drain on sign-in, on reconnect, and when the game is
## backgrounded or loses focus.
@export_range(0.0, 600.0, 0.5) var analytics_event_buffer_flush_interval_seconds: float = 10.0

# ── Multiplayer ──────────────────────────────────────────────────────────────

@export_group("Multiplayer")

## How often, in seconds, the player's party, session or search is read again while the server cannot
## send its changes in the background (busy, rate limited, or out of reach); at
## least 1. At other times changes arrive as they happen and this is not used. `0` never reads
## at intervals: the party, session or search is then read again only after each call this game makes
## and when the background updates come back.
@export_range(0.0, 600.0, 0.5) var multiplayer_read_again_seconds: float = 10.0

# ── Content code ─────────────────────────────────────────────────────────────

@export_group("Content Code")

## Where generated typed accessors are written.
##
## [b]Deliberately outside `addons/flock/`.[/b] The addon folder is replaced
## wholesale when the plugin is updated, which would silently delete generated
## code living inside it.
##
## [b]Project > Tools > Flock > Generate content code[/b] writes here. It replaces
## and removes only the files it wrote itself (each starts with a "Generated by
## Flock content code" line) and their .uid files, so a file of your own in this
## folder is kept, and a run that would overwrite one stops without changing
## anything.
@export_dir var generated_code_path: String = "res://flock/generated"

# ── Editor ───────────────────────────────────────────────────────────────────

@export_group("Editor")

## Warn in the editor when running the project with the SDK misconfigured,
## instead of letting it fail at runtime: a run that cannot start Flock is stopped
## with a dialog that opens the setup window. Editor-only; no effect in an export.
## Stored here so the team shares the setting.
@export var play_mode_guard_enabled: bool = true

## Report an export as failed when [member game_version_id] has not been resolved,
## or differs from the version the content code in [member generated_code_path] was
## generated for, so a build that cannot initialize, or reads another version's
## content, is not shipped unnoticed. Editor-only.
##
## [b]Godot gives an export plugin no way to stop an export[/b], so the export
## still writes its files: the problem is an error in the export's result, and in
## the output of a command-line export.
@export var fail_export_if_version_unresolved: bool = true

# ── Initialization ───────────────────────────────────────────────────────────

@export_group("Initialization")

## Keep the player's sign-in across launches, in an encrypted file under
## `user://`.
##
## On by default: a player who signed in last time expects to still be signed in,
## and `Flock.auth.restore_sign_in()` has nothing to restore without it.
##
## [b]Encryption at rest, not platform-secure storage.[/b] The file is real
## ciphertext and is bound to the device and the game, so a copy is useless
## elsewhere — but anyone able to run code on the device can derive the same key.
## See [FlockEncryptedTokenStore] for the full statement of the guarantee.
##
## Turn off to keep the sign-in in memory only, which means signing in every
## launch. Either way, nothing is written until a player actually signs in.
@export var persist_sign_in: bool = true

## Where the sign-in file is written. Empty means `user://flock/session.dat`.
@export_global_file var sign_in_file_path: String = ""

## Initialize the SDK automatically when the autoload enters the tree, using this
## resource if it is found at `res://flock_config.tres`.
##
## Turn off to call [method FlockClient.initialize] yourself — after a splash
## screen or a consent prompt, for instance.
@export var auto_initialize: bool = true

# ── Diagnostics ──────────────────────────────────────────────────────────────

@export_group("Diagnostics")

## Emit SDK diagnostics to the Godot console.
##
## Request and response bodies are never logged regardless of this setting:
## sign-in carries a password and every other route carries a bearer token.
@export var verbose_logging: bool = false


# ── Validation ───────────────────────────────────────────────────────────────

func is_valid() -> bool:
	return validation_error().is_empty()


## Why the config cannot be used, or an empty string when it is fine.
##
## [b]Only what the wire genuinely requires is checked here.[/b] `api_url` and
## `api_key` are needed for any request at all. The identity metadata
## ([member game_name], [member game_id], [member game_version]) is edit-time
## only and deliberately
## does not block initialization — a project that only wants to make API calls
## should not have to fill in dashboard bookkeeping first.
func validation_error() -> String:
	if api_url.is_empty():
		return "api_url is not set."
	if not api_url.begins_with("http://") and not api_url.begins_with("https://"):
		return "api_url must include a scheme (http:// or https://)."
	if api_key.is_empty():
		return "api_key is not set."
	if game_version_id.is_empty():
		return ("game_version_id is not set. Open Project > Tools > Flock > Open Flock setup and press "
			+ "Resolve version — it is looked up by name and baked in for you. It is sent on "
			+ "every request, and several routes answer a misleading \"not found\" without it "
			+ "rather than saying what is wrong.")
	return ""


# ── The game ─────────────────────────────────────────────────────────────────

## Which game [param url] and [param key] talk to, as the SDK keeps state on this
## device apart: the first 16 lowercase hex characters of the SHA-256 of the
## UTF-8 text `<url>` + "\n" + `<key>`.
##
## [b]Only the API URL and the API key reach the server[/b], so they are what
## decides which game a record lands in. [member game_id] and [member game_name]
## are edit-time bookkeeping and may be empty or free text, so neither can say
## which game this is. The URL is trimmed of surrounding whitespace and of
## trailing "/" characters, then lowercased; the key is trimmed of surrounding
## whitespace. A URL typed with a trailing slash or a capital letter is still the
## same game.
##
## [b]Only the hash is ever written to disk[/b], never the key.
static func game_key_of(url: String, key: String) -> String:
	var normalized_url := url.strip_edges().rstrip("/").to_lower()
	return ("%s\n%s" % [normalized_url, key.strip_edges()]).sha256_text().substr(0, 16)


## [method game_key_of] for this config's [member api_url] and [member api_key].
func game_key() -> String:
	return game_key_of(api_url, api_key)


# ── Resolved paths ───────────────────────────────────────────────────────────
# What an empty directory field means, kept here rather than duplicated by each
# feature that reads it, so two features cannot disagree on the same default.

func resolved_offline_cache_directory() -> String:
	return offline_cache_directory if not offline_cache_directory.is_empty() \
		else "user://flock/snapshots"


func resolved_asset_cache_directory() -> String:
	return asset_cache_directory if not asset_cache_directory.is_empty() \
		else "user://flock/assets"


## Deliberately a file rather than a directory, and deliberately not inside the
## snapshot or asset caches: a sign-in is state, not cache, and must not be
## swept away by anything that clears cached responses.
func resolved_sign_in_file_path() -> String:
	return sign_in_file_path if not sign_in_file_path.is_empty() \
		else "user://flock/session.dat"
