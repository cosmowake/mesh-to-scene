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
- A live preview of what Convert will do, shareable presets, and a Cancel button.
- Fast re-runs: sources that did not change are skipped; optionally a kit is
  re-converted by itself whenever its models are re-imported.
- Collision authored in the model (Godot's `-col` hints, `UCX_`/`UBX_`/`USP_`/
  `UCP_` prefixes, `Name_col`) or generated as trimesh, convex, box, sphere,
  capsule, cylinder or multi-convex; static, rigid, animatable or area roots
  with a physics material; attachment points (sockets) kept as `Marker3D`.
- `.fbx`, `.glb`, `.gltf`, `.blend`, `.dae` and `.obj` sources.
- MeshLibraries per sub-folder, per-item shadows, navigation meshes for GridMap
  tiles, a cell-size hint, and GridMap tiles turned back into full scenes — at
  runtime or once in the editor.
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

The dock has a **preset** bar at the top, foldable setting sections (each
header shows a one-line summary, so folded sections still tell what they are
set to), and a footer that always stays in view: a live preview of what
**Convert** will do, any problem with the settings, the **Convert** button,
progress and the result log. Paths in the log are links — click one to select
the file in the FileSystem dock. Every setting has a tooltip.

**Cancel.** While converting, the Convert button turns into **Cancel**: the
run stops after the current file, keeps the scenes already saved and leaves the
MeshLibrary untouched.

**Preview.** As you change settings the footer shows what a conversion would do,
e.g. *Convert will make: 3 new · 12 updated* and *MeshLibrary: 3 new · 12
updated*, and warns about meshes that would end up with the same scene name —
before anything is written.

**Presets.** Settings are remembered for you between sessions. To share them,
press the save icon to store them as a preset `.tres` in the project (a
`MeshToSceneOptions` resource); the load icon loads one. The bar shows the
preset name and *(modified)* when the dock differs from it. Keeping a preset
next to a kit means everyone re-runs it with exactly the same settings.

On Godot 4.4+ you can also right-click a folder in the FileSystem dock and pick
**Use as Mesh to Scene Source**.

### Source

- **Folder** — folder to scan for meshes (required).
- **Scan sub-folders**, and which file types to include: `.fbx`, `.glb`,
  `.gltf` (on by default), `.blend` (needs Blender set up in *Editor Settings →
  FileSystem → Import → Blender*), `.dae` and `.obj` (imported by Godot as a
  single mesh, without hierarchy, hints or sockets). Leave a format off when the
  folder holds the same models in two formats (a `.blend` next to its `.glb`), or
  each would be converted twice.
- **Animated** — files with a `Skeleton3D` or an `AnimationPlayer`:
  - `Static` *(default)* — like any other file: one static scene per mesh; the
    animation is dropped (a warning is logged).
  - `Inherited` — one scene per file, named after the file, that inherits the
    imported model exactly like *Scene → New Inherited Scene*. Skeleton, skin,
    `AnimationPlayer` and all animations are kept, and re-importing the model
    updates the scene. Add your own nodes (a `CharacterBody3D` parent, scripts,
    attachments) on top. Collision, LOD, material and MeshLibrary options do not
    apply to these scenes; on re-run, `Update` leaves them untouched (they
    already follow the source), `Replace` rewrites them.

### Output

- **Folder** — where scenes are saved (required).
- **Layout** — `Mirror` the source sub-folders or `Flatten` into one folder.
- **Name** — template for each scene and MeshLibrary item. Tokens: `{name}`
  (mesh node name), `{file}` (source file name), `{folder}` (source file's
  folder), `{index}` (mesh number within its file). Default `{name}`. If two
  meshes end up with the same name, only the first is kept and a warning tells
  you to add `{file}` or `{index}`.
- **Existing** — what to do when a scene already exists:
  - `Update` *(default, keeps your edits)* — refresh the mesh, collision and
    collision layers; keep every node and setting you added yourself.
  - `Replace` — rebuild the scene from scratch.
  - `Skip` — leave it untouched and only create new scenes.
- **Meshes as separate files** *(off by default)* — where the geometry
  (meshes, hand-made LODs, collision shapes) is stored. Off: inside each
  `.tscn`, and the MeshLibrary keeps its own copy of every mesh — one
  self-contained file per scene, but big text files, duplicated geometry and
  large diffs. On: saved once as compact binary files in a `meshes` folder next
  to the scenes (`Wall.res`, `Wall_lod1.res`, `Wall_shape.res`…) that the scenes
  and the library point to. On the Khronos sample models this took the output
  from 93 MB to 23 MB. Keep the `meshes` folder with the scenes when moving them.
  Changing the option re-converts everything; after turning it off the old
  `meshes` folder can be deleted.
