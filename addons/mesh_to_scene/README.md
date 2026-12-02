# Mesh to Scene Batch Converter

A Godot 4 editor plugin that batch-converts imported mesh files
(`.fbx`, `.glb`, `.gltf`) into individual `.tscn` scenes — one per mesh — with
optional collision generation and MeshLibrary building.

Handy for turning a modular asset kit into ready-to-use scenes and a GridMap
MeshLibrary in one pass.

## Features

- Scans a folder (optionally recursively) for `.fbx`, `.glb` and `.gltf` files.
- Creates one scene per mesh — a file with several meshes yields several scenes.
- Optional collision: `Trimesh` (exact concave) or `Convex` (hull).
- Choose the scene root: `MeshInstance3D` or `StaticBody3D`.
- Mirror the source folder structure in the output, or flatten it.
- Optionally builds a `MeshLibrary` from the generated scenes, for GridMap,
  with preview thumbnails for the GridMap palette.
- Safe to re-run: existing scenes are updated in place (your added nodes and
  instances in levels stay intact) and MeshLibrary items keep their ids, so
  tiles already painted in a GridMap stay put.
- Collision layer and mask for the generated bodies.
- Live file count, progress bar, and a color-coded result log. Settings are
  remembered between sessions.

## Requirements

- Godot **4.3 or later** (developed and tested on 4.7).

## Installation

1. Copy the `addons/mesh_to_scene` folder into your project.
2. Enable **Mesh to Scene Batch Converter** in
   *Project → Project Settings → Plugins*.
3. A **Mesh to Scene** dock appears, docked next to the FileSystem tab.

## Usage

Fill in the dock and press **Convert**:

- **Source folder** — folder to scan for meshes (required).
- **Scan recursively** — also scan sub-folders. The count below shows how many
  files will be converted.
- **File types** — which extensions to include (`.fbx`, `.glb`, `.gltf`).
- **Scene root** — `MeshInstance3D` (collision nested in a `StaticBody3D`) or
  `StaticBody3D` (mesh and collision as children).
- **Add collision** — generate collision for each mesh.
  - **Collision type** — `Trimesh` (exact concave) or `Convex` (hull).
  - **Collision layer / mask** — physics layers of the generated `StaticBody3D`
    (names come from *Project Settings → Layer Names → 3D Physics*).
- **Output folder** — where scenes are saved (required).
- **Output layout** — `Mirror source folders` or `Flatten into one folder`.
- **Existing scenes** — what to do when a scene already exists:
  - `Update (keep my edits)` *(default)* — refresh the mesh, collision and
    collision layers; keep every node and setting you added yourself.
  - `Replace` — rebuild the scene from scratch.
  - `Skip` — leave it untouched and only create new scenes.
- **Generate MeshLibrary** — also build a `MeshLibrary` from the generated
  scenes, saved to the given folder and file name.
  - **Generate previews** — render a thumbnail per item.

Each `MeshInstance3D` found in a file becomes its own scene, named after the
mesh node. Files with a skeleton/skin are exported as static geometry (a
warning is logged); files with no mesh are skipped.

## Re-running on an existing project

Converting again after the source models change is safe:

- A regenerated scene keeps its path and uid, so its instances in your levels
  stay linked. In `Update` mode the converter only touches the nodes it created
  (they carry a hidden `_mesh_to_scene` metadata tag); scenes made by version
  1.0 are recognised by their layout. Scenes open in the editor are reloaded.
- An existing MeshLibrary is updated, not rebuilt: items are matched by name and
  keep their ids, new meshes get new ids, and items whose scene was not part of
  this run are kept. Item settings the converter does not manage (navigation
  mesh, shadow casting…) are preserved.

## Using the MeshLibrary with a GridMap

1. Add a **GridMap** node and assign the generated `.tres` to its **Mesh Library**.
2. Set **Cell → Size** to match your kit's module size (e.g. `2, 2, 2` for a
   2&nbsp;m grid). Pieces keep their real-world size, so if the cells are larger
   than a piece it will look small — this is a GridMap setting, not the mesh.
3. To lay floors on the ground plane, turn **Cell → Center Y** off.

## Notes

- Meshes must already be imported by Godot before conversion.
- Each mesh's import transform (the FBX/glTF axis and unit conversion) is baked
  into the geometry, so generated scenes and MeshLibrary items use identity
  transforms and appear upright and correctly sized — including inside a GridMap.
  Level-of-detail (LOD) meshes are not carried through the bake.
- Previews need the editor with a renderer; they are skipped (with a warning)
  when the editor runs with `--headless`.

## License

MIT — see [LICENSE](LICENSE).
