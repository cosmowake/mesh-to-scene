class_name MeshToSceneGridScenes
extends RefCounted

## Links GridMap cells back to the scenes Mesh to Scene made the MeshLibrary
## items from, so painted cells can become full scenes — with their scripts,
## lights, animations and attachment points — at runtime
## ([MeshToSceneGridSpawner]) or once, in the editor (the dock's GridMap tools).
##
## Works in exported games: it only reads the library's metadata.

const SCENES_META := "mesh_to_scene_scenes"


## True if [param library] was built by Mesh to Scene and knows its scenes.
static func has_scenes(library: MeshLibrary) -> bool:
	return library != null and not (library.get_meta(SCENES_META, {}) as Dictionary).is_empty()


## The scene MeshLibrary item [param id] was made from, or null. Found by uid
## first (so it survives the scene being moved or renamed), then by path.
static func scene_for_item(library: MeshLibrary, id: int) -> PackedScene:
	if library == null:
		return null
	var scenes: Dictionary = library.get_meta(SCENES_META, {})
	var entry: Variant = scenes.get(id)
	if entry == null:
		return null
	var uid_text := ""
	var path := ""
	if entry is Array and (entry as Array).size() == 2:
		uid_text = entry[0]
		path = entry[1]
	elif entry is String:
		path = entry
	if not uid_text.is_empty():
		var uid := ResourceUID.text_to_id(uid_text)
		if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid):
			path = ResourceUID.get_id_path(uid)
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	return load(path) as PackedScene


## Transform of [param cell]'s item relative to [param grid] — position,
## orientation and the grid's cell scale — matching where GridMap draws it.
static func cell_transform(grid: GridMap, cell: Vector3i) -> Transform3D:
	var basis := grid.get_cell_item_basis(cell).scaled(Vector3.ONE * grid.cell_scale)
	return Transform3D(basis, grid.map_to_local(cell))


## Instances the scene of every painted cell of [param grid] under [param parent]
## ([param parent] must share the grid's transform, e.g. be its child at the
## origin). Cells whose item has no scene are left alone. With [param clear_cells]
## the converted cells are erased from the grid so nothing is drawn twice.
## [param owner] (for saving the result in an edited scene) is set on the new
## instances. Returns the new nodes.
static func instance_cells(grid: GridMap, parent: Node, owner: Node = null, clear_cells := false) -> Array[Node3D]:
	var created: Array[Node3D] = []
	var library := grid.mesh_library
	var cache := {}
	for cell in grid.get_used_cells():
		var id := grid.get_cell_item(cell)
		if not cache.has(id):
			cache[id] = scene_for_item(library, id)
		var packed: PackedScene = cache[id]
		if packed == null:
			continue
		var node := packed.instantiate() as Node3D
		if node == null:
			continue
		node.name = "%s_%d_%d_%d" % [library.get_item_name(id).validate_node_name(), cell.x, cell.y, cell.z]
		node.transform = cell_transform(grid, cell)
		parent.add_child(node)
		if owner != null:
			node.owner = owner
		created.append(node)
		if clear_cells:
			grid.set_cell_item(cell, GridMap.INVALID_CELL_ITEM)
	return created
