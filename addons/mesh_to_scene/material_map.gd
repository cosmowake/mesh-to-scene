@tool
class_name MeshToSceneMaterialMap
extends Resource

## Replacement table used by the converter: every source material whose name
## matches an entry is swapped for that entry's material. Entries without a
## material are ignored, so a map pre-filled from the source files can be
## completed gradually.

@export var entries: Array[MeshToSceneMaterialMapEntry] = []


## Returns the replacement for [param source_name], or null if there is none.
func get_material(source_name: String) -> Material:
	for entry in entries:
		if entry != null and entry.source_name == source_name and entry.material != null:
			return entry.material
	return null


## Adds an empty entry for every name not in the map yet. Returns how many were added.
func add_missing(names: PackedStringArray) -> int:
	var known := {}
	for entry in entries:
		if entry != null:
			known[entry.source_name] = true
	var added := 0
	for source_name in names:
		if known.has(source_name):
			continue
		var entry := MeshToSceneMaterialMapEntry.new()
		entry.source_name = source_name
		entries.append(entry)
		known[source_name] = true
		added += 1
	return added
