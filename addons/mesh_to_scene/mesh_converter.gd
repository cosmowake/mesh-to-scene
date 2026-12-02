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

## Hidden file in the output folder remembering what each source produced, so
## unchanged sources can be skipped (see [member MeshToSceneOptions.skip_unchanged]).
const CACHE_FILE := ".mesh_to_scene_cache"
## MeshLibrary metadata: item id -> key of what the item was last built from.
const KEYS_META := "mesh_to_scene_item_keys"
## MeshLibrary metadata: item id -> uid/path of the scene the item came from.
const SCENES_META := MeshToSceneGridScenes.SCENES_META
## Bump when the converter's output changes, so old cache entries stop matching.
const CACHE_VERSION := 2
## Options that do not change what a single source file produces.
const CACHE_IGNORED_OPTIONS := [
	"source_folder", "recursive", "extensions", "existing_scenes", "skip_unchanged",
	"auto_update", "generate_mesh_library", "library_path", "library_file_name",
	"library_previews", "preview_size", "library_navigation",
	"navigation_agent_height", "navigation_max_climb",
]


## Runs a full conversion described by [param options].
##
## This is a coroutine: it yields a frame between files so a driving UI can
## repaint its progress bar and stay responsive. Call it with [code]await[/code].
##
## [param progress] is an optional Callable invoked as
## progress.call(done: int, total: int, message: String) so a UI can show a bar.
## [param keep_going] (optional) is checked between files; when it returns
## false the run stops, keeps what it already saved, and leaves the MeshLibrary
## untouched.
static func convert(options: MeshToSceneOptions, progress := Callable(), keep_going := Callable()) -> MeshToSceneReport:
	var report := MeshToSceneReport.new()

	var error := options.validate()
	if not error.is_empty():
		report.errors.append(error)
		return report

	var files := _gather_files(options.source_folder, options)
	if files.is_empty():
		report.warnings.append("No matching mesh files found in %s" % options.source_folder)
		return report

	var duplicated := format_duplicates(files)
	if not duplicated.is_empty():
		report.warnings.append("%d model(s) exist in more than one format (e.g. %s), so each becomes several scenes. Keep only one format ticked under Source." % [duplicated.size(), ", ".join(duplicated.slice(0, 3))])

	var run := _RunState.new()
	if not options.material_map_path.is_empty():
		run.material_map = load(options.material_map_path) as MeshToSceneMaterialMap
		if run.material_map == null:
			report.errors.append("%s is not a Mesh to Scene material map." % options.material_map_path)
			return report

	var total := files.size()
	var use_cache := _cache_applies(options)
	var cache := _load_cache(options)
	var fingerprint := _options_fingerprint(options)

	for i in files.size():
		if keep_going.is_valid() and not keep_going.call():
			report.cancelled = true
			report.warnings.append("Cancelled after %d of %d file(s). Scenes saved so far were kept; the MeshLibrary was not updated." % [i, total])
			break
		var file_path := files[i]
		if progress.is_valid():
			progress.call(i, total, "Converting %s" % file_path.get_file())
		await _yield_if_due()

		var key := _file_key(file_path, fingerprint)
		if use_cache:
			var cached := _cached_scenes(cache, file_path, key)
			if not cached.is_empty():
				_reuse_cached(cached, file_path, report, run)
				continue

		var scenes_before := report.created_scenes.size()
		var animated_before := report.animated_scenes.size()
		var errors_before := report.errors.size()
		_convert_file(file_path, options, report, run)
		if report.errors.size() == errors_before:
			cache.set_value(file_path, "key", key)
			cache.set_value(file_path, "static", report.created_scenes.slice(scenes_before))
			cache.set_value(file_path, "animated", report.animated_scenes.slice(animated_before))
		elif cache.has_section(file_path):
			cache.erase_section(file_path)

	_save_cache(options, cache)

	# Build the library from the scenes that were just created, so it is always a
	# faithful reflection of them (same meshes, same collision).
	if options.generate_mesh_library and not report.created_scenes.is_empty() and not report.cancelled:
		var by_library := {} # library path -> scene paths, in run order
		for scene_path in report.created_scenes:
			var lib_path := library_file_for(report.scene_source_files.get(scene_path, ""), options)
			if not by_library.has(lib_path):
				by_library[lib_path] = PackedStringArray()
			by_library[lib_path].append(scene_path)
		var all_boxes: Array[AABB] = []
		var all_names: PackedStringArray = []
		for lib_path in by_library:
			var names: PackedStringArray = await _build_mesh_library(by_library[lib_path], lib_path, options, report, all_boxes, all_names, progress)
			if lib_path in report.library_paths:
				# Lets the preview read item names without loading the library.
				cache.set_value("library:" + lib_path, "stamp", _file_stamp(lib_path))
				cache.set_value("library:" + lib_path, "names", names)
		_save_cache(options, cache)
		var navigation_cell := 0.0
		if options.library_navigation:
			navigation_cell = ProjectSettings.get_setting("navigation/3d/default_cell_size", 0.25)
		report.grid_hint = grid_hint(all_boxes, navigation_cell, all_names)
		if not options.external_meshes and all_boxes.size() >= 150:
			report.tips.append("Big kit: turn on Output → Meshes as separate files. Scenes and the MeshLibrary then share the geometry instead of copying it — on a 500-model kit that made the output about 6x smaller and re-runs about 7x faster.")

	if report.occluders_added > 0 and not ProjectSettings.get_setting("rendering/occlusion_culling/use_occlusion_culling", false):
		report.warnings.append("%d scene(s) got an occluder, but occlusion culling is off in this project: turn on Project Settings → Rendering → Occlusion Culling → Use Occlusion Culling (Advanced Settings) for them to take effect." % report.occluders_added)

	if not report.kept_root_type.is_empty():
		report.warnings.append(
			"%d existing scene(s) keep their current root type instead of the selected one. Set Output → Existing to Replace to rebuild them." % report.kept_root_type.size()
		)

	if progress.is_valid():
		progress.call(1, 1, "Done")
	return report


# --- Skipping unchanged sources ---------------------------------------------

static func _cache_applies(options: MeshToSceneOptions) -> bool:
	return options.skip_unchanged and options.existing_scenes == MeshToSceneOptions.ExistingScenes.UPDATE


static func _load_cache(options: MeshToSceneOptions) -> ConfigFile:
	var cache := ConfigFile.new()
	cache.load(options.output_folder.path_join(CACHE_FILE))
	return cache


static func _save_cache(options: MeshToSceneOptions, cache: ConfigFile) -> void:
	if _ensure_dir(options.output_folder) == OK:
		cache.save(options.output_folder.path_join(CACHE_FILE))


