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
- Shared materials: save each material once to a folder and reuse it across all
  scenes (and kits), or swap materials by name with a material map.
- Name templates such as `{file}_{name}`.
- Animated models (skeleton / AnimationPlayer) as inherited scenes that keep
  their animations and follow re-imports.
- Level of detail: automatic LODs for every mesh, and hand-made `_LOD0`,
  `_LOD1`… meshes grouped into one scene that switches by distance.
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
- **Animated models** — files with a `Skeleton3D` or an `AnimationPlayer`:
  - `Bake as static` *(default)* — like any other file: one static scene
    per mesh; the animation is dropped (a warning is logged).
  - `Inherited scene` — one scene per file, named after the
    file, that inherits the imported model exactly like
    *Scene → New Inherited Scene*. Skeleton, skin, `AnimationPlayer` and all
    animations are kept, and re-importing the model updates the scene. Add your
    own nodes (a `CharacterBody3D` parent, scripts, attachments) on top.
    Collision, LOD, material and MeshLibrary options do not apply to these
    scenes; on re-run, `Update` leaves them untouched (they already follow the
    source), `Replace` rewrites them.
- **Name template** — name of each scene and MeshLibrary item. Tokens: `{name}`
  (mesh node name), `{file}` (source file name), `{folder}` (source file's
  folder), `{index}` (mesh number within its file). Default `{name}`. If two
  meshes end up with the same name, only the first is kept and a warning tells
  you to add `{file}` or `{index}`.
- **Scene root** — `MeshInstance3D` (collision nested in a `StaticBody3D`) or
  `StaticBody3D` (mesh and collision as children).
- **Add collision** — generate collision for each mesh.
  - **Collision type** — `Trimesh` (exact concave) or `Convex` (hull).
  - **Collision layer / mask** — physics layers of the generated `StaticBody3D`
    (names come from *Project Settings → Layer Names → 3D Physics*).
- **LOD → Generate LODs** *(on by default)* — build automatic LODs for every
  mesh, the same way Godot's importer does. (Baking the import transform drops
  the importer's own LODs, so the importer's LOD setting does not affect the
  generated scenes; this option does.)
- **LOD → Hand-made LODs** — meshes named `Name_LOD0`, `Name_LOD1`… (also
  `-LOD1`, `.lod1`, `NameLOD1`, any case) from the same file become one scene
  `Name`: LOD0 is the main mesh, the others are `LOD1`, `LOD2`… nodes, and each
  is shown only within its distance band (visibility ranges).
  **Switch distances** sets where they switch (default `20, 50, 100` m).
  Collision and the MeshLibrary item use LOD0 — a GridMap item holds a single
  mesh, so in a GridMap only the automatic LODs apply.
- **Materials → Storage**
  - `Keep in each scene` *(default)* — every scene embeds its own copy.
  - `Shared folder` — each material is stored once as `<Material name>.tres` in
    the **Materials folder** and all scenes point to it. If the file already
    exists it is used as is (it is never overwritten), so you can tune shared
    materials — or drop in your own `Stone.tres` — and re-run safely.
- **Material map (optional)** — a `MeshToSceneMaterialMap` resource that swaps
  source materials by name; it wins over the shared folder. **Create / fill map
  from source** writes every material name found in the source files into the
  map and opens it in the Inspector, so you only assign the replacements.
  Entries left empty keep the original material.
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
mesh node (or, with hand-made LODs, one scene per LOD group). Files with no
mesh are skipped.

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
  The importer's LODs and blend shapes are not carried through the bake; use
  **Generate LODs** to rebuild LODs.
- Previews need the editor with a renderer; they are skipped (with a warning)
  when the editor runs with `--headless`.

## License

MIT — see [LICENSE](LICENSE).
