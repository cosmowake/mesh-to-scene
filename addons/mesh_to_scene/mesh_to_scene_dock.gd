@tool
extends VBoxContainer

## Editor dock UI for the batch mesh-to-scene converter.
##
## All controls are created in code (in [method _ready]) so the whole panel
## lives in one file and stays easy to adjust. The dock only gathers user input
## into a [MeshToSceneOptions] and hands it to [MeshToSceneConverter]; it holds
## no conversion logic of its own.

## Where the last-used settings are stored, so they survive editor restarts.
const SETTINGS_PATH := "user://mesh_to_scene.cfg"

## Braille frames used for the little "working" spinner.
const SPINNER_FRAMES := ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

## Editor base control, set by the plugin, used to parent folder-pick dialogs.
var _editor_base: Control

var _source_edit: LineEdit
var _recursive_check: CheckBox
var _ext_checks: Dictionary = {} # extension (String) -> CheckBox
var _count_label: Label

var _collision_check: CheckBox
var _collision_group: VBoxContainer
var _collision_type_option: OptionButton
var _layer_picker: MenuButton
var _mask_picker: MenuButton
var _scene_root_option: OptionButton
var _animated_option: OptionButton

var _name_template_edit: LineEdit
var _name_preview_label: Label

var _generate_lods_check: CheckBox
var _handmade_lods_check: CheckBox
var _lod_distances_edit: LineEdit

var _material_mode_option: OptionButton
var _materials_group: VBoxContainer
var _materials_folder_edit: LineEdit
var _material_map_edit: LineEdit

var _output_edit: LineEdit
var _layout_option: OptionButton
var _existing_option: OptionButton

var _gen_library_check: CheckBox
var _library_group: VBoxContainer
var _library_path_edit: LineEdit
var _library_name_edit: LineEdit
var _previews_check: CheckBox

var _convert_button: Button
var _progress: ProgressBar
var _status_label: Label
var _open_folder_button: Button
var _log: RichTextLabel

## Every control that must be disabled while a conversion runs.
var _inputs: Array[Control] = []
var _running := false
var _spin := 0
var _last_output_folder := ""


func set_editor_base_control(base: Control) -> void:
	_editor_base = base


