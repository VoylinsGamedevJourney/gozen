class_name SettingsPanel
extends Control


enum Mode { EDITOR_SETTINGS, PROJECT_SETTINGS }
enum ExtraAction { EXPORT_SETTINGS, IMPORT_SETTINGS, RESET_SETTINGS }


@export var side_bar_vbox: VBoxContainer
@export var search_line_edit: LineEdit
@export var settings_vbox: VBoxContainer
@export var extra_button: Button
@export var close_button: Button


var sections: Dictionary[String, GridContainer] = {}
var module_sections: Array[String] = []
var side_bar_button_group: ButtonGroup = ButtonGroup.new()

var listening_active: bool = false
var listening_action: String = ""
var listening_index: int = -1
var listening_button: Button = null

var _editor_settings: bool = false
var _active_dialog: Window = null

var _section_creators: Dictionary[String, Callable] = {}
var _sections: Dictionary[String, bool] = {}
var _refresh_icon: Texture2D = load(Library.ICON_REFRESH) as Texture2D



func _ready() -> void:
	Settings.on_localization_updated.connect(_rebuild_ui)


func _input(event: InputEvent) -> void:
	if _active_dialog:
		return

	if listening_active and listening_button:
		get_viewport().set_input_as_handled()
		if event.is_action_pressed("ui_cancel"):
			_stop_listening()
			return

		if event is InputEventKey and event.is_pressed():
			var key_event: InputEventKey = event
			if key_event.keycode in [KEY_CTRL, KEY_SHIFT, KEY_ALT, KEY_META]:
				return
			elif key_event.physical_keycode in [KEY_CTRL, KEY_SHIFT, KEY_ALT, KEY_META]:
				return

			Settings.set_shortcut_event_at_index(listening_action, listening_index, event)
			listening_button.text = Utils.get_event_text(event)
			_stop_listening()
		elif event is InputEventMouseButton and event.is_pressed():
			var mouse_event: InputEventMouseButton = event as InputEventMouseButton
			if mouse_event.button_index == MOUSE_BUTTON_LEFT:
				_stop_listening()
				return
			Settings.set_shortcut_event_at_index(listening_action, listening_index, event)
			listening_button.text = Utils.get_event_text(event)
			_stop_listening()
	elif event.is_action_pressed("ui_cancel"):
		_on_close_button_pressed()


func _gui_input(event: InputEvent) -> void:
	if not _active_dialog and event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_close_button_pressed()


func _rebuild_ui() -> void:
	_stop_listening()

	var active_section_name: String = ""
	for child: Node in side_bar_vbox.get_children():
		if child is Button and (child as Button).button_pressed:
			active_section_name = child.get_meta("section_name", "")
			break

	for child: Node in side_bar_vbox.get_children():
		side_bar_vbox.remove_child(child)
		child.queue_free()
	for child: Node in settings_vbox.get_children():
		settings_vbox.remove_child(child)
		child.queue_free()

	sections.clear()
	module_sections.clear()
	_section_creators.clear()
	_sections.clear()
	side_bar_button_group = ButtonGroup.new()
	search_line_edit.placeholder_text = tr("Search settings ...")
	close_button.text = tr("Close settings")

	set_mode(Mode.EDITOR_SETTINGS if _editor_settings else Mode.PROJECT_SETTINGS)
	if sections.has(active_section_name):
		open_section(active_section_name)
	elif not sections.is_empty():
		open_section(sections.keys()[0] as String)


func _on_close_button_pressed() -> void:
	_stop_listening()
	Settings.save()
	PopupManager.close(PopupManager.EDITOR_SETTINGS)
	PopupManager.close(PopupManager.PROJECT_SETTINGS)


func set_mode(mode: Mode) -> void:
	var menu_options: Dictionary = {}
	if mode == Mode.EDITOR_SETTINGS:
		menu_options = get_settings_menu_options()
		_editor_settings = true
	elif mode == Mode.PROJECT_SETTINGS:
		menu_options = get_project_settings_menu_options()
		_editor_settings = false
	extra_button.visible = _editor_settings

	if _editor_settings:
		_add_side_bar_header(tr("Editor"))
	else:
		_add_side_bar_header(tr("Project settings"))

	var shortcuts_section_name: String = tr("Shortcuts")
	for section_name: String in menu_options:
		if section_name == "core_modules_header":
			_add_side_bar_header(tr("Core modules"))
			continue
		elif section_name == "user_modules_header":
			_add_side_bar_header(tr("User modules"))
			continue

		_create_section(section_name, section_name == shortcuts_section_name)
		_section_creators[section_name] = menu_options[section_name] as Callable
	if not sections.is_empty():
		_check_if_build(sections.keys()[0] as String)


func _check_if_build(section_name: String) -> void:
	if _sections.get(section_name, false) or not sections.has(section_name) or not _section_creators.has(section_name):
		return

	var create_callable: Callable = _section_creators[section_name]
	var section_grid: GridContainer = sections[section_name]
	var section_nodes: Array = create_callable.call() as Array
	_sections[section_name] = true
	for node: Variant in section_nodes:
		if node is Node and not (node as Node).get_parent():
			section_grid.add_child(node as Node)


func open_section(section_name: String) -> void:
	var target_section_name: String = section_name
	if not sections.has(target_section_name) and sections.has(tr(section_name)):
		target_section_name = tr(section_name)

	if sections.has(target_section_name):
		for child: Node in side_bar_vbox.get_children():
			if child is Button and str(child.get_meta("section_name", "")) == target_section_name:
				var section_button: Button = child as Button
				section_button.button_pressed = true
				var side_bar_scroll: ScrollContainer = side_bar_vbox.get_parent() as ScrollContainer
				if side_bar_scroll:
					side_bar_scroll.ensure_control_visible.call_deferred(section_button)
				break
		_show_section(target_section_name)


func _show_section(section_name: String) -> void:
	_check_if_build(section_name)
	for section: String in sections.keys():
		sections[section].visible = section == section_name
	_on_search_line_edit_text_changed(search_line_edit.text)


