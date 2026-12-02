class_name MeshToSceneGridSpawner
extends Node3D

## Turns the cells of a GridMap into the full scenes Mesh to Scene made its
## MeshLibrary from, when the game starts. Paint the level with the GridMap as
## usual; in the running game every tile becomes its scene, with scripts,
## lights, animations, attachment points and nodes you added to it.
##
## Add it as a child of the GridMap (the dock's "Add scene spawner" button does
## this), or point [member grid_map] at one. It does nothing in the editor.

## The GridMap to convert. Empty: the parent, if it is a GridMap.
@export var grid_map: GridMap

## Erase the converted cells from the GridMap so nothing is drawn twice. Turn
## off to keep the GridMap's own collision and navigation as well.
@export var remove_cells := true

## Emitted after the scenes were created, with the new nodes.
signal spawned(nodes: Array[Node3D])


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	spawn.call_deferred()


## Creates the scenes now. Safe to call again after repainting the GridMap.
func spawn() -> Array[Node3D]:
	var grid := grid_map if grid_map != null else get_parent() as GridMap
	if grid == null:
		push_warning("MeshToSceneGridSpawner: no GridMap to convert (set grid_map or make it a child of a GridMap).")
		return []
	if not MeshToSceneGridScenes.has_scenes(grid.mesh_library):
		push_warning("MeshToSceneGridSpawner: %s's MeshLibrary was not built by Mesh to Scene, so its items have no scenes." % grid.name)
		return []
	# Children share the grid's space: sit at the grid's origin.
	if get_parent() == grid:
		transform = Transform3D.IDENTITY
	else:
		global_transform = grid.global_transform
	var nodes := MeshToSceneGridScenes.instance_cells(grid, self, null, remove_cells)
	spawned.emit(nodes)
	return nodes
