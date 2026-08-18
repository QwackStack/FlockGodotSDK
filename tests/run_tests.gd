extends SceneTree

## Headless test harness.
##
## Deliberately dependency-free: no test addon to install before CI can run one.
## A framework is worth adding when the suite outgrows this, not before.
##
##     godot --headless --path . --script res://tests/run_tests.gd
##
## Exits non-zero when anything fails, so CI fails the build.
##
## Tests run on the first frame rather than in [method _init], because autoloads
## do not exist yet at construction time and the integration checks below need
## them. Feature suites are added here as features land.

var _passed: int = 0
var _failed: int = 0
var _current: String = ""


func _process(_delta: float) -> bool:
	print("Flock SDK tests — SDK %s on Godot %s\n" % [
		FlockVersion.SDK_VERSION, Engine.get_version_info().get("string", "?")])

	_run_scaffolding_tests()
	_run_integration_tests()

	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)
	return true


func _test(name: String) -> void:
	_current = name


func _check(condition: bool, detail: String = "") -> void:
	if condition:
		_passed += 1
	else:
		_failed += 1
		printerr("  FAIL  %s%s" % [_current, (" — " + detail) if detail else ""])


## The version pair CI depends on.
func _run_scaffolding_tests() -> void:
	print("Scaffolding")

	_test("SDK version is set")
	_check(not FlockVersion.SDK_VERSION.is_empty())

	_test("SDK version matches plugin.cfg")
	var cfg := ConfigFile.new()
	var loaded := cfg.load("res://addons/flock/plugin.cfg")
	_check(loaded == OK, "could not read plugin.cfg")
	var declared := str(cfg.get_value("plugin", "version", ""))
	_check(declared == FlockVersion.SDK_VERSION,
		"plugin.cfg says %s, FlockVersion says %s" % [declared, FlockVersion.SDK_VERSION])

	_test("the autoload script exists where the plugin points")
	_check(ResourceLoader.exists("res://addons/flock/core/flock_client.gd"))


## The install path every feature will assume. If these fail, enabling the
## plugin did not actually wire the SDK into the project.
func _run_integration_tests() -> void:
	print("Integration")

	_test("the Flock autoload resolves")
	var flock: Node = root.get_node_or_null("Flock")
	_check(flock != null, "no /root/Flock — is the plugin enabled and project.godot saved?")
	if flock == null:
		return

	_test("the autoload reports the SDK version")
	_check(flock.sdk_version() == FlockVersion.SDK_VERSION)

	_test("the autoload reports beta status")
	_check(flock.is_beta() == FlockVersion.IS_BETA_VERSION)
