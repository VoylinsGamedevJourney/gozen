class_name EditorUI
extends Control

static var instance: EditorUI


@export var menu_bar: MenuBar

@export var workspaces: TabContainer
@export var workspace_buttons_hbox: HBoxContainer


# Workspace variables.
var workspace_buttons: Array[Button] = []
var workspace_button_group: ButtonGroup = ButtonGroup.new()



func _ready() -> void:
	instance = self

	# Printing startup info.
	print_rich(Format.HEADER % ["purple", "GoZen - Video Editor"])
	_info("GoZen Version", ProjectSettings.get_setting("application/config/version"))
	_info("OS", "%s - %s" % [OS.get_name(), OS.get_version_alias()])
	_info("Distribution", OS.get_distribution_name())
	_info("Model", OS.get_model_name())
	_info("Processor", OS.get_processor_name())
	_info("Threads", OS.get_processor_count())
	_info("Ram", "\n\tTotal: %s GB\n\tAvailable: %s GB" % [
				str("%0.2f" % (OS.get_memory_info().physical/1_073_741_824)),
				str("%0.2f" % (OS.get_memory_info().available/1_073_741_824))])
	_info("Video adapter", "\n\tName: %s\n\tVersion: %s\n\tType: %s" % [
				RenderingServer.get_video_adapter_name(),
				RenderingServer.get_video_adapter_api_version(),
				RenderingServer.get_video_adapter_type()])
	_info("Locale", OS.get_locale())
	_info("Startup args", OS.get_cmdline_args())
	print_rich(Format.FOOTER % "purple")

	if OS.get_name() == "Windows":
		register_windows_file_icons()
	elif OS.get_name() in ["Linux", "FreeBSD"]:
		register_linux_file_icons()

	InputManager.on_show_editor_workspace.connect(switch_workspace.bind(0))
	InputManager.on_show_render_workspace.connect(switch_workspace.bind(1))
	InputManager.on_switch_workspace.connect(switch_workspace_quick)
	WorkspaceManager.workspace_added.connect(_on_workspace_added)
	Settings.on_show_menu_bar_changed.connect(func(value: bool) -> void: menu_bar.visible = value)
	Settings.on_localization_updated.connect(_rebuild_menu_bar)

	# Populate workspaces + buttons.
	for workspace_name: String in WorkspaceManager.available_workspaces:
		_add_workspace_tab(workspace_name)

	# Create menu buttons.
	_create_project_popup_menu()
	_create_edit_popup_menu()
	if not OS.has_feature("lite"):
		_create_view_popup_menu() # Only for full and self-compiled versions.
	_create_preferences_popup_menu()
	_create_info_popup_menu()

	Settings.on_show_menu_bar_changed.emit(Settings.get_show_menu_bar())

	PhysicsServer2D.set_active(false)
	PhysicsServer3D.set_active(false)

	# Check if editor got opened with a project path as argument.
	# --new-h or --new-horizontal or --new = quickstarts a horizontal project (similar to the quickstart button in the start screen).
	# --new-v or --new-vertical = quickstarts a vertical project (similar to the quickstart button in the start screen).
	# --clean-settings = deletes the settings data.
	# --clean-cache = deletes the cached data.
	# --clean-all = deletes all the data which is stored in 'user://' (still need to figure out how to put stuff in .config instead of .local).
	# --view = gives a video player instead of the editor with the current project playing in a loop.
	# --render <output path> = opens the project in the view mode, but with the rendering stuff happening instead, on render complete it shows the popup, after closing the popup the editor close. The output path is just the same folder and same name as the project file but with a different extension if no output path was provided.
	# --render-quick <output path> = opens the project in the view mode, but with the rendering stuff happening instead, on render complete it closes the editor completely. The output path is just the same folder and same name as the project file but with a different extension.
	# --render-video-only = renders video without audio.
	# --render-audio-only = renders video without visuals.
	# --render-draft = renders a low quality version of the video for quick checking.
	# --render-profile <profile name> = uses the profile chosen to render the video out (only applicable with '--render' and '--render-quick').
	# --safe-mode = starts the editor without any modules activated.
	# --reset-layout = resets the editor layout to the default edit and render layouts.

	var open_project_path: String = ""
	var open_media_path: String = ""
	var render_output_path: String = ""
	var render_profile_name: String = ""

	var is_view_mode: bool = false
	var is_render_mode: bool = false
	var is_quick_render_mode: bool = false
	var is_video_only: bool = false
	var is_audio_only: bool = false
	var is_render_draft: bool = false

	var is_clean_cache: bool = false
	var is_clean_settings: bool = false
	var is_reset_layout: bool = false

	var create_new_horizontal: bool = false
	var create_new_vertical: bool = false

	var args: PackedStringArray = OS.get_cmdline_args()
	var i: int = 0
	while i < args.size():
		var arg: String = args[i]
		var clean_arg: String = arg.to_lower()

		if clean_arg.ends_with(Project.EXTENSION):
			open_project_path = arg
		elif FileLogic.check(arg):
			open_media_path = arg
		elif clean_arg in ["--new", "--new_h", "--new-horizontal"]:
			create_new_horizontal = true
		elif clean_arg in ["--new_v", "--new-vertical"]:
			create_new_vertical = true
		elif clean_arg == "--clean-cache":
			is_clean_cache = true
		elif clean_arg == "--clean-settings":
			is_clean_settings = true
		elif clean_arg == "--clean-all":
			is_clean_cache = true
			is_clean_settings = true
		elif clean_arg == "--reset-layout":
			is_reset_layout = true
