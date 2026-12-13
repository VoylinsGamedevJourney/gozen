extends PanelContainer


enum PopupAction {
	# File actions
	RENAME,
	DELETE,
	RELOAD,
	RELINK,
	SAVE_TEMP_AS,
	EXTRACT_AUDIO,
	DUPLICATE,
	CREATE_PROXY,
	RECREATE_PROXY,
	REMOVE_PROXY,
	REPLACE_AUDIO,
	REPLACE_AUDIO_ENABLE,
	REPLACE_AUDIO_DISABLE,
	OPEN_IN_FILE_MANAGER,
	COPY_PATH,
	FILE_INFO,

	# Folder actions
	FOLDER_CREATE,
	FOLDER_RENAME,
	FOLDER_DELETE,

	# Panel actions
	OPEN_SETTINGS }


const IMAGE_FORMATS: Array[String] = ["*.png", "*.jpg", "*.webp"]
const DRAG_OFFSET_PIXELS: int = 75


@export var tree: Tree
@export var file_menu_button: MenuButton
@export var search_line_edit: LineEdit


var folder_items: Dictionary[String, TreeItem] = {} ## { folder_path: tree_item }
var file_items: Dictionary[int, TreeItem] = {} ## { file: tree_item }
var _tree_rebuild_pending: bool = false
var _file_info_cache: Dictionary[int, Dictionary] = {}
var _show_text_files: bool = true
var _show_color_files: bool = true



func _ready() -> void:
	tree.set_drag_forwarding(_get_list_drag_data, _can_drop_list_data, _drop_list_data)
	folder_items["/"] = tree.create_item()
	folder_items["/"].set_metadata(0, "/")

	_show_text_files = Settings.get_module_setting("core_file_panel", "show_text_files", true) as bool
	_show_color_files = Settings.get_module_setting("core_file_panel", "show_color_files", true) as bool

	var file_popup: PopupMenu = file_menu_button.get_popup()
	_update_add_file_menu()

	Settings.on_module_setting_changed.connect(_on_module_setting_changed)
	Project.project_ready.connect(_on_project_ready)
	Project.framerate_changed.connect(_update_all_tooltips)
	Thumbnailer.thumb_generated.connect(_on_update_thumb)

	FileLogic.added.connect(_on_added)
	FileLogic.deleted.connect(_on_deleted)
	FileLogic.moved.connect(_on_moved)
	FileLogic.path_updated.connect(_on_path_updated)
	FileLogic.nickname_changed.connect(_on_nickname_changed)
	FileLogic.video_loaded.connect(_update_file_tooltip)
	FileLogic.audio_loaded.connect(_update_file_tooltip)
	FileLogic.reloaded.connect(_on_file_reloaded)
	FileLogic.ato_changed.connect(_update_file_tooltip)
	FileLogic.request_drop_folder.connect(_on_request_drop_folder)
	FolderLogic.added.connect(_on_folder_added)
	FolderLogic.deleted.connect(_on_folder_deleted)
	FolderLogic.path_changed.connect(_on_folder_renamed)

	tree.item_mouse_selected.connect(_tree_item_clicked)
	tree.empty_clicked.connect(_tree_item_clicked.bind(true))

	file_popup.id_pressed.connect(_file_menu_pressed)
	search_line_edit.text_changed.connect(_on_search_text_changed)

	# This is necessary for when opening .gozen files direclty or through cmd.
	if Project.is_loaded:
		_on_project_ready()


func _input(event: InputEvent) -> void:
	if not PopupManager._open_popups.is_empty():
		return

	var focus_owner: Control = get_viewport().gui_get_focus_owner()
	if focus_owner is LineEdit or focus_owner is TextEdit:
		if focus_owner == search_line_edit and event.is_action_pressed("ui_cancel", false, true):
			search_line_edit.release_focus()
			get_viewport().set_input_as_handled()
		return

	if is_visible_in_tree() and Project.is_loaded and get_global_rect().has_point(get_global_mouse_position()):
		var selected_items: Array[TreeItem] = _get_selected_items()
		var is_rename_pressed: bool = (
				event.is_action_pressed("rename_file", false, true)
				if InputMap.has_action("rename_file")
				else (event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo and (event as InputEventKey).keycode == KEY_F2))

		if event.is_action_pressed("ui_cancel", false, true):
			tree.deselect_all()
			get_viewport().set_input_as_handled()
		elif not selected_items.is_empty() and event.is_action_pressed("delete_file", false, true):
			_delete_selected()
			get_viewport().set_input_as_handled()
		elif selected_items.size() == 1 and is_rename_pressed:
			var selected_item: TreeItem = selected_items[0]
			selected_item.select(0)
			if str(selected_item.get_metadata(0)).is_valid_int():
				_on_popup_action_file_rename()
			else:
				_on_popup_action_folder_rename()
			get_viewport().set_input_as_handled()


