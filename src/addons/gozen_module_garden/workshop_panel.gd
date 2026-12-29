@tool
extends PanelContainer


const STEAM_APP_ID: int = 4070440
const MODULES_ROOT_PATH: String = "res://modules/"
const SAVED_ITEMS_CONFIG_PATH: String = "user://workshop_uploader_items.json"


@export var steam_status_label: Label
@export var connect_steam_button: Button
@export var refresh_modules_button: Button
@export var open_workshop_button: Button

@export var module_option_button: OptionButton
@export var pack_module_button: Button
@export var browse_package_button: Button
@export var package_path_line_edit: LineEdit
@export var security_status_label: RichTextLabel

@export var item_id_line_edit: LineEdit
@export var clear_item_id_button: Button
@export var title_line_edit: LineEdit
@export var description_text_edit: TextEdit
@export var visibility_option_button: OptionButton
@export var tags_container: HFlowContainer
@export var extra_tags_line_edit: LineEdit
@export var preview_path_line_edit: LineEdit
@export var browse_preview_button: Button
@export var change_note_line_edit: LineEdit

@export var upload_button: Button
@export var open_item_button: Button
@export var upload_progress_bar: ProgressBar
@export var log_text_edit: TextEdit


var _steam_workshop: RefCounted = null
var _steam_initialized: bool = false
var _is_uploading: bool = false
var _pending_upload_after_create: bool = false

var _saved_item_ids: Dictionary = {}
var _tag_checkboxes: Dictionary[String, CheckBox] = {}
var _active_file_dialog: EditorFileDialog = null
var _staging_content_dir: String = ""



func _ready() -> void:
	if not Engine.is_editor_hint():
		return

	_setup_tags()
	_load_saved_items()
	_refresh_list()
	_update_steam_status()
	_update_upload_button()

	connect_steam_button.pressed.connect(_on_connect_steam_pressed)
	refresh_modules_button.pressed.connect(_on_refresh_modules_pressed)
	open_workshop_button.pressed.connect(_on_open_workshop_pressed)

	module_option_button.item_selected.connect(_on_module_selected)
	pack_module_button.pressed.connect(_on_pack_module_pressed)
	browse_package_button.pressed.connect(_on_browse_package_pressed)

	item_id_line_edit.text_changed.connect(_on_item_id_changed)
	clear_item_id_button.pressed.connect(_on_clear_item_id_pressed)
	browse_preview_button.pressed.connect(_on_browse_preview_pressed)
	upload_button.pressed.connect(_on_upload_pressed)
	open_item_button.pressed.connect(_on_open_item_pressed)


func _process(_delta: float) -> void:
	if Engine.is_editor_hint() and _steam_workshop:
		_steam_workshop.call("run_callbacks")
		if not _is_uploading:
			return
		var progress_dict: Dictionary = _steam_workshop.call("get_update_progress") as Dictionary
		var bytes_total: int = progress_dict.get("bytes_total", 0) as int
		if bytes_total > 0:
			upload_progress_bar.value = (float(progress_dict.get("bytes_processed", 0)) / float(bytes_total)) * 100.0


func _exit_tree() -> void:
	if _steam_workshop:
		_steam_workshop.call("shutdown")
	_steam_initialized = false
	_steam_workshop = null
	if _active_file_dialog:
		_active_file_dialog.queue_free()
	_active_file_dialog = null


func on_panel_shown() -> void:
	if Engine.is_editor_hint():
		if not _steam_initialized:
			_try_init_steam(true)
		_refresh_list()
		_update_steam_status()
		_update_upload_button()


#--- Setup helpers ---

func _setup_tags() -> void:
	for child: Node in tags_container.get_children():
		tags_container.remove_child(child)
		child.queue_free()
	_tag_checkboxes.clear()
	for tag_name: String in ["Effects", "Transitions", "Themes", "Panels", "Scenes"]:
		var checkbox: CheckBox = CheckBox.new()
		checkbox.text = tag_name
		tags_container.add_child(checkbox)
		_tag_checkboxes[tag_name] = checkbox