func _add_side_bar_option(section_name: String) -> void:
	var button: Button = Button.new()
	button.text = section_name
	button.set_meta("section_name", section_name)
	button.toggle_mode = true
	button.button_group = side_bar_button_group
	button.theme_type_variation = "side_bar_button"

	var has_pressed: bool = false
	for child: Control in side_bar_vbox.get_children():
		if child is Button and (child as Button).button_pressed:
			has_pressed = true
			break
	button.button_pressed = not has_pressed

	button.pressed.connect(_show_section.bind(section_name))
	side_bar_vbox.add_child(button)


func _add_side_bar_header(title: String) -> void:
	if side_bar_vbox.get_child_count() > 0:
		var spacer: Control = Control.new()
		spacer.custom_minimum_size.y = 7
		side_bar_vbox.add_child(spacer)

	var label: Label = Label.new()
	label.text = title
	label.theme_type_variation = "title_label"
	side_bar_vbox.add_child(label)
	side_bar_vbox.add_child(HSeparator.new())


func _create_section(section_name: String, is_shortcuts: bool = false) -> GridContainer:
	var grid: GridContainer = GridContainer.new()
	grid.columns = 1 if is_shortcuts else 2
	grid.set_anchors_preset(PRESET_FULL_RECT)
	grid.visible = settings_vbox.get_child_count() == 0

	settings_vbox.add_child(grid)
	sections[section_name] = grid
	_add_side_bar_option(section_name)
	return grid


func get_settings_menu_options() -> Dictionary: ## { String: Callable }
	var default_settings: SettingsData = SettingsData.new()
	var section_creators: Dictionary = {
			tr("Appearance"): _build_appearance_options.bind(default_settings),
			tr("Defaults"): _build_defaults_options.bind(default_settings),
			tr("Performance"): _build_performance_options.bind(default_settings),
			tr("Markers"): _build_marker_options,
			tr("Extras"): _build_extras_options.bind(default_settings),
			tr("Shortcuts"): _create_shortcut_nodes,
			tr("Cache"): _build_cache_options}
	var has_core_modules: bool = false
	var has_user_modules: bool = false
	var core_module_builders: Dictionary = {}
	var user_module_builders: Dictionary = {}
	for module: GoZenModule in ModuleManager.loaded_gozen_modules:
		if module.settings.is_empty():
			continue

		var folder_name: String = module.resource_path.get_base_dir().get_file()
		var is_user_module: bool = false
		for filename: String in ModuleManager.loaded_modules.keys():
			var base_filename: String = filename.get_basename()
			if folder_name == base_filename or module.name.to_lower().replace(" ", "_") == base_filename:
				is_user_module = true
				break

		var section_name: String = module.name if module.name != "" else folder_name
		if not is_user_module:
			if section_name.begins_with("Core "):
				section_name = section_name.trim_prefix("Core ")
			elif section_name.ends_with(" Core"):
				section_name = section_name.trim_suffix(" Core")
			else:
				section_name = section_name.replace("Core", "").strip_edges()

		var translated_section_name: String = tr(section_name)
		var section_creator: Callable = _build_module_section_options.bind(module, folder_name, translated_section_name)
		if is_user_module:
			user_module_builders[translated_section_name] = section_creator
			has_user_modules = true
		else:
			core_module_builders[translated_section_name] = section_creator
			has_core_modules = true
		module_sections.append(translated_section_name)
	if has_core_modules:
		section_creators["core_modules_header"] = Callable()
		for mod_name: String in core_module_builders:
			section_creators[mod_name] = core_module_builders[mod_name]

	if has_user_modules:
		section_creators["user_modules_header"] = Callable()
		for mod_name: String in user_module_builders:
			section_creators[mod_name] = user_module_builders[mod_name]
	return section_creators


func get_project_settings_menu_options() -> Dictionary: ## { String: Callable }
	return {
			tr("Video"): _build_project_video_options,
			tr("Appearance"): _build_project_appearance_options}


func _build_appearance_options(default_settings: SettingsData) -> Array:
	var languages: Dictionary = Settings.get_languages()
	var language_values: Array = languages.values()
	var waveform_styles: Dictionary[String, SettingsData.AudioWaveformStyle] = Settings.get_audio_waveform_styles()
	var waveform_style_values: Array = waveform_styles.values()
	var panel_tabs_positions: Dictionary[String, int] = Settings.get_panel_tabs_positions()
	var panel_tabs_position_values: Array = panel_tabs_positions.values()
	var appearance_options: Array = [
			create_header(tr("Display")), Control.new(),
			create_label(tr("Language")),
			create_option_button(
					languages,
					language_values.find(Settings.get_language()),
					language_values.find("en"),
					Settings.set_language,
					TYPE_STRING),
			create_label(tr("Display scale")),
			create_spinbox(
					Settings.get_display_scale_int(),
					100,
					50, 300, 5, false, false,
					Settings.set_display_scale_int,
					"%")]

	if not OS.has_feature("lite"):
		var themes: Dictionary[String, String] = Settings.get_themes()
		var theme_values: Array = themes.values()
		appearance_options.append_array([
				create_label(tr("Editor theme")),
				create_option_button(
						themes,
						theme_values.find(Settings.get_custom_theme_path()),
						theme_values.find(Library.THEME_DEFAULT),
						Settings.set_theme_path,
						TYPE_STRING)])

	appearance_options.append_array([
			create_label(tr("Show menu bar")),
			create_check_button(
					Settings.get_show_menu_bar(),
					default_settings.show_menu_bar,
					Settings.set_show_menu_bar),
			create_label(tr("Show safe areas on startup")),
			create_check_button(
					Settings.get_show_safe_areas_on_startup(),
					default_settings.show_safe_areas_on_startup,
					Settings.set_show_safe_areas_on_startup),
			create_header(tr("Audio waveforms")), Control.new(),
			create_label(tr("Waveform style")),
			create_option_button(
					waveform_styles,
					waveform_style_values.find(Settings.get_audio_waveform_style()),
					waveform_style_values.find(default_settings.audio_waveform_style),
					Settings.set_audio_waveform_style,
					TYPE_INT),
			create_label(tr("Waveform amplifier")),
			create_spinbox(
					Settings.get_audio_waveform_amp(),
					default_settings.audio_waveform_amp,
					0.5, 6, 0.5, false, false,
					Settings.set_audio_waveform_amp,
					"",
					tr("Sometimes the waveforms aren't very clear due to audio levels being too low, with this setting you can adjust their intensity")),
			create_header(tr("Dialogs")), Control.new(),
			create_label(tr("Panel tabs position")),
			create_option_button(
					panel_tabs_positions,
					panel_tabs_position_values.find(Settings.get_panel_tabs_position()),
					panel_tabs_position_values.find(default_settings.panel_tabs_position),
					Settings.set_panel_tabs_position,
					TYPE_INT)])
	return appearance_options


