extends PanelContainer


@export var full_only_buttons: Array[Button]
@export var tab_container: TabContainer

@export var option_button_language: OptionButton
@export var option_button_theme: OptionButton
@export var spinbox_gui_scale: SpinBox

@export var option_button_video_drag: OptionButton
@export var option_button_clip_preview: OptionButton

@export var grid_modes: GridContainer
@export var grid_shortcuts: GridContainer

@export_group("Welcome tab buttons")
@export var button_flow_website: Button
@export var button_flow_manual: Button
@export var button_flow_tutorials: Button
@export var button_flow_discord: Button
@export var button_flow_source_code: Button

@export_group("Effects related buttons")
@export var option_button_default_keyframe_type: OptionButton

@export_group("Module related buttons")
@export var button_gozen_modules: Button
@export var button_gozen_module_repo: Button

@export_group("Rendering related buttons")
@export var option_button_default_profile: OptionButton
@export var region_in_line_edit: LineEdit
@export var region_out_line_edit: LineEdit

@export_group("Default project settings")
@export var spinbox_resolution_x: SpinBox
@export var spinbox_resolution_y: SpinBox
@export var spinbox_framerate: SpinBox

@export_group("Extra settings")
@export var check_button_auto_save: CheckButton
@export var option_button_empty_space: OptionButton


var listening_action: String = ""
var listening_line_edit: LineEdit = null



func _ready() -> void:
	tab_container.current_tab = 0

	if OS.has_feature("lite"):
		for button: Button in full_only_buttons:
			button.disabled = true
			button.tooltip_text = tr("Full version only!")

	button_flow_website.pressed.connect(URL.open_gozen)
	button_flow_manual.pressed.connect(URL.open_manual)
	button_flow_tutorials.pressed.connect(URL.open_tutorials)
	button_flow_discord.pressed.connect(URL.open_discord)
	button_flow_source_code.pressed.connect(URL.open_repo)
	if OS.has_feature("steam"):
		button_gozen_modules.pressed.connect(URL.open_steam_workshop)
	else:
		button_gozen_modules.pressed.connect(URL.open_modules_itch)
	button_gozen_module_repo.pressed.connect(URL.open_module_repo)

	_setup_welcome_tab()
	_setup_basics_tab()
	_setup_editing_tab()
	_setup_effects_tab()
	_setup_rendering_tab()
	_setup_extras_tab()


func _input(event: InputEvent) -> void:
	if listening_line_edit != null:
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

			Settings.set_shortcut_event_at_index(listening_action, 0, event)
			listening_line_edit.text = Utils.get_event_text(event)
			_stop_listening()
		elif event is InputEventMouseButton and event.is_pressed():
			var mouse_event: InputEventMouseButton = event as InputEventMouseButton
			if mouse_event.button_index == MOUSE_BUTTON_LEFT:
				_stop_listening()
				return
			Settings.set_shortcut_event_at_index(listening_action, 0, event)
			listening_line_edit.text = Utils.get_event_text(event)
			_stop_listening()
	elif event.is_action_pressed("ui_cancel", false, true):
		_on_close_button_pressed()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_close_button_pressed()


func _on_show_tab(id: int) -> void:
	tab_container.current_tab = id


func _on_close_button_pressed() -> void:
	Settings.set_is_first_time(false)
	Settings.save()
	PopupManager.close(PopupManager.WELCOME_SCREEN)


func _stop_listening() -> void:
	if listening_line_edit != null:
		listening_line_edit.release_focus()

		var events: Array[InputEvent] = Settings.get_events_for_action(listening_action)
		listening_line_edit.text = Utils.get_event_text(events[0]) if events.size() > 0 else ""
	listening_line_edit = null
	listening_action = ""


func _setup_welcome_tab() -> void:
	# - Language button.
	var languages: Dictionary = Settings.get_languages()
	for language: String in languages:
		option_button_language.add_item(language)
		option_button_language.set_item_metadata(option_button_language.item_count - 1, languages[language])
	option_button_language.selected = languages.values().find(Settings.get_language())
	option_button_language.item_selected.connect(func(index: int) -> void:
			Settings.set_language(option_button_language.get_item_metadata(index) as String))

	# - Theme button.
	var themes: Dictionary = Settings.get_themes()
	for theme_name: String in themes:
		if theme_name == "":
			option_button_theme.add_separator()
		else:
			option_button_theme.add_item(theme_name)
			option_button_theme.set_item_metadata(option_button_theme.item_count - 1, themes[theme_name])
	option_button_theme.selected = themes.values().find(Settings.get_custom_theme_path())
	option_button_theme.item_selected.connect(func(index: int) -> void:
			Settings.set_theme_path(option_button_theme.get_item_metadata(index) as String))

	# - GUI scale.
	spinbox_gui_scale.value = Settings.get_display_scale_int()
	spinbox_gui_scale.value_changed.connect(func(value: float) -> void:
			Settings.set_display_scale_int(int(value)))