#--- DIFFERENT MODES ---
		elif clean_arg == "--view":
			is_view_mode = true
		elif clean_arg in ["--render", "--render-quick"]:
			is_render_mode = true
			is_quick_render_mode = clean_arg == "--render-quick"
			if i + 1 < args.size() and not args[i + 1].begins_with("--") and not args[i + 1].ends_with(Project.EXTENSION):
				render_output_path = args[i + 1]
				i += 1
		elif clean_arg == "--render-profile":
			if i + 1 < args.size() and not args[i + 1].begins_with("--") and not args[i + 1].ends_with(Project.EXTENSION):
				render_profile_name = args[i + 1]
				i += 1
		elif clean_arg == "--render-video-only":
			is_video_only = true
		elif clean_arg == "--render-audio-only":
			is_audio_only = true
		elif clean_arg == "--render-draft":
			is_render_draft = true
		i += 1

	if is_clean_cache:
		_delete_dir_contents(Thumbnailer.folder_files)
		_delete_dir_contents(FileLogic.wave_folder)
		_delete_dir_contents(Settings.get_proxies_path())

	if is_clean_settings:
		Settings.data = SettingsData.new()
		Settings.save()

	if is_reset_layout:
		_delete_dir_contents(WorkspaceManager.get_workspaces_dir())
		WorkspaceManager.reset_workspaces()
		_rebuild_workspace_tabs()

	if !open_project_path.is_empty():
		await Project.open(open_project_path)
	elif !open_media_path.is_empty():
		_open_media_path(open_media_path)
	elif create_new_horizontal:
		var request: RequestProjectNew = RequestProjectNew.new()
		request.resolution = Settings.get_quick_create_horizontal_res()
		request.framerate = Settings.get_quick_create_horizontal_fps()
		Project.new_project(request)
	elif create_new_vertical:
		var request: RequestProjectNew = RequestProjectNew.new()
		request.resolution = Settings.get_quick_create_vertical_res()
		request.framerate = Settings.get_quick_create_vertical_fps()
		Project.new_project(request)
	else:
		PopupManager.open(PopupManager.STARTUP_SCREEN)
		if Settings.get_is_first_time():
			PopupManager.open(PopupManager.WELCOME_SCREEN)

	if args.has("--safe-mode"):
		NotificationManager.warning(tr("Safe mode enabled: User modules and custom scenes are disabled."))
	ModuleManager.process_startup_security_prompts.call_deferred()

	if is_view_mode or is_render_mode:
		menu_bar.visible = false
		workspace_buttons_hbox.visible = false

		workspaces.current_tab = 0
		WorkspaceManager.workspace_root = workspaces.get_child(0)

		var layout: WorkspaceLayout = WorkspaceLayout.new()
		var view_tab: WorkspaceNode = WorkspaceNode.new()

		layout.name = "ViewOnly"
		view_tab.type = WorkspaceNode.TAB
		view_tab.panel_ids = ["ViewPanel"]

		layout.root = view_tab

		WorkspaceManager.current_workspace_layout = layout
		WorkspaceManager._clear_workspace()

		var root: Control = WorkspaceManager._build_node(layout.root)
		WorkspaceManager.workspace_root.add_child(root)
		root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

		if is_render_mode:
			await get_tree().process_frame
			RenderManager.update_encoder_status.connect(_on_cli_render_status_check.bind(is_quick_render_mode))
			await RenderManager.start_cli_render(render_output_path, render_profile_name, is_video_only, is_audio_only, is_render_draft)
		elif is_view_mode:
			# TODO: Create a better view mode screen with playback controls.
			EditorCore.play_changed.connect(func(playing: bool) -> void:
					if not playing and EditorCore.frame_nr >= Project.data.timeline_end:
						EditorCore.set_frame(0)
						EditorCore.on_play_pressed())
			EditorCore.on_play_pressed()
	else:
		switch_workspace(0)


