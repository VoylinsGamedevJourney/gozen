class_name EffectsPanel
extends PanelContainer

# NOTES:
# - Load in effects;
# - Show effects;
# - Make it possible to edit values;
# - Draw basic panel UI (not effects UI);

const MIN_VALUE: float = -100000
const MAX_VALUE: float = 100000

const SIZE_EFFECT_HEADER_ICON: Vector2i = Vector2i(16, 16)

const PRESETS_PATH: String = "user://presets/"


@export var vbox_sections: VBoxContainer
@export var section_text: FoldableContainer
@export var section_color: FoldableContainer
@export var section_module: FoldableContainer
@export var section_transitions: FoldableContainer
@export var section_visuals: FoldableContainer
@export var section_audio: FoldableContainer


@onready var scroll: ScrollContainer = $Margin/MainScroll


var active_clip: ClipData = null
var active_file: FileData = null

var drop_indicator_pos: int = -1
var drop_indicator_vbox: VBoxContainer = null
var _drag_overlays: Array[Control] = []

var clip_enable_visuals_button: CheckButton = CheckButton.new()
var clip_enable_audio_button: CheckButton = CheckButton.new()

# Base nodes
var _base_reset_button: TextureButton = TextureButton.new()

var _shortcuts_enabled: bool



func _ready() -> void:
	if DirAccess.make_dir_absolute(PRESETS_PATH) not in [ERR_ALREADY_EXISTS, OK]:
		_error("Couldn't create folder at '%s'!" % PRESETS_PATH)

	clip_enable_audio_button.flat = true
	clip_enable_visuals_button.flat = true
	clip_enable_audio_button.tooltip_text = tr("Enable clip audio.")
	clip_enable_visuals_button.tooltip_text = tr("Enable clip visuals.")
	clip_enable_audio_button.toggled.connect(_on_audio_enable_button_toggled)
	clip_enable_visuals_button.toggled.connect(_on_visuals_enable_button_toggled)

	_base_reset_button.name = "ResetButton"
	_base_reset_button.texture_normal = load(Library.ICON_REFRESH)
	_base_reset_button.tooltip_text = tr("Reset")
	_base_reset_button.ignore_texture_size = true
	_base_reset_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	_base_reset_button.custom_minimum_size = Vector2(14, 14)
	_base_reset_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_base_reset_button.focus_mode = Control.FOCUS_NONE

	ClipLogic.deleted.connect(_on_clip_deleted)
	ClipLogic.selected.connect(_on_clip_pressed)
	ClipLogic.updated.connect(_update_ui_values)

	EditorCore.visual_frame_changed.connect(_update_ui_values)

	EffectsHandler.effect_added.connect(_on_effect_added)
	EffectsHandler.effect_removed.connect(_on_effect_removed)
	EffectsHandler.effect_moved.connect(_on_effect_moved)
	EffectsHandler.effects_updated.connect(_update_ui_values)

	FileLogic.video_loaded.connect(_on_file_updated)
	FileLogic.audio_loaded.connect(_on_file_updated)
	FileLogic.reloaded.connect(_on_file_updated)

	for section: FoldableContainer in vbox_sections.get_children():
		section.visible = false
		section.folded = true

	section_text.add_title_bar_control(_get_text_preset_button())
	section_transitions.add_title_bar_control(_get_transitions_section_preset_button())

	section_visuals.add_title_bar_control(clip_enable_visuals_button)
	section_visuals.add_title_bar_control(_get_section_preset_button(true))
	section_visuals.add_title_bar_control(_get_add_effects_button(1))

	section_audio.add_title_bar_control(clip_enable_audio_button)
	section_audio.add_title_bar_control(_get_section_preset_button(false))
	section_audio.add_title_bar_control(_get_add_effects_button(2))

	_shortcuts_enabled = Settings.get_module_setting(
			"core_effects_panel", "enable_number_shortcuts", true)
	Settings.on_module_setting_changed.connect(_on_module_settings_changed)


func _input(event: InputEvent) -> void:
	if PopupManager._open_popups.is_empty() and Project.is_loaded:
		var focus_owner: Control = get_viewport().gui_get_focus_owner()
		var is_ui_cancel: bool = event.is_action_pressed("ui_cancel", false, true)
		if focus_owner is LineEdit or focus_owner is TextEdit:
			if is_ui_cancel:
				focus_owner.release_focus()
				get_viewport().set_input_as_handled()
			return
		elif event.is_action_pressed("add_effect", false, true):
			_open_add_effects_popup(0, false)
		elif is_ui_cancel:
			_on_clip_pressed(null)

		var has_point: bool = get_global_rect().has_point(get_global_mouse_position())
		if has_point and _shortcuts_enabled:
			if event is InputEventKey and (event as InputEventKey).pressed:
				var key_code: Key = (event as InputEventKey).keycode
				var keys: Dictionary[Key, Callable] = {
						KEY_1: _on_special_pressed,
						KEY_2: _on_transitions_pressed,
						KEY_3: _on_visuals_pressed,
						KEY_4: _on_audio_pressed,
						KEY_5: _on_fold_all_pressed }
				if key_code in keys:
					keys[key_code].call()
					get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END:
		for overlay: Control in _drag_overlays:
			if is_instance_valid(overlay):
				overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		drop_indicator_pos = -1
		if drop_indicator_vbox:
			drop_indicator_vbox.queue_redraw()
			drop_indicator_vbox = null


func _on_module_settings_changed(module: String, id: String, value: Variant) -> void:
	if module == "core_effects_panel" and id == "enable_number_shortcuts":
		_shortcuts_enabled = Settings.get_module_setting(module, id, value)


func _get_drag_data_effect(pos: Vector2, data: DragDataEffect) -> Variant:
	if data.container:
		var title_height: float = 30.0
		if data.container.folded:
			title_height = data.container.size.y
		elif data.content and data.content.position.y > 0:
			title_height = data.content.position.y

		if pos.y < 0 or pos.y > title_height:
			return null

	for overlay: Control in _drag_overlays:
		if is_instance_valid(overlay):
			overlay.mouse_filter = Control.MOUSE_FILTER_PASS

	var index: int = _get_effect_index(data.effect, data.is_visual)
	if index == -1:
		return null

	var drag_data: RequestEffectDrag = RequestEffectDrag.new()
	var preview: Label = Label.new()
	drag_data.is_visual = data.is_visual
	drag_data.effect_index = index
	drag_data.effect = data.effect
	preview.text = "Moving: " + data.effect.nickname
	set_drag_preview(preview)
	return drag_data


func _can_drop_effect(at_pos: Vector2, data: Variant, is_visual: bool, vbox: VBoxContainer) -> bool:
	if not data is RequestEffectDrag or data.is_visual != is_visual:
		drop_indicator_vbox = null
		drop_indicator_pos = -1
		vbox.queue_redraw()
		return false

	var child_offset: int = 0
	if not is_visual and active_file and active_file.audio_streams.size() > 1:
		child_offset = 2

	var drop_index: int = child_offset
	for index: int in range(child_offset, vbox.get_child_count()):
		var child: Control = vbox.get_child(index)
		if at_pos.y > child.position.y + (child.size.y / 2.0):
			drop_index = index + 1
	drop_indicator_pos = drop_index
	drop_indicator_vbox = vbox
	vbox.queue_redraw()
	return true


func _drop_effect(at_pos: Vector2, data: Variant, is_visual: bool, vbox: VBoxContainer) -> void:
	drop_indicator_pos = -1
	drop_indicator_vbox = null
	vbox.queue_redraw()

	if data is RequestEffectDrag and data.is_visual == is_visual:
		var child_offset: int = 0
		if not is_visual and active_file and active_file.audio_streams.size() > 1:
			child_offset = 2

		var old_index: int = data.effect_index
		var new_index: int = 0
		for index: int in range(child_offset, vbox.get_child_count()):
			var child: Control = vbox.get_child(index)
			if at_pos.y > child.position.y + (child.size.y / 2.0):
				new_index = index - child_offset + 1
		if new_index > old_index: new_index -= 1

		if old_index != new_index:
			EffectsHandler.move_effect(active_clip, old_index, new_index, is_visual)


func _draw_drop_indicator(vbox: VBoxContainer) -> void:
	if drop_indicator_vbox == vbox and drop_indicator_pos != -1:
		var pos: Vector2 = Vector2.ZERO
		if drop_indicator_pos < vbox.get_child_count():
			pos.y = (vbox.get_child(drop_indicator_pos) as Control).position.y
		elif vbox.get_child_count() > 0:
			var last_child: Control = vbox.get_child(vbox.get_child_count() - 1)
			pos.y = last_child.position.y + last_child.size.y

		var length: Vector2 = Vector2(vbox.size.x, pos.y)
		var color: Color = vbox.get_theme_color("drop_line_color", "EffectsPanel")
		vbox.draw_line(pos, length, color, 3.0)


func _on_file_updated(file: FileData) -> void:
	if active_file and file.id == active_file.id:
		_load_effects()


func _on_clip_deleted(clip_id: int) -> void:
	if active_clip and clip_id == active_clip.id:
		_on_clip_pressed(null)


func _on_clip_pressed(clip: ClipData) -> void:
	if !clip or !ClipLogic.has(clip.id):
		for section: FoldableContainer in vbox_sections.get_children():
			section.visible = false
		active_clip = null
		active_file = null
		_load_effects() # Clear the ui.
		return

	var temp_clip: ClipData = ClipLogic.get_data(clip.id)
	if active_clip and temp_clip.id == active_clip.id:
		return _update_ui_values()

	active_clip = temp_clip
	active_file = FileLogic.get_data(active_clip.file)

	section_text.visible = active_clip.type == Type.TEXT
	section_color.visible = active_clip.type == Type.COLOR
	section_module.visible = active_clip.type == Type.SCENE
	section_visuals.visible = active_clip.type & Type.GROUP_VISUAL
	section_audio.visible = active_clip.type & Type.GROUP_AUDIO

	_load_effects()
	section_visuals.folded = not active_clip.effects.is_showing
	section_audio.folded = active_clip.effects.is_muted


func _on_effect_added(clip: ClipData, index: int, is_visual: bool) -> void:
	if !active_clip or !clip or clip.id != active_clip.id:
		return

	var effect: FoldableContainer
	var location: Control
	if is_visual:
		var target_effect: Effect = clip.effects.video[index]
		if target_effect.id == "scene_effect_params":
			effect = _create_effect_ui(target_effect, is_visual, true)
			location = section_module
		else:
			effect = _create_effect_ui(target_effect, is_visual)
			location = section_visuals.get_child(0).get_child(0)

		var target_ui_index: int = 0
		for i: int in range(0, index):
			if (clip.effects.video[i].id == "scene_effect_params") == (target_effect.id == "scene_effect_params"):
				target_ui_index += 1
		location.add_child(effect)
		location.move_child(effect, target_ui_index)

		await get_tree().process_frame
		if is_instance_valid(effect):
			scroll.ensure_control_visible(effect)
		return
	else:
		effect = _create_effect_ui(clip.effects.audio[index], is_visual)
		location = section_audio.get_child(0).get_child(0)
		if active_file and active_file.audio_streams.size() > 1:
			index += 2

	location.add_child(effect)
	location.move_child(effect, mini(index, location.get_child_count() - 1))

	await get_tree().process_frame
	if is_instance_valid(effect):
		scroll.ensure_control_visible(effect)


func _on_effect_removed(clip: ClipData, index: int, is_visual: bool) -> void:
	if active_clip and clip and clip.id == active_clip.id:
		var removed_effect: Control
		var location: Control
		if is_visual:
			return _load_effects() # We just rebuild the entire thing.

		location = section_audio.get_child(0).get_child(0)

		var child_offset: int = 0
		if active_file and active_file.audio_streams.size() > 1:
			child_offset = 2

		if location.get_child_count() > index + child_offset:
			removed_effect = location.get_child(index + child_offset)
			location.remove_child(removed_effect)
			removed_effect.queue_free()