func _on_project_ready() -> void:
	for folder: String in Project.data.folders:
		if !folder_items.has(folder):
			_add_folder_to_tree(folder)
	for file: FileData in FileLogic.files.values():
		_add_file_to_tree(file)
	_apply_search_filter(search_line_edit.text)


func _on_request_drop_folder(screen_pos: Vector2) -> void:
	if !tree.is_visible_in_tree() or !tree.get_global_rect().has_point(screen_pos):
		return

	var local_pos: Vector2 = tree.get_global_transform().affine_inverse() * screen_pos
	var item: TreeItem = tree.get_item_at_position(local_pos)
	var target_folder: String = "/"

	if item:
		var metadata: Variant = item.get_metadata(0)
		if str(metadata).is_valid_int(): # File
			var file: FileData = FileLogic.get_data(metadata as int)
			target_folder = file.folder
		else: # Folder.
			target_folder = str(metadata)
	FileLogic.current_drop_folder = target_folder


func _file_menu_pressed(id: int) -> void:
	match id:
		0: FileLogic.open_import_files_dialog()
		1: FileLogic.open_import_folder_dialog()
		2: FileLogic.add(["temp://text"])
		3: PopupManager.open(PopupManager.COLOR_PICKER)


func _tree_item_clicked(_mouse_pos: Vector2, button_index: int, empty: bool = false) -> void:
	if button_index == MOUSE_BUTTON_LEFT and empty:
		return tree.deselect_all()
	elif button_index != MOUSE_BUTTON_RIGHT:
		return

	if not empty:
		var selected_items: Array[TreeItem] = _get_selected_items()
		if selected_items.size() > 1:
			var multi_popup: PopupMenu = PopupManager.create_menu()
			multi_popup.add_item(tr("Delete (%d)") % selected_items.size(), PopupAction.DELETE)
			Utils.set_menu_action_shortcut(multi_popup, PopupAction.DELETE, "delete_file")
			multi_popup.add_separator(tr("Folder options"))
			multi_popup.add_item(tr("Create folder"), PopupAction.FOLDER_CREATE)
			multi_popup.add_separator()
			multi_popup.add_item(tr("Open settings"), PopupAction.OPEN_SETTINGS)
			multi_popup.id_pressed.connect(_on_popup_option_pressed)
			PopupManager.show_menu(multi_popup)
			return

	var file_item: TreeItem = folder_items["/"] if empty else tree.get_selected()
	var metadata: Variant = file_item.get_metadata(0)
	var popup: PopupMenu = PopupManager.create_menu()
	if str(metadata).is_valid_int(): # File.
		var file: FileData = FileLogic.get_data(metadata as int)
		popup.add_item(tr("Rename"), PopupAction.RENAME)
		Utils.set_menu_action_shortcut(popup, PopupAction.RENAME, "rename_file")
		if not file.path.begins_with("temp://"):
			popup.add_item(tr("Relink file ..."), PopupAction.RELINK)
		popup.add_item(tr("Reload"), PopupAction.RELOAD)
		popup.add_item(tr("Delete"), PopupAction.DELETE)
		Utils.set_menu_action_shortcut(popup, PopupAction.DELETE, "delete_file")

		if file.type == Type.IMAGE:
			if file.path.contains("temp://"):
				popup.add_separator(tr("Image options"))
				popup.add_item(tr("Save image as ..."), PopupAction.SAVE_TEMP_AS)
		elif file.type == Type.VIDEO and not OS.has_feature("lite"):
			popup.add_separator(tr("Video options"))

			if Settings.get_use_proxies():
				if file.proxy_path == "":
					popup.add_item(tr("Create proxy"), PopupAction.CREATE_PROXY)
				else:
					popup.add_item(tr("Re-create proxy"), PopupAction.RECREATE_PROXY)
					popup.add_item(tr("Remove proxy"), PopupAction.REMOVE_PROXY)

			popup.add_item(tr("Replace audio"), PopupAction.REPLACE_AUDIO)
			popup.add_item(tr("Extract audio to file ..."), PopupAction.EXTRACT_AUDIO)
		elif file.type == Type.TEXT:
			popup.add_separator(tr("Text options"))
			popup.add_item(tr("Duplicate"), PopupAction.DUPLICATE)

		popup.add_separator("Extra")
		popup.add_item(tr("File Info"), PopupAction.FILE_INFO)

		popup.add_separator(tr("Folder options"))
		if not file.path.begins_with("temp://"):
			popup.add_item(tr("Open in file manager"), PopupAction.OPEN_IN_FILE_MANAGER)
			popup.add_item(tr("Copy file path"), PopupAction.COPY_PATH)
		popup.add_item(tr("Create folder"), PopupAction.FOLDER_CREATE)

	else: # Folder.
		var add_submenu: PopupMenu = PopupMenu.new()
		add_submenu.name = "AddSubMenu"
		var src_popup: PopupMenu = file_menu_button.get_popup()
		for i: int in src_popup.item_count:
			add_submenu.add_icon_item(src_popup.get_item_icon(i), src_popup.get_item_text(i), src_popup.get_item_id(i))
			add_submenu.set_item_icon_max_width(i, 21)
		Utils.set_menu_action_shortcut(add_submenu, 0, "import_files")

		add_submenu.id_pressed.connect(_file_menu_pressed)
		popup.add_child(add_submenu)
		popup.add_submenu_node_item(tr("Add files ..."), add_submenu)
		if file_menu_button.icon:
			popup.set_item_icon(popup.item_count - 1, file_menu_button.icon)
		popup.add_separator()

		var folder_path: String = str(metadata)
		popup.add_item(tr("Create folder"), PopupAction.FOLDER_CREATE)

		if folder_path != "/":
			popup.add_item(tr("Rename folder"), PopupAction.FOLDER_RENAME)
			popup.add_item(tr("Delete folder"), PopupAction.FOLDER_DELETE)
	popup.add_separator()
	popup.add_item(tr("Open settings"), PopupAction.OPEN_SETTINGS)
	popup.id_pressed.connect(_on_popup_option_pressed)
	PopupManager.show_menu(popup)


