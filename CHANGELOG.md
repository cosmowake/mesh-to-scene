# Changelog

## 2.0.0 — unreleased

A large update: Mesh to Scene now keeps a whole kit in sync as its models
change, and covers collision, LODs, materials and animated models.

### Re-running is safe

- Existing scenes are **updated in place** (new default): only the nodes Mesh to
  Scene made are refreshed, your own nodes and edits stay, and the scene keeps
  its uid, so level instances stay linked. Scenes made by 1.0 are adopted.
  *Replace* and *Skip* modes are still available.
- An existing MeshLibrary is updated in place: items keep their ids, so painted
  GridMaps stay intact, and settings you changed by hand are kept.
- Unchanged models are skipped, and a kit can optionally re-convert itself when
  its models are re-imported (off by default).
- Scenes open in the editor are reloaded after a conversion.

### The dock

- Reworked dock: sections in workflow order with one-line summaries, a footer
  with a live preview of what Convert will do, problems shown before you
  convert, Cancel, and a log with clickable paths.
- Presets: save settings as a `.tres` in the project and pick them from a menu,
  so a team converts a kit the same way.
- A tooltip on every control explaining what it does and when to use it.
- Right-click a folder in the FileSystem dock → *Use as Mesh to Scene Source*
  (Godot 4.4+).

### Collision and physics

- Collision from the model: Godot `-col`/`-colonly`/`-convcol` hints,
  `UCX_`/`UBX_`/`USP_`/`UCP_` prefixes and `Name_col` meshes.
- More generated shapes: box, sphere, capsule, cylinder and multi-convex, and
  several shapes per scene.
- Collision layers and mask, a physics material, and static, rigid, animatable
  or area roots.

### More from the model

- Automatic LODs, and hand-made `_LOD0`/`_LOD1` meshes grouped into one scene.
- Animated models (skeleton, AnimationPlayer) as inherited scenes that follow
  re-imports. Baking them as static meshes stays the default.
- Attachment points (`SOCKET_` and parented empties) kept as `Marker3D`.
- Occluders for big solid pieces; `-occ` meshes from the model are kept.
- Pivot alignment (bottom centre, centre, or as modelled).
- `.blend`, `.dae` and `.obj` sources next to `.fbx`, `.glb` and `.gltf`.

### Materials and names

- Store each material once in a shared folder instead of inside every scene.
- Replace materials by name with a material map; the dock can create one
  pre-filled with every material in the kit.
- Warnings when two different materials share a name.
- Name templates (`{name}`, `{file}`, `{folder}`, `{index}`); name clashes are
  reported instead of overwriting each other.
- Optional separate binary mesh files: several times smaller output and much
  faster re-runs on big kits.

### GridMap

- MeshLibrary thumbnails, per-item shadows (Godot 4.4+) and optional
  navigation meshes with agent settings.
- One library per sub-folder.
- A hint for the right GridMap cell size, and a list of pieces that would
  overlap their neighbours.
- Painted tiles can become the full scenes again: at runtime with
  `MeshToSceneGridSpawner`, or once in the editor (undoable).

### Performance

- Big kits convert and re-convert much faster: an unchanged 500-model kit
  re-runs in about 10 s (about 1.3 s with separate mesh files), and the editor
  stays responsive while thumbnails render.

## 1.0.0 — 2026-07-19

Initial release: batch conversion of `.fbx`, `.glb` and `.gltf` meshes into
scenes, with optional trimesh or convex collision and a MeshLibrary for
GridMap.