## Hash of every option that affects what one source file turns into.
static func _options_fingerprint(options: MeshToSceneOptions) -> String:
	var values := {"version": CACHE_VERSION}
	for property in options.get_property_list():
		var name: String = property["name"]
		if property["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and property["usage"] & PROPERTY_USAGE_STORAGE and not name in CACHE_IGNORED_OPTIONS:
			values[name] = options.get(name)
	if not options.material_map_path.is_empty():
		values["material_map"] = FileAccess.get_md5(options.material_map_path)
	return var_to_str(values).md5_text()


## Identity of one source file's conversion: its contents, its import settings
## and the options fingerprint.
static func _file_key(file_path: String, fingerprint: String) -> String:
	var import_md5 := FileAccess.get_md5(file_path + ".import") if FileAccess.file_exists(file_path + ".import") else ""
	return (FileAccess.get_md5(file_path) + import_md5 + fingerprint).md5_text()


## The scenes [param file_path] produced last time, if its key still matches and
## they all still exist; otherwise an empty Dictionary.
static func _cached_scenes(cache: ConfigFile, file_path: String, key: String) -> Dictionary:
	if cache.get_value(file_path, "key", "") != key:
		return {}
	var static_scenes: PackedStringArray = cache.get_value(file_path, "static", PackedStringArray())
	var animated_scenes: PackedStringArray = cache.get_value(file_path, "animated", PackedStringArray())
	if static_scenes.is_empty() and animated_scenes.is_empty():
		return {}
	for path in static_scenes + animated_scenes:
		if not FileAccess.file_exists(path) or not _dependencies_exist(path):
			return {}
	return {"static": static_scenes, "animated": animated_scenes}


## True if every file [param path] depends on (mesh files, shared materials,
## textures…) still exists, so a scene with a deleted dependency is rebuilt.
static func _dependencies_exist(path: String) -> bool:
	for dependency in ResourceLoader.get_dependencies(path):
		# Entries look like "uid://…::Type::res://path" or "res://path::Type".
		var start := dependency.find("res://")
		if start < 0:
			continue
		var file := dependency.substr(start)
		var end := file.find("::")
		if end >= 0:
			file = file.substr(0, end)
		if not FileAccess.file_exists(file):
			return false
	return true


static func _reuse_cached(cached: Dictionary, file_path: String, report: MeshToSceneReport, run: _RunState) -> void:
	for path in cached["static"]:
		report.created_scenes.append(path)
		report.scene_source_files[path] = file_path
		report.unchanged.append(path)
		run.scene_sources[path] = file_path.get_file()
	for path in cached["animated"]:
		report.animated_scenes.append(path)
		report.unchanged.append(path)
		run.scene_sources[path] = file_path.get_file()


## State shared by every file of one run.
class _RunState:
	## Replacement table loaded from [member MeshToSceneOptions.material_map_path].
	var material_map: MeshToSceneMaterialMap
	## Material name -> resolved shared material (SHARED_FOLDER mode only).
	var shared_materials := {}
	## Material name -> [fingerprint, source file] of the first source material
	## with that name, to spot different materials sharing one name.
	var material_sources := {}
	## Material names already warned about.
	var material_clashes := {}
	## Output scene path -> source description, to catch two meshes with one name.
	var scene_sources := {}
	## Whether the RigidBody/trimesh warning was already given.
	var warned_rigid_concave := false


## Yields one idle frame so the caller's UI can repaint. Does nothing when no
## SceneTree is running (e.g. a headless MainLoop).
static func _yield_frame() -> void:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		await (loop as SceneTree).process_frame
	_last_yield_ms = Time.get_ticks_msec()


## Time of the last yield to the editor, for [method _yield_if_due].
static var _last_yield_ms := 0


## Yields a frame only when ~30 ms of work have passed since the last one: the
## editor stays responsive, but a busy editor (slow frames) no longer adds a
## whole frame of waiting to every file of a large kit.
static func _yield_if_due() -> void:
	if Time.get_ticks_msec() - _last_yield_ms >= 30:
		await _yield_frame()


## Model names that appear with more than one file extension among
## [param files] (e.g. wall.glb and wall.fbx, often in sibling format folders) —
## a sign the same kit is ticked in several formats, as "wall.glb, wall.fbx".
static func format_duplicates(files: PackedStringArray) -> PackedStringArray:
	var extensions := {}
	for file in files:
		var base := file.get_file().get_basename().to_lower()
		if not extensions.has(base):
			extensions[base] = {}
		extensions[base][file.get_extension().to_lower()] = file.get_file()
	var result: PackedStringArray = []
	for base in extensions:
		if extensions[base].size() > 1:
			result.append(", ".join(PackedStringArray(extensions[base].values())))
	return result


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


## Loads an imported model as a node tree. Scene formats (.glb, .gltf, .fbx,
## .dae, .blend) are instanced; formats Godot imports as a single Mesh (.obj by
## default) are wrapped in a Node3D with one MeshInstance3D named after the
## file. Returns null if the file cannot be loaded. The caller frees the tree.
static func _load_source(file_path: String) -> Node:
	var resource := load(file_path)
	if resource is PackedScene:
		return (resource as PackedScene).instantiate()
	if resource is Mesh:
		var root := Node3D.new()
		root.name = file_path.get_file().get_basename()
		var mesh_node := MeshInstance3D.new()
		mesh_node.name = root.name
		mesh_node.mesh = resource
		root.add_child(mesh_node)
		return root
	return null


## Loads one mesh file, extracts every MeshInstance3D, and saves a scene for each.
static func _convert_file(
	file_path: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	run: _RunState
) -> void:
	var instance := _load_source(file_path)
	if instance == null:
		if file_path.get_extension().to_lower() == "blend":
			report.warnings.append("Could not load %s: Godot imports .blend files only when Blender is set up (Editor Settings → FileSystem → Import → Blender → Blender Path)." % file_path)
		else:
			report.warnings.append("Could not load %s as a model (is it imported?)." % file_path)
		return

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
			"%s is animated (skeleton or AnimationPlayer); meshes are exported as static geometry. Set Source → Animated to Inherited to keep the animation." % file_path.get_file()
		)

	var split := _split_collision_meshes(mesh_nodes, options)
	var groups := _group_mesh_nodes(split[0], options)

	# Bake every visual mesh into the root's space first: collision matching and
	# pivots work on the baked geometry.
	var baked: Array = []
	for group in groups:
		var meshes: Array[Mesh] = []
		for mesh_node: MeshInstance3D in group["nodes"]:
			# Bake the node's transform (the FBX/glTF axis and unit conversion) into
			# the mesh geometry, so every generated scene and MeshLibrary item can use
			# an identity transform. GridMap mishandles items whose transform carries
			# rotation plus non-uniform scale, so keeping items at identity is what
			# makes the library match the scenes.
			meshes.append(_bake_mesh(mesh_node.mesh, _transform_relative_to(mesh_node, instance)))
		baked.append(meshes)

	var authored: Array = []
	var sockets: Array = []
	for group in groups:
		authored.append([])
		sockets.append([])
	if options.collision_from_source:
		_collect_authored_collision(instance, groups, baked, split[1], authored, file_path, report)
	if options.keep_sockets:
		_collect_sockets(instance, groups, baked, sockets)
	var occluders: Array = []
	for group in groups:
		occluders.append(null)
	if options.occluders:
		_collect_authored_occluders(instance, groups, baked, occluders)

	for index in groups.size():
		var group: Dictionary = groups[index]
		var meshes: Array[Mesh] = baked[index]
		var shapes: Array = authored[index]

		var offset := _pivot_offset(meshes[0].get_aabb(), options.pivot)
		if offset != Vector3.ZERO:
			var shift := Transform3D(Basis(), offset)
			for i in meshes.size():
				meshes[i] = _bake_mesh(meshes[i], shift)
			for entry in shapes:
				entry[1] = shift * (entry[1] as Transform3D)

		for i in meshes.size():
			_apply_materials(meshes[i], file_path, options, report, run)
			if options.generate_lods:
				meshes[i] = _with_generated_lods(meshes[i])

		if shapes.is_empty() and options.add_collision:
			shapes = generated_shapes(meshes[0], options.collision_type)
		if options.scene_root == MeshToSceneOptions.SceneRoot.RIGID_BODY:
			_make_shapes_convex(shapes, report, run)

		var scene_sockets: Array = sockets[index]
		if offset != Vector3.ZERO:
			for socket in scene_sockets:
				socket["transform"] = Transform3D(Basis(), offset) * (socket["transform"] as Transform3D)

		# [occluder, transform], authored in the model or generated, or null.
		var occluder: Variant = occluders[index]
		if occluder == null and options.occluders:
			var generated := make_occluder(meshes[0], options.occluder_min_size)
			if generated != null:
				occluder = [generated, Transform3D.IDENTITY]
		elif occluder != null and offset != Vector3.ZERO:
			occluder[1] = Transform3D(Basis(), offset) * (occluder[1] as Transform3D)
		if occluder != null:
			report.occluders_added += 1
			# Carried along with the sockets: both are extra nodes placed next
			# to the mesh (see _sync_socket_nodes / _sync_occluder_node).
			scene_sockets = scene_sockets.duplicate()
			scene_sockets.append({"occluder": occluder})

		var scene_name := format_name(options, group["name"], file_path, group["index"])
		_save_mesh_scene(meshes, shapes, scene_sockets, scene_name, "%s:%s" % [file_path.get_file(), group["name"]], file_path, options, report, run)

	instance.free()