func _on_effect_moved(clip: ClipData, old_index: int, new_index: int, is_visual: bool) -> void:
	if active_clip and clip and clip.id == active_clip.id:
		if is_visual:
			return _load_effects() # Rebuilding, it's easier. :p

		var location: Control = section_audio.get_child(0).get_child(0)
		if active_file and active_file.audio_streams.size() > 1:
			old_index += 2
			new_index += 2

		if location.get_child_count() > old_index:
			var to_index: int = mini(new_index, location.get_child_count() - 1)
			location.move_child(location.get_child(old_index), to_index)


func _create_transitions_ui(parent: Control) -> void:
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = active_clip.type & Type.GROUP_VISUAL
	var has_audio: bool = active_clip.type & Type.GROUP_AUDIO

	var left_header_hbox: HBoxContainer = HBoxContainer.new()
	var left_label: Label = Label.new()
	left_label.text = "Left Transition"
	left_label.theme_type_variation = "title_label"
	left_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_header_hbox.add_child(left_label)
	left_header_hbox.add_child(_get_transition_side_preset_button(true))
	parent.add_child(left_header_hbox)

	if has_visual:
		_create_fade_ui(parent, "Visual Fade (frames)", "FadeVisualIn", true, true, clip_effects.fade_visual.x)

	if has_audio:
		_create_fade_ui(parent, "Audio Fade (frames)", "FadeAudioIn", false, true, clip_effects.fade_audio.x)

	if has_visual:
		_create_transition_style_ui(parent, true, clip_effects.transition_left)
		if clip_effects.transition_left:
			for param: EffectParam in clip_effects.transition_left.params:
				parent.add_child(_create_transition_param_ui(clip_effects.transition_left, param, true))

	parent.add_child(HSeparator.new())

	var right_header_hbox: HBoxContainer = HBoxContainer.new()
	var right_label: Label = Label.new()
	right_label.text = "Right Transition"
	right_label.theme_type_variation = "title_label"
	right_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_header_hbox.add_child(right_label)
	right_header_hbox.add_child(_get_transition_side_preset_button(false))
	parent.add_child(right_header_hbox)

	if has_visual:
		_create_fade_ui(parent, "Visual Fade (frames)", "FadeVisualOut", true, false, clip_effects.fade_visual.y)

	if has_audio:
		_create_fade_ui(parent, "Audio Fade (frames)", "FadeAudioOut", false, false, clip_effects.fade_audio.y)

	if has_visual:
		_create_transition_style_ui(parent, false, clip_effects.transition_right)
		if clip_effects.transition_right:
			for param: EffectParam in clip_effects.transition_right.params:
				parent.add_child(_create_transition_param_ui(clip_effects.transition_right, param, false))


func _create_fade_ui(parent: Control, label_text: String, node_name: String, is_visual: bool, is_left: bool, value: int) -> void:
	var hbox: HBoxContainer = HBoxContainer.new()
	var title_hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	var spinbox: SpinBox = SpinBox.new()
	var reset_button: TextureButton = _base_reset_button.duplicate()

	title_hbox.name = "TitleHBox"
	spinbox.name = node_name

	label.text = label_text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spinbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	reset_button.visible = value != 0
	reset_button.pressed.connect(func() -> void:
			var fade_val: Vector2i = active_clip.effects.fade_visual if is_visual else active_clip.effects.fade_audio
			var new_fade: Vector2i = Vector2i(0, fade_val.y) if is_left else Vector2i(fade_val.x, 0)
			EffectsHandler.set_fade(active_clip, is_visual, new_fade)
			spinbox.set_value_no_signal(0)
			reset_button.visible = false)

	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.add_child(label)
	title_hbox.add_child(reset_button)

	var current_fade: Vector2i = active_clip.effects.fade_visual if is_visual else active_clip.effects.fade_audio
	var opposite_fade: int = current_fade.y if is_left else current_fade.x
	spinbox.min_value = 0
	spinbox.max_value = maxi(0, active_clip.duration - opposite_fade)
	spinbox.value = clampi(value, 0, int(spinbox.max_value))
	spinbox.value_changed.connect(_on_fade_value_changed.bind(is_visual, is_left, spinbox))

	hbox.add_child(title_hbox)
	hbox.add_child(spinbox)
	parent.add_child(hbox)


func _create_transition_style_ui(parent: Control, is_left: bool, transition: Effect) -> void:
	var hbox: HBoxContainer = HBoxContainer.new()
	var title_hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	var reset_button: TextureButton = _base_reset_button.duplicate()
	var option_button: OptionButton = OptionButton.new()

	label.text = "Style"
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	title_hbox.name = "TitleHBox"
	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.add_child(label)
	title_hbox.add_child(reset_button)

	var default_style_id: String = "fade"
	var current_style_id: String = transition.id if transition else default_style_id

	for transition_name: String in EffectsHandler.transitions:
		option_button.add_item(transition_name)
		if current_style_id == EffectsHandler.transitions[transition_name]:
			option_button.selected = option_button.item_count - 1
	option_button.item_selected.connect(_on_transition_style_item_selected.bind(option_button, is_left))

	reset_button.visible = current_style_id != default_style_id
	reset_button.pressed.connect(func() -> void:
			EffectsHandler.set_transition(active_clip, is_left, default_style_id))

	hbox.name = "StyleLeft" if is_left else "StyleRight"
	hbox.set_meta("style", current_style_id)
	hbox.add_child(title_hbox)
	hbox.add_child(option_button)
	parent.add_child(hbox)

	var smooth_hbox: HBoxContainer = HBoxContainer.new()
	smooth_hbox.name = "SmoothLeft" if is_left else "SmoothRight"

	var smooth_title_hbox: HBoxContainer = HBoxContainer.new()
	smooth_title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var smooth_label: Label = Label.new()
	smooth_label.text = "Smooth"
	smooth_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	smooth_title_hbox.add_child(smooth_label)

	var smooth_check: CheckButton = CheckButton.new()
	var is_smooth: bool = transition and (transition.keyframe_transitions.get("fade", {}) as Dictionary).get(0, 0) == 1
	smooth_check.set_pressed_no_signal(is_smooth)
	smooth_check.size_flags_horizontal = Control.SIZE_SHRINK_END
	smooth_check.toggled.connect(func(toggled: bool) -> void:
			EffectsHandler.set_transition_smoothing(active_clip, is_left, toggled))

	smooth_hbox.add_child(smooth_title_hbox)
	smooth_hbox.add_child(smooth_check)
	parent.add_child(smooth_hbox)


func _create_transition_param_ui(transition: Effect, param: EffectParam, is_left: bool) -> HBoxContainer:
	var param_hbox: HBoxContainer = HBoxContainer.new()
	var param_title: Label = Label.new()
	var update_call: Callable = func(val: Variant) -> void:
		EffectsHandler.update_transition_param(active_clip, is_left, param.id, val)

	var effect_ui: EffectUI = null
	if transition.custom_ui:
		for param_effect_ui: EffectUI in transition.custom_ui:
			if param_effect_ui.param_id == param.id:
				effect_ui = param_effect_ui
				break

	var param_settings: Control = create_param_control(param, update_call, effect_ui)
	param_title.text = param.nickname
	param_title.tooltip_text = param.tooltip
	param_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var param_reset_button: TextureButton = _base_reset_button.duplicate()
	var default_val: Variant = param.default_value
	param_reset_button.pressed.connect(func() -> void: update_call.call(default_val))

	var title_hbox: HBoxContainer = HBoxContainer.new()
	title_hbox.name = "TitleHBox"
	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.size_flags_stretch_ratio = 0.4
	title_hbox.visible = not effect_ui or effect_ui.show_label
	title_hbox.add_child(param_title)
	title_hbox.add_child(param_reset_button)

	param_hbox.name = ("LEFT_" if is_left else "RIGHT_") + param.id
	param_hbox.add_child(title_hbox)
	param_hbox.add_child(param_settings)

	var value: Variant = transition.get_value(param, 0)
	_set_param_settings_value(param_settings, value)
	param_reset_button.visible = not _is_same_value(value, default_val)
	return param_hbox


func _load_effects() -> void:
	# Clean UI.
	_drag_overlays.clear()
	for section: FoldableContainer in vbox_sections.get_children():
		for child: Node in section.get_children():
			section.remove_child(child)
			child.queue_free()

	var margin_visuals: MarginContainer = MarginContainer.new()
	var vbox_visuals: VBoxContainer = VBoxContainer.new()
	var overlay_visuals: Control = Control.new()
	overlay_visuals.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_visuals.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	overlay_visuals.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_drag_overlays.append(overlay_visuals)

	margin_visuals.add_child(vbox_visuals)
	margin_visuals.add_child(overlay_visuals)
	section_visuals.add_child(margin_visuals)

	var margin_audio: MarginContainer = MarginContainer.new()
	var vbox_audio: VBoxContainer = VBoxContainer.new()
	var overlay_audio: Control = Control.new()
	overlay_audio.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_audio.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	overlay_audio.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_drag_overlays.append(overlay_audio)

	margin_audio.add_child(vbox_audio)
	margin_audio.add_child(overlay_audio)
	section_audio.add_child(margin_audio)

	if active_clip and active_file and active_file.audio_streams.size() > 1:
		var hbox: HBoxContainer = HBoxContainer.new()
		var label: Label = Label.new()
		label.text = "Audio Track"
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var option_button: OptionButton = OptionButton.new()
		for i: int in active_file.audio_streams.size():
			option_button.add_item("Track %d" % (i + 1), active_file.audio_streams[i])
			var current_index: int = active_clip.effects.audio_stream_index
			if current_index == -1: current_index = active_file.audio_streams[0]
			if active_file.audio_streams[i] == current_index:
				option_button.selected = i

		option_button.item_selected.connect(func(index: int) -> void:
				UndoManager.create_action("Change audio track")
				UndoManager.add_do(
						ClipLogic._set_audio_stream.bind(
								active_clip.effects,
								option_button.get_item_id(index)))
				UndoManager.add_undo(
						ClipLogic._set_audio_stream.bind(
								active_clip.effects,
								active_clip.effects.audio_stream_index))
				UndoManager.commit_action())

		hbox.add_child(label)
		hbox.add_child(option_button)
		vbox_audio.add_child(hbox)
		vbox_audio.add_child(HSeparator.new())

	if section_transitions.get_child_count() != 0:
		var vbox: VBoxContainer = section_transitions.get_child(0)
		section_transitions.remove_child(vbox)
		vbox.queue_free()
	var vbox_transitions: VBoxContainer = VBoxContainer.new()
	section_transitions.add_child(vbox_transitions)

	overlay_visuals.set_drag_forwarding(Callable(),
			_can_drop_effect.bind(true, vbox_visuals), _drop_effect.bind(true, vbox_visuals))
	overlay_audio.set_drag_forwarding(Callable(),
			_can_drop_effect.bind(false, vbox_audio), _drop_effect.bind(false, vbox_audio))

	vbox_visuals.draw.connect(_draw_drop_indicator.bind(vbox_visuals))
	vbox_audio.draw.connect(_draw_drop_indicator.bind(vbox_audio))

	if !active_clip or !ClipLogic.has(active_clip.id):
		_update_ui_values()
		return

	# Creating/updating new UI.
	var clip_effects: ClipEffects = active_clip.effects
	if section_text.visible and active_clip.type == Type.TEXT: # Set text params.
		var text_effect: Effect = active_file.text_effect
		var ui: FoldableContainer = _create_effect_ui(text_effect, true, true)
		section_text.add_child(ui)

	if section_color.visible and active_clip.type == Type.COLOR:
		_create_color_ui(section_color)

	for index: int in clip_effects.video.size(): # Add visual effects.
		var effect: Effect = clip_effects.video[index]
		if effect.id == "scene_effect_params":
			section_module.add_child(_create_effect_ui(effect, true, true))
		else:
			vbox_visuals.add_child(_create_effect_ui(effect, true))

	for index: int in clip_effects.audio.size(): # Add audio effects.
		vbox_audio.add_child(_create_effect_ui(clip_effects.audio[index], false))

	_create_transitions_ui(vbox_transitions)
	section_transitions.visible = active_clip.type & Type.GROUP_VISUAL or active_clip.type & Type.GROUP_AUDIO
	_update_ui_values()


