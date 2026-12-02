@tool
extends VBoxContainer

## Editor dock UI for the batch mesh-to-scene converter.
##
## Layout: a preset bar, then foldable setting sections in a scroll area, then a
## footer that always stays visible — a preview of what Convert will do, any
## problem with the settings, the Convert button, progress and the result log.
##
## All controls are created in code (in [method _ready]) so the whole panel
## lives in one file. The dock only gathers input into a [MeshToSceneOptions]
## and hands it to [MeshToSceneConverter]; it holds no conversion logic.

## Last-used settings, section fold states and preset path, kept per user.
const SETTINGS_PATH := "user://mesh_to_scene.cfg"
const OPTIONS_SECTION := "mesh_to_scene"
const UI_SECTION := "ui"

## Braille frames used for the little "working" spinner.
const SPINNER_FRAMES := ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

const MUTED := Color(0.6, 0.63, 0.72)
const COLOR_OK := "#98c379"
const COLOR_WARN := "#e5c07b"
const COLOR_ERROR := "#e06c75"
const COLOR_MUTED := "#7f8598"
const COLOR_INFO := "#61afef"

const CONVERT_TOOLTIP := "Convert every mesh file in the source folder with these settings. The line above says what will happen. While it runs, this button becomes Cancel."
const CANCEL_TOOLTIP := "Stop after the current file. Scenes already saved are kept; the MeshLibrary is not touched."

## Preset menu ids (presets found in the project use 0, 1, 2…).
const PRESET_LOAD := 1000
const PRESET_SAVE := 1001
const PRESET_SAVE_AS := 1002
const PRESET_DETACH := 1003

## What each section is for, shown on its header. Clicking a header folds it.
const SECTION_HELP := {
	"Source": "Which models to convert: a folder of .fbx / .glb / .gltf files Godot has already imported, which file types to take, and how animated models are handled.",
	"Output": "Where the generated scenes go and what they are called, and what a re-run does to scenes that already exist — update them keeping your edits, replace them, or skip them. Also: separate mesh files, skipping unchanged models, and automatic re-conversion when a model is re-imported.",
	"Scene": "What every generated scene is made of: the root node, where its origin (pivot) is, and its collision — taken from the model or generated — with physics layers.",
	"LOD": "Level of detail: lighter versions of a mesh drawn when it is far from the camera, to keep big scenes fast. Automatic LODs for every mesh, and support for LOD meshes made by hand (Name_LOD0, Name_LOD1…).",
	"Materials": "How materials are stored. Per scene: each scene has its own copy. Shared folder: one .tres per material that every scene uses — edit it once, every piece changes. Optionally swap materials by name for your own.",
	"MeshLibrary": "Build a MeshLibrary from the generated scenes to paint levels with a GridMap: one item per scene with its mesh, collision, thumbnail and (optionally) navigation. Re-runs update it without renumbering items, so painted GridMaps stay intact.",
}

## Sections folded on first use; the rest start open.
const FOLDED_BY_DEFAULT := ["LOD", "Materials", "MeshLibrary"]

## Where this dock keeps its settings; tests point it elsewhere before adding
## the dock to the tree.
var settings_path := SETTINGS_PATH

## Editor base control, set by the plugin, used to parent file dialogs.
var _editor_base: Control

var _preset_button: MenuButton
## Paths of the presets listed in the preset menu, by item id.
var _preset_menu_paths: PackedStringArray = []
var _preset_path := ""
var _preset_state := {}

var _body: VBoxContainer
## Section title -> {"button": Button, "content": VBoxContainer, "summary": Label}
var _sections := {}

var _source_edit: LineEdit
var _recursive_check: CheckBox
var _ext_checks := {} # extension (String) -> CheckBox
var _count_label: Label
var _animated_option: OptionButton

var _output_edit: LineEdit
var _layout_option: OptionButton
var _name_template_edit: LineEdit
var _name_preview_label: Label
var _existing_option: OptionButton
var _external_meshes_check: CheckBox
var _skip_unchanged_check: CheckBox
var _auto_update_check: CheckBox
var _auto_update_note: Label

var _scene_root_option: OptionButton
var _pivot_option: OptionButton
var _source_collision_check: CheckBox
var _collision_check: CheckBox
var _collision_group: VBoxContainer
var _collision_type_option: OptionButton
var _physics_material_edit: LineEdit
var _sockets_check: CheckBox
var _occluders_check: CheckBox
var _occluder_group: VBoxContainer
var _occluder_min_edit: LineEdit
var _layer_picker: MenuButton
var _mask_picker: MenuButton

var _generate_lods_check: CheckBox
var _handmade_lods_check: CheckBox
var _lod_group: VBoxContainer
var _lod_distances_edit: LineEdit

var _material_mode_option: OptionButton
var _materials_group: VBoxContainer
var _materials_folder_edit: LineEdit
var _map_check: CheckBox
var _map_group: VBoxContainer
var _material_map_edit: LineEdit

var _gen_library_check: CheckBox
var _library_group: VBoxContainer
var _library_path_edit: LineEdit
var _library_name_edit: LineEdit
var _previews_check: CheckBox
var _navigation_check: CheckBox
var _library_per_folder_check: CheckBox
var _shadows_option: OptionButton
var _navigation_group: VBoxContainer
var _agent_height_edit: LineEdit
var _max_climb_edit: LineEdit

var _plan_label: RichTextLabel
var _problem_label: Label
var _convert_button: Button
var _progress: ProgressBar
var _status_label: Label
var _show_button: Button
var _log: RichTextLabel

var _plan_timer: Timer
var _plan_generation := 0

## Set by the Cancel button; checked by the converter between files.
var _cancel_requested := false
## Re-imported paths waiting for the auto-update check, and its debounce timer.
var _reimported: PackedStringArray = []
var _reimport_timer: Timer

## Every control that must be disabled while a conversion runs.
var _inputs: Array[Control] = []
var _running := false
## True while controls are filled from saved settings or a preset, so the
## change handler does not react to every single assignment.
var _applying := false
## Set once [method _ready] has built every control.
var _built := false
var _spin := 0
var _last_output_folder := ""


func set_editor_base_control(base: Control) -> void:
	_editor_base = base


## Sets the source folder (used by the FileSystem context menu) and unfolds Source.
func set_source_folder(path: String) -> void:
	_source_edit.text = path
	_set_folded("Source", false)
	_on_changed()


func _ready() -> void:
	add_theme_constant_override("separation", roundi(4 * _editor_scale()))

	_build_preset_bar()

	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", roundi(4 * _editor_scale()))
	scroll.add_child(_body)

	_build_source_section()
	_build_output_section()
	_build_scene_section()
	_build_lod_section()
	_build_materials_section()
	_build_library_section()
	_build_footer()

	_plan_timer = Timer.new()
	_plan_timer.one_shot = true
	_plan_timer.wait_time = 0.5
	_plan_timer.timeout.connect(_on_plan_timer)
	add_child(_plan_timer)

	_reimport_timer = Timer.new()
	_reimport_timer.one_shot = true
	_reimport_timer.wait_time = 1.0
	_reimport_timer.timeout.connect(_on_reimport_timer)
	add_child(_reimport_timer)

	_load_settings()
	_built = true
	_on_changed()
	_show_hint()


# --- Sections ---------------------------------------------------------------

func _build_preset_bar() -> void:
	_preset_button = MenuButton.new()
	_preset_button.flat = false
	_preset_button.clip_text = true
	_preset_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_preset_button.icon = _editor_icon("Load")
	var popup := _preset_button.get_popup()
	popup.about_to_popup.connect(_fill_preset_menu)
	popup.id_pressed.connect(_on_preset_menu)
	add_child(_preset_button)
	_inputs.append(_preset_button)


func _build_source_section() -> void:
	var box := _add_section("Source")
	_source_edit = _add_folder_row("Folder", "Folder with the models to convert (a res:// path). Godot must have imported them already — they show up in the FileSystem dock. Required.", box)
	_recursive_check = _add_check("Scan sub-folders", true, "Also scan every sub-folder of the source folder.", box)
	_add_file_type_row(box)
	_count_label = _info_label("How many model files the source folder holds with the current file types and sub-folder setting. Each file becomes one or more scenes (one per mesh).")
	box.add_child(_count_label)
	_animated_option = _add_option("Animated", ["Static", "Inherited"],
		"Files with a skeleton or an AnimationPlayer.\nStatic: bake like any other file — one static scene per mesh; the animation is dropped.\nInherited: one inherited scene per file that inherits the imported model (like Scene → New Inherited Scene). Skeleton, skin and AnimationPlayer are kept, and re-imports update it automatically. Collision, LOD, materials and the MeshLibrary do not apply to it.",
		box)