func _build_defaults_options(default_settings: SettingsData) -> Array:
	var defaults_options: Array = [
			create_header(tr("Paths")), Control.new(),
			create_label(tr("Default project path")),
			create_line_edit(
					Settings.get_default_project_path(),
					default_settings.default_project_path,
					Settings.set_default_project_path,
					tr("The default directory where new projects are created.")),
			create_header(tr("Default durations")), Control.new(),
			create_label(tr("Default image duration")),
			create_spinbox(
					Settings.get_image_duration(),
					default_settings.image_duration,
					1, 100, 1, false, true,
					Settings.set_image_duration,
					"",
					tr("Duration in frames per second.")),
			create_label(tr("Default color duration")),
			create_spinbox(
					Settings.get_color_duration(),
					default_settings.color_duration,
					1, 100, 1, false, true,
					Settings.set_color_duration,
					"",
					tr("Duration in frames per second.")),
			create_label(tr("Default text duration")),
			create_spinbox(
					Settings.get_text_duration(),
					default_settings.text_duration,
					1, 100, 1, false, true,
					Settings.set_text_duration,
					"",
					tr("Duration in frames per second.")),
			create_label(tr("Project resolution")),
			create_resolution_hbox(
					Settings.get_default_resolution,
					default_settings.default_resolution,
					Settings.set_default_resolution),
			create_label(tr("Project frame-rate")),
			create_spinbox(
					Settings.get_default_framerate(),
					default_settings.default_framerate,
					1, 100, 1, false, true,
					Settings.set_default_framerate),
			create_header(tr("Quick create project options")), Control.new(),
			create_label(tr("Horizontal resolution")),
			create_resolution_hbox(
					Settings.get_quick_create_horizontal_res,
					default_settings.quick_create_horizontal_res,
					Settings.set_quick_create_horizontal_res),
			create_label(tr("Horizontal framerate")),
			create_spinbox(
					Settings.get_quick_create_horizontal_fps(),
					default_settings.quick_create_horizontal_fps,
					1, 1000, 1, false, true,
					Settings.set_quick_create_horizontal_fps),
			create_label(tr("Vertical resolution")),
			create_resolution_hbox(
					Settings.get_quick_create_vertical_res,
					default_settings.quick_create_vertical_res,
					Settings.set_quick_create_vertical_res),
			create_label(tr("Vertical framerate")),
			create_spinbox(
					Settings.get_quick_create_vertical_fps(),
					default_settings.quick_create_vertical_fps,
					1, 1000, 1, false, true,
					Settings.set_quick_create_vertical_fps),
			create_header(tr("Keyframes")), Control.new(),
			create_label(tr("Default keyframe type")),
			create_option_button(
					{"Linear": 0, "Smooth": 1},
					Settings.get_default_keyframe_type(),
					default_settings.default_keyframe_type,
					Settings.set_default_keyframe_type,
					TYPE_INT)]
	if not OS.has_feature("lite"):
		defaults_options.append_array([
				create_label(tr("Enable advanced keyframes by default")),
				create_check_button(
						Settings.get_default_advanced_keyframing(),
						default_settings.default_advanced_keyframing,
						Settings.set_default_advanced_keyframing,
						tr("Use the curve keyframe editor by default for newly added clips and effects."))])
	return defaults_options


func _build_performance_options(default_settings: SettingsData) -> Array:
	var performance_options: Array = [
		create_header(tr("Video Decoding")), Control.new(),
		create_label(tr("Smart Seek Threshold")),
		create_spinbox(
				Settings.get_video_smart_seek_threshold(),
				default_settings.video_smart_seek_threshold,
				4, 500, 1, false, true,
				Settings.set_video_smart_seek_threshold,
				tr("frames"),
				tr("Defines how many frames the decoder will sequentially read ahead instead of performing a full seek operation. Higher values prevent lag during short jumps but use more CPU.")),
		create_label(tr("Video Cache Size")),
		create_spinbox(
				Settings.get_video_cache_size(),
				default_settings.video_cache_size,
				4, 1000, 1, false, true,
				Settings.set_video_cache_size,
				tr("frames"),
				tr("The maximum number of decoded frames to keep in RAM. Higher values enable smoother backward seeking and scrubbing but increase memory usage.")),
		create_label(tr("Fast Scrubbing")),
		create_check_button(
				Settings.get_fast_scrubbing(),
				default_settings.fast_scrubbing,
				Settings.set_fast_scrubbing,
				tr("Show nearest keyframe previews while dragging the playhead, then refine to the exact frame when pausing or releasing. Disable for exact frames while dragging."))]

	if not OS.has_feature("lite"):
		performance_options.append_array([
				create_label(tr("Decoder Threads")),
				create_spinbox(
						Settings.get_video_decoder_threads(),
						default_settings.video_decoder_threads,
						0, OS.get_processor_count() - 1, 1, false, true,
						Settings.set_video_decoder_threads,
						"",
						tr("Number of threads to use for video decoding. 0 means automatic, putting this too high makes memory usage too high which can cause your system to crash.")),
				create_label(tr("Use proxies")),
				create_check_button(
					Settings.get_use_proxies(),
					default_settings.use_proxies,
					Settings.set_use_proxies),
				create_label(tr("Automatically generate proxies")),
				create_check_button(
					Settings.get_auto_generate_proxies(),
					default_settings.auto_generate_proxies,
					Settings.set_auto_generate_proxies,
					tr("Automatically generate proxy files for all video's when they are loaded.")),
				create_label(tr("Proxies save path")),
				create_line_edit(
					Settings.get_proxies_path(),
					default_settings.proxies_path,
					Settings.set_proxies_path,
					tr("Changing this setting should be done with a path which points to an already existing folder. All previously made proxy clips will need to be generated again and deleted manually from the previous folder."))])
	return performance_options


