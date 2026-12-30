class_name EffectParamUI
extends RefCounted


const KeyframeCurveEditorScene: PackedScene = preload("uid://382hvgtsxaul")

const MIN_VALUE: float = -100000.0
const MAX_VALUE: float = 100000.0
const SIZE_HEADER_ICON: Vector2 = Vector2(16, 16)


var active_clip: ClipData = null
var active_file: FileData = null


var _update_ui_call: Callable



func _init(update_ui_call: Callable) -> void:
	_update_ui_call = update_ui_call


func create_effect_param_hbox(param: EffectParam, effect: Effect, is_visual: bool, effect_ui: EffectUI = null) -> HBoxContainer:
	var param_hbox: HBoxContainer = HBoxContainer.new()
	var param_id: String = param.id
	param_hbox.name = "HBOX_" + param_id

	var param_title: Label = Label.new()
	var update_call: Callable = _effect_param_update_call.bind(effect, is_visual, param_id)
	var param_settings: Control = create_param_control(param, update_call, effect_ui)

	param_title.text = tr(Format.capitalize_first(param.nickname.trim_prefix("param_")))
	param_title.tooltip_text = tr(param.tooltip) if not param.tooltip.is_empty() else ""
	param_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	param_title.clip_text = true
	param_settings.name = "PARAM_" + param_id

	var param_reset_button: TextureButton = create_reset_button()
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
		var param_prev_button: TextureButton = create_icon_button(
				Library.ICON_PREV_KEYFRAME, "", Vector2(8, 0))
		param_prev_button.name = "PREV_KEYFRAME_" + param_id
		param_prev_button.pressed.connect(_jump_prev_keyframe.bind(effect, param_id))

		var default_transition: int = Settings.get_default_keyframe_type()
		var param_keyframe_button: TextureButton = create_icon_button(
				_get_keyframe_icon_path(false, default_transition == 1), "", Vector2(14, 0))
		param_keyframe_button.name = "KEYFRAME_" + param_id
		param_keyframe_button.pressed.connect(_keyframe_button_pressed.bind(effect, is_visual, param_id))

		var param_next_button: TextureButton = create_icon_button(
				Library.ICON_NEXT_KEYFRAME, "", Vector2(8, 0))
		param_next_button.name = "NEXT_KEYFRAME_" + param_id
		param_next_button.pressed.connect(_jump_next_keyframe.bind(effect, param_id))

		param_hbox.add_child(param_prev_button)
		param_hbox.add_child(param_keyframe_button)
		param_hbox.add_child(param_next_button)
	return param_hbox


func create_param_control(param: EffectParam, update_call: Callable, effect_ui: EffectUI = null) -> Control:
	var value: Variant = param.default_value
	if value == null:
		push_error(Format.ERROR % ["EffectParamUI", "Value is null! %s" % param])
		value = 0

	if effect_ui and effect_ui.custom_ui:
		var custom_node: Control = effect_ui.custom_ui.instantiate() as Control
		if custom_node.has_method("setup"):
			custom_node.call("setup", param, update_call, value)
		return custom_node

	var type: int = typeof(value)
	if type == TYPE_STRING:
		return _create_string_control(param, update_call, effect_ui)
	elif type == TYPE_BOOL:
		var check_button: CheckButton = CheckButton.new()
		check_button.toggled.connect(update_call)
		check_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		return check_button
	elif type in [TYPE_INT, TYPE_FLOAT]:
		if param.id in ["text_h_align", "text_v_align", "mode", "font_weight", "color_shape"]:
			return _create_enum_option_control(param, update_call)
		return _create_scalar_control(param, value, update_call)
	elif type in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		return _create_vector2_control(param, value, update_call)
	elif type == TYPE_COLOR:
		var color_picker: ColorPickerButton = ColorPickerButton.new()
		color_picker.custom_minimum_size.x = 40
		color_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		color_picker.color_changed.connect(update_call)
		return color_picker
	return Control.new()