func _load_saved_items() -> void:
	_saved_item_ids.clear()
	if FileAccess.file_exists(SAVED_ITEMS_CONFIG_PATH):
		var file: FileAccess = FileAccess.open(SAVED_ITEMS_CONFIG_PATH, FileAccess.READ)
		_saved_item_ids = JSON.parse_string(file.get_as_text()) as Dictionary
		file.close()


func _save_item_ids() -> void:
	var file: FileAccess = FileAccess.open(SAVED_ITEMS_CONFIG_PATH, FileAccess.WRITE)
	if not file:
		return _append_log("Warning: Could not write saved Workshop IDs to '%s'." % SAVED_ITEMS_CONFIG_PATH)
	file.store_string(JSON.stringify(_saved_item_ids, "\t"))
	file.close()


#--- Steam init ---

func _try_init_steam(silent_on_missing: bool = false) -> void:
	if _steam_initialized:
		return
	elif not ClassDB.class_exists(&"SteamWorkshop"):
		if not silent_on_missing:
			_append_log("SteamWorkshop class is not available in the current GDExtension. Install the Steam Debug GDE bundle into bin/.")
		_update_steam_status()
		return

	OS.set_environment("SteamAppId", str(STEAM_APP_ID))
	OS.set_environment("SteamGameId", str(STEAM_APP_ID))
	_steam_workshop = ClassDB.instantiate(&"SteamWorkshop") as RefCounted
	if not _steam_workshop:
		_append_log("Failed to instantiate SteamWorkshop.")
		_update_steam_status()
		return

	if not _steam_workshop.call("initialize", STEAM_APP_ID):
		_steam_workshop = null
		_append_log("Steam initialization failed. Make sure the Steam desktop client is running and logged in.")
		_update_steam_status()
		return
	_steam_initialized = true
	if _steam_workshop.has_signal(&"item_created") and not _steam_workshop.is_connected(&"item_created", _on_item_created):
		_steam_workshop.connect(&"item_created", _on_item_created)
	if _steam_workshop.has_signal(&"item_updated") and not _steam_workshop.is_connected(&"item_updated", _on_item_updated):
		_steam_workshop.connect(&"item_updated", _on_item_updated)
	_append_log("Connected to Steamworks (App ID %d)." % STEAM_APP_ID)
	_update_steam_status()
	_update_upload_button()


func _update_steam_status() -> void:
	if not ClassDB.class_exists(&"SteamWorkshop"):
		steam_status_label.text = "Steam GDExtension missing (install Steam Debug GDE in bin/)"
		steam_status_label.modulate = Color(1.0, 0.45, 0.45)
		connect_steam_button.disabled = true
	elif not _steam_initialized:
		steam_status_label.text = "Steam not connected (is Steam running?)"
		steam_status_label.modulate = Color(1.0, 0.8, 0.4)
		connect_steam_button.disabled = false
	else:
		steam_status_label.text = "Steam connected (App ID %d)" % STEAM_APP_ID
		steam_status_label.modulate = Color(0.55, 0.95, 0.55)
		connect_steam_button.disabled = true


func _update_upload_button() -> void:
	var item_id_text: String = item_id_line_edit.text.strip_edges()
	open_item_button.disabled = not (item_id_text.is_valid_int() and item_id_text.to_int() > 0)
	upload_button.text = "Update Workshop Item" if not open_item_button.disabled else "Create & Upload Item"
	upload_button.disabled = _is_uploading


#--- Module stuff ---

