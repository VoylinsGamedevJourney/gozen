extends Control

@export var tree: Tree
@export var install_button: Button
@export var close_button: Button


var _active_dialog: FileDialog = null



func _ready() -> void:
	tree.columns = 3
	tree.set_column_title(0, tr("Module"))
	tree.set_column_title(1, tr("Description"))
	tree.set_column_title(2, tr("Actions"))
	tree.set_column_expand(0, false)
	tree.set_column_custom_minimum_width(0, 250)
	tree.set_column_expand(2, false)
	tree.set_column_custom_minimum_width(2, 100)
	tree.hide_root = true

	install_button.pressed.connect(_on_install_pressed)
	close_button.pressed.connect(_on_close_pressed)
	tree.button_clicked.connect(_on_button_clicked)
	tree.item_edited.connect(_on_item_edited)
	ModuleManager.modules_updated.connect(_populate_tree)

	if OS.has_feature("steam") and ModuleManager.is_steam_workshop_available():
		var workshop_button: Button = Button.new()
		workshop_button.custom_minimum_size = Vector2(0, 30)
		workshop_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		workshop_button.text = tr("Browse Workshop")
		workshop_button.pressed.connect(URL.open_steam_workshop)
		install_button.get_parent().add_child(workshop_button)
		install_button.get_parent().move_child(workshop_button, install_button.get_index())
	_populate_tree()


func _input(event: InputEvent) -> void:
	if _active_dialog != null or PopupManager._open_popups.has(PopupManager.MODULE_SECURITY):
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
			var module_entry: Dictionary = ModuleManager.loaded_modules[filename] as Dictionary
			var base_filename: String = filename.get_basename()
			var entry_module_dir: String = str(module_entry.get("module_dir", ""))
			if (!entry_module_dir.is_empty() and module_dir == entry_module_dir) or module_dir == base_filename or module_name_normalized == base_filename:
				is_user_module = true
				break
		if is_user_module:
			continue

		var item: TreeItem = tree.create_item(root)
		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_checked(0, true)
		item.set_editable(0, false)
		var display_name: String = module.name if module.name != "" else module.resource_path.get_base_dir().get_file()
		item.set_text(0, tr(display_name))
		item.set_metadata(0, module.resource_path)
		item.set_text(1, tr(module.description))
		item.set_tooltip_text(0, "%s (v%s)" % [tr(display_name), module.get_version()])

	for filename: String in ModuleManager.loaded_modules.keys():
		var data: Dictionary = ModuleManager.loaded_modules[filename]
		var item: TreeItem = tree.create_item(root)
		var module_display_name: String = str(data.get("name", filename))
		var module_version: String = str(data.get("version", "1.0"))

		var is_workshop_module: bool = str(data.get("source", "")) == "workshop"
		var source_suffix: String = " [Workshop]" if is_workshop_module else ""
		item.set_cell_mode(0, TreeItem.CELL_MODE_CHECK)
		item.set_checked(0, data.get("enabled", false) as bool)
		item.set_text(0, "%s - v%s%s" % [tr(module_display_name), module_version, source_suffix])
		item.set_editable(0, true)
		item.set_metadata(0, filename)
		item.set_text(1, tr(str(data.get("description", ""))))

		var delete_icon: Texture2D = load(Library.ICON_DELETE) as Texture2D
		var delete_image: Image = delete_icon.get_image()
		if delete_image and not delete_image.is_empty():
			delete_image.resize(20, 20, Image.INTERPOLATE_BILINEAR)
			delete_icon = ImageTexture.create_from_image(delete_image)
		var delete_tooltip: String = tr("Unsubscribe & Delete Module") if is_workshop_module else tr("Delete Module")
		item.add_button(2, delete_icon, 0, false, delete_tooltip)


func _on_item_edited() -> void:
	var item: TreeItem = tree.get_edited()
	var filename: String = item.get_metadata(0)
	if not ModuleManager.loaded_modules.has(filename): return

	var checked: bool = item.is_checked(0)
	ModuleManager.set_module_enabled(filename, checked)


func _on_button_clicked(item: TreeItem, column: int, id: int, _index: int) -> void:
	if column == 2 and id == 0:
		var filename: String = item.get_metadata(0)
		ModuleManager.delete_module(filename)
		_populate_tree()


func _on_install_pressed() -> void:
	if _active_dialog != null:
		return

	_debug("Opening install file dialog...")
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Install Module"),
			FileDialog.FILE_MODE_OPEN_FILE,
			["*.gzmodule; %s" % tr("GoZen Module")])
	var folder_downloads: String = OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	var folder_documents: String = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	if DirAccess.dir_exists_absolute(folder_downloads):
		dialog.current_dir = folder_downloads
	elif DirAccess.dir_exists_absolute(folder_documents):
		dialog.current_dir = folder_documents
	else:
		dialog.current_dir = OS.get_environment("USERPROFILE") if OS.has_feature("windows") else OS.get_environment("HOME")

	_active_dialog = dialog
	dialog.file_selected.connect(_on_file_selected)
	dialog.canceled.connect(_clear_active_file_dialog, CONNECT_DEFERRED)
	add_child(dialog)
	dialog.popup_centered()


func _on_file_selected(path: String) -> void:
	_clear_active_file_dialog.call_deferred()
	if ModuleManager.install_module(path):
		_populate_tree()
	elif not PopupManager._open_popups.has(PopupManager.MODULE_SECURITY):
		NotificationManager.error(tr("Failed to install module. Check logs for details."))


func _clear_active_file_dialog() -> void:
	_active_dialog = null


func _on_close_pressed() -> void:
	if _active_dialog == null:
		PopupManager.close(PopupManager.MODULE_MANAGER)


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