- **Skip unchanged files** *(on by default)* — in `Update` mode, a source file
  is left alone when neither the file, its import settings nor these settings
  changed since the last run and its scenes (and the files they use, such as
  mesh files and shared materials) still exist; the preview counts
  them as *unchanged*. Turn it off to force a full rebuild. The record is kept
  in a hidden `.mesh_to_scene_cache` file in the output folder (add it to
  `.gitignore` if you like; deleting it only costs one full re-run).
- **Re-convert on re-import** *(off by default)* — when a model in the source
  folder is re-imported (an artist saved a new version, or you changed its
  import settings), the kit is converted again automatically with its preset —
  only the changed files, thanks to the option above. Save the settings as a
  preset for this to work; the dock's current settings are not changed by it,
  and the result shows up in the log.

### Scene

- **Root** — what each scene is in the game: `MeshInstance3D` (collision, if
  any, in a nested `StaticBody3D`), `StaticBody3D` (never moves), `RigidBody3D`
  (pushed by physics; trimesh collision is swapped for convex, with a warning),
  `AnimatableBody3D` (moved by code or animation: doors, lifts) or `Area3D`
  (detects instead of blocking: pickups, triggers).
- **Pivot** — where each scene's origin goes: `As modelled` *(default)*,
  `Center bottom` (centred on X/Z, bottom at Y = 0 — sits on a GridMap floor) or
  `Center`. Changing it on a re-run moves the geometry of instances already
  placed in your levels.
- **Collision from model** *(on by default)* — use collision authored in the
  model instead of generating it:
  - shapes Godot's importer made from the `-col`, `-colonly`, `-convcol`,
    `-convcolonly` name hints (and glTF physics); a stand-alone `-colonly`
    shape goes to the mesh it overlaps;
  - meshes next to a mesh `Name`, named the Unreal way — `UCX_Name` (convex),
    `UBX_Name` (box), `USP_Name` (sphere), `UCP_Name` (capsule), optionally
    numbered `_01` — or `Name_col` / `Name_convcol` (a mesh named like that
    with no `Name` beside it stays an ordinary mesh). Box, sphere and capsule
    are fitted to the helper mesh's bounds.
  Those meshes do not become scenes of their own, and a mesh's own collision
  replaces the generated one. Several shapes per mesh are supported.
- **Generate collision** — generate collision for each mesh that has none of
  its own.
  - **Shape** — `Trimesh` (exact; only for things that never move), `Convex`
    (one hull), `Box` / `Sphere` / `Capsule` / `Cylinder` (fitted to the
    bounds — the fastest) or `Multi-convex` (the mesh split into several hulls).
- **Layer / Mask** — physics layers of the scene's body, for generated and model
  collision alike (names come from *Project Settings → Layer Names → 3D
  Physics*).
- **Physics mat.** — optional `PhysicsMaterial` for the body (friction, bounce).
- **Attachment points** *(on by default)* — empties named `SOCKET_Name`, and
  empties parented to a mesh, become `Marker3D` nodes (`Name`) in that mesh's
  scene at the same place, for snapping doors, lamps or characters onto pieces.
  An empty that is not inside a mesh goes to the mesh it sits in (or the
  nearest). Plain grouping empties are ignored.
- **Occluders** *(off by default)* — big solid pieces (walls, buildings) get an
  `OccluderInstance3D`, so Godot's occlusion culling skips drawing what they
  hide; worth it in dense levels (towns, corridors, interiors), little gain in
  open landscapes. The occluder is built from the piece's own opaque geometry
  (simplified when heavy), so nothing visible is hidden by mistake; see-through
  parts (glass, leaves), flat pieces (floors, roads) and sparse ones that are
  mostly empty space (trees, lamp posts, fences) get none. **Min size** sets the
  smallest piece that qualifies (its two largest sides, default 1 m). Occluders
  made in the model with the `-occ` / `-occonly` import hints are kept. Turn on
  *Project Settings → Rendering → Occlusion Culling → Use Occlusion Culling* —
  the log reminds you. MeshLibrary items cannot hold occluders; in a GridMap
  they work through the scene spawner (see *GridMap tiles → scenes*).

### LOD