func _build_output_section() -> void:
	var box := _add_section("Output")
	_output_edit = _add_folder_row("Folder", "Folder the generated scenes are saved to (created if missing). Converting again into the same folder updates the scenes there. Required.", box)
	_layout_option = _add_option("Layout", ["Mirror", "Flatten"],
		"Mirror: recreate the source sub-folder structure under the output folder.\nFlatten: put every generated scene directly in the output folder.", box)
	_name_template_edit = _add_line_edit("Name", "{name}",
		"Name of each scene (and its MeshLibrary item), built from tokens:\n{name} — the mesh node's name in the model\n{file} — the model's file name without extension\n{folder} — the name of the folder the model is in\n{index} — the mesh's number within its file (0, 1, 2…)\nExample: {file}_{name} turns mesh \"Door\" in house.glb into house_Door.tscn. The line below shows an example from your source folder. If two meshes would get the same name, only the first is kept and you are warned.",
		box)
	_name_preview_label = _info_label("What the Name template gives for the first model in your source folder (\"MeshName\" stands for the mesh's own name).")
	_name_preview_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	box.add_child(_name_preview_label)
	_existing_option = _add_option("Existing", ["Update", "Replace", "Skip"],
		"What to do when a scene with the same name already exists.\nUpdate (keeps your edits): refresh the mesh and collision, keep nodes and settings you added. The scene keeps its uid, so instances in your levels stay linked.\nReplace: rebuild the scene from scratch, discarding manual edits.\nSkip: leave it untouched and only create new scenes.",
		box)
	_external_meshes_check = _add_check("Meshes as separate files", false,
		"Where the geometry (meshes, hand-made LODs, collision shapes) is stored.\n\nOff (default): inside each scene's .tscn, and the MeshLibrary keeps its own copy of every mesh. One self-contained file per scene, but big text files, identical meshes stored many times, and large diffs in version control.\n\nOn: saved once as compact binary files in a \"meshes\" folder next to the scenes (Wall.res, Wall_lod1.res, Wall_shape.res…), which the scenes and the MeshLibrary point to. Scenes get several times smaller, the library stops duplicating geometry, and diffs stay small. Keep the meshes folder with the scenes when you move them (moving them together in the FileSystem dock keeps the links).\n\nChanging this re-converts every file. Turning it off later puts the geometry back into the scenes; the old meshes folder can then be deleted.", box)
	_skip_unchanged_check = _add_check("Skip unchanged files", true,
		"Makes re-runs fast. In Update mode a source file is left alone when the model, its import settings and these settings are all the same as last time, and its scenes and the files they use still exist. The preview counts such files as \"unchanged\".\n\nTurn off to force a full rebuild (for example after editing the generated scenes' meshes by hand). The record lives in a hidden .mesh_to_scene_cache file in the output folder; deleting it only costs one full re-run.", box)
	_auto_update_check = _add_check("Re-convert on re-import", false,
		"When a model in the source folder is re-imported (you saved a new version, or changed its import settings), convert it again automatically with this preset. Works for settings saved as a preset in the project.", box)
	_auto_update_note = _info_label("Automatic re-conversion runs from a preset saved in the project, so it keeps working no matter what the dock shows. Open the Preset menu at the top and choose Save as Preset….")
	_auto_update_note.text = "Save these settings as a preset to turn this on."
	_auto_update_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_auto_update_note.add_theme_color_override("font_color", Color(COLOR_WARN))
	box.add_child(_auto_update_note)


func _build_scene_section() -> void:
	var box := _add_section("Scene")
	_scene_root_option = _add_option("Root", ["MeshInstance3D", "StaticBody3D", "RigidBody3D", "AnimatableBody3D", "Area3D"],
		"The root node of each generated scene — decides how the piece behaves in the game:\nMeshInstance3D: just the mesh; collision (if any) goes in a StaticBody3D under it. Good for level pieces.\nStaticBody3D: a solid thing that never moves (walls, floors, props).\nRigidBody3D: a prop pushed around by physics (crates, barrels). Trimesh collision is swapped for convex, which moving bodies need.\nAnimatableBody3D: moved by code or animation and pushes others (doors, lifts, platforms).\nArea3D: detects what enters it instead of blocking (pickups, triggers, zones).", box)
	_pivot_option = _add_option("Pivot", ["As modelled", "Center bottom", "Center"],
		"Where each scene's origin goes.\nAs modelled: keep the model's pivot.\nCenter bottom: centred on X/Z with the bottom at Y = 0 — sits on a GridMap floor.\nCenter: the middle of the bounding box.\nChanging it on a re-run moves the geometry of instances already placed in your levels.", box)
	_source_collision_check = _add_check("Collision from model", true,
		"Use collision the artist made in the model instead of generating it:\n• Godot's import hints: meshes named -col, -colonly, -convcol, -convcolonly (and glTF physics)\n• Unreal-style meshes next to a mesh Name: UCX_Name (convex), UBX_Name (box), USP_Name (sphere), UCP_Name (capsule), and Name_col (trimesh).\nThose helper meshes do not become scenes of their own, and a mesh's own collision replaces the generated one.", box)
	_collision_check = _add_check("Generate collision", false, "Generate collision for every mesh that has none of its own, with the shape chosen below.", box)
	_collision_group = VBoxContainer.new()
	box.add_child(_collision_group)
	_collision_type_option = _add_option("Shape", ["Trimesh", "Convex", "Box", "Sphere", "Capsule", "Cylinder", "Multi-convex"],
		"The shape generated for each mesh — simpler shapes are faster for physics:\nTrimesh: follows every triangle; exact but the slowest, and only for things that never move.\nConvex: one hull around the mesh; ignores holes and dents.\nBox / Sphere / Capsule / Cylinder: fitted to the mesh's bounds; the fastest — great for crates, rocks, barrels, pillars.\nMulti-convex: the mesh split into several hulls; close to the shape and fine for moving bodies.",
		_collision_group)
	_layer_picker = _add_layer_picker("Layer", "Physics layers the scene's body is on — what other bodies can collide with it. Click to tick layers; their names come from Project Settings → Layer Names → 3D Physics. Applied on every run, to generated and model collision alike.", box)
	_mask_picker = _add_layer_picker("Mask", "Physics layers the scene's body scans — what it collides with. Click to tick layers; their names come from Project Settings → Layer Names → 3D Physics. Applied on every run.", box)
	_set_layer_bits(_layer_picker, 1)
	_set_layer_bits(_mask_picker, 1)
	_physics_material_edit = _add_folder_row("Physics mat.", "Optional PhysicsMaterial (.tres) for the scene's body: friction (ice, rubber), bounce, roughness. Leave empty for Godot's defaults. Not used by Area3D roots. Create one with FileSystem → right-click → New Resource → PhysicsMaterial.", box, true)
	_sockets_check = _add_check("Attachment points", true,
		"Keep the model's attachment points as Marker3D nodes in each scene, at the same place — for snapping doors, lamps, weapons or characters onto pieces:\n• empties named SOCKET_Name (the marker is called Name)\n• empties parented to a mesh in the modelling tool.\nPlain empties used only to group objects are ignored.", box)
	_occluders_check = _add_check("Occluders", false,
		"Speeds up dense levels (towns, corridors, interiors): big solid pieces get an OccluderInstance3D, so Godot skips drawing whatever they hide from the camera.\n• Built from the piece's own opaque geometry (simplified when heavy), so nothing visible is ever hidden by mistake; see-through parts (glass, leaves), flat pieces (floors, roads) and sparse ones (trees, lamp posts, fences — mostly empty space) are left out.\n• Occluders made in the model with the -occ / -occonly import hints are kept.\n• Needs Project Settings → Rendering → Occlusion Culling → Use Occlusion Culling (the log reminds you).\n• MeshLibrary items cannot hold occluders: in a GridMap they work through the scene spawner (MeshLibrary → GridMap → scenes).\nLittle gain in open landscapes.", box)
	_occluder_group = VBoxContainer.new()
	box.add_child(_occluder_group)
	_occluder_min_edit = _add_line_edit("Min size", "1",
		"Smallest piece that gets an occluder, in meters: its two largest sides must both be at least this long. Small things (lamps, crates, bushes) cost more to test than they save, so they get none. For a 1 m tile kit, 1 gives buildings and walls occluders.", _occluder_group)