func _ready() -> void:
	add_theme_constant_override("separation", 6)

	_add_heading("Source")
	_source_edit = _add_folder_row("Source folder", "", "Folder to scan for mesh files.")
	_source_edit.text_changed.connect(func(_t: String) -> void:
		_refresh_convert_enabled()
		_update_scan_count())
	_recursive_check = _add_check("Scan recursively", true, "Also scan every sub-folder of the source folder.")
	_recursive_check.toggled.connect(func(_p: bool) -> void: _update_scan_count())
	_add_file_type_row()

	_count_label = Label.new()
	_count_label.add_theme_color_override("font_color", Color(0.6, 0.63, 0.72))
	add_child(_count_label)

	_add_separator()
	_add_heading("Scene")
	_scene_root_option = _add_option("Scene root", ["MeshInstance3D", "StaticBody3D"],
		"Root node of each generated scene.\nMeshInstance3D: collision (if any) is nested in a StaticBody3D.\nStaticBody3D: the mesh and collision are its children.")
	_animated_option = _add_option("Animated models", ["Bake as static", "Inherited scene"],
		"Files with a skeleton or an AnimationPlayer.\nBake as static meshes: same as any other file — one static scene per mesh, animation is dropped.\nInherited scene: one scene per file that inherits the imported model (like Scene → New Inherited Scene). Skeleton, skin and AnimationPlayer are kept, and re-imports update it automatically. Collision, LOD, materials and the MeshLibrary do not apply to it.")
	_name_template_edit = _add_line_edit("Name template", "{name}",
		"Name of each scene and MeshLibrary item.\nTokens: {name} mesh node name, {file} source file name, {folder} source folder name, {index} mesh number within its file.")
	_name_template_edit.text_changed.connect(func(_t: String) -> void: _update_name_preview())
	_name_preview_label = Label.new()
	_name_preview_label.add_theme_color_override("font_color", Color(0.6, 0.63, 0.72))
	add_child(_name_preview_label)
	_collision_check = _add_check("Add collision", false, "Generate a collision shape for each mesh.")
	_collision_check.toggled.connect(_on_collision_toggled)
	_collision_group = VBoxContainer.new()
	add_child(_collision_group)
	_collision_type_option = _add_option("Collision type", ["Trimesh (exact)", "Convex (hull)"],
		"Trimesh: exact concave shape following the geometry — best for static level pieces.\nConvex: simplified convex hull — cheaper, but ignores holes and concave detail.",
		_collision_group)
	_layer_picker = _add_layer_picker("Collision layer",
		"Physics layers the generated StaticBody3D is on.", _collision_group)
	_mask_picker = _add_layer_picker("Collision mask",
		"Physics layers the generated StaticBody3D detects.", _collision_group)
	_set_layer_bits(_layer_picker, 1)
	_set_layer_bits(_mask_picker, 1)

	_add_separator()
	_add_heading("LOD")
	_generate_lods_check = _add_check("Generate LODs", true,
		"Build automatic level-of-detail versions of every mesh, like Godot's importer does.\nNeeded because baking the import transform drops the importer's own LODs.")
	_handmade_lods_check = _add_check("Hand-made LODs (_LODn)", false,
		"Group meshes named Name_LOD0, Name_LOD1… from the same file into one scene \"Name\". The LODs switch by camera distance (visibility ranges). Collision and the MeshLibrary item use LOD0.")
	_handmade_lods_check.toggled.connect(func(pressed: bool) -> void: _lod_distances_edit.get_parent().visible = pressed)
	var lod_group := VBoxContainer.new()
	add_child(lod_group)
	_lod_distances_edit = _add_line_edit("Switch distances (m)", "20, 50, 100",
		"Camera distance where LOD0 switches to LOD1, LOD1 to LOD2, and so on. Missing values double the last one.", lod_group)

	_add_separator()
	_add_heading("Materials")
	_material_mode_option = _add_option("Storage", ["Keep in each scene", "Shared folder"],
		"Keep in each scene: every scene embeds its own copy of the source materials.\nShared folder: each material is saved once as <name>.tres in one folder and shared by every scene. A file that already exists there is reused as is, so you can tweak shared materials and re-run safely.")
	_material_mode_option.item_selected.connect(func(_i: int) -> void: _on_material_mode_changed())
	_materials_group = VBoxContainer.new()
	add_child(_materials_group)
	_materials_folder_edit = _add_folder_row("Materials folder", "",
		"Folder holding the shared materials, e.g. res://materials.", _materials_group)
	_material_map_edit = _add_folder_row("Material map (optional)", "",
		"A Mesh to Scene material map: replaces source materials by name with materials of your choice. Takes priority over the shared folder.",
		self, true)
	var create_map := Button.new()
	create_map.text = "Create / fill map from source"
	create_map.tooltip_text = "Write every material name found in the source files into the map (creating it if needed) and open it in the Inspector, ready for you to assign replacements."
	create_map.pressed.connect(_on_create_map_pressed)
	add_child(create_map)
	_inputs.append(create_map)

	_add_separator()
	_add_heading("Output")
	_output_edit = _add_folder_row("Output folder", "", "Folder where the generated scenes are saved.")
	_output_edit.text_changed.connect(func(_t: String) -> void: _refresh_convert_enabled())
	_layout_option = _add_option("Output layout", ["Mirror source folders", "Flatten into one folder"],
		"Mirror: recreate the source sub-folder structure under the output folder.\nFlatten: put every generated scene directly in the output folder.")
	_existing_option = _add_option("Existing scenes", ["Update (keep my edits)", "Replace", "Skip"],
		"What to do when a scene with the same name already exists.\nUpdate: refresh the mesh and collision, keep nodes and settings you added. The scene keeps its uid, so instances in your levels stay linked.\nReplace: rebuild the scene from scratch, discarding manual edits.\nSkip: leave it untouched and only create new scenes.")

	_add_separator()
	_add_heading("MeshLibrary")
	_gen_library_check = _add_check("Generate MeshLibrary", false,
		"Also build a MeshLibrary from the generated scenes, for use with a GridMap.")
	_gen_library_check.toggled.connect(_on_generate_library_toggled)
	_build_library_group()

	_add_separator()
	_convert_button = Button.new()
	_convert_button.text = "Convert"
	_convert_button.pressed.connect(_on_convert_pressed)
	add_child(_convert_button)

	_status_label = Label.new()
	_status_label.visible = false
	add_child(_status_label)

	_progress = ProgressBar.new()
	_progress.min_value = 0
	_progress.max_value = 100
	_progress.value = 0
	_progress.visible = false
	add_child(_progress)

	_open_folder_button = Button.new()
	_open_folder_button.text = "Open output folder"
	_open_folder_button.visible = false
	_open_folder_button.pressed.connect(_on_open_folder_pressed)
	add_child(_open_folder_button)

	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.custom_minimum_size = Vector2(0, 160) * _editor_scale()
	_log.selection_enabled = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_log)

	_load_settings()
	_on_material_mode_changed()
	_lod_distances_edit.get_parent().visible = _handmade_lods_check.button_pressed
	_update_name_preview()
	_on_collision_toggled(_collision_check.button_pressed)
	_on_generate_library_toggled(_gen_library_check.button_pressed)
	_refresh_convert_enabled()
	_update_scan_count()
	_show_hint()