# --- Collision authored in the source ---------------------------------------

## Parses collision naming conventions and returns [base name, shape kind] —
## kind is "convex", "trimesh", "box", "sphere" or "capsule" — or ["", ""] for
## other names. Prefixes (Unreal style, optional _01 numbering): UCX_Name
## (convex), UBX_Name (box), USP_Name (sphere), UCP_Name (capsule). Suffixes:
## Name_col / Name-col / Name_colonly (trimesh), Name_convcol… (convex).
static func parse_collision_name(node_name: String) -> Array:
	var prefixed := RegEx.create_from_string("(?i)^(ucx|ubx|usp|ucp)_(.+?)(_\\d+)?$").search(node_name)
	if prefixed != null:
		var kind: String = {"ucx": "convex", "ubx": "box", "usp": "sphere", "ucp": "capsule"}[prefixed.get_string(1).to_lower()]
		return [prefixed.get_string(2), kind]
	var suffix := RegEx.create_from_string("(?i)^(.+?)[_\\-.](conv)?col(only)?(\\d*)$").search(node_name)
	if suffix != null:
		return [suffix.get_string(1), "convex" if not suffix.get_string(2).is_empty() else "trimesh"]
	return ["", ""]


## Splits a file's meshes into visual meshes and collision meshes. A mesh counts
## as collision only when its name follows a convention (see
## [method parse_collision_name]) and the mesh it belongs to exists in the file.
## Returns [visual: Array[MeshInstance3D], collision: Array of {"node", "base", "convex"}].
static func _split_collision_meshes(mesh_nodes: Array[MeshInstance3D], options: MeshToSceneOptions) -> Array:
	var visual: Array[MeshInstance3D] = []
	var collision: Array = []
	if not options.collision_from_source:
		return [mesh_nodes, collision]
	var names := {}
	for node in mesh_nodes:
		names[String(node.name)] = true
		names[split_lod_name(node.name)[0]] = true
	for node in mesh_nodes:
		var parsed := parse_collision_name(node.name)
		if not (parsed[0] as String).is_empty() and names.has(parsed[0]):
			collision.append({"node": node, "base": parsed[0], "kind": parsed[1]})
		else:
			visual.append(node)
	return [visual, collision]


## Fills [param authored][group index] with [shape, transform] pairs from the
## source: named collision meshes, CollisionShape3D nodes the importer attached
## to a mesh, and stand-alone bodies (e.g. from -colonly) matched to the mesh
## whose bounds they overlap most.
static func _collect_authored_collision(
	instance: Node,
	groups: Array[Dictionary],
	baked: Array,
	named: Array,
	authored: Array,
	file_path: String,
	report: MeshToSceneReport
) -> void:
	var group_of := {} # mesh node or group name -> group index
	for index in groups.size():
		group_of[groups[index]["name"]] = index
		for node in groups[index]["nodes"]:
			group_of[node] = index

	var used := {} # CollisionShape3D nodes already assigned
	for entry in named:
		var node: MeshInstance3D = entry["node"]
		var index: int = group_of.get(entry["base"], -1)
		if index < 0:
			for candidate in groups.size():
				if split_lod_name(groups[candidate]["name"])[0] == entry["base"]:
					index = candidate
		if index < 0:
			continue
		var own_shapes := node.find_children("*", "CollisionShape3D", true, false)
		if not own_shapes.is_empty():
			# The importer already turned the hint into shapes; use them as made.
			for shape_node: CollisionShape3D in own_shapes:
				used[shape_node] = true
				if shape_node.shape != null:
					authored[index].append(_shape_entry(shape_node.shape, _transform_relative_to(shape_node, instance)))
		else:
			var mesh := _bake_mesh(node.mesh, _transform_relative_to(node, instance))
			var kind: MeshToSceneOptions.CollisionType = {
				"trimesh": MeshToSceneOptions.CollisionType.TRIMESH,
				"convex": MeshToSceneOptions.CollisionType.CONVEX,
				"box": MeshToSceneOptions.CollisionType.BOX,
				"sphere": MeshToSceneOptions.CollisionType.SPHERE,
				"capsule": MeshToSceneOptions.CollisionType.CAPSULE,
			}[entry["kind"]]
			authored[index].append_array(generated_shapes(mesh, kind))

	for shape_node: CollisionShape3D in instance.find_children("*", "CollisionShape3D", true, false):
		if used.has(shape_node) or shape_node.shape == null:
			continue
		var xform := _transform_relative_to(shape_node, instance)
		var index := -1
		var ancestor := shape_node.get_parent()
		while ancestor != null and ancestor != instance:
			if group_of.has(ancestor):
				index = group_of[ancestor]
				break
			ancestor = ancestor.get_parent()
		if index < 0:
			index = _best_overlap(xform * shape_node.shape.get_debug_mesh().get_aabb(), baked)
		if index < 0:
			report.warnings.append("A collision shape in %s (%s) matches no mesh and was ignored." % [file_path.get_file(), shape_node.get_parent().name])
			continue
		authored[index].append(_shape_entry(shape_node.shape, xform))


## Index of the group whose LOD0 bounds overlap [param box] the most, or -1.
static func _best_overlap(box: AABB, baked: Array) -> int:
	if baked.size() == 1:
		return 0
	var best := -1
	var best_volume := 0.0
	for index in baked.size():
		var other: AABB = (baked[index][0] as Mesh).get_aabb()
		var overlap := box.intersection(other)
		var volume := overlap.get_volume() if overlap.has_volume() else 0.0
		if volume > best_volume:
			best_volume = volume
			best = index
	return best


## Fills [param sockets][group index] with {"name", "transform"} for every
## attachment point in the model: empties named SOCKET_Name (the prefix is
## dropped) and empties parented to a mesh. An empty belongs to the mesh it is
## parented to, otherwise to the mesh whose bounds contain it (or the nearest).
static func _collect_sockets(instance: Node, groups: Array[Dictionary], baked: Array, sockets: Array) -> void:
	var group_of := {}
	for index in groups.size():
		for node in groups[index]["nodes"]:
			group_of[node] = index
	var prefix := RegEx.create_from_string("(?i)^socket[_\\-.]?(.+)$")

	for node in instance.find_children("*", "Node3D", true, false):
		# Only plain empties: no meshes, bodies, skeletons, cameras or lights.
		if node.get_class() not in ["Node3D", "Marker3D"] or not node.find_children("*", "MeshInstance3D", true, false).is_empty():
			continue
		var named := prefix.search(node.name)
		var index := -1
		var ancestor := node.get_parent()
		while ancestor != null and ancestor != instance:
			if group_of.has(ancestor):
				index = group_of[ancestor]
				break
			ancestor = ancestor.get_parent()
		if named == null and index < 0:
			continue # an ordinary grouping node, not an attachment point
		var xform := _transform_relative_to(node, instance)
		if index < 0:
			index = _group_at(xform.origin, baked)
		if index < 0:
			continue
		var socket_name: String = named.get_string(1) if named != null else String(node.name)
		sockets[index].append({"name": socket_name, "transform": xform})