func _create_effect_ui(effect: Effect, is_visual: bool, is_file_effect: bool = false) -> FoldableContainer:
	# NOTE: We can add the position of the effect inside of the effect array
	# inside of the metadata and let the buttons check if they are at the top
	# or bottom to disable the correct buttons.
	var relative_frame_nr: int = clampi(
			EditorCore.frame_nr - active_clip.start, 0,
			maxi(0, active_clip.duration - 1))

	var container: FoldableContainer = FoldableContainer.new()
	container.title = effect.nickname if not (is_file_effect and effect.id == "text") else "Text Properties"
	container.tooltip_text = effect.tooltip
	container.theme_type_variation = "EffectContainer"

	if !is_file_effect:
		var button_visible: TextureButton = TextureButton.new()
		var button_preset: TextureButton = TextureButton.new()
		button_visible.name = "VisibleButton"
		if effect.is_enabled:
			button_visible.texture_normal = load(Library.ICON_VISIBLE)
		else:
			button_visible.texture_normal = load(Library.ICON_INVISIBLE)

		button_preset.texture_normal = load(Library.ICON_EFFECT_SETTINGS)
		button_preset.tooltip_text = tr("Presets & Options.")

		var button_keyframe_all: TextureButton = TextureButton.new()
		button_keyframe_all.name = "KeyframeAllButton"
		var default_transition: int = Settings.get_default_keyframe_type()
		button_keyframe_all.texture_normal = load(Library.ICON_EFFECTS_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECTS_KEYFRAME_EMPTY)
		button_keyframe_all.tooltip_text = tr("Keyframe all parameters.")

		var button_delete: TextureButton = TextureButton.new()
		button_delete.name = "DeleteButton"
		button_delete.texture_normal = load(Library.ICON_DELETE)
		button_delete.tooltip_text = tr("Delete effect")

		button_visible.pressed.connect(_on_switch_enabled.bind(effect, is_visual))
		button_preset.pressed.connect(func() -> void:
				_show_preset_popup(false, is_visual, effect, button_preset))
		button_keyframe_all.pressed.connect(_on_keyframe_all_pressed.bind(effect, is_visual))
		button_delete.pressed.connect(_on_remove_effect.bind(effect, is_visual))

		for button: TextureButton in [button_preset, button_visible, button_keyframe_all, button_delete]:
			button.ignore_texture_size = true
			button.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
			button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
			button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			button.focus_mode = Control.FOCUS_NONE
		container.add_title_bar_control(button_keyframe_all)
		container.add_title_bar_control(button_preset)
		container.add_title_bar_control(button_visible)
		container.add_title_bar_control(button_delete)
	else:
		var button_keyframe_all: TextureButton = TextureButton.new()
		button_keyframe_all.name = "KeyframeAllButton"
		var default_transition: int = Settings.get_default_keyframe_type()
		button_keyframe_all.texture_normal = load(Library.ICON_EFFECTS_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECTS_KEYFRAME_EMPTY)
		button_keyframe_all.tooltip_text = tr("Keyframe all parameters.")
		button_keyframe_all.ignore_texture_size = true
		button_keyframe_all.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
		button_keyframe_all.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		button_keyframe_all.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button_keyframe_all.focus_mode = Control.FOCUS_NONE
		button_keyframe_all.pressed.connect(_on_keyframe_all_pressed.bind(effect, is_visual))

		var button_reset: TextureButton = TextureButton.new()
		button_reset.texture_normal = load(Library.ICON_REFRESH)
		button_reset.ignore_texture_size = true
		button_reset.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
		button_reset.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		button_reset.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button_reset.focus_mode = Control.FOCUS_NONE
		button_reset.tooltip_text = tr("Reset to default.")
		if effect.id == "text":
			button_reset.pressed.connect(_on_reset_text_effect)
		elif effect.id == "scene_effect_params":
			button_reset.pressed.connect(_on_reset_scene_effect)

		container.add_title_bar_control(button_keyframe_all)
		container.add_title_bar_control(button_reset)

	var content_vbox: VBoxContainer = VBoxContainer.new()
	container.add_child(content_vbox)
	container.mouse_filter = Control.MOUSE_FILTER_PASS

	if not is_file_effect:
		var data: DragDataEffect = DragDataEffect.new()
		data.effect = effect
		data.is_visual = is_visual
		data.container = container
		data.content = content_vbox
		container.set_drag_forwarding(
				_get_drag_data_effect.bind(data), Callable(), Callable())

	container.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton:
				var event_mouse: InputEventMouseButton = event
				var container_mouse_pos: Vector2 = container.get_local_mouse_position()
				if event_mouse.button_index == MOUSE_BUTTON_LEFT:
					if container_mouse_pos.y < 30: # Title bar.
						if event_mouse.pressed:
							EffectsHandler.effect_selected.emit(effect)
							container.folded = !container.folded
						else:
							container.folded = !container.folded
					else: # Inside of effect container.
						if event_mouse.is_pressed():
							EffectsHandler.effect_selected.emit(effect))

	# Adding effect params.
	var keyframes_found: bool = false
	if effect.custom_ui.is_empty():
		for param: EffectParam in effect.params:
			var param_hbox: HBoxContainer = create_effect_param_hbox(param, effect, is_visual)
			if param.keyframeable:
				keyframes_found = true
			content_vbox.add_child(param_hbox)
	else:
		for effect_ui: EffectUI in effect.custom_ui:
			if effect_ui == null: continue
			if effect_ui.param_id != "":
				var param: EffectParam = _get_param_by_id(effect, effect_ui.param_id)
				if param == null:
					_error("Effect param not found: ", effect_ui.param_id)
					continue
				var param_hbox: HBoxContainer = create_effect_param_hbox(
						param, effect, is_visual, effect_ui)
				if param.keyframeable:
					keyframes_found = true
				content_vbox.add_child(param_hbox)
			elif effect_ui.custom_ui != null:
				var custom_scene: Node = effect_ui.custom_ui.instantiate()
				if custom_scene.has_method("setup"):
					custom_scene.call("setup", effect, active_clip, is_visual)
				content_vbox.add_child(custom_scene)

	if keyframes_found and effect.display_default_keyframe_bar:
		var track_hbox: HBoxContainer = HBoxContainer.new()
		var track_scroll: ScrollContainer = ScrollContainer.new()
		var track: KeyframeTrack = KeyframeTrack.new()
		track_hbox.name = "TrackHBox"
		track_scroll.name = "TrackScroll"

		var prev_button: TextureButton = TextureButton.new()
		prev_button.texture_normal = load(Library.ICON_PREV_KEYFRAME)
		prev_button.ignore_texture_size = true
		prev_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		prev_button.custom_minimum_size = Vector2(10, 10)
		prev_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		prev_button.focus_mode = Control.FOCUS_NONE
		prev_button.tooltip_text = tr("Previous keyframe.")
		prev_button.pressed.connect(_jump_prev_keyframe_all.bind(effect))

		var next_button: TextureButton = TextureButton.new()
		next_button.texture_normal = load(Library.ICON_NEXT_KEYFRAME)
		next_button.ignore_texture_size = true
		next_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		next_button.custom_minimum_size = Vector2(10, 10)
		next_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		next_button.focus_mode = Control.FOCUS_NONE
		next_button.tooltip_text = tr("Next keyframe.")
		next_button.pressed.connect(_jump_next_keyframe_all.bind(effect))

		track_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		track_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		track_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		track_scroll.custom_minimum_size.y = 28

		track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		track.size_flags_vertical = Control.SIZE_EXPAND_FILL
		track.setup(effect, active_clip.duration, relative_frame_nr)

		track.keyframe_added_effect.connect(_on_keyframe_added_effect_ui.bind(effect, is_visual))
		track.keyframe_moved_effect.connect(_on_keyframe_moved_effect_ui.bind(effect, is_visual))
		track.keyframe_deleted_effect.connect(_on_keyframe_deleted_effect_ui.bind(effect, is_visual))
		track.keyframe_dragged_to.connect(_on_keyframe_dragged_to_effect_ui)

		track_scroll.add_child(track)
		track_hbox.add_child(prev_button)
		track_hbox.add_child(track_scroll)
		track_hbox.add_child(next_button)

		content_vbox.add_child(HSeparator.new())
		content_vbox.add_child(track_hbox)
	return container


func _get_param_by_id(effect: Effect, param_id: String) -> EffectParam:
	for param: EffectParam in effect.params:
		if param.id == param_id:
			return param
	return null


func _on_reset_text_effect() -> void:
	var text_effect: Effect = active_file.text_effect
	var old_keyframes: Dictionary = Effect.duplicate_keyframes(text_effect.keyframes)

	UndoManager.create_action("Reset text effect")
	UndoManager.add_do(_reset_text_effect)
	UndoManager.add_undo(_restore_text_effect_keyframes.bind(old_keyframes))
	UndoManager.commit_action()


func _reset_text_effect() -> void:
	var text_effect: Effect = active_file.text_effect
	text_effect.keyframes.clear()
	text_effect.set_default_keyframe()
	Project.unsaved_changes = true
	ClipLogic.updated.emit()
	EffectsHandler.effects_updated.emit()


func _restore_text_effect_keyframes(old_keyframes: Dictionary) -> void:
	var text_effect: Effect = active_file.text_effect
	text_effect.keyframes = Effect.duplicate_keyframes(old_keyframes)
	text_effect._cache_dirty = true
	Project.unsaved_changes = true
	ClipLogic.updated.emit()
	EffectsHandler.effects_updated.emit()


func _on_reset_scene_effect() -> void:
	if active_clip:
		var scene_effect: Effect = null
		for i: int in active_clip.effects.video.size():
			if active_clip.effects.video[i].id == "scene_effect_params":
				scene_effect = active_clip.effects.video[i]
				break
		if scene_effect:
			_on_reset_effect(scene_effect, true)


func _on_keyframe_all_pressed(effect: Effect, is_visual: bool) -> void:
	var relative_frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var transition_type: int = Settings.get_default_keyframe_type()
	var has_keyframeable: bool = false
	var all_keyframed: bool = true
	if Input.is_key_pressed(KEY_SHIFT):
		transition_type = 1 if transition_type == 0 else 0

	for param: EffectParam in effect.params:
		if param.keyframeable:
			has_keyframeable = true
			if not (effect.keyframes.get(param.id, {}) as Dictionary).has(relative_frame_nr):
				all_keyframed = false
				break
	if not has_keyframeable:
		return

	UndoManager.create_action("Keyframe all parameters")

	var index: int = _get_effect_index(effect, is_visual)
	for param: EffectParam in effect.params:
		if !param.keyframeable:
			continue

		var param_id: String = param.id
		var param_keyframes: Dictionary = effect.keyframes.get(param_id, {})
		if all_keyframed:
			if relative_frame_nr != 0 and param_keyframes.has(relative_frame_nr):
				var old_value: Variant = param_keyframes[relative_frame_nr]
				var old_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(relative_frame_nr, 0)
				UndoManager.add_do(EffectsHandler._remove_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr))
				UndoManager.add_undo(EffectsHandler._set_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr, old_value, old_transition))
		else:
			if not param_keyframes.has(relative_frame_nr):
				var value: Variant = _get_current_ui_value_for_param(effect, param_id, relative_frame_nr)
				UndoManager.add_do(EffectsHandler._set_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr, value, transition_type))
				UndoManager.add_undo(EffectsHandler._remove_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr))
	UndoManager.commit_action()


func _on_keyframe_added_effect_ui(frame: int, effect: Effect, is_visual: bool) -> void:
	if EditorCore.is_playing:
		EditorCore.is_playing = false
	EditorCore.set_frame(active_clip.start + frame)

	var transition_type: int = Settings.get_default_keyframe_type()
	if Input.is_key_pressed(KEY_SHIFT):
		transition_type = 1 if transition_type == 0 else 0

	var effect_index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.add_effect_keyframe_at_frame(active_clip, effect_index, is_visual, frame, transition_type)
	_update_ui_values()


