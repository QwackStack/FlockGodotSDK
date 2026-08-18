extends Node

## The `Flock` autoload — the SDK's entry point.
##
## Registered by the editor plugin, so enabling Flock in Project Settings >
## Plugins is all a project has to do to reach it:
##
## [codeblock]
## print(Flock.sdk_version())
## [/codeblock]
##
## [b]This is a shell.[/b] It exists so the plugin installs, the autoload
## resolves, and the integration path is provable before any feature is written.
## Features are added one at a time, each on its own branch with its own tests.


func sdk_version() -> String:
	return FlockVersion.SDK_VERSION


func is_beta() -> bool:
	return FlockVersion.IS_BETA_VERSION