func create_keyframe_track_row(effect: Effect, is_visual: bool, relative_frame_nr: int) -> HBoxContainer:
	var track_hbox: HBoxContainer = HBoxContainer.new()
	var param_option: OptionButton = OptionButton.new()
	var track_scroll: ScrollContainer = ScrollContainer.new()
	var track: KeyframeTrack = KeyframeTrack.new()
	track_hbox.name = "TrackHBox"
	param_option.name = "ParamOption"
	track_scroll.name = "TrackScroll"

	param_option.fit_to_longest_item = false
	param_option.clip_text = true
	param_option.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	param_option.custom_minimum_size.x = 75.0
	param_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	param_option.size_flags_stretch_ratio = 0.35
	param_option.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	param_option.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	param_option.focus_mode = Control.FOCUS_NONE

	param_option.add_item(tr("All"), 0)
	param_option.set_item_metadata(0, "")

	var saved_param_id: String = str(effect.get_meta("keyframe_track_param", ""))
	var selected_index: int = 0
	for param: EffectParam in effect.params:
		if not param.keyframeable:
			continue
		var item_index: int = param_option.item_count
		var label_text: String = tr(Format.capitalize_first(param.nickname.trim_prefix("param_")))
		param_option.add_item(label_text, item_index)
		param_option.set_item_metadata(item_index, param.id)
		if param.id == saved_param_id:
			selected_index = item_index

	param_option.select(selected_index)
	var initial_param_id: String = str(param_option.get_item_metadata(selected_index))
	param_option.tooltip_text = param_option.get_item_text(selected_index)
	param_option.item_selected.connect(func(index: int) -> void:
			var selected_id: String = str(param_option.get_item_metadata(index))
			effect.set_meta("keyframe_track_param", selected_id)
			param_option.tooltip_text = param_option.get_item_text(index)
			track.set_selected_param_id(selected_id))

	var prev_button: TextureButton = create_icon_button(
			Library.ICON_PREV_KEYFRAME, tr("Previous keyframe."), Vector2(10, 10))
	prev_button.pressed.connect(func() -> void:
			if track.selected_param_id.is_empty():
				_jump_prev_keyframe_all(effect)
			else:
				_jump_prev_keyframe(effect, track.selected_param_id))

	var next_button: TextureButton = create_icon_button(
			Library.ICON_NEXT_KEYFRAME, tr("Next keyframe."), Vector2(10, 10))
	next_button.pressed.connect(func() -> void:
			if track.selected_param_id.is_empty():
				_jump_next_keyframe_all(effect)
			else:
				_jump_next_keyframe(effect, track.selected_param_id))

	track_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	track_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_ALWAYS
	track_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track_scroll.size_flags_stretch_ratio = 1.0
	track_scroll.custom_minimum_size.y = 28

	track.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track.size_flags_vertical = Control.SIZE_EXPAND_FILL
	track.setup(effect, active_clip.duration, relative_frame_nr, initial_param_id)

	track.keyframe_added_effect.connect(func(frame: int) -> void:
			_on_keyframe_added_effect_ui(frame, effect, is_visual, track.selected_param_id))
	track.keyframe_moved_effect.connect(func(old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool) -> void:
			_on_keyframe_moved_effect_ui(old_frame, new_frame, preserve_existing, is_copy, effect, is_visual, track.selected_param_id))
	track.keyframe_deleted_effect.connect(func(frame: int) -> void:
			_on_keyframe_deleted_effect_ui(frame, effect, is_visual, track.selected_param_id))
	track.keyframe_dragged_to.connect(_on_keyframe_dragged_to_effect_ui)

	track_scroll.add_child(track)
	track_hbox.add_child(param_option)
	track_hbox.add_child(prev_button)
	track_hbox.add_child(track_scroll)
	track_hbox.add_child(next_button)
	return track_hbox


func create_keyframe_curve_editor(effect: Effect, is_visual: bool) -> Control:
	var curve_editor: KeyframeCurveEditor = KeyframeCurveEditorScene.instantiate() as KeyframeCurveEditor
	curve_editor.name = "KeyframeCurveEditor"
	curve_editor.setup(effect, active_clip, is_visual, self)
	return curve_editor


