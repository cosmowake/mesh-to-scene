@tool
class_name MeshToSceneConverter
extends RefCounted

## Pure conversion logic, with no dependency on the editor UI.
##
## Given a [MeshToSceneOptions], it scans a folder for imported mesh files,
## turns every MeshInstance3D it finds into its own scene (with optional
## collision), and optionally builds a MeshLibrary from all of them.
##
## The single entry point is [method convert]. Everything else is a helper.

## Metadata key marking the nodes the converter generated, so a re-run can find
## and refresh them without touching anything the user added. The leading
## underscore keeps it out of the inspector.
const META := "_mesh_to_scene"
const ROLE_MESH := "mesh"
const ROLE_BODY := "body"
const ROLE_COLLISION := "collision"


## Runs a full conversion described by [param options].
##
## This is a coroutine: it yields a frame between files so a driving UI can
## repaint its progress bar and stay responsive. Call it with [code]await[/code].
##
## [param progress] is an optional Callable invoked as
## progress.call(done: int, total: int, message: String) so a UI can show a bar.
static func convert(options: MeshToSceneOptions, progress := Callable()) -> MeshToSceneReport:
	var report := MeshToSceneReport.new()

	var error := options.validate()
	if not error.is_empty():
		report.errors.append(error)
		return report

	var files := _gather_files(options.source_folder, options)
	if files.is_empty():
		report.warnings.append("No matching mesh files found in %s" % options.source_folder)
		return report

	var run := _RunState.new()
	if not options.material_map_path.is_empty():
		run.material_map = load(options.material_map_path) as MeshToSceneMaterialMap
		if run.material_map == null:
			report.errors.append("%s is not a Mesh to Scene material map." % options.material_map_path)
			return report

	var total := files.size()

	for i in files.size():
		var file_path := files[i]
		if progress.is_valid():
			progress.call(i, total, "Converting %s" % file_path.get_file())
		await _yield_frame()
		_convert_file(file_path, options, report, run)

	# Build the library from the scenes that were just created, so it is always a
	# faithful reflection of them (same meshes, same collision).
	if options.generate_mesh_library and not report.created_scenes.is_empty():
		await _build_mesh_library(report.created_scenes, options, report, progress)

	if not report.kept_root_type.is_empty():
		report.warnings.append(
			"%d existing scene(s) keep their current root type instead of the selected one. Use 'Existing scenes: Replace' to rebuild them." % report.kept_root_type.size()
		)

	if progress.is_valid():
		progress.call(1, 1, "Done")
	return report


## State shared by every file of one run.
class _RunState:
	## Replacement table loaded from [member MeshToSceneOptions.material_map_path].
	var material_map: MeshToSceneMaterialMap
	## Material name -> resolved shared material (SHARED_FOLDER mode only).
	var shared_materials := {}
	## Output scene path -> source description, to catch two meshes with one name.
	var scene_sources := {}


## Yields one idle frame so the caller's UI can repaint. Does nothing when no
## SceneTree is running (e.g. a headless MainLoop).
static func _yield_frame() -> void:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		await (loop as SceneTree).process_frame


## Returns the res:// paths of the mesh files [param options] would convert.
## Public so a UI can preview the scope (file count) before running.
static func gather_files(options: MeshToSceneOptions) -> PackedStringArray:
	return _gather_files(options.source_folder, options)


## Recursively collects res:// paths of files matching the requested extensions.
static func _gather_files(folder: String, options: MeshToSceneOptions) -> PackedStringArray:
	var result: PackedStringArray = []
	var dir := DirAccess.open(folder)
	if dir == null:
		return result

	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		# Skip hidden entries (".", "..", ".import" siblings, etc.).
		if not entry.begins_with("."):
			var full := folder.path_join(entry)
			if dir.current_is_dir():
				if options.recursive:
					result.append_array(_gather_files(full, options))
			elif entry.get_extension().to_lower() in options.extensions:
				result.append(full)
		entry = dir.get_next()
	dir.list_dir_end()
	return result