func _on_keyframe_moved_effect_ui(old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool, effect: Effect, is_visual: bool) -> void:
	var effect_index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.move_effect_keyframe_at_frame(
			active_clip, effect_index, is_visual, old_frame, new_frame, preserve_existing, is_copy)
	_update_ui_values()


func _on_keyframe_deleted_effect_ui(frame: int, effect: Effect, is_visual: bool) -> void:
	var effect_index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.remove_effect_keyframe_at_frame(active_clip, effect_index, is_visual, frame)
	_update_ui_values()


func _on_keyframe_dragged_to_effect_ui(relative_frame: int) -> void:
	EditorCore.scrub_to_frame(active_clip.start + relative_frame)


func create_effect_param_hbox(param: EffectParam, effect: Effect, is_visual: bool, effect_ui: EffectUI = null) -> HBoxContainer:
	var param_hbox: HBoxContainer = HBoxContainer.new()
	var param_id: String = param.id
	param_hbox.name = "HBOX_" + param_id

	var param_title: Label = Label.new()
	var update_call: Callable = _effect_param_update_call.bind(effect, is_visual, param_id)
	var param_settings: Control = create_param_control(param, update_call, effect_ui)

	param_title.text = param.nickname.replace("param_", "").capitalize()
	param_title.tooltip_text = param.tooltip
	param_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	param_title.clip_text = true
	param_settings.name = "PARAM_" + param_id

	var param_reset_button: TextureButton = _base_reset_button.duplicate()
	param_reset_button.pressed.connect(
			_effect_param_update_call.bind(param.default_value, effect, is_visual, param_id))

	var title_hbox: HBoxContainer = HBoxContainer.new()
	title_hbox.visible = effect_ui.show_label if effect_ui else true
	title_hbox.add_child(param_title)
	title_hbox.add_child(param_reset_button)
	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.size_flags_stretch_ratio = 0.4

	param_hbox.add_child(title_hbox)
	param_hbox.add_child(param_settings)

	if param.keyframeable:
		var param_prev_button: TextureButton = TextureButton.new()
		param_prev_button.name = "PREV_KEYFRAME_" + param_id
		param_prev_button.texture_normal = load(Library.ICON_PREV_KEYFRAME)
		param_prev_button.ignore_texture_size = true
		param_prev_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		param_prev_button.custom_minimum_size.x = 8
		param_prev_button.focus_mode = Control.FOCUS_NONE

		param_prev_button.pressed.connect(_jump_prev_keyframe.bind(effect, param_id))

		var param_keyframe_button: TextureButton = TextureButton.new()
		param_keyframe_button.name = "KEYFRAME_" + param_id
		var default_transition: int = Settings.get_default_keyframe_type()
		param_keyframe_button.texture_normal = load(Library.ICON_EFFECT_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECT_KEYFRAME_EMPTY)
		param_keyframe_button.ignore_texture_size = true
		param_keyframe_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		param_keyframe_button.custom_minimum_size.x = 14
		param_keyframe_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		param_keyframe_button.focus_mode = Control.FOCUS_NONE

		param_keyframe_button.pressed.connect(_keyframe_button_pressed.bind(
				effect, is_visual, param_id))

		var param_next_button: TextureButton = TextureButton.new()
		param_next_button.name = "NEXT_KEYFRAME_" + param_id
		param_next_button.texture_normal = load(Library.ICON_NEXT_KEYFRAME)
		param_next_button.ignore_texture_size = true
		param_next_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
		param_next_button.custom_minimum_size.x = 8
		param_next_button.focus_mode = Control.FOCUS_NONE
		param_next_button.pressed.connect(_jump_next_keyframe.bind(effect, param_id))

		param_hbox.add_child(param_prev_button)
		param_hbox.add_child(param_keyframe_button)
		param_hbox.add_child(param_next_button)
	return param_hbox


func create_param_control(param: EffectParam, update_call: Callable, effect_ui: EffectUI = null) -> Control:
	var value: Variant = param.default_value
	if value == null:
		_error("Value is null! %s" % param)
		value = 0

	if effect_ui and effect_ui.custom_ui != null:
		var custom_node: Control = effect_ui.custom_ui.instantiate()
		if custom_node.has_method("setup"):
			custom_node.call("setup", param, update_call, value)
		return custom_node

	match typeof(value):
		TYPE_STRING:
			if param.id == "font":
				var option_button: OptionButton = OptionButton.new()
				option_button.add_item("Default")
				option_button.set_item_metadata(0, "")
				var fonts: Array = Array(Settings.available_system_fonts)
				fonts.sort()
				for i: int in fonts.size():
					option_button.add_item(fonts[i] as String)
					option_button.set_item_metadata(i + 1, fonts[i])

				option_button.item_selected.connect(func(id: int) -> void:
						update_call.call(option_button.get_item_metadata(id)))
				option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				return option_button

			if effect_ui and effect_ui.is_multiline:
				var text_edit: TextEdit = TextEdit.new()
				text_edit.placeholder_text = "Text ..."
				text_edit.text_changed.connect(func() -> void: update_call.call(text_edit.text))
				text_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				text_edit.custom_minimum_size.y = 80
				text_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
				return text_edit
			else:
				var line_edit: LineEdit = LineEdit.new()
				line_edit.text_changed.connect(update_call)
				line_edit.text_submitted.connect((func() -> void: line_edit.release_focus()).unbind(1))
				line_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				return line_edit
		TYPE_BOOL:
			var check_button: CheckButton = CheckButton.new()
			check_button.toggled.connect(update_call)
			check_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			return check_button
		TYPE_INT, TYPE_FLOAT:
			var horizontal: bool = param.id == "text_h_align"
			if horizontal or param.id == "text_v_align" or param.id == "mode" or param.id == "font_weight":
				var option_button: OptionButton = OptionButton.new()
				if horizontal:
					option_button.add_item("Left", HORIZONTAL_ALIGNMENT_LEFT)
					option_button.add_item("Center", HORIZONTAL_ALIGNMENT_CENTER)
					option_button.add_item("Right", HORIZONTAL_ALIGNMENT_RIGHT)
				elif param.id == "text_v_align": # Vertical.
					option_button.add_item("Top", VERTICAL_ALIGNMENT_TOP)
					option_button.add_item("Center", VERTICAL_ALIGNMENT_CENTER)
					option_button.add_item("Bottom", VERTICAL_ALIGNMENT_BOTTOM)
				elif param.id == "mode": # Blend modes.
					option_button.add_item("Mix (Normal)", 0)
					option_button.add_item("Add", 1)
					option_button.add_item("Subtract", 2)
					option_button.add_item("Multiply", 3)
					option_button.add_item("Premultiplied Alpha", 4)
				elif param.id == "font_weight":
					option_button.add_item("Thin", 100)
					option_button.add_item("Extra Light", 200)
					option_button.add_item("Light", 300)
					option_button.add_item("Regular", 400)
					option_button.add_item("Medium", 500)
					option_button.add_item("Semi Bold", 600)
					option_button.add_item("Bold", 700)
					option_button.add_item("Extra Bold", 800)
					option_button.add_item("Black", 900)

				for i: int in option_button.item_count:
					option_button.set_item_metadata(i, option_button.get_item_id(i))

				option_button.item_selected.connect(func(index: int) -> void:
						update_call.call(option_button.get_item_id(index)))
				option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				return option_button

			var spinbox: SpinBox = SpinBox.new()
			spinbox.min_value = param.min_value if param.min_value != null else MIN_VALUE
			spinbox.max_value = param.max_value if param.max_value != null else MAX_VALUE
			spinbox.step = param.step if param.step > 0.0 else (0.01 if typeof(value) == TYPE_FLOAT else 1.0)
			spinbox.allow_lesser = param.min_value == null
			spinbox.allow_greater = param.max_value == null
			spinbox.custom_arrow_step = spinbox.step

			var scroll_handler: Callable = func(event: InputEvent) -> void:
					if event is InputEventMouseButton:
						var mouse_event: InputEventMouseButton = event
						if !mouse_event.pressed:
							return
						elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP:
							spinbox.value += spinbox.step
							spinbox.accept_event()
						elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
							spinbox.value -= spinbox.step
							spinbox.accept_event()

			spinbox.gui_input.connect(scroll_handler)
			spinbox.get_line_edit().gui_input.connect(scroll_handler)

			if param.has_slider:
				var hbox: HBoxContainer = HBoxContainer.new()
				var slider: HSlider = HSlider.new()
				slider.name = "Slider"
				spinbox.name = "SpinBox"
				slider.min_value = param.min_value if param.min_value != null else 0.0
				slider.max_value = param.max_value if param.max_value != null else 100.0
				slider.step = spinbox.step
				slider.scrollable = false
				slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER

				slider.gui_input.connect(func(event: InputEvent) -> void:
						if event is InputEventMouseButton:
							var mouse_event: InputEventMouseButton = event
							if mouse_event.button_index not in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
								return
							if mouse_event.pressed:
								slider.value += slider.step if mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP else -slider.step
							slider.accept_event())

				var slider_range: float = slider.max_value - slider.min_value
				if slider.step > 0.0 and (slider_range / slider.step) <= 20.0:
					slider.tick_count = int(slider_range / slider.step) + 1
				else:
					slider.tick_count = 13
				slider.ticks_on_borders = true

				slider.value_changed.connect(func(val: float) -> void:
						spinbox.set_value_no_signal(val)
						update_call.call(val))

				spinbox.value_changed.connect(func(val: float) -> void:
						if spinbox.get_line_edit().has_focus():
							spinbox.get_line_edit().release_focus()
						slider.set_value_no_signal(val)
						update_call.call(val))

				hbox.add_child(slider)
				hbox.add_child(spinbox)
				hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				return hbox
			else:
				spinbox.value_changed.connect(func(val: float) -> void:
						if spinbox.get_line_edit().has_focus():
							spinbox.get_line_edit().release_focus()
						update_call.call(val))
				spinbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				return spinbox
		TYPE_VECTOR2, TYPE_VECTOR2I:
			var hbox: HBoxContainer = HBoxContainer.new()
			var spinbox_x: SpinBox = SpinBox.new()
			var spinbox_y: SpinBox = SpinBox.new()
			spinbox_x.name = "SpinBoxX"
			spinbox_y.name = "SpinBoxY"

			# X
			spinbox_x.min_value = param.min_value.x if param.min_value != null else MIN_VALUE
			spinbox_x.max_value = param.max_value.x if param.max_value != null else MAX_VALUE
			spinbox_x.step = param.step if param.step > 0.0 else (0.01 if typeof(value) == TYPE_VECTOR2 else 1.0)
			spinbox_x.allow_lesser = param.min_value == null
			spinbox_x.allow_greater = param.max_value == null
			spinbox_x.custom_arrow_step = spinbox_x.step
			spinbox_x.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			if param.is_linkable and param.is_linked:
				spinbox_x.prefix = ""
			else:
				spinbox_x.prefix = "X:"

			spinbox_x.value_changed.connect(func(new_value: float) -> void:
					if spinbox_x.get_line_edit().has_focus():
						spinbox_x.get_line_edit().release_focus()
					if param.is_linkable and param.is_linked:
						spinbox_y.set_value_no_signal(new_value)
					var vector_val: Variant = Vector2(new_value, spinbox_y.value)
					if typeof(value) == TYPE_VECTOR2I:
						vector_val = Vector2i(vector_val as Vector2)
					update_call.call(vector_val))

			var scroll_handler_x: Callable = func(event: InputEvent) -> void:
					if event is InputEventMouseButton:
						var mouse_event: InputEventMouseButton = event
						if !mouse_event.pressed:
							return
						if mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP:
							spinbox_x.value += spinbox_x.step
							spinbox_x.accept_event()
						elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
							spinbox_x.value -= spinbox_x.step
							spinbox_x.accept_event()

			spinbox_x.gui_input.connect(scroll_handler_x)
			spinbox_x.get_line_edit().gui_input.connect(scroll_handler_x)

			# Y
			spinbox_y.min_value = param.min_value.y if param.min_value != null else MIN_VALUE
			spinbox_y.max_value = param.max_value.y if param.max_value != null else MAX_VALUE
			spinbox_y.step = param.step if param.step > 0.0 else (0.01 if typeof(value) == TYPE_VECTOR2 else 1.0)
			spinbox_y.allow_lesser = param.min_value == null
			spinbox_y.allow_greater = param.max_value == null
			spinbox_y.custom_arrow_step = spinbox_y.step
			spinbox_y.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			spinbox_y.value_changed.connect(func(new_value: float) -> void:
					if spinbox_y.get_line_edit().has_focus():
						spinbox_y.get_line_edit().release_focus()
					if param.is_linkable and param.is_linked:
						spinbox_x.set_value_no_signal(new_value)
					var vector_val: Variant = Vector2(spinbox_x.value, new_value)
					if typeof(value) == TYPE_VECTOR2I:
						vector_val = Vector2i(vector_val as Vector2)
					update_call.call(vector_val))

			var scroll_handler_y: Callable = func(event: InputEvent) -> void:
					if event is InputEventMouseButton:
						var mouse_event: InputEventMouseButton = event
						if !mouse_event.pressed:
							return
						if mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP:
							spinbox_y.value += spinbox_y.step
							spinbox_y.accept_event()
						elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
							spinbox_y.value -= spinbox_y.step
							spinbox_y.accept_event()
			spinbox_y.gui_input.connect(scroll_handler_y)
			spinbox_y.get_line_edit().gui_input.connect(scroll_handler_y)

			hbox.add_child(spinbox_x)

			if param.is_linkable:
				var link_button: TextureButton = TextureButton.new()
				link_button.texture_normal = load(Library.ICON_LINK)
				link_button.toggle_mode = true
				link_button.button_pressed = param.is_linked
				link_button.modulate = Color(1, 1, 1, 1) if link_button.button_pressed else Color(1, 1, 1, 0.5)
				link_button.ignore_texture_size = true
				link_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
				link_button.custom_minimum_size = Vector2(14, 14)
				link_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
				link_button.focus_mode = Control.FOCUS_NONE
				link_button.tooltip_text = "Link X and Y."

				link_button.toggled.connect(func(toggled: bool) -> void:
						param.is_linked = toggled
						link_button.modulate = Color(1, 1, 1, 1) if toggled else Color(1, 1, 1, 0.5)
						spinbox_y.visible = not toggled
						spinbox_x.prefix = "" if toggled else "X:" # NO_TRANSLATE
						if toggled:
							spinbox_y.set_value_no_signal(spinbox_x.value)
							spinbox_y.value_changed.emit(spinbox_x.value)
						else:
							EffectsHandler.effects_updated.emit())
				hbox.add_child(link_button)

			hbox.add_child(spinbox_y)
			spinbox_y.visible = not param.is_linked
			spinbox_y.prefix = "Y:" # NO_TRANSLATE
			hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			return hbox
		TYPE_COLOR:
			var color_picker: ColorPickerButton = ColorPickerButton.new()
			color_picker.custom_minimum_size.x = 40
			color_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL

			color_picker.color_changed.connect(update_call)
			return color_picker
	return Control.new() # Fallback.