## For the right click presses of the file popup menu's.
func _on_popup_option_pressed(option_id: int) -> void:
	match option_id:
		PopupAction.RENAME: _on_popup_action_file_rename()
		PopupAction.DELETE: _on_popup_action_file_delete()
		PopupAction.RELOAD: _on_popup_action_file_reload()
		PopupAction.RELINK: _on_popup_action_file_relink()
		PopupAction.COPY_PATH: _on_popup_action_copy_path()
		PopupAction.DUPLICATE: _on_popup_action_file_duplicate()
		PopupAction.SAVE_TEMP_AS: _on_popup_action_file_save_temp_as()
		PopupAction.CREATE_PROXY: _on_popup_action_file_create_proxy()
		PopupAction.REMOVE_PROXY: _on_popup_action_file_remove_proxy()
		PopupAction.EXTRACT_AUDIO: _on_popup_action_file_extract_audio()
		PopupAction.REPLACE_AUDIO: _on_popup_action_replace_audio()
		PopupAction.RECREATE_PROXY: _on_popup_action_file_recreate_proxy()
		PopupAction.OPEN_IN_FILE_MANAGER: _on_popup_action_open_in_file_manager()
		PopupAction.FILE_INFO: _on_popup_action_file_info()

		PopupAction.FOLDER_CREATE: _on_popup_action_folder_create()
		PopupAction.FOLDER_RENAME: _on_popup_action_folder_rename()
		PopupAction.FOLDER_DELETE: _on_popup_action_folder_delete()

		PopupAction.OPEN_SETTINGS: _on_popup_action_open_settings()


func _on_popup_action_open_settings() -> void:
	var settings_popup: Control = PopupManager.get_popup(PopupManager.EDITOR_SETTINGS)
	settings_popup.call("open_section", "File Panel")


func _on_popup_action_folder_create() -> void:
	_show_create_folder_dialog()


func _on_popup_action_folder_rename() -> void:
	var selected_item: TreeItem = tree.get_selected()
	var folder_path: String = str(selected_item.get_metadata(0))
	if not folder_path.ends_with("/") or folder_path == "/":
		return # Ensure it is a folder and not root

	var current_name: String = folder_path.trim_suffix("/").get_file()
	var popup: Control = PopupManager.get_popup(PopupManager.FOLDER_RENAME)
	popup.call("set_data", current_name, folder_path)


func _on_popup_action_folder_delete() -> void:
	_delete_selected()


func _on_popup_action_file_rename() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.FILE_RENAME)
	popup.call("set_data", FileLogic.get_data(tree.get_selected().get_metadata(0) as int))


func _on_popup_action_file_delete() -> void:
	_delete_selected()


func _on_popup_action_file_reload() -> void:
	FileLogic.reload(FileLogic.get_data(tree.get_selected().get_metadata(0) as int))


func _on_popup_action_file_relink() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Relink file ..."), FileDialog.FILE_MODE_OPEN_FILE)
	dialog.current_dir = file.path.get_base_dir()
	dialog.file_selected.connect(func(path: String) -> void:
			FileLogic.relink_file(file, path))
	add_child(dialog)
	dialog.popup_centered()