func _rebuild_workspace_tabs() -> void:
	for workspace_button: Button in workspace_buttons:
		workspace_buttons_hbox.remove_child(workspace_button)
		workspace_button.queue_free()
	workspace_buttons.clear()

	for workspace_tab: Node in workspaces.get_children():
		workspaces.remove_child(workspace_tab)
		workspace_tab.queue_free()

	for workspace_name: String in WorkspaceManager.available_workspaces:
		_add_workspace_tab(workspace_name)


func _delete_dir_contents(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return

	var dir: DirAccess = DirAccess.open(path)
	if not dir:
		return

	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while file_name != "":
		if file_name not in [".", ".."]:
			var full_path: String = path.path_join(file_name)
			if dir.current_is_dir():
				_delete_dir_contents(full_path)
				dir.remove(file_name)
			else:
				dir.remove(file_name)
		file_name = dir.get_next()
	dir.list_dir_end()


func _on_cli_render_status_check(status: int, is_quick_render: bool) -> void:
	if status < 0 or status == RenderManager.Status.FINISHED:
		if is_quick_render:
			get_tree().quit()
			return
		var dialogs: Array[Node] = get_tree().root.find_children("*", "AcceptDialog", true, false)
		for dialog: AcceptDialog in dialogs:
			if not dialog.canceled.is_connected(get_tree().quit):
				dialog.canceled.connect(get_tree().quit)
				dialog.confirmed.connect(get_tree().quit)


#--- Menu bar functions ---

func _create_project_popup_menu() -> void:
	var menu: PopupMenu = PopupMenu.new()
	menu.name = "Project"
	menu.title = tr("Project")
	menu_bar.add_child(menu)
	menu.add_theme_constant_override("icon_max_width", 20)

	menu.add_icon_item(load(Library.ICON_ADD) as Icon, tr("New project"), 0)
	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_SAVE) as Icon, tr("Save project"), 1)
	Utils.set_menu_action_shortcut(menu, 1, "save_project")
	menu.add_icon_item(load(Library.ICON_SAVE) as Icon, tr("Save project as ..."), 2)
	Utils.set_menu_action_shortcut(menu, 2, "save_project_as")
	if not OS.has_feature("lite"):
		menu.add_icon_item(load(Library.ICON_FILE_VIDEO) as Icon, tr("Pack project ..."), 3)
		menu.set_item_tooltip(menu.get_item_index(3), tr("Create a zip file with the *.gozen project file and all files used in the project."))
	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_OPEN) as Icon, tr("Open project"), 4)
	Utils.set_menu_action_shortcut(menu, 4, "open_project")

	var recent_submenu: PopupMenu = PopupMenu.new()
	recent_submenu.name = "RecentProjectsSubMenu"
	menu.add_child(recent_submenu)
	menu.add_submenu_node_item(tr("Recent projects"), recent_submenu, 5)
	menu.set_item_icon(menu.get_item_index(5), load(Library.ICON_OPEN) as Icon)

	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_HORIZONTAL) as Icon, tr("Project manager"), 6)
	menu.add_icon_item(load(Library.ICON_WELCOME) as Icon, tr("Welcome screen"), 9)
	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_PROJECT_SETTINGS) as Icon, tr("Project settings"), 7)
	Utils.set_menu_action_shortcut(menu, 7, "open_project_settings")
	menu.add_icon_item(load(Library.ICON_CLOSE) as Icon, tr("Quit"), 8)

	menu.id_pressed.connect(_on_project_popup_menu_id_pressed)
	menu.about_to_popup.connect(_on_project_menu_about_to_popup.bind(recent_submenu))