func _get_effect_index(effect: Effect, is_visual: bool) -> int:
	if is_visual:
		return active_clip.effects.video.find(effect)
	return active_clip.effects.audio.find(effect)


func _get_current_ui_value_for_param(effect: Effect, param_id: String, relative_frame_nr: int) -> Variant:
	for param: EffectParam in effect.params:
		if param.id == param_id:
			return effect.get_value(param, relative_frame_nr)
	return null


func _on_remove_effect(effect: Effect, is_visual: bool) -> void:
	var index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.remove_effect(active_clip, index, is_visual)


func _on_reset_effect(effect: Effect, is_visual: bool) -> void:
	var index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.reset_effect(active_clip, index, is_visual)


func _update_ui_values() -> void:
	if !active_clip or !ClipLogic.has(active_clip.id):
		active_clip = null
		return

	if clip_enable_visuals_button.button_pressed != active_clip.effects.is_showing:
		clip_enable_visuals_button.set_pressed_no_signal(active_clip.effects.is_showing)
		section_visuals.folded = !active_clip.effects.is_showing
	if clip_enable_audio_button.button_pressed != !active_clip.effects.is_muted:
		clip_enable_audio_button.set_pressed_no_signal(!active_clip.effects.is_muted)
		section_audio.folded = active_clip.effects.is_muted

	var frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	if section_text.visible and section_text.get_child_count() > 0:
		var text_effect: Effect = active_file.text_effect
		var ui_container: FoldableContainer = section_text.get_child(0) as FoldableContainer
		if ui_container and ui_container.get_child_count() > 0:
			_update_ui_values_for_container(text_effect, ui_container.get_child(0) as VBoxContainer, frame_nr)

	if section_color.visible and section_color.get_child_count() > 0:
		var color_value: Color = _get_active_color()
		var color_picker: ColorPickerButton = section_color.find_child("ColorPicker", true, false) as ColorPickerButton
		if color_picker and not color_picker.color.is_equal_approx(color_value):
			color_picker.color = color_value
		var reset_button: Control = section_color.find_child("ResetButton", true, false) as Control
		if reset_button:
			reset_button.visible = not color_value.is_equal_approx(Color.WHITE)

	for i: int in active_clip.effects.video.size():
		_update_ui_values_effect(active_clip.effects.video, i, frame_nr)

	for i: int in active_clip.effects.audio.size():
		_update_ui_values_effect(active_clip.effects.audio, i, frame_nr)

	if !section_transitions.visible or section_transitions.get_child_count() <= 0:
		return

	var transition_vbox: VBoxContainer = section_transitions.get_child(0)
	for is_left: bool in [true, false]:
		var style_hbox: HBoxContainer = transition_vbox.get_node_or_null(
				"StyleLeft" if is_left else "StyleRight") as HBoxContainer
		if style_hbox:
			var current_ui_id: String = style_hbox.get_meta("style", "")
			var transition: Effect = active_clip.effects.transition_left if is_left else active_clip.effects.transition_right
			var real_id: String = transition.id if transition else "fade"
			if current_ui_id != real_id:
				for child: Control in transition_vbox.get_children():
					transition_vbox.remove_child(child)
					child.queue_free()
				_create_transitions_ui(transition_vbox)
				return

	for fade_data: Array in [
			[ "FadeVisualIn",  active_clip.effects.fade_visual.x, active_clip.effects.fade_visual.y ],
			[ "FadeVisualOut", active_clip.effects.fade_visual.y, active_clip.effects.fade_visual.x ],
			[ "FadeAudioIn",   active_clip.effects.fade_audio.x,  active_clip.effects.fade_audio.y  ],
			[ "FadeAudioOut",  active_clip.effects.fade_audio.y,  active_clip.effects.fade_audio.x  ]]:
		var spinbox: SpinBox = transition_vbox.find_child(fade_data[0] as String, true, false) as SpinBox
		if spinbox:
			var value: int = fade_data[1] as int
			var opposite_fade: int = fade_data[2] as int
			spinbox.max_value = maxi(0, active_clip.duration - opposite_fade)
			spinbox.set_value_no_signal(value)
			if spinbox.get_parent().has_node("TitleHBox/ResetButton"):
				(spinbox.get_parent().get_node("TitleHBox/ResetButton") as Control).visible = (value != 0)

	_update_transition_ui_values(transition_vbox, active_clip.effects.transition_left, true)
	_update_transition_ui_values(transition_vbox, active_clip.effects.transition_right, false)


func _update_transition_ui_values(transition_vbox: VBoxContainer, transition: Effect, is_left: bool) -> void:
	if !transition: return
	var style_hbox: HBoxContainer = transition_vbox.get_node_or_null("StyleLeft" if is_left else "StyleRight")
	if style_hbox:
		var reset_button: TextureButton = style_hbox.get_node_or_null("TitleHBox/ResetButton")
		if reset_button:
			reset_button.visible = transition.id != "fade"

	var smooth_hbox: HBoxContainer = transition_vbox.get_node_or_null("SmoothLeft" if is_left else "SmoothRight")
	if smooth_hbox:
		var check: CheckButton = smooth_hbox.get_child(1) as CheckButton
		if check:
			var is_smooth: bool = (transition.keyframe_transitions.get("fade", {}) as Dictionary).get(0, 0) == 1
			check.set_pressed_no_signal(is_smooth)

	for param: EffectParam in transition.params:
		var hbox: HBoxContainer = transition_vbox.get_node_or_null(
				NodePath(("LEFT_" if is_left else "RIGHT_") + param.id)) as HBoxContainer
		if hbox and hbox.get_child_count() > 1:
			var val: Variant = transition.get_value(param, 0)
			_set_param_settings_value(hbox.get_child(1) as Control, val)
			var reset_button: TextureButton = hbox.get_node_or_null("TitleHBox/ResetButton")
			if reset_button:
				reset_button.visible = not _is_same_value(val, param.default_value)


func _update_ui_values_for_container(effect: Effect, content_vbox: VBoxContainer, frame_nr: int) -> void:
	var keyframes_found: bool = false
	var container: FoldableContainer = content_vbox.get_parent()
	var keyframe_all_button: TextureButton = container.find_child("KeyframeAllButton", true, false)
	if keyframe_all_button:
		var all_keyframed: bool = true
		var has_keyframeable: bool = false
		var all_smooth: bool = true
		for param: EffectParam in effect.params:
			if param.keyframeable:
				has_keyframeable = true
				var effect_keyframes: Dictionary = effect.keyframes.get(param.id, {})
				if !effect_keyframes.has(frame_nr):
					all_keyframed = false
				else:
					var transition_type: int = (effect.keyframe_transitions.get(param.id, {}) as Dictionary).get(frame_nr, 0)
					if transition_type != 1:
						all_smooth = false
		if has_keyframeable:
			keyframe_all_button.visible = true
			if all_keyframed:
				keyframe_all_button.texture_normal = load(Library.ICON_EFFECTS_KEYFRAME_SMOOTH if all_smooth else Library.ICON_EFFECTS_KEYFRAME)
			else:
				var default_transition: int = Settings.get_default_keyframe_type()
				keyframe_all_button.texture_normal = load(Library.ICON_EFFECTS_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECTS_KEYFRAME_EMPTY)
		else:
			keyframe_all_button.visible = false

	for param: EffectParam in effect.params:
		var param_id: String = param.id
		var param_hbox: HBoxContainer = content_vbox.get_node_or_null("HBOX_" + param_id)
		if !param_hbox:
			continue

		var reset_button: TextureButton = param_hbox.get_child(0).get_child(1)
		var param_settings: Control = param_hbox.get_node("PARAM_" + param_id)
		var value: Variant = effect.get_value(param, frame_nr)
		_set_param_settings_value(param_settings, value)

		reset_button.visible = not _is_same_value(value, param.default_value)

		if param.keyframeable:
			var keyframe_button: TextureButton = param_hbox.get_node_or_null("KEYFRAME_" + param_id)
			keyframe_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			if keyframe_button:
				var effect_keyframes: Dictionary = effect.keyframes[param_id]
				if effect_keyframes.has(frame_nr):
					var transition_type: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(frame_nr, 0)
					keyframe_button.texture_normal = load(Library.ICON_EFFECT_KEYFRAME_SMOOTH if transition_type == 1 else Library.ICON_EFFECT_KEYFRAME)
				else:
					var default_transition: int = Settings.get_default_keyframe_type()
					keyframe_button.texture_normal = load(Library.ICON_EFFECT_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECT_KEYFRAME_EMPTY)
			keyframes_found = true

	if keyframes_found and effect.display_default_keyframe_bar:
		var track_hbox: HBoxContainer = content_vbox.get_node_or_null("TrackHBox")
		if track_hbox:
			var track_scroll: ScrollContainer = track_hbox.get_node("TrackScroll")
			var track: KeyframeTrack = track_scroll.get_child(0)
			track.current_relative_frame = frame_nr
			track.clip_duration = active_clip.duration
			track.queue_redraw()