func _on_popup_action_file_save_temp_as() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	if file.type != Type.IMAGE:
		return

	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Save image to file"),
			FileDialog.FILE_MODE_SAVE_FILE,
			IMAGE_FORMATS)
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_PICTURES)
	dialog.file_selected.connect(func(path: String) -> void:
			FileLogic.save_image_to_file(file, path))
	add_child(dialog)
	dialog.popup_centered()


func _on_popup_action_file_extract_audio() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Save video audio to WAV"), FileDialog.FILE_MODE_SAVE_FILE, ["*.wav"])
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_MUSIC)

	dialog.file_selected.connect(func(path: String) -> void:
			FileLogic.save_audio_to_wav(file, path))
	add_child(dialog)
	dialog.popup_centered()


## Only for text.
func _on_popup_action_file_duplicate() -> void:
	var selected_item: TreeItem = tree.get_selected()
	if not selected_item:
		return
	var file: FileData = FileLogic.get_data(selected_item.get_metadata(0) as int)
	if not file or file.type != Type.TEXT:
		return _error("Duplicating only supported for text files right now!")
	var new_file: FileData = FileLogic.duplicate_text(file)
	tree.deselect_all()
	if file_items.has(new_file.id):
		file_items[new_file.id].select(0)


func _on_popup_action_file_create_proxy() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	ProxyHandler.request_generation(file)


func _on_popup_action_file_recreate_proxy() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	ProxyHandler.delete_proxy(file)
	ProxyHandler.request_generation(file)


func _on_popup_action_file_remove_proxy() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	ProxyHandler.delete_proxy(file)
	FileLogic.load_data(file)
	FileLogic.nickname_changed.emit(file)


func _on_popup_action_replace_audio() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.REPLACE_AUDIO)
	popup.call("load_data", tree.get_selected().get_metadata(0), true)


func _on_popup_action_open_in_file_manager() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	OS.shell_show_in_file_manager(ProjectSettings.globalize_path(file.path))


func _on_popup_action_copy_path() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	DisplayServer.clipboard_set(ProjectSettings.globalize_path(file.path))


func _on_popup_action_file_info() -> void:
	var file: FileData = FileLogic.get_data(tree.get_selected().get_metadata(0) as int)
	var popup: Control = PopupManager.get_popup(PopupManager.FILE_INFO)
	popup.call("load_data", file.id)


func _get_list_drag_data(_pos: Vector2) -> Draggable:
	var draggable: Draggable = Draggable.new()
	var selected: TreeItem = tree.get_next_selected(folder_items["/"])
	if selected == null:
		return null
	draggable.is_file = true

	while true:
		var metadata: Variant = selected.get_metadata(0)
		var file_ids: Array[int] = []

		if str(metadata).is_valid_int(): # File.
			var file_id: int = metadata as int
			file_ids.append(file_id)
		else: # Folder.
			var folder_path: String = str(metadata)
			draggable.folders.append(folder_path)
			file_ids = _get_recursive_ids(selected)

		for file_id: int in file_ids:
			if file_id in draggable.ids:
				continue
			draggable.ids.append(file_id)
			draggable.duration += FileLogic.get_data(file_id).duration
		selected = tree.get_next_selected(selected)
		if selected == null:
			break # End of selected TreeItem's.
	var frame_offset: int = roundi(DRAG_OFFSET_PIXELS / Timeline.zoom)
	draggable.mouse_offset = mini(floori(draggable.duration / 2.0), frame_offset)
	return draggable


func _add_folder_to_tree(folder: String) -> void:
	if folder_items.has(folder):
		_debug("Folder '%s' already exists!" % folder)
		return

	# Check if all parent folders exist or not.
	var folders: PackedStringArray = folder.split('/', false)
	var check_path: String = "/"
	var previous_folder: TreeItem = folder_items["/"]

	for i: int in folders.size():
		var parent_path: String = check_path
		check_path += folders[i] + "/"

		if !folder_items.has(check_path):
			folder_items[check_path] = tree.create_item(previous_folder)
			folder_items[check_path].set_custom_minimum_height(26)
			folder_items[check_path].set_text(0, folders[i])
			folder_items[check_path].set_icon(0, load(Library.ICON_FOLDER) as Icon)
			folder_items[check_path].set_icon_max_width(0, 20)
			folder_items[check_path].set_metadata(0, check_path)
			_sort_folder(parent_path)

		previous_folder = folder_items[check_path]