func update_ui_values_for_container(effect: Effect, content_vbox: VBoxContainer, frame_nr: int) -> void:
	var container: FoldableContainer = content_vbox.get_parent() as FoldableContainer
	_update_keyframe_all_button(effect, container, frame_nr)

	var is_gradient_color: bool = true
	if effect.id == "color":
		var shape_param: EffectParam = get_param_by_id(effect, "color_shape")
		if shape_param:
			is_gradient_color = (effect.get_value(shape_param, frame_nr) as int) != 0

	var keyframes_found: bool = false
	for param: EffectParam in effect.params:
		var param_id: String = param.id
		var param_hbox: HBoxContainer = content_vbox.get_node_or_null("HBOX_" + param_id) as HBoxContainer
		if not param_hbox:
			continue

		if effect.id == "color":
			if param_id == "color_1":
				var color_title_label: Label = param_hbox.get_child(0).get_child(0) as Label
				if color_title_label:
					color_title_label.text = tr("Color 1") if is_gradient_color else tr("Color")
			elif param_id in ["color_2", "pos_1", "pos_2"]:
				param_hbox.visible = is_gradient_color

		var reset_button: TextureButton = param_hbox.get_child(0).get_child(1) as TextureButton
		var param_settings: Control = param_hbox.get_node("PARAM_" + param_id) as Control
		if param.is_linkable and param_settings.has_node("LinkButton"):
			var link_button: TextureButton = param_settings.get_node("LinkButton") as TextureButton
			var spinbox_x: SpinBox = param_settings.get_node("SpinBoxX") as SpinBox
			var spinbox_y: SpinBox = param_settings.get_node("SpinBoxY") as SpinBox
			link_button.set_pressed_no_signal(param.is_linked)
			link_button.modulate = Color(1, 1, 1, 1) if param.is_linked else Color(1, 1, 1, 0.5)
			spinbox_y.visible = not param.is_linked
			spinbox_x.prefix = "" if param.is_linked else "X:" # NO_TRANSLATE
		var value: Variant = effect.get_value(param, frame_nr)
		set_param_settings_value(param_settings, value)
		reset_button.visible = not is_same_value(value, param.default_value)
		if param.keyframeable:
			var keyframe_button: TextureButton = param_hbox.get_node_or_null("KEYFRAME_" + param_id) as TextureButton
			if keyframe_button:
				keyframe_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
				var effect_keyframes: Dictionary = effect.keyframes.get(param_id, {}) as Dictionary
				if effect_keyframes.has(frame_nr):
					var transition_type: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(frame_nr, 0)
					keyframe_button.texture_normal = load(_get_keyframe_icon_path(true, transition_type == 1)) as Texture2D
				else:
					var default_transition: int = Settings.get_default_keyframe_type()
					keyframe_button.texture_normal = load(_get_keyframe_icon_path(false, default_transition == 1)) as Texture2D
			keyframes_found = true
	if keyframes_found and effect.display_default_keyframe_bar:
		var track_hbox: HBoxContainer = content_vbox.get_node_or_null("TrackHBox") as HBoxContainer
		if track_hbox:
			var track_scroll: ScrollContainer = track_hbox.get_node("TrackScroll") as ScrollContainer
			var track: KeyframeTrack = track_scroll.get_child(0) as KeyframeTrack
			track.current_relative_frame = frame_nr
			track.clip_duration = active_clip.duration
			track.queue_redraw()

		var curve_editor: KeyframeCurveEditor = content_vbox.get_node_or_null("KeyframeCurveEditor") as KeyframeCurveEditor
		if curve_editor:
			curve_editor.update_playhead(frame_nr, active_clip.duration)


func set_param_settings_value(param_settings: Control, value: Variant) -> void:
	if param_settings.has_method("set_value"):
		param_settings.call("set_value", value)
	elif param_settings is LineEdit:
		var line_edit: LineEdit = param_settings as LineEdit
		if line_edit.text != str(value):
			line_edit.text = str(value)
	elif param_settings is TextEdit:
		var text_edit: TextEdit = param_settings as TextEdit
		if text_edit.text != str(value):
			text_edit.text = str(value)
	elif param_settings is OptionButton:
		var option_button: OptionButton = param_settings as OptionButton
		for i: int in option_button.item_count:
			if option_button.get_item_metadata(i) == value:
				option_button.selected = i
				break
	elif param_settings is SpinBox:
		(param_settings as SpinBox).set_value_no_signal(value as float)
	elif param_settings is CheckButton:
		(param_settings as CheckButton).set_pressed_no_signal(value as bool)
	elif param_settings is HBoxContainer:
		if typeof(value) == TYPE_VECTOR2 or typeof(value) == TYPE_VECTOR2I:
			var spinbox_x: SpinBox = param_settings.get_node("SpinBoxX") as SpinBox
			var spinbox_y: SpinBox = param_settings.get_node("SpinBoxY") as SpinBox
			spinbox_x.set_value_no_signal(value.x as float)
			spinbox_y.set_value_no_signal(value.y as float)
		elif param_settings.has_node("Slider") and param_settings.has_node("SpinBox"):
			var slider: HSlider = param_settings.get_node("Slider") as HSlider
			var spinbox: SpinBox = param_settings.get_node("SpinBox") as SpinBox
			slider.set_value_no_signal(value as float)
			spinbox.set_value_no_signal(value as float)
	elif param_settings is ColorPickerButton:
		(param_settings as ColorPickerButton).color = value as Color
	else:
		push_error(Format.ERROR % ["EffectParamUI", "Invalid param settings control! %s - %s" % [param_settings, typeof(param_settings)]])