## Fills [param occluders][group index] with [occluder, transform] for every
## OccluderInstance3D the importer made from -occ / -occonly hints, matched to
## the mesh it is parented to or overlaps most. Several per mesh are merged.
static func _collect_authored_occluders(instance: Node, groups: Array[Dictionary], baked: Array, occluders: Array) -> void:
	var group_of := {}
	for index in groups.size():
		for node in groups[index]["nodes"]:
			group_of[node] = index
	for node: OccluderInstance3D in instance.find_children("*", "OccluderInstance3D", true, false):
		if node.occluder == null or node.occluder.get_vertices().is_empty():
			continue
		var xform := _transform_relative_to(node, instance)
		var vertices := node.occluder.get_vertices()
		for i in vertices.size():
			vertices[i] = xform * vertices[i]
		var index := -1
		var ancestor := node.get_parent()
		while ancestor != null and ancestor != instance:
			if group_of.has(ancestor):
				index = group_of[ancestor]
				break
			ancestor = ancestor.get_parent()
		if index < 0:
			var box := AABB(vertices[0], Vector3.ZERO)
			for vertex in vertices:
				box = box.expand(vertex)
			index = _best_overlap(box, baked)
		if index < 0:
			continue
		var indices := node.occluder.get_indices()
		var occluder := ArrayOccluder3D.new()
		if occluders[index] != null:
			# Merge with an occluder already found for this mesh.
			var previous: ArrayOccluder3D = occluders[index][0]
			var offset := previous.get_vertices().size()
			for i in indices.size():
				indices[i] += offset
			occluder.set_arrays(previous.get_vertices() + vertices, previous.get_indices() + indices)
		else:
			occluder.set_arrays(vertices, indices)
		occluders[index] = [occluder, Transform3D.IDENTITY]


## An occluder built from [param mesh]'s opaque triangles, or null when the
## mesh is too small (its two largest sides under [param min_size]), flat,
## sparse (fills under 30% of its bounds — trees, lamp posts, fences hide little
## for what they cost), or has nothing opaque. Heavy meshes are simplified
## first. See-through surfaces (any transparency or alpha scissor, or a custom
## shader) never occlude.
static func make_occluder(mesh: Mesh, min_size: float) -> ArrayOccluder3D:
	var box := mesh.get_aabb()
	var sides := [box.size.x, box.size.y, box.size.z]
	sides.sort()
	if sides[1] < min_size or _is_flat(box):
		return null
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var full_indices := PackedInt32Array() # unsimplified, to judge solidity
	for surface in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var material := mesh.surface_get_material(surface)
		if material != null and not (material is BaseMaterial3D and (material as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED):
			continue
		var arrays := mesh.surface_get_arrays(surface)
		var surface_vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var surface_indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(surface_vertices.size()))
		var offset := vertices.size()
		vertices.append_array(surface_vertices)
		for index in surface_indices:
			full_indices.append(index + offset)
		for index in _simplified_indices(arrays, surface_indices, 1500):
			indices.append(index + offset)
	if indices.is_empty() or solidity(vertices, full_indices, box) < 0.3:
		return null
	var occluder := ArrayOccluder3D.new()
	occluder.set_arrays(vertices, indices)
	return occluder


## How much of [param box] the triangles enclose (0…1): their signed volume,
## measured from the bottom centre of the box so an open bottom (common for
## level pieces) adds nothing, divided by the box volume.
static func solidity(vertices: PackedVector3Array, indices: PackedInt32Array, box: AABB) -> float:
	if box.get_volume() <= 0.0:
		return 0.0
	var origin := Vector3(box.get_center().x, box.position.y, box.get_center().z)
	var volume := 0.0
	for i in range(0, indices.size() - 2, 3):
		var a := vertices[indices[i]] - origin
		var b := vertices[indices[i + 1]] - origin
		var c := vertices[indices[i + 2]] - origin
		volume += a.dot(b.cross(c)) / 6.0
	return clampf(absf(volume) / box.get_volume(), 0.0, 1.0)


## The indices of a coarser version of a surface when it has more than
## [param max_indices]: the most detailed generated LOD that fits.
static func _simplified_indices(arrays: Array, indices: PackedInt32Array, max_indices: int) -> PackedInt32Array:
	if indices.size() <= max_indices or arrays[Mesh.ARRAY_NORMAL] == null:
		return indices
	var importer := ImporterMesh.new()
	importer.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays)
	importer.generate_lods(60.0, 25.0, [])
	var best := indices
	for lod in importer.get_surface_lod_count(0):
		var candidate := importer.get_surface_lod_indices(0, lod)
		if candidate.size() <= max_indices and candidate.size() >= 3:
			return candidate
		best = candidate
	return best


## Index of the group whose LOD0 bounds contain [param point] (the smallest if
## several do), else the one whose centre is nearest; -1 if there are none.
static func _group_at(point: Vector3, baked: Array) -> int:
	var best := -1
	var best_volume := INF
	for index in baked.size():
		var box: AABB = (baked[index][0] as Mesh).get_aabb().grow(0.01)
		if box.has_point(point) and box.get_volume() < best_volume:
			best_volume = box.get_volume()
			best = index
	if best >= 0:
		return best
	var best_distance := INF
	for index in baked.size():
		var distance := point.distance_to((baked[index][0] as Mesh).get_aabb().get_center())
		if distance < best_distance:
			best_distance = distance
			best = index
	return best


## [shape, transform] for a source shape at [param xform]. Polygon shapes get the
## transform baked into their points (so scaled sources stay correct); primitive
## shapes keep it on the node.
static func _shape_entry(shape: Shape3D, xform: Transform3D) -> Array:
	if shape is ConcavePolygonShape3D:
		var faces := (shape as ConcavePolygonShape3D).get_faces()
		for i in faces.size():
			faces[i] = xform * faces[i]
		var concave := ConcavePolygonShape3D.new()
		concave.set_faces(faces)
		return [concave, Transform3D.IDENTITY]
	if shape is ConvexPolygonShape3D:
		var points := (shape as ConvexPolygonShape3D).points
		for i in points.size():
			points[i] = xform * points[i]
		var convex := ConvexPolygonShape3D.new()
		convex.points = points
		return [convex, Transform3D.IDENTITY]
	return [shape.duplicate(), xform]


## Translation that moves [param box] so the pivot ends up where [param mode] wants it.
static func _pivot_offset(box: AABB, mode: MeshToSceneOptions.PivotMode) -> Vector3:
	match mode:
		MeshToSceneOptions.PivotMode.BOTTOM_CENTER:
			var center := box.get_center()
			return -Vector3(center.x, box.position.y, center.z)
		MeshToSceneOptions.PivotMode.CENTER:
			return -box.get_center()
	return Vector3.ZERO


## Groups the meshes of one file into the scenes they become: each plain mesh
## on its own, hand-made LODs (Name_LOD0, Name_LOD1...) together. Returns
## [{"name": base name, "index": position of the first mesh in the file,
## "nodes": Array of MeshInstance3D ordered LOD0 first}]. Shared by
## [method convert] and [method plan] so the two always agree.
static func _group_mesh_nodes(mesh_nodes: Array[MeshInstance3D], options: MeshToSceneOptions) -> Array[Dictionary]:
	var groups: Array[Dictionary] = []
	var group_by_base := {}
	for index in mesh_nodes.size():
		var mesh_node := mesh_nodes[index]
		if mesh_node.mesh == null:
			continue
		var base_name := String(mesh_node.name)
		var level := -1
		if options.handmade_lods:
			var parts := split_lod_name(base_name)
			base_name = parts[0]
			level = parts[1]
		if level >= 0 and group_by_base.has(base_name):
			group_by_base[base_name]["levels"][level] = mesh_node
			continue
		var group := {"name": base_name, "index": index, "levels": {maxi(level, 0): mesh_node}}
		groups.append(group)
		if level >= 0:
			group_by_base[base_name] = group

	for group in groups:
		var levels: Array = group["levels"].keys()
		levels.sort()
		var nodes: Array = []
		for level in levels:
			nodes.append(group["levels"][level])
		group["nodes"] = nodes
		group.erase("levels")
	return groups


