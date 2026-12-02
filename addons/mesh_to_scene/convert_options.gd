@tool
class_name MeshToSceneOptions
extends Resource

## Every setting for one batch conversion run.
##
## The dock UI fills this in from its controls and passes it to
## [MeshToSceneConverter.convert]. Keeping the settings in one object keeps the
## converter free of any UI dependencies, so it can be unit-tested on its own.
## Saved as a .tres it is a preset: the dock can load and save it, so a team
## re-runs a kit with exactly the same settings.

enum CollisionType {
	TRIMESH, ## Exact concave shape following the mesh geometry. Best for static level pieces.
	CONVEX, ## Simplified convex hull. Cheaper, but ignores holes and concave detail.
	BOX, ## Box fitted to the mesh bounds. Cheapest; good for crates, walls, blocks.
	SPHERE, ## Sphere fitted to the mesh bounds. Good for rocks, balls, bushes.
	CAPSULE, ## Upright capsule fitted to the mesh bounds. Good for barrels, posts, trees.
	CYLINDER, ## Upright cylinder fitted to the mesh bounds. Good for pillars, columns.
	MULTI_CONVEX, ## Several convex hulls (convex decomposition). Close to the shape, still fast for moving bodies.
}

enum SceneRoot {
	MESH_INSTANCE, ## Root is a MeshInstance3D; collision (if any) is a nested StaticBody3D.
	STATIC_BODY, ## Root is a StaticBody3D; the mesh and collision are its children.
	RIGID_BODY, ## Root is a RigidBody3D (physics-driven prop). Concave collision becomes convex.
	ANIMATABLE_BODY, ## Root is an AnimatableBody3D (moved by code/animation: doors, platforms).
	AREA, ## Root is an Area3D (trigger zone, pickup) with the mesh and shapes as children.
}

enum LibraryShadows {
	ALL, ## Every item casts shadows.
	NONE, ## No item casts shadows.
	NOT_FLAT, ## Flat pieces (floors, roads) do not cast shadows; everything else does.
}

enum MaterialMode {
	KEEP_EMBEDDED, ## Each scene carries its own copy of the source materials.
	SHARED_FOLDER, ## Materials live as .tres files in one folder, shared by name.
}

enum AnimatedMode {
	BAKE_STATIC, ## Treat animated files like any other: one static scene per mesh.
	INHERITED_SCENE, ## One inherited scene per file, keeping skeleton and animations.
}

enum ExistingScenes {
	UPDATE, ## Refresh the generated mesh/collision nodes, keep everything the user added.
	REPLACE, ## Rebuild the scene from scratch, discarding manual edits.
	SKIP, ## Leave existing scenes untouched; only create missing ones.
}

enum PivotMode {
	KEEP, ## Keep the pivot where the model has it.
	BOTTOM_CENTER, ## Centre on X/Z, bottom at Y = 0 — sits on a GridMap floor.
	CENTER, ## Centre of the bounding box.
}

enum OutputLayout {
	MIRROR, ## Recreate the source sub-folder structure under the output folder.
	FLATTEN, ## Save every generated scene directly in the output folder.
}

## Folder (res:// path) to scan for mesh files. Required.
@export var source_folder: String = ""

## Scan sub-folders of [member source_folder] as well.
@export var recursive: bool = true

## File extensions (lower-case, no dot) to include while scanning.
@export var extensions: PackedStringArray = ["fbx", "glb", "gltf"]

## Name of each generated scene (and MeshLibrary item). Tokens: {name} mesh node
## name, {file} source file name without extension, {folder} source file's
## folder name, {index} position of the mesh in its file (0-based).
@export var name_template: String = "{name}"

## Generate level-of-detail versions of every mesh (like Godot's importer does).
## Baking the import transform drops the importer's own LODs, so this rebuilds them.
@export var generate_lods: bool = true

## Group meshes named Name_LOD0, Name_LOD1... (same file) into one scene "Name"
## whose LOD nodes switch with visibility ranges.
@export var handmade_lods: bool = false

## Camera distances (meters) at which hand-made LODs switch: LOD0 -> LOD1 at the
## first value, LOD1 -> LOD2 at the second, and so on. Missing values double the last.
@export var lod_distances: PackedFloat32Array = [20.0, 50.0, 100.0]

## How files with a Skeleton3D or an AnimationPlayer are converted. With
## INHERITED_SCENE each such file becomes one scene that inherits the imported
## model (like Scene > New Inherited Scene), named with the name template where
## {name} is the file name. It keeps the skeleton, skin and AnimationPlayer, and
## follows re-imports automatically. Collision, LOD, material and MeshLibrary
## options do not apply to these scenes.
@export var animated_mode: AnimatedMode = AnimatedMode.BAKE_STATIC

## How materials are stored, see [enum MaterialMode].
@export var material_mode: MaterialMode = MaterialMode.KEEP_EMBEDDED

## Folder (res:// path) for shared materials when [member material_mode] is
## SHARED_FOLDER. A material named "Stone" is stored as Stone.tres; an existing
## file is reused as is, so edits made to it are kept.
@export var materials_folder: String = ""