func _update_ui_values_effect(effects: Array, index: int, frame_nr: int) -> void:
	var effect: Effect = effects[index]
	var section: Control
	var child_offset: int = 0
	if effects == active_clip.effects.video:
		if effect.id == "scene_effect_params":
			section = section_module
			child_offset = -index
		else:
			section = section_visuals
			for i: int in range(0, index):
				if effects[i].id == "scene_effect_params":
					child_offset -= 1
	else:
		section = section_audio
		if active_file and active_file.audio_streams.size() > 1:
			child_offset = 2

	var effect_container: FoldableContainer
	if effect.id == "scene_effect_params":
		if section.get_child_count() > index + child_offset:
			effect_container = section.get_child(index + child_offset)
	else:
		if section.get_child_count() > 0 and section.get_child(0).get_child_count() > 0:
			var container: Control = section.get_child(0).get_child(0)
			if container.get_child_count() > index + child_offset:
				effect_container = container.get_child(index + child_offset)

	if !effect_container:
		return

	var content_vbox: VBoxContainer = effect_container.get_child(0)
	if !effect.is_enabled:
		effect_container.folded = true

	_update_ui_values_for_container(effect, content_vbox, frame_nr)


func _is_same_value(value_a: Variant, value_b: Variant) -> bool:
	if typeof(value_a) in [TYPE_FLOAT, TYPE_INT] and typeof(value_b) in [TYPE_FLOAT, TYPE_INT]:
		return is_equal_approx(value_a as float, value_b as float)
	elif typeof(value_a) in [TYPE_VECTOR2, TYPE_VECTOR2I] and typeof(value_b) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		return (value_a as Vector2).is_equal_approx(value_b as Vector2)
	elif value_a is Color and value_b is Color:
		return (value_a as Color).is_equal_approx(value_b as Color)
	return value_a == value_b


func _set_param_settings_value(param_settings: Control, value: Variant) -> void:
	if param_settings.has_method("set_value"):
		param_settings.call("set_value", value)
		return
	elif param_settings is LineEdit:
		var line_edit: LineEdit = param_settings
		if line_edit.text != str(value):
			line_edit.text = str(value)
	elif param_settings is TextEdit:
		var text_edit: TextEdit = param_settings
		if text_edit.text != str(value):
			text_edit.text = str(value)
	elif param_settings is OptionButton:
		var option_button: OptionButton = param_settings
		for i: int in option_button.item_count:
			if option_button.get_item_metadata(i) == value:
				option_button.selected = i
				break
	elif param_settings is SpinBox:
		var spinbox: SpinBox = param_settings
		spinbox.set_value_no_signal(value as float)
	elif param_settings is CheckButton:
		var check_button: CheckButton = param_settings
		check_button.set_pressed_no_signal(value as bool)
	elif param_settings is HBoxContainer:
		if typeof(value) == TYPE_VECTOR2 or typeof(value) == TYPE_VECTOR2I:
			var spinbox_x: SpinBox = param_settings.get_node("SpinBoxX")
			var spinbox_y: SpinBox = param_settings.get_node("SpinBoxY")
			spinbox_x.set_value_no_signal(value.x as float)
			spinbox_y.set_value_no_signal(value.y as float)
		elif param_settings.has_node("Slider") and param_settings.has_node("SpinBox"):
			var slider: HSlider = param_settings.get_node("Slider")
			var spinbox: SpinBox = param_settings.get_node("SpinBox")
			slider.set_value_no_signal(value as float)
			spinbox.set_value_no_signal(value as float)
	elif param_settings is ColorPickerButton:
		var color_picker: ColorPickerButton = param_settings
		color_picker.color = value
	else:
		_error("Invalid param settings control! %s - %s" % [param_settings, typeof(param_settings)])


func _on_switch_enabled(effect: Effect, is_visual: bool) -> void:
	var index: int = _get_effect_index(effect, is_visual)
	EffectsHandler.switch_enabled(active_clip, index, is_visual)
	var section: FoldableContainer = section_visuals if is_visual else section_audio
	var child_offset: int = 0
	if !is_visual and active_file and active_file.audio_streams.size() > 1:
		child_offset = 2

	var container: Control = section.get_child(0).get_child(0)
	if container.get_child_count() <= index + child_offset:
		return

	var effect_container: FoldableContainer = container.get_child(index + child_offset)
	var visible_button: TextureButton = effect_container.find_child("VisibleButton", true, false)
	var is_enabled: bool

	if is_visual:
		effect_container.folded = !active_clip.effects.video[index].is_enabled
	else:
		effect_container.folded = !active_clip.effects.audio[index].is_enabled

	if effect_container.folded:
		visible_button.texture_normal = load(Library.ICON_INVISIBLE)
	else:
		visible_button.texture_normal = load(Library.ICON_VISIBLE)


## Type: 0 = All, 1 = Visuals, 2 = Audio
func _get_add_effects_button(type: int) -> TextureButton:
	var texture_button: TextureButton = TextureButton.new()
	texture_button.texture_normal = load(Library.ICON_ADD)
	texture_button.tooltip_text = tr("Add effects.")
	texture_button.ignore_texture_size = true
	texture_button.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
	texture_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	texture_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	texture_button.focus_mode = Control.FOCUS_NONE

	texture_button.pressed.connect(_open_add_effects_popup.bind(type, true))
	return texture_button


## Type: 0 = All, 1 = Visuals, 2 = Audio.
## From_add_button is to avoid adding effects to all clips when using Ctrl+A.
func _open_add_effects_popup(type: int, from_add_button: bool) -> void:
	if active_clip:
		var popup: Control = PopupManager.get_popup(PopupManager.ADD_EFFECTS)
		var pass_clips: Array[ClipData] = []
		if from_add_button:
			pass_clips.append(active_clip)
		else:
			pass_clips.assign(ClipLogic.active_clips)
		popup.call("load_effects", type, pass_clips)


func _effect_param_update_call(value: Variant, effect: Effect, is_visual: bool, param_id: String) -> void:
	EffectsHandler.effect_selected.emit(effect)
	if active_file and active_file.text_effect == effect:
		var param_obj: EffectParam = _get_param_by_id(effect, param_id)
		var old_value: Variant = (effect.keyframes[param_id] as Dictionary).get(0, param_obj.default_value)
		FileLogic.update_text_param(active_file, param_id, value, old_value)
	else:
		EffectsHandler.update_param(
				active_clip, _get_effect_index(effect, is_visual), is_visual, param_id, value, false)


func _jump_prev_keyframe(effect: Effect, param_id: String) -> void:
	if not effect.keyframes.has(param_id):
		EditorCore.set_frame(active_clip.start)
		return
	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
	keys.sort()

	var target: int = 0
	for index: int in range(keys.size() - 1, -1, -1):
		if keys[index] < relative_frame:
			target = keys[index]
			break
	EditorCore.set_frame(active_clip.start + target)


func _jump_next_keyframe(effect: Effect, param_id: String) -> void:
	if not effect.keyframes.has(param_id):
		EditorCore.set_frame(active_clip.end)
		return

	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
	keys.sort()
	var target: int = active_clip.duration
	for key: int in keys:
		if key > relative_frame:
			target = key
			break
	EditorCore.set_frame(active_clip.start + target)


func _jump_prev_keyframe_all(effect: Effect) -> void:
	if active_clip:
		var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
		var target: int = -1
		for param: EffectParam in effect.params:
			var param_id: String = param.id
			if not effect.keyframes.has(param_id) or not param.keyframeable:
				continue

			var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
			for key: int in keys:
				if key < relative_frame:
					target = maxi(target, key)

		if target == -1:
			target = 0
		EditorCore.set_frame(active_clip.start + target)


func _jump_next_keyframe_all(effect: Effect) -> void:
	if active_clip:
		var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
		var target: int = -1
		for param: EffectParam in effect.params:
			var param_id: String = param.id
			if not effect.keyframes.has(param_id) or not param.keyframeable:
				continue

			var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
			for key: int in keys:
				if key > relative_frame:
					if target == -1:
						target = key
					else:
						target = mini(target, key)

		if target == -1:
			target = active_clip.duration - 1
		EditorCore.set_frame(active_clip.start + target)


func _keyframe_button_pressed(effect: Effect, is_visual: bool, param_id: String) -> void:
	var relative_frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))

	var index: int = _get_effect_index(effect, is_visual)
	var effect_keyframes: Dictionary = effect.keyframes[param_id]
	if effect_keyframes.has(relative_frame_nr):
		if Input.is_key_pressed(KEY_SHIFT):
			var value: Variant = effect_keyframes[relative_frame_nr]
			var current_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(relative_frame_nr, 0)
			var transition_type: int = 1 if current_transition == 0 else 0
			EffectsHandler.update_param(active_clip, index, is_visual, param_id, value, false, transition_type)
		elif relative_frame_nr != 0:
			EffectsHandler.remove_keyframe(active_clip, index, is_visual, param_id, relative_frame_nr)
	else:
		var value: Variant = _get_current_ui_value_for_param(effect, param_id, relative_frame_nr)
		var transition_type: int = Settings.get_default_keyframe_type()
		if Input.is_key_pressed(KEY_SHIFT):
			transition_type = 1 if transition_type == 0 else 0
		EffectsHandler.update_param(active_clip, index, is_visual, param_id, value, true, transition_type)
	_update_ui_values()


#--- Preset stuff ---

func _create_preset_header_button(tooltip: String, pressed_callback: Callable) -> TextureButton:
	var texture_button: TextureButton = TextureButton.new()
	texture_button.texture_normal = load(Library.ICON_EFFECT_SETTINGS)
	texture_button.tooltip_text = tooltip
	texture_button.ignore_texture_size = true
	texture_button.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
	texture_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	texture_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	texture_button.focus_mode = Control.FOCUS_NONE
	texture_button.pressed.connect(func() -> void: pressed_callback.call(texture_button))
	return texture_button


func _get_section_preset_button(is_visual: bool) -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: _show_preset_popup(true, is_visual, null, button))


func _get_text_preset_button() -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: _show_text_preset_popup(button))


func _get_transitions_section_preset_button() -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: _show_transition_preset_popup(true, true, button))


func _get_transition_side_preset_button(is_left: bool) -> TextureButton:
	return _create_preset_header_button(
			tr("Presets & Options."),
			func(button: Control) -> void: _show_transition_preset_popup(false, is_left, button))


func _show_preset_popup(is_section: bool, is_visual: bool, effect: Effect, button: Control) -> void:
	var prefix: String = ("visual" if is_visual else "audio") if is_section else effect.id
	var reset_label: String = tr("Default") if is_section else tr("Reset effect")
	var reset_callback: Callable = (
			_apply_default_section_preset.bind(is_visual)
			if is_section
			else _on_reset_effect.bind(effect, is_visual))
	var save_callback: Callable = _build_effect_or_section_preset_data.bind(is_section, is_visual, effect)
	var apply_callback: Callable = func(preset_path: String) -> void:
			_apply_preset(preset_path, is_section, is_visual, effect)
	_open_preset_popup(
			prefix, button, reset_label, reset_callback,
			save_callback, apply_callback, not is_section)


func _show_text_preset_popup(button: Control) -> void:
	_open_preset_popup(
			"text",
			button,
			tr("Default"),
			_apply_default_text_preset,
			_build_text_preset_data,
			_apply_text_preset_from_path,
			false)


func _show_transition_preset_popup(is_section: bool, is_left: bool, button: Control) -> void:
	if is_section:
		_open_preset_popup(
				"transitions",
				button,
				tr("Default"),
				_apply_default_transitions_section_preset,
				_build_transitions_section_preset_data,
				_apply_transitions_section_preset_from_path,
				false)
		return
	_open_preset_popup(
			"transition",
			button,
			tr("Reset transition"),
			_reset_transition_side.bind(is_left),
			_build_transition_side_preset_data.bind(is_left),
			_apply_transition_side_preset_from_path.bind(is_left),
			true)