func _build_lod_section() -> void:
	var box := _add_section("LOD")
	_generate_lods_check = _add_check("Generate LODs", true,
		"Build automatic level-of-detail versions of every mesh, like Godot's importer does.\nNeeded because baking the import transform drops the importer's own LODs.", box)
	_handmade_lods_check = _add_check("Hand-made LODs (_LODn)", false,
		"Group meshes named Name_LOD0, Name_LOD1… from the same file into one scene \"Name\". The LODs switch by camera distance (visibility ranges). Collision and the MeshLibrary item use LOD0.", box)
	_lod_group = VBoxContainer.new()
	box.add_child(_lod_group)
	_lod_distances_edit = _add_line_edit("Distances", "20, 50, 100",
		"Camera distance in meters where LOD0 switches to LOD1, LOD1 to LOD2, and so on. Missing values double the last one.", _lod_group)


func _build_materials_section() -> void:
	var box := _add_section("Materials")
	_material_mode_option = _add_option("Storage", ["Per scene", "Shared folder"],
		"Per scene: every scene embeds its own copy of the source materials.\nShared folder: each material is saved once as <name>.tres in one folder and shared by every scene. A file that already exists there is reused as is, so you can tweak shared materials and re-run safely.",
		box)
	_materials_group = VBoxContainer.new()
	box.add_child(_materials_group)
	_materials_folder_edit = _add_folder_row("Folder", "Folder holding the shared materials, e.g. res://materials (created if missing). A material named Stone is stored as Stone.tres; if that file already exists it is used as is and never overwritten, so you can tune it or put your own there. Two different materials with the same name in one run are reported.", _materials_group)

	_map_check = _add_check("Replace materials by name", false,
		"Use a material map: a table that swaps source materials by name for materials of your choice. Takes priority over the shared folder.", box)
	_map_group = VBoxContainer.new()
	box.add_child(_map_group)
	_material_map_edit = _add_folder_row("Map", "A Mesh to Scene material map (.tres).", _map_group, true)
	var create_map := Button.new()
	create_map.clip_text = true
	create_map.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	create_map.text = "Create map from source materials"
	create_map.tooltip_text = "Write every material name found in the source files into the map (creating the file if needed) and open it in the Inspector, ready for you to assign replacements. Existing entries are kept."
	create_map.pressed.connect(_on_create_map_pressed)
	_map_group.add_child(create_map)
	_inputs.append(create_map)


func _build_library_section() -> void:
	var box := _add_section("MeshLibrary")
	_gen_library_check = _add_check("Generate MeshLibrary", false,
		"Also build a MeshLibrary from the generated static scenes, for painting levels with a GridMap. Each item gets the scene's mesh and collision. Animated (inherited) scenes are left out.", box)
	_library_group = VBoxContainer.new()
	box.add_child(_library_group)
	_library_path_edit = _add_folder_row("Folder", "Folder the MeshLibrary is saved to (created if missing). An existing library there is updated, not rebuilt: items keep their ids, so GridMaps already painted with it stay intact.", _library_group)
	_library_name_edit = _add_line_edit("File name", "mesh_library.tres",
		"File name for the MeshLibrary (.tres or .res; .tres is added if there is no extension).", _library_group)
	_previews_check = _add_check("Generate previews", true,
		"Render a thumbnail for every item, shown in the GridMap palette. Needs the editor with a renderer (skipped with a warning when it runs headless). Thumbnails are stored compressed inside the library.", _library_group)
	_library_per_folder_check = _add_check("One library per sub-folder", false,
		"Build a separate MeshLibrary for each sub-folder of the source — e.g. kits/walls and kits/floors give mesh_library_walls.tres and mesh_library_floors.tres — so each GridMap palette shows only one kind of piece. Models directly in the source folder go into the main library.", _library_group)
	_shadows_option = _add_option("Shadows", ["All items", "None", "Not flat pieces"],
		"Which MeshLibrary items cast shadows in a GridMap.\nAll items: like before.\nNone: nothing casts shadows (fastest).\nNot flat pieces: floors, roads and other flat tiles don't cast shadows — they rarely need to — while walls and props do. Saves rendering time on big maps.", _library_group)
	if not ClassDB.class_has_method("MeshLibrary", "set_item_mesh_cast_shadow"):
		_shadows_option.disabled = true
		_shadows_option.tooltip_text += "\n\nNeeds Godot 4.4 or newer: this editor's MeshLibrary has no per-item shadow setting, so items keep casting shadows."
	_navigation_check = _add_check("Navigation meshes", false,
		"Bake a navigation mesh for every item so GridMap floors are walkable by NavigationAgent3D (turn on Navigation → Bake Navigation on the GridMap). Agent radius is 0 so neighbouring tiles connect; cell size and height come from Project Settings → Navigation → 3D. For small kits lower the default cell height (e.g. 0.05), or the navigation floats one cell above the floor. When off, navigation meshes you set up by hand are kept.", _library_group)
	_navigation_group = VBoxContainer.new()
	_library_group.add_child(_navigation_group)
	_agent_height_edit = _add_line_edit("Height", "1.5",
		"Height in meters of the agents that walk the tiles. Anything lower overhead (lamp arms, doorways) blocks the way, so lower it for miniature kits.", _navigation_group)
	_max_climb_edit = _add_line_edit("Climb", "0.25",
		"Highest step in meters the agents can climb between surfaces.", _navigation_group)

	var tools_label := _info_label("Use the scenes behind a GridMap's tiles: select a GridMap painted with a library made here, then pick one of these.")
	tools_label.text = "GridMap → scenes"
	box.add_child(tools_label)
	var spawner_button := Button.new()
	spawner_button.clip_text = true
	spawner_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	spawner_button.text = "Add scene spawner to GridMap"
	spawner_button.tooltip_text = "Adds a MeshToSceneGridSpawner under the selected GridMap. Keep painting with the GridMap as usual; when the game runs, every painted tile becomes its full scene — with scripts, lights, animations, attachment points and anything you added to the scene. Nothing changes in the editor. Undo with Ctrl+Z."
	spawner_button.pressed.connect(_on_add_spawner_pressed)
	box.add_child(spawner_button)
	_inputs.append(spawner_button)
	var bake_button := Button.new()
	bake_button.clip_text = true
	bake_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	bake_button.text = "Replace GridMap tiles with scenes"
	bake_button.tooltip_text = "Turns the selected GridMap's painted tiles into scene instances right now, in the editor: they appear in a new node next to the GridMap (which is hidden), so you can then edit each piece by hand. Use it once the layout is final. Undo with Ctrl+Z."
	bake_button.pressed.connect(_on_bake_grid_pressed)
	box.add_child(bake_button)
	_inputs.append(bake_button)


func _build_footer() -> void:
	add_child(HSeparator.new())

	_plan_label = RichTextLabel.new()
	_plan_label.bbcode_enabled = true
	_plan_label.fit_content = true
	_plan_label.scroll_active = false
	_plan_label.tooltip_text = "What Convert will do with the current settings, worked out without writing anything: new scenes, scenes updated in place, replaced, skipped (already exist) and unchanged (source not modified), plus the MeshLibrary items added, updated and kept."
	add_child(_plan_label)

	_problem_label = _info_label("What has to be fixed before Convert can run.")
	_problem_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_problem_label.add_theme_color_override("font_color", Color(COLOR_WARN))
	add_child(_problem_label)

	_convert_button = Button.new()
	_convert_button.clip_text = true
	_convert_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_convert_button.text = "Convert"
	_convert_button.tooltip_text = CONVERT_TOOLTIP
	_convert_button.pressed.connect(_on_convert_pressed)
	add_child(_convert_button)

	_status_label = _info_label("What the converter is doing right now.")
	_status_label.visible = false
	_status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_status_label)

	_progress = ProgressBar.new()
	_progress.tooltip_text = "Progress of the current run: files converted, then MeshLibrary items built."
	_progress.visible = false
	add_child(_progress)

	_show_button = Button.new()
	_show_button.clip_text = true
	_show_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_show_button.text = "Show in FileSystem"
	_show_button.tooltip_text = "Select the output folder in the FileSystem dock."
	_show_button.visible = false
	_show_button.pressed.connect(func() -> void: _navigate_to(_last_output_folder))
	add_child(_show_button)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.selection_enabled = true
	_log.custom_minimum_size = Vector2(0, 120) * _editor_scale()
	_log.tooltip_text = "Result of the last action. Click a res:// path to select that file in the FileSystem dock."
	_log.meta_clicked.connect(func(meta: Variant) -> void: _navigate_to(str(meta)))
	add_child(_log)