## Works out what [method convert] would do with [param options] without
## writing anything, for a preview before converting. A coroutine like convert;
## it stops early and returns an empty Dictionary as soon as [param keep_going]
## (if valid) returns false, so a UI can drop outdated previews.
##
## Returns counts: "files", "no_mesh", "new", "update", "replace", "skip"
## (static scenes), "animated_new", "animated_kept", "animated_replace",
## "animated_skip", "conflicts" (existing scenes an animated file would not
## touch), "duplicates" (scenes more than one mesh maps to), and when a library
## is generated "library_new", "library_updated", "library_kept".
static func plan(options: MeshToSceneOptions, keep_going := Callable()) -> Dictionary:
	var result := {
		"files": 0, "no_mesh": 0, "new": 0, "update": 0, "replace": 0, "skip": 0,
		"animated_new": 0, "animated_kept": 0, "animated_replace": 0, "animated_skip": 0,
		"conflicts": 0, "duplicates": 0, "unchanged": 0,
		"library_new": 0, "library_updated": 0, "library_kept": 0,
	}
	if options.source_folder.is_empty() or not DirAccess.dir_exists_absolute(options.source_folder):
		return result
	var files := gather_files(options)
	result["files"] = files.size()
	var duplicated := format_duplicates(files)
	result["format_duplicates"] = duplicated.size()
	result["format_duplicate_examples"] = duplicated.slice(0, 3)

	var seen := {}
	var library_names: Array = [] # [item name, library path]
	var use_cache := _cache_applies(options)
	var cache := _load_cache(options)
	var fingerprint := _options_fingerprint(options)
	for file_path in files:
		await _yield_if_due()
		if keep_going.is_valid() and not keep_going.call():
			return {}
		if use_cache:
			var cached := _cached_scenes(cache, file_path, _file_key(file_path, fingerprint))
			if not cached.is_empty():
				for path in cached["static"] + cached["animated"]:
					seen[path] = true
					result["unchanged"] += 1
				for path in cached["static"]:
					library_names.append([(path as String).get_file().get_basename(), library_file_for(file_path, options)])
				continue
		var instance := _load_source(file_path)
		if instance == null:
			continue
		var mesh_nodes: Array[MeshInstance3D] = []
		_collect_mesh_instances(instance, mesh_nodes)
		if mesh_nodes.is_empty():
			result["no_mesh"] += 1
			instance.free()
			continue

		var animated := _has_skeleton(instance) or _has_animation_player(instance)
		if animated and options.animated_mode == MeshToSceneOptions.AnimatedMode.INHERITED_SCENE:
			var scene_name := format_name(options, file_path.get_file().get_basename(), file_path, 0)
			var path := _output_dir_for(file_path, options).path_join("%s.tscn" % scene_name)
			if seen.has(path):
				result["duplicates"] += 1
			else:
				seen[path] = true
				if not FileAccess.file_exists(path):
					result["animated_new"] += 1
				else:
					match options.existing_scenes:
						MeshToSceneOptions.ExistingScenes.SKIP:
							result["animated_skip"] += 1
						MeshToSceneOptions.ExistingScenes.REPLACE:
							result["animated_replace"] += 1
						_:
							if _inherits_from(path, file_path):
								result["animated_kept"] += 1
							else:
								result["conflicts"] += 1
			instance.free()
			continue

		for group in _group_mesh_nodes(_split_collision_meshes(mesh_nodes, options)[0], options):
			var scene_name := format_name(options, group["name"], file_path, group["index"])
			var path := _output_dir_for(file_path, options).path_join("%s.tscn" % scene_name)
			if seen.has(path):
				result["duplicates"] += 1
				continue
			seen[path] = true
			library_names.append([scene_name, library_file_for(file_path, options)])
			if not FileAccess.file_exists(path):
				result["new"] += 1
			else:
				match options.existing_scenes:
					MeshToSceneOptions.ExistingScenes.SKIP:
						result["skip"] += 1
					MeshToSceneOptions.ExistingScenes.REPLACE:
						result["replace"] += 1
					_:
						result["update"] += 1
		instance.free()

	if options.generate_mesh_library:
		var names_by_library := {}
		for entry in library_names:
			if not names_by_library.has(entry[1]):
				names_by_library[entry[1]] = []
			names_by_library[entry[1]].append(entry[0])
		for lib_path in names_by_library:
			var available := {}
			var existing_count := 0
			for item_name in _library_item_names(lib_path, cache):
				available[item_name] = available.get(item_name, 0) + 1
				existing_count += 1
			var updated := 0
			for item_name in names_by_library[lib_path]:
				if available.get(item_name, 0) > 0:
					available[item_name] -= 1
					updated += 1
				else:
					result["library_new"] += 1
			result["library_updated"] += updated
			result["library_kept"] += existing_count - updated
		result["libraries"] = names_by_library.size()
	return result


## Item names of the MeshLibrary at [param lib_path]: from the cache when the
## file has not changed since the converter saved it (loading a big library
## just to read names takes seconds), else by loading it.
static func _library_item_names(lib_path: String, cache: ConfigFile) -> PackedStringArray:
	if not FileAccess.file_exists(lib_path):
		return PackedStringArray()
	var section := "library:" + lib_path
	if cache.get_value(section, "stamp", "") == _file_stamp(lib_path):
		return cache.get_value(section, "names", PackedStringArray())
	var names: PackedStringArray = []
	var library := ResourceLoader.load(lib_path, "", ResourceLoader.CACHE_MODE_REUSE) as MeshLibrary
	if library != null:
		for id in library.get_item_list():
			names.append(library.get_item_name(id))
	return names


## Modification time and size of a file, read without loading it.
static func _file_stamp(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	return "%d:%d" % [FileAccess.get_modified_time(path), file.get_length()]


## The MeshLibrary file a scene from [param source_file] goes into: the
## configured one, or with [member MeshToSceneOptions.library_per_folder] one
## per source sub-folder (mesh_library_walls.tres, mesh_library_props_small.tres…).
static func library_file_for(source_file: String, options: MeshToSceneOptions) -> String:
	var main := options.library_path.path_join(options.library_file_name)
	if not options.library_per_folder or source_file.is_empty():
		return main
	var relative := _relative_path(source_file.get_base_dir(), options.source_folder)
	if relative.is_empty():
		return main
	var suffix := relative.replace("/", "_").validate_filename()
	return options.library_path.path_join("%s_%s.%s" % [options.library_file_name.get_basename(), suffix, options.library_file_name.get_extension()])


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
						"%s already exists and is not based on %s; it was left untouched. Set Output → Existing to Replace to overwrite it."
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
	else:
		report.new_scenes.append(out_path)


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
	# LOD generation needs normals (Godot 4.3's generate_lods indexes past the
	# end on meshes without them). Leave such meshes as they are rather than
	# inventing normals, which would change how they are lit.
	for surface in mesh.get_surface_count():
		if mesh.surface_get_arrays(surface)[Mesh.ARRAY_NORMAL] == null:
			return mesh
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
	shapes: Array,
	sockets: Array,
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
		report.scene_source_files[out_path] = source_file
		report.skipped_existing.append(out_path)
		return

	if options.external_meshes:
		if not _externalize_geometry(meshes, shapes, out_dir.path_join("meshes"), scene_name, report):
			return

	var root: Node = null
	var updated := false
	if existed and options.existing_scenes == MeshToSceneOptions.ExistingScenes.UPDATE:
		root = _load_for_update(out_path)
		if root != null and _update_scene_tree(root, meshes, shapes, sockets, options, out_path, report):
			updated = true
		else:
			if root != null:
				root.free()
				root = null
			report.warnings.append("%s has no mesh node to update; it was rebuilt." % out_path)

	if root == null:
		root = _build_scene_tree(meshes, scene_name, shapes, sockets, options)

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
	report.scene_source_files[out_path] = source_file
	if updated:
		report.updated.append(out_path)
	elif existed:
		report.overwritten.append(out_path)
	else:
		report.new_scenes.append(out_path)


## Saves [param meshes] (LOD0 first) and the shapes in [param shapes] as binary
## files in [param folder] — Name.res, Name_lod1.res…, Name_shape.res,
## Name_shape2.res… — and swaps in the saved resources, so the scene and the
## library reference them instead of embedding copies. Saving over an existing
## file keeps its uid, and re-loading with CACHE_MODE_REPLACE updates a copy
## the editor already uses in place. Returns false on a save error.
static func _externalize_geometry(meshes: Array[Mesh], shapes: Array, folder: String, scene_name: String, report: MeshToSceneReport) -> bool:
	var dir_error := _ensure_dir(folder)
	if dir_error != OK:
		report.errors.append("Could not create folder %s (error %d)" % [folder, dir_error])
		return false
	for i in meshes.size():
		var path := folder.path_join("%s%s.res" % [scene_name, "" if i == 0 else "_lod%d" % i])
		var saved := _save_external(meshes[i], path, report)
		if saved == null:
			return false
		meshes[i] = saved
	for i in shapes.size():
		var path := folder.path_join("%s_shape%s.res" % [scene_name, "" if i == 0 else str(i + 1)])
		var saved := _save_external(shapes[i][0], path, report)
		if saved == null:
			return false
		shapes[i][0] = saved
	return true


static func _save_external(resource: Resource, path: String, report: MeshToSceneReport) -> Resource:
	var error := ResourceSaver.save(resource, path, ResourceSaver.FLAG_COMPRESS)
	if error != OK:
		report.errors.append("Could not save %s (error %d)" % [path, error])
		return null
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)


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
	shapes: Array,
	sockets: Array,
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

	if root.get_class() != _root_class(options):
		report.kept_root_type.append(path)

	_sync_collision_nodes(root, mesh_node, shapes, options)
	_sync_socket_nodes(root, mesh_node, sockets)
	return true