func on_keyframe_all_pressed(effect: Effect, is_visual: bool) -> void:
	var relative_frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var transition_type: int = Settings.get_default_keyframe_type()
	var has_keyframeable: bool = false
	var all_keyframed: bool = true
	var is_solid_color: bool = false
	if effect.id == "color":
		var shape_param: EffectParam = get_param_by_id(effect, "color_shape")
		if shape_param:
			is_solid_color = (effect.get_value(shape_param, relative_frame_nr) as int) == 0

	if Input.is_key_pressed(KEY_SHIFT):
		transition_type = 1 if transition_type == 0 else 0

	for param: EffectParam in effect.params:
		if is_solid_color and param.id in ["color_2", "pos_1", "pos_2"]:
			continue
		if param.keyframeable:
			has_keyframeable = true
			if not (effect.keyframes.get(param.id, {}) as Dictionary).has(relative_frame_nr):
				all_keyframed = false
				break
	if not has_keyframeable:
		return

	UndoManager.create_action(tr("Keyframe all parameters"))

	var index: int = get_effect_index(active_clip, effect, is_visual)
	for param: EffectParam in effect.params:
		if not param.keyframeable or (is_solid_color and param.id in ["color_2", "pos_1", "pos_2"]):
			continue

		var param_id: String = param.id
		var param_keyframes: Dictionary = effect.keyframes.get(param_id, {}) as Dictionary
		if all_keyframed:
			if relative_frame_nr != 0 and param_keyframes.has(relative_frame_nr):
				var old_value: Variant = param_keyframes[relative_frame_nr]
				var old_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(relative_frame_nr, 0)
				UndoManager.add_do(Effects._remove_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr))
				UndoManager.add_undo(Effects._set_keyframe.bind(
						active_clip, index, is_visual, param_id, relative_frame_nr, old_value, old_transition))
		elif not param_keyframes.has(relative_frame_nr):
			var value: Variant = effect.get_value(param, relative_frame_nr)
			UndoManager.add_do(Effects._set_keyframe.bind(
					active_clip, index, is_visual, param_id, relative_frame_nr, value, transition_type))
			UndoManager.add_undo(Effects._remove_keyframe.bind(
					active_clip, index, is_visual, param_id, relative_frame_nr))
	UndoManager.commit_action()


func _create_string_control(param: EffectParam, update_call: Callable, effect_ui: EffectUI) -> Control:
	if param.id == "font":
		var option_button: OptionButton = OptionButton.new()
		option_button.add_item(tr("Default"))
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
		text_edit.placeholder_text = tr("Text ...")
		text_edit.text_changed.connect(func() -> void: update_call.call(text_edit.text))
		text_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text_edit.custom_minimum_size.y = 80
		text_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
		return text_edit

	var line_edit: LineEdit = LineEdit.new()
	line_edit.text_changed.connect(update_call)
	line_edit.text_submitted.connect((func() -> void: line_edit.release_focus()).unbind(1))
	line_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return line_edit


