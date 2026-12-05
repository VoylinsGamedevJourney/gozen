extends Control

@export var tree: Tree
@export var install_button: Button
@export var close_button: Button


var _active_file_dialog: FileDialog = null



func _ready() -> void:
	tree.columns = 3
	tree.set_column_title(0, "Module")
	tree.set_column_title(1, "Description")
	tree.set_column_title(2, "Actions")
	tree.set_column_expand(0, false)
	tree.set_column_custom_minimum_width(0, 250)
	tree.set_column_expand(2, false)
	tree.set_column_custom_minimum_width(2, 100)
	tree.hide_root = true

	install_button.pressed.connect(_on_install_pressed)
	close_button.pressed.connect(_on_close_pressed)
	tree.button_clicked.connect(_on_button_clicked)
	tree.item_edited.connect(_on_item_edited)

	_populate_tree()


func _input(event: InputEvent) -> void:
	if _active_file_dialog != null:
		return
	if event.is_action_pressed("ui_cancel"):
		_on_close_pressed()
		get_viewport().set_input_as_handled()


func _populate_tree() -> void:
	tree.clear()
	var root: TreeItem = tree.create_item()

	for module: GoZenModule in ModuleManager.loaded_gozen_modules:
		var is_user_module: bool = false
		var module_dir: String = module.resource_path.get_base_dir().get_file()
		var module_name_normalized: String = module.name.to_lower().replace(" ", "_")
		for filename: String in ModuleManager.loaded_modules.keys():
			var base_filename: String = filename.get_basename()
			if module_dir == base_filename or module_name_normalized == base_filename:
				is_user_module = true
				break
		if is_user_module:
			continue

		var item: TreeItem = tree.create_item(root)
		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_checked(0, true)
		item.set_editable(0, false)
		var display_name: String = module.name if module.name != "" else module.resource_path.get_base_dir().get_file()
		item.set_text(0, display_name)
		item.set_metadata(0, module.resource_path)
		item.set_text(1, module.description)
		item.set_tooltip_text(0, "%s (v%s)" % [display_name, module.get_version()])

	for filename: String in ModuleManager.loaded_modules.keys():
		var data: Dictionary = ModuleManager.loaded_modules[filename]
		var item: TreeItem = tree.create_item(root)
		var module_display_name: String = str(data.get("name", filename))
		var module_version: String = str(data.get("version", "1.0"))

		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_checked(0, data.get("enabled", false) as bool)
		item.set_text(0, "%s - v%s" % [module_display_name, module_version])
		item.set_editable(0, true)
		item.set_metadata(0, filename)
		item.set_text(1, str(data.get("description", "")))

		var delete_icon: Texture2D = load(Library.ICON_DELETE) as Texture2D
		var delete_image: Image = delete_icon.get_image()
		if delete_image and not delete_image.is_empty():
			delete_image.resize(20, 20, Image.INTERPOLATE_BILINEAR)
			delete_icon = ImageTexture.create_from_image(delete_image)
		item.add_button(2, delete_icon, 0, false, "Delete Module")


func _on_item_edited() -> void:
	var item: TreeItem = tree.get_edited()
	var filename: String = item.get_metadata(0)
	if not ModuleManager.loaded_modules.has(filename): return

	var checked: bool = item.is_checked(0)
	ModuleManager.set_module_enabled(filename, checked)
	NotificationManager.info("Module state changed. A restart might be required.")


func _on_button_clicked(item: TreeItem, column: int, id: int, _index: int) -> void:
	if column == 2 and id == 0:
		var filename: String = item.get_metadata(0)
		ModuleManager.delete_module(filename)
		_populate_tree()
		NotificationManager.info("Module deleted. A restart might be required.")


func _on_install_pressed() -> void:
	if _active_file_dialog != null:
		return

	print("ModulesPopup: Opening install file dialog...")
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Install Module"),
			FileDialog.FILE_MODE_OPEN_FILE,
			["*.gzmodule; GoZen Module"])
	var folder_downloads: String = OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	var folder_documents: String = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	if DirAccess.dir_exists_absolute(folder_downloads):
		dialog.current_dir = folder_downloads
	elif DirAccess.dir_exists_absolute(folder_documents):
		dialog.current_dir = folder_documents
	else:
		dialog.current_dir = OS.get_environment("USERPROFILE") if OS.has_feature("windows") else OS.get_environment("HOME")

	_active_file_dialog = dialog
	dialog.file_selected.connect(func(selected_path: String) -> void:
			_clear_active_file_dialog.call_deferred(dialog)
			_on_file_selected.call_deferred(selected_path))
	dialog.canceled.connect(_clear_active_file_dialog.bind(dialog), CONNECT_DEFERRED)
	dialog.visibility_changed.connect(func() -> void:
			if not dialog.visible:
				_clear_active_file_dialog.call_deferred(dialog))

	add_child(dialog)
	dialog.popup_centered()


func _on_file_selected(path: String) -> void:
	print("ModulesPopup: File selected", path)
	if ModuleManager.install_module(path):
		_populate_tree()
		NotificationManager.info("Module installed. A restart might be required to apply all extensions.")
	else:
		NotificationManager.error("Failed to install module. Check logs for details.")


func _clear_active_file_dialog(dialog: FileDialog) -> void:
	if _active_file_dialog == dialog:
		_active_file_dialog = null


func _on_close_pressed() -> void:
	if _active_file_dialog == null:
		PopupManager.close(PopupManager.MODULE_MANAGER)