func _build_marker_options() -> Array:
	var marker_nodes: Array = []
	var marker_texts: PackedStringArray = [
		tr("Marker one"), tr("Marker two"), tr("Marker three"), tr("Marker four"), tr("Marker five")]
	marker_nodes.append(create_header(tr("Markers")))
	marker_nodes.append(Control.new())
	for i: int in marker_texts.size():
		marker_nodes.append(create_label(marker_texts[i]))
		marker_nodes.append(create_marker_setting(i))
	return marker_nodes


func _build_extras_options(default_settings: SettingsData) -> Array:
	var extras_options: Array = [
			create_header(tr("Extras")), Control.new(),
			create_label(tr("Auto save")),
			create_check_button(
					Settings.get_auto_save(),
					default_settings.auto_save,
					Settings.set_auto_save)]

	if not OS.has_feature("lite"):
		extras_options.append_array([
			create_label(tr("Auto update modules")),
			create_check_button(
					Settings.get_auto_update_modules(),
					default_settings.auto_update_modules,
					Settings.set_auto_update_modules,
					tr("Automatically check for updates to installed modules when refocusing the editor.")),
		])
	return extras_options


func _build_cache_options() -> Array:
	return [
			create_header(tr("Cache Management")), Control.new(),
			create_label(tr("Waveforms")),
			create_cache_clear_row(AudioHandler.wave_folder, _clear_waveforms),
			create_label(tr("File thumbnails")),
			create_cache_clear_row(Thumbnailer.folder_files, _clear_file_thumbnails),
			create_label(tr("Project thumbnails")),
			create_cache_clear_row(Thumbnailer.folder_projects, _clear_project_thumbnails),
			create_label(tr("Proxies")),
			create_cache_clear_row(Settings.get_proxies_path(), _clear_proxies)]


func _build_module_section_options(module: GoZenModule, folder_name: String, translated_display_name: String) -> Array:
	var current_module_nodes: Array = []
	current_module_nodes.append(create_header(translated_display_name))
	current_module_nodes.append(Control.new()) # Spacer.
	for setting: GoZenModuleSetting in module.settings:
		current_module_nodes.append(create_label(tr(setting.name)))

		var description: String = tr(setting.description) if not setting.description.is_empty() else ""
		var current_value: Variant = Settings.get_module_setting(folder_name, setting.id, setting.default_value)
		var set_func: Callable = func(val: Variant, m_folder: String, s_id: String) -> void:
				Settings.set_module_setting(m_folder, s_id, val)
		set_func = set_func.bind(folder_name, setting.id)

		var control_node: Control
		if not setting.options.is_empty():
			var values: Array = setting.options.values()
			var current_idx: int = values.find(current_value)
			var default_idx: int = values.find(setting.default_value)
			if current_idx == -1:
				current_idx = 0
			if default_idx == -1:
				default_idx = 0
			control_node = create_option_button(
					setting.options, current_idx, default_idx, set_func,
					typeof(setting.default_value), description)
		else:
			var type: int = typeof(setting.default_value)
			if type == TYPE_BOOL:
				control_node = create_check_button(
						current_value as bool,
						setting.default_value as bool,
						set_func,
						description)
			elif type == TYPE_INT:
				control_node = create_spinbox(
						current_value as int, setting.default_value as int,
						setting.min_value, setting.max_value, setting.step,
						setting.allow_lesser, setting.allow_greater, set_func,
						"", description)
			elif type == TYPE_FLOAT:
				control_node = create_spinbox(
						current_value as float,
						setting.default_value as float,
						setting.min_value, setting.max_value, setting.step,
						setting.allow_lesser, setting.allow_greater, set_func,
						"", description)
			elif type == TYPE_COLOR:
				control_node = create_color_picker(
						current_value as Color,
						setting.default_value as Color,
						set_func, description)
			elif type == TYPE_STRING:
				control_node = create_line_edit(
						current_value as String, setting.default_value as String,
						set_func, description)
			else:
				control_node = Control.new() # Fallback.
		current_module_nodes.append(control_node)
	return current_module_nodes


func _build_project_video_options() -> Array:
	return [
			create_header(tr("Video settings")), Control.new(),
			create_label(tr("Project resolution")),
			create_resolution_hbox(
					Project.get_resolution,
					Settings.get_default_resolution(),
					Project.set_resolution),
			create_label(tr("Project frame-rate")),
			create_spinbox(
					Project.data.framerate,
					Settings.get_default_framerate(),
					1, 1000, 1, false, true,
					Project.set_framerate,
					"",
					tr("Project framerate (fps)."))]


func _build_project_appearance_options() -> Array:
	return [
			create_header(tr("Appearance")), Control.new(),
			create_label(tr("Background color")),
			create_color_picker(
					Project.data.background_color,
					Color.BLACK,
					Project.set_background_color,
					tr("The background color when no clips are displayed."))]


#--- Elements ---

func create_header(title: String) -> Control:
	var header: Label = Label.new()
	header.text = title
	header.theme_type_variation = "title_label"
	header.custom_minimum_size.y = 30
	header.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return header


func create_label(title: String) -> Label:
	var label: Label = Label.new()
	label.text = title
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return label


func wrap_with_reset_button(control: Control, current_value: Variant, reset_value: Variant) -> HBoxContainer:
	var hbox: HBoxContainer = HBoxContainer.new()
	var reset_button: TextureButton = TextureButton.new()
	reset_button.name = "ResetButton"
	reset_button.texture_normal = _refresh_icon
	reset_button.tooltip_text = tr("Reset to default")
	reset_button.ignore_texture_size = true
	reset_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	reset_button.custom_minimum_size = Vector2(14, 14)
	reset_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	reset_button.visible = not _is_same_value(current_value, reset_value)

	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_child(reset_button)
	hbox.add_child(control)
	return hbox


