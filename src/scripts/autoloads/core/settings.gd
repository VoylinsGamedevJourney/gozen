extends Node


signal on_show_menu_bar_changed(value: bool)

signal on_video_cache_size_changed(value: int)
signal on_video_smart_seek_threshold(value: int)
signal on_video_decoder_threads_changed(value: int)

signal on_panel_tabs_position_changed(value: int)

signal on_localization_updated
signal on_waveform_update
signal on_theme_updated

signal on_module_setting_changed(module_folder: String, setting_id: String, value: Variant)


var data: SettingsData = SettingsData.new()

var fonts: Dictionary[String, SystemFont] = {}
var available_system_fonts: PackedStringArray = []
var custom_themes: Dictionary = {} ## { Name: Path }



func _ready() -> void:
	if not FileAccess.file_exists(get_settings_path()):
		data.is_first_time = true
		data.language = get_system_locale()
		data.display_scale = get_display_scale()
	else:
		var response: int = DataManager.load_data(get_settings_path(), data)
		if response:
			_error("Couldn't load settings!", response)
		data.check_version()

	if not DirAccess.dir_exists_absolute(get_themes_path()) and DirAccess.make_dir_absolute(get_themes_path()):
		_error("Couldn't create directory at '%s'!" % get_themes_path())

	load_system_fonts.call_deferred()
	load_custom_themes()

	apply_language()
	ModuleManager.register_localizations()

	apply_display_scale()
	apply_theme()
	apply_shortcuts()
	apply_panel_tabs_position()
	apply_video_decoder_threads()

	load_new_shortcuts()

	get_tree().node_added.connect(_scale_color_popups)


func get_settings_path() -> String:
	return Utils.get_config_dir().path_join("settings")


func get_themes_path() -> String:
	return Utils.get_config_dir().path_join("themes")


func save() -> void:
	var response: int = DataManager.save_data(get_settings_path(), data)
	if response:
		_error("Something went wrong saving settings!", response)


func load_system_fonts() -> void:
	available_system_fonts = OS.get_system_fonts()


func get_system_font(font_name: String, weight: int, italic: bool) -> SystemFont:
	var key: String = "%s_%d_%s" % [font_name, weight, italic]

	if not fonts.has(key):
		var system_font: SystemFont = SystemFont.new()

		if font_name != "":
			system_font.font_names = [font_name]
		system_font.font_weight = weight
		system_font.font_italic = italic
		fonts[key] = system_font
	return fonts[key]


func load_custom_themes() -> void:
	if OS.has_feature("lite"):
		ModuleManager.register_themes()
		return

	var default_themes: Dictionary[String, String] = get_themes()
	var dir: DirAccess = DirAccess.open(get_themes_path())
	if not dir or dir.list_dir_begin():
		return

	var file_name: String = dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.ends_with(".tres"):
			var theme_name: String = file_name.get_basename().replace('_', ' ')
			if not theme_name in default_themes and not theme_name in custom_themes:
				custom_themes[theme_name] = get_themes_path().path_join(file_name)
		file_name = dir.get_next()

	ModuleManager.register_themes()


func get_system_locale() -> String:
	if OS.get_locale() in TranslationServer.get_loaded_locales():
		return OS.get_locale() # Language with country code found.
	elif OS.get_locale_language() in TranslationServer.get_loaded_locales():
		return OS.get_locale_language() # Language code found.

	# Next up, get the first entry which has the language code, this can happen
	# if we only have the language available with a certain country code.
	for loaded_locale: String in TranslationServer.get_loaded_locales():
		if loaded_locale.begins_with(OS.get_locale_language()):
			return loaded_locale
	return "en" # Return English as a default.


func set_is_first_time(value: bool) -> void:
	data.is_first_time = value


func get_is_first_time() -> bool:
	return data.is_first_time


#--- Appearance set/get ---

func set_language(code: String) -> void:
	data.language = code
	apply_language()
	on_localization_updated.emit()


func apply_language() -> void:
	TranslationServer.set_locale(data.language)


func get_language() -> String:
	return data.language


func get_languages() -> Dictionary:
	var temp_language_data: Dictionary[String, String] = {}
	var language_data: Dictionary[String, String] = {}
	var locales: PackedStringArray = TranslationServer.get_loaded_locales()

	if not locales.has("en"):
		locales.append("en")

	for code: String in locales:
		var key: String = code.split('_')[0]
		key = TranslationServer.get_locale_name(key)

		if code.contains('_'): # Contains a country code.
			var country_code: String = code.split('_')[1]
			key += " (" + TranslationServer.get_country_name(country_code) + ")"
		temp_language_data[key] = code

	var keys: Array[String] = temp_language_data.keys()
	keys.sort()

	for key: String in keys:
		language_data[key] = temp_language_data[key]
	return language_data