## Creates, updates or removes the generated OccluderInstance3D (role "occluder").
static func _sync_occluder_node(root: Node, parent: Node, occluder: Variant) -> void:
	var node := _find_role(root, "occluder") as OccluderInstance3D
	if occluder == null:
		if node != null:
			node.get_parent().remove_child(node)
			node.free()
		return
	if node == null:
		node = OccluderInstance3D.new()
		node.name = "Occluder"
		node.set_meta(META, "occluder")
		parent.add_child(node)
		node.owner = root
	node.occluder = occluder[0]
	node.transform = occluder[1]


## Class name of the root node [member MeshToSceneOptions.scene_root] asks for.
static func _root_class(options: MeshToSceneOptions) -> String:
	return ["MeshInstance3D", "StaticBody3D", "RigidBody3D", "AnimatableBody3D", "Area3D"][options.scene_root]


## Creates, updates or removes the Marker3D attachment points (roles
## "socket:Name") to match [param sockets]. They sit next to the mesh, or under
## it when it is the scene root.
static func _sync_socket_nodes(root: Node, mesh_node: MeshInstance3D, sockets: Array) -> void:
	var parent: Node = mesh_node if mesh_node == root else mesh_node.get_parent()
	var wanted := {}
	var occluder: Variant = null
	for socket in sockets:
		if socket.has("occluder"):
			occluder = socket["occluder"]
	_sync_occluder_node(root, parent, occluder)
	for socket in sockets:
		if socket.has("occluder"):
			continue
		var role := "socket:" + String(socket["name"])
		wanted[role] = true
		var marker := _find_role(root, role) as Marker3D
		if marker == null:
			marker = Marker3D.new()
			marker.name = socket["name"]
			marker.set_meta(META, role)
			parent.add_child(marker)
			marker.owner = root
		marker.transform = socket["transform"]
	# Remove markers whose socket is gone from the model.
	for node in root.find_children("*", "Marker3D", true, false):
		var role: String = node.get_meta(META, "")
		if node.owner == root and role.begins_with("socket:") and not wanted.has(role):
			node.get_parent().remove_child(node)
			node.free()


## Role of the [param index]-th collision shape node: "collision", "collision_1"...
static func _collision_role(index: int) -> String:
	return ROLE_COLLISION if index == 0 else "%s_%d" % [ROLE_COLLISION, index]


## Creates, updates or removes the generated StaticBody3D and its collision
## shapes so they match [param shapes] ([shape, transform] pairs), and applies
## the collision layers. The body goes under the mesh unless the root is a body.
static func _sync_collision_nodes(root: Node, mesh_node: MeshInstance3D, shapes: Array, options: MeshToSceneOptions) -> void:
	var body := _find_role(root, ROLE_BODY) as CollisionObject3D
	if not shapes.is_empty() and body == null:
		if root is CollisionObject3D:
			body = root
		else:
			body = StaticBody3D.new()
			body.name = "StaticBody3D"
			mesh_node.add_child(body)
			body.owner = root
		body.set_meta(META, ROLE_BODY)

	for index in shapes.size():
		var role := _collision_role(index)
		var node := _find_role(root, role) as CollisionShape3D
		if node == null:
			node = CollisionShape3D.new()
			node.name = "CollisionShape3D" if index == 0 else "CollisionShape3D%d" % (index + 1)
			node.set_meta(META, role)
			body.add_child(node)
			node.owner = root
		node.shape = shapes[index][0]
		node.transform = shapes[index][1]

	# Drop shapes left over from a run that had more of them.
	var index := shapes.size()
	while true:
		var stale := _find_role(root, _collision_role(index))
		if stale == null:
			break
		stale.get_parent().remove_child(stale)
		stale.free()
		index += 1

	if body != null and body != root and body.get_child_count() == 0:
		body.get_parent().remove_child(body)
		body.free()
		body = null
	if body != null:
		body.collision_layer = options.collision_layer
		body.collision_mask = options.collision_mask
		_apply_physics_material(body, options)


## Sets (or clears) the physics material override on bodies that have one.
static func _apply_physics_material(body: CollisionObject3D, options: MeshToSceneOptions) -> void:
	if not "physics_material_override" in body:
		return
	var material: PhysicsMaterial = null
	if not options.physics_material_path.is_empty():
		material = load(options.physics_material_path) as PhysicsMaterial
	body.set("physics_material_override", material)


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
	if root is CollisionObject3D:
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
	shapes: Array,
	sockets: Array,
	options: MeshToSceneOptions
) -> Node3D:
	var root: Node3D
	var primary := MeshInstance3D.new()
	primary.mesh = meshes[0]
	primary.set_meta(META, ROLE_MESH)

	# The mesh geometry is already baked into world orientation, so every node
	# below keeps an identity transform.
	if options.scene_root == MeshToSceneOptions.SceneRoot.MESH_INSTANCE:
		primary.name = scene_name
		root = primary
	else:
		root = _new_body(scene_name, options)
		primary.name = "MeshInstance3D"
		root.add_child(primary)

	_sync_lod_nodes(root, primary, meshes, options)
	_sync_collision_nodes(root, primary, shapes, options)
	_sync_socket_nodes(root, primary, sockets)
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


## A new root body of the type [member MeshToSceneOptions.scene_root] asks for.
static func _new_body(node_name: String, options: MeshToSceneOptions) -> CollisionObject3D:
	var body: CollisionObject3D
	match options.scene_root:
		MeshToSceneOptions.SceneRoot.RIGID_BODY:
			body = RigidBody3D.new()
		MeshToSceneOptions.SceneRoot.ANIMATABLE_BODY:
			body = AnimatableBody3D.new()
		MeshToSceneOptions.SceneRoot.AREA:
			body = Area3D.new()
		_:
			body = StaticBody3D.new()
	body.name = node_name
	body.collision_layer = options.collision_layer
	body.collision_mask = options.collision_mask
	body.set_meta(META, ROLE_BODY)
	_apply_physics_material(body, options)
	return body


static func _set_owner_recursive(node: Node, owner: Node) -> void:
	for child in node.get_children():
		child.owner = owner
		_set_owner_recursive(child, owner)