func create_option_button(options: Dictionary, current_value: int, reset_value: int, callable: Callable, type: Variant.Type, tooltip: String = "") -> Control:
	var option_button: OptionButton = OptionButton.new()
	var i: int = 0
	for option: String in options:
		if option == "":
			option_button.add_separator()
		else:
			option_button.add_item(tr(option))
			option_button.set_item_metadata(i, options[option])
		i += 1
	option_button.selected = current_value
	option_button.tooltip_text = tooltip
	option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	option_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var hbox: HBoxContainer = wrap_with_reset_button(option_button, current_value, reset_value)
	var reset_btn: TextureButton = hbox.get_node("ResetButton")
	var update_value: Callable = (func(id: int) -> void:
			reset_btn.visible = not _is_same_value(id, reset_value)
			_option_button_item_selected(id, option_button, callable, type))

	option_button.item_selected.connect(update_value)
	reset_btn.pressed.connect(func() -> void:
			option_button.selected = reset_value
			option_button.item_selected.emit(reset_value))
	return hbox


func _option_button_item_selected(id: int, option_button: OptionButton, callable: Callable, type: Variant.Type) -> void:
	if type == TYPE_INT:
		callable.call(option_button.get_item_metadata(id) as int)
	elif type == TYPE_FLOAT:
		callable.call(option_button.get_item_metadata(id) as float)
	elif type == TYPE_STRING:
		callable.call(option_button.get_item_metadata(id) as String)
	elif type == TYPE_BOOL:
		callable.call(option_button.get_item_metadata(id) as bool)
	else:
		callable.call(option_button.get_item_metadata(id))


func create_line_edit(current_value: String, reset_value: String, callable: Callable, tooltip: String = "") -> Control:
	var line_edit: LineEdit = LineEdit.new()
	line_edit.text = current_value
	line_edit.tooltip_text = tooltip
	line_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line_edit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var hbox: HBoxContainer = wrap_with_reset_button(line_edit, current_value, reset_value)
	var reset_btn: TextureButton = hbox.get_node("ResetButton")
	var update_value:Callable = (func(value: String) -> void:
			reset_btn.visible = not _is_same_value(value, reset_value)
			callable.call(value))
	line_edit.text_submitted.connect(update_value)
	line_edit.focus_exited.connect(func() -> void: update_value.call(line_edit.text))
	reset_btn.pressed.connect(func() -> void:
			line_edit.text = reset_value
			update_value.call(reset_value))
	return hbox


func create_check_button(current_value: bool, reset_value: bool, callable: Callable, tooltip: String = "") -> Control:
	var check_button: CheckButton = CheckButton.new()
	check_button.flat = true
	check_button.button_pressed = current_value
	check_button.tooltip_text = tooltip
	check_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	check_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var hbox: HBoxContainer = wrap_with_reset_button(check_button, current_value, reset_value)
	var reset_btn: TextureButton = hbox.get_node("ResetButton")
	var update_value: Callable = (func(value: bool) -> void:
			reset_btn.visible = not _is_same_value(value, reset_value)
			callable.call(value))
	check_button.toggled.connect(update_value)
	reset_btn.pressed.connect(func() -> void:
			if check_button.button_pressed != reset_value:
				check_button.button_pressed = reset_value
			else:
				update_value.call(reset_value))
	hbox.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	return hbox


func create_spinbox(current_value: float, reset_value: float, min_value: float, max_value: float, step: float, allow_lesser: bool, allow_greater: bool, callable: Callable, suffix: String = "", tooltip: String = "") -> Control:
	var spinbox: SpinBox = SpinBox.new()
	spinbox.allow_greater = allow_greater
	spinbox.allow_lesser = allow_lesser
	spinbox.min_value = min_value
	spinbox.max_value = max_value
	spinbox.step = step
	spinbox.suffix = suffix

	# Value needs to go last else it may cause problems if the value
	# wasn't within the boundaries of min/max.
	spinbox.value = current_value
	spinbox.tooltip_text = tooltip
	spinbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spinbox.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var hbox: HBoxContainer = wrap_with_reset_button(spinbox, current_value, reset_value)
	var reset_btn: TextureButton = hbox.get_node("ResetButton")
	var update_value: Callable = (func(value: float) -> void:
			reset_btn.visible = not _is_same_value(value, reset_value)
			callable.call(value))

	spinbox.value_changed.connect(update_value)
	reset_btn.pressed.connect(func() -> void:
			if not _is_same_value(spinbox.value, reset_value):
				spinbox.value = reset_value
			else:
				update_value.call(reset_value))
	return hbox


func create_color_picker(current_value: Color, reset_value: Color, callable: Callable, tooltip: String = "") -> Control:
	var color_picker: ColorPickerButton = ColorPickerButton.new()
	color_picker.color = current_value
	color_picker.tooltip_text = tooltip
	color_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	color_picker.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var hbox: HBoxContainer = wrap_with_reset_button(color_picker, current_value, reset_value)
	var reset_btn: TextureButton = hbox.get_node("ResetButton")
	var update_value: Callable = (func(value: Color) -> void:
			reset_btn.visible = not _is_same_value(value, reset_value)
			callable.call(value))

	color_picker.color_changed.connect(update_value)
	reset_btn.pressed.connect(func() -> void:
			if not _is_same_value(color_picker.color, reset_value):
				color_picker.color = reset_value
				color_picker.color_changed.emit(reset_value)
			else:
				update_value.call(reset_value))
	return hbox