func set_display_scale(value: float) -> void:
	data.display_scale = value
	apply_display_scale()


func set_display_scale_int(value: int) -> void:
	data.display_scale = float(value) / 100
	apply_display_scale()


func apply_display_scale() -> void:
	get_tree().root.content_scale_factor = data.display_scale


func get_display_scale() -> float:
	var screen: int = DisplayServer.window_get_current_screen()
	var display_size: Vector2 = DisplayServer.screen_get_size(screen)
	var auto_scale: float = snappedf(float(display_size.y) / 1080.0, 0.25)
	return clampf(auto_scale, 0.75, 2.5)


func get_display_scale_int() -> int:
	return int(data.display_scale * 100)


## Scaling for
func _scale_color_popups(node: Node) -> void:
	if node is ColorPickerButton:
		var color_picker: ColorPickerButton = node as ColorPickerButton
		color_picker.picker_created.connect(func() -> void:
				var popup: PopupPanel = color_picker.get_popup()
				popup.content_scale_factor = data.display_scale
				popup.reset_size())


func set_theme_path(new_path: String) -> void:
	data.theme = new_path
	apply_theme()
	on_theme_updated.emit()


func apply_theme() -> void:
	var custom_theme: Theme

	if not data.theme.is_empty() and ResourceLoader.exists(data.theme):
		custom_theme = load(data.theme).duplicate(true)
	else: # Default theme.
		custom_theme = load(Library.THEME_DEFAULT).duplicate(true)

	get_tree().root.theme = custom_theme


func get_custom_theme() -> Theme:  return get_tree().root.theme if is_node_ready() else load(data.theme)
func get_custom_theme_path() -> String: return data.theme


func get_theme_accent_color() -> Color:
	if get_tree().root.has_theme_color("color", "accent"):
		return get_tree().root.get_theme_color("color", "accent")
	var fallback_accent: Color = Library.COLOR_GOZEN_ACCENT # Has alpha by default.
	return Color(fallback_accent.r, fallback_accent.g, fallback_accent.b, 1.0)


func get_themes() -> Dictionary[String, String]:
	var themes: Dictionary[String, String] = {
		tr("Default"): Library.THEME_DEFAULT,
		"": "" } # Separator

	for custom_theme_name: String in custom_themes:
		if not themes.has(custom_theme_name):
			themes[custom_theme_name] = custom_themes[custom_theme_name]
	return themes


func set_show_menu_bar(value: bool) -> void:
	data.show_menu_bar = value
	on_show_menu_bar_changed.emit(value)


func get_show_menu_bar() -> bool:
	return data.show_menu_bar


func set_show_safe_areas_on_startup(value: bool) -> void:
	data.show_safe_areas_on_startup = value


func get_show_safe_areas_on_startup() -> bool:
	return data.show_safe_areas_on_startup


func set_audio_waveform_style(style: SettingsData.AudioWaveformStyle) -> void:
	data.audio_waveform_style = style
	AudioHandler.update_audio_waves()
	on_waveform_update.emit()


func get_audio_waveform_style() -> int:
	return data.audio_waveform_style


func get_audio_waveform_styles() -> Dictionary[String, SettingsData.AudioWaveformStyle]:
	return {
		tr("Center"): SettingsData.AudioWaveformStyle.CENTER,
		tr("Bottom to Top"): SettingsData.AudioWaveformStyle.BOTTOM_TO_TOP,
		tr("Top to bottom"): SettingsData.AudioWaveformStyle.TOP_TO_BOTTOM}


func set_audio_waveform_amp(value: float) -> void:
	data.audio_waveform_amp = value
	on_waveform_update.emit()


func get_audio_waveform_amp() -> float:
	return data.audio_waveform_amp


func set_panel_tabs_position(value: int) -> void:
	data.panel_tabs_position = value
	apply_panel_tabs_position()
	on_panel_tabs_position_changed.emit(value)


func apply_panel_tabs_position() -> void:
	var tabs: Array[Node] = get_tree().get_nodes_in_group("dockable_tabs")
	for tab: Node in tabs:
		if tab is TabContainer:
			(tab as TabContainer).tabs_position = data.panel_tabs_position as TabContainer.TabPosition


func get_panel_tabs_position() -> int:
	return data.panel_tabs_position


