@tool
extends EditorContextMenuPlugin

## FileSystem context-menu entry "Use as Mesh to Scene source" (Godot 4.4+).
## Loaded by plugin.gd only when EditorContextMenuPlugin exists.

const SLOT := EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM

## The Mesh to Scene dock to send the folder to.
var dock: Control


func _popup_menu(paths: PackedStringArray) -> void:
	if paths.size() != 1 or not DirAccess.dir_exists_absolute(paths[0]):
		return
	var icon := EditorInterface.get_editor_theme().get_icon("MeshInstance3D", "EditorIcons")
	add_context_menu_item("Use as Mesh to Scene Source", _use_as_source, icon)


func _use_as_source(paths: Array) -> void:
	if dock == null or paths.is_empty():
		return
	dock.call("set_source_folder", paths[0])
	# Bring the dock's tab to the front.
	var tabs := dock.get_parent() as TabContainer
	if tabs:
		tabs.current_tab = dock.get_index()