func _is_same_value(value_a: Variant, value_b: Variant) -> bool:
	if typeof(value_a) in [TYPE_FLOAT, TYPE_INT] and typeof(value_b) in [TYPE_FLOAT, TYPE_INT]:
		return is_equal_approx(value_a as float, value_b as float)
	elif typeof(value_a) in [TYPE_VECTOR2, TYPE_VECTOR2I] and typeof(value_b) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		return (value_a as Vector2).is_equal_approx(value_b as Vector2)
	elif typeof(value_a) in [TYPE_VECTOR3, TYPE_VECTOR3I] and typeof(value_b) in [TYPE_VECTOR3, TYPE_VECTOR3I]:
		return (value_a as Vector3).is_equal_approx(value_b as Vector3)
	elif value_a is Color and value_b is Color:
		return (value_a as Color).is_equal_approx(value_b as Color)
	return value_a == value_b


func create_resolution_hbox(getter: Callable, default_res: Vector2i, setter: Callable) -> HBoxContainer:
	var resolution_hbox: HBoxContainer = HBoxContainer.new()
	var x_label: Label = Label.new()
	var y_label: Label = Label.new()
	x_label.text = "X:" # NO_TRANSLATE
	y_label.text = "Y:" # NO_TRANSLATE

	var current_res: Vector2i = getter.call()
	resolution_hbox.add_child(x_label)
	resolution_hbox.add_child(create_spinbox(
			current_res.x,
			default_res.x,
			2, 100000, 2, false, true,
			func(val: float) -> void:
				var res: Vector2i = getter.call()
				res.x = int(val)
				setter.call(res)))
	resolution_hbox.add_child(y_label)
	resolution_hbox.add_child(create_spinbox(
			current_res.y,
			default_res.y,
			2, 100000, 2, false, true,
			func(val: float) -> void:
				var res: Vector2i = getter.call()
				res.y = int(val)
				setter.call(res)))
	return resolution_hbox


func create_marker_setting(index: int) -> HBoxContainer:
	var default_settings: SettingsData = SettingsData.new()
	var name_function: Callable = func(text: String) -> void:
			Settings.set_marker_name(index, text)

	# Marker text.
	var line_edit: Control = create_line_edit(
			Settings.get_marker_name(index),
			default_settings.marker_names[index],
			name_function)

	# Marker color.
	var color_picker: Control = create_color_picker(
			Settings.get_marker_color(index),
			default_settings.marker_colors[index],
			Settings.set_marker_color.bind(index))

	var hbox: HBoxContainer = HBoxContainer.new()
	hbox.add_child(line_edit)
	hbox.add_child(color_picker)
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return hbox


func _get_shortcut_groups() -> Array[Dictionary]:
	return [{
			"title": tr("Project & Workspace"),
			"actions": [
				"open_project",
				"save_project",
				"save_project_as",
				"import_files",
				"open_settings",
				"open_project_settings",
				"switch_workspace",
				"open_command_bar",
				"toggle_fullscreen",
				"help"],
		},{
			"title": tr("Playback & Navigation"),
			"actions": [
				"timeline_play_pause",
				"next_frame",
				"prev_frame",
				"go_to_first_frame",
				"go_to_last_frame",
				"speed_up_playback",
				"speed_down_playback",
				"focus_on_playhead"],
		},{
			"title": tr("Timeline & View"),
			"actions": [
				"timeline_mode_select",
				"timeline_mode_split",
				"timeline_zoom_in",
				"timeline_zoom_out",
				"timeline_zoom_full",
				"scroll_left",
				"scroll_right",
				"scroll_up",
				"scroll_down",
				"open_marker_popup",
				"render_region_in",
				"render_region_out"],
		},{
			"title": tr("Clips & Editing"),
			"actions": [
				"split_clips_at_playhead",
				"split_clips_at_mouse",
				"delete_clips",
				"ripple_delete_clips",
				"ripple_delete_clips_all_tracks",
				"duplicate_selected_clips",
				"group_clips",
				"ungroup_clips",
				"trim_to_clip_start",
				"trim_to_clip_end",
				"ripple_trim_to_clip_start",
				"ripple_trim_to_clip_end",
				"slip_clip_left",
				"slip_clip_right",
				"remove_empty_space",
				"remove_empty_space_all_tracks"],
		},{
			"title": tr("Files & Effects"),
			"actions": ["delete_file", "rename_file", "add_effect"],
		},{
			"title": tr("Debug"),
			"actions": ["breakpoint"],
		},
	]


func _create_shortcut_nodes() -> Array:
	var shortcut_nodes: Array = []
	var assigned_actions: Dictionary[String, bool] = {}
	for group_data: Dictionary in _get_shortcut_groups():
		var group_actions: Array[String] = []
		for raw_action: Variant in (group_data["actions"] as Array):
			var action_name: String = str(raw_action)
			if Settings.data.shortcuts.has(action_name) and not assigned_actions.has(action_name):
				assigned_actions[action_name] = true
				group_actions.append(action_name)

		if not group_actions.is_empty():
			shortcut_nodes.append(_create_shortcut_group_container(group_data["title"] as String, group_actions))
	var uncategorized_actions: Array[String] = []
	for action_variant: Variant in Settings.data.shortcuts.keys():
		var action_name: String = str(action_variant)
		if not assigned_actions.has(action_name):
			uncategorized_actions.append(action_name)
	uncategorized_actions.sort()
	if not uncategorized_actions.is_empty():
		shortcut_nodes.append(_create_shortcut_group_container(tr("Other"), uncategorized_actions))
	return shortcut_nodes


func _create_shortcut_group_container(group_title: String, actions: Array[String]) -> FoldableContainer:
	var foldable_container: FoldableContainer = FoldableContainer.new()
	foldable_container.title = group_title
	foldable_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	foldable_container.folded = false

	var margin_container: MarginContainer = MarginContainer.new()
	margin_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var group_grid: GridContainer = GridContainer.new()
	group_grid.columns = 2
	group_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	for action: String in actions:
		group_grid.add_child(create_label(tr(Format.capitalize_first(action))))
		group_grid.add_child(create_shortcut_buttons(action))

	margin_container.add_child(group_grid)
	foldable_container.add_child(margin_container)
	return foldable_container


