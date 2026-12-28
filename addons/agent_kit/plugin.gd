@tool
extends EditorPlugin
## Registers the AgentCLI autoload when the plugin is enabled. The autoload does nothing unless the project is
## started with arguments after `--` (see agent_cli.gd).

const AUTOLOAD := "AgentCLI"


func _enable_plugin() -> void:
	add_autoload_singleton(AUTOLOAD, "res://addons/agent_kit/agent_cli.gd")


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD)
