class_name EffectsTransitionsUI
extends RefCounted


var active_clip: ClipData = null

var _param_ui: EffectParamUI
var _presets: EffectsPresets



func _init(param_ui: EffectParamUI, presets: EffectsPresets) -> void:
	_param_ui = param_ui
	_presets = presets


func create_ui(parent: Control) -> void:
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	parent.add_child(_create_side_header(tr("Left Transition"), true))
	if has_visual:
		_create_fade_ui(parent, tr("Visual Fade (frames)"), "FadeVisualIn", true, true, clip_effects.fade_visual.x)
	if has_audio:
		_create_fade_ui(parent, tr("Audio Fade (frames)"), "FadeAudioIn", false, true, clip_effects.fade_audio.x)
	if has_visual:
		_create_transition_style_ui(parent, true, clip_effects.transition_left)
		if clip_effects.transition_left:
			for param: EffectParam in clip_effects.transition_left.params:
				parent.add_child(_create_transition_param_ui(clip_effects.transition_left, param, true))

	parent.add_child(HSeparator.new())

	parent.add_child(_create_side_header(tr("Right Transition"), false))
	if has_visual:
		_create_fade_ui(parent, tr("Visual Fade (frames)"), "FadeVisualOut", true, false, clip_effects.fade_visual.y)
	if has_audio:
		_create_fade_ui(parent, tr("Audio Fade (frames)"), "FadeAudioOut", false, false, clip_effects.fade_audio.y)
	if has_visual:
		_create_transition_style_ui(parent, false, clip_effects.transition_right)
		if clip_effects.transition_right:
			for param: EffectParam in clip_effects.transition_right.params:
				parent.add_child(_create_transition_param_ui(clip_effects.transition_right, param, false))


func update_ui_values(transition_vbox: VBoxContainer) -> void:
	for is_left: bool in [true, false]:
		var style_hbox: HBoxContainer = transition_vbox.get_node_or_null(
				"StyleLeft" if is_left else "StyleRight") as HBoxContainer
		if style_hbox:
			var current_ui_id: String = str(style_hbox.get_meta("style", ""))
			var transition: Effect = active_clip.effects.transition_left if is_left else active_clip.effects.transition_right
			var real_id: String = transition.id if transition else "fade"
			if current_ui_id != real_id:
				for child: Node in transition_vbox.get_children():
					transition_vbox.remove_child(child)
					child.queue_free()
				create_ui(transition_vbox)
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
			spinbox.set_block_signals(true)
			spinbox.max_value = maxi(0, active_clip.duration - opposite_fade)
			spinbox.value = value
			spinbox.set_block_signals(false)
			if spinbox.get_parent().has_node("TitleHBox/ResetButton"):
				(spinbox.get_parent().get_node("TitleHBox/ResetButton") as Control).visible = (value != 0)

	_update_transition_side_values(transition_vbox, active_clip.effects.transition_left, true)
	_update_transition_side_values(transition_vbox, active_clip.effects.transition_right, false)


func _create_side_header(title: String, is_left: bool) -> HBoxContainer:
	var header_hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = title
	label.theme_type_variation = "title_label"
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_hbox.add_child(label)
	header_hbox.add_child(_presets.create_transition_side_preset_button(is_left))
	return header_hbox


func _create_fade_ui(parent: Control, label_text: String, node_name: String, is_visual: bool, is_left: bool, value: int) -> void:
	var hbox: HBoxContainer = HBoxContainer.new()
	var title_hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	var spinbox: SpinBox = SpinBox.new()
	var reset_button: TextureButton = EffectParamUI.create_reset_button()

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
	var reset_button: TextureButton = EffectParamUI.create_reset_button()
	var option_button: OptionButton = OptionButton.new()

	label.text = tr("Style")
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	title_hbox.name = "TitleHBox"
	title_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_hbox.add_child(label)
	title_hbox.add_child(reset_button)

	var default_style_id: String = "fade"
	var current_style_id: String = transition.id if transition else default_style_id

	for transition_name: String in EffectsHandler.transitions:
		option_button.add_item(tr(transition_name))
		var item_index: int = option_button.item_count - 1
		option_button.set_item_metadata(item_index, EffectsHandler.transitions[transition_name])
		if current_style_id == EffectsHandler.transitions[transition_name]:
			option_button.selected = item_index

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
	smooth_label.text = tr("Smooth")
	smooth_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	smooth_title_hbox.add_child(smooth_label)

	var smooth_check: CheckButton = CheckButton.new()
	var is_smooth: bool = transition != null and (transition.keyframe_transitions.get("fade", {}) as Dictionary).get(0, 0) == 1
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

	var param_settings: Control = _param_ui.create_param_control(param, update_call, effect_ui)
	param_title.text = tr(param.nickname)
	param_title.tooltip_text = tr(param.tooltip) if not param.tooltip.is_empty() else ""
	param_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var param_reset_button: TextureButton = EffectParamUI.create_reset_button()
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
	_param_ui.set_param_settings_value(param_settings, value)
	param_reset_button.visible = not EffectParamUI.is_same_value(value, default_val)
	return param_hbox


func _update_transition_side_values(transition_vbox: VBoxContainer, transition: Effect, is_left: bool) -> void:
	if not transition:
		return
	var style_hbox: HBoxContainer = transition_vbox.get_node_or_null("StyleLeft" if is_left else "StyleRight") as HBoxContainer
	if style_hbox:
		var reset_button: TextureButton = style_hbox.get_node_or_null("TitleHBox/ResetButton") as TextureButton
		if reset_button:
			reset_button.visible = transition.id != "fade"

	var smooth_hbox: HBoxContainer = transition_vbox.get_node_or_null("SmoothLeft" if is_left else "SmoothRight") as HBoxContainer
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
			_param_ui.set_param_settings_value(hbox.get_child(1) as Control, val)
			var reset_button: TextureButton = hbox.get_node_or_null("TitleHBox/ResetButton") as TextureButton
			if reset_button:
				reset_button.visible = not EffectParamUI.is_same_value(val, param.default_value)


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
	var transition_id: String = str(option_button.get_item_metadata(index))
	EffectsHandler.set_transition(active_clip, is_left, transition_id)