func get_panel_tabs_positions() -> Dictionary[String, int]:
	return { tr("Top"): TabContainer.POSITION_TOP, tr("Bottom"): TabContainer.POSITION_BOTTOM }


#--- Defaults set/get ---

func set_image_duration(duration: int) -> void:
	data.image_duration = duration


func get_image_duration() -> int:
	return data.image_duration


func set_color_duration(duration: int) -> void:
	data.color_duration = duration


func get_color_duration() -> int:
	return data.color_duration


func set_text_duration(duration: int) -> void:
	data.text_duration = duration


func get_text_duration() -> int:
	return data.text_duration


func set_default_project_path(path: String) -> void:
	data.default_project_path = path


func get_default_project_path() -> String:
	return data.default_project_path


func set_default_resolution(res: Vector2i) -> void:
	data.default_resolution = res


func set_default_resolution_x(x_value: int) -> void:
	data.default_resolution.x = x_value


func set_default_resolution_y(y_value: int) -> void:
	data.default_resolution.y = y_value


func get_default_resolution() -> Vector2i:
	return data.default_resolution


func get_default_resolution_x() -> int:
	return data.default_resolution.x


func get_default_resolution_y() -> int:
	return data.default_resolution.y


func set_default_framerate(framerate: float) -> void:
	data.default_framerate = framerate


func get_default_framerate() -> float:
	return data.default_framerate


func set_quick_create_horizontal_res(res: Vector2i) -> void:
	data.quick_create_horizontal_res = res


func get_quick_create_horizontal_res() -> Vector2i:
	return data.quick_create_horizontal_res


func set_quick_create_horizontal_fps(fps: float) -> void:
	data.quick_create_horizontal_fps = fps


func get_quick_create_horizontal_fps() -> float:
	return data.quick_create_horizontal_fps


func set_quick_create_vertical_res(res: Vector2i) -> void:
	data.quick_create_vertical_res = res


func get_quick_create_vertical_res() -> Vector2i:
	return data.quick_create_vertical_res


func set_quick_create_vertical_fps(fps: float) -> void:
	data.quick_create_vertical_fps = fps


func get_quick_create_vertical_fps() -> float:
	return data.quick_create_vertical_fps


func set_default_keyframe_type(type: int) -> void:
	data.default_keyframe_type = type


func get_default_keyframe_type() -> int:
	return data.default_keyframe_type


func set_default_advanced_keyframing(value: bool) -> void:
	data.default_advanced_keyframing = value


func get_default_advanced_keyframing() -> bool:
	return data.default_advanced_keyframing


#--- Modules set/get ---

func set_module_setting(module_folder: String, setting_id: String, value: Variant) -> void:
	if not data.module_settings.has(module_folder):
		data.module_settings[module_folder] = {}
	data.module_settings[module_folder][setting_id] = value
	on_module_setting_changed.emit(module_folder, setting_id, value)


func get_module_setting(module_folder: String, setting_id: String, default_value: Variant = null) -> Variant:
	if data.module_settings.has(module_folder) and (data.module_settings[module_folder] as Dictionary).has(setting_id):
		return data.module_settings[module_folder][setting_id]
	return default_value


#--- Rendering set/get ---

func set_default_render_profile(profile_name: String) -> void:
	data.default_render_profile = profile_name


func get_default_render_profile() -> String:
	return data.default_render_profile


#--- Performance set/get ---

func set_video_smart_seek_threshold(value: int) -> void:
	data.video_smart_seek_threshold = value
	on_video_smart_seek_threshold.emit(value)


func get_video_smart_seek_threshold() -> int:
	return data.video_smart_seek_threshold


func set_video_cache_size(value: int) -> void:
	data.video_cache_size = value
	on_video_cache_size_changed.emit(value)


func get_video_cache_size() -> int:
	return data.video_cache_size


func set_fast_scrubbing(value: bool) -> void:
	data.fast_scrubbing = value


func get_fast_scrubbing() -> bool:
	return data.fast_scrubbing


func set_video_decoder_threads(value: int) -> void:
	if data.video_decoder_threads != value:
		data.video_decoder_threads = value
		apply_video_decoder_threads()
		on_video_decoder_threads_changed.emit(value)

		# We need to reload all video as setting the thread count happens before
		# opening the codec. Yey! -_-
		for video_id: int in EditorCore.active_tasks:
			if WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int):
				_error("Something went wrong waiting for task completion!")
		EditorCore.active_tasks.clear()
		VideoHandler.reload_videos()


func get_video_decoder_threads() -> int:
	return data.video_decoder_threads


