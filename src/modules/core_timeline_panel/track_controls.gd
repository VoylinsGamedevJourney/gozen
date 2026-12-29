extends VBoxContainer


const BUTTON_SIZE_ICON: Vector2i = Vector2i(15, 15)
const BUTTON_SIZE_FONT: int = 10 # For mute button.


@export var timeline_scroll: ScrollContainer
@onready var scroll: ScrollContainer = get_parent()

var spacer: Control



func _ready() -> void:
	add_theme_constant_override("separation", 0)

	Project.project_ready.connect(_rebuild)
	TrackLogic.updated.connect(_rebuild)
	Settings.on_theme_updated.connect(_rebuild)
	Settings.on_module_setting_changed.connect(func(mod: String, id: String, _val: Variant) -> void:
		if mod == "core_timeline_panel" and id == "track_height":
			_on_track_height_changed(_val as float))

	timeline_scroll.get_v_scroll_bar().value_changed.connect(_on_scrolled)


func _enter_tree() -> void:
	_rebuild.call_deferred()


func _on_scrolled(_value: float) -> void:
	if spacer != null:
		spacer.visible = timeline_scroll.get_h_scroll_bar().visible


func _on_track_height_changed(_new_height: float) -> void:
	_rebuild()


func _rebuild() -> void:
	for child: Node in get_children():
		remove_child(child)
		child.queue_free()

	var track_total_size: float = Settings.get_module_setting("core_timeline_panel", "track_height", 34.0) + 1 # For the track line width.
	for i: int in TrackLogic.tracks.size():
		var track_data: TrackData = TrackLogic.tracks[i]
		var panel: PanelContainer = PanelContainer.new()
		panel.custom_minimum_size.y = track_total_size
		panel.custom_maximum_size.y = track_total_size
		panel.theme_type_variation = "TrackControlPanel"
		var update_bg_color: Callable = func() -> void:
			if track_data.is_muted or not track_data.is_visible:
				panel.theme_type_variation = "TrackControlPanelMuted"
			else:
				panel.theme_type_variation = "TrackControlPanel"

		update_bg_color.call()

		var controls_flow: VFlowContainer = VFlowContainer.new()
		controls_flow.alignment = FlowContainer.ALIGNMENT_CENTER
		controls_flow.add_theme_constant_override("h_separation", 2)
		controls_flow.add_theme_constant_override("v_separation", 2)
		controls_flow.size_flags_vertical = Control.SIZE_EXPAND_FILL

		var button_visibility: TextureButton = TextureButton.new()
		button_visibility.toggle_mode = true
		button_visibility.texture_normal = load(Library.ICON_VISIBLE)
		button_visibility.texture_pressed = load(Library.ICON_INVISIBLE)
		button_visibility.button_pressed = not track_data.is_visible
		button_visibility.ignore_texture_size = true
		button_visibility.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		button_visibility.custom_minimum_size = BUTTON_SIZE_ICON
		button_visibility.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button_visibility.focus_mode = Control.FOCUS_NONE
		button_visibility.tooltip_text = tr("Toggle track visibility")

		button_visibility.modulate = button_visibility.get_theme_color("hidden_modulate", "VisibilityButton") if not track_data.is_visible else button_visibility.get_theme_color("visible_modulate", "VisibilityButton")
		button_visibility.toggled.connect(func(toggled: bool) -> void:
				track_data.is_visible = not toggled
				button_visibility.modulate = button_visibility.get_theme_color("hidden_modulate", "VisibilityButton") if toggled else button_visibility.get_theme_color("visible_modulate", "VisibilityButton")
				update_bg_color.call()
				EditorCore.set_frame_nr(EditorCore.frame_nr)
				Project.unsaved_changes = true
				ClipLogic.updated.emit())

		var button_mute: Button = Button.new()
		button_mute.theme_type_variation = "MuteButton"
		button_mute.toggle_mode = true
		button_mute.flat = true
		button_mute.text = "M" # NO_TRANSLATE
		button_mute.add_theme_font_size_override("font_size", BUTTON_SIZE_FONT)
		button_mute.button_pressed = track_data.is_muted
		button_mute.custom_minimum_size = BUTTON_SIZE_ICON
		button_mute.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button_mute.focus_mode = Control.FOCUS_NONE
		button_mute.tooltip_text = tr("Mute track")

		button_mute.toggled.connect(func(toggled: bool) -> void:
				track_data.is_muted = toggled
				update_bg_color.call()
				EditorCore.set_frame_nr(EditorCore.frame_nr)
				Project.unsaved_changes = true
				ClipLogic.updated.emit())

		controls_flow.add_child(button_visibility)
		controls_flow.add_child(button_mute)

		if not OS.has_feature("lite"):
			var button_lock: TextureButton = TextureButton.new()
			button_lock.toggle_mode = true
			button_lock.texture_normal = load(Library.ICON_LOCK_OPEN)
			button_lock.texture_pressed = load(Library.ICON_LOCK)
			button_lock.button_pressed = track_data.is_locked
			button_lock.ignore_texture_size = true
			button_lock.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
			button_lock.custom_minimum_size = BUTTON_SIZE_ICON
			button_lock.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			button_lock.focus_mode = Control.FOCUS_NONE
			button_lock.tooltip_text = tr("Toggle track lock")

			button_lock.modulate = button_lock.get_theme_color("locked_modulate", "LockButton") if track_data.is_locked else button_lock.get_theme_color("unlocked_modulate", "LockButton")
			button_lock.toggled.connect(func(toggled: bool) -> void:
					track_data.is_locked = toggled
					button_lock.modulate = button_lock.get_theme_color("locked_modulate", "LockButton") if toggled else button_lock.get_theme_color("unlocked_modulate", "LockButton")
					update_bg_color.call()
					EditorCore.set_frame_nr(EditorCore.frame_nr)
					Project.unsaved_changes = true
					ClipLogic.updated.emit())

			controls_flow.add_child(button_lock)

		panel.add_child(controls_flow)
		add_child(panel)

	# We need a spacer for the scrollbar.
	spacer = Control.new()
	spacer.custom_minimum_size.y = timeline_scroll.get_h_scroll_bar().size.y
	add_child(spacer)