func _create_enum_option_control(param: EffectParam, update_call: Callable) -> OptionButton:
	var option_button: OptionButton = OptionButton.new()
	if param.id == "text_h_align":
		option_button.add_item(tr("Left"), HORIZONTAL_ALIGNMENT_LEFT)
		option_button.add_item(tr("Center"), HORIZONTAL_ALIGNMENT_CENTER)
		option_button.add_item(tr("Right"), HORIZONTAL_ALIGNMENT_RIGHT)
	elif param.id == "text_v_align":
		option_button.add_item(tr("Top"), VERTICAL_ALIGNMENT_TOP)
		option_button.add_item(tr("Center"), VERTICAL_ALIGNMENT_CENTER)
		option_button.add_item(tr("Bottom"), VERTICAL_ALIGNMENT_BOTTOM)
	elif param.id == "mode":
		option_button.add_item(tr("Mix (Normal)"), 0)
		option_button.add_item(tr("Add"), 1)
		option_button.add_item(tr("Subtract"), 2)
		option_button.add_item(tr("Multiply"), 3)
		option_button.add_item(tr("Premultiplied Alpha"), 4)
	elif param.id == "font_weight":
		option_button.add_item(tr("Thin"), 100)
		option_button.add_item(tr("Extra Light"), 200)
		option_button.add_item(tr("Light"), 300)
		option_button.add_item(tr("Regular"), 400)
		option_button.add_item(tr("Medium"), 500)
		option_button.add_item(tr("Semi Bold"), 600)
		option_button.add_item(tr("Bold"), 700)
		option_button.add_item(tr("Extra Bold"), 800)
		option_button.add_item(tr("Black"), 900)
	elif param.id == "color_shape":
		option_button.add_item(tr("Solid color"), 0)
		option_button.add_item(tr("Linear"), 1)
		option_button.add_item(tr("Bi-linear"), 2)
		option_button.add_item(tr("Radial"), 3)
		option_button.add_item(tr("Square"), 4)
		option_button.add_item(tr("Conical (symmetric)"), 5)
		option_button.add_item(tr("Conical (asymmetric)"), 6)
		option_button.add_item(tr("Spiral (clockwise)"), 7)
		option_button.add_item(tr("Spiral (counter-clockwise)"), 8)

	for i: int in option_button.item_count:
		option_button.set_item_metadata(i, option_button.get_item_id(i))
	option_button.item_selected.connect(func(index: int) -> void:
			update_call.call(option_button.get_item_id(index)))
	option_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return option_button


func _create_scalar_control(param: EffectParam, default_value: Variant, update_call: Callable) -> Control:
	var spinbox: SpinBox = SpinBox.new()
	spinbox.min_value = param.min_value if param.min_value != null else MIN_VALUE
	spinbox.max_value = param.max_value if param.max_value != null else MAX_VALUE
	spinbox.step = param.step if param.step > 0.0 else (0.01 if typeof(default_value) == TYPE_FLOAT else 1.0)
	spinbox.allow_lesser = param.min_value == null
	spinbox.allow_greater = param.max_value == null
	spinbox.custom_arrow_step = spinbox.step
	attach_spinbox_wheel_handler(spinbox)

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
					var mouse_event: InputEventMouseButton = event as InputEventMouseButton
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

	spinbox.value_changed.connect(func(val: float) -> void:
			if spinbox.get_line_edit().has_focus():
				spinbox.get_line_edit().release_focus()
			update_call.call(val))
	spinbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return spinbox