# --- UI construction helpers ------------------------------------------------

## Editor display scale (2.0 on most HiDPI screens); hard-coded sizes are multiplied by it.
func _editor_scale() -> float:
	return EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0


func _editor_icon(icon_name: String) -> Texture2D:
	if not Engine.is_editor_hint():
		return null
	return EditorInterface.get_editor_theme().get_icon(icon_name, "EditorIcons")


## A muted informational label whose tooltip shows on hover (labels ignore the
## mouse by default, which would hide the tooltip).
func _info_label(tooltip: String) -> Label:
	var label := Label.new()
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.add_theme_color_override("font_color", MUTED)
	return label


func _icon_button(icon_name: String, tooltip: String) -> Button:
	var button := Button.new()
	button.icon = _editor_icon(icon_name)
	button.flat = true
	button.tooltip_text = tooltip
	_inputs.append(button)
	return button


## Adds a foldable section — a header button with the title and a one-line
## summary of its settings — and returns the box its controls go into.
func _add_section(title: String) -> VBoxContainer:
	if not _sections.is_empty():
		_body.add_child(HSeparator.new())
	var header := HBoxContainer.new()
	var button := Button.new()
	button.text = title
	button.flat = true
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.add_theme_font_size_override("font_size", roundi(16 * _editor_scale()))
	button.tooltip_text = "%s\n\nClick to show or hide these settings." % SECTION_HELP.get(title, title)
	header.add_child(button)
	var summary := _info_label("")
	summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	summary.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	summary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	header.add_child(summary)
	_body.add_child(header)

	var content := VBoxContainer.new()
	_body.add_child(content)
	_sections[title] = {"button": button, "content": content, "summary": summary}
	button.pressed.connect(func() -> void:
		_set_folded(title, content.visible)
		_save_settings())
	_set_folded(title, title in FOLDED_BY_DEFAULT)
	return content


func _set_folded(title: String, folded: bool) -> void:
	var section: Dictionary = _sections[title]
	(section["content"] as Control).visible = not folded
	(section["button"] as Button).icon = _editor_icon("GuiTreeArrowRight" if folded else "GuiTreeArrowDown")


## Adds an inspector-style "Label | control" row and returns the control.
func _add_row(label_text: String, control: Control, tooltip: String, parent: Node) -> Control:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = label_text
	label.tooltip_text = tooltip
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_stretch_ratio = 0.85
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.clip_text = true
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	control.size_flags_stretch_ratio = 1.15
	control.tooltip_text = tooltip
	row.add_child(control)
	parent.add_child(row)
	return control


func _add_check(text: String, pressed: bool, tooltip: String, parent: Node) -> CheckBox:
	var check := CheckBox.new()
	check.text = text
	# Shrink with the dock (ellipsis) instead of forcing it wider; the tooltip
	# has the full text.
	check.clip_text = true
	check.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	check.button_pressed = pressed
	check.tooltip_text = tooltip
	check.toggled.connect(func(_p: bool) -> void: _on_changed())
	parent.add_child(check)
	_inputs.append(check)
	return check


## Adds a "Label | [LineEdit][...]" row whose button picks a folder (or, with
## [param pick_file], a resource file) and returns the LineEdit.
func _add_folder_row(label_text: String, tooltip: String, parent: Node, pick_file := false) -> LineEdit:
	var box := HBoxContainer.new()
	var edit := LineEdit.new()
	edit.placeholder_text = "res://..."
	edit.tooltip_text = tooltip
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.text_changed.connect(func(_t: String) -> void: _on_changed())
	box.add_child(edit)
	_inputs.append(edit)

	var browse := Button.new()
	browse.icon = _editor_icon("Load" if pick_file else "Folder")
	if browse.icon == null:
		browse.text = "..."
	if pick_file:
		browse.tooltip_text = "Browse for a file"
		browse.pressed.connect(_pick_file.bind(edit, EditorFileDialog.FILE_MODE_OPEN_FILE, "Select material map"))
	else:
		browse.tooltip_text = "Browse for a folder"
		browse.pressed.connect(_pick_folder.bind(edit))
	box.add_child(browse)
	_inputs.append(browse)

	_add_row(label_text, box, tooltip, parent)
	return edit


func _add_line_edit(label_text: String, value: String, tooltip: String, parent: Node) -> LineEdit:
	var edit := LineEdit.new()
	edit.text = value
	edit.text_changed.connect(func(_t: String) -> void: _on_changed())
	_inputs.append(edit)
	_add_row(label_text, edit, tooltip, parent)
	return edit


func _add_option(label_text: String, items: Array, tooltip: String, parent: Node) -> OptionButton:
	var option := OptionButton.new()
	# Size to the dock, not to the longest item, so long labels never widen it.
	option.fit_to_longest_item = false
	option.clip_text = true
	for item in items:
		option.add_item(item)
	option.item_selected.connect(func(_i: int) -> void: _on_changed())
	_inputs.append(option)
	_add_row(label_text, option, tooltip, parent)
	return option


const EXTENSION_HELP := {
	"fbx": "Include .fbx files (Autodesk FBX — most asset-store kits, Synty, Mixamo).",
	"glb": "Include .glb files (binary glTF — Kenney, Quaternius, Blender exports). Godot's best-supported format.",
	"gltf": "Include .gltf files (text glTF, usually with separate .bin and texture files).",
	"blend": "Include .blend files. Godot imports them only when Blender is installed and set in Editor Settings → FileSystem → Import → Blender. Leave off if you keep .blend sources next to exported .glb files, or every model is converted twice.",
	"dae": "Include .dae files (Collada — older tools and kits).",
	"obj": "Include .obj files (Wavefront). Godot imports each as a single mesh: no hierarchy, collision hints or sockets. Leave off if your .obj files sit next to .glb/.fbx copies.",
}


func _add_file_type_row(parent: Node) -> void:
	# Wraps onto more rows when the dock is narrow.
	var box := HFlowContainer.new()
	for ext in ["fbx", "glb", "gltf", "blend", "dae", "obj"]:
		var check := CheckBox.new()
		check.text = "." + ext
		check.button_pressed = ext in ["fbx", "glb", "gltf"]
		check.tooltip_text = EXTENSION_HELP[ext]
		check.custom_minimum_size.x = 70 * _editor_scale()
		check.toggled.connect(func(_p: bool) -> void: _on_changed())
		box.add_child(check)
		_inputs.append(check)
		_ext_checks[ext] = check
	box.tooltip_text = "Which model file formats to convert."
	parent.add_child(box)


## Adds a drop-down with one checkable entry per physics layer (named after
## Project Settings > Layer Names) and returns its button. The button text
## summarizes the selected layers, e.g. "1, 3".
func _add_layer_picker(label_text: String, tooltip: String, parent: Node) -> MenuButton:
	var button := MenuButton.new()
	button.flat = false
	button.clip_text = true
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var popup := button.get_popup()
	popup.hide_on_checkable_item_selection = false
	for layer in range(1, 33):
		var layer_name: String = ProjectSettings.get_setting("layer_names/3d_physics/layer_%d" % layer, "")
		popup.add_check_item("%d%s" % [layer, ("  " + layer_name) if not layer_name.is_empty() else ""], layer - 1)
	popup.id_pressed.connect(func(id: int) -> void:
		popup.set_item_checked(id, not popup.is_item_checked(id))
		_update_layer_text(button)
		_on_changed())
	_inputs.append(button)
	_add_row(label_text, button, tooltip, parent)
	return button