func _on_project_menu_about_to_popup(recent_submenu: PopupMenu) -> void:
	recent_submenu.clear()
	if not FileAccess.file_exists(Project.RECENT_PROJECTS_FILE):
		return
	var file: FileAccess = FileAccess.open(Project.RECENT_PROJECTS_FILE, FileAccess.READ)
	var path: String = file.get_line().strip_edges()
	var id: int = 0
	var added_paths: Array[String] = []
	while not file.eof_reached():
		if path.contains(Project.EXTENSION) and not added_paths.has(path):
			recent_submenu.add_item(path.get_file().trim_suffix(Project.EXTENSION), id)
			recent_submenu.set_item_metadata(id, path)
			added_paths.append(path)
			id += 1
		path = file.get_line().strip_edges()
	file.close()

	if not recent_submenu.id_pressed.is_connected(_on_recent_project_pressed):
		recent_submenu.id_pressed.connect(_on_recent_project_pressed.bind(recent_submenu))


func _on_recent_project_pressed(id: int, recent_submenu: PopupMenu) -> void:
	var path: String = recent_submenu.get_item_metadata(id)
	if not path.is_empty():
		Project.check_unsaved_and_perform(func() -> void:
				Project._cleanup()
				await get_tree().process_frame
				await Project.open(path))


func _on_project_popup_menu_id_pressed(id: int) -> void:
	match id:
		0:
			if not get_tree().root.has_node("StartupPanel"):
				var popup: Control = PopupManager.get_popup(PopupManager.STARTUP_SCREEN)
				popup.get("tab_container").current_tab = 1
		1: Project.save()
		2: Project.save_as()
		3: Project.archive_as()
		#-------------
		4: Project.open_project()
		# 5 is Recent projects
		6: PopupManager.open(PopupManager.STARTUP_SCREEN)
		9: PopupManager.open(PopupManager.WELCOME_SCREEN)
		#-------------
		7: PopupManager.open(PopupManager.PROJECT_SETTINGS)
		8: Project._on_close()


func _create_edit_popup_menu() -> void:
	var menu: PopupMenu = PopupMenu.new()
	menu.name = "Edit"
	menu.title = tr("Edit")
	menu_bar.add_child(menu)
	menu.add_theme_constant_override("icon_max_width", 20)

	menu.add_icon_item(load(Library.ICON_UNDO) as Icon, tr("Undo"), 0)
	Utils.set_menu_action_shortcut(menu, 0, "ui_undo")
	menu.add_icon_item(load(Library.ICON_REDO) as Icon, tr("Redo"), 1)
	Utils.set_menu_action_shortcut(menu, 1, "ui_redo")
	menu.add_icon_item(load(Library.ICON_REFRESH) as Icon, tr("History"), 2)

	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_FILE_ADD) as Texture2D, tr("Add files"), 3)
	Utils.set_menu_action_shortcut(menu, 3, "import_files")
	menu.add_icon_item(load(Library.ICON_OPEN) as Texture2D, tr("Add folder"), 4)
	menu.add_icon_item(load(Library.ICON_FILE_TEXT) as Texture2D, tr("Add text"), 5)
	menu.add_icon_item(load(Library.ICON_FILE_COLOR) as Texture2D, tr("Add color"), 6)

	menu.id_pressed.connect(_on_edit_popup_menu_id_pressed)