func _create_vector2_control(param: EffectParam, default_value: Variant, update_call: Callable) -> HBoxContainer:
	var hbox: HBoxContainer = HBoxContainer.new()
	var is_float_vector: bool = typeof(default_value) == TYPE_VECTOR2

	var spinbox_x: SpinBox = _create_vector_spinbox(
			(param.min_value as Vector2).x if param.min_value != null else MIN_VALUE,
			(param.max_value as Vector2).x if param.max_value != null else MAX_VALUE,
			param.step if param.step > 0.0 else (0.01 if is_float_vector else 1.0),
			param.min_value == null,
			param.max_value == null)
	spinbox_x.name = "SpinBoxX"
	spinbox_x.prefix = "" if (param.is_linkable and param.is_linked) else "X:"

	var spinbox_y: SpinBox = _create_vector_spinbox(
			(param.min_value as Vector2).y if param.min_value != null else MIN_VALUE,
			(param.max_value as Vector2).y if param.max_value != null else MAX_VALUE,
			param.step if param.step > 0.0 else (0.01 if is_float_vector else 1.0),
			param.min_value == null,
			param.max_value == null)
	spinbox_y.name = "SpinBoxY"
	spinbox_y.prefix = "Y:" # NO_TRANSLATE
	spinbox_y.visible = not param.is_linked

	spinbox_x.value_changed.connect(func(new_value: float) -> void:
			if spinbox_x.get_line_edit().has_focus():
				spinbox_x.get_line_edit().release_focus()
			if param.is_linkable and param.is_linked:
				spinbox_y.set_value_no_signal(new_value)
			var vector_val: Variant = Vector2(new_value, spinbox_y.value)
			if not is_float_vector:
				vector_val = Vector2i(vector_val as Vector2)
			update_call.call(vector_val))

	spinbox_y.value_changed.connect(func(new_value: float) -> void:
			if spinbox_y.get_line_edit().has_focus():
				spinbox_y.get_line_edit().release_focus()
			if param.is_linkable and param.is_linked:
				spinbox_x.set_value_no_signal(new_value)
			var vector_val: Variant = Vector2(spinbox_x.value, new_value)
			if not is_float_vector:
				vector_val = Vector2i(vector_val as Vector2)
			update_call.call(vector_val))

	hbox.add_child(spinbox_x)

	if param.is_linkable:
		var link_button: TextureButton = create_icon_button(
				Library.ICON_LINK, tr("Link X and Y."), Vector2(14, 14))
		link_button.name = "LinkButton"
		link_button.toggle_mode = true
		link_button.button_pressed = param.is_linked
		link_button.modulate = Color(1, 1, 1, 1) if link_button.button_pressed else Color(1, 1, 1, 0.5)
		link_button.toggled.connect(func(toggled: bool) -> void:
				param.is_linked = toggled
				link_button.modulate = Color(1, 1, 1, 1) if toggled else Color(1, 1, 1, 0.5)
				spinbox_y.visible = not toggled
				spinbox_x.prefix = "" if toggled else "X:" # NO_TRANSLATE
				if toggled:
					spinbox_y.set_value_no_signal(spinbox_x.value)
					spinbox_y.value_changed.emit(spinbox_x.value)
				else:
					Effects.effects_updated.emit())
		hbox.add_child(link_button)

	hbox.add_child(spinbox_y)
	hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return hbox


func _create_vector_spinbox(min_val: float, max_val: float, step_val: float, allow_lesser: bool, allow_greater: bool) -> SpinBox:
	var spinbox: SpinBox = SpinBox.new()
	spinbox.min_value = min_val
	spinbox.max_value = max_val
	spinbox.step = step_val
	spinbox.allow_lesser = allow_lesser
	spinbox.allow_greater = allow_greater
	spinbox.custom_arrow_step = step_val
	spinbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	attach_spinbox_wheel_handler(spinbox)
	return spinbox


func _update_keyframe_all_button(effect: Effect, container: FoldableContainer, frame_nr: int) -> void:
	var keyframe_all_button: TextureButton = container.find_child("KeyframeAllButton", true, false) as TextureButton
	if not keyframe_all_button:
		return

	var is_solid_color: bool = false
	if effect.id == "color":
		var shape_param: EffectParam = get_param_by_id(effect, "color_shape")
		if shape_param:
			is_solid_color = (effect.get_value(shape_param, frame_nr) as int) == 0

	var all_keyframed: bool = true
	var has_keyframeable: bool = false
	var all_smooth: bool = true
	for param: EffectParam in effect.params:
		if is_solid_color and param.id in ["color_2", "pos_1", "pos_2"]:
			continue
		if param.keyframeable:
			has_keyframeable = true
			var effect_keyframes: Dictionary = effect.keyframes.get(param.id, {}) as Dictionary
			if not effect_keyframes.has(frame_nr):
				all_keyframed = false
			else:
				var transition_type: int = (effect.keyframe_transitions.get(param.id, {}) as Dictionary).get(frame_nr, 0)
				if transition_type != 1:
					all_smooth = false

	if has_keyframeable:
		keyframe_all_button.visible = true
		if all_keyframed:
			keyframe_all_button.texture_normal = load(_get_keyframe_icon_path(true, all_smooth, true)) as Texture2D
		else:
			var default_transition: int = Settings.get_default_keyframe_type()
			keyframe_all_button.texture_normal = load(_get_keyframe_icon_path(false, default_transition == 1, true)) as Texture2D
	else:
		keyframe_all_button.visible = false