func create_shortcut_buttons(action: String) -> HBoxContainer:
	var events: Array[InputEvent] = Settings.get_events_for_action(action)
	var hbox: HBoxContainer = HBoxContainer.new()
	hbox.size_flags_horizontal = SIZE_EXPAND_FILL
	for i: int in 2:
		var button: Button = Button.new()
		button.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		button.size_flags_horizontal = SIZE_EXPAND_FILL
		button.custom_minimum_size.y = 26.0
		button.clip_text = true
		button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		button.toggle_mode = true
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.tooltip_text = tr("Left-click to assign shortcut.\nRight-click to clear.\nEsc to cancel the input.")
		button.text = Utils.get_event_text(events[i])
		button.pressed.connect(_on_shortcut_button_pressed.bind(button, action, i))
		button.gui_input.connect(_on_shortcut_button_gui_input.bind(button, action, i))
		hbox.add_child(button)
	return hbox


func create_cache_clear_row(path: String, clear_func: Callable) -> Control:
	var hbox: HBoxContainer = HBoxContainer.new()
	var size_label: Label = Label.new()
	size_label.text = String.humanize_size(_get_directory_size(path))
	size_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var clear_button: Button = Button.new()
	clear_button.text = tr("Clear")
	clear_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	clear_button.pressed.connect(func() -> void:
			clear_func.call()
			size_label.text = String.humanize_size(_get_directory_size(path)))

	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hbox.add_child(size_label)
	hbox.add_child(clear_button)
	return hbox


func _get_directory_size(path: String) -> int:
	var directory_size: int = 0
	if DirAccess.dir_exists_absolute(path):
		var directory: DirAccess = DirAccess.open(path)
		directory.list_dir_begin()
		var file_name: String = directory.get_next()
		while file_name != "":
			if file_name not in [".", ".."]:
				var full_path: String = path.path_join(file_name)
				if directory.current_is_dir():
					directory_size += _get_directory_size(full_path)
				else:
					directory_size += FileAccess.get_size(full_path)
			file_name = directory.get_next()
	return directory_size


func _delete_dir_contents(path: String) -> void:
	if DirAccess.dir_exists_absolute(path):
		var directory: DirAccess = DirAccess.open(path)
		directory.list_dir_begin()
		var file_name: String = directory.get_next()
		while file_name != "":
			if file_name not in [".", ".."]:
				var full_path: String = path.path_join(file_name)
				if directory.current_is_dir():
					_delete_dir_contents(full_path)
					directory.remove(file_name)
				else:
					directory.remove(file_name)
			file_name = directory.get_next()


func _clear_waveforms() -> void:
	_delete_dir_contents(AudioHandler.wave_folder)
	Notifications.info(tr("Waveforms cache cleared."))


func _clear_file_thumbnails() -> void:
	_delete_dir_contents(Thumbnailer.folder_files)
	Thumbnailer.clear_file_thumbs(true)
	Notifications.info(tr("File thumbnails cache cleared."))


func _clear_project_thumbnails() -> void:
	_delete_dir_contents(Thumbnailer.folder_projects)
	Notifications.info(tr("Project thumbnails cache cleared."))


func _clear_proxies() -> void:
	_delete_dir_contents(Settings.get_proxies_path())
	Notifications.info(tr("Proxies cleared."))


func _on_shortcut_button_pressed(button: Button, action: String, index: int) -> void:
	if listening_active and listening_button == button and not button.button_pressed:
		_stop_listening()
		return

	# We should only be able to listen to one button each.
	if listening_active and listening_button != button:
		listening_button.button_pressed = false
		_refresh_shortcut_row(listening_button.get_parent() as HBoxContainer, listening_action)

	listening_active = true
	listening_action = action
	listening_index = index
	listening_button = button
	listening_button.text = tr("Press any key...")


func _on_shortcut_button_gui_input(event: InputEvent, button: Button, action: String, index: int) -> void:
	if not listening_active and event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MOUSE_BUTTON_RIGHT:
			Settings.set_shortcut_event_at_index(action, index, null)
			_refresh_shortcut_row(button.get_parent() as HBoxContainer, action)
			button.accept_event()


func _refresh_shortcut_row(hbox: HBoxContainer, action: String) -> void:
	var events: Array[InputEvent] = Settings.get_events_for_action(action)
	for button_index: int in mini(2, hbox.get_child_count()):
		var shortcut_button: Button = hbox.get_child(button_index) as Button
		shortcut_button.text = Utils.get_event_text(events[button_index])


func _stop_listening() -> void:
	if is_instance_valid(listening_button):
		listening_button.button_pressed = false
		_refresh_shortcut_row(listening_button.get_parent() as HBoxContainer, listening_action)
	listening_active = false
	listening_button = null
	listening_action = ""
	listening_index = -1


func _on_search_line_edit_text_changed(new_text: String) -> void:
	var search: String = new_text.strip_edges().to_lower()
	if not search.is_empty():
		for section_name: String in sections.keys():
			_check_if_build(section_name)

	var active_section: String = ""
	var pressed_button: BaseButton = side_bar_button_group.get_pressed_button()
	if pressed_button and pressed_button.has_meta("section_name"):
		active_section = pressed_button.get_meta("section_name") as String

	for section: String in sections:
		var grid: GridContainer = sections[section]
		var has_match: bool = false
		if grid.columns == 1:
			has_match = _filter_shortcut_groups(grid, search)
		else:
			has_match = _filter_standard_grid(grid, search)

		if search.is_empty():
			grid.visible = section == active_section
		else:
			grid.visible = has_match


func _filter_shortcut_groups(grid: GridContainer, search: String) -> bool:
	var any_match: bool = false
	for child: Node in grid.get_children():
		if not (child is FoldableContainer):
			continue

		var has_visible_item: bool = false
		var foldable_container: FoldableContainer = child as FoldableContainer
		var group_children: Array[Node] = foldable_container.get_child(0).get_child(0).get_children()
		var index: int = 0
		while index < group_children.size():
			var label: Label = group_children[index] as Label
			var shortcut_control: Control = group_children[index + 1] as Control if index + 1 < group_children.size() else null
			var match_found: bool = search.is_empty() or label.text.to_lower().contains(search)
			if not match_found:
				match_found = not search.is_empty() and foldable_container.title.to_lower().contains(search)
			label.visible = match_found
			if shortcut_control:
				shortcut_control.visible = match_found
			if match_found:
				has_visible_item = true
			index += 2

		foldable_container.visible = search.is_empty() or has_visible_item
		if not search.is_empty() and has_visible_item:
			foldable_container.folded = false
		if has_visible_item:
			any_match = true
	return any_match