func apply_video_decoder_threads() -> void:
	FFmpeg.set_decoder_thread_count(data.video_decoder_threads)


func set_use_proxies(value: bool) -> void:
	data.use_proxies = value
	for video_id: int in EditorCore.active_tasks:
		if WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int):
			_error("Something went wrong waiting for task completion!")
	EditorCore.active_tasks.clear()
	VideoHandler.reload_videos()


func get_use_proxies() -> bool:
	return data.use_proxies


func set_auto_generate_proxies(value: bool) -> void:
	data.auto_generate_proxies = value
	if value and Project.is_loaded:
		ProxyHandler.generate_missing_proxies()


func get_auto_generate_proxies() -> bool:
	return data.auto_generate_proxies


func set_proxies_path(new_path: String) -> void:
	if not DirAccess.dir_exists_absolute(new_path):
		_error("Invalid new path '%s'!" % new_path)
		return
	data.proxies_path = new_path
	VideoHandler.reload_videos()


func get_proxies_path() -> String:
	return data.proxies_path


#--- Markers set/get ---

func set_marker_name(index: int, text: String) -> void:
	data.marker_names[index] = text


func get_marker_name(index: int) -> String:
	return data.marker_names[index]


func get_marker_names() -> Array[String]:
	return data.marker_names


func set_marker_color(index: int, color: Color) -> void:
	data.marker_colors[index] = color


func get_marker_color(index: int) -> Color:
	return data.marker_colors[index]


func get_marker_colors() -> Array[Color]:
	return data.marker_colors


#--- Extra set/get ---

func set_auto_save(value: bool) -> void:
	data.auto_save = value
	if value:
		Project._auto_save()
	elif Project.auto_save_timer != null:
		Project.auto_save_timer.stop()


func get_auto_save() -> bool:
	return data.auto_save


func set_auto_update_modules(value: bool) -> void:
	data.auto_update_modules = value


func get_auto_update_modules() -> bool:
	return data.auto_update_modules


#--- Input set/get ---

func load_new_shortcuts(reset: bool = false) -> void:
	if reset:
		data.shortcuts.clear()

	# Add new (or all) shortcuts to the Settings data.
	for action: StringName in InputMap.get_actions():
		if action.begins_with("ui_") or action.begins_with("_"):
			continue
		elif reset:
			data.shortcuts[action] = InputMap.action_get_events(action)
		elif data.shortcuts.has(action):
			continue
		else:
			data.shortcuts[action] = InputMap.action_get_events(action)


func _create_clean_key_event(event_key: InputEventKey) -> InputEventKey:
	var clean_event: InputEventKey = InputEventKey.new()
	if event_key.physical_keycode != KEY_NONE:
		clean_event.physical_keycode = event_key.physical_keycode
	elif event_key.keycode != KEY_NONE:
		clean_event.keycode = event_key.keycode
	elif event_key.key_label != KEY_NONE:
		clean_event.key_label = event_key.key_label
	clean_event.alt_pressed = event_key.alt_pressed
	clean_event.shift_pressed = event_key.shift_pressed
	if event_key.command_or_control_autoremap:
		clean_event.command_or_control_autoremap = true
	else:
		clean_event.ctrl_pressed = event_key.ctrl_pressed
		clean_event.meta_pressed = event_key.meta_pressed
	return clean_event


func apply_shortcuts() -> void:
	for action: String in data.shortcuts:
		if not InputMap.has_action(action):
			continue
		InputMap.action_erase_events(action)
		for event: InputEvent in data.shortcuts[action]:
			if event == null:
				continue
			if event is InputEventKey:
				InputMap.action_add_event(action, _create_clean_key_event(event as InputEventKey))
			else:
				InputMap.action_add_event(action, event)


func reset_shortcuts_to_default() -> void:
	InputMap.load_from_project_settings()
	load_new_shortcuts(true)
	apply_shortcuts()


func set_shortcut(action: String, events: Array[InputEvent]) -> void:
	if not data.shortcuts.has(action):
		return
	var cleaned_events: Array[InputEvent] = []
	InputMap.action_erase_events(action)
	for event: InputEvent in events:
		if event == null:
			continue
		var normalized_event: InputEvent = _create_clean_key_event(event as InputEventKey) if event is InputEventKey else event
		cleaned_events.append(normalized_event)
		InputMap.action_add_event(action, normalized_event)
	data.shortcuts[action] = cleaned_events