# --- UI construction helpers ------------------------------------------------

## Editor display scale (2.0 on most HiDPI screens); hard-coded sizes are multiplied by it.
func _editor_scale() -> float:
	return EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0


func _add_heading(text: String) -> void:
	# A little breathing room above each section so groups read as distinct.
	var spacer := Control.new()
	spacer.custom_minimum_size = Vector2(0, 4) * _editor_scale()
	add_child(spacer)

	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", roundi(18 * _editor_scale()))
	label.add_theme_color_override("font_color", Color(0.92, 0.94, 1.0))
	add_child(label)


func _add_separator() -> void:
	add_child(HSeparator.new())


func _add_check(text: String, pressed: bool, tooltip := "", parent: Node = self) -> CheckBox:
	var check := CheckBox.new()
	check.text = text
	check.button_pressed = pressed
	check.tooltip_text = tooltip
	parent.add_child(check)
	_inputs.append(check)
	return check


## Adds a "Label: [LineEdit] [...]" row that opens a folder picker (or, with
## [param pick_file], a resource file picker) and returns the LineEdit.
func _add_folder_row(label_text: String, value: String, tooltip := "", parent: Node = self, pick_file := false) -> LineEdit:
	var label := Label.new()
	label.text = label_text
	label.tooltip_text = tooltip
	parent.add_child(label)

	var row := HBoxContainer.new()
	var edit := LineEdit.new()
	edit.text = value
	edit.placeholder_text = "res://..."
	edit.tooltip_text = tooltip
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(edit)
	_inputs.append(edit)

	var browse := Button.new()
	browse.text = "..."
	if pick_file:
		browse.tooltip_text = "Browse for a file"
		browse.pressed.connect(_pick_file.bind(edit, EditorFileDialog.FILE_MODE_OPEN_FILE))
	else:
		browse.tooltip_text = "Browse for a folder"
		browse.pressed.connect(_pick_folder.bind(edit))
	row.add_child(browse)
	_inputs.append(browse)

	parent.add_child(row)
	return edit


## Adds a "Label: [LineEdit]" row and returns the LineEdit.
func _add_line_edit(label_text: String, value: String, tooltip := "", parent: Node = self) -> LineEdit:
	var label := Label.new()
	label.text = label_text
	label.tooltip_text = tooltip
	parent.add_child(label)
	var edit := LineEdit.new()
	edit.text = value
	edit.tooltip_text = tooltip
	parent.add_child(edit)
	_inputs.append(edit)
	return edit


## Adds a "Label: [OptionButton]" row with the given items and returns the OptionButton.
func _add_option(label_text: String, items: Array, tooltip := "", parent: Node = self) -> OptionButton:
	var label := Label.new()
	label.text = label_text
	label.tooltip_text = tooltip
	parent.add_child(label)

	var option := OptionButton.new()
	# Size to the dock, not to the longest item, so long labels never widen it.
	option.fit_to_longest_item = false
	option.clip_text = true
	for item in items:
		option.add_item(item)
	option.tooltip_text = tooltip
	parent.add_child(option)
	_inputs.append(option)
	return option