func _open_preset_popup(prefix: String, anchor_button: Control, reset_label: String, reset_callback: Callable, build_save_data: Callable, apply_path_callback: Callable, reset_before_save: bool) -> void:
	var popup: PopupPanel = PopupPanel.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	popup.content_scale_factor = Settings.data.display_scale
	popup.add_child(vbox)
	vbox.add_theme_constant_override("separation", 5)

	if reset_before_save:
		var button_reset: Button = Button.new()
		button_reset.text = reset_label
		button_reset.icon = load(Library.ICON_REFRESH)
		button_reset.expand_icon = true
		button_reset.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button_reset.flat = true
		button_reset.pressed.connect(func() -> void:
				reset_callback.call()
				popup.queue_free())
		vbox.add_child(button_reset)
		vbox.add_child(HSeparator.new())

	var button_save: Button = Button.new()
	button_save.text = tr("Save as preset...")
	button_save.icon = load(Library.ICON_ADD)
	button_save.expand_icon = true
	button_save.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button_save.flat = true
	button_save.pressed.connect(func() -> void:
			_prompt_save_custom_preset(prefix, build_save_data)
			popup.queue_free())
	vbox.add_child(button_save)
	vbox.add_child(HSeparator.new())

	if not reset_before_save:
		var default_hbox: HBoxContainer = HBoxContainer.new()
		var button_default: Button = Button.new()
		button_default.text = reset_label
		button_default.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button_default.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button_default.flat = true
		button_default.pressed.connect(func() -> void:
				reset_callback.call()
				popup.queue_free())
		default_hbox.add_child(button_default)
		vbox.add_child(default_hbox)

	var dir: DirAccess = DirAccess.open(PRESETS_PATH)
	if dir.list_dir_begin():
		_error("Couldn't go to beginning of '%s' directory!" % PRESETS_PATH)

	var file_name: String = dir.get_next()
	while file_name != "":
		if !dir.current_is_dir() and file_name.begins_with(prefix + "_") and file_name.ends_with(".preset"):
			var preset_name: String = file_name.trim_prefix(prefix + "_").trim_suffix(".preset")
			var full_preset_path: String = PRESETS_PATH + file_name
			var hbox: HBoxContainer = HBoxContainer.new()
			var button_apply: Button = Button.new()
			button_apply.text = preset_name
			button_apply.alignment = HORIZONTAL_ALIGNMENT_LEFT
			button_apply.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			button_apply.flat = true
			button_apply.pressed.connect(func() -> void:
					apply_path_callback.call(full_preset_path)
					popup.queue_free())

			var button_delete: TextureButton = TextureButton.new()
			button_delete.texture_normal = load(Library.ICON_DELETE)
			button_delete.custom_minimum_size = SIZE_EFFECT_HEADER_ICON
			button_delete.ignore_texture_size = true
			button_delete.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
			button_delete.pressed.connect(func() -> void:
					DirAccess.remove_absolute(full_preset_path)
					hbox.queue_free())
			hbox.add_child(button_apply)
			hbox.add_child(button_delete)
			vbox.add_child(hbox)
		file_name = dir.get_next()

	popup.popup_hide.connect(popup.queue_free)
	add_child(popup)
	popup.reset_size()
	var popup_position: Vector2i
	if !popup.is_embedded():
		var button_screen_rect: Rect2 = anchor_button.get_screen_transform() * Rect2(Vector2.ZERO, anchor_button.size)
		popup_position = Vector2i(int(button_screen_rect.position.x), int(button_screen_rect.end.y))
	else:
		popup_position = Vector2i(anchor_button.global_position) + Vector2i(0, int(anchor_button.size.y))
	popup.position = popup_position
	popup.popup()


func _prompt_save_custom_preset(prefix: String, build_save_data: Callable) -> void:
	var dialog: ConfirmationDialog = ConfirmationDialog.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	var line_edit: LineEdit = LineEdit.new()
	dialog.title = tr("Save preset")
	line_edit.placeholder_text = tr("Preset name")
	vbox.add_child(line_edit)
	dialog.add_child(vbox)

	var confirm_lambda: Callable = func() -> void:
			var preset_name: String = line_edit.text.strip_edges()
			if preset_name.is_empty():
				preset_name = "Custom"
			var path: String = PRESETS_PATH.path_join(prefix + "_" + preset_name.validate_filename() + ".preset")
			var save_data: Variant = build_save_data.call()
			if save_data != null:
				var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
				if file:
					file.store_var(save_data)
					file.close()
				else:
					_error("Could not save preset to '%s'!" % path)
			dialog.queue_free.call_deferred()
	dialog.confirmed.connect(confirm_lambda)
	dialog.canceled.connect(func() -> void: dialog.queue_free.call_deferred())
	line_edit.text_submitted.connect(func(_text: String) -> void: confirm_lambda.call())

	dialog.content_scale_factor = Settings.data.display_scale
	add_child(dialog)
	dialog.popup_centered(Vector2i(Vector2(300, 100) * Settings.data.display_scale))
	line_edit.grab_focus()


func _build_effect_or_section_preset_data(is_section: bool, is_visual: bool, effect: Effect) -> Variant:
	if is_section:
		if not active_clip:
			return null
		var serialized_effects: Array = []
		var effects: Array = active_clip.effects.video if is_visual else active_clip.effects.audio
		for clip_effect: Effect in effects:
			serialized_effects.append(clip_effect.serialize())
		return serialized_effects
	if not effect:
		return null
	return effect.serialize()


func _load_preset_file(path: String) -> Variant:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if not file:
		_error("Could not read preset from '%s'!" % path)
		return null
	var data: Variant = file.get_var()
	file.close()
	return data


func _build_text_preset_data() -> Variant:
	if not active_file or not active_file.text_effect:
		return null
	var serialized_data: Dictionary = active_file.text_effect.serialize()
	if serialized_data.has("keyframes"):
		var serialized_keyframes: Dictionary = serialized_data["keyframes"] as Dictionary
		serialized_keyframes.erase("text_data")
	return serialized_data


func _apply_text_preset_from_path(path: String) -> void:
	var preset_data: Variant = _load_preset_file(path)
	if not active_file or not active_file.text_effect or typeof(preset_data) != TYPE_DICTIONARY:
		return

	var base_text_effect: Effect = load(Library.EFFECT_TEXT) as Effect
	if not base_text_effect:
		return
	var new_effect: Effect = base_text_effect.deep_copy()
	new_effect.deserialize(preset_data as Dictionary)
	EffectsHandler._apply_param_exceptions(new_effect)
	new_effect.set_default_keyframe()

	var preserved_text_keyframes: Dictionary = (active_file.text_effect.keyframes.get("text_data", {}) as Dictionary).duplicate(true)
	if not preserved_text_keyframes.is_empty():
		new_effect.keyframes["text_data"] = preserved_text_keyframes

	var old_keyframes: Dictionary = Effect.duplicate_keyframes(active_file.text_effect.keyframes)
	var new_keyframes: Dictionary = Effect.duplicate_keyframes(new_effect.keyframes)
	UndoManager.create_action("Apply text preset")
	UndoManager.add_do(_set_text_effect_keyframes.bind(active_file, new_keyframes))
	UndoManager.add_undo(_set_text_effect_keyframes.bind(active_file, old_keyframes))
	UndoManager.commit_action()


func _apply_default_text_preset() -> void:
	if not active_file or not active_file.text_effect:
		return
	var base_text_effect: Effect = load(Library.EFFECT_TEXT) as Effect
	if not base_text_effect:
		return
	var new_effect: Effect = base_text_effect.deep_copy()
	new_effect.set_default_keyframe()

	var preserved_text_keyframes: Dictionary = (active_file.text_effect.keyframes.get("text_data", {}) as Dictionary).duplicate(true)
	if not preserved_text_keyframes.is_empty():
		new_effect.keyframes["text_data"] = preserved_text_keyframes

	var old_keyframes: Dictionary = Effect.duplicate_keyframes(active_file.text_effect.keyframes)
	var new_keyframes: Dictionary = Effect.duplicate_keyframes(new_effect.keyframes)
	UndoManager.create_action("Apply default text preset")
	UndoManager.add_do(_set_text_effect_keyframes.bind(active_file, new_keyframes))
	UndoManager.add_undo(_set_text_effect_keyframes.bind(active_file, old_keyframes))
	UndoManager.commit_action()


func _set_text_effect_keyframes(file: FileData, new_keyframes: Dictionary) -> void:
	if not file or not file.text_effect:
		return
	file.text_effect.keyframes = Effect.duplicate_keyframes(new_keyframes)
	file.text_effect._cache_dirty = true
	Project.unsaved_changes = true
	ClipLogic.updated.emit()
	EffectsHandler.effects_updated.emit()


func _build_transitions_section_preset_data() -> Variant:
	if not active_clip:
		return null
	var clip_effects: ClipEffects = active_clip.effects
	return {
		"fade_visual": clip_effects.fade_visual,
		"fade_audio": clip_effects.fade_audio,
		"transition_left": clip_effects.transition_left.serialize() if clip_effects.transition_left else {},
		"transition_right": clip_effects.transition_right.serialize() if clip_effects.transition_right else {},
	}


func _build_transition_side_preset_data(is_left: bool) -> Variant:
	if not active_clip:
		return null
	var clip_effects: ClipEffects = active_clip.effects
	var side_transition: Effect = clip_effects.transition_left if is_left else clip_effects.transition_right
	return {
		"fade_visual": clip_effects.fade_visual.x if is_left else clip_effects.fade_visual.y,
		"fade_audio": clip_effects.fade_audio.x if is_left else clip_effects.fade_audio.y,
		"transition": side_transition.serialize() if side_transition else {},
	}


func _deserialize_transition_preset(transition_dict: Dictionary) -> Effect:
	var transition_id: String = str(transition_dict.get("id", "fade"))
	if not EffectsHandler.transition_instances.has(transition_id):
		transition_id = "fade"
	if not EffectsHandler.transition_instances.has(transition_id):
		return null
	var loaded_transition: Effect = EffectsHandler.transition_instances[transition_id].deep_copy()
	if not transition_dict.is_empty():
		loaded_transition.deserialize(transition_dict)
	EffectsHandler._apply_param_exceptions(loaded_transition)
	loaded_transition.set_default_keyframe()
	return loaded_transition