- **Generate LODs** *(on by default)* — build automatic LODs for every mesh,
  the same way Godot's importer does. (Baking the import transform drops the
  importer's own LODs, so the importer's LOD setting does not affect the
  generated scenes; this option does.) Meshes without normals are left without
  LODs.
- **Hand-made LODs** — meshes named `Name_LOD0`, `Name_LOD1`… (also `-LOD1`,
  `.lod1`, `NameLOD1`, any case) from the same file become one scene `Name`:
  LOD0 is the main mesh, the others are `LOD1`, `LOD2`… nodes, and each is shown
  only within its distance band (visibility ranges). **Distances** sets where
  they switch, in meters (default `20, 50, 100`). Collision and the MeshLibrary
  item use LOD0 — a GridMap item holds a single mesh, so in a GridMap only the
  automatic LODs apply.

### Materials

- **Storage**
  - `Per scene` *(default)* — every scene embeds its own copy.
  - `Shared folder` — each material is stored once as `<Material name>.tres` in
    the **Folder** and all scenes point to it. If the file already exists it is
    used as is (it is never overwritten), so you can tune shared materials — or
    drop in your own `Stone.tres` — and re-run safely.
- **Replace materials by name** — use a material map (a
  `MeshToSceneMaterialMap` resource) that swaps source materials by name; it
  wins over the shared folder. **Create map from source materials** writes every
  material name found in the source files into the map and opens it in the
  Inspector, so you only assign the replacements. Entries left empty keep the
  original material.

### MeshLibrary

- **Generate MeshLibrary** — also build a `MeshLibrary` from the generated
  scenes, saved to the given folder and file name (`.tres` or `.res`).
  - **Generate previews** — render a thumbnail per item.
  - **One library per sub-folder** — `kits/walls` and `kits/floors` give
    `mesh_library_walls.tres` and `mesh_library_floors.tres`, so each GridMap
    palette shows one kind of piece; models directly in the source folder go
    into the main library.
  - **Shadows** — all items, none, or *not flat pieces* (floors and roads don't
    cast shadows, walls and props do). Needs Godot 4.4+; on 4.3 items keep
    casting shadows.
  - **Navigation meshes** — bake a navigation mesh for every item, so a GridMap
    with *Navigation → Bake Navigation* on is walkable by `NavigationAgent3D`.
    The agent radius is 0 so neighbouring tiles connect; the agent **Height** and
    **Climb** set what the agents fit under and step over — lower them for
    miniature kits. Cell size and height come from *Project Settings →
    Navigation → 3D*; the log tells you when they are too coarse for your
    pieces (for 1 m tiles use about 0.05). When this is off, navigation meshes
    you set up by hand are kept.

After building the library the log suggests GridMap settings from the pieces'
sizes, e.g. *most pieces are 1 × 1 m → Cell Size (1, 1, 1); pieces stand on
y = 0 → turn Cell → Center Y off*, and lists pieces larger than one cell (they
would overlap their neighbours).

### GridMap tiles → scenes

A MeshLibrary item only holds a mesh, collision and navigation — no scripts,
lights, animations or attachment points. Libraries built here remember which
scene each item came from, so a painted GridMap can become the real scenes:

- **Add scene spawner to GridMap** (select the GridMap first) adds a
  `MeshToSceneGridSpawner` under it. Keep painting with the GridMap; when the
  game runs, every tile is replaced by its scene. Its options: *Remove Cells*
  (on: erase the converted tiles so nothing is drawn twice) and the `spawned`
  signal with the new nodes. You can also add the node by hand.
- **Replace GridMap tiles with scenes** does it once, in the editor: the scenes
  are placed in a new node next to the GridMap, which is hidden, so you can
  then edit pieces one by one. Ctrl+Z undoes it.

Scenes are found by uid, so moving or renaming them keeps the link.

Each `MeshInstance3D` found in a file becomes its own scene, named after the
mesh node (or, with hand-made LODs, one scene per LOD group). Files with no
mesh are skipped.

## Re-running on an existing project

Converting again after the source models change is safe:

- A regenerated scene keeps its path and uid, so its instances in your levels
  stay linked. In `Update` mode the converter only touches the nodes it created
  (they carry a hidden `_mesh_to_scene` metadata tag); scenes made by version
  1.0 are recognised by their layout. Scenes open in the editor are reloaded.
- Unchanged sources are skipped (see **Skip unchanged files**), so re-running a
  large kit after changing one model is quick.
- A GridMap in an open level that uses the library is refreshed in place.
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