func _add_file_to_tree(file: FileData) -> void:
	if file_items.has(file.id): return

	# Create item for the file panel tree.
	var file_nickname: String = file.nickname
	if !folder_items.keys().has(file.folder):
		_add_folder_to_tree(file.folder)

	if Settings.get_use_proxies():
		if !file.proxy_path.is_empty() and FileAccess.file_exists(file.proxy_path):
			file_nickname += " [P]"

	file_items[file.id] = tree.create_item(folder_items[file.folder])
	file_items[file.id].set_text(0, file_nickname)
	file_items[file.id].set_metadata(0, file.id)
	file_items[file.id].set_icon(0, Thumbnailer.get_thumb(file))
	file_items[file.id].set_icon_max_width(0, 70)
	file_items[file.id].visible = _is_file_type_visible(file)

	if !Thumbnailer.data.has(file.path) and file.type != Type.AUDIO and not file.path.begins_with("temp://"):
		file_items[file.id].set_icon_modulate(0, Color(1, 1, 1, 0.4))
	_update_file_tooltip(file)
	_sort_folder(file.folder)


func _on_update_thumb(file: FileData) -> void:
	if !FileLogic.has(file.id): return _on_deleted(file.id)
	if not file_items.has(file.id): return

	file_items[file.id].set_icon(0, Thumbnailer.get_thumb(file))
	file_items[file.id].set_icon_modulate(0, Color.WHITE)
	_update_file_tooltip(file)


func _sort_folder(folder: String) -> void:
	var folder_item: TreeItem = folder_items[folder]
	var sorted_folders: Array[TreeItem] = []
	var sorted_files: Array[TreeItem] = []
	var child: TreeItem = folder_item.get_first_child()

	while child:
		if str(child.get_metadata(0)).is_valid_int():
			sorted_files.append(child)
		else:
			sorted_folders.append(child)
		child = child.get_next()

	var first_child: TreeItem = folder_item.get_first_child()
	var last_item: TreeItem = null
	sorted_folders.sort_custom(func(item_a: TreeItem, item_b: TreeItem) -> bool:
			return item_a.get_text(0).naturalnocasecmp_to(item_b.get_text(0)) < 0)
	sorted_files.sort_custom(func(item_a: TreeItem, item_b: TreeItem) -> bool:
			return item_a.get_text(0).naturalnocasecmp_to(item_b.get_text(0)) < 0)

	for item: TreeItem in sorted_folders:
		if last_item != null:
			item.move_after(last_item)
		elif item != first_child:
			item.move_before(first_child)
		last_item = item

	for item: TreeItem in sorted_files:
		if last_item != null:
			item.move_after(last_item)
		elif item != first_child:
			item.move_before(first_child)
		last_item = item


func _on_added(file: FileData) -> void:
	# There's a possibility that the file was too large
	# and that it did not get added.
	_add_file_to_tree(file)
	_apply_search_filter(search_line_edit.text)


func _on_deleted(file_id: int) -> void:
	_file_info_cache.erase(file_id)
	if file_items.has(file_id):
		var item: TreeItem = file_items[file_id]
		if is_instance_valid(item):
			item.free()
		if !file_items.erase(file_id):
			_error("Couldn't erase '%s' from file_items!" % file_id)


func _on_moved(file: FileData) -> void:
	if file_items.has(file.id):
		_on_deleted(file.id)
		_add_file_to_tree(file)
		_apply_search_filter(search_line_edit.text)


func _on_path_updated(file: FileData) -> void:
	_file_info_cache.erase(file.id)
	if file.type == Type.COLOR and file_items.has(file.id):
		var file_item: TreeItem = file_items[file.id]
		if is_instance_valid(file_item):
			file_item.set_icon(0, Thumbnailer.get_thumb(file))
	_update_file_tooltip(file)


func _on_file_reloaded(file: FileData) -> void:
	_file_info_cache.erase(file.id)
	_update_file_tooltip(file)


func _on_nickname_changed(file: FileData) -> void:
	if not file_items.has(file.id): return

	var file_nickname: String = file.nickname

	if Settings.get_use_proxies():
		if !file.proxy_path.is_empty() and FileAccess.file_exists(file.proxy_path):
			file_nickname += " [P]"

	file_items[file.id].set_text(0, file_nickname)
	_update_file_tooltip(file)
	_sort_folder(file.folder)
	_apply_search_filter(search_line_edit.text)


func _on_folder_added(path: String) -> void:
	if !folder_items.has(path):
		_add_folder_to_tree(path)
		_apply_search_filter(search_line_edit.text)


func _on_folder_deleted(path: String) -> void:
	if folder_items.has(path):
		var item: TreeItem = folder_items[path]
		item.free()
		if !folder_items.erase(path):
			_error("Couldn't erase '%s' from folder_items!" % path)


func _on_folder_renamed(_old_path: String, _new_path: String) -> void:
	if not _tree_rebuild_pending:
		_tree_rebuild_pending = true
		_rebuild_tree.call_deferred()