func _on_edit_popup_menu_id_pressed(id: int) -> void:
	match id:
		0: UndoManager.undo()
		1: UndoManager.redo()
		2: UndoManager.open_history()
		3: FileLogic.open_import_files_dialog()
		4: FileLogic.open_import_folder_dialog()
		5: FileLogic.add(["temp://text"])
		6: PopupManager.open(PopupManager.COLOR_PICKER)


func _create_view_popup_menu() -> void:
	var menu: PopupMenu = PopupMenu.new()
	menu.name = "View"
	menu.title = tr("View")
	menu_bar.add_child(menu)
	menu.add_theme_constant_override("icon_max_width", 20)

	menu.add_icon_item(load(Library.ICON_SAVE) as Icon, tr("Save workspace"), 0)
	menu.add_icon_item(load(Library.ICON_HORIZONTAL) as Icon, tr("New workspace"), 1)
	menu.add_separator("", 2)
	menu.add_icon_item(load(Library.ICON_VISIBLE) as Icon, tr("Show panel titles"), 3)
	menu.add_separator(tr("Panels"), 4)

	menu.about_to_popup.connect(_on_view_popup_menu_about_to_popup.bind(menu))
	menu.id_pressed.connect(_on_view_popup_menu_id_pressed)


func _on_view_popup_menu_about_to_popup(menu: PopupMenu) -> void:
	var panels_sep_idx: int = menu.get_item_index(4)
	var start_idx: int = panels_sep_idx + 1

	while menu.item_count > start_idx:
		menu.remove_item(start_idx)

	var title_item_idx: int = menu.get_item_index(3)
	if WorkspaceManager.show_tab_titles:
		menu.set_item_text(title_item_idx, tr("Hide panel titles"))
	else:
		menu.set_item_text(title_item_idx, tr("Show panel titles"))

	var panel_names: Array = WorkspaceManager.active_panels.keys()
	for i: int in panel_names.size():
		var panel_name: String = panel_names[i]
		var panel: Control = WorkspaceManager.active_panels[panel_name]
		menu.add_check_item(panel_name, 10 + i) # Higher base ID to prevent conflicts
		menu.set_item_checked(
				menu.get_item_index(10 + i),
				panel.is_inside_tree())


func _on_view_popup_menu_id_pressed(id: int) -> void:
	if id >= 10:
		var panel_names: Array = WorkspaceManager.active_panels.keys()
		if id - 10 < panel_names.size():
			var panel_id: String = panel_names[id - 10]
			WorkspaceManager.toggle_panel(panel_id)

	match id:
		0: WorkspaceManager.save_current_workspace()
		1: _create_new_workspace()
		3: WorkspaceManager.toggle_tab_titles()


func _create_preferences_popup_menu() -> void:
	var menu: PopupMenu = PopupMenu.new()
	var is_macos_global_menu: bool = menu_bar.is_native_menu() and NativeMenu.has_system_menu(NativeMenu.APPLICATION_MENU_ID)
	menu.name = "Preferences"
	menu.title = tr("Preferences")
	if is_macos_global_menu:
		menu.system_menu_id = NativeMenu.APPLICATION_MENU_ID

	menu.add_theme_constant_override("icon_max_width", 20)
	menu.add_icon_item(load(Library.ICON_EDITOR_SETTINGS) as Icon, tr("Editor settings"), 0)
	Utils.set_menu_action_shortcut(menu, 0, "open_settings")
	if not OS.has_feature("lite"):
		menu.add_icon_item(load(Library.ICON_MODULE_MANAGER) as Icon, tr("Module manager"), 1)
		menu.add_separator()
		menu.add_icon_item(load(Library.ICON_COMMAND_PROMPT) as Icon, tr("Command bar"), 2)
		Utils.set_menu_action_shortcut(menu, 2, "open_command_bar")

	if is_macos_global_menu:
		menu.add_separator()

	menu.id_pressed.connect(_on_preferences_popup_menu_id_pressed)
	menu_bar.add_child(menu)


