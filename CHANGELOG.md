# Changelog

All notable changes to this plugin will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](http://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **`FlockConfig`** — SDK configuration as an inspector-editable `Resource`, saveable as `.tres` and
  swappable per build. Validates itself (`is_valid()` / `validation_error()`) before anything touches
  the network: a missing URL, a missing key, and a URL with no scheme are each reported specifically.
  `http://` is accepted, not just `https://`, so local dev backends work without special-casing.
  **39 fields across nine `@export_group()` sections**, declaring the full configuration surface the
  SDK will need rather than only what is wired today — connection, HTTP, offline cache, assets,
  analytics, codegen, editor, initialization and diagnostics. Most have no consumer yet, and that is
  deliberate: a project should not have to re-author its `.tres` each time a feature lands.
- **Identity fields are edit-time only, and do not gate initialization.** `game_id` and `game_version`
  exist for editor tooling to resolve `game_version_id`; **no API operation takes a game id**, so
  requiring them would block a project that only wants to make calls. Only the resolved
  `game_version_id` travels, as the optional `X-Game-Version-ID` header.
- **Retry policy is fully configurable**: `retry_use_jitter` (±25% spread, on by default so a fleet
  recovering from an outage does not retry in lockstep and recreate it), `retry_max_delay_seconds`,
  and `retry_backoff_multiplier`. `FlockHttpClient.compute_retry_delay()` is pure and public so the
  policy is asserted directly rather than inferred from timing, and the ceiling is applied **after**
  jitter so a jittered delay can never breach it.
- **`api_url` ships with a working default** rather than being empty; `api_key` cannot have one, so a
  fresh config reports the key as the missing piece.
- **`Flock.initialize(config)`** — wires a `FlockConfig` into an owned `FlockHttpClient` child,
  creating it on first call and reconfiguring it on every later call (an environment switch at runtime
  re-initializes cleanly rather than accumulating orphaned transport nodes). Clears any bearer the
  transport was holding on every call, so re-initializing never carries a session into a different
  environment. **Synchronous** — unlike every provider method to come, it returns a plain `FlockResult`
  with nothing to await, because nothing here touches the network.
- **Auto-initialization.** On entering the tree, the `Flock` autoload looks for a config resource at
  `res://flock_config.tres`; if present and its `auto_initialize` is true, it is applied automatically.
  No resource, or `auto_initialize = false` on one, leaves initialization to game code —
  offline-safe either way, since neither loading a config nor calling `initialize()` performs any
  network I/O. Neither this repo nor `flock-test` commits a resource at that path, so both projects'
  `Flock` autoload starts uninitialized by design; there is no committed example carrying a real key.
- **`FlockEndpoints`** — the whole `/v1` surface (92 operations), carrying each route's method, path,
  response shape, retry-safety and whether it declares a bearer. Hand-maintained; seeded from the
  OpenAPI spec so it starts complete. **The response shape belongs with the endpoint rather than being
  decided at each call site**, because which shape a route uses does not follow its path: 50 operations
  are enveloped and 42 return a root model, and those 42 are the `/v1/player/*` routes *plus seventeen
  others* spread across shop, game commands, analytics and event logging. Choosing wrongly passes every
  fixture and fails only against a real backend.
- **`FlockEnvelope`** — decodes all five shapes the API actually uses: enveloped, enveloped-nullable
  (where a null result means "no party" or "no ban"), root model, root pagination, and empty-body
  success. The shape is supplied by the endpoint table, never inferred. Error bodies are decoded from
  their real shapes too — coded errors under `detail`, validation failures where `detail` is an *array*,
  and plain-string details.
- **`FlockHttpClient`** — the transport. Sends `X-Flock-API-Key` on every request, `X-Game-Version-ID`
  when configured, and a bearer whenever one exists. Request bodies omit null members rather than
  sending them empty. Retries transient failures with exponential backoff and jitter, **never retries a
  route that could apply a money mutation twice**, caps concurrency with a queue, and tracks
  reachability with a latch that only a request which never arrived can set — any completed exchange
  clears it, error statuses included, because a 500 proves the server answered.
- **`Tooling/generate_endpoints.py`** — reference tool for the endpoint table. `--show` prints
  ready-to-paste entries for a route you are adding, `--diff` reports where the table and the spec
  disagree, and `--write` reseeds the file wholesale. Running it with no arguments does nothing
  destructive.
- **Live smoke test** (`tests/live_smoke.gd`), separately invoked. Needs no credentials: it proves the
  transport reaches a real backend and that the shapes the server genuinely sends decode correctly.
- **`FlockResult`** — what every call reports. `ok` / `value` / `error`, with `ok` as the only success
  test: several routes answer with no body and two answer a nullable model, so a null payload is
  meaningful data rather than a failure.
- **`FlockError`** — one failure shape for transport failures, HTTP error statuses and the server's own
  coded errors. SDK-raised codes are namespaced `flock.` so they can never collide with a server code.
  `is_transient()` drives retry, and the exclusions are the point: **402 (quota) and 409 (conflict) will
  refuse identically forever, and 422 means the SDK sent something malformed** — none of them are worth
  retrying.
- **`FlockRequest`** — the handle every call returns, carrying a single `completed(result)` signal.
  **Completion is always deferred, never synchronous**, so a caller that connects after the method
  returns still receives it. Includes `completed_with()` / `succeeded()` / `failed()` for paths that
  resolve without touching the network, and `cancel()`. Completing twice is ignored, so a late retry
  cannot overwrite a result the caller already holds. **The result is also retained on the handle**, so
  code that arrives after completion can read it — a signal fires once and is never replayed, and
  awaiting a handle that has already finished would otherwise wait forever.
- **Cancelling a queued request now drops it.** Previously it completed the handle but left the request
  in the queue, so it was still sent once a slot freed — spending a round trip on a result nothing
  could receive.
- **Test harness rebuilt** around asynchronous completion: the suite now runs from a deferred coroutine
  (`SceneTree._process` must return a bool synchronously and cannot await), with an `await_request`
  helper that **fails on a timeout instead of hanging**, and a suite registry.
- **Repository scaffolding.** The addon layout under `addons/flock/`, a development project at the
  repository root so the plugin can be opened and run in place, and the meta files (`.gitignore`,
  `.gitattributes`, `.editorconfig`, licence, changelog, readme).
- **Plugin integration.** `plugin.cfg` and an `EditorPlugin` that registers the `Flock` autoload, so
  enabling the plugin in Project Settings is the whole install — there is no separate "add the autoload
  yourself" step. Registration is persisted on a deferred frame, because the editor applies autoload
  changes after `add_autoload_singleton` returns and saving immediately would write a file that does not
  contain the autoload yet.
- **Version pair.** `plugin.cfg`'s `version=` is the source of truth and `FlockVersion.SDK_VERSION`
  mirrors it, bumped by hand in the same commit. `release.yml` refuses to publish a tag that does not
  match `plugin.cfg`; **the pair itself is unchecked**, so a drifted `SDK_VERSION` ships silently.
- **Headless test harness** and the CI workflows that run it.

### Notes

- **No feature provider is implemented yet.** The wire layer and initialization are complete and
  tested; `Flock` can be configured and reach the transport, but nothing under `providers/` exists —
  auth is next. Each feature lands on its own branch, with its own tests, one at a time.
- **No engine support range is claimed.** Developed against Godot **4.7.1**. The floor and ceiling stay
  unstated until CI has actually run against every version in a proposed range — a range is a test
  result, not an intention.