func _apply_transitions_section_preset_from_path(path: String) -> void:
	var raw_data: Variant = _load_preset_file(path)
	if not active_clip or typeof(raw_data) != TYPE_DICTIONARY:
		return

	var preset_data: Dictionary = raw_data as Dictionary
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		var loaded_visual_variant: Variant = preset_data.get("fade_visual", Vector2i.ZERO)
		if loaded_visual_variant is Vector2i:
			var loaded_visual: Vector2i = loaded_visual_variant as Vector2i
			new_fade_visual = Vector2i(maxi(0, loaded_visual.x), maxi(0, loaded_visual.y))
		else:
			new_fade_visual = Vector2i.ZERO

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		var loaded_audio_variant: Variant = preset_data.get("fade_audio", Vector2i.ZERO)
		if loaded_audio_variant is Vector2i:
			var loaded_audio: Vector2i = loaded_audio_variant as Vector2i
			new_fade_audio = Vector2i(maxi(0, loaded_audio.x), maxi(0, loaded_audio.y))
		else:
			new_fade_audio = Vector2i.ZERO

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		new_left = _deserialize_transition_preset(preset_data.get("transition_left", {}) as Dictionary)
		new_right = _deserialize_transition_preset(preset_data.get("transition_right", {}) as Dictionary)

	UndoManager.create_action("Apply transitions preset")
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _apply_default_transitions_section_preset() -> void:
	if not active_clip:
		return
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = Vector2i.ZERO if has_visual else old_fade_visual
	var new_fade_audio: Vector2i = Vector2i.ZERO if has_audio else old_fade_audio
	var new_left: Effect = _deserialize_transition_preset({}) if has_visual else (old_left.deep_copy() if old_left else null)
	var new_right: Effect = _deserialize_transition_preset({}) if has_visual else (old_right.deep_copy() if old_right else null)

	UndoManager.create_action("Apply default transitions preset")
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _apply_transition_side_preset_from_path(path: String, is_left: bool) -> void:
	var raw_data: Variant = _load_preset_file(path)
	if not active_clip or typeof(raw_data) != TYPE_DICTIONARY:
		return

	var preset_data: Dictionary = raw_data as Dictionary
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		var side_visual: int = maxi(0, preset_data.get("fade_visual", 0) as int)
		if is_left:
			new_fade_visual.x = mini(side_visual, maxi(0, active_clip.duration - new_fade_visual.y))
		else:
			new_fade_visual.y = mini(side_visual, maxi(0, active_clip.duration - new_fade_visual.x))

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		var side_audio: int = maxi(0, preset_data.get("fade_audio", 0) as int)
		if is_left:
			new_fade_audio.x = mini(side_audio, maxi(0, active_clip.duration - new_fade_audio.y))
		else:
			new_fade_audio.y = mini(side_audio, maxi(0, active_clip.duration - new_fade_audio.x))

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		var loaded_transition: Effect = _deserialize_transition_preset(preset_data.get("transition", {}) as Dictionary)
		if is_left:
			new_left = loaded_transition
		else:
			new_right = loaded_transition

	UndoManager.create_action("Apply transition preset")
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _reset_transition_side(is_left: bool) -> void:
	if not active_clip:
		return
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		if is_left:
			new_fade_visual.x = 0
		else:
			new_fade_visual.y = 0

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		if is_left:
			new_fade_audio.x = 0
		else:
			new_fade_audio.y = 0

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		var default_transition: Effect = _deserialize_transition_preset({})
		if is_left:
			new_left = default_transition
		else:
			new_right = default_transition

	UndoManager.create_action("Reset transition")
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _set_clip_transitions_state(
		clip: ClipData,
		fade_visual: Vector2i,
		fade_audio: Vector2i,
		transition_left: Effect,
		transition_right: Effect) -> void:
	if not clip or not ClipLogic.has(clip.id):
		return
	clip.effects.fade_visual = fade_visual
	clip.effects.fade_audio = fade_audio
	ClipLogic._clamp_fades(clip)
	clip.effects.transition_left = transition_left.deep_copy() if transition_left else null
	clip.effects.transition_right = transition_right.deep_copy() if transition_right else null
	Project.unsaved_changes = true
	EffectsHandler.effects_updated.emit()


func _apply_preset(path: String, is_section: bool, is_visual: bool, effect: Effect) -> void:
	var data: Variant = _load_preset_file(path)
	if data == null:
		return

	if is_section:
		if typeof(data) != TYPE_ARRAY:
			return

		var new_effects: Array = []
		for effect_value: Variant in data:
			var effect_id: String = (effect_value as Dictionary).get("id", "")
			var new_effect: Effect
			if is_visual and EffectsHandler.visual_effect_instances.has(effect_id):
				new_effect = EffectsHandler.visual_effect_instances[effect_id].deep_copy()
			elif not is_visual and EffectsHandler.audio_effect_instances.has(effect_id):
				new_effect = EffectsHandler.audio_effect_instances[effect_id].deep_copy()
			else:
				continue
			new_effect.deserialize(effect_value as Dictionary)
			EffectsHandler._apply_param_exceptions(new_effect)
			new_effect.set_default_keyframe()
			new_effects.append(new_effect)

		var old_effects: Array
		if is_visual:
			old_effects = _copy_effect_array(active_clip.effects.video as Array)
		else:
			old_effects = _copy_effect_array(active_clip.effects.audio as Array)

		UndoManager.create_action("Apply section preset")
		UndoManager.add_do(_set_section_effects.bind(active_clip, new_effects, is_visual))
		UndoManager.add_undo(_set_section_effects.bind(active_clip, old_effects, is_visual))
		UndoManager.commit_action()
	elif typeof(data) == TYPE_DICTIONARY:
		var effect_id: String = (data as Dictionary).get("id", "")
		var new_effect: Effect
		if is_visual and EffectsHandler.visual_effect_instances.has(effect_id):
			new_effect = EffectsHandler.visual_effect_instances[effect_id].deep_copy()
		elif not is_visual and EffectsHandler.audio_effect_instances.has(effect_id):
			new_effect = EffectsHandler.audio_effect_instances[effect_id].deep_copy()
		else:
			return
		new_effect.deserialize(data as Dictionary)
		EffectsHandler._apply_param_exceptions(new_effect)
		new_effect.set_default_keyframe()

		var old_effect: Effect = effect.deep_copy()
		old_effect.keyframes = effect.keyframes.duplicate(true)
		UndoManager.create_action("Apply effect preset")

		var index: int = _get_effect_index(effect, is_visual)
		UndoManager.add_do(_replace_effect.bind(active_clip, index, new_effect, is_visual))
		UndoManager.add_undo(_replace_effect.bind(active_clip, index, old_effect, is_visual))
		UndoManager.commit_action()


func _apply_default_section_preset(is_visual: bool) -> void:
	UndoManager.create_action("Apply default preset")
	var old_effects: Array
	if is_visual:
		old_effects = _copy_effect_array(active_clip.effects.video as Array)
	else:
		old_effects = _copy_effect_array(active_clip.effects.audio as Array)

	var new_effects: Array = []
	if is_visual:
		var transform_effect: Effect = (load(Library.EFFECT_VISUAL_TRANSFORM) as Effect).deep_copy()
		for param: EffectParam in transform_effect.params:
			if param.id == "pivot":
				param.default_value = Vector2i(Project.get_resolution() / 2.0)
		transform_effect.set_default_keyframe()
		new_effects.append(transform_effect)
	else:
		var volume_effect: Effect = (load(Library.EFFECT_AUDIO_VOLUME) as Effect).deep_copy()
		volume_effect.set_default_keyframe()
		new_effects.append(volume_effect)

	UndoManager.add_do(_set_section_effects.bind(active_clip, new_effects, is_visual))
	UndoManager.add_undo(_set_section_effects.bind(active_clip, old_effects, is_visual))
	UndoManager.commit_action()


func _set_section_effects(clip: ClipData, effects: Array, is_visual: bool) -> void:
	var cloned_effects: Array = _copy_effect_array(effects)
	if is_visual:
		clip.effects.video.assign(cloned_effects)
	else:
		clip.effects.audio.assign(cloned_effects)
	Project.unsaved_changes = true
	if active_clip and active_clip.id == clip.id:
		_load_effects()
	EffectsHandler.effects_updated.emit()


func _replace_effect(clip: ClipData, index: int, new_effect: Effect, is_visual: bool) -> void:
	var cloned_effect: Effect = new_effect.deep_copy()
	cloned_effect.keyframes = new_effect.keyframes.duplicate(true)
	if is_visual:
		clip.effects.video[index] = cloned_effect
	else:
		clip.effects.audio[index] = cloned_effect
	Project.unsaved_changes = true
	if active_clip and active_clip.id == clip.id:
		_load_effects()
	EffectsHandler.effects_updated.emit()


func _copy_effect_array(array: Array) -> Array:
	var data: Array = []
	for effect: Effect in array:
		var copy: Effect = effect.deep_copy()
		copy.keyframes = effect.keyframes.duplicate(true)
		data.append(copy)
	return data


func _on_visuals_enable_button_toggled(toggled_on: bool) -> void:
	if active_clip and active_clip.effects.is_showing != toggled_on:
		ClipLogic.toggle_clip_visible(active_clip, toggled_on)
	section_visuals.folded = !toggled_on


func _on_audio_enable_button_toggled(toggled_on: bool) -> void:
	if active_clip and active_clip.effects.is_muted == toggled_on:
		ClipLogic.toggle_clip_mute(active_clip, !toggled_on)
	section_audio.folded = !toggled_on


func _toggle_section(target: FoldableContainer) -> void:
	if !Input.is_key_pressed(KEY_SHIFT):
		section_text.folded = target != null
		section_color.folded = target != null
		section_module.folded = target != null
		section_transitions.folded = section_transitions != target
		section_visuals.folded = section_visuals != target
		section_audio.folded = section_audio != target
	elif target:
		target.folded = !target.folded
	else:
		section_text.folded = !section_text.folded
		section_color.folded = !section_color.folded
		section_module.folded = !section_module.folded


func _on_special_pressed() -> void:
	_toggle_section(null)


func _on_transitions_pressed() -> void:
	_toggle_section(section_transitions)


func _on_visuals_pressed() -> void:
	_toggle_section(section_visuals)


func _on_audio_pressed() -> void:
	_toggle_section(section_audio)


func _on_fold_all_pressed() -> void:
	if !Input.is_key_pressed(KEY_SHIFT):
		return _fold_all(true)

	for section: FoldableContainer in vbox_sections.get_children():
		if !section.folded:
			return _fold_all(true)
	return _fold_all(false)


func _fold_all(value: bool) -> void:
	for section: FoldableContainer in vbox_sections.get_children():
		section.folded = value


#---- Transition spinbox stuff ----

func _on_fade_value_changed(value: float, is_visual: bool, is_left: bool, spinbox: SpinBox) -> void:
	var current_fade: Vector2i = active_clip.effects.fade_visual if is_visual else active_clip.effects.fade_audio
	var opposite_fade: int = current_fade.y if is_left else current_fade.x
	var clamped_value: int = clampi(int(value), 0, maxi(0, active_clip.duration - opposite_fade))
	if clamped_value != int(value):
		spinbox.set_value_no_signal(clamped_value)

	if spinbox.get_parent().has_node("TitleHBox/ResetButton"):
		(spinbox.get_parent().get_node("TitleHBox/ResetButton") as Control).visible = (clamped_value != 0)

	var new_fade: Vector2i = Vector2i(clamped_value, current_fade.y) if is_left else Vector2i(current_fade.x, clamped_value)
	EffectsHandler.set_fade(active_clip, is_visual, new_fade)


func _on_transition_style_item_selected(index: int, option_button: OptionButton, is_left: bool) -> void:
	var transition_id: String = EffectsHandler.transitions[option_button.get_item_text(index)]
	EffectsHandler.set_transition(active_clip, is_left, transition_id)


#--- Color stuff ---

func _create_color_ui(parent: FoldableContainer) -> void:
	var margin: MarginContainer = MarginContainer.new()
	var hbox: HBoxContainer = HBoxContainer.new()
	var title_hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	var reset_button: TextureButton = _base_reset_button.duplicate() as TextureButton
	var color_picker: ColorPickerButton = ColorPickerButton.new()

	label.text = tr("Color")
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var current_color: Color = _get_active_color()
	reset_button.name = "ResetButton"
	reset_button.visible = not current_color.is_equal_approx(Color.WHITE)
	reset_button.pressed.connect(func() -> void:
			if active_file:
				FileLogic.update_color(active_file, Color.WHITE))

	title_hbox.name = "TitleHBox"
	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.size_flags_stretch_ratio = 0.4
	title_hbox.add_child(label)
	title_hbox.add_child(reset_button)

	color_picker.name = "ColorPicker"
	color_picker.custom_minimum_size.x = 40
	color_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	color_picker.color = current_color
	color_picker.color_changed.connect(func(new_color: Color) -> void:
			if active_file:
				FileLogic.update_color(active_file, new_color))

	hbox.add_child(title_hbox)
	hbox.add_child(color_picker)
	margin.add_child(hbox)
	parent.add_child(margin)


func _get_active_color() -> Color:
	if active_file:
		var raw_data: Variant = FileLogic.data.get(active_file.id)
		if raw_data is Color:
			return raw_data as Color
		return Color.from_string(active_file.path.get_slice("#", 1), Color.WHITE)
	return Color.WHITE




class DragDataEffect:
	var effect: Effect
	var is_visual: bool
	var container: FoldableContainer = null
	var content: Control = null



#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
