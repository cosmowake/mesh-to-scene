# Mesh to Scene Batch Converter

A Godot 4 editor plugin that batch-converts imported mesh files
(`.fbx`, `.glb`, `.gltf`) into individual `.tscn` scenes — one per mesh — with
optional collision generation and MeshLibrary building.

Turn a whole modular asset kit into ready-to-use scenes and a GridMap
MeshLibrary in one pass.

<img src="media/screenshot-dock.png" alt="The Mesh to Scene dock" width="360">

## Features

- Scans a folder (optionally recursively) for `.fbx`, `.glb` and `.gltf` files.
- Creates one scene per mesh — a file with several meshes yields several scenes.
- Optional collision: `Trimesh` (exact concave) or `Convex` (hull).
- Choose the scene root: `MeshInstance3D` or `StaticBody3D`.
- Mirror the source folder structure in the output, or flatten it.
- Optionally builds a `MeshLibrary` from the generated scenes, for GridMap,
  with preview thumbnails.
- Safe to re-run: scenes are updated in place (your edits and level instances
  survive) and MeshLibrary items keep their ids, so painted GridMaps stay intact.
- Collision layer and mask for the generated bodies.
- Live preview of what a conversion will do, and project presets to share settings.
- Shared materials folder, material replacement by name, and name templates.
- Automatic LODs, and hand-made `_LOD0`/`_LOD1` meshes grouped into one scene.
- Animated models (skeleton + AnimationPlayer) as inherited scenes that keep their animations.
- Fast re-runs that skip unchanged models, optional auto re-convert on re-import, and Cancel.
- Optional separate binary mesh files: scenes and the MeshLibrary share geometry instead of copying it.
- Collision authored in the model (`-col` hints, `UCX_`/`UBX_`/`USP_`/`UCP_`, `_col`)
  or generated (trimesh, convex, box, sphere, capsule, cylinder, multi-convex);
  static, rigid, animatable or area roots; attachment points as `Marker3D`.
- Occluders for big solid pieces, for faster dense levels.
- `.fbx`, `.glb`, `.gltf`, `.blend`, `.dae` and `.obj` sources.
- MeshLibraries per sub-folder, per-item shadows, navigation meshes, a cell-size
  hint, and GridMap tiles turned back into full scenes at runtime or in the editor.
- Live file count, progress bar, and a color-coded result log. Settings are
  remembered between sessions.

## Requirements

- Godot **4.3 or later** (developed and tested on 4.7).

## Installation

1. Copy the `addons/mesh_to_scene` folder into your project's `addons/` folder.
2. Enable **Mesh to Scene Batch Converter** in
   *Project → Project Settings → Plugins*.
3. A **Mesh to Scene** dock appears, docked next to the FileSystem tab.

## Usage

Fill in the dock and press **Convert**. Each `MeshInstance3D` found in a file
becomes its own scene, named after the mesh node.

See [`addons/mesh_to_scene/README.md`](addons/mesh_to_scene/README.md) for the
full option reference and tips on using the MeshLibrary with a GridMap.

## License

MIT — see [LICENSE](LICENSE).