func _refresh_list() -> void:
	var previous_folder: String = _get_selected_module_folder()
	module_option_button.clear()
	if not DirAccess.dir_exists_absolute(MODULES_ROOT_PATH):
		pack_module_button.disabled = true
		return

	var module_folders: Array[String] = []
	for directory_name: String in DirAccess.get_directories_at(MODULES_ROOT_PATH):
		if not directory_name.begins_with("."):
			if FileAccess.file_exists(MODULES_ROOT_PATH.path_join(directory_name).path_join("module.tres")):
				module_folders.append(directory_name)
	module_folders.sort()
	var selected_index: int = 0
	for index: int in module_folders.size():
		var folder_name: String = module_folders[index]
		module_option_button.add_item(folder_name)
		module_option_button.set_item_metadata(index, folder_name)
		if folder_name == previous_folder:
			selected_index = index
	pack_module_button.disabled = module_folders.is_empty()
	if not module_folders.is_empty():
		module_option_button.select(selected_index)
		_apply_module_metadata(module_folders[selected_index])


func _get_selected_module_folder() -> String:
	var selected_index: int = module_option_button.selected
	if selected_index >= 0:
		return str(module_option_button.get_item_metadata(selected_index))
	return ""


func _apply_module_metadata(module_folder: String) -> void:
	if module_folder.is_empty():
		return

	var module_tres_path: String = MODULES_ROOT_PATH.path_join(module_folder).path_join("module.tres")
	if not ResourceLoader.exists(module_tres_path):
		return

	var module_resource: Resource = ResourceLoader.load(module_tres_path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if not module_resource:
		return

	title_line_edit.text = str(module_resource.get("name"))
	if title_line_edit.text.is_empty():
		title_line_edit.text = module_folder.capitalize()
	description_text_edit.text = str(module_resource.get("description"))
	var module_version: String = str(module_resource.get("version"))
	if not module_version.is_empty():
		change_note_line_edit.placeholder_text = "Update to v%s" % module_version

	_tag_checkboxes["Effects"].button_pressed = _array_property_has_items(module_resource, &"custom_effects")
	_tag_checkboxes["Transitions"].button_pressed = _array_property_has_items(module_resource, &"custom_transitions")
	_tag_checkboxes["Themes"].button_pressed = _array_property_has_items(module_resource, &"custom_themes")
	_tag_checkboxes["Panels"].button_pressed = _array_property_has_items(module_resource, &"custom_panels")
	_tag_checkboxes["Scenes"].button_pressed = _array_property_has_items(module_resource, &"custom_scenes")
	item_id_line_edit.text = str(_saved_item_ids.get(module_folder, ""))
	_update_upload_button()


func _array_property_has_items(resource: Resource, property_name: StringName) -> bool:
	var value: Variant = resource.get(property_name)
	if value is Array:
		return not (value as Array).is_empty()
	return false


#--- Packing & PCK checking ---

func _on_pack_module_pressed() -> void:
	var module_folder: String = _get_selected_module_folder()
	if module_folder.is_empty():
		_append_log("No module folder selected.")
		return

	var directory: String = _get_directory_for_module(module_folder)
	_clear_directory(directory)

	var output_pck_path: String = directory.path_join(module_folder + ".gzmodule")
	var pack_error: Error = _pack_module_to_pck(MODULES_ROOT_PATH.path_join(module_folder), output_pck_path)
	if pack_error:
		_append_log("Failed to pack module '%s' (error code: %d)." % [module_folder, pack_error])
		return
	_staging_content_dir = directory
	package_path_line_edit.text = output_pck_path
	_append_log("Packed '%s' -> '%s'." % [module_folder, output_pck_path])
	_run_check(output_pck_path)


func _pack_module_to_pck(module_path: String, output_pck_path: String) -> Error:
	var collected_files: Array[String] = []
	_collect_files_recursive(module_path, collected_files)
	if collected_files.is_empty():
		return ERR_FILE_NOT_FOUND

	var packer: PCKPacker = PCKPacker.new()
	var start_error: Error = packer.pck_start(output_pck_path)
	if start_error:
		return start_error

	var files_to_pack: Array[String] = []
	var seen_files: Dictionary[String, bool] = {}
	for file_path: String in collected_files:
		if FileAccess.file_exists(file_path) and not seen_files.has(file_path):
			seen_files[file_path] = true
			files_to_pack.append(file_path)

		if file_path.ends_with(".import"):
			for imported_path: String in _get_imported_files(file_path):
				if FileAccess.file_exists(imported_path) and not seen_files.has(imported_path):
					seen_files[imported_path] = true
					files_to_pack.append(imported_path)
	for file_path: String in files_to_pack:
		var add_error: Error = packer.add_file(file_path, file_path)
		if add_error:
			return add_error
	return packer.flush(true)


func _collect_files_recursive(current_path: String, files: Array[String]) -> void:
	if DirAccess.dir_exists_absolute(current_path):
		var directory: DirAccess = DirAccess.open(current_path)
		directory.list_dir_begin()
		var entry_name: String = directory.get_next()
		while entry_name != "":
			if entry_name not in [".", ".."]:
				var full_path: String = current_path.path_join(entry_name)
				if directory.current_is_dir():
					_collect_files_recursive(full_path, files)
				else:
					files.append(full_path)
			entry_name = directory.get_next()
		directory.list_dir_end()


func _get_imported_files(import_file_path: String) -> Array[String]:
	var imported_files: Array[String] = []
	var config: ConfigFile = ConfigFile.new()
	if config.load(import_file_path):
		return imported_files

	if config.has_section_key("deps", "dest_files"):
		var raw_destination_files: Variant = config.get_value("deps", "dest_files", [])
		if raw_destination_files is PackedStringArray:
			for destination_path: String in (raw_destination_files as PackedStringArray):
				if not destination_path.is_empty() and destination_path not in imported_files:
					imported_files.append(destination_path)
		elif raw_destination_files is Array:
			for destination_variant: Variant in (raw_destination_files as Array):
				var destination_path: String = str(destination_variant)
				if not destination_path.is_empty() and destination_path not in imported_files:
					imported_files.append(destination_path)

	if config.has_section("remap"):
		for key: String in config.get_section_keys("remap"):
			if key == "path" or key.begins_with("path."):
				var remap_path: String = str(config.get_value("remap", key, ""))
				if not remap_path.is_empty() and remap_path not in imported_files:
					imported_files.append(remap_path)
	return imported_files


func _run_check(pck_path: String) -> PackedStringArray:
	security_status_label.clear()
	var issues: PackedStringArray = PCKChecker.submit(pck_path)
	if issues.is_empty():
		security_status_label.push_color(Color(0.55, 0.95, 0.55))
		security_status_label.add_text("PCKChecker: No security warnings detected.")
		security_status_label.pop()
		return issues
	var index: int = 0
	while index < issues.size():
		var context_text: String = issues[index + 1] if index + 1 < issues.size() else ""
		security_status_label.push_color(Color(1.0, 0.45, 0.45))
		security_status_label.add_text(issues[index])
		security_status_label.pop()
		if not context_text.is_empty():
			security_status_label.add_text("\n")
			security_status_label.push_color(Color(0.7, 0.7, 0.7))
			security_status_label.add_text(context_text)
			security_status_label.pop()
		security_status_label.add_text("\n\n")
		index += 2
	return issues


func _get_directory_for_module(module_folder: String) -> String:
	return OS.get_cache_dir().path_join("gozen_workshop_staging").path_join(module_folder)


func _clear_directory(target_dir: String) -> void:
	if not DirAccess.dir_exists_absolute(target_dir):
		DirAccess.make_dir_recursive_absolute(target_dir)
		return
	var directory: DirAccess = DirAccess.open(target_dir)
	directory.list_dir_begin()
	var entry_name: String = directory.get_next()
	while entry_name != "":
		if entry_name not in [".", ".."]:
			if directory.current_is_dir():
				_clear_directory(target_dir.path_join(entry_name))
			directory.remove(entry_name)
		entry_name = directory.get_next()
	directory.list_dir_end()


#--- Workshop stuff ---

func _on_upload_pressed() -> void:
	if _is_uploading:
		return

	var package_path: String = package_path_line_edit.text.strip_edges()
	if package_path.is_empty() or not FileAccess.file_exists(package_path):
		_append_log("Please pack a module or select an existing .gzmodule file first.")
		return
	if not package_path.to_lower().ends_with(".gzmodule"):
		_append_log("Selected package must be a .gzmodule file.")
		return

	if title_line_edit.text.strip_edges().is_empty():
		_append_log("Title cannot be empty!")
		return

	var preview_path: String = preview_path_line_edit.text.strip_edges()
	if not preview_path.is_empty() and not FileAccess.file_exists(preview_path):
		_append_log("Preview image does not exist: '%s'." % preview_path)
		return

	var security_issues: PackedStringArray = _run_check(package_path)
	if not security_issues.is_empty():
		_append_log("Note: PCKChecker reported %d warning(s). Users subscribing to this item will see a security confirmation prompt." % int(security_issues.size() / 2.0))

	var upload_content_directory: String = _get_directory_for_module("upload_" + package_path.get_file().get_basename())
	_clear_directory(upload_content_directory)
	var file_path: String = upload_content_directory.path_join(package_path.get_file())
	var copy_error: Error = DirAccess.copy_absolute(package_path, file_path)
	if copy_error:
		_append_log("Failed to stage package into '%s' (error code: %d)." % [file_path, copy_error])
		return
	_staging_content_dir = upload_content_directory
	_is_uploading = true
	upload_progress_bar.value = 0.0
	_update_upload_button()

	var item_id_text: String = item_id_line_edit.text.strip_edges()
	var published_file_id: int = item_id_text.to_int() if item_id_text.is_valid_int() else 0
	if published_file_id <= 0:
		_pending_upload_after_create = true
		_append_log("Creating new Steam Workshop item...")
		_steam_workshop.call("create_workshop_item")
		return
	_start_item_update(published_file_id)


func _start_item_update(published_file_id: int) -> void:
	_append_log("Submitting Workshop update for item %d..." % published_file_id)
	var preview_image_path: String = preview_path_line_edit.text.strip_edges()
	var update_started: bool = _steam_workshop.call(
			"upload_workshop_item",
			published_file_id,
			title_line_edit.text.strip_edges(),
			description_text_edit.text,
			ProjectSettings.globalize_path(_staging_content_dir),
			ProjectSettings.globalize_path(preview_image_path) if not preview_image_path.is_empty() else "",
			_collect_selected_tags(),
			change_note_line_edit.text.strip_edges(),
			visibility_option_button.get_selected_id()) as bool
	if not update_started:
		_is_uploading = false
		_update_upload_button()
		_append_log("SteamWorkshop.upload_workshop_item() returned false.")


func _on_item_created(published_file_id: int, needs_legal_agreement: bool, result_code: int) -> void:
	if result_code != 1 or published_file_id <= 0:
		_is_uploading = false
		_pending_upload_after_create = false
		_update_upload_button()
		_append_log("Failed to create Workshop item (result code: %d)." % result_code)
		return
	item_id_line_edit.text = str(published_file_id)
	var selected_module: String = _get_selected_module_folder()
	if not selected_module.is_empty():
		_saved_item_ids[selected_module] = str(published_file_id)
		_save_item_ids()

	_append_log("Created Workshop item ID: %d." % published_file_id)
	if needs_legal_agreement:
		_append_log("Action required: Accept the Steam Workshop Legal Agreement on the item page before it becomes visible.")
		_open_workshop_item_page(published_file_id)

	if _pending_upload_after_create:
		_pending_upload_after_create = false
		_start_item_update(published_file_id)


func _on_item_updated(published_file_id: int, needs_legal_agreement: bool, result_code: int) -> void:
	_is_uploading = false
	_update_upload_button()
	if result_code != 1:
		_append_log("Workshop upload failed for item %d (result code: %d)." % [published_file_id, result_code])
		return
	upload_progress_bar.value = 100.0
	var selected_module: String = _get_selected_module_folder()
	if not selected_module.is_empty() and published_file_id > 0:
		_saved_item_ids[selected_module] = str(published_file_id)
		_save_item_ids()
	_append_log("Successfully uploaded Workshop item %d!" % published_file_id)
	if needs_legal_agreement:
		_append_log("Action required: Accept the Steam Workshop Legal Agreement on the item page before it becomes visible.")
	_open_workshop_item_page(published_file_id)


func _collect_selected_tags() -> PackedStringArray:
	var tags: PackedStringArray = PackedStringArray()
	for tag_name: String in _tag_checkboxes:
		if _tag_checkboxes[tag_name].button_pressed:
			tags.append(tag_name)

	for raw_tag: String in extra_tags_line_edit.text.split(",", false):
		var clean_tag: String = raw_tag.strip_edges()
		if not clean_tag.is_empty() and clean_tag not in tags:
			tags.append(clean_tag)
	return tags


#--- UI signals ---

func _on_connect_steam_pressed() -> void:
	_try_init_steam(false)


func _on_refresh_modules_pressed() -> void:
	_refresh_list()
	_append_log("Refreshed modules from %s." % MODULES_ROOT_PATH)


func _on_open_workshop_pressed() -> void:
	var workshop_url: String = "https://steamcommunity.com/app/%d/workshop/" % STEAM_APP_ID
	if _steam_workshop and not _steam_workshop.call("open_workshop_overlay", workshop_url) as bool:
		OS.shell_open(workshop_url)


func _on_module_selected(index: int) -> void:
	var module_folder: String = str(module_option_button.get_item_metadata(index))
	_apply_module_metadata(module_folder)


func _on_item_id_changed(_new_text: String) -> void:
	_update_upload_button()


func _on_clear_item_id_pressed() -> void:
	item_id_line_edit.text = ""
	_update_upload_button()


func _on_open_item_pressed() -> void:
	var item_id_text: String = item_id_line_edit.text.strip_edges()
	if item_id_text.is_valid_int() and item_id_text.to_int() > 0:
		_open_workshop_item_page(item_id_text.to_int())


func _open_workshop_item_page(published_file_id: int) -> void:
	var item_url: String = "https://steamcommunity.com/sharedfiles/filedetails/?id=%d" % published_file_id
	if _steam_workshop:
		if _steam_workshop.call("open_workshop_overlay", item_url) as bool:
			return
	OS.shell_open(item_url)


func _on_browse_package_pressed() -> void:
	_open_file_dialog(
			"Select .gzmodule package",
			PackedStringArray(["*.gzmodule; GoZen Module"]),
			func(selected_path: String) -> void:
				package_path_line_edit.text = selected_path
				_append_log("Selected package: '%s'." % selected_path)
				_run_check(selected_path))


func _on_browse_preview_pressed() -> void:
	_open_file_dialog(
			"Select Workshop preview image",
			PackedStringArray(["*.png,*.jpg,*.jpeg,*.webp; Image files"]),
			func(selected_path: String) -> void:
				preview_path_line_edit.text = selected_path)


func _open_file_dialog(dialog_title: String, filters: PackedStringArray, on_selected: Callable) -> void:
	if _active_file_dialog:
		_active_file_dialog.queue_free()

	var dialog: EditorFileDialog = EditorFileDialog.new()
	dialog.title = dialog_title
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.filters = filters
	var close_dialog: Callable = func() -> void:
			if _active_file_dialog == dialog:
				_active_file_dialog = null
			if dialog:
				dialog.queue_free()
	dialog.file_selected.connect(func(selected_path: String) -> void:
			on_selected.call(selected_path)
			close_dialog.call())
	dialog.canceled.connect(close_dialog)
	dialog.close_requested.connect(close_dialog)
	_active_file_dialog = dialog
	add_child(dialog)
	dialog.popup_centered_ratio(0.6)


func _append_log(message: String) -> void:
	if not log_text_edit.text.is_empty():
		log_text_edit.text += "\n"
	log_text_edit.text += "[%s] %s" % [Time.get_time_string_from_system(), message]
	log_text_edit.scroll_vertical = float(log_text_edit.get_line_count())
	print_rich(Format.DEBUG % [str(self).split(':')[0], message])