func _setup_basics_tab() -> void:
	option_button_video_drag.add_item(tr("Keep Audio & Video linked"))
	option_button_video_drag.set_item_metadata(0, false)
	option_button_video_drag.add_item(tr("Always split Audio to a new track"))
	option_button_video_drag.set_item_metadata(1, true)

	var default_split: bool = Settings.get_module_setting("core_timeline_panel", "video_drag_default_split", false)
	option_button_video_drag.selected = 1 if default_split else 0
	option_button_video_drag.item_selected.connect(func(index: int) -> void:
			Settings.set_module_setting(
					"core_timeline_panel", "video_drag_default_split",
					option_button_video_drag.get_item_metadata(index)))
	option_button_clip_preview.add_item(tr("Off"))
	option_button_clip_preview.set_item_metadata(0, 0)
	option_button_clip_preview.add_item(tr("Minimal"))
	option_button_clip_preview.set_item_metadata(1, 1)
	option_button_clip_preview.add_item(tr("Continuous"))
	option_button_clip_preview.set_item_metadata(2, 2)

	var current_preview_mode: int = Settings.get_module_setting("core_timeline_panel", "clip_previews", 1) as int
	for item_index: int in option_button_clip_preview.item_count:
		if option_button_clip_preview.get_item_metadata(item_index) as int == current_preview_mode:
			option_button_clip_preview.selected = item_index
			break
	option_button_clip_preview.item_selected.connect(func(index: int) -> void:
			Settings.set_module_setting(
					"core_timeline_panel", "clip_previews",
					option_button_clip_preview.get_item_metadata(index)))


func _bind_shortcut(line_edit: LineEdit, action: String) -> void:
	var events: Array[InputEvent] = Settings.get_events_for_action(action)
	line_edit.text = Utils.get_event_text(events[0]) if events.size() > 0 else ""
	line_edit.focus_entered.connect(func() -> void:
			listening_line_edit = line_edit
			listening_action = action
			line_edit.text = tr("Press any key..."))


func _setup_editing_tab() -> void:
	_bind_shortcut(grid_modes.get_node("LineEdit") as LineEdit, "timeline_mode_select")
	_bind_shortcut(grid_modes.get_node("CutModeLineEdit") as LineEdit, "timeline_mode_split")

	_bind_shortcut(grid_shortcuts.get_node("CutPlayheadLineEdit") as LineEdit, "split_clips_at_playhead")
	_bind_shortcut(grid_shortcuts.get_node("DeleteLineEdit") as LineEdit, "delete_clips")
	_bind_shortcut(grid_shortcuts.get_node("CutCursorLineEdit") as LineEdit, "split_clips_at_mouse")
	_bind_shortcut(grid_shortcuts.get_node("RippleDeleteLineEdit") as LineEdit, "ripple_delete_clips")
	_bind_shortcut(grid_shortcuts.get_node("RemoveEmptySpaceLineEdit") as LineEdit, "remove_empty_space")
	_bind_shortcut(grid_shortcuts.get_node("OpenMarkerPopupLineEdit") as LineEdit, "open_marker_popup")
	_bind_shortcut(grid_shortcuts.get_node("DuplicateLineEdit") as LineEdit, "duplicate_selected_clips")
	_bind_shortcut(grid_shortcuts.get_node("OpenEffectsPopupLineEdit") as LineEdit, "add_effect")
	_bind_shortcut(grid_shortcuts.get_node("TrimToStartLineEdit") as LineEdit, "trim_to_clip_start")
	_bind_shortcut(grid_shortcuts.get_node("FocusOnPlayheadLineEdit") as LineEdit, "focus_on_playhead")
	_bind_shortcut(grid_shortcuts.get_node("TrimToEndLineEdit") as LineEdit, "trim_to_clip_end")
	_bind_shortcut(grid_shortcuts.get_node("FocusOnTimelineLineEdit") as LineEdit, "timeline_zoom_full")


func _setup_effects_tab() -> void:
	option_button_default_keyframe_type.add_item(tr("Linear"), 0)
	option_button_default_keyframe_type.add_item(tr("Smooth"), 1)
	option_button_default_keyframe_type.selected = Settings.get_default_keyframe_type()
	option_button_default_keyframe_type.item_selected.connect(func(index: int) -> void:
			Settings.set_default_keyframe_type(option_button_default_keyframe_type.get_item_id(index)))


func _setup_rendering_tab() -> void:
	_bind_shortcut(region_in_line_edit, "render_region_in")
	_bind_shortcut(region_out_line_edit, "render_region_out")

	var profiles: Array[String] = RenderManager.get_all_profile_names()
	for profile: String in profiles:
		option_button_default_profile.add_item(profile)

	var current_profile: String = Settings.get_default_render_profile()
	var index: int = profiles.find(current_profile)
	if index != -1:
		option_button_default_profile.selected = index

	option_button_default_profile.item_selected.connect(func(i: int) -> void:
			Settings.set_default_render_profile(option_button_default_profile.get_item_text(i)))


func _setup_extras_tab() -> void:
	check_button_auto_save.button_pressed = Settings.get_auto_save()
	check_button_auto_save.toggled.connect(Settings.set_auto_save)

	option_button_empty_space.add_item(tr("Seek Playhead"))
	option_button_empty_space.set_item_metadata(0, 0)
	option_button_empty_space.add_item(tr("Clear Selection"))
	option_button_empty_space.set_item_metadata(1, 1)

	var current_action: int = Settings.get_module_setting("core_timeline_panel", "empty_space_click_action", 0)
	option_button_empty_space.selected = 1 if current_action == 1 else 0
	option_button_empty_space.item_selected.connect(func(index: int) -> void:
			Settings.set_module_setting(
					"core_timeline_panel", "empty_space_click_action",
					option_button_empty_space.get_item_metadata(index)))

	spinbox_resolution_x.value = Settings.get_default_resolution_x()
	spinbox_resolution_y.value = Settings.get_default_resolution_y()
	spinbox_framerate.value = Settings.get_default_framerate()

	spinbox_resolution_x.value_changed.connect(func(val: float) -> void: Settings.set_default_resolution_x(int(val)))
	spinbox_resolution_y.value_changed.connect(func(val: float) -> void: Settings.set_default_resolution_y(int(val)))
	spinbox_framerate.value_changed.connect(Settings.set_default_framerate)