func _filter_standard_grid(grid: GridContainer, search: String) -> bool:
	var children: Array[Node] = grid.get_children()
	var current_header: Label = null
	var current_header_spacer: Control = null
	var current_header_has_visible: bool = false
	var any_match: bool = false

	var index: int = 0
	while index < children.size():
		var node: Control = children[index] as Control
		if node is Label and node.theme_type_variation == "title_label":
			if current_header:
				var show_previous_header: bool = search.is_empty() or current_header_has_visible
				current_header.visible = show_previous_header
				if current_header_spacer:
					current_header_spacer.visible = show_previous_header
			current_header = node as Label
			current_header_spacer = children[index + 1] as Control if index + 1 < children.size() else null
			current_header_has_visible = false
			index += 2
		elif node is Label:
			var label: Label = node as Label
			var setting_control: Control = children[index + 1] as Control if index + 1 < children.size() else null
			var header_matches: bool = current_header and not search.is_empty() and current_header.text.to_lower().contains(search)
			var match_found: bool = search.is_empty() or header_matches or label.text.to_lower().contains(search)
			label.visible = match_found
			if setting_control:
				setting_control.visible = match_found
			if match_found:
				current_header_has_visible = true
				any_match = true
			index += 2
		else:
			index += 1

	if current_header:
		var show_last_header: bool = search.is_empty() or current_header_has_visible
		current_header.visible = show_last_header
		if current_header_spacer:
			current_header_spacer.visible = show_last_header
	return any_match


#--- Extra button menu ---

func _on_extra_button_pressed() -> void:
	var popup: PopupMenu = PopupManager.create_menu()
	popup.add_icon_item(load(Library.ICON_SAVE) as Texture2D, tr("Export settings ..."), ExtraAction.EXPORT_SETTINGS)
	popup.add_icon_item(load(Library.ICON_OPEN) as Texture2D, tr("Import settings ..."), ExtraAction.IMPORT_SETTINGS)
	popup.add_separator()
	popup.add_icon_item(load(Library.ICON_REFRESH) as Texture2D, tr("Reset all settings"), ExtraAction.RESET_SETTINGS)
	popup.id_pressed.connect(_on_extra_menu_id_pressed)
	PopupManager.show_menu(popup)


func _on_extra_menu_id_pressed(action_id: int) -> void:
	if action_id == ExtraAction.EXPORT_SETTINGS:
		_open_export_settings_dialog()
	elif action_id == ExtraAction.IMPORT_SETTINGS:
		_open_import_settings_dialog()
	elif action_id == ExtraAction.RESET_SETTINGS:
		_open_reset_settings_dialog()


func _open_export_settings_dialog() -> void:
	if _active_dialog:
		return

	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Export settings ..."),
			FileDialog.FILE_MODE_SAVE_FILE,
			["*.gzsettings;" + tr("GoZen settings file")])
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_DOCUMENTS)
	dialog.current_file = "settings.gzsettings"
	_active_dialog = dialog

	dialog.file_selected.connect(func(selected_path: String) -> void:
			_clear_active_dialog.call_deferred(dialog)
			if Settings.export_settings(selected_path) == OK:
				Notifications.info(tr("Settings exported successfully!"))
			else:
				Notifications.error(tr("Failed to export settings!")))
	dialog.canceled.connect(_clear_active_dialog.bind(dialog), CONNECT_DEFERRED)
	dialog.visibility_changed.connect(func() -> void:
			if not dialog.visible:
				_clear_active_dialog.call_deferred(dialog))

	add_child(dialog)
	dialog.popup_centered()


func _open_import_settings_dialog() -> void:
	if _active_dialog:
		return

	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Import settings ..."),
			FileDialog.FILE_MODE_OPEN_FILE,
			["*.gzsettings;" + tr("GoZen settings file")])
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_DOCUMENTS)
	_active_dialog = dialog

	dialog.file_selected.connect(func(selected_path: String) -> void:
			_clear_active_dialog.call_deferred(dialog)
			var previous_language: String = Settings.get_language()
			if Settings.import_settings(selected_path) == OK:
				if previous_language == Settings.get_language():
					_rebuild_ui()
				Notifications.info(tr("Settings imported successfully!"))
			else:
				Notifications.error(tr("Failed to import settings!")))
	dialog.canceled.connect(_clear_active_dialog.bind(dialog), CONNECT_DEFERRED)
	dialog.visibility_changed.connect(func() -> void:
			if not dialog.visible:
				_clear_active_dialog.call_deferred(dialog))

	add_child(dialog)
	dialog.popup_centered()


func _open_reset_settings_dialog() -> void:
	if _active_dialog:
		return

	var dialog: ConfirmationDialog = ConfirmationDialog.new()
	dialog.title = tr("Reset all settings")
	dialog.dialog_text = tr("Are you sure you want to reset all editor settings to their default values?")
	dialog.ok_button_text = tr("Reset")
	_active_dialog = dialog

	dialog.confirmed.connect(func() -> void:
			_clear_active_dialog.call_deferred(dialog)
			var previous_language: String = Settings.get_language()
			Settings.reset_all_settings()
			if previous_language == Settings.get_language():
				_rebuild_ui()
			Notifications.info(tr("All settings reset to default!"))
			dialog.queue_free.call_deferred())
	dialog.canceled.connect(func() -> void:
			_clear_active_dialog.call_deferred(dialog)
			dialog.queue_free.call_deferred())
	dialog.close_requested.connect(func() -> void:
			_clear_active_dialog.call_deferred(dialog)
			dialog.queue_free.call_deferred())

	add_child(dialog)
	dialog.popup_centered()


func _clear_active_dialog(dialog: Window) -> void:
	if _active_dialog == dialog:
		_active_dialog = null