## Collision for [param mesh] as [shape, transform] pairs. Primitive shapes are
## fitted to the mesh bounds; MULTI_CONVEX splits the mesh into several hulls.
static func generated_shapes(mesh: Mesh, type: MeshToSceneOptions.CollisionType) -> Array:
	var box := mesh.get_aabb()
	var size := box.size.max(Vector3.ONE * 0.001)
	var at_center := Transform3D(Basis(), box.get_center())
	match type:
		MeshToSceneOptions.CollisionType.CONVEX:
			return [[mesh.create_convex_shape(), Transform3D.IDENTITY]]
		MeshToSceneOptions.CollisionType.BOX:
			var shape := BoxShape3D.new()
			shape.size = size
			return [[shape, at_center]]
		MeshToSceneOptions.CollisionType.SPHERE:
			var shape := SphereShape3D.new()
			shape.radius = maxf(size.x, maxf(size.y, size.z)) / 2.0
			return [[shape, at_center]]
		MeshToSceneOptions.CollisionType.CAPSULE:
			var shape := CapsuleShape3D.new()
			shape.radius = maxf(size.x, size.z) / 2.0
			shape.height = maxf(size.y, shape.radius * 2.0)
			return [[shape, at_center]]
		MeshToSceneOptions.CollisionType.CYLINDER:
			var shape := CylinderShape3D.new()
			shape.radius = maxf(size.x, size.z) / 2.0
			shape.height = size.y
			return [[shape, at_center]]
		MeshToSceneOptions.CollisionType.MULTI_CONVEX:
			return _convex_decomposition(mesh)
	return [[mesh.create_trimesh_shape(), Transform3D.IDENTITY]]


## Splits [param mesh] into up to 16 convex hulls with Godot's decomposition.
static func _convex_decomposition(mesh: Mesh) -> Array:
	var helper := MeshInstance3D.new()
	helper.mesh = mesh
	var settings := MeshConvexDecompositionSettings.new()
	settings.max_convex_hulls = 16
	helper.create_multiple_convex_collisions(settings)
	var result := []
	for shape_node: CollisionShape3D in helper.find_children("*", "CollisionShape3D", true, false):
		if shape_node.shape != null:
			result.append([shape_node.shape, _transform_relative_to(shape_node, helper)])
	helper.free()
	if result.is_empty():
		result.append([mesh.create_convex_shape(), Transform3D.IDENTITY])
	return result


## A RigidBody3D cannot use concave (trimesh) shapes; swap them for convex hulls
## of the same geometry and say so once per run.
static func _make_shapes_convex(shapes: Array, report: MeshToSceneReport, run: _RunState) -> void:
	for entry in shapes:
		if entry[0] is ConcavePolygonShape3D:
			var convex := ConvexPolygonShape3D.new()
			convex.points = (entry[0] as ConcavePolygonShape3D).get_faces()
			entry[0] = convex
			if not run.warned_rigid_concave:
				run.warned_rigid_concave = true
				report.warnings.append("RigidBody3D roots cannot use trimesh collision; convex hulls were used instead (pick Box, Capsule… or Multi-convex for a closer fit).")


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
		if options.material_mode == MeshToSceneOptions.MaterialMode.SHARED_FOLDER:
			_check_material_clash(material, material_name, source_file, report, run)
		var resolved := _resolve_material(material, material_name, options, report, run)
		if resolved != material:
			mesh.surface_set_material(surface, resolved)


## Warns (once per name) when two different source materials share a name in
## one run, since they would end up as the same shared file.
static func _check_material_clash(material: Material, material_name: String, source_file: String, report: MeshToSceneReport, run: _RunState) -> void:
	var fingerprint := _material_fingerprint(material)
	if not run.material_sources.has(material_name):
		run.material_sources[material_name] = [fingerprint, source_file]
		return
	var first: Array = run.material_sources[material_name]
	if first[0] == fingerprint or run.material_clashes.has(material_name):
		return
	run.material_clashes[material_name] = true
	report.warnings.append(
		"Materials named \"%s\" differ between %s and %s, but share one file in the materials folder, so both use the first. Rename one of them in the source, or swap it with a material map."
		% [material_name, (first[1] as String).get_file(), source_file.get_file()]
	)


## What makes two materials look different: type, colour, transparency and the
## albedo texture's contents (not its path — two kits often ship the same atlas).
static func _material_fingerprint(material: Material) -> String:
	if not material is BaseMaterial3D:
		return "%s:%s" % [material.get_class(), material.resource_path]
	var base := material as BaseMaterial3D
	var texture := ""
	if base.albedo_texture != null:
		var path := base.albedo_texture.resource_path
		texture = FileAccess.get_md5(path) if FileAccess.file_exists(path) else path
		if texture.is_empty():
			texture = str(base.albedo_texture.get_size())
	return "%s|%s|%d|%s" % [base.get_class(), base.albedo_color.to_html(), base.transparency, texture]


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
		var instance := _load_source(file_path)
		if instance == null:
			continue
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
	lib_path: String,
	options: MeshToSceneOptions,
	report: MeshToSceneReport,
	all_boxes: Array[AABB],
	all_names: PackedStringArray,
	progress := Callable()
) -> PackedStringArray:
	var library := _load_existing_library(lib_path, report)
	# Item id -> [uid, path] of the scene it was made from, so GridMap cells
	# can be swapped for the full scenes (see MeshToSceneGridScenes).
	var item_scenes: Dictionary = library.get_meta(SCENES_META, {}).duplicate()
	# Item id -> key of the scene file and library settings it was built from.
	var item_keys: Dictionary = library.get_meta(KEYS_META, {}).duplicate()
	var library_key := var_to_str([
		options.library_previews, options.preview_size, options.library_navigation,
		options.navigation_agent_height, options.navigation_max_climb, options.library_shadows,
		ProjectSettings.get_setting("navigation/3d/default_cell_size", 0.25),
		ProjectSettings.get_setting("navigation/3d/default_cell_height", 0.25), CACHE_VERSION,
	]).md5_text()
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
	var updated_here := 0
	# Resources the library items used before this run. A GridMap in an open
	# scene rebuilds its octants a frame after the library changes; freeing the
	# old meshes right away would leave it drawing freed meshes until then.
	var retired: Array[Resource] = []

	var total := scene_paths.size()
	for n in total:
		var path := scene_paths[n]
		if progress.is_valid():
			progress.call(n, total, "Building MeshLibrary %d/%d" % [n + 1, total])
		await _yield_if_due()

		# Unchanged scene and library settings: the item is already right, so
		# skip loading the scene (the slow part on big kits).
		var scene_key := "%s|%s" % [FileAccess.get_md5(path), library_key]
		var guess_name := path.get_file().get_basename()
		var known: Array = ids_by_name.get(guess_name, [])
		if not known.is_empty() and item_keys.get(known[0], "") == scene_key and library.get_item_mesh(known[0]) != null:
			var kept_id: int = known.pop_front()
			report.library_updated += 1
			updated_here += 1
			all_boxes.append(library.get_item_mesh_transform(kept_id) * library.get_item_mesh(kept_id).get_aabb())
			all_names.append(guess_name)
			continue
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
			updated_here += 1
			retired.append(library.get_item_mesh(id))
			retired.append(library.get_item_navigation_mesh(id))
			retired.append(library.get_item_preview(id))

		# Geometry is baked at identity in the scenes, but transforms are read
		# relative to the root so the library stays correct regardless.
		library.set_item_mesh(id, mesh_node.mesh)
		library.set_item_mesh_transform(id, _transform_relative_to(mesh_node, root))
		var scene_uid := ResourceLoader.get_resource_uid(path)
		item_scenes[id] = [ResourceUID.id_to_text(scene_uid) if scene_uid != ResourceUID.INVALID_ID else "", path]
		item_keys[id] = scene_key
		var item_box := _transform_relative_to(mesh_node, root) * mesh_node.mesh.get_aabb()
		if library.has_method("set_item_mesh_cast_shadow"):
			var casts := options.library_shadows == MeshToSceneOptions.LibraryShadows.ALL \
				or (options.library_shadows == MeshToSceneOptions.LibraryShadows.NOT_FLAT and not _is_flat(item_box))
			library.call("set_item_mesh_cast_shadow", id, RenderingServer.SHADOW_CASTING_SETTING_ON if casts else RenderingServer.SHADOW_CASTING_SETTING_OFF)

		var item_shapes := []
		for shape_node in _owned_collision_shapes(root):
			if shape_node.shape != null:
				item_shapes.append_array([shape_node.shape, _transform_relative_to(shape_node, root)])
		library.set_item_shapes(id, item_shapes)

		if options.library_navigation:
			var navigation := _bake_navigation(mesh_node.mesh, options)
			library.set_item_navigation_mesh(id, navigation)
			library.set_item_navigation_mesh_transform(id, Transform3D.IDENTITY)
			if navigation != null:
				report.navigation_baked += 1
		all_boxes.append(item_box)
		all_names.append(item_name)

		preview_ids.append(id)
		preview_meshes.append(mesh_node.mesh)
		root.free()

	report.library_kept += previous_count - updated_here
	library.set_meta(SCENES_META, item_scenes)
	library.set_meta(KEYS_META, item_keys)

	if options.library_previews and not preview_meshes.is_empty():
		# In batches, so the editor keeps drawing (and shows progress) while a
		# big kit's thumbnails render.
		const BATCH := 32
		for start in range(0, preview_meshes.size(), BATCH):
			if progress.is_valid():
				progress.call(start, preview_meshes.size(), "Rendering previews %d/%d" % [start, preview_meshes.size()])
			await _yield_frame()
			var batch := preview_meshes.slice(start, start + BATCH)
			var previews := _make_previews(batch, options.preview_size)
			if previews.is_empty():
				report.warnings.append("MeshLibrary previews were skipped: they need the editor with a renderer (not --headless).")
				break
			for i in batch.size():
				var texture := _compress_preview(previews[i])
				if texture != null:
					library.set_item_preview(preview_ids[start + i], texture)

	var dir_error := _ensure_dir(lib_path.get_base_dir())
	if dir_error != OK:
		report.errors.append("Could not create MeshLibrary folder %s (error %d)" % [lib_path.get_base_dir(), dir_error])
		return PackedStringArray()

	var save_error := ResourceSaver.save(library, lib_path)
	if save_error != OK:
		report.errors.append("Could not save MeshLibrary %s (error %d)" % [lib_path, save_error])
		return PackedStringArray()

	if report.library_path.is_empty():
		report.library_path = lib_path
	report.library_paths.append(lib_path)

	# Let GridMaps that use the library rebuild before the old meshes go away.
	await _yield_frame()
	await _yield_frame()
	retired.clear()

	var item_names: PackedStringArray = []
	for id in library.get_item_list():
		item_names.append(library.get_item_name(id))
	return item_names