func _rebuild_tree() -> void:
	_tree_rebuild_pending = false

	var expanded_folders: Array[String] = []
	for path: String in folder_items:
		var item: TreeItem = folder_items[path]
		if is_instance_valid(item) and not item.collapsed:
			expanded_folders.append(path)

	var selected_metadata: Variant = null
	var selected_item: TreeItem = tree.get_selected()
	if is_instance_valid(selected_item):
		selected_metadata = selected_item.get_metadata(0)

	tree.clear()
	folder_items.clear()
	file_items.clear()

	folder_items["/"] = tree.create_item()
	folder_items["/"].set_metadata(0, "/")

	for folder: String in FolderLogic.folders:
		if not folder_items.has(folder):
			_add_folder_to_tree(folder)

	for file: FileData in FileLogic.files.values():
		_add_file_to_tree(file)

	for path: String in folder_items:
		if folder_items.has(path) and is_instance_valid(folder_items[path]):
			folder_items[path].collapsed = not (path in expanded_folders)

	if selected_metadata != null:
		if typeof(selected_metadata) == TYPE_STRING:
			if folder_items.has(selected_metadata) and is_instance_valid(folder_items[selected_metadata]):
				folder_items[selected_metadata].select(0)
		else:
			if file_items.has(selected_metadata) and is_instance_valid(file_items[selected_metadata]):
				file_items[selected_metadata].select(0)

	_apply_search_filter(search_line_edit.text)


func _on_search_text_changed(new_text: String) -> void:
	_apply_search_filter(new_text)


func _apply_search_filter(search_query: String) -> void:
	var root_item: TreeItem = folder_items.get("/")
	if not is_instance_valid(root_item):
		return

	var normalized_query: String = search_query.strip_edges().to_lower()
	var child_item: TreeItem = root_item.get_first_child()
	while child_item:
		_filter_tree_item(child_item, normalized_query, false)
		child_item = child_item.get_next()


func _on_module_setting_changed(module_folder: String, setting_id: String, value: Variant) -> void:
	if module_folder != "core_file_panel":
		return

	if setting_id == "show_text_files":
		_show_text_files = value as bool
		_update_add_file_menu()
		_apply_search_filter(search_line_edit.text)
	elif setting_id == "show_color_files":
		_show_color_files = value as bool
		_update_add_file_menu()
		_apply_search_filter(search_line_edit.text)


func _update_add_file_menu() -> void:
	var file_popup: PopupMenu = file_menu_button.get_popup()
	file_popup.clear()
	file_popup.add_icon_item(load(Library.ICON_FILE_VIDEO) as Texture2D, tr("Add files"), 0)
	file_popup.add_icon_item(load(Library.ICON_OPEN) as Texture2D, tr("Add folder"), 1)
	if _show_text_files:
		file_popup.add_icon_item(load(Library.ICON_FILE_TEXT) as Texture2D, tr("Add text"), 2)
	if _show_color_files:
		file_popup.add_icon_item(load(Library.ICON_FILE_COLOR) as Texture2D, tr("Add color"), 3)

	# Setting the max width needs to be done in this way.
	for item_index: int in file_popup.item_count:
		file_popup.set_item_icon_max_width(item_index, 21)
	Utils.set_menu_action_shortcut(file_popup, 0, "import_files")


func _is_file_type_visible(file_data: FileData) -> bool:
	if file_data == null:
		return false
	if file_data.type == Type.TEXT and not _show_text_files:
		return false
	if file_data.type == Type.COLOR and not _show_color_files:
		return false
	return true


func _filter_tree_item(tree_item: TreeItem, normalized_query: String, force_show: bool) -> bool:
	var metadata: Variant = tree_item.get_metadata(0)
	if str(metadata).is_valid_int():
		var file_data: FileData = FileLogic.get_data(metadata as int)
		if not _is_file_type_visible(file_data):
			tree_item.deselect(0)
			tree_item.visible = false
			return false
		var is_match: bool = (
				normalized_query.is_empty()
				or force_show
				or (file_data != null and file_data.nickname.to_lower().contains(normalized_query)))
		tree_item.visible = is_match
		return is_match

	var child_item: TreeItem
	if normalized_query.is_empty() or force_show:
		tree_item.visible = true
		child_item = tree_item.get_first_child()
		while child_item:
			_filter_tree_item(child_item, normalized_query, force_show)
			child_item = child_item.get_next()
		return true

	var folder_matches: bool = tree_item.get_text(0).to_lower().contains(normalized_query)
	var has_visible_child: bool = false
	child_item = tree_item.get_first_child()
	while child_item:
		if _filter_tree_item(child_item, normalized_query, folder_matches):
			has_visible_child = true
		child_item = child_item.get_next()

	var should_show: bool = folder_matches or has_visible_child
	tree_item.visible = should_show
	if has_visible_child:
		tree_item.collapsed = false
	return should_show