func _add_file_type_row() -> void:
	var label := Label.new()
	label.text = "File types"
	label.tooltip_text = "Which mesh file formats to include while scanning."
	add_child(label)

	var row := HBoxContainer.new()
	for ext in ["fbx", "glb", "gltf"]:
		var check := CheckBox.new()
		check.text = "." + ext
		check.button_pressed = true
		check.tooltip_text = "Include .%s files" % ext
		check.toggled.connect(func(_p: bool) -> void: _update_scan_count())
		row.add_child(check)
		_inputs.append(check)
		_ext_checks[ext] = check
	add_child(row)


## Adds a labelled drop-down with one checkable entry per physics layer (named
## after Project Settings > Layer Names) and returns its button. The button text
## summarizes the selected layers, e.g. "1, 3".
func _add_layer_picker(label_text: String, tooltip: String, parent: Node) -> MenuButton:
	var label := Label.new()
	label.text = label_text
	label.tooltip_text = tooltip
	parent.add_child(label)

	var button := MenuButton.new()
	button.flat = false
	button.clip_text = true
	button.tooltip_text = tooltip
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var popup := button.get_popup()
	popup.hide_on_checkable_item_selection = false
	for layer in range(1, 33):
		var layer_name: String = ProjectSettings.get_setting("layer_names/3d_physics/layer_%d" % layer, "")
		popup.add_check_item("%d%s" % [layer, ("  " + layer_name) if not layer_name.is_empty() else ""], layer - 1)
	popup.id_pressed.connect(func(id: int) -> void:
		popup.set_item_checked(id, not popup.is_item_checked(id))
		_update_layer_text(button))
	parent.add_child(button)
	_inputs.append(button)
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


func _build_library_group() -> void:
	_library_group = VBoxContainer.new()
	_library_group.visible = false
	add_child(_library_group)

	_library_path_edit = _add_folder_row("Library folder", "",
		"Folder where the MeshLibrary resource is saved.", _library_group)

	var name_label := Label.new()
	name_label.text = "Library file name"
	name_label.tooltip_text = "File name for the MeshLibrary (a .tres extension is added if missing)."
	_library_group.add_child(name_label)

	_library_name_edit = LineEdit.new()
	_library_name_edit.text = "mesh_library.tres"
	_library_name_edit.tooltip_text = name_label.tooltip_text
	_library_group.add_child(_library_name_edit)
	_inputs.append(_library_name_edit)

	_previews_check = _add_check("Generate previews", true,
		"Render a thumbnail for every item, shown in the GridMap palette.", _library_group)


# --- Enable / disable state -------------------------------------------------

func _on_collision_toggled(pressed: bool) -> void:
	_collision_group.visible = pressed


func _on_generate_library_toggled(pressed: bool) -> void:
	_library_group.visible = pressed


## The Convert button is only usable once the required folders are filled in and
## no conversion is currently running.
func _refresh_convert_enabled() -> void:
	if _running:
		_convert_button.disabled = true
		return
	var ready := not _source_edit.text.strip_edges().is_empty() \
		and not _output_edit.text.strip_edges().is_empty()
	_convert_button.disabled = not ready
	_convert_button.tooltip_text = "" if ready else "Set a source and an output folder first."


## Shows how many mesh files the current source/filter settings would convert,
## so the user knows the scope before pressing Convert.
func _update_scan_count() -> void:
	if _running:
		return
	var source := _source_edit.text.strip_edges()
	if source.is_empty():
		_count_label.text = ""
		return
	if not DirAccess.dir_exists_absolute(source):
		_count_label.text = "Folder not found"
		return

	var options := MeshToSceneOptions.new()
	options.source_folder = source
	options.recursive = _recursive_check.button_pressed
	options.extensions = _selected_extensions()

	var count := MeshToSceneConverter.gather_files(options).size()
	_count_label.text = "Found: %d mesh file(s)" % count
	if _name_preview_label:
		_update_name_preview()


## Muted placeholder shown in the log until the first conversion runs.
func _show_hint() -> void:
	_log.text = "[color=#7f8598]Pick a source and an output folder, then press Convert.[/color]"


func _set_running(running: bool) -> void:
	_running = running
	for control in _inputs:
		_set_control_enabled(control, not running)
	_convert_button.text = "Converting…" if running else "Convert"
	_progress.visible = running
	_status_label.visible = running
	if running:
		_open_folder_button.visible = false
		_progress.value = 0
	_refresh_convert_enabled()


