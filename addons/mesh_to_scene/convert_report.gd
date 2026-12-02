@tool
class_name MeshToSceneReport
extends RefCounted

## Result of one conversion run: what was created, skipped, and anything worth
## telling the user about. The dock renders this into its log panel.

## res:// paths of every scene this run produced or kept: new, updated, replaced
## and skipped-existing ones. The MeshLibrary is built from this list.
var created_scenes: PackedStringArray = []

## res:// paths of inherited scenes made (or kept) for animated models. They are
## not part of [member created_scenes] and never go into the MeshLibrary.
var animated_scenes: PackedStringArray = []

## res:// paths of scenes (static or animated) that did not exist before this run.
var new_scenes: PackedStringArray = []

## res:// paths of scenes whose source had not changed, so they were left as is.
var unchanged: PackedStringArray = []

## True if the run was cancelled before it finished.
var cancelled := false

## Advice on GridMap cell size and centring, from the library items' sizes.
var grid_hint := ""

## Suggestions for faster or better runs (shown as info, not warnings).
var tips: PackedStringArray = []

## Scenes that got an occluder (generated or from the model).
var occluders_added := 0

## MeshLibrary items that got a baked navigation mesh.
var navigation_baked := 0

## res:// paths of existing scenes whose generated nodes were refreshed in place.
var updated: PackedStringArray = []

## res:// paths of scenes that replaced an already existing file.
var overwritten: PackedStringArray = []

## res:// paths of existing scenes left untouched (Output → Existing: Skip).
var skipped_existing: PackedStringArray = []

## res:// paths of source files that had no usable mesh and were skipped.
var skipped_files: PackedStringArray = []

## res:// paths of updated scenes whose root type differs from the selected one.
var kept_root_type: PackedStringArray = []

## res:// paths of materials saved to the shared materials folder this run.
var materials_extracted: PackedStringArray = []

## Non-fatal notes (e.g. animated meshes exported as static geometry).
var warnings: PackedStringArray = []

## Fatal problems that stopped or broke the run.
var errors: PackedStringArray = []

## res:// path of the saved MeshLibrary (the first one, with one library per
## folder), or "" if none was generated.
var library_path: String = ""

## Every MeshLibrary saved this run (several with one library per folder).
var library_paths: PackedStringArray = []

## Scene path -> the source model it came from (static scenes).
var scene_source_files := {}

## MeshLibrary item counts: added this run, refreshed, and left from earlier runs.
var library_added: int = 0
var library_updated: int = 0
var library_kept: int = 0


## Number of scenes that did not exist before this run.
func new_scene_count() -> int:
	return new_scenes.size()


## Human-readable multi-line summary for the log panel.
func summary() -> String:
	var lines: Array[String] = []
	lines.append("New scenes: %d" % new_scene_count())
	if updated.size() > 0:
		lines.append("Updated: %d" % updated.size())
	if overwritten.size() > 0:
		lines.append("Replaced: %d" % overwritten.size())
	if skipped_existing.size() > 0:
		lines.append("Skipped (already exist): %d" % skipped_existing.size())
	if unchanged.size() > 0:
		lines.append("Unchanged (source not modified): %d" % unchanged.size())
	if cancelled:
		lines.append("Cancelled")
	if animated_scenes.size() > 0:
		lines.append("Animated (inherited) scenes: %d" % animated_scenes.size())
	if skipped_files.size() > 0:
		lines.append("Skipped files (no mesh): %d" % skipped_files.size())
	if materials_extracted.size() > 0:
		lines.append("Materials extracted: %d" % materials_extracted.size())
	for path in library_paths:
		lines.append("MeshLibrary: %s" % path)
		lines.append(library_line())

	for w in warnings:
		lines.append("[warning] %s" % w)
	for e in errors:
		lines.append("[error] %s" % e)

	return "\n".join(lines)


## One-line breakdown of what happened to the MeshLibrary items.
func library_line() -> String:
	var parts: PackedStringArray = ["%d new" % library_added, "%d updated" % library_updated]
	if library_kept > 0:
		parts.append("%d kept from earlier runs" % library_kept)
	return "Library items: " + ", ".join(parts)
