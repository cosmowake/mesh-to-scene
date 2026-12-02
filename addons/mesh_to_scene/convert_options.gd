@tool
class_name MeshToSceneOptions
extends RefCounted

## Plain data object holding every setting for one batch conversion run.
##
## The dock UI fills this in from its controls and passes it to
## [MeshToSceneConverter.convert]. Keeping the settings in one object keeps the
## converter free of any UI dependencies, so it can be unit-tested on its own.

enum CollisionType {
	TRIMESH, ## Exact concave shape following the mesh geometry. Best for static level pieces.
	CONVEX, ## Simplified convex hull. Cheaper, but ignores holes and concave detail.
}

enum SceneRoot {
	MESH_INSTANCE, ## Root is a MeshInstance3D; collision (if any) is a nested StaticBody3D.
	STATIC_BODY, ## Root is a StaticBody3D; the mesh and collision are its children.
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

enum OutputLayout {
	MIRROR, ## Recreate the source sub-folder structure under the output folder.
	FLATTEN, ## Save every generated scene directly in the output folder.
}

## Folder (res:// path) to scan for mesh files. Required.
var source_folder: String = ""

## Scan sub-folders of [member source_folder] as well.
var recursive: bool = true

## File extensions (lower-case, no dot) to include while scanning.
var extensions: PackedStringArray = ["fbx", "glb", "gltf"]

## Name of each generated scene (and MeshLibrary item). Tokens: {name} mesh node
## name, {file} source file name without extension, {folder} source file's
## folder name, {index} position of the mesh in its file (0-based).
var name_template: String = "{name}"

## Generate level-of-detail versions of every mesh (like Godot's importer does).
## Baking the import transform drops the importer's own LODs, so this rebuilds them.
var generate_lods: bool = true

## Group meshes named Name_LOD0, Name_LOD1... (same file) into one scene "Name"
## whose LOD nodes switch with visibility ranges.
var handmade_lods: bool = false

## Camera distances (meters) at which hand-made LODs switch: LOD0 -> LOD1 at the
## first value, LOD1 -> LOD2 at the second, and so on. Missing values double the last.
var lod_distances: PackedFloat32Array = [20.0, 50.0, 100.0]

## How files with a Skeleton3D or an AnimationPlayer are converted. With
## INHERITED_SCENE each such file becomes one scene that inherits the imported
## model (like Scene > New Inherited Scene), named with the name template where
## {name} is the file name. It keeps the skeleton, skin and AnimationPlayer, and
## follows re-imports automatically. Collision, LOD, material and MeshLibrary
## options do not apply to these scenes.
var animated_mode: AnimatedMode = AnimatedMode.BAKE_STATIC

## How materials are stored, see [enum MaterialMode].
var material_mode: MaterialMode = MaterialMode.KEEP_EMBEDDED

## Folder (res:// path) for shared materials when [member material_mode] is
## SHARED_FOLDER. A material named "Stone" is stored as Stone.tres; an existing
## file is reused as is, so edits made to it are kept.
var materials_folder: String = ""

## Optional [MeshToSceneMaterialMap] (res:// path) that replaces source materials
## by name. It takes priority over the shared folder.
var material_map_path: String = ""

## Whether to generate collision for each mesh.
var add_collision: bool = false

## Which kind of collision shape to build when [member add_collision] is true.
var collision_type: CollisionType = CollisionType.TRIMESH

## Physics layers the generated StaticBody3D is on (bitmask, layer 1 = bit 0).
var collision_layer: int = 1

## Physics layers the generated StaticBody3D scans (bitmask).
var collision_mask: int = 1

## Node layout of each generated scene.
var scene_root: SceneRoot = SceneRoot.MESH_INSTANCE

## Folder (res:// path) where generated scenes are saved. Required.
var output_folder: String = ""

## How generated scenes are laid out under [member output_folder].
var output_layout: OutputLayout = OutputLayout.MIRROR

## What to do when a scene with the same path already exists.
var existing_scenes: ExistingScenes = ExistingScenes.UPDATE

## Whether to build a MeshLibrary from every converted mesh.
var generate_mesh_library: bool = false

## Folder (res:// path) where the MeshLibrary is saved.
var library_path: String = ""

## File name (including the .tres extension) of the MeshLibrary.
var library_file_name: String = "mesh_library.tres"

## Render a thumbnail for every MeshLibrary item (needs the editor with a renderer).
var library_previews: bool = true

## Thumbnail size in pixels.
var preview_size: int = 128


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
	if generate_mesh_library:
		if library_path.is_empty():
			return "MeshLibrary path is required when 'Generate MeshLibrary' is on."
		if library_file_name.is_empty():
			return "MeshLibrary file name is required."
	return ""