func _set_control_enabled(control: Control, enabled: bool) -> void:
	if control is LineEdit:
		(control as LineEdit).editable = enabled
	elif control is BaseButton:
		(control as BaseButton).disabled = not enabled


# --- Folder picking ---------------------------------------------------------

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
		_refresh_convert_enabled()
		dialog.queue_free())
	dialog.canceled.connect(func() -> void: dialog.queue_free())
	dialog.popup_centered_ratio(0.5)


func _pick_file(target: LineEdit, mode: EditorFileDialog.FileMode, on_done := Callable()) -> void:
	if _editor_base == null:
		return
	var dialog := EditorFileDialog.new()
	dialog.file_mode = mode
	dialog.access = EditorFileDialog.ACCESS_RESOURCES
	dialog.add_filter("*.tres", "Text resource")
	dialog.add_filter("*.res", "Binary resource")
	dialog.title = "Select material map"
	_editor_base.add_child(dialog)
	dialog.file_selected.connect(func(path: String) -> void:
		target.text = path
		dialog.queue_free()
		if on_done.is_valid():
			on_done.call())
	dialog.canceled.connect(func() -> void: dialog.queue_free())
	dialog.popup_centered_ratio(0.5)


func _on_open_folder_pressed() -> void:
	if _last_output_folder.is_empty():
		return
	OS.shell_open(ProjectSettings.globalize_path(_last_output_folder))


# --- Materials and names ----------------------------------------------------

func _on_material_mode_changed() -> void:
	_materials_group.visible = _material_mode_option.selected == MeshToSceneOptions.MaterialMode.SHARED_FOLDER


## Shows what the name template produces for the first mesh file in the source.
func _update_name_preview() -> void:
	var options := MeshToSceneOptions.new()
	options.name_template = _name_template_edit.text
	var sample_file := "res://kit/walls/wall_kit.glb"
	var source := _source_edit.text.strip_edges()
	if not source.is_empty() and DirAccess.dir_exists_absolute(source):
		options.source_folder = source
		options.recursive = _recursive_check.button_pressed
		options.extensions = _selected_extensions()
		var files := MeshToSceneConverter.gather_files(options)
		if not files.is_empty():
			sample_file = files[0]
	_name_preview_label.text = "e.g. %s.tscn" % MeshToSceneConverter.format_name(options, "MeshName", sample_file, 0)


## Fills the material map with every material name found in the source files,
## creating the map file first if needed, then opens it in the Inspector.
func _on_create_map_pressed() -> void:
	var source := _source_edit.text.strip_edges()
	if source.is_empty() or not DirAccess.dir_exists_absolute(source):
		_log.text = "[color=#e06c75]Set a valid source folder first.[/color]"
		return
	if _material_map_edit.text.strip_edges().is_empty():
		_pick_file(_material_map_edit, EditorFileDialog.FILE_MODE_SAVE_FILE, _on_create_map_pressed)
		return

	var path := _material_map_edit.text.strip_edges()
	var map: MeshToSceneMaterialMap
	if ResourceLoader.exists(path):
		map = load(path) as MeshToSceneMaterialMap
		if map == null:
			_log.text = "[color=#e06c75]%s is not a material map.[/color]" % path
			return
	else:
		map = MeshToSceneMaterialMap.new()

	var options := _collect_options()
	var added := map.add_missing(MeshToSceneConverter.collect_material_names(options))
	var error := ResourceSaver.save(map, path)
	if error != OK:
		_log.text = "[color=#e06c75]Could not save %s (error %d)[/color]" % [path, error]
		return
	EditorInterface.get_resource_filesystem().update_file(path)
	EditorInterface.edit_resource(load(path))
	_log.text = "Material map: %d name(s) added, %d total. Assign replacements in the Inspector." % [added, map.entries.size()]


# --- Conversion -------------------------------------------------------------

