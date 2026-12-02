@tool
class_name MeshToSceneMaterialMapEntry
extends Resource

## One row of a [MeshToSceneMaterialMap].

## Material name as it appears in the imported model.
@export var source_name: String = "":
	set(value):
		source_name = value
		resource_name = value

## Material to use instead. Leave empty to keep the original.
@export var material: Material