## Loads one mesh file, extracts every MeshInstance3D, and saves a scene for each.
static func _convert_file(
	file_path: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> void:
	var packed := load(file_path) as PackedScene
	if packed == null:
		report.warnings.append("Could not load as a scene: %s" % file_path)
		return

	var instance := packed.instantiate()
	var mesh_nodes: Array[MeshInstance3D] = []
	_collect_mesh_instances(instance, mesh_nodes)

	if mesh_nodes.is_empty():
		report.skipped_files.append(file_path)
		instance.free()
		return

	var animated := _has_skeleton(instance) or _has_animation_player(instance)
	if animated and options.animated_mode == MeshToSceneOptions.AnimatedMode.INHERITED_SCENE:
		instance.free()
		_save_inherited_scene(file_path, options, report, run)
		return
	if animated:
		report.warnings.append(
			"%s is animated (skeleton or AnimationPlayer); meshes are exported as static geometry. Set 'Animated models' to 'Inherited scene' to keep the animation." % file_path.get_file()
		)

	# Each group becomes one scene: a plain mesh on its own, or hand-made LODs
	# (Name_LOD0, Name_LOD1...) together.
	var groups: Array[Dictionary] = []
	var group_by_base := {}
	for index in mesh_nodes.size():
		var mesh_node := mesh_nodes[index]
		if mesh_node.mesh == null:
			continue
		# Bake the node's transform (the FBX/glTF axis and unit conversion) into
		# the mesh geometry, so every generated scene and MeshLibrary item can use
		# an identity transform. GridMap mishandles items whose transform carries
		# rotation plus non-uniform scale, so keeping items at identity is what
		# makes the library match the scenes.
		var xform := _transform_relative_to(mesh_node, instance)
		var baked := _bake_mesh(mesh_node.mesh, xform)
		_apply_materials(baked, file_path, options, report, run)
		if options.generate_lods:
			baked = _with_generated_lods(baked)

		var base_name := String(mesh_node.name)
		var level := -1
		if options.handmade_lods:
			var parts := split_lod_name(base_name)
			base_name = parts[0]
			level = parts[1]
		if level >= 0 and group_by_base.has(base_name):
			group_by_base[base_name]["levels"][level] = baked
			continue
		var group := {"name": base_name, "index": index, "levels": {maxi(level, 0): baked}}
		groups.append(group)
		if level >= 0:
			group_by_base[base_name] = group

	for group in groups:
		var levels: Array = group["levels"].keys()
		levels.sort()
		var meshes: Array[Mesh] = []
		for level in levels:
			meshes.append(group["levels"][level])
		var scene_name := format_name(options, group["name"], file_path, group["index"])
		_save_mesh_scene(meshes, scene_name, "%s:%s" % [file_path.get_file(), group["name"]], file_path, options, report, run)

	instance.free()


## Depth-first collection of every MeshInstance3D in a node tree.
static func _collect_mesh_instances(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node)
	for child in node.get_children():
		_collect_mesh_instances(child, out)


## Returns the first MeshInstance3D in a tree (depth-first), or null.
static func _first_mesh_instance(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node
	for child in node.get_children():
		var found := _first_mesh_instance(child)
		if found != null:
			return found
	return null


## Returns the first CollisionShape3D in a tree (depth-first), or null.
static func _first_collision_shape(node: Node) -> CollisionShape3D:
	if node is CollisionShape3D:
		return node
	for child in node.get_children():
		var found := _first_collision_shape(child)
		if found != null:
			return found
	return null


static func _has_animation_player(node: Node) -> bool:
	if node is AnimationPlayer:
		return true
	for child in node.get_children():
		if _has_animation_player(child):
			return true
	return false


## Writes a scene that inherits the imported model [param source_file], the same
## as Scene > New Inherited Scene. Godot's PackedScene.pack() cannot produce
## inheritance from script, so the small .tscn is written directly.
static func _save_inherited_scene(
	source_file: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> void:
	var scene_name := format_name(options, source_file.get_file().get_basename(), source_file, 0)
	var out_dir := _output_dir_for(source_file, options)
	var out_path := out_dir.path_join("%s.tscn" % scene_name)

	if run.scene_sources.has(out_path):
		report.warnings.append(
			"%s would be produced by more than one source (%s and %s); only the first was kept."
			% [out_path, run.scene_sources[out_path], source_file.get_file()]
		)
		return
	run.scene_sources[out_path] = source_file.get_file()

	if FileAccess.file_exists(out_path):
		match options.existing_scenes:
			MeshToSceneOptions.ExistingScenes.SKIP:
				report.animated_scenes.append(out_path)
				report.skipped_existing.append(out_path)
				return
			MeshToSceneOptions.ExistingScenes.UPDATE:
				# An inherited scene follows its source on its own; rewriting it
				# would only risk the user's edits.
				if _inherits_from(out_path, source_file):
					report.animated_scenes.append(out_path)
				else:
					report.warnings.append(
						"%s already exists and is not based on %s; it was left untouched. Use 'Existing scenes: Replace' to overwrite it."
						% [out_path, source_file.get_file()]
					)
				return

	var dir_error := _ensure_dir(out_dir)
	if dir_error != OK:
		report.errors.append("Could not create folder %s (error %d)" % [out_dir, dir_error])
		return

	var existed := FileAccess.file_exists(out_path)
	var file := FileAccess.open(out_path, FileAccess.WRITE)
	if file == null:
		report.errors.append("Could not write %s (error %d)" % [out_path, FileAccess.get_open_error()])
		return
	file.store_string(_inherited_scene_text(scene_name, source_file, out_path))
	file.close()

	report.animated_scenes.append(out_path)
	if existed:
		report.overwritten.append(out_path)


## Text of a .tscn whose root instances [param source_file]. Keeps the uid of an
## existing scene at [param out_path] so references to it stay valid.
static func _inherited_scene_text(scene_name: String, source_file: String, out_path: String) -> String:
	var scene_uid := ResourceLoader.get_resource_uid(out_path) if FileAccess.file_exists(out_path) else ResourceUID.INVALID_ID
	if scene_uid == ResourceUID.INVALID_ID:
		scene_uid = ResourceUID.create_id()
	var header := "[gd_scene load_steps=2 format=3 uid=\"%s\"]" % ResourceUID.id_to_text(scene_uid)

	var source_uid := ResourceLoader.get_resource_uid(source_file)
	var uid_attr := (" uid=\"%s\"" % ResourceUID.id_to_text(source_uid)) if source_uid != ResourceUID.INVALID_ID else ""
	var ext := "[ext_resource type=\"PackedScene\"%s path=\"%s\" id=\"1_source\"]" % [uid_attr, source_file]
	var node := "[node name=\"%s\" instance=ExtResource(\"1_source\")]" % scene_name.c_escape()
	return "%s\n\n%s\n\n%s\n" % [header, ext, node]


## True if the scene at [param scene_path] is an inherited scene of [param source_file].
static func _inherits_from(scene_path: String, source_file: String) -> bool:
	var text := FileAccess.get_file_as_string(scene_path)
	var root_line_start := text.find("[node ")
	if root_line_start < 0:
		return false
	var root_line := text.substr(root_line_start, text.find("]", root_line_start) - root_line_start)
	return root_line.contains("instance=") and text.contains("path=\"%s\"" % source_file)


static func _has_skeleton(node: Node) -> bool:
	if node is Skeleton3D:
		return true
	for child in node.get_children():
		if _has_skeleton(child):
			return true
	return false


## Transform of [param node] expressed relative to [param root], computed by
## walking up the parent chain (the tree is not inside the SceneTree, so
## global_transform is unavailable).
static func _transform_relative_to(node: Node3D, root: Node) -> Transform3D:
	var result := Transform3D.IDENTITY
	var current: Node = node
	while current != null and current != root:
		if current is Node3D:
			result = (current as Node3D).transform * result
		current = current.get_parent()
	return result


## Splits a hand-made LOD name such as "Tree_LOD1" into ["Tree", 1]. Names
## without a LOD suffix return [name, -1]. Accepts _, -, . or space (or nothing)
## before "LOD", in any letter case.
static func split_lod_name(node_name: String) -> Array:
	var regex := RegEx.create_from_string("(?i)^(.+?)[_\\-. ]?lod(\\d+)$")
	var match := regex.search(node_name)
	if match == null:
		return [node_name, -1]
	return [match.get_string(1), match.get_string(2).to_int()]


## Returns a copy of [param mesh] with automatically generated LODs, built the
## same way Godot's scene importer builds them.
static func _with_generated_lods(mesh: ArrayMesh) -> ArrayMesh:
	var importer := ImporterMesh.new()
	for surface in mesh.get_surface_count():
		importer.add_surface(
			mesh.surface_get_primitive_type(surface),
			mesh.surface_get_arrays(surface),
			[], {},
			mesh.surface_get_material(surface),
			mesh.surface_get_name(surface)
		)
	# Same angles as the importer's defaults (normal merge 60°, split 25°).
	importer.generate_lods(60.0, 25.0, [])
	return importer.get_mesh()


## Builds (or refreshes) and saves the scene for one mesh, or for one group of
## hand-made LOD meshes ([param meshes] ordered LOD0 first). The path is recorded
## in [member MeshToSceneReport.created_scenes] so the library can include it.
static func _save_mesh_scene(
	meshes: Array[Mesh],
	scene_name: String,
	source_label: String,
	source_file: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> void:
	var out_dir := _output_dir_for(source_file, options)
	var out_path := out_dir.path_join("%s.tscn" % scene_name)

	# Two meshes resolving to the same scene would silently overwrite each other.
	if run.scene_sources.has(out_path):
		report.warnings.append(
			"%s would be produced by more than one mesh (%s and %s); only the first was kept. Add {file} or {index} to the name template."
			% [out_path, run.scene_sources[out_path], source_label]
		)
		return
	run.scene_sources[out_path] = source_label

	var save_error := _ensure_dir(out_dir)
	if save_error != OK:
		report.errors.append("Could not create folder %s (error %d)" % [out_dir, save_error])
		return

	var existed := FileAccess.file_exists(out_path)

	if existed and options.existing_scenes == MeshToSceneOptions.ExistingScenes.SKIP:
		report.created_scenes.append(out_path)
		report.skipped_existing.append(out_path)
		return

	var shape: Shape3D = null
	if options.add_collision:
		shape = _make_shape(meshes[0], options.collision_type)

	var root: Node = null
	var updated := false
	if existed and options.existing_scenes == MeshToSceneOptions.ExistingScenes.UPDATE:
		root = _load_for_update(out_path)
		if root != null and _update_scene_tree(root, meshes, shape, options, out_path, report):
			updated = true
		else:
			if root != null:
				root.free()
				root = null
			report.warnings.append("%s has no mesh node to update; it was rebuilt." % out_path)

	if root == null:
		root = _build_scene_tree(meshes, scene_name, shape, options)

	var packed := PackedScene.new()
	var pack_error := packed.pack(root)
	if pack_error != OK:
		report.errors.append("Could not pack scene for %s (error %d)" % [scene_name, pack_error])
		root.free()
		return

	save_error = ResourceSaver.save(packed, out_path)
	root.free()
	if save_error != OK:
		report.errors.append("Could not save %s (error %d)" % [out_path, save_error])
		return

	report.created_scenes.append(out_path)
	if updated:
		report.updated.append(out_path)
	elif existed:
		report.overwritten.append(out_path)


## Loads an existing scene for editing, bypassing the cache so the file on disk
## (not a stale copy) is what gets updated. Returns null if it cannot be loaded.
static func _load_for_update(path: String) -> Node:
	var packed := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
	if packed == null or not packed.can_instantiate():
		return null
	# GEN_EDIT_STATE_MAIN keeps instanced sub-scenes as instances when re-packed.
	return packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)


## Refreshes the generated nodes of an existing scene in place: swaps in the new
## mesh, adds/updates/removes the collision and applies the collision layers.
## Nodes the user added are left alone. Returns false if no mesh node was found.
static func _update_scene_tree(
	root: Node,
	meshes: Array[Mesh],
	shape: Shape3D,
	options: MeshToSceneOptions,
	path: String,
	report: MeshToSceneReport
) -> bool:
	_adopt_legacy_nodes(root)

	var mesh_node := _find_role(root, ROLE_MESH) as MeshInstance3D
	if mesh_node == null:
		return false
	mesh_node.mesh = meshes[0]
	_sync_lod_nodes(root, mesh_node, meshes, options)

	var wants_body_root := options.scene_root == MeshToSceneOptions.SceneRoot.STATIC_BODY
	if wants_body_root != (root is StaticBody3D):
		report.kept_root_type.append(path)

	var body := _find_role(root, ROLE_BODY) as StaticBody3D
	var collision := _find_role(root, ROLE_COLLISION) as CollisionShape3D

	if shape != null:
		if body == null:
			if root is StaticBody3D:
				body = root
			else:
				body = StaticBody3D.new()
				body.name = "StaticBody3D"
				mesh_node.add_child(body)
				body.owner = root
			body.set_meta(META, ROLE_BODY)
		if collision == null:
			collision = CollisionShape3D.new()
			collision.name = "CollisionShape3D"
			collision.set_meta(META, ROLE_COLLISION)
			body.add_child(collision)
			collision.owner = root
		collision.shape = shape
	else:
		if collision != null:
			collision.get_parent().remove_child(collision)
			collision.free()
		if body != null and body != root and body.get_child_count() == 0:
			body.get_parent().remove_child(body)
			body.free()
			body = null

	if body != null:
		body.collision_layer = options.collision_layer
		body.collision_mask = options.collision_mask
	return true


## Scenes written by version 1.0 carry no markers. Tag the nodes that version
## generated (first mesh, first collision shape and its body) so they can be updated.
static func _adopt_legacy_nodes(root: Node) -> void:
	if _find_any_role(root):
		return
	var mesh_node := _first_owned(root, func(n: Node) -> bool: return n is MeshInstance3D)
	if mesh_node != null:
		mesh_node.set_meta(META, ROLE_MESH)
	var collision := _first_owned(root, func(n: Node) -> bool: return n is CollisionShape3D)
	if collision != null:
		collision.set_meta(META, ROLE_COLLISION)
		if collision.get_parent() is StaticBody3D:
			collision.get_parent().set_meta(META, ROLE_BODY)
	if root is StaticBody3D:
		root.set_meta(META, ROLE_BODY)


## First node in [param root]'s own scene (not inside instanced sub-scenes) that has [param role].
static func _find_role(root: Node, role: String) -> Node:
	return _first_owned(root, func(n: Node) -> bool: return n.get_meta(META, "") == role)


static func _find_any_role(root: Node) -> bool:
	return _first_owned(root, func(n: Node) -> bool: return n.has_meta(META)) != null


## Depth-first search over [param root] and the nodes it owns.
static func _first_owned(root: Node, predicate: Callable, node: Node = null) -> Node:
	if node == null:
		node = root
	if (node == root or node.owner == root) and predicate.call(node):
		return node
	for child in node.get_children():
		var found := _first_owned(root, predicate, child)
		if found != null:
			return found
	return null


## Creates the node tree for one scene according to the chosen root type.
## All non-root nodes get [param root] as their owner so PackedScene keeps them.
static func _build_scene_tree(
	meshes: Array[Mesh],
	scene_name: String,
	shape: Shape3D,
	options: MeshToSceneOptions
) -> Node3D:
	var root: Node3D
	var mesh := meshes[0]
	var primary: MeshInstance3D

	# The mesh geometry is already baked into world orientation, so every node
	# below keeps an identity transform.
	match options.scene_root:
		MeshToSceneOptions.SceneRoot.MESH_INSTANCE:
			var mesh_instance := MeshInstance3D.new()
			mesh_instance.mesh = mesh
			mesh_instance.name = scene_name
			mesh_instance.set_meta(META, ROLE_MESH)
			primary = mesh_instance
			if shape != null:
				var body := _new_body("StaticBody3D", options)
				var collision := CollisionShape3D.new()
				collision.name = "CollisionShape3D"
				collision.shape = shape
				collision.set_meta(META, ROLE_COLLISION)
				body.add_child(collision)
				mesh_instance.add_child(body)
			root = mesh_instance

		MeshToSceneOptions.SceneRoot.STATIC_BODY:
			var body := _new_body(scene_name, options)
			var mesh_instance := MeshInstance3D.new()
			mesh_instance.name = "MeshInstance3D"
			mesh_instance.mesh = mesh
			mesh_instance.set_meta(META, ROLE_MESH)
			primary = mesh_instance
			body.add_child(mesh_instance)
			if shape != null:
				var collision := CollisionShape3D.new()
				collision.name = "CollisionShape3D"
				collision.shape = shape
				collision.set_meta(META, ROLE_COLLISION)
				body.add_child(collision)
			root = body

	_sync_lod_nodes(root, primary, meshes, options)
	_set_owner_recursive(root, root)
	return root


## Creates, updates or removes the extra LOD nodes (roles "lod1", "lod2"...) so
## they match [param meshes], and sets every LOD's visibility range. LOD nodes
## sit next to the primary mesh, or under it when it is the scene root.
static func _sync_lod_nodes(root: Node, primary: MeshInstance3D, meshes: Array[Mesh], options: MeshToSceneOptions) -> void:
	var had_lods := _find_role(root, "lod1") != null
	var parent: Node = primary if primary == root else primary.get_parent()

	for level in range(1, meshes.size()):
		var role := "lod%d" % level
		var node := _find_role(root, role) as MeshInstance3D
		if node == null:
			node = MeshInstance3D.new()
			node.name = "LOD%d" % level
			node.set_meta(META, role)
			parent.add_child(node)
			node.owner = root
		node.mesh = meshes[level]
		node.visibility_range_begin = _lod_distance(options, level - 1)
		node.visibility_range_end = _lod_distance(options, level) if level < meshes.size() - 1 else 0.0

	# Drop LOD nodes left over from a run that had more levels.
	var level := meshes.size()
	while true:
		var stale := _find_role(root, "lod%d" % level)
		if stale == null:
			break
		stale.get_parent().remove_child(stale)
		stale.free()
		level += 1

	if meshes.size() > 1:
		primary.visibility_range_begin = 0.0
		primary.visibility_range_end = _lod_distance(options, 0)
	elif had_lods:
		primary.visibility_range_end = 0.0


## Distance at which LOD [param boundary] switches to the next one.
static func _lod_distance(options: MeshToSceneOptions, boundary: int) -> float:
	var distances := options.lod_distances
	if distances.is_empty():
		return 20.0 * pow(2.0, boundary)
	if boundary < distances.size():
		return distances[boundary]
	return distances[distances.size() - 1] * pow(2.0, boundary - distances.size() + 1)


static func _new_body(node_name: String, options: MeshToSceneOptions) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = node_name
	body.collision_layer = options.collision_layer
	body.collision_mask = options.collision_mask
	body.set_meta(META, ROLE_BODY)
	return body


static func _set_owner_recursive(node: Node, owner: Node) -> void:
	for child in node.get_children():
		child.owner = owner
		_set_owner_recursive(child, owner)


static func _make_shape(mesh: Mesh, type: MeshToSceneOptions.CollisionType) -> Shape3D:
	match type:
		MeshToSceneOptions.CollisionType.CONVEX:
			return mesh.create_convex_shape()
		_:
			return mesh.create_trimesh_shape()


## Returns a new ArrayMesh with [param xform] baked into its vertices, normals and
## tangents, so the geometry stands in world orientation at an identity transform.
## Materials are preserved. LODs/blend shapes are not carried over.
static func _bake_mesh(source: Mesh, xform: Transform3D) -> ArrayMesh:
	# Identity transform: nothing to bake, but still return a plain ArrayMesh so
	# every generated mesh is a fresh, saveable resource.
	var baked := ArrayMesh.new()

	# Normals transform by the inverse-transpose basis (handles non-uniform scale);
	# they are re-normalized afterwards.
	var normal_basis := xform.basis.inverse().transposed()
	# Flip tangent handedness when the transform mirrors the geometry.
	var flips_handedness := xform.basis.determinant() < 0.0

	for surface in source.get_surface_count():
		if source.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			# Only triangle surfaces are expected for these assets; skip anything else.
			continue

		var arrays := source.surface_get_arrays(surface)

		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for i in vertices.size():
			vertices[i] = xform * vertices[i]
		arrays[Mesh.ARRAY_VERTEX] = vertices

		var normals = arrays[Mesh.ARRAY_NORMAL]
		if normals != null:
			for i in normals.size():
				normals[i] = (normal_basis * normals[i]).normalized()
			arrays[Mesh.ARRAY_NORMAL] = normals

		var tangents = arrays[Mesh.ARRAY_TANGENT]
		if tangents != null:
			# ARRAY_TANGENT packs 4 floats per vertex: xyz direction + w sign.
			for i in range(0, tangents.size(), 4):
				var t := Vector3(tangents[i], tangents[i + 1], tangents[i + 2])
				t = (xform.basis * t).normalized()
				tangents[i] = t.x
				tangents[i + 1] = t.y
				tangents[i + 2] = t.z
				if flips_handedness:
					tangents[i + 3] = -tangents[i + 3]
			arrays[Mesh.ARRAY_TANGENT] = tangents

		baked.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var material := source.surface_get_material(surface)
		if material != null:
			baked.surface_set_material(surface, material)

	return baked


## Destination folder for a scene generated from [param source_file].
static func _output_dir_for(source_file: String, options: MeshToSceneOptions) -> String:
	if options.output_layout == MeshToSceneOptions.OutputLayout.FLATTEN:
		return options.output_folder

	# Mirror: reproduce the source file's sub-path under the output folder.
	var source_dir := source_file.get_base_dir()
	var relative := _relative_path(source_dir, options.source_folder)
	if relative.is_empty():
		return options.output_folder
	return options.output_folder.path_join(relative)


## Returns [param path] with the [param base] prefix removed (no leading slash),
## or "" when [param path] equals [param base].
static func _relative_path(path: String, base: String) -> String:
	var normalized_path := path.trim_suffix("/")
	var normalized_base := base.trim_suffix("/")
	if normalized_path == normalized_base:
		return ""
	if normalized_path.begins_with(normalized_base + "/"):
		return normalized_path.substr(normalized_base.length() + 1)
	return ""


static func _ensure_dir(path: String) -> int:
	if DirAccess.dir_exists_absolute(path):
		return OK
	return DirAccess.make_dir_recursive_absolute(path)


## Applies [member MeshToSceneOptions.name_template] for one mesh and returns a
## file-name-safe scene name.
static func format_name(options: MeshToSceneOptions, node_name: String, source_file: String, index: int) -> String:
	var template := options.name_template.strip_edges()
	if template.is_empty():
		template = "{name}"
	var result := template.format({
		"name": node_name,
		"file": source_file.get_file().get_basename(),
		"folder": source_file.get_base_dir().get_file(),
		"index": index,
	})
	return _sanitize(result)


## Swaps each surface material of [param mesh] according to the material map and
## the material mode (see [MeshToSceneOptions.MaterialMode]).
static func _apply_materials(
	mesh: ArrayMesh,
	source_file: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> void:
	for surface in mesh.get_surface_count():
		var material := mesh.surface_get_material(surface)
		if material == null:
			continue
		var material_name := material.resource_name
		if material_name.is_empty():
			material_name = "%s_%d" % [source_file.get_file().get_basename(), surface]
		var resolved := _resolve_material(material, material_name, options, report, run)
		if resolved != material:
			mesh.surface_set_material(surface, resolved)


static func _resolve_material(
	material: Material,
	material_name: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> Material:
	if run.material_map != null:
		var mapped := run.material_map.get_material(material_name)
		if mapped != null:
			return mapped

	if options.material_mode != MeshToSceneOptions.MaterialMode.SHARED_FOLDER:
		return material

	if run.shared_materials.has(material_name):
		return run.shared_materials[material_name]

	var path := options.materials_folder.path_join("%s.tres" % _sanitize(material_name))
	var shared: Material
	if ResourceLoader.exists(path):
		# Reuse what is there: the user may have tuned it since it was extracted.
		shared = load(path) as Material
		if shared == null:
			report.warnings.append("%s is not a material; kept the original %s." % [path, material_name])
			shared = material
	else:
		var dir_error := _ensure_dir(options.materials_folder)
		var copy := material.duplicate() as Material
		copy.resource_name = material_name
		var save_error := ResourceSaver.save(copy, path) if dir_error == OK else dir_error
		if save_error == OK:
			# Load the saved file back so scenes reference it instead of embedding a copy.
			shared = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE) as Material
			report.materials_extracted.append(path)
		else:
			report.errors.append("Could not save material %s (error %d)" % [path, save_error])
			shared = material
	run.shared_materials[material_name] = shared
	return shared


## Names of every material used by the meshes [param options] would convert,
## e.g. to pre-fill a [MeshToSceneMaterialMap]. Unnamed materials are left out.
static func collect_material_names(options: MeshToSceneOptions) -> PackedStringArray:
	var names: PackedStringArray = []
	for file_path in gather_files(options):
		var packed := load(file_path) as PackedScene
		if packed == null:
			continue
		var instance := packed.instantiate()
		var mesh_nodes: Array[MeshInstance3D] = []
		_collect_mesh_instances(instance, mesh_nodes)
		for mesh_node in mesh_nodes:
			if mesh_node.mesh == null:
				continue
			for surface in mesh_node.mesh.get_surface_count():
				var material := mesh_node.mesh.surface_get_material(surface)
				if material != null and not material.resource_name.is_empty() and not material.resource_name in names:
					names.append(material.resource_name)
		instance.free()
	return names


## Makes a string safe to use as a file name, falling back to "mesh" if empty.
static func _sanitize(name: String) -> String:
	var cleaned := name.validate_filename()
	if cleaned.is_empty():
		return "mesh"
	return cleaned


## Builds or updates the MeshLibrary from the generated scene files. Reading the
## scenes back guarantees the library matches exactly what was saved.
##
## An existing library is updated in place: items are matched by name and keep
## their ids (GridMaps store ids, so renumbering would scramble placed tiles), and
## per-item settings the converter does not manage (navigation, shadows...) are
## kept. Items with no scene in this run are left as they are.
static func _build_mesh_library(
	scene_paths: PackedStringArray,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	progress := Callable()
) -> void:
	var lib_path := options.library_path.path_join(options.library_file_name)
	var library := _load_existing_library(lib_path, report)
	var previous_count := library.get_item_list().size()

	# Name -> ids in id order; duplicates (same name from different folders) are
	# matched in the order they are met, which stays stable between runs.
	var ids_by_name := {}
	for existing_id in library.get_item_list():
		var item_name := library.get_item_name(existing_id)
		if not ids_by_name.has(item_name):
			ids_by_name[item_name] = []
		ids_by_name[item_name].append(existing_id)

	var preview_ids: PackedInt32Array = []
	var preview_meshes: Array[Mesh] = []

	var total := scene_paths.size()
	for n in total:
		var path := scene_paths[n]
		if progress.is_valid():
			progress.call(n, total, "Building MeshLibrary %d/%d" % [n + 1, total])
		await _yield_frame()
		# Force a fresh read from disk: on a second run the scene file was just
		# overwritten, and a plain load() could return the cached older version.
		var packed := ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE) as PackedScene
		if packed == null:
			report.warnings.append("Could not load scene for the library: %s" % path)
			continue
		var root := packed.instantiate()

		var mesh_node := _find_role(root, ROLE_MESH) as MeshInstance3D
		if mesh_node == null:
			mesh_node = _first_mesh_instance(root)
		if mesh_node == null or mesh_node.mesh == null:
			root.free()
			continue

		var item_name := String(root.name)
		var id: int
		var matches: Array = ids_by_name.get(item_name, [])
		if matches.is_empty():
			id = library.get_last_unused_item_id()
			library.create_item(id)
			library.set_item_name(id, item_name)
			report.library_added += 1
		else:
			id = matches.pop_front()
			report.library_updated += 1

		# Geometry is baked at identity in the scenes, but transforms are read
		# relative to the root so the library stays correct regardless.
		library.set_item_mesh(id, mesh_node.mesh)
		library.set_item_mesh_transform(id, _transform_relative_to(mesh_node, root))

		var shape_node := _find_role(root, ROLE_COLLISION) as CollisionShape3D
		if shape_node == null:
			shape_node = _first_collision_shape(root)
		if shape_node != null and shape_node.shape != null:
			library.set_item_shapes(id, [shape_node.shape, _transform_relative_to(shape_node, root)])
		else:
			library.set_item_shapes(id, [])

		preview_ids.append(id)
		preview_meshes.append(mesh_node.mesh)
		root.free()

	report.library_kept = previous_count - report.library_updated

	if options.library_previews and not preview_meshes.is_empty():
		if progress.is_valid():
			progress.call(total, total, "Rendering previews")
		await _yield_frame()
		var previews := _make_previews(preview_meshes, options.preview_size)
		if previews.is_empty():
			report.warnings.append("MeshLibrary previews were skipped: they need the editor with a renderer (not --headless).")
		else:
			for i in preview_ids.size():
				var texture := _compress_preview(previews[i])
				if texture != null:
					library.set_item_preview(preview_ids[i], texture)

	var dir_error := _ensure_dir(options.library_path)
	if dir_error != OK:
		report.errors.append("Could not create MeshLibrary folder %s (error %d)" % [options.library_path, dir_error])
		return

	var save_error := ResourceSaver.save(library, lib_path)
	if save_error != OK:
		report.errors.append("Could not save MeshLibrary %s (error %d)" % [lib_path, save_error])
		return

	report.library_path = lib_path


## Returns the MeshLibrary already saved at [param path], or a new one if there is none.
static func _load_existing_library(path: String, report: MeshToSceneReport) -> MeshLibrary:
	if not FileAccess.file_exists(path):
		return MeshLibrary.new()
	var existing := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if existing is MeshLibrary:
		return existing
	report.warnings.append("%s is not a MeshLibrary; it was replaced." % path)
	return MeshLibrary.new()


## Renders one thumbnail per mesh with the editor's previewer. Returns an empty
## array when no renderer is available (headless editor, or outside the editor).
static func _make_previews(meshes: Array[Mesh], size: int) -> Array:
	if DisplayServer.get_name() == "headless" or not Engine.has_singleton("EditorInterface"):
		return []
	var editor := Engine.get_singleton("EditorInterface")
	return editor.make_mesh_previews(meshes, size)


## Re-packs a preview as a losslessly compressed texture so it is stored as PNG
## data instead of raw pixels, keeping the library file small.
static func _compress_preview(texture: Texture2D) -> Texture2D:
	if texture == null:
		return null
	var image := texture.get_image()
	if image == null or image.is_empty():
		return null
	var compressed := PortableCompressedTexture2D.new()
	compressed.create_from_image(image, PortableCompressedTexture2D.COMPRESSION_MODE_LOSSLESS)
	return compressed