func _on_convert_pressed() -> void:
	var options := _collect_options()

	var error := options.validate()
	if not error.is_empty():
		_log.text = "[color=#e06c75]%s[/color]" % error
		return

	_save_settings(options)
	_last_output_folder = options.output_folder
	_log.text = ""
	_set_running(true)

	var report: MeshToSceneReport = await MeshToSceneConverter.convert(options, _on_progress)

	_set_running(false)

	# Refresh the FileSystem dock so the newly created scenes appear right away —
	# Godot does not rescan on its own after files are written to disk.
	if not report.created_scenes.is_empty() or not report.animated_scenes.is_empty():
		EditorInterface.get_resource_filesystem().scan()
		_reload_open_scenes(report)

	_show_report(report)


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


func _show_report(report: MeshToSceneReport) -> void:
	var lines: Array[String] = []
	lines.append("[color=#98c379]New: %d[/color]" % report.new_scene_count())
	if report.updated.size() > 0:
		lines.append("Updated: %d" % report.updated.size())
	if report.overwritten.size() > 0:
		lines.append("Replaced: %d" % report.overwritten.size())
	if report.skipped_existing.size() > 0:
		lines.append("Skipped (already exist): %d" % report.skipped_existing.size())
	if report.animated_scenes.size() > 0:
		lines.append("Animated (inherited) scenes: %d" % report.animated_scenes.size())
	if report.skipped_files.size() > 0:
		lines.append("Skipped (no mesh): %d" % report.skipped_files.size())
	if report.materials_extracted.size() > 0:
		lines.append("Materials extracted: %d" % report.materials_extracted.size())
	if not report.library_path.is_empty():
		lines.append("MeshLibrary: %s" % report.library_path)
		lines.append(report.library_line())
	for w in report.warnings:
		lines.append("[color=#e5c07b]⚠ %s[/color]" % w)
	for e in report.errors:
		lines.append("[color=#e06c75]✖ %s[/color]" % e)

	_log.text = "\n".join(lines)
	_open_folder_button.visible = report.created_scenes.size() > 0 and report.errors.is_empty()


# --- Settings persistence ---------------------------------------------------

func _selected_extensions() -> PackedStringArray:
	var extensions: PackedStringArray = []
	for ext in _ext_checks:
		if (_ext_checks[ext] as CheckBox).button_pressed:
			extensions.append(ext)
	return extensions


func _collect_options() -> MeshToSceneOptions:
	var options := MeshToSceneOptions.new()
	options.source_folder = _source_edit.text.strip_edges()
	options.recursive = _recursive_check.button_pressed
	options.extensions = _selected_extensions()

	# OptionButton item order matches the enum value order, so the selected
	# index maps straight onto the enum (enum values are plain ints).
	options.add_collision = _collision_check.button_pressed
	options.collision_type = _collision_type_option.selected
	options.collision_layer = _get_layer_bits(_layer_picker)
	options.collision_mask = _get_layer_bits(_mask_picker)
	options.scene_root = _scene_root_option.selected
	options.animated_mode = _animated_option.selected

	options.name_template = _name_template_edit.text.strip_edges()
	options.generate_lods = _generate_lods_check.button_pressed
	options.handmade_lods = _handmade_lods_check.button_pressed
	options.lod_distances = _parse_distances(_lod_distances_edit.text)
	options.material_mode = _material_mode_option.selected
	options.materials_folder = _materials_folder_edit.text.strip_edges()
	options.material_map_path = _material_map_edit.text.strip_edges()

	options.output_folder = _output_edit.text.strip_edges()
	options.output_layout = _layout_option.selected
	options.existing_scenes = _existing_option.selected

	options.generate_mesh_library = _gen_library_check.button_pressed
	options.library_path = _library_path_edit.text.strip_edges()

	# Make sure the library file always has a .tres extension.
	var library_name := _library_name_edit.text.strip_edges()
	if not library_name.is_empty() and not library_name.to_lower().ends_with(".tres"):
		library_name += ".tres"
		_library_name_edit.text = library_name
	options.library_file_name = library_name
	options.library_previews = _previews_check.button_pressed

	return options


## Parses "20, 50, 100" into positive distances, ignoring anything that is not a number.
func _parse_distances(text: String) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	for part in text.replace(";", ",").split(",", false):
		var value := part.strip_edges()
		if value.is_valid_float() and value.to_float() > 0.0:
			result.append(value.to_float())
	return result


