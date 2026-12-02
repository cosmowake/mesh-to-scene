# Mesh to Scene Batch Converter

A Godot 4 editor plugin that turns a folder of models — a whole modular kit —
into ready-to-use scenes and a GridMap MeshLibrary in one pass, and keeps them
up to date when the models change.

**New in 2.0:** safe re-runs that keep your edits, collision from the model,
LODs, animated models, shared materials, presets and a reworked dock — see the
[changelog](CHANGELOG.md).

![Mesh to Scene: .glb files become ready-to-use scenes, painted into a GridMap level](media/cover.png)

### From .glb files to scenes and a GridMap

Point the dock at a kit, check the preview, press Convert: one scene per model
with its collision, plus a MeshLibrary you can paint with straight away.

![A folder of .glb models is converted into one scene per model with collision, then painted into a town with the generated MeshLibrary](media/glb_full.gif)

### Just scenes, no MeshLibrary

Not making a GridMap game? Turn the library off and use the scenes like any
other scene.

![The same conversion without a MeshLibrary; the new scenes are dropped into a level like any scene](media/scenes_only.gif)

### Your edits survive a re-run

Add lights, scripts or extra nodes to a generated scene. When the models
change, convert again: the mesh and collision update, your additions stay.

![A light added to a generated scene stays after the kit is converted again](media/rerun_full.gif)

The pictures use Kenney's City Builder Starter Kit models (CC0).

## Features

**Convert**
- `.fbx`, `.glb`, `.gltf`, `.blend`, `.dae` and `.obj` models, one scene per
  mesh, with the import transform baked in so pieces stand upright and to scale.
- A live preview of what Convert will do, Cancel, and presets you keep in the
  project so a team converts a kit the same way.
- Name templates, mirrored or flat output folders, pivot alignment.

**Re-run safely**
- Existing scenes are updated in place: your nodes and edits stay, uids stay, so
  level instances stay linked. MeshLibrary items keep their ids, so painted
  GridMaps stay intact.
- Unchanged models are skipped; a kit can re-convert itself when its models are
  re-imported.

**Collision and physics**
- Collision from the model (Godot `-col` hints, `UCX_`/`UBX_`/`USP_`/`UCP_`,
  `Name_col`) or generated: trimesh, convex, box, sphere, capsule, cylinder,
  multi-convex. Layers, mask and a physics material.
- Static, rigid, animatable or area roots.

**More from the model**
- Attachment points (`SOCKET_` and parented empties) as `Marker3D`.
- Automatic LODs, and hand-made `_LOD0`/`_LOD1` meshes grouped into one scene.
- Animated models (skeleton, AnimationPlayer) as inherited scenes.
- Shared materials folder, material replacement by name, warnings when two
  different materials share a name.
- Occluders for big solid pieces.
- Optional separate binary mesh files: several times smaller output, much
  faster re-runs on big kits.

**GridMap**
- MeshLibrary with thumbnails, collision, optional navigation meshes and
  per-item shadows; one library per sub-folder if you like.
- A hint for the right cell size, and a list of pieces that would overlap.
- Painted tiles can become the full scenes again — at runtime with
  `MeshToSceneGridSpawner`, or once in the editor.

Every control in the dock has a tooltip explaining what it does and when to use
it.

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