func _get_recursive_ids(item: TreeItem) -> Array[int]:
	var ids: Array[int] = []
	var child: TreeItem = item.get_first_child()

	while child:
		var metadata: Variant = child.get_metadata(0)
		if str(metadata).is_valid_int():
			ids.append(metadata as int) # File.
		else:
			ids.append_array(_get_recursive_ids(child)) # Folder.
		child = child.get_next()
	return ids


func _show_create_folder_dialog() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.CREATE_FOLDER)
	(popup.get("confirmed") as Signal).connect(func(folder_name: String) -> void:
			folder_name = folder_name.strip_edges()
			if folder_name not in ["", "/"]:
				_create_folder_at_selected(folder_name))
	popup.call("set_data")


func _create_folder_at_selected(folder_name: String) -> void:
	var selected_item: TreeItem = tree.get_selected()
	var parent_path: String = "/"

	if selected_item:
		var metadata: Variant = selected_item.get_metadata(0)
		if str(metadata).is_valid_int(): # File
			var file: FileData = FileLogic.get_data(metadata as int)
			parent_path = file.folder
		else:
			parent_path = str(metadata)
	if not parent_path.ends_with("/"):
		parent_path += "/"

	var full_path: String = parent_path + folder_name + "/"
	if full_path not in folder_items:
		FolderLogic.add(full_path)


func _can_drop_list_data(at_position: Vector2, data: Variant) -> bool:
	if not data is Draggable or not (data as Draggable).is_file:
		return false
	var item: TreeItem = tree.get_item_at_position(at_position)
	var section: int = tree.get_drop_section_at_position(at_position)

	tree.drop_mode_flags = Tree.DROP_MODE_ON_ITEM | Tree.DROP_MODE_INBETWEEN
	return not (item and section == 0 and str(item.get_metadata(0)).is_valid_int()) # Can't drop in files


func _drop_list_data(at_position: Vector2, data: Variant) -> void:
	if not data is Draggable or not (data as Draggable).is_file:
		return

	var draggable: Draggable = data
	var item: TreeItem = tree.get_item_at_position(at_position)
	var section: int = tree.get_drop_section_at_position(at_position)
	var target_folder: String = "/"
	if item:
		var metadata: Variant = item.get_metadata(0)
		if section == 0:
			target_folder = str(metadata)
		else:
			var parent_item: TreeItem = item.get_parent()
			if parent_item:
				target_folder = str(parent_item.get_metadata(0))

	var files: Array[FileData] = []
	for file_id: int in draggable.ids:
		var file: FileData = FileLogic.get_data(file_id)
		var in_dragged_folder: bool = false
		for folder_path: String in draggable.folders:
			if file.folder.begins_with(folder_path):
				in_dragged_folder = true
				break
		if not in_dragged_folder:
			files.append(file)
	if not files.is_empty():
		FileLogic.move(files, target_folder)

	var top_folders: Array[String] = []
	for folder_path: String in draggable.folders:
		var is_sub: bool = false
		for other: String in draggable.folders:
			if folder_path != other and folder_path.begins_with(other):
				is_sub = true
				break

		if not is_sub:
			top_folders.append(folder_path)

	for folder_path: String in top_folders:
		var folder_name: String = folder_path.trim_suffix("/").get_file()
		var new_path: String = target_folder + folder_name + "/"
		if not target_folder.begins_with(folder_path) and folder_path != new_path:
			FolderLogic.rename(folder_path, new_path)


func _get_selected_items() -> Array[TreeItem]:
	var selected_items: Array[TreeItem] = []
	var current: TreeItem = tree.get_next_selected(null)
	while current:
		selected_items.append(current)
		current = tree.get_next_selected(current)
	return selected_items


func _delete_selected() -> void:
	var selected_items: Array[TreeItem] = _get_selected_items()
	if selected_items.is_empty():
		return

	var selected_folders: Array[String] = []
	var selected_file_ids: Array[int] = []
	for item: TreeItem in selected_items:
		var metadata: Variant = item.get_metadata(0)
		if str(metadata).is_valid_int(): # File.
			var file_id: int = metadata as int
			if file_id not in selected_file_ids:
				selected_file_ids.append(file_id)
		else: # Folder.
			var folder_path: String = str(metadata)
			if folder_path != "/" and folder_path not in selected_folders:
				selected_folders.append(folder_path)

	var top_folders: Array[String] = []
	for folder_path: String in selected_folders:
		var is_subfolder: bool = false
		for other_folder: String in selected_folders:
			if folder_path != other_folder and folder_path.begins_with(other_folder):
				is_subfolder = true
				break
		if not is_subfolder:
			top_folders.append(folder_path)

	var standalone_file_ids: Array[int] = []
	for file_id: int in selected_file_ids:
		var file: FileData = FileLogic.get_data(file_id)
		if not file:
			continue

		var in_deleted_folder: bool = false
		for folder_path: String in top_folders:
			if file.folder.begins_with(folder_path):
				in_deleted_folder = true
				break
		if not in_deleted_folder:
			standalone_file_ids.append(file_id)
	if not standalone_file_ids.is_empty():
		FileLogic.delete(standalone_file_ids)
	for folder_path: String in top_folders:
		FolderLogic.delete(folder_path)