func _get_keyframe_icon_path(is_filled: bool, is_smooth: bool, is_all: bool = false) -> String:
	if is_all:
		if is_filled:
			return Library.ICON_EFFECTS_KEYFRAME_SMOOTH if is_smooth else Library.ICON_EFFECTS_KEYFRAME
		return Library.ICON_EFFECTS_KEYFRAME_EMPTY_SMOOTH if is_smooth else Library.ICON_EFFECTS_KEYFRAME_EMPTY
	if is_filled:
		return Library.ICON_EFFECT_KEYFRAME_SMOOTH if is_smooth else Library.ICON_EFFECT_KEYFRAME
	return Library.ICON_EFFECT_KEYFRAME_EMPTY_SMOOTH if is_smooth else Library.ICON_EFFECT_KEYFRAME_EMPTY


func _effect_param_update_call(value: Variant, effect: Effect, is_visual: bool, param_id: String) -> void:
	Effects.effect_selected.emit(effect)
	if active_file and active_file.text_effect == effect:
		var param_obj: EffectParam = get_param_by_id(effect, param_id)
		var old_value: Variant = (effect.keyframes[param_id] as Dictionary).get(0, param_obj.default_value)
		Files.update_text_param(active_file, param_id, value, old_value)
	else:
		Effects.update_param(
				active_clip, get_effect_index(active_clip, effect, is_visual), is_visual, param_id, value, false)


func _keyframe_button_pressed(effect: Effect, is_visual: bool, param_id: String) -> void:
	var relative_frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var index: int = get_effect_index(active_clip, effect, is_visual)
	var effect_keyframes: Dictionary = effect.keyframes.get(param_id, {}) as Dictionary

	if effect_keyframes.has(relative_frame_nr):
		if Input.is_key_pressed(KEY_SHIFT):
			var value: Variant = effect_keyframes[relative_frame_nr]
			var current_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(relative_frame_nr, 0)
			var transition_type: int = 1 if current_transition == 0 else 0
			Effects.update_param(active_clip, index, is_visual, param_id, value, false, transition_type)
		elif relative_frame_nr != 0:
			Effects.remove_keyframe(active_clip, index, is_visual, param_id, relative_frame_nr)
	else:
		var param_obj: EffectParam = get_param_by_id(effect, param_id)
		var value: Variant = effect.get_value(param_obj, relative_frame_nr) if param_obj else null
		var transition_type: int = Settings.get_default_keyframe_type()
		if Input.is_key_pressed(KEY_SHIFT):
			transition_type = 1 if transition_type == 0 else 0
		Effects.update_param(active_clip, index, is_visual, param_id, value, true, transition_type)
	_update_ui_call.call()


func _jump_prev_keyframe(effect: Effect, param_id: String) -> void:
	if not effect.keyframes.has(param_id):
		EditorCore.set_frame(active_clip.start)
		return
	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
	keys.sort()

	var target: int = 0
	for index: int in range(keys.size() - 1, -1, -1):
		if (keys[index] as int) < relative_frame:
			target = keys[index] as int
			break
	EditorCore.set_frame(active_clip.start + target)


func _jump_next_keyframe(effect: Effect, param_id: String) -> void:
	if not effect.keyframes.has(param_id):
		EditorCore.set_frame(active_clip.start + maxi(0, active_clip.duration - 1))
		return
	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var keys: Array = (effect.keyframes[param_id] as Dictionary).keys()
	keys.sort()

	var target: int = maxi(0, active_clip.duration - 1)
	for key: int in keys:
		if key > relative_frame:
			target = key
			break
	EditorCore.set_frame(active_clip.start + target)


func _jump_prev_keyframe_all(effect: Effect) -> void:
	if not active_clip:
		return
	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var target: int = -1
	for param: EffectParam in effect.params:
		var param_id: String = param.id
		if not effect.keyframes.has(param_id) or not param.keyframeable:
			continue
		for key: int in (effect.keyframes[param_id] as Dictionary).keys():
			if key < relative_frame:
				target = maxi(target, key)
	if target == -1:
		target = 0
	EditorCore.set_frame(active_clip.start + target)