## Every CollisionShape3D in [param root]'s own scene: the generated ones, or
## for scenes from version 1.0 all of them.
static func _owned_collision_shapes(root: Node) -> Array[CollisionShape3D]:
	var result: Array[CollisionShape3D] = []
	for node in root.find_children("*", "CollisionShape3D", true, false):
		if node.owner == root:
			result.append(node)
	return result


## Bakes a navigation mesh over [param mesh] for a GridMap item. The agent
## radius is 0 so neighbouring tiles' navigation meets at their shared edges;
## cell size and height follow the project's navigation defaults.
static func _bake_navigation(mesh: Mesh, options: MeshToSceneOptions) -> NavigationMesh:
	var navigation := NavigationMesh.new()
	navigation.cell_size = ProjectSettings.get_setting("navigation/3d/default_cell_size", 0.25)
	navigation.cell_height = ProjectSettings.get_setting("navigation/3d/default_cell_height", 0.25)
	navigation.agent_radius = 0.0
	navigation.agent_height = options.navigation_agent_height
	navigation.agent_max_climb = options.navigation_max_climb
	var source := NavigationMeshSourceGeometryData3D.new()
	source.add_mesh(mesh, Transform3D.IDENTITY)
	NavigationServer3D.bake_from_source_geometry_data(navigation, source)
	return navigation if navigation.get_polygon_count() > 0 else null


## Suggests GridMap cell settings from the library items' bounds: the most
## common footprint as Cell Size, and whether Center X/Z and Center Y should be
## off (pivots at a corner / on the floor), and — when [param navigation_cell]
## (the project's navigation cell size) is given — whether it is too coarse for
## pieces this size. Empty when there is nothing to say.
static func grid_hint(boxes: Array[AABB], navigation_cell := 0.0, names := PackedStringArray()) -> String:
	# A tile kit has one footprint its big pieces share. Use the larger
	# horizontal side, so a 4 x 0.35 m wall and a 4 x 4 m floor both say "4 m",
	# and weigh each size by its area, so a crowd of small props (signs, cups)
	# does not outvote the floor tiles.
	var footprints := {}
	var corner := 0
	var centered := 0
	var on_floor := 0
	for box in boxes:
		var side := maxf(box.size.x, box.size.z)
		if side >= 0.2:
			var key := snappedf(side, 0.05)
			footprints[key] = footprints.get(key, 0.0) + side * side
		var center := box.get_center()
		if absf(center.x) < 0.05 and absf(center.z) < 0.05:
			centered += 1
		elif absf(box.position.x) < 0.01 and absf(box.position.z) < 0.01:
			corner += 1
		if absf(box.position.y) < 0.01:
			on_floor += 1
	if footprints.is_empty():
		return ""
	var cell: float = _most_common(footprints)
	var total := 0.0
	for key in footprints:
		total += footprints[key]
	# Props, weapons, characters: no dominant footprint, so no grid advice.
	if footprints[cell] < 0.35 * total:
		return ""
	var size := format_number(cell)
	var hint := "GridMap: most pieces are %s m across → Cell Size (%s, %s, %s)" % [size, size, size, size]
	if corner > centered:
		hint += "; pivots sit at a corner → turn Cell → Center X and Center Z off (or set Scene → Pivot to Center bottom)"
	if on_floor * 2 > boxes.size():
		hint += "; pieces stand on y = 0 → turn Cell → Center Y off"
	var oversized: PackedStringArray = []
	for i in boxes.size():
		if maxf(boxes[i].size.x, boxes[i].size.z) > cell * 1.05:
			oversized.append(names[i] if i < names.size() else "#%d" % i)
	if not oversized.is_empty():
		var listed := ", ".join(oversized.slice(0, 5)) + (" and %d more" % (oversized.size() - 5) if oversized.size() > 5 else "")
		hint += ". %d piece(s) are larger than one cell and will overlap their neighbours: %s" % [oversized.size(), listed]
	if navigation_cell > 0.0 and navigation_cell > cell / 8.0:
		var suggested := format_number(snappedf(cell / 20.0, 0.01))
		hint += ". Navigation cells of %s m are coarse for %s m pieces: set Project Settings → Navigation → 3D → Default Cell Size and Default Cell Height to about %s and re-convert" % [
			format_number(navigation_cell), size, suggested]
	return hint + "."


## Flat pieces (floors, roads) are much thinner than they are wide.
static func _is_flat(box: AABB) -> bool:
	return box.size.y < 0.1 * maxf(box.size.x, box.size.z)


## "1", "0.5", "2.25" — at most two decimals, no trailing zeros.
static func format_number(value: float) -> String:
	var text := "%.2f" % value
	return text.rstrip("0").rstrip(".")


static func _most_common(counts: Dictionary) -> Variant:
	var best: Variant = null
	for key in counts:
		if best == null or counts[key] > counts[best]:
			best = key
	return best


## Returns the MeshLibrary already saved at [param path], or a new one if there is none.
static func _load_existing_library(path: String, report: MeshToSceneReport) -> MeshLibrary:
	if not FileAccess.file_exists(path):
		return MeshLibrary.new()
	# REUSE, not REPLACE: if a GridMap in an open scene uses this library we must
	# edit that very instance through the MeshLibrary API, so the GridMap gets
	# "changed" and rebuilds. Replacing it underneath leaves the GridMap drawing
	# meshes that were already freed.
	var existing := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE)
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
