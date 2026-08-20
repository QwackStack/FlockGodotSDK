# Changelog

All notable changes to this plugin will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](http://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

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
  mirrors it; CI fails the build when they drift and refuses to publish a tag that does not match.
- **Headless test harness** and the CI workflows that run it.

### Notes

- **No features are implemented.** The SDK does not talk to the network yet. Each feature lands on its
  own branch, with its own tests, one at a time.
- **No engine support range is claimed.** Developed against Godot **4.7.1**. The floor and ceiling stay
  unstated until CI has actually run against every version in a proposed range — a range is a test
  result, not an intention.