## Optional [MeshToSceneMaterialMap] (res:// path) that replaces source materials
## by name. It takes priority over the shared folder.
@export var material_map_path: String = ""

## Whether to generate collision for each mesh.
@export var add_collision: bool = false

## Which kind of collision shape to build when [member add_collision] is true.
@export var collision_type: CollisionType = CollisionType.TRIMESH

## Use collision authored in the source: shapes Godot's importer made from
## -col/-colonly/-convcol hints (or glTF physics), and meshes named UCX_Name or
## Name_col next to a mesh Name. Such meshes do not become scenes; their
## collision replaces the generated one for that mesh.
@export var collision_from_source: bool = true

## Where each scene's origin goes. Changing it on a re-run moves the geometry
## of already placed instances.
@export var pivot: PivotMode = PivotMode.KEEP

## Optional PhysicsMaterial (res:// path) set on the generated body (friction,
## bounce). Not used by Area3D roots.
@export var physics_material_path: String = ""

## Add an OccluderInstance3D to big solid pieces (walls, buildings), so Godot's
## occlusion culling skips what they hide. Built from the piece's opaque
## geometry (simplified when heavy); flat and see-through parts are left out.
## Occluders authored in the model (-occ / -occonly import hints) are kept too.
@export var occluders: bool = false

## Smallest piece that gets a generated occluder: its two largest sides must
## both be at least this long, in meters.
@export var occluder_min_size: float = 1.0

## Keep attachment points from the model as Marker3D nodes: empties named
## SOCKET_Name, and empties parented to a mesh.
@export var keep_sockets: bool = true

## Physics layers the generated StaticBody3D is on (bitmask, layer 1 = bit 0).
@export var collision_layer: int = 1

## Physics layers the generated StaticBody3D scans (bitmask).
@export var collision_mask: int = 1

## Node layout of each generated scene.
@export var scene_root: SceneRoot = SceneRoot.MESH_INSTANCE

## Folder (res:// path) where generated scenes are saved. Required.
@export var output_folder: String = ""

## How generated scenes are laid out under [member output_folder].
@export var output_layout: OutputLayout = OutputLayout.MIRROR

## What to do when a scene with the same path already exists.
@export var existing_scenes: ExistingScenes = ExistingScenes.UPDATE

## Save each scene's geometry — meshes, hand-made LOD meshes and collision
## shapes — as binary .res files in a "meshes" folder next to the scene, instead
## of inside the .tscn. Scenes and the MeshLibrary then reference those files.
@export var external_meshes: bool = false

## In Update mode, skip source files that have not changed since the last run
## (same file, same import settings, same options) and whose scenes still exist.
@export var skip_unchanged: bool = true

## Re-convert automatically when files in the source folder are re-imported.
## Only used for presets saved in the project.
@export var auto_update: bool = false

## Whether to build a MeshLibrary from every converted mesh.
@export var generate_mesh_library: bool = false

## Folder (res:// path) where the MeshLibrary is saved.
@export var library_path: String = ""

## File name (including the .tres extension) of the MeshLibrary.
@export var library_file_name: String = "mesh_library.tres"

## Render a thumbnail for every MeshLibrary item (needs the editor with a renderer).
@export var library_previews: bool = true

## Bake a navigation mesh for every MeshLibrary item, so GridMap floors are
## walkable. Items keep a hand-made navigation mesh when this is off.
@export var library_navigation: bool = false

## Height of the agents that walk the baked navigation, in meters. Lower it for
## miniature kits: anything lower than this overhead (a lamp arm, a doorway)
## blocks the way.
@export var navigation_agent_height: float = 1.5

## Highest step the agents climb, in meters.
@export var navigation_max_climb: float = 0.25

## Build one MeshLibrary per source sub-folder (e.g. mesh_library_walls.tres)
## instead of one for everything.
@export var library_per_folder: bool = false

## Which MeshLibrary items cast shadows.
@export var library_shadows: LibraryShadows = LibraryShadows.ALL

## Thumbnail size in pixels.
@export var preview_size: int = 128


## Returns a non-empty error string if the options are not usable, or "" if valid.
func validate() -> String:
	if source_folder.is_empty():
		return "Source folder is required."
	if not DirAccess.dir_exists_absolute(source_folder):
		return "Source folder does not exist: %s" % source_folder
	if output_folder.is_empty():
		return "Output folder is required."
	if extensions.is_empty():
		return "Select at least one file type to scan."
	if material_mode == MaterialMode.SHARED_FOLDER and materials_folder.is_empty():
		return "Materials folder is required when materials are shared."
	if not material_map_path.is_empty() and not ResourceLoader.exists(material_map_path):
		return "Material map not found: %s" % material_map_path
	if not physics_material_path.is_empty() and not ResourceLoader.exists(physics_material_path):
		return "Physics material not found: %s" % physics_material_path
	if generate_mesh_library:
		if library_path.is_empty():
			return "MeshLibrary path is required when 'Generate MeshLibrary' is on."
		if library_file_name.is_empty():
			return "MeshLibrary file name is required."
	return ""