func _jump_next_keyframe_all(effect: Effect) -> void:
	if not active_clip:
		return
	var relative_frame: int = clampi(EditorCore.visual_frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	var target: int = -1
	for param: EffectParam in effect.params:
		var param_id: String = param.id
		if not effect.keyframes.has(param_id) or not param.keyframeable:
			continue
		for key: int in (effect.keyframes[param_id] as Dictionary).keys():
			if key > relative_frame:
				target = key if target == -1 else mini(target, key)
	if target == -1:
		target = active_clip.duration - 1
	EditorCore.set_frame(active_clip.start + target)


func _on_keyframe_added_effect_ui(frame: int, effect: Effect, is_visual: bool, target_param_id: String = "") -> void:
	if EditorCore.is_playing:
		EditorCore.is_playing = false
	EditorCore.set_frame(active_clip.start + frame)

	var transition_type: int = Settings.get_default_keyframe_type()
	if Input.is_key_pressed(KEY_SHIFT):
		transition_type = 1 if transition_type == 0 else 0

	var effect_index: int = get_effect_index(active_clip, effect, is_visual)
	Effects.add_effect_keyframe_at_frame(
			active_clip, effect_index, is_visual, frame, transition_type, target_param_id)
	_update_ui_call.call()


func _on_keyframe_moved_effect_ui(old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool, effect: Effect, is_visual: bool, target_param_id: String = "") -> void:
	var effect_index: int = get_effect_index(active_clip, effect, is_visual)
	Effects.move_effect_keyframe_at_frame(active_clip, effect_index, is_visual, old_frame, new_frame, preserve_existing, is_copy, target_param_id)
	_update_ui_call.call()


func _on_keyframe_deleted_effect_ui(frame: int, effect: Effect, is_visual: bool, target_param_id: String = "") -> void:
	var effect_index: int = get_effect_index(active_clip, effect, is_visual)
	Effects.remove_effect_keyframe_at_frame(active_clip, effect_index, is_visual, frame, target_param_id)
	_update_ui_call.call()


func _on_keyframe_dragged_to_effect_ui(relative_frame: int) -> void:
	EditorCore.scrub_to_frame(active_clip.start + relative_frame)


#region --- Static functions ---

static func create_icon_button(icon_uid: String, tooltip: String = "", min_size: Vector2 = SIZE_HEADER_ICON) -> TextureButton:
	var button: TextureButton = TextureButton.new()
	button.texture_normal = load(icon_uid) as Texture2D
	button.tooltip_text = tooltip
	button.ignore_texture_size = true
	button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	button.custom_minimum_size = min_size
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.focus_mode = Control.FOCUS_NONE
	return button


static func create_reset_button() -> TextureButton:
	var reset_button: TextureButton = create_icon_button(
			Library.ICON_REFRESH, TranslationServer.translate("Reset"), Vector2(14, 14))
	reset_button.name = "ResetButton"
	return reset_button


static func attach_spinbox_wheel_handler(spinbox: SpinBox) -> void:
	var scroll_handler: Callable = func(event: InputEvent) -> void:
			if event is InputEventMouseButton:
				var mouse_event: InputEventMouseButton = event as InputEventMouseButton
				if not mouse_event.pressed:
					return
				if mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP:
					spinbox.value += spinbox.step
					spinbox.accept_event()
				elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
					spinbox.value -= spinbox.step
					spinbox.accept_event()

	spinbox.gui_input.connect(scroll_handler)
	spinbox.get_line_edit().gui_input.connect(scroll_handler)


static func is_same_value(value_a: Variant, value_b: Variant) -> bool:
	if typeof(value_a) in [TYPE_FLOAT, TYPE_INT] and typeof(value_b) in [TYPE_FLOAT, TYPE_INT]:
		return is_equal_approx(value_a as float, value_b as float)
	elif typeof(value_a) in [TYPE_VECTOR2, TYPE_VECTOR2I] and typeof(value_b) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		return (value_a as Vector2).is_equal_approx(value_b as Vector2)
	elif value_a is Color and value_b is Color:
		return (value_a as Color).is_equal_approx(value_b as Color)
	return value_a == value_b


static func get_param_by_id(effect: Effect, param_id: String) -> EffectParam:
	for param: EffectParam in effect.params:
		if param.id == param_id:
			return param
	return null


static func get_effect_index(clip: ClipData, effect: Effect, is_visual: bool) -> int:
	if not clip:
		return -1
	if is_visual:
		if clip.effects.color_effect == effect:
			return -2 # -1 was taken XD
		return clip.effects.video.find(effect)
	return clip.effects.audio.find(effect)

#endregion