func _get_layer_bits(button: MenuButton) -> int:
	var popup := button.get_popup()
	var bits := 0
	for i in popup.item_count:
		if popup.is_item_checked(i):
			bits |= 1 << i
	return bits


func _set_layer_bits(button: MenuButton, bits: int) -> void:
	var popup := button.get_popup()
	for i in popup.item_count:
		popup.set_item_checked(i, (bits >> i) & 1 == 1)
	_update_layer_text(button)


func _update_layer_text(button: MenuButton) -> void:
	var popup := button.get_popup()
	var layers: PackedStringArray = []
	for i in popup.item_count:
		if popup.is_item_checked(i):
			layers.append(str(i + 1))
	button.text = ", ".join(layers) if not layers.is_empty() else "None"


# --- Reacting to changes ----------------------------------------------------

## Called whenever any setting changes: refreshes what depends on the settings
## and schedules a new preview of what Convert will do.
func _on_changed() -> void:
	if _applying or not _built:
		return
	_collision_group.visible = _collision_check.button_pressed
	_lod_group.visible = _handmade_lods_check.button_pressed
	_materials_group.visible = _material_mode_option.selected == MeshToSceneOptions.MaterialMode.SHARED_FOLDER
	_map_group.visible = _map_check.button_pressed
	_library_group.visible = _gen_library_check.button_pressed
	_auto_update_note.visible = _auto_update_check.button_pressed and _preset_path.is_empty()
	_navigation_group.visible = _navigation_check.button_pressed
	_occluder_group.visible = _occluders_check.button_pressed

	var options := _collect_options()
	_update_scan_count(options)
	_update_name_preview(options)
	_update_summaries(options)
	_update_preset_label(options)
	_refresh_convert_enabled(options)
	_plan_timer.start()


## Shows how many mesh files the source settings cover.
func _update_scan_count(options: MeshToSceneOptions) -> void:
	if options.source_folder.is_empty():
		_count_label.text = ""
	elif not DirAccess.dir_exists_absolute(options.source_folder):
		_count_label.text = "Folder not found"
	else:
		_count_label.text = "Found: %d mesh file(s)" % MeshToSceneConverter.gather_files(options).size()
	_count_label.visible = not _count_label.text.is_empty()


## Shows what the name template produces for the first mesh file in the source.
func _update_name_preview(options: MeshToSceneOptions) -> void:
	var sample_file := "res://kit/walls/wall_kit.glb"
	if not options.source_folder.is_empty() and DirAccess.dir_exists_absolute(options.source_folder):
		var files := MeshToSceneConverter.gather_files(options)
		if not files.is_empty():
			sample_file = files[0]
	_name_preview_label.text = "e.g. %s.tscn" % MeshToSceneConverter.format_name(options, "MeshName", sample_file, 0)


## One-line summaries in the section headers, so folded sections still tell
## what they are set to.
func _update_summaries(options: MeshToSceneOptions) -> void:
	var file_count := MeshToSceneConverter.gather_files(options).size() if DirAccess.dir_exists_absolute(options.source_folder) and not options.source_folder.is_empty() else -1
	_set_summary("Source", "%d files" % file_count if file_count >= 0 else "not set")
	var existing: String = ["update", "replace", "skip"][options.existing_scenes]
	var output := "%s · %s" % [options.output_folder.get_file() if not options.output_folder.is_empty() else "not set", existing]
	if options.auto_update:
		output += " · auto"
	_set_summary("Output", output)
	var collision := "model collision" if options.collision_from_source else "no collision"
	if options.add_collision:
		collision = (["trimesh", "convex", "box", "sphere", "capsule", "cylinder", "multi-convex"] as Array)[options.collision_type]
	var root: String = ["mesh root", "static body", "rigid body", "animatable body", "area"][options.scene_root]
	_set_summary("Scene", "%s · %s" % [root, collision])
	var lods: PackedStringArray = []
	if options.generate_lods:
		lods.append("auto")
	if options.handmade_lods:
		lods.append("hand-made")
	_set_summary("LOD", " + ".join(lods) if not lods.is_empty() else "off")
	var materials := "shared" if options.material_mode == MeshToSceneOptions.MaterialMode.SHARED_FOLDER else "per scene"
	if not options.material_map_path.is_empty():
		materials += " + map"
	_set_summary("Materials", materials)
	_set_summary("MeshLibrary", options.library_file_name if options.generate_mesh_library else "off")


func _set_summary(title: String, text: String) -> void:
	var summary: Label = _sections[title]["summary"]
	summary.text = text
	summary.tooltip_text = "%s settings at a glance: %s\nClick the %s header to change them." % [title, text, title]


## The Convert button is usable only with valid settings and no run in progress;
## otherwise the footer says what is missing.
func _refresh_convert_enabled(options: MeshToSceneOptions = null) -> void:
	if _running:
		# While running the button is Cancel.
		_convert_button.disabled = _cancel_requested
		return
	if options == null:
		options = _collect_options()
	var problem := options.validate()
	_problem_label.text = problem
	_problem_label.visible = not problem.is_empty()
	_convert_button.disabled = not problem.is_empty()


func _on_plan_timer() -> void:
	_save_settings()
	_run_plan()


## Previews what Convert would do with the current settings. Superseded
## previews (settings changed meanwhile, or a conversion started) are dropped.
func _run_plan() -> void:
	if _running:
		return
	var options := _collect_options()
	if not options.validate().is_empty():
		_plan_label.text = ""
		return
	_plan_generation += 1
	var generation := _plan_generation
	_plan_label.text = "[color=%s]Checking what Convert will do…[/color]" % COLOR_MUTED
	var plan: Dictionary = await MeshToSceneConverter.plan(options,
		func() -> bool: return generation == _plan_generation and not _running)
	if plan.is_empty() or generation != _plan_generation:
		return
	_plan_label.text = _format_plan(plan, options)


func _format_plan(plan: Dictionary, options: MeshToSceneOptions) -> String:
	if plan["files"] == 0:
		return "[color=%s]No mesh files found.[/color]" % COLOR_WARN
	var parts: PackedStringArray = []
	var counts := [
		[plan["new"] + plan["animated_new"], "new"],
		[plan["update"], "updated"],
		[plan["replace"] + plan["animated_replace"], "replaced"],
		[plan["skip"] + plan["animated_skip"], "skipped"],
		[plan["animated_kept"] + plan["unchanged"], "unchanged"],
	]
	for count in counts:
		if count[0] > 0:
			parts.append("%d %s" % count)
	var lines: PackedStringArray = []
	lines.append("Convert: " + (" · ".join(parts) if not parts.is_empty() else "nothing to do"))
	if options.generate_mesh_library:
		var library := "%d new · %d updated" % [plan["library_new"], plan["library_updated"]]
		if plan["library_kept"] > 0:
			library += " · %d kept" % plan["library_kept"]
		lines.append("Library: " + library)
	if plan.get("format_duplicates", 0) > 0:
		lines.append("[color=%s]⚠ %d model(s) are here in several formats (e.g. %s) and would be converted once per format — keep one format ticked under Source.[/color]" % [COLOR_WARN, plan["format_duplicates"], (plan["format_duplicate_examples"] as Array)[0]])
	if plan["duplicates"] > 0:
		lines.append("[color=%s]⚠ %d mesh(es) share a scene name with another — add {file} or {index} to the name.[/color]" % [COLOR_WARN, plan["duplicates"]])
	if plan["conflicts"] > 0:
		lines.append("[color=%s]⚠ %d existing scene(s) are not based on their animated model and will be left alone.[/color]" % [COLOR_WARN, plan["conflicts"]])
	return "\n".join(lines)


## Clears the log; it stays hidden until a run or an action has something to say.
func _show_hint() -> void:
	_set_log("")


func _set_log(text: String) -> void:
	_log.text = text
	_log.visible = not text.is_empty()