func _on_preferences_popup_menu_id_pressed(id: int) -> void:
	match id:
		0: PopupManager.open(PopupManager.EDITOR_SETTINGS)
		1: PopupManager.open(PopupManager.MODULE_MANAGER)
		# Line.
		2: PopupManager.open(PopupManager.COMMAND_BAR)


func _create_info_popup_menu() -> void:
	var menu: PopupMenu = PopupMenu.new()
	menu.name = "Info"
	menu.title = tr("Info")
	menu_bar.add_child(menu)
	menu.add_theme_constant_override("icon_max_width", 20)

	menu.add_icon_item(load(Library.ICON_BUG) as Icon, tr("Report bug"), 0)
	menu.add_icon_item(load(Library.ICON_MANUAL) as Icon, tr("Manual"), 1)
	menu.add_icon_item(load(Library.ICON_TUTORIALS) as Icon, tr("Tutorials"), 2)
	menu.add_icon_item(load(Library.ICON_LINK) as Icon, tr("Discord"), 3)
	menu.add_separator()
	menu.add_icon_item(load(Library.ICON_LINK) as Icon, tr("Website"), 4)
	menu.add_icon_item(load(Library.ICON_HELP) as Icon, tr("About GoZen"), 5)
	Utils.set_menu_action_shortcut(menu, 5, "help")

	menu.id_pressed.connect(_on_info_popup_menu_id_pressed)


func _on_info_popup_menu_id_pressed(id: int) -> void:
	match id:
		0: URL.open_report_bugs()
		1: URL.open_manual()
		2: URL.open_tutorials()
		3: URL.open_discord()
		#-------------
		4: URL.open_gozen()
		5: PopupManager.open(PopupManager.CREDITS)


func _create_new_workspace() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.NEW_WORKSPACE)
	(popup.get("confirmed") as Signal).connect(_on_create_new_workspace_confirmed)
	popup.call("set_data")


func _on_create_new_workspace_confirmed(workspace_name: String) -> void:
	workspace_name = workspace_name.strip_edges().capitalize()
	if not workspace_name.is_empty() and not WorkspaceManager.available_workspaces.has(workspace_name):
		WorkspaceManager.create_workspace(workspace_name)


func _rebuild_menu_bar() -> void:
	for child: Node in menu_bar.get_children():
		if child is PopupMenu:
			var popup_menu: PopupMenu = child as PopupMenu
			if popup_menu.system_menu_id != NativeMenu.INVALID_MENU_ID:
				popup_menu.system_menu_id = NativeMenu.INVALID_MENU_ID
		menu_bar.remove_child(child)
		child.free()

	_create_project_popup_menu()
	_create_edit_popup_menu()
	if not OS.has_feature("lite"):
		_create_view_popup_menu()
	_create_preferences_popup_menu()
	_create_info_popup_menu()


#--- Workspace functions ---

func _add_workspace_tab(workspace_name: String) -> void:
	var tab: Control = Control.new()
	tab.name = workspace_name
	workspaces.add_child(tab)

	var button: Button = Button.new()
	button.text = workspace_name
	button.theme_type_variation = "workspace_button"
	button.toggle_mode = true
	button.button_group = workspace_button_group

	button.pressed.connect(_on_add_workspace_tab_button_pressed.bind(button))
	button.gui_input.connect(_on_add_workspace_tab_gui_input.bind(workspace_name, button))

	workspace_buttons_hbox.add_child(button)
	workspace_buttons.append(button)


func _on_add_workspace_tab_button_pressed(button: Button) -> void:
	var index: int = workspace_buttons.find(button)
	if index != -1: switch_workspace(index)


func _on_add_workspace_tab_gui_input(event: InputEvent, workspace_name: String, button: Button) -> void:
	if event is not InputEventMouseButton: return

	var input_event: InputEventMouseButton = event
	if input_event.pressed and input_event.button_index == MOUSE_BUTTON_RIGHT:
		_show_workspace_context_menu(workspace_name, button)


func _on_workspace_added(workspace_name: String) -> void:
	_add_workspace_tab(workspace_name)
	switch_workspace(workspace_buttons.size() - 1)


