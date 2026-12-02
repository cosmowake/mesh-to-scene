@tool
extends EditorPlugin

## Registers the "Mesh to Scene" dock in the editor and, on Godot 4.4+, a
## FileSystem context-menu entry that sends a folder to the dock.
##
## The dock is a self-contained scene that handles its own scrolling; this
## plugin only adds it to the editor while enabled and removes it again.

const DockScene := preload("res://addons/mesh_to_scene/mesh_to_scene_dock.tscn")
const MENU_SCRIPT := "res://addons/mesh_to_scene/filesystem_menu.gd"

var _dock: Control
var _menu: RefCounted


func _enter_tree() -> void:
	_dock = DockScene.instantiate()
	# The dock's node name becomes its tab title.
	_dock.name = "Mesh to Scene"
	# Hand the panel the editor's base control so it can parent file dialogs to it.
	_dock.call("set_editor_base_control", EditorInterface.get_base_control())
	# Lets the dock's GridMap tools be undone with Ctrl+Z.
	_dock.set("undo_redo", get_undo_redo())
	# Dock into the lower-left, alongside the FileSystem and History tabs.
	add_control_to_dock(DOCK_SLOT_LEFT_BL, _dock)
	# Presets with "Re-convert on re-import" react to the editor's re-imports.
	EditorInterface.get_resource_filesystem().resources_reimported.connect(_dock.on_resources_reimported)

	# EditorContextMenuPlugin only exists from Godot 4.4; its script is loaded
	# only there so older versions never parse it.
	if ClassDB.class_exists("EditorContextMenuPlugin"):
		var script: GDScript = load(MENU_SCRIPT)
		_menu = script.new()
		_menu.set("dock", _dock)
		call("add_context_menu_plugin", script.get("SLOT"), _menu)


func _exit_tree() -> void:
	if _menu:
		call("remove_context_menu_plugin", _menu)
		_menu = null
	if _dock:
		var fs := EditorInterface.get_resource_filesystem()
		if fs.resources_reimported.is_connected(_dock.on_resources_reimported):
			fs.resources_reimported.disconnect(_dock.on_resources_reimported)
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null