func _set_running(running: bool) -> void:
	_running = running
	for control in _inputs:
		_set_control_enabled(control, not running)
	_convert_button.text = "Cancel" if running else "Convert"
	_convert_button.tooltip_text = CANCEL_TOOLTIP if running else CONVERT_TOOLTIP
	if running:
		_cancel_requested = false
	_progress.visible = running
	_status_label.visible = running
	if running:
		_show_button.visible = false
		_progress.value = 0
		_plan_label.text = ""
	_refresh_convert_enabled()


func _set_control_enabled(control: Control, enabled: bool) -> void:
	if control is LineEdit:
		(control as LineEdit).editable = enabled
	elif control is BaseButton:
		(control as BaseButton).disabled = not enabled


# --- File pickers and navigation --------------------------------------------

func _pick_folder(target: LineEdit) -> void:
	# EditorFileDialog is only available inside the editor; guard just in case.
	if _editor_base == null:
		return
	var dialog := EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	dialog.access = EditorFileDialog.ACCESS_RESOURCES
	dialog.title = "Select folder"
	_editor_base.add_child(dialog)
	dialog.dir_selected.connect(func(dir: String) -> void:
		target.text = dir
		_on_changed()
		dialog.queue_free())
	dialog.canceled.connect(func() -> void: dialog.queue_free())
	dialog.popup_centered_ratio(0.5)


## Opens a resource file dialog; the chosen path goes into [param target] (if
## any) and is passed to [param on_done].
func _pick_file(target: LineEdit, mode: EditorFileDialog.FileMode, title: String, on_done := Callable()) -> void:
	if _editor_base == null:
		return
	var dialog := EditorFileDialog.new()
	dialog.file_mode = mode
	dialog.access = EditorFileDialog.ACCESS_RESOURCES
	dialog.add_filter("*.tres", "Text resource")
	dialog.add_filter("*.res", "Binary resource")
	dialog.title = title
	_editor_base.add_child(dialog)
	dialog.file_selected.connect(func(path: String) -> void:
		if target != null:
			target.text = path
			_on_changed()
		dialog.queue_free()
		if on_done.is_valid():
			on_done.call(path))
	dialog.canceled.connect(func() -> void: dialog.queue_free())
	dialog.popup_centered_ratio(0.5)


## Selects a file or folder in the FileSystem dock.
func _navigate_to(path: String) -> void:
	if path.is_empty() or not Engine.is_editor_hint():
		return
	EditorInterface.get_file_system_dock().navigate_to_path(path)


# --- Presets ----------------------------------------------------------------

## Rebuilds the preset menu: every preset in the project (for switching
## between kits), then Load…, Save, Save As… and Detach.
func _fill_preset_menu() -> void:
	var popup := _preset_button.get_popup()
	popup.clear()
	_preset_menu_paths = _find_presets()
	for i in _preset_menu_paths.size():
		popup.add_radio_check_item(_preset_menu_paths[i].trim_prefix("res://"), i)
		popup.set_item_checked(i, _preset_menu_paths[i] == _preset_path)
	if not _preset_menu_paths.is_empty():
		popup.add_separator()
	popup.add_item("Load Preset…", PRESET_LOAD)
	popup.add_item("Save" if not _preset_path.is_empty() else "Save as Preset…", PRESET_SAVE)
	if not _preset_path.is_empty():
		popup.add_item("Save As…", PRESET_SAVE_AS)
		popup.add_item("Detach (keep settings)", PRESET_DETACH)


func _on_preset_menu(id: int) -> void:
	match id:
		PRESET_LOAD:
			_pick_file(null, EditorFileDialog.FILE_MODE_OPEN_FILE, "Load Mesh to Scene preset", _load_preset)
		PRESET_SAVE:
			if _preset_path.is_empty():
				_on_preset_menu(PRESET_SAVE_AS)
			else:
				_save_preset()
		PRESET_SAVE_AS:
			_pick_file(null, EditorFileDialog.FILE_MODE_SAVE_FILE, "Save Mesh to Scene preset", func(path: String) -> void:
				_preset_path = path
				_save_preset())
		PRESET_DETACH:
			_preset_path = ""
			_preset_state = {}
			_on_changed()
		_:
			if id >= 0 and id < _preset_menu_paths.size():
				_load_preset(_preset_menu_paths[id])


## Every MeshToSceneOptions resource in the project, sorted by path.
func _find_presets() -> PackedStringArray:
	var found: PackedStringArray = []
	if Engine.is_editor_hint():
		_collect_presets(EditorInterface.get_resource_filesystem().get_filesystem(), found)
	found.sort()
	return found


func _collect_presets(dir: EditorFileSystemDirectory, found: PackedStringArray) -> void:
	if dir == null:
		return
	for i in dir.get_file_count():
		var path := dir.get_file_path(i)
		if dir.get_file_type(i) == "Resource" and path.get_extension() == "tres" and _is_preset_file(path):
			found.append(path)
	for i in dir.get_subdir_count():
		_collect_presets(dir.get_subdir(i), found)


## Reads only the header line of a .tres to tell whether it is a preset.
func _is_preset_file(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_line().contains("script_class=\"MeshToSceneOptions\"")


func _load_preset(path: String) -> void:
	var preset := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE) as MeshToSceneOptions
	if preset == null:
		_set_log("[color=%s]%s is not a Mesh to Scene preset.[/color]" % [COLOR_ERROR, path])
		return
	_apply_options(preset)
	_preset_path = path
	_preset_state = _options_to_dict(preset)
	_on_changed()
	_set_log("Loaded preset %s" % _link(path))


func _save_preset() -> void:
	var options := _collect_options()
	var error := ResourceSaver.save(options, _preset_path)
	if error != OK:
		_set_log("[color=%s]Could not save preset %s (error %d)[/color]" % [COLOR_ERROR, _preset_path, error])
		return
	_rescan_filesystem()
	_preset_state = _options_to_dict(options)
	_on_changed()
	_set_log("Saved preset %s" % _link(_preset_path))


## Rescans the project so a file saved into a new folder (a preset, a map) is
## indexed. A scan already running started before the file existed and would
## miss it, and scan() is ignored while one runs — so wait for it, then scan.
func _rescan_filesystem() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if fs.is_scanning():
		await fs.filesystem_changed
	fs.scan()


func _update_preset_label(options: MeshToSceneOptions) -> void:
	if _preset_path.is_empty():
		_preset_button.text = "Preset: none"
		_preset_button.tooltip_text = "Settings are only remembered for you. Save them as a preset (.tres) to keep them in the project, share them with your team and switch between kits."
		return
	var modified := _options_to_dict(options) != _preset_state
	_preset_button.text = "Preset: %s%s" % [_preset_path.get_file().get_basename(), " (modified)" if modified else ""]
	_preset_button.tooltip_text = _preset_path + ("\nSettings differ from the saved preset — choose Save to update it." if modified else "")


