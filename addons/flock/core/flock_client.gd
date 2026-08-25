extends Node

## The `Flock` autoload — the SDK's entry point.
##
## Registered by the editor plugin, so enabling Flock in Project Settings >
## Plugins is all a project has to do to reach it:
##
## [codeblock]
## func _ready() -> void:
##     if not Flock.is_initialized():
##         var config := FlockConfig.new()
##         config.api_url = "https://api.example.com"
##         config.api_key = "..."
##         Flock.initialize(config)
## [/codeblock]
##
## [b]Auto-initialization.[/b] On entering the tree, the autoload looks for a
## config resource at [constant CONFIG_PATH]. If one exists and its
## [member FlockConfig.auto_initialize] is true, it is applied automatically —
## the "hands-off startup" path. Set `auto_initialize = false` on the resource,
## or omit the resource entirely, to call [method initialize] yourself instead.
##
## [b]Offline-safe by construction.[/b] Neither loading a config nor calling
## [method initialize] touches the network — both are local validation and
## wiring. A launch with no connectivity still produces a usable client.
##
## [b]`initialize` is synchronous, unlike every provider call.[/b] Provider
## methods (once written) return a [FlockRequest], because they cross the
## network. This method never does, so it returns a plain [FlockResult] with
## nothing to await.

## Path a project's own config resource is expected at. Not part of the addon —
## a project creates this itself, the way any other `.tres` is authored.
const CONFIG_PATH := "res://flock_config.tres"

var _http: FlockHttpClient
var _initialized: bool = false


func _ready() -> void:
	var config := _load_config()
	if config != null and config.auto_initialize:
		initialize(config)


## Applies [param config], creating the internal transport on first call and
## reconfiguring it on any later call. Safe to call repeatedly — a project
## switching environments at runtime re-initializes cleanly.
##
## Clears any bearer the transport was holding: initializing establishes a
## fresh, signed-out state rather than carrying a session across a possible
## environment change.
func initialize(config: FlockConfig) -> FlockResult:
	if config == null:
		return FlockResult.fail(FlockError.INVALID_ARGUMENT, "config was null")

	var problem := config.validation_error()
	if not problem.is_empty():
		return FlockResult.fail(FlockError.NOT_INITIALIZED, problem)

	if _http == null:
		_http = FlockHttpClient.new()
		_http.name = "FlockHttpClient"
		add_child(_http)

	_http.configure(config.api_url, config.api_key, config.game_version_id)
	_http.timeout_seconds = config.request_timeout_seconds
	_http.max_attempts = config.max_attempts
	_http.max_concurrent_requests = config.max_concurrent_requests
	_http.retry_base_delay_seconds = config.retry_base_delay_seconds
	_http.retry_use_jitter = config.retry_use_jitter
	_http.retry_max_delay_seconds = config.retry_max_delay_seconds
	_http.retry_backoff_multiplier = config.retry_backoff_multiplier
	_http.verbose_logging = config.verbose_logging
	_http.clear_bearer()

	_initialized = true
	return FlockResult.success()


## True once [method initialize] has succeeded at least once. Reads served from
## cache (once there is a cache — see F4) work before this; anything touching
## the network does not.
func is_initialized() -> bool:
	return _initialized


func sdk_version() -> String:
	return FlockVersion.SDK_VERSION


func is_beta() -> bool:
	return FlockVersion.IS_BETA_VERSION


## The transport, once initialized, or null before then. Internal — providers
## (once written) reach the network exclusively through this; nothing outside
## the SDK should need it.
func http() -> FlockHttpClient:
	return _http


func _load_config() -> FlockConfig:
	if not ResourceLoader.exists(CONFIG_PATH):
		return null
	return load(CONFIG_PATH) as FlockConfig