func _show_workspace_context_menu(workspace_name: String, button: Button) -> void:
	var popup: PopupMenu = PopupManager.create_menu()
	var index: int = workspace_buttons.find(button)
	popup.add_item(tr("Move Left"), 0)
	popup.add_item(tr("Move Right"), 1)
	popup.add_item(tr("Delete"), 2)
	if index == 0:
		popup.set_item_disabled(0, true)
	if index == workspace_buttons.size() - 1:
		popup.set_item_disabled(1, true)
	if workspace_buttons.size() <= 1:
		popup.set_item_disabled(2, true)

	popup.id_pressed.connect(func(id: int) -> void:
			if id == 0: _move_workspace(workspace_name, -1)
			elif id == 1: _move_workspace(workspace_name, 1)
			elif id == 2: _delete_workspace_prompt(workspace_name))
	PopupManager.show_menu(popup)


func _move_workspace(workspace_name: String, direction: int) -> void:
	var current_index: int = -1
	for i: int in workspace_buttons.size():
		if workspace_buttons[i].text == workspace_name:
			current_index = i
			break
	if current_index == -1: return

	var target_idx: int = current_index + direction
	if target_idx < 0 or target_idx >= workspace_buttons.size(): return

	var name_a: String = WorkspaceManager.available_workspaces[current_index]
	var name_b: String = WorkspaceManager.available_workspaces[target_idx]
	WorkspaceManager.available_workspaces[current_index] = name_b
	WorkspaceManager.available_workspaces[target_idx] = name_a

	var button_a: Button = workspace_buttons[current_index]
	var button_b: Button = workspace_buttons[target_idx]
	workspace_buttons[current_index] = button_b
	workspace_buttons[target_idx] = button_a

	workspace_buttons_hbox.move_child(button_a, target_idx)

	var tab_a: Node = workspaces.get_child(current_index)
	workspaces.move_child(tab_a, target_idx)

	if button_a.button_pressed:
		switch_workspace(target_idx)
	elif button_b.button_pressed:
		switch_workspace(current_index)


func _delete_workspace_prompt(workspace_name: String) -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.DELETE_WORKSPACE)
	popup.call("set_data", workspace_name)
	(popup.get("confirmed") as Signal).connect(_delete_workspace.bind(workspace_name), CONNECT_ONE_SHOT)


func _delete_workspace(workspace_name: String) -> void:
	var current_index: int = -1
	for i: int in workspace_buttons.size():
		if workspace_buttons[i].text == workspace_name:
			current_index = i
			break
	if current_index == -1:
		return

	var file_name: String = workspace_name.to_lower().replace(" ", "_") + ".tres"
	var path: String = WorkspaceManager.get_workspaces_dir().path_join(file_name)
	if FileAccess.file_exists(path):
		var err: Error = DirAccess.remove_absolute(path)
		if err != OK:
			_error("Failed to delete workspace file at '%s'!" % path)

	var button_to_delete: Button = workspace_buttons[current_index]
	if button_to_delete.button_pressed:
		var target_idx: int = 0
		if current_index == 0:
			target_idx = 1
		switch_workspace(target_idx)

	WorkspaceManager.available_workspaces.erase(workspace_name)

	var tab: Node = workspaces.get_child(current_index)
	workspaces.remove_child(tab)
	tab.queue_free()
	workspace_buttons_hbox.remove_child(button_to_delete)
	button_to_delete.queue_free()
	workspace_buttons.remove_at(current_index)


func switch_workspace(index: int) -> void:
	if RenderManager.encoder == null or !RenderManager.encoder.is_open():
		if index >= 0 and index < workspace_buttons.size():
			workspaces.current_tab = index
			workspace_buttons[index].button_pressed = true
			WorkspaceManager.workspace_root = workspaces.get_child(index)
			WorkspaceManager.load_workspace(workspace_buttons[index].text)


func switch_workspace_quick() -> void:
	if RenderManager.encoder == null or !RenderManager.encoder.is_open():
		var next_index: int = 0
		for i: int in workspace_buttons.size():
			if workspace_buttons[i].button_pressed:
				next_index = (i + 1) % workspace_buttons.size()
				break
		switch_workspace(next_index)