func _update_all_tooltips() -> void:
	for file: FileData in FileLogic.files.values():
		_update_file_tooltip(file)


func _update_file_tooltip(file: FileData) -> void:
	if not file or not file_items.has(file.id) or not is_instance_valid(file_items[file.id]):
		return

	var lines: PackedStringArray = [file.nickname]
	var type_name: String = tr("Unknown")
	match file.type:
		Type.VIDEO: type_name = tr("Video")
		Type.AUDIO: type_name = tr("Audio")
		Type.IMAGE: type_name = tr("Image")
		Type.TEXT: type_name = tr("Text")
		Type.COLOR: type_name = tr("Color")
		Type.SCENE: type_name = tr("Scene")

	var is_temp: bool = file.path.begins_with("temp://")
	var is_missing: bool = not is_temp and not FileAccess.file_exists(file.path)
	if is_missing:
		lines.append("%s: %s (%s)" % [tr("Type"), type_name, tr("Missing")])
	else:
		lines.append("%s: %s" % [tr("Type"), type_name])

	if file.duration > 0:
		var duration_str: String = Format.time_str_from_frame(file.duration, Project.data.framerate, false)
		lines.append("%s: %s (%d %s)" % [tr("Duration"), duration_str, file.duration, tr("frames")])

	var raw_data: Variant = FileLogic.data.get(file.id)
	if file.type == Type.VIDEO and raw_data is Video:
		var video: Video = raw_data as Video
		if not EditorCore.active_tasks.has(video.get_instance_id()):
			_file_info_cache[file.id] = {
					"resolution": video.get_resolution(),
					"framerate": video.get_framerate(),
					"codec": video.get_video_codec().to_upper() }

		if _file_info_cache.has(file.id):
			var info: Dictionary = _file_info_cache[file.id]
			var resolution: Vector2i = info["resolution"] as Vector2i
			var framerate: float = info["framerate"] as float
			var codec: String = info["codec"] as String
			if resolution != Vector2i.ZERO:
				lines.append("%s: %dx%d (%.2f framerate)" % [tr("Resolution"), resolution.x, resolution.y, framerate])

			var details: PackedStringArray = []
			if not codec.is_empty():
				details.append("%s: %s" % [tr("Codec"), codec])
			details.append("%s: %d" % [tr("Audio streams"), file.audio_streams.size()])
			lines.append(" | ".join(details))
	elif file.type == Type.AUDIO and raw_data is AudioStreamFFmpeg:
		var audio_stream: AudioStreamFFmpeg = raw_data as AudioStreamFFmpeg
		var codec: String = audio_stream.get_audio_codec().to_upper()
		var bitrate: int = audio_stream.get_audio_bitrate()
		var details: PackedStringArray = []
		if not codec.is_empty():
			details.append("%s: %s" % [tr("Codec"), codec])
		if bitrate > 0:
			details.append("%s: %s/s" % [tr("Bitrate"), String.humanize_size(bitrate)])
		if not details.is_empty():
			lines.append(" | ".join(details))
	elif file.type == Type.COLOR:
		var color_value: Variant = FileLogic.data.get(file.id)
		if color_value is Color:
			lines.append("%s: #%s" % [tr("Color"), (color_value as Color).to_html().to_upper()])
		else:
			lines.append("%s: #%s" % [tr("Color"),
					Color.from_string(file.path.get_slice("#", 1), Color.WHITE).to_html().to_upper()])

	if file.type == Type.VIDEO and not file.proxy_path.is_empty() and FileAccess.file_exists(file.proxy_path):
		lines.append("%s: %s" % [tr("Proxy"), tr("Active") if Settings.get_use_proxies() else tr("Generated")])

	if file.ato_active and file.ato_file != -1 and FileLogic.has(file.ato_file):
		lines.append("%s: %s" % [tr("Replaced audio"), FileLogic.get_data(file.ato_file).nickname])

	if not is_temp:
		if not is_missing:
			var file_size: int = FileAccess.get_size(ProjectSettings.globalize_path(file.path))
			if file_size >= 0:
				lines.append("%s: %s" % [tr("Size"), String.humanize_size(file_size)])
		lines.append("%s: %s" % [tr("Path"), file.path])

	if not Thumbnailer.data.has(file.path) and file.type != Type.AUDIO and not is_temp:
		lines.append(tr("(Loading thumbnail...)"))
	file_items[file.id].set_tooltip_text(0, "\n".join(lines))


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