func set_shortcut_event_at_index(action: String, index: int, event: InputEvent) -> void:
	var events: Array[InputEvent] = get_events_for_action(action)
	if index >= 0 and index < events.size():
		events[index] = event

	var cleaned_events: Array[InputEvent] = []
	for action_event: InputEvent in events:
		if action_event != null:
			cleaned_events.append(action_event)

	set_shortcut(action, cleaned_events)


func get_events_for_action(action: String) -> Array[InputEvent]:
	var stored_events: Array = data.shortcuts.get(action, []) as Array
	var events: Array[InputEvent] = []
	for stored_event: Variant in stored_events:
		if stored_event is InputEvent:
			events.append(stored_event as InputEvent)

	# We need to make certain we have exactly 2.
	if events.size() > 2:
		events.resize(2)
		return events

	while events.size() < 2:
		events.append(null)
	return events


func reset_all_settings() -> void:
	var previous_threads: int = data.video_decoder_threads
	var previous_use_proxies: bool = data.use_proxies
	var previous_language: String = data.language
	var previous_waveform_style: int = data.audio_waveform_style
	data = SettingsData.new()
	data.is_first_time = false

	InputMap.load_from_project_settings()
	load_new_shortcuts(true)
	apply_shortcuts()

	_apply_all_settings(previous_threads, previous_use_proxies, previous_language, previous_waveform_style)
	save()


func export_settings(path: String) -> int:
	if path.get_extension().to_lower() != "gzsettings":
		return DataManager.save_data(path + ".gzsettings", data)
	return DataManager.save_data(path, data)


func import_settings(path: String) -> int:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	var parsed: Variant = str_to_var(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return ERR_FILE_CORRUPT

	var parsed_dict: Dictionary = parsed as Dictionary
	if not parsed_dict.has("version") or not parsed_dict.has("shortcuts"):
		return ERR_FILE_CORRUPT

	var imported_data: SettingsData = SettingsData.new()
	var properties: Dictionary[String, bool] = {}
	for property_info: Dictionary in imported_data.get_property_list():
		var property_name: String = property_info["name"] as String
		if not property_name.begins_with("_") and (property_info["usage"] as int) in [4096, 4102, 69632]:
			properties[property_name] = true

	for key: Variant in parsed_dict.keys():
		var key_name: String = str(key)
		if properties.has(key_name):
			imported_data.set(key_name, parsed_dict[key])
	imported_data.check_version()

	var previous_threads: int = data.video_decoder_threads
	var previous_use_proxies: bool = data.use_proxies
	var previous_language: String = data.language
	var previous_waveform_style: int = data.audio_waveform_style
	data = imported_data
	data.is_first_time = false

	InputMap.load_from_project_settings()
	load_new_shortcuts(false)
	apply_shortcuts()

	_apply_all_settings(previous_threads, previous_use_proxies, previous_language, previous_waveform_style)
	save()
	return OK


func _apply_all_settings(prev_threads: int, prev_use_proxies: bool, prev_language: String, prev_waveform_style: int) -> void:
	apply_language()
	if prev_language != data.language:
		on_localization_updated.emit()

	apply_display_scale()
	apply_theme()
	on_theme_updated.emit()
	on_show_menu_bar_changed.emit(data.show_menu_bar)
	if prev_waveform_style != data.audio_waveform_style and Project.is_loaded:
		AudioHandler.update_audio_waves()
	on_waveform_update.emit()

	apply_panel_tabs_position()
	on_panel_tabs_position_changed.emit(data.panel_tabs_position)
	on_video_smart_seek_threshold.emit(data.video_smart_seek_threshold)
	on_video_cache_size_changed.emit(data.video_cache_size)

	apply_video_decoder_threads()
	on_video_decoder_threads_changed.emit(data.video_decoder_threads)

	if Project.is_loaded and (prev_threads != data.video_decoder_threads or prev_use_proxies != data.use_proxies):
		for video_id: int in EditorCore.active_tasks:
			if WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int):
				_error("Something went wrong waiting for task completion!")
		EditorCore.active_tasks.clear()
		VideoHandler.reload_videos()

	if data.auto_save:
		Project._auto_save()
	elif Project.auto_save_timer != null:
		Project.auto_save_timer.stop()

	for module: GoZenModule in ModuleManager.loaded_gozen_modules:
		if not module.settings.is_empty():
			var folder_name: String = module.resource_path.get_base_dir().get_file()
			for setting: GoZenModuleSetting in module.settings:
				var module_value: Variant = get_module_setting(folder_name, setting.id, setting.default_value)
				on_module_setting_changed.emit(folder_name, setting.id, module_value)


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