func _open_media_path(path: String) -> void:
	var request: RequestProjectNew = RequestProjectNew.new()
	request.resolution = Settings.get_quick_create_horizontal_res()
	request.framerate = Settings.get_quick_create_horizontal_fps()

	var extension: String = path.get_extension().to_lower()
	if extension in ProjectSettings.get_setting("extensions/video"):
		var temp_video: Video = Video.new()
		if temp_video.open(path) == OK:
			var resolution: Vector2i = temp_video.get_resolution()
			if resolution.x > 0 and resolution.y > 0:
				request.resolution = resolution
			var fps: float = temp_video.get_framerate()
			if fps > 0:
				request.framerate = fps
			temp_video.close()
	elif extension in ProjectSettings.get_setting("extensions/image"):
		var image: Image = Image.load_from_file(path)
		if image and not image.is_empty():
			request.resolution = image.get_size()
	# For audio we use the standard project resolution.

	Project.new_project(request)
	FileLogic.add([path])
	for file: FileData in FileLogic.files.values():
		# NOTE: We might have a functionality in the future to have default
		# files for every new project. Not scope creep :p
		if file.path == path:
			var clip_request: RequestClipAdd = RequestClipAdd.new()
			clip_request.file = file
			clip_request.track = 0
			clip_request.frame = 0
			clip_request.type = file.type
			ClipLogic.add([clip_request])
			break


func register_windows_file_icons() -> void:
	if OS.has_feature("editor"):
		return

	# Some notes for Window devs: I have no idea if this works, what I want it
	# to do is add the GoZen icon as the icon for *.gozen files.
	var exe_path: String = OS.get_executable_path().replace("/", "\\")
	OS.execute("reg", ["add", "HKCU\\Software\\Classes\\.gozen", "/ve", "/d", "GoZen.Project", "/f"])
	OS.execute("reg", ["add", "HKCU\\Software\\Classes\\GoZen.Project", "/ve", "/d", "GoZen Project", "/f"])
	OS.execute("reg", ["add", "HKCU\\Software\\Classes\\GoZen.Project\\DefaultIcon", "/ve", "/d", "\"%s\",0" % exe_path, "/f"])
	OS.execute("reg", ["add", "HKCU\\Software\\Classes\\GoZen.Project\\shell\\open\\command", "/ve", "/d", "\"%s\" \"%%1\"" % exe_path, "/f"])


func register_linux_file_icons() -> void:
	var home_path: String = OS.get_environment("HOME")
	if home_path.is_empty():
		return

	var svg_folder: String = home_path.path_join(".local/share/icons/hicolor/scalable/mimetypes")
	var xml_folder: String = home_path.path_join(".local/share/mime/packages")

	var svg_file: String = svg_folder.path_join("application-x-gozen.svg")
	var xml_file: String = xml_folder.path_join("application-x-gozen.xml")
	if FileAccess.file_exists(svg_file) and FileAccess.file_exists(xml_file):
		return

	DirAccess.make_dir_recursive_absolute(svg_folder)
	DirAccess.make_dir_recursive_absolute(xml_folder)

	var file: FileAccess = FileAccess.open("res://gozen.svg", FileAccess.READ)
	var svg_data: String = file.get_as_text()
	var xml_data: String = """<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<mime-info xmlns=\"http://www.freedesktop.org/standards/shared-mime-info\">
	<mime-type type=\"application/x-gozen\">
		<comment>GoZen Project</comment>
		<glob pattern=\"*.gozen\"/>
	</mime-type>
</mime-info>"""

	file = FileAccess.open(svg_file, FileAccess.WRITE)
	file.store_string(svg_data)
	file.close()
	file = FileAccess.open(xml_file, FileAccess.WRITE)
	file.store_string(xml_data)
	file.close()
	OS.execute("update-mime-database", [home_path.path_join(".local/share/mime")])


#--- Print logic ---

func _info(title: String, ...args: Array) -> void: print_rich(Format.DEBUG % [title, " ".join(args)])
func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