func _save_settings(options: MeshToSceneOptions) -> void:
	var config := ConfigFile.new()
	config.set_value("mesh_to_scene", "source_folder", options.source_folder)
	config.set_value("mesh_to_scene", "recursive", options.recursive)
	config.set_value("mesh_to_scene", "extensions", options.extensions)
	config.set_value("mesh_to_scene", "add_collision", options.add_collision)
	config.set_value("mesh_to_scene", "collision_type", options.collision_type)
	config.set_value("mesh_to_scene", "collision_layer", options.collision_layer)
	config.set_value("mesh_to_scene", "collision_mask", options.collision_mask)
	config.set_value("mesh_to_scene", "scene_root", options.scene_root)
	config.set_value("mesh_to_scene", "animated_mode", options.animated_mode)
	config.set_value("mesh_to_scene", "name_template", options.name_template)
	config.set_value("mesh_to_scene", "generate_lods", options.generate_lods)
	config.set_value("mesh_to_scene", "handmade_lods", options.handmade_lods)
	config.set_value("mesh_to_scene", "lod_distances", _lod_distances_edit.text.strip_edges())
	config.set_value("mesh_to_scene", "material_mode", options.material_mode)
	config.set_value("mesh_to_scene", "materials_folder", options.materials_folder)
	config.set_value("mesh_to_scene", "material_map_path", options.material_map_path)
	config.set_value("mesh_to_scene", "output_folder", options.output_folder)
	config.set_value("mesh_to_scene", "output_layout", options.output_layout)
	config.set_value("mesh_to_scene", "existing_scenes", options.existing_scenes)
	config.set_value("mesh_to_scene", "generate_mesh_library", options.generate_mesh_library)
	config.set_value("mesh_to_scene", "library_path", options.library_path)
	config.set_value("mesh_to_scene", "library_file_name", options.library_file_name)
	config.set_value("mesh_to_scene", "library_previews", options.library_previews)
	config.save(SETTINGS_PATH)


func _load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) != OK:
		return

	_source_edit.text = config.get_value("mesh_to_scene", "source_folder", "")
	_recursive_check.button_pressed = config.get_value("mesh_to_scene", "recursive", true)

	var extensions: PackedStringArray = config.get_value("mesh_to_scene", "extensions", ["fbx", "glb", "gltf"])
	for ext in _ext_checks:
		(_ext_checks[ext] as CheckBox).button_pressed = ext in extensions

	_collision_check.button_pressed = config.get_value("mesh_to_scene", "add_collision", false)
	_collision_type_option.selected = config.get_value("mesh_to_scene", "collision_type", 0)
	_set_layer_bits(_layer_picker, config.get_value("mesh_to_scene", "collision_layer", 1))
	_set_layer_bits(_mask_picker, config.get_value("mesh_to_scene", "collision_mask", 1))
	_scene_root_option.selected = config.get_value("mesh_to_scene", "scene_root", 0)
	_animated_option.selected = config.get_value("mesh_to_scene", "animated_mode", 0)

	_name_template_edit.text = config.get_value("mesh_to_scene", "name_template", "{name}")
	_generate_lods_check.button_pressed = config.get_value("mesh_to_scene", "generate_lods", true)
	_handmade_lods_check.button_pressed = config.get_value("mesh_to_scene", "handmade_lods", false)
	_lod_distances_edit.text = config.get_value("mesh_to_scene", "lod_distances", "20, 50, 100")
	_material_mode_option.selected = config.get_value("mesh_to_scene", "material_mode", 0)
	_materials_folder_edit.text = config.get_value("mesh_to_scene", "materials_folder", "")
	_material_map_edit.text = config.get_value("mesh_to_scene", "material_map_path", "")
	_output_edit.text = config.get_value("mesh_to_scene", "output_folder", "")
	_layout_option.selected = config.get_value("mesh_to_scene", "output_layout", 0)
	_existing_option.selected = config.get_value("mesh_to_scene", "existing_scenes", 0)

	_gen_library_check.button_pressed = config.get_value("mesh_to_scene", "generate_mesh_library", false)
	_library_path_edit.text = config.get_value("mesh_to_scene", "library_path", "")
	_library_name_edit.text = config.get_value("mesh_to_scene", "library_file_name", "mesh_library.tres")
	_previews_check.button_pressed = config.get_value("mesh_to_scene", "library_previews", true)