## Every exported setting of [param options] as name -> value.
func _options_to_dict(options: MeshToSceneOptions) -> Dictionary:
	var result := {}
	for property in options.get_property_list():
		if property["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and property["usage"] & PROPERTY_USAGE_STORAGE:
			result[property["name"]] = options.get(property["name"])
	return result


# --- Materials --------------------------------------------------------------

## Fills the material map with every material name found in the source files,
## creating the map file first if needed, then opens it in the Inspector.
func _on_create_map_pressed() -> void:
	var options := _collect_options()
	if options.source_folder.is_empty() or not DirAccess.dir_exists_absolute(options.source_folder):
		_set_log("[color=%s]Set a valid source folder first.[/color]" % COLOR_ERROR)
		return
	var path := _material_map_edit.text.strip_edges()
	if path.is_empty():
		_pick_file(_material_map_edit, EditorFileDialog.FILE_MODE_SAVE_FILE, "Create material map",
			func(_p: String) -> void: _on_create_map_pressed())
		return

	var map: MeshToSceneMaterialMap
	if ResourceLoader.exists(path):
		map = load(path) as MeshToSceneMaterialMap
		if map == null:
			_set_log("[color=%s]%s is not a material map.[/color]" % [COLOR_ERROR, path])
			return
	else:
		map = MeshToSceneMaterialMap.new()

	var added := map.add_missing(MeshToSceneConverter.collect_material_names(options))
	var error := ResourceSaver.save(map, path)
	if error != OK:
		_set_log("[color=%s]Could not save %s (error %d)[/color]" % [COLOR_ERROR, path, error])
		return
	EditorInterface.get_resource_filesystem().update_file(path)
	EditorInterface.edit_resource(load(path))
	_on_changed()
	_set_log("Material map %s: %d name(s) added, %d total. Assign replacements in the Inspector." % [_link(path), added, map.entries.size()])


# --- GridMap → scenes -------------------------------------------------------

## Set by the plugin; used so the GridMap tools can be undone.
var undo_redo: EditorUndoRedoManager


## The GridMap selected in the editor, or null (with an explanation in the log).
func _selected_grid() -> GridMap:
	for node in EditorInterface.get_selection().get_selected_nodes():
		if node is GridMap:
			if not MeshToSceneGridScenes.has_scenes((node as GridMap).mesh_library):
				_set_log("[color=%s]%s uses a MeshLibrary that was not built by Mesh to Scene (or before this version), so its tiles have no scenes. Convert the kit with Generate MeshLibrary on, then try again.[/color]" % [COLOR_WARN, node.name])
				return null
			return node
	_set_log("[color=%s]Select a GridMap in the Scene dock first.[/color]" % COLOR_WARN)
	return null


func _on_add_spawner_pressed() -> void:
	var grid := _selected_grid()
	if grid == null:
		return
	var spawner := MeshToSceneGridSpawner.new()
	spawner.name = "SceneSpawner"
	var root := EditorInterface.get_edited_scene_root()
	undo_redo.create_action("Add GridMap scene spawner")
	undo_redo.add_do_method(grid, "add_child", spawner, true)
	undo_redo.add_do_property(spawner, "owner", root)
	undo_redo.add_do_reference(spawner)
	undo_redo.add_undo_method(grid, "remove_child", spawner)
	undo_redo.commit_action()
	_set_log("Added %s under %s: in the running game its tiles become their scenes." % [spawner.name, grid.name])


func _on_bake_grid_pressed() -> void:
	var grid := _selected_grid()
	if grid == null:
		return
	var root := EditorInterface.get_edited_scene_root()
	var holder := Node3D.new()
	holder.name = "%sScenes" % grid.name
	holder.transform = grid.transform
	# Instance without touching the grid yet; clearing it happens via visibility
	# so undo can bring the tiles back exactly.
	var nodes := MeshToSceneGridScenes.instance_cells(grid, holder)
	if nodes.is_empty():
		holder.free()
		_set_log("[color=%s]No painted tile of %s has a scene.[/color]" % [COLOR_WARN, grid.name])
		return
	undo_redo.create_action("Replace GridMap tiles with scenes")
	undo_redo.add_do_method(grid.get_parent(), "add_child", holder, true)
	undo_redo.add_do_method(self, "_own_tree", holder, root)
	undo_redo.add_do_property(grid, "visible", false)
	undo_redo.add_do_reference(holder)
	undo_redo.add_undo_property(grid, "visible", grid.visible)
	undo_redo.add_undo_method(grid.get_parent(), "remove_child", holder)
	undo_redo.commit_action()
	_set_log("Placed %d scene(s) in %s and hid %s. Ctrl+Z undoes it." % [nodes.size(), holder.name, grid.name])


## Makes [param node] and its direct children (scene instances) part of the
## edited scene, so they are saved with it.
func _own_tree(node: Node, owner_node: Node) -> void:
	node.owner = owner_node
	for child in node.get_children():
		child.owner = owner_node


# --- Conversion -------------------------------------------------------------

func _on_convert_pressed() -> void:
	if _running:
		_cancel_requested = true
		_convert_button.text = "Cancelling…"
		_refresh_convert_enabled()
		return
	var options := _collect_options()
	var error := options.validate()
	if not error.is_empty():
		_refresh_convert_enabled(options)
		return

	_save_settings()
	_last_output_folder = options.output_folder
	_set_log("")
	_plan_generation += 1
	_set_running(true)

	var report := await _run_conversion(options)
	_show_report(report)
	_run_plan()


## Runs a conversion with progress and Cancel, then refreshes the editor.
func _run_conversion(options: MeshToSceneOptions) -> MeshToSceneReport:
	_set_running(true)
	var report: MeshToSceneReport = await MeshToSceneConverter.convert(options, _on_progress,
		func() -> bool: return not _cancel_requested)
	_set_running(false)

	# Refresh the FileSystem dock so the newly created scenes appear right away —
	# Godot does not rescan on its own after files are written to disk.
	if not report.created_scenes.is_empty() or not report.animated_scenes.is_empty():
		EditorInterface.get_resource_filesystem().scan()
		_reload_open_scenes(report)
	return report


# --- Auto-update on re-import -----------------------------------------------

## Called by the plugin when the editor re-imports files. Collected for a
## moment (re-imports come in bursts), then matched against the presets.
func on_resources_reimported(paths: PackedStringArray) -> void:
	_reimported.append_array(paths)
	_reimport_timer.start()


## Re-converts, one after another, every preset with "Re-convert on re-import"
## whose source folder contains a re-imported file.
func _on_reimport_timer() -> void:
	if _running:
		_reimport_timer.start()
		return
	var paths := _reimported
	_reimported = PackedStringArray()
	for preset_path in _find_presets():
		var preset := ResourceLoader.load(preset_path, "", ResourceLoader.CACHE_MODE_REPLACE) as MeshToSceneOptions
		if preset == null or not preset.auto_update or not preset.validate().is_empty():
			continue
		var sources := MeshToSceneConverter.gather_files(preset)
		var touched := false
		for path in paths:
			touched = touched or path in sources
		if not touched:
			continue
		var report := await _run_conversion(preset)
		_show_report(report, "Auto-update with %s after re-import:" % _link(preset_path))
	_run_plan()


## Scenes open in the editor still hold the old version; reload the ones this run
## rewrote so saving them later does not undo the update.
func _reload_open_scenes(report: MeshToSceneReport) -> void:
	var rewritten := report.updated + report.overwritten
	for path in EditorInterface.get_open_scenes():
		if path in rewritten:
			EditorInterface.reload_scene_from_path(path)


func _on_progress(done: int, total: int, message: String) -> void:
	_spin = (_spin + 1) % SPINNER_FRAMES.size()
	_status_label.text = "%s %s" % [SPINNER_FRAMES[_spin], message]
	_progress.max_value = maxi(total, 1)
	_progress.value = done


func _show_report(report: MeshToSceneReport, header := "") -> void:
	var lines: PackedStringArray = []
	if not header.is_empty():
		lines.append(header)
	if report.cancelled:
		lines.append("[color=%s]Cancelled.[/color] New: %d" % [COLOR_WARN, report.new_scene_count()])
	else:
		lines.append("[color=%s]Done.[/color] New: %d" % [COLOR_OK, report.new_scene_count()])
	if report.updated.size() > 0:
		lines.append("Updated: %d" % report.updated.size())
	if report.overwritten.size() > 0:
		lines.append("Replaced: %d" % report.overwritten.size())
	if report.skipped_existing.size() > 0:
		lines.append("Skipped (already exist): %d" % report.skipped_existing.size())
	if report.unchanged.size() > 0:
		lines.append("Unchanged (source not modified): %d" % report.unchanged.size())
	if report.animated_scenes.size() > 0:
		lines.append("Animated (inherited) scenes: %d" % report.animated_scenes.size())
	if report.skipped_files.size() > 0:
		lines.append("Skipped (no mesh): %d" % report.skipped_files.size())
	if report.materials_extracted.size() > 0:
		lines.append("Materials extracted: %d" % report.materials_extracted.size())
	if not report.library_path.is_empty():
		lines.append("MeshLibrary: %s" % report.library_path)
		lines.append(report.library_line())
		if report.navigation_baked > 0:
			lines.append("Navigation meshes: %d" % report.navigation_baked)
		if not report.grid_hint.is_empty():
			lines.append("[color=%s]ⓘ %s[/color]" % [COLOR_INFO, report.grid_hint])
	for tip in report.tips:
		lines.append("[color=%s]ⓘ %s[/color]" % [COLOR_INFO, tip])
	for w in report.warnings:
		lines.append("[color=%s]⚠ %s[/color]" % [COLOR_WARN, w])
	for e in report.errors:
		lines.append("[color=%s]✖ %s[/color]" % [COLOR_ERROR, e])

	_set_log(_linkify("\n".join(lines)))
	_show_button.visible = not report.created_scenes.is_empty() or not report.animated_scenes.is_empty()


## Turns every res:// path in [param text] into a link that selects it in the
## FileSystem dock.
func _linkify(text: String) -> String:
	var regex := RegEx.create_from_string("res://[^\\s,;\"'()\\[\\]]*[^\\s,;\"'()\\[\\].]")
	var result := ""
	var last := 0
	for match in regex.search_all(text):
		result += text.substr(last, match.get_start() - last) + _link(match.get_string())
		last = match.get_end()
	return result + text.substr(last)


func _link(path: String) -> String:
	return "[url=%s]%s[/url]" % [path, path]


# --- Options <-> controls and persistence -----------------------------------

func _selected_extensions() -> PackedStringArray:
	var extensions: PackedStringArray = []
	for ext in _ext_checks:
		if (_ext_checks[ext] as CheckBox).button_pressed:
			extensions.append(ext)
	return extensions


## Reads every control into a new options object.
func _collect_options() -> MeshToSceneOptions:
	var options := MeshToSceneOptions.new()
	options.source_folder = _source_edit.text.strip_edges()
	options.recursive = _recursive_check.button_pressed
	options.extensions = _selected_extensions()
	# OptionButton item order matches the enum value order, so the selected
	# index maps straight onto the enum (enum values are plain ints).
	options.animated_mode = _animated_option.selected

	options.output_folder = _output_edit.text.strip_edges()
	options.output_layout = _layout_option.selected
	options.name_template = _name_template_edit.text.strip_edges()
	options.existing_scenes = _existing_option.selected
	options.external_meshes = _external_meshes_check.button_pressed
	options.skip_unchanged = _skip_unchanged_check.button_pressed
	options.auto_update = _auto_update_check.button_pressed

	options.scene_root = _scene_root_option.selected
	options.pivot = _pivot_option.selected
	options.physics_material_path = _physics_material_edit.text.strip_edges()
	options.keep_sockets = _sockets_check.button_pressed
	options.occluders = _occluders_check.button_pressed
	options.occluder_min_size = _parse_positive(_occluder_min_edit.text, 1.0)
	options.collision_from_source = _source_collision_check.button_pressed
	options.add_collision = _collision_check.button_pressed
	options.collision_type = _collision_type_option.selected
	options.collision_layer = _get_layer_bits(_layer_picker)
	options.collision_mask = _get_layer_bits(_mask_picker)

	options.generate_lods = _generate_lods_check.button_pressed
	options.handmade_lods = _handmade_lods_check.button_pressed
	options.lod_distances = _parse_distances(_lod_distances_edit.text)

	options.material_mode = _material_mode_option.selected
	options.materials_folder = _materials_folder_edit.text.strip_edges()
	options.material_map_path = _material_map_edit.text.strip_edges() if _map_check.button_pressed else ""

	options.generate_mesh_library = _gen_library_check.button_pressed
	options.library_path = _library_path_edit.text.strip_edges()
	var library_name := _library_name_edit.text.strip_edges()
	if not library_name.is_empty() and library_name.get_extension().to_lower() not in ["tres", "res"]:
		library_name += ".tres"
	options.library_file_name = library_name
	options.library_previews = _previews_check.button_pressed
	options.library_navigation = _navigation_check.button_pressed
	options.library_per_folder = _library_per_folder_check.button_pressed
	options.library_shadows = _shadows_option.selected
	options.navigation_agent_height = _parse_positive(_agent_height_edit.text, 1.5)
	options.navigation_max_climb = _parse_positive(_max_climb_edit.text, 0.25)
	return options


func _parse_positive(text: String, fallback: float) -> float:
	var value := text.strip_edges()
	return value.to_float() if value.is_valid_float() and value.to_float() > 0.0 else fallback


## Fills every control from [param options].
func _apply_options(options: MeshToSceneOptions) -> void:
	_applying = true
	_source_edit.text = options.source_folder
	_recursive_check.button_pressed = options.recursive
	for ext in _ext_checks:
		(_ext_checks[ext] as CheckBox).button_pressed = ext in options.extensions
	_animated_option.selected = options.animated_mode

	_output_edit.text = options.output_folder
	_layout_option.selected = options.output_layout
	_name_template_edit.text = options.name_template
	_existing_option.selected = options.existing_scenes
	_external_meshes_check.button_pressed = options.external_meshes
	_skip_unchanged_check.button_pressed = options.skip_unchanged
	_auto_update_check.button_pressed = options.auto_update

	_scene_root_option.selected = options.scene_root
	_pivot_option.selected = options.pivot
	_physics_material_edit.text = options.physics_material_path
	_sockets_check.button_pressed = options.keep_sockets
	_occluders_check.button_pressed = options.occluders
	_occluder_min_edit.text = MeshToSceneConverter.format_number(options.occluder_min_size)
	_source_collision_check.button_pressed = options.collision_from_source
	_collision_check.button_pressed = options.add_collision
	_collision_type_option.selected = options.collision_type
	_set_layer_bits(_layer_picker, options.collision_layer)
	_set_layer_bits(_mask_picker, options.collision_mask)

	_generate_lods_check.button_pressed = options.generate_lods
	_handmade_lods_check.button_pressed = options.handmade_lods
	_lod_distances_edit.text = ", ".join(Array(options.lod_distances).map(func(d: float) -> String: return MeshToSceneConverter.format_number(d)))

	_material_mode_option.selected = options.material_mode
	_materials_folder_edit.text = options.materials_folder
	_map_check.button_pressed = not options.material_map_path.is_empty()
	if not options.material_map_path.is_empty():
		_material_map_edit.text = options.material_map_path

	_gen_library_check.button_pressed = options.generate_mesh_library
	_library_path_edit.text = options.library_path
	_library_name_edit.text = options.library_file_name
	_previews_check.button_pressed = options.library_previews
	_navigation_check.button_pressed = options.library_navigation
	_library_per_folder_check.button_pressed = options.library_per_folder
	_shadows_option.selected = options.library_shadows
	_agent_height_edit.text = MeshToSceneConverter.format_number(options.navigation_agent_height)
	_max_climb_edit.text = MeshToSceneConverter.format_number(options.navigation_max_climb)
	_applying = false


## Parses "20, 50, 100" into positive distances, ignoring anything that is not a number.
func _parse_distances(text: String) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	for part in text.replace(";", ",").split(",", false):
		var value := part.strip_edges()
		if value.is_valid_float() and value.to_float() > 0.0:
			result.append(value.to_float())
	return result


func _save_settings() -> void:
	var config := ConfigFile.new()
	var values := _options_to_dict(_collect_options())
	for key in values:
		config.set_value(OPTIONS_SECTION, key, values[key])
	config.set_value(UI_SECTION, "preset_path", _preset_path)
	config.set_value(UI_SECTION, "material_map_text", _material_map_edit.text)
	for title in _sections:
		config.set_value(UI_SECTION, "folded_" + title, not (_sections[title]["content"] as Control).visible)
	config.save(settings_path)


func _load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(settings_path) != OK:
		return
	var options := MeshToSceneOptions.new()
	var known := _options_to_dict(options)
	if config.has_section(OPTIONS_SECTION):
		for key in config.get_section_keys(OPTIONS_SECTION):
			if not known.has(key):
				continue
			var value: Variant = config.get_value(OPTIONS_SECTION, key)
			# Version 1.1 development builds stored the distances as text.
			if key == "lod_distances" and value is String:
				value = _parse_distances(value)
			options.set(key, value)
	_apply_options(options)
	_material_map_edit.text = config.get_value(UI_SECTION, "material_map_text", _material_map_edit.text)

	_preset_path = config.get_value(UI_SECTION, "preset_path", "")
	if not _preset_path.is_empty():
		var preset := ResourceLoader.load(_preset_path) as MeshToSceneOptions if ResourceLoader.exists(_preset_path) else null
		if preset == null:
			_preset_path = ""
		else:
			_preset_state = _options_to_dict(preset)
	for title in _sections:
		_set_folded(title, config.get_value(UI_SECTION, "folded_" + title, title in FOLDED_BY_DEFAULT))
