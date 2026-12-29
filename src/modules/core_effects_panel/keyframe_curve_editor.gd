class_name KeyframeCurveEditor
extends VBoxContainer


enum HoverType { NONE, KEYFRAME, HANDLE_IN, HANDLE_OUT }


const ZOOM_MIN: float = 0.001
const ZOOM_MAX: float = 200.0
const ZOOM_STEP: float = 1.1

const PAN_ZOOM_DELTA_CLAMP: float = 3.0
const CURVE_DRAW_SEGMENTS: int = 24


@export var param_option: OptionButton
@export var curve_content_vbox: VBoxContainer
@export var frame_spinbox: SpinBox
@export var value_spinbox: SpinBox
@export var graph: Control
@export var scroll: ScrollContainer
@export var y_axis: Control

@export var standard_track_hbox: HBoxContainer
@export var prev_keyframe_button: TextureButton
@export var standard_track: KeyframeTrack
@export var next_keyframe_button: TextureButton


var clip: ClipData
var effect: Effect
var is_visual: bool = true
var param_ui: EffectParamUI

var current_param_id: String = ""
var current_component: String = ""
var current_is_curve: bool = true

var current_zoom_x: float = 5.0
var graph_value_range: Vector2 = Vector2(0.0, 100.0)

var selected_keyframe: int = -1
var hovered_type: HoverType = HoverType.NONE
var hovered_frame: int = -1

var drag_mode: HoverType = HoverType.NONE
var drag_frame: int = -1
var drag_start_frame: int = -1
var drag_start_keyframes: Dictionary = {}
var drag_start_handles: Dictionary = {}
var drag_start_transitions: Dictionary = {}

var _is_scrubbing: bool = false



func setup(target_effect: Effect, target_clip: ClipData, visual: bool, owner_param_ui: EffectParamUI) -> void:
	effect = target_effect
	clip = target_clip
	is_visual = visual
	param_ui = owner_param_ui

	prev_keyframe_button.texture_normal = load(Library.ICON_PREV_KEYFRAME) as Texture2D
	next_keyframe_button.texture_normal = load(Library.ICON_NEXT_KEYFRAME) as Texture2D
	prev_keyframe_button.pressed.connect(func() -> void:
			if param_ui and not current_param_id.is_empty():
				param_ui._jump_prev_keyframe(effect, current_param_id))
	next_keyframe_button.pressed.connect(func() -> void:
			if param_ui and not current_param_id.is_empty():
				param_ui._jump_next_keyframe(effect, current_param_id))

	var relative_frame_nr: int = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1)) if clip else 0
	var clip_duration: int = clip.duration if clip else 1
	standard_track.setup(effect, clip_duration, relative_frame_nr, "")
	standard_track.keyframe_added_effect.connect(func(frame_nr: int) -> void:
			if param_ui:
				param_ui._on_keyframe_added_effect_ui(frame_nr, effect, is_visual, standard_track.selected_param_id))
	standard_track.keyframe_moved_effect.connect(func(old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool) -> void:
			if param_ui:
				param_ui._on_keyframe_moved_effect_ui(old_frame, new_frame, preserve_existing, is_copy, effect, is_visual, standard_track.selected_param_id))
	standard_track.keyframe_deleted_effect.connect(func(frame_nr: int) -> void:
			if param_ui:
				param_ui._on_keyframe_deleted_effect_ui(frame_nr, effect, is_visual, standard_track.selected_param_id))
	standard_track.keyframe_dragged_to.connect(func(frame_nr: int) -> void:
			if param_ui:
				param_ui._on_keyframe_dragged_to_effect_ui(frame_nr))

	_rebuild_param_options()
	_setup_spinbox_input(frame_spinbox)
	_setup_spinbox_input(value_spinbox)
	EditorCore.visual_frame_changed.connect(_on_visual_frame_changed)
	EffectsHandler.effects_updated.connect(_on_effects_updated)
	Settings.on_module_setting_changed.connect(_on_module_setting_changed)

	graph.set_meta("handles_timeline_zoom", true)
	scroll.set_meta("handles_timeline_zoom", true)
	_update_scroll_horizontal_by_default()
	graph.mouse_exited.connect(func() -> void:
			hovered_type = HoverType.NONE
			hovered_frame = -1
			graph.queue_redraw())

	if param_option.item_count > 0:
		_on_param_selected(param_option.selected)


func update_playhead(relative_frame_nr: int, clip_duration: int) -> void:
	standard_track.current_relative_frame = relative_frame_nr
	standard_track.clip_duration = clip_duration
	if standard_track.is_visible_in_tree():
		standard_track.queue_redraw()
	if graph.is_visible_in_tree():
		graph.queue_redraw()


func _on_visual_frame_changed() -> void:
	if not clip or not ClipLogic.has(clip.id):
		return
	var relative_frame_nr: int = clampi(EditorCore.visual_frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
	update_playhead(relative_frame_nr, clip.duration)


func _on_module_setting_changed(module_folder: String, setting_id: String, value: Variant) -> void:
	if module_folder == "core_timeline_panel" and setting_id == "scroll_horizontal_by_default":
		_update_scroll_horizontal_by_default(value as bool)


func _update_scroll_horizontal_by_default(value: bool = Settings.get_module_setting("core_timeline_panel", "scroll_horizontal_by_default", true) as bool) -> void:
	scroll.scroll_horizontal_by_default = value


func _unhandled_input(event: InputEvent) -> void:
	if not PopupManager._open_popups.is_empty():
		return

	var focus_owner: Control = get_window().gui_get_focus_owner()
	if not is_visible_in_tree() or not Project.is_loaded or not current_is_curve or focus_owner is LineEdit or focus_owner is TextEdit:
		return

	if scroll.get_global_rect().has_point(get_global_mouse_position()):
		if event.is_action_pressed("timeline_zoom_in", false, true):
			_zoom_at_mouse(ZOOM_STEP)
			get_viewport().set_input_as_handled()
		elif event.is_action_pressed("timeline_zoom_out", false, true):
			_zoom_at_mouse(1.0 / ZOOM_STEP)
			get_viewport().set_input_as_handled()
		elif event.is_action_pressed("timeline_zoom_full", false, true):
			_zoom_to_fit()
			get_viewport().set_input_as_handled()
		elif event.is_action_pressed("focus_on_playhead", false, true):
			_focus_on_playhead()
			get_viewport().set_input_as_handled()


func _rebuild_param_options() -> bool:
	var saved_param_id: String = current_param_id if not current_param_id.is_empty() else str(effect.get_meta("keyframe_curve_param", ""))
	var saved_component: String = current_component if not current_param_id.is_empty() else str(effect.get_meta("keyframe_curve_component", ""))
	var previous_is_curve: bool = current_is_curve
	var selection_changed: bool = false

	param_option.clear()
	var index: int = 0
	var target_selection: int = -1
	for param: EffectParam in effect.params:
		if not param.keyframeable:
			continue

		var label_text: String = tr(Format.capitalize_first(param.nickname.trim_prefix("param_")))
		if Effect.is_curve_param(param):
			var value_type: int = typeof(param.default_value)
			if value_type in [TYPE_VECTOR2, TYPE_VECTOR2I]:
				if param.is_linkable and param.is_linked:
					param_option.add_item(label_text, index)
					param_option.set_item_metadata(index, {"id": param.id, "component": "xy", "is_curve": true})
					if param.id == saved_param_id:
						target_selection = index
					index += 1
				else:
					param_option.add_item(label_text + " X", index)
					param_option.set_item_metadata(index, {"id": param.id, "component": "x", "is_curve": true})
					if param.id == saved_param_id and saved_component in ["x", "xy"]:
						target_selection = index
					index += 1

					param_option.add_item(label_text + " Y", index)
					param_option.set_item_metadata(index, {"id": param.id, "component": "y", "is_curve": true})
					if param.id == saved_param_id and saved_component == "y":
						target_selection = index
					index += 1
			else:
				param_option.add_item(label_text, index)
				param_option.set_item_metadata(index, {"id": param.id, "component": "", "is_curve": true})
				if param.id == saved_param_id:
					target_selection = index
				index += 1
		else:
			param_option.add_item(label_text, index)
			param_option.set_item_metadata(index, {"id": param.id, "component": "", "is_curve": false})
			if param.id == saved_param_id:
				target_selection = index
			index += 1

	if param_option.item_count > 0:
		if target_selection == -1:
			target_selection = 0
		param_option.select(target_selection)
		var metadata: Dictionary = param_option.get_item_metadata(target_selection) as Dictionary
		var next_id: String = str(metadata["id"])
		var next_component: String = str(metadata["component"])
		var next_is_curve: bool = metadata["is_curve"] as bool
		selection_changed = (
				next_id != current_param_id
				or next_component != current_component
				or next_is_curve != previous_is_curve)
		current_param_id = next_id
		current_component = next_component
		current_is_curve = next_is_curve
		if selection_changed:
			selected_keyframe = -1
			drag_mode = HoverType.NONE
	return selection_changed


func _on_param_selected(index: int) -> void:
	if index < 0 or index >= param_option.item_count:
		return

	var metadata: Dictionary = param_option.get_item_metadata(index) as Dictionary
	current_param_id = str(metadata["id"])
	current_component = str(metadata["component"])
	current_is_curve = metadata["is_curve"] as bool
	effect.set_meta("keyframe_curve_param", current_param_id)
	effect.set_meta("keyframe_curve_component", current_component)

	selected_keyframe = -1
	drag_mode = HoverType.NONE
	hovered_type = HoverType.NONE
	hovered_frame = -1

	_apply_mode_visibility()
	if current_is_curve:
		_ensure_handles_initialized()
		_update_bounds()
		_update_graph_size()
		_update_keyframe_spinboxes()
		graph.queue_redraw()
	else:
		standard_track.set_selected_param_id(current_param_id)
		if clip:
			standard_track.current_relative_frame = clampi(EditorCore.visual_frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
			standard_track.clip_duration = clip.duration
		standard_track.queue_redraw()


func _apply_mode_visibility() -> void:
	curve_content_vbox.visible = current_is_curve
	standard_track_hbox.visible = not current_is_curve


func _on_effects_updated() -> void:
	if not clip or not ClipLogic.has(clip.id) or not effect or drag_mode != HoverType.NONE:
		return

	hovered_frame = -1
	hovered_type = HoverType.NONE
	var selection_changed: bool = _rebuild_param_options()
	_apply_mode_visibility()

	if current_is_curve:
		_ensure_handles_initialized()
		if selection_changed:
			_update_bounds()
		_update_graph_size()
		_update_keyframe_spinboxes()
		graph.queue_redraw()
	else:
		standard_track.set_selected_param_id(current_param_id)
		standard_track.current_relative_frame = clampi(EditorCore.visual_frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
		standard_track.clip_duration = clip.duration
		standard_track.queue_redraw()


func _ensure_handles_initialized() -> void:
	var param: EffectParam = _get_current_param()
	if param and effect.use_curve_keyframes and Effect.is_curve_param(param):
		effect.check_param_curve_handles(param)


func _update_bounds() -> void:
	var param: EffectParam = _get_current_param()
	var default_value: float = _get_component_value(param.default_value) if param else 0.0
	var min_value: float = default_value
	var max_value: float = default_value

	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	for frame_nr: int in param_keyframes:
		var value: float = _get_component_value(param_keyframes[frame_nr])
		min_value = minf(min_value, value)
		max_value = maxf(max_value, value)

	if param and param.min_value and param.max_value:
		var param_min: float = _get_component_value(param.min_value)
		var param_max: float = _get_component_value(param.max_value)
		if (param_max - param_min) <= 10.0:
			min_value = minf(min_value, param_min)
			max_value = maxf(max_value, param_max)

	var span: float = max_value - min_value
	if span <= 0.0001:
		span = 2.0 if (param and param.step > 0.0 and param.step <= 0.05) else 20.0

	var center: float = (min_value + max_value) * 0.5
	var half_span: float = span * 0.6
	graph_value_range.x = center - half_span
	graph_value_range.y = center + half_span
	y_axis.queue_redraw()


func _update_graph_size() -> void:
	var duration: int = clip.duration if clip else 0
	graph.custom_minimum_size.x = maxf(scroll.size.x, float(duration) * current_zoom_x)


#--- Keyframes & handle helpers ---

func _get_storage_components(component: String = current_component) -> Array[String]:
	return ["x", "y"] if component == "xy" else [component]


func _get_lookup_component(component: String = current_component) -> String:
	return "x" if component == "xy" else component


func _get_handle_for_frame(frame_nr: int, component: String = current_component) -> Vector4:
	var lookup_component: String = _get_lookup_component(component)
	if effect.keyframe_handles.has(current_param_id):
		var param_handles: Dictionary = effect.keyframe_handles[current_param_id] as Dictionary
		if param_handles.has(lookup_component):
			var component_handles: Dictionary = param_handles[lookup_component] as Dictionary
			if component_handles.has(frame_nr):
				return component_handles[frame_nr] as Vector4
	return Vector4(0.33, 0.0, 0.33, 0.0)


func _set_handle_for_frame(frame_nr: int, handle_value: Vector4, component: String = current_component) -> void:
	if not effect.keyframe_handles.has(current_param_id):
		effect.keyframe_handles[current_param_id] = {}
	var param_handles: Dictionary = effect.keyframe_handles[current_param_id] as Dictionary

	for storage_component: String in _get_storage_components(component):
		if not param_handles.has(storage_component):
			var typed_handles: Dictionary[int, Vector4] = {}
			param_handles[storage_component] = typed_handles
		(param_handles[storage_component] as Dictionary)[frame_nr] = handle_value


func _get_sorted_keyframes() -> Array[int]:
	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	var sorted_frames: Array[int] = []
	for key: int in param_keyframes.keys():
		sorted_frames.append(key)
	sorted_frames.sort()
	return sorted_frames


func _get_y_ticks() -> Array[float]:
	var param: EffectParam = _get_current_param()
	var default_value: float = _get_component_value(param.default_value) if param else 0.0
	var range_value: float = graph_value_range.y - graph_value_range.x
	if range_value <= 0.0:
		return [default_value]

	var raw_step: float = range_value / 6.0
	var magnitude: float = pow(10.0, floorf(log(raw_step) / log(10.0)))
	var relative_step: float = raw_step / magnitude
	var step_value: float = magnitude
	if relative_step >= 5.0:
		step_value *= 5.0
	elif relative_step >= 2.0:
		step_value *= 2.0

	var ticks: Array[float] = []
	var current_value: float = default_value
	while current_value <= graph_value_range.y:
		ticks.append(current_value)
		current_value += step_value

	current_value = default_value - step_value
	while current_value >= graph_value_range.x:
		ticks.append(current_value)
		current_value -= step_value
	return ticks


func _capture_param_state() -> Dictionary:
	var keyframes_copy: Dictionary = {}
	if effect.keyframes.has(current_param_id):
		keyframes_copy = (effect.keyframes[current_param_id] as Dictionary).duplicate(true)

	var handles_copy: Dictionary = {}
	if effect.keyframe_handles.has(current_param_id):
		var source_handles: Dictionary = effect.keyframe_handles[current_param_id] as Dictionary
		for component_key: String in source_handles:
			handles_copy[component_key] = (source_handles[component_key] as Dictionary).duplicate(true)

	var transitions_copy: Dictionary = {}
	if effect.keyframe_transitions.has(current_param_id):
		transitions_copy = (effect.keyframe_transitions[current_param_id] as Dictionary).duplicate(true)
	return {"keyframes": keyframes_copy, "handles": handles_copy, "transitions": transitions_copy}


func _restore_param_state(state: Dictionary) -> void:
	_swap_param_state(
			effect,
			current_param_id,
			state["keyframes"] as Dictionary,
			state["handles"] as Dictionary,
			state["transitions"] as Dictionary,
			false)


static func _swap_param_state(target_effect: Effect, param_id: String, param_keyframes: Dictionary, param_handles: Dictionary, param_transitions: Dictionary, emit_update: bool = true) -> void:
	if param_keyframes.is_empty():
		target_effect.keyframes.erase(param_id)
	else:
		target_effect.keyframes[param_id] = param_keyframes.duplicate(true)

	if param_handles.is_empty():
		target_effect.keyframe_handles.erase(param_id)
	else:
		var cloned_handles: Dictionary = {}
		for component_key: String in param_handles:
			cloned_handles[component_key] = (param_handles[component_key] as Dictionary).duplicate(true)
		target_effect.keyframe_handles[param_id] = cloned_handles

	if param_transitions.is_empty():
		target_effect.keyframe_transitions.erase(param_id)
	else:
		target_effect.keyframe_transitions[param_id] = param_transitions.duplicate(true)

	target_effect._cache_dirty = true
	Project.unsaved_changes = true
	if emit_update:
		EffectsHandler.effects_updated.emit()


#--- Mapping Helpers ---

func _frame_to_x(frame_nr: float) -> float:
	return frame_nr * current_zoom_x


func _value_to_y(value: float) -> float:
	if graph_value_range.y == graph_value_range.x:
		return graph.size.y / 2.0
	return graph.size.y - ((value - graph_value_range.x) / (graph_value_range.y - graph_value_range.x)) * graph.size.y


func _x_to_frame(x_position: float) -> float:
	return x_position / current_zoom_x


func _y_to_value(y_position: float) -> float:
	if graph_value_range.y == graph_value_range.x:
		return graph_value_range.x
	return graph_value_range.x + ((graph.size.y - y_position) / graph.size.y) * (graph_value_range.y - graph_value_range.x)


func _get_current_param() -> EffectParam:
	for param: EffectParam in effect.params:
		if param.id == current_param_id:
			return param
	return null


func _get_component_value(value: Variant, component: String = current_component) -> float:
	if component in ["x", "xy"]:
		return value.x as float
	if component == "y":
		return value.y as float
	return value as float


func _set_component_value(original_value: Variant, new_component_value: float, component: String = current_component) -> Variant:
	if component == "xy":
		if typeof(original_value) == TYPE_VECTOR2I:
			var rounded_val: int = roundi(new_component_value)
			return Vector2i(rounded_val, rounded_val)
		return Vector2(new_component_value, new_component_value)
	elif component == "x":
		if typeof(original_value) == TYPE_VECTOR2I:
			return Vector2i(roundi(new_component_value), original_value.y as int)
		return Vector2(new_component_value, original_value.y as float)
	elif component == "y":
		if typeof(original_value) == TYPE_VECTOR2I:
			return Vector2i(original_value.x as int, roundi(new_component_value))
		return Vector2(original_value.x as float, new_component_value)

	if typeof(original_value) == TYPE_INT:
		return roundi(new_component_value)
	return new_component_value


#region:--- Input handling ---

func _on_graph_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		_on_graph_mouse_button(event as InputEventMouseButton)
	elif event is InputEventMouseMotion:
		_on_graph_mouse_motion(event as InputEventMouseMotion)
	elif event is InputEventMagnifyGesture:
		_on_graph_magnify_gesture(event as InputEventMagnifyGesture)
	elif event is InputEventPanGesture:
		_on_graph_pan_gesture(event as InputEventPanGesture)


func _on_graph_mouse_button(event: InputEventMouseButton) -> void:
	if event.is_command_or_control_pressed() and event.shift_pressed and event.pressed:
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_LEFT]:
			_zoom_y_axis(1.0 / ZOOM_STEP)
			graph.accept_event()
			return
		elif event.button_index in [MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_RIGHT]:
			_zoom_y_axis(ZOOM_STEP)
			graph.accept_event()
			return

	if not event.is_command_or_control_pressed() and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT]:
		var scroll_factor: float = event.factor if event.factor > 0.0 else 1.0
		var scroll_direction: float = -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_LEFT else 1.0
		if scroll.scroll_horizontal_by_default:
			if OS.get_name() == "macOS" and event.shift_pressed:
				var parent_scroll: ScrollContainer = _get_parent_scroll_container()
				if parent_scroll:
					var vertical_scroll_step: float = parent_scroll.scroll_vertical_custom_step
					if vertical_scroll_step <= 0.0:
						vertical_scroll_step = parent_scroll.get_v_scroll_bar().page / 8.0
					parent_scroll.scroll_vertical = maxi(0, parent_scroll.scroll_vertical + roundi(scroll_direction * vertical_scroll_step * scroll_factor))
					graph.accept_event()
				return
			elif not event.shift_pressed:
				var horizontal_scroll_step: float = scroll.scroll_horizontal_custom_step
				if horizontal_scroll_step <= 0.0:
					horizontal_scroll_step = scroll.get_h_scroll_bar().page / 8.0
				scroll.scroll_horizontal = maxi(0, scroll.scroll_horizontal + roundi(scroll_direction * horizontal_scroll_step * scroll_factor))
				graph.accept_event()
				return
		elif OS.get_name() == "macOS" and event.shift_pressed:
			var horizontal_scroll_step: float = scroll.scroll_horizontal_custom_step
			if horizontal_scroll_step <= 0.0:
				horizontal_scroll_step = scroll.get_h_scroll_bar().page / 8.0
			scroll.scroll_horizontal = maxi(0, scroll.scroll_horizontal + roundi(scroll_direction * horizontal_scroll_step * scroll_factor))
			graph.accept_event()
			return

	if event.is_action_pressed("timeline_zoom_in", false, true):
		_zoom_at_mouse(ZOOM_STEP)
		graph.accept_event()
		return
	elif event.is_action_pressed("timeline_zoom_out", false, true):
		_zoom_at_mouse(1.0 / ZOOM_STEP)
		graph.accept_event()
		return

	if event.button_index == MOUSE_BUTTON_LEFT:
		_on_graph_mouse_button_left(event)
	elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		if hovered_type == HoverType.KEYFRAME and hovered_frame > 0:
			_on_graph_mouse_button_right()

	if event.is_pressed() and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		graph.accept_event()
		get_window().gui_release_focus()


func _on_graph_mouse_button_left(event: InputEventMouseButton) -> void:
	if not clip:
		return
	elif event.double_click:
		if hovered_type == HoverType.KEYFRAME:
			selected_keyframe = hovered_frame
			_update_keyframe_spinboxes()
			graph.queue_redraw()
			return
		elif hovered_type != HoverType.NONE:
			return

		var frame_nr: int = clampi(roundi(_x_to_frame(event.position.x)), 0, maxi(0, clip.duration - 1))
		var param: EffectParam = _get_current_param()
		if param:
			var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
			if param_keyframes.has(frame_nr):
				selected_keyframe = frame_nr
				_update_keyframe_spinboxes()
				graph.queue_redraw()
				return

			var old_state: Dictionary = _capture_param_state()
			var new_keyframe_value: Variant = effect.get_value(param, frame_nr)
			if not effect.keyframes.has(current_param_id):
				var typed_dict: Dictionary[int, Variant] = {}
				effect.keyframes[current_param_id] = typed_dict

			var sorted_before: Array[int] = _get_sorted_keyframes()
			var prev_frame: int = -1
			var next_frame: int = -1
			for key: int in sorted_before:
				if key < frame_nr:
					prev_frame = key
				elif key > frame_nr:
					next_frame = key
					break

			if prev_frame != -1 and next_frame != -1:
				var components: Array[String] = [""]
				if typeof(param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
					components = ["x", "y"]
				for component: String in components:
					effect.split_curve_part(current_param_id, component, prev_frame, frame_nr, next_frame)
			else:
				effect.check_frame_curve_handles(current_param_id, frame_nr, Settings.get_default_keyframe_type())

			effect.keyframes[current_param_id][frame_nr] = new_keyframe_value
			if not effect.keyframe_transitions.has(current_param_id):
				var typed_transitions: Dictionary[int, int] = {}
				effect.keyframe_transitions[current_param_id] = typed_transitions
			effect.keyframe_transitions[current_param_id][frame_nr] = Settings.get_default_keyframe_type()

			var new_state: Dictionary = _capture_param_state()
			_restore_param_state(old_state)

			UndoManager.create_action(tr("Add Keyframe"))
			UndoManager.add_do(_swap_param_state.bind(
					effect, current_param_id,
					new_state["keyframes"] as Dictionary,
					new_state["handles"] as Dictionary,
					new_state["transitions"] as Dictionary))
			UndoManager.add_undo(_swap_param_state.bind(
					effect, current_param_id,
					old_state["keyframes"] as Dictionary,
					old_state["handles"] as Dictionary,
					old_state["transitions"] as Dictionary))
			UndoManager.commit_action()

			selected_keyframe = frame_nr
			drag_mode = HoverType.NONE
			_is_scrubbing = false
			_update_keyframe_spinboxes()
			graph.queue_redraw()
			graph.accept_event()
	elif event.pressed:
		if hovered_type != HoverType.NONE:
			var start_state: Dictionary = _capture_param_state()
			drag_mode = hovered_type
			drag_frame = hovered_frame
			drag_start_frame = hovered_frame
			drag_start_keyframes = start_state["keyframes"] as Dictionary
			drag_start_handles = start_state["handles"] as Dictionary
			drag_start_transitions = start_state["transitions"] as Dictionary
			if drag_mode == HoverType.KEYFRAME:
				selected_keyframe = drag_frame
				_update_keyframe_spinboxes()
		else:
			drag_mode = HoverType.NONE
			selected_keyframe = -1
			_update_keyframe_spinboxes()
			_is_scrubbing = true
			if EditorCore.is_playing and Settings.get_module_setting("core_timeline_panel", "pause_after_drag", false):
				EditorCore.is_playing = false
			var frame_nr: int = clampi(roundi(_x_to_frame(event.position.x)), 0, maxi(0, clip.duration - 1))
			EditorCore.scrub_to_frame(clip.start + frame_nr)
		graph.queue_redraw()
	else:
		if drag_mode in [HoverType.KEYFRAME, HoverType.HANDLE_IN, HoverType.HANDLE_OUT]:
			drag_mode = HoverType.NONE
			var final_state: Dictionary = _capture_param_state()
			var new_keyframes: Dictionary = final_state["keyframes"] as Dictionary
			var new_handles: Dictionary = final_state["handles"] as Dictionary
			var new_transitions: Dictionary = final_state["transitions"] as Dictionary

			if new_keyframes != drag_start_keyframes or new_handles != drag_start_handles or new_transitions != drag_start_transitions:
				_swap_param_state(effect, current_param_id, drag_start_keyframes, drag_start_handles, drag_start_transitions, false)
				UndoManager.create_action(tr("Edit Keyframe Curve"))
				UndoManager.add_do(_swap_param_state.bind(
						effect, current_param_id, new_keyframes, new_handles, new_transitions))
				UndoManager.add_undo(_swap_param_state.bind(
						effect, current_param_id, drag_start_keyframes, drag_start_handles, drag_start_transitions))
				UndoManager.commit_action()
		elif _is_scrubbing:
			EditorCore.finish_scrub()
		drag_mode = HoverType.NONE
		hovered_frame = -1
		hovered_type = HoverType.NONE
		_is_scrubbing = false


func _on_graph_mouse_button_right() -> void:
	var old_state: Dictionary = _capture_param_state()
	var frame_to_delete: int = hovered_frame

	if effect.keyframes.has(current_param_id):
		(effect.keyframes[current_param_id] as Dictionary).erase(frame_to_delete)
	if effect.keyframe_transitions.has(current_param_id):
		(effect.keyframe_transitions[current_param_id] as Dictionary).erase(frame_to_delete)
	effect.remove_frame_curve_handles(current_param_id, frame_to_delete)

	var new_state: Dictionary = _capture_param_state()
	_restore_param_state(old_state)

	UndoManager.create_action(tr("Delete Keyframe"))
	UndoManager.add_do(_swap_param_state.bind(
			effect, current_param_id,
			new_state["keyframes"] as Dictionary,
			new_state["handles"] as Dictionary,
			new_state["transitions"] as Dictionary))
	UndoManager.add_undo(_swap_param_state.bind(
			effect, current_param_id,
			old_state["keyframes"] as Dictionary,
			old_state["handles"] as Dictionary,
			old_state["transitions"] as Dictionary))
	UndoManager.commit_action()

	if selected_keyframe == frame_to_delete:
		selected_keyframe = -1
	hovered_type = HoverType.NONE
	hovered_frame = -1
	_update_keyframe_spinboxes()
	graph.queue_redraw()


func _on_graph_mouse_motion(event: InputEventMouseMotion) -> void:
	if not clip:
		return
	elif event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
		scroll.scroll_horizontal = maxi(0, roundi(float(scroll.scroll_horizontal) - event.relative.x))
		if not is_zero_approx(event.relative.y) and graph.size.y > 0.0:
			var value_span: float = graph_value_range.y - graph_value_range.x
			var value_delta: float = (event.relative.y / graph.size.y) * value_span
			graph_value_range.x += value_delta
			graph_value_range.y += value_delta
			y_axis.queue_redraw()
			graph.queue_redraw()
		graph.accept_event()
		return

	if drag_mode == HoverType.NONE and not _is_scrubbing:
		_hit_test(event.position)
	elif _is_scrubbing:
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			var frame_nr: int = clampi(roundi(_x_to_frame(event.position.x)), 0, maxi(0, clip.duration - 1))
			EditorCore.scrub_to_frame(clip.start + frame_nr)
		else:
			_is_scrubbing = false
			EditorCore.finish_scrub()
	elif drag_mode == HoverType.KEYFRAME:
		var new_frame: int = roundi(_x_to_frame(event.position.x))
		if drag_start_frame == 0:
			new_frame = 0
		if Utils.is_command_or_control_key_pressed():
			new_frame = drag_start_frame

		var sorted_frames: Array[int] = _get_sorted_keyframes()
		var index: int = sorted_frames.find(drag_frame)
		var min_frame: int = sorted_frames[index - 1] + 1 if index > 0 else 0
		var max_frame: int = sorted_frames[index + 1] - 1 if index < sorted_frames.size() - 1 else maxi(0, clip.duration - 1)
		new_frame = clampi(new_frame, min_frame, maxi(min_frame, max_frame))

		var new_value: float = _y_to_value(event.position.y)
		var param: EffectParam = _get_current_param()
		if param:
			if param.min_value != null:
				new_value = maxf(new_value, _get_component_value(param.min_value))
			if param.max_value != null:
				new_value = minf(new_value, _get_component_value(param.max_value))

		_move_keyframe_and_value(drag_frame, new_frame, new_value)
		drag_frame = new_frame
		selected_keyframe = new_frame
		effect._cache_dirty = true
		_update_keyframe_spinboxes()
		graph.queue_redraw()
		EffectsHandler.effects_updated.emit()
	elif drag_mode in [HoverType.HANDLE_IN, HoverType.HANDLE_OUT]:
		var sorted_keyframes: Array[int] = _get_sorted_keyframes()
		var index: int = sorted_keyframes.find(drag_frame)
		var frame_nr: int = drag_frame
		var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
		if not param_keyframes.has(frame_nr):
			return

		var value: float = _get_component_value(param_keyframes[frame_nr])
		var handle_data: Vector4 = _get_handle_for_frame(frame_nr)

		if drag_mode == HoverType.HANDLE_OUT and index < sorted_keyframes.size() - 1:
			var next_frame: int = sorted_keyframes[index + 1]
			var frame_distance: float = float(next_frame - frame_nr)
			var mouse_frame: float = _x_to_frame(event.position.x)
			var mouse_value: float = _y_to_value(event.position.y)
			var out_handle_x: float = (mouse_frame - float(frame_nr)) / frame_distance if frame_distance != 0.0 else 0.33
			var out_handle_y: float = mouse_value - value
			handle_data.z = clampf(out_handle_x, 0.0, 1.0)
			handle_data.w = out_handle_y
		elif drag_mode == HoverType.HANDLE_IN and index > 0:
			var prev_frame: int = sorted_keyframes[index - 1]
			var frame_distance: float = float(frame_nr - prev_frame)
			var mouse_frame: float = _x_to_frame(event.position.x)
			var mouse_value: float = _y_to_value(event.position.y)
			var in_handle_x: float = (float(frame_nr) - mouse_frame) / frame_distance if frame_distance != 0.0 else 0.33
			var in_handle_y: float = mouse_value - value
			handle_data.x = clampf(in_handle_x, 0.0, 1.0)
			handle_data.y = in_handle_y
		_set_handle_for_frame(frame_nr, handle_data)
		effect._cache_dirty = true
		graph.queue_redraw()
		EffectsHandler.effects_updated.emit()

#endregion


func _move_keyframe_and_value(old_frame: int, new_frame: int, new_component_value: float) -> void:
	if not effect.keyframes.has(current_param_id):
		return

	var param_keyframes: Dictionary = effect.keyframes[current_param_id] as Dictionary
	if not param_keyframes.has(old_frame):
		return

	var updated_value: Variant = _set_component_value(param_keyframes[old_frame], new_component_value)
	if new_frame != old_frame:
		param_keyframes.erase(old_frame)
	param_keyframes[new_frame] = updated_value

	if new_frame != old_frame:
		if effect.keyframe_transitions.has(current_param_id):
			var param_transitions: Dictionary = effect.keyframe_transitions[current_param_id] as Dictionary
			if param_transitions.has(old_frame):
				var old_transition: int = param_transitions[old_frame] as int
				param_transitions.erase(old_frame)
				param_transitions[new_frame] = old_transition

		if effect.keyframe_handles.has(current_param_id):
			var param_handles: Dictionary = effect.keyframe_handles[current_param_id] as Dictionary
			for component_key: String in param_handles:
				var component_handles: Dictionary = param_handles[component_key] as Dictionary
				if component_handles.has(old_frame):
					var moved_handle: Vector4 = component_handles[old_frame] as Vector4
					component_handles.erase(old_frame)
					component_handles[new_frame] = moved_handle


func _hit_test(mouse_pos: Vector2) -> void:
	var best_distance: float = 12.0
	var best_type: HoverType = HoverType.NONE
	var best_frame: int = -1

	var keyframes: Array[int] = _get_sorted_keyframes()
	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	for i: int in keyframes.size():
		var frame_nr: int = keyframes[i]
		var value: float = _get_component_value(param_keyframes[frame_nr])
		var keyframe_position: Vector2 = Vector2(_frame_to_x(float(frame_nr)), _value_to_y(value))
		var handle_data: Vector4 = _get_handle_for_frame(frame_nr)
		if frame_nr == selected_keyframe:
			if i > 0:
				var prev_frame: int = keyframes[i - 1]
				var frame_distance: float = float(frame_nr - prev_frame)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(float(frame_nr) - handle_data.x * frame_distance),
						_value_to_y(value + handle_data.y))
				var handle_distance_in: float = mouse_pos.distance_to(handle_position)
				if handle_distance_in < best_distance:
					best_distance = handle_distance_in
					best_type = HoverType.HANDLE_IN
					best_frame = frame_nr
			if i < keyframes.size() - 1:
				var next_frame: int = keyframes[i + 1]
				var frame_distance: float = float(next_frame - frame_nr)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(float(frame_nr) + handle_data.z * frame_distance),
						_value_to_y(value + handle_data.w))
				var handle_distance_out: float = mouse_pos.distance_to(handle_position)
				if handle_distance_out < best_distance:
					best_distance = handle_distance_out
					best_type = HoverType.HANDLE_OUT
					best_frame = frame_nr
		var handle_distance: float = mouse_pos.distance_to(keyframe_position)
		if handle_distance < best_distance:
			best_distance = handle_distance
			best_type = HoverType.KEYFRAME
			best_frame = frame_nr
	if hovered_type != best_type or hovered_frame != best_frame:
		hovered_type = best_type
		hovered_frame = best_frame
		graph.queue_redraw()
		if hovered_type != HoverType.NONE:
			graph.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		else:
			graph.mouse_default_cursor_shape = Control.CURSOR_ARROW


func _setup_spinbox_input(spinbox: SpinBox) -> void:
	var scroll_handler: Callable = func(event: InputEvent) -> void:
			if not spinbox.editable:
				return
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
	spinbox.get_line_edit().text_submitted.connect(func(_new_text: String) -> void:
			spinbox.get_line_edit().release_focus.call_deferred())


func _update_keyframe_spinboxes() -> void:
	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	var param: EffectParam = _get_current_param()
	frame_spinbox.set_block_signals(true)
	value_spinbox.set_block_signals(true)
	if selected_keyframe == -1 or not param_keyframes.has(selected_keyframe) or param == null:
		selected_keyframe = -1
		frame_spinbox.editable = false
		frame_spinbox.min_value = 0.0
		frame_spinbox.max_value = float(maxi(0, clip.duration - 1)) if clip else 0.0
		frame_spinbox.set_value_no_signal(0.0)

		value_spinbox.editable = false
		value_spinbox.allow_lesser = true
		value_spinbox.allow_greater = true
		value_spinbox.rounded = false
		value_spinbox.step = 0.01
		value_spinbox.set_value_no_signal(0.0)

		frame_spinbox.set_block_signals(false)
		value_spinbox.set_block_signals(false)
		return

	var sorted_frames: Array[int] = _get_sorted_keyframes()
	var keyframe_index: int = sorted_frames.find(selected_keyframe)
	var min_frame: int = sorted_frames[keyframe_index - 1] + 1 if keyframe_index > 0 else 0
	var max_frame: int = maxi(min_frame,
			sorted_frames[keyframe_index + 1] - 1
			if keyframe_index < sorted_frames.size() - 1
			else maxi(0, (clip.duration if clip else 1) - 1))
	frame_spinbox.allow_lesser = false
	frame_spinbox.allow_greater = false
	frame_spinbox.step = 1.0
	frame_spinbox.custom_arrow_step = 1.0
	frame_spinbox.min_value = 0.0
	frame_spinbox.max_value = float(maxi(0, (clip.duration if clip else 1) - 1))
	if selected_keyframe == 0:
		frame_spinbox.min_value = 0.0
		frame_spinbox.max_value = 0.0
		frame_spinbox.editable = false
	else:
		frame_spinbox.min_value = float(min_frame)
		frame_spinbox.max_value = float(max_frame)
		frame_spinbox.editable = min_frame < max_frame
	frame_spinbox.set_value_no_signal(float(selected_keyframe))

	var is_integer_param: bool = typeof(param.default_value) in [TYPE_INT, TYPE_VECTOR2I]
	var min_value: float = _get_component_value(param.min_value) if param.min_value != null else -100000.0
	var max_value: float = _get_component_value(param.max_value) if param.max_value != null else 100000.0
	value_spinbox.allow_lesser = param.min_value == null
	value_spinbox.allow_greater = param.max_value == null
	value_spinbox.rounded = is_integer_param
	value_spinbox.step = param.step if param.step > 0.0 else (1.0 if is_integer_param else 0.01)
	value_spinbox.custom_arrow_step = value_spinbox.step
	value_spinbox.min_value = -100000.0
	value_spinbox.max_value = 100000.0
	value_spinbox.min_value = minf(min_value, max_value)
	value_spinbox.max_value = maxf(min_value, max_value)
	value_spinbox.editable = true
	value_spinbox.set_value_no_signal(_get_component_value(param_keyframes[selected_keyframe]))

	frame_spinbox.set_block_signals(false)
	value_spinbox.set_block_signals(false)


func _on_frame_spinbox_value_changed(value: float) -> void:
	if frame_spinbox.get_line_edit().has_focus():
		frame_spinbox.get_line_edit().release_focus()
	if selected_keyframe <= 0 or not clip:
		_update_keyframe_spinboxes()
		return

	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	if not param_keyframes.has(selected_keyframe):
		_update_keyframe_spinboxes()
		return

	var sorted_frames: Array[int] = _get_sorted_keyframes()
	var keyframe_index: int = sorted_frames.find(selected_keyframe)
	var min_frame: int = sorted_frames[keyframe_index - 1] + 1 if keyframe_index > 0 else 0
	var max_frame: int = maxi(min_frame,
			sorted_frames[keyframe_index + 1] - 1
			if keyframe_index < sorted_frames.size() - 1
			else maxi(0, clip.duration - 1))
	var new_frame: int = clampi(roundi(value), min_frame, max_frame)
	if new_frame == selected_keyframe:
		_update_keyframe_spinboxes()
		return

	var old_state: Dictionary = _capture_param_state()
	var current_value: float = _get_component_value(param_keyframes[selected_keyframe])
	_move_keyframe_and_value(selected_keyframe, new_frame, current_value)
	var new_state: Dictionary = _capture_param_state()
	_restore_param_state(old_state)

	selected_keyframe = new_frame
	UndoManager.create_action(tr("Move Keyframe"))
	UndoManager.add_do(_swap_param_state.bind(
			effect, current_param_id,
			new_state["keyframes"] as Dictionary,
			new_state["handles"] as Dictionary,
			new_state["transitions"] as Dictionary))
	UndoManager.add_undo(_swap_param_state.bind(
			effect, current_param_id,
			old_state["keyframes"] as Dictionary,
			old_state["handles"] as Dictionary,
			old_state["transitions"] as Dictionary))
	UndoManager.commit_action()


func _on_value_spinbox_value_changed(value: float) -> void:
	if value_spinbox.get_line_edit().has_focus():
		value_spinbox.get_line_edit().release_focus()

	var param: EffectParam = _get_current_param()
	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	if selected_keyframe == -1 or param == null or not param_keyframes.has(selected_keyframe):
		_update_keyframe_spinboxes()
		return

	var clamped_value: float = value
	if param.min_value != null:
		clamped_value = maxf(clamped_value, _get_component_value(param.min_value))
	if param.max_value != null:
		clamped_value = minf(clamped_value, _get_component_value(param.max_value))
	if typeof(param.default_value) in [TYPE_INT, TYPE_VECTOR2I]:
		clamped_value = float(roundi(clamped_value))

	var old_value: float = _get_component_value(param_keyframes[selected_keyframe])
	if is_equal_approx(old_value, clamped_value):
		_update_keyframe_spinboxes()
		return

	var old_state: Dictionary = _capture_param_state()
	_move_keyframe_and_value(selected_keyframe, selected_keyframe, clamped_value)
	var new_state: Dictionary = _capture_param_state()
	_restore_param_state(old_state)

	var action_name: String = "Edit Keyframe Value_%s_%s_%d" % [current_param_id, current_component, selected_keyframe]
	UndoManager.create_action(action_name, UndoRedo.MERGE_ENDS)
	UndoManager.add_do(_swap_param_state.bind(
			effect, current_param_id,
			new_state["keyframes"] as Dictionary,
			new_state["handles"] as Dictionary,
			new_state["transitions"] as Dictionary))
	UndoManager.add_undo(_swap_param_state.bind(
			effect, current_param_id,
			old_state["keyframes"] as Dictionary,
			old_state["handles"] as Dictionary,
			old_state["transitions"] as Dictionary))
	UndoManager.commit_action()


func _on_graph_magnify_gesture(event: InputEventMagnifyGesture) -> void:
	if not is_equal_approx(event.factor, 1.0):
		_zoom_at_mouse(event.factor)
	graph.accept_event()


func _on_graph_pan_gesture(event: InputEventPanGesture) -> void:
	if not event.is_command_or_control_pressed():
		return

	var pan_delta: float = event.delta.y if absf(event.delta.y) >= absf(event.delta.x) else event.delta.x
	if event.shift_pressed:
		if not is_zero_approx(pan_delta):
			_zoom_y_axis(pow(ZOOM_STEP, clampf(pan_delta, -PAN_ZOOM_DELTA_CLAMP, PAN_ZOOM_DELTA_CLAMP)))
		graph.accept_event()
	elif not is_zero_approx(pan_delta):
		_zoom_at_mouse(pow(ZOOM_STEP, clampf(-pan_delta, -PAN_ZOOM_DELTA_CLAMP, PAN_ZOOM_DELTA_CLAMP)))
		graph.accept_event()
	else:
		graph.accept_event()


func _zoom_at_mouse(factor: float) -> void:
	var old_zoom: float = current_zoom_x
	var new_zoom: float = clampf(current_zoom_x * factor, ZOOM_MIN, ZOOM_MAX)
	if not is_equal_approx(old_zoom, new_zoom):
		var mouse_viewport_offset: float = clampf(
				graph.get_global_mouse_position().x - scroll.global_position.x,
				0.0,
				scroll.size.x)
		var absolute_x: float = float(scroll.scroll_horizontal) + mouse_viewport_offset
		var zoom_ratio: float = new_zoom / old_zoom
		var new_absolute_x: float = absolute_x * zoom_ratio
		var target_scroll: int = maxi(0, int(new_absolute_x - mouse_viewport_offset))

		current_zoom_x = new_zoom
		_update_graph_size()

		var max_scroll: int = maxi(0, int(graph.custom_minimum_size.x - scroll.size.x))
		var clamped_target: int = clampi(target_scroll, 0, max_scroll)
		scroll.scroll_horizontal = clamped_target
		graph.queue_redraw()
		_update_scroll.call_deferred(clamped_target)


func _zoom_y_axis(factor: float) -> void:
	var current_span: float = graph_value_range.y - graph_value_range.x
	if current_span <= 0.0001:
		current_span = 1.0
	var new_span: float = clampf(current_span * factor, 0.01, 1000000.0)
	var center: float = (graph_value_range.x + graph_value_range.y) * 0.5
	graph_value_range.x = center - (new_span * 0.5)
	graph_value_range.y = center + (new_span * 0.5)
	y_axis.queue_redraw()
	graph.queue_redraw()


func _zoom_to_fit() -> void:
	if clip and clip.duration > 0 and scroll.size.x > 0.0:
		current_zoom_x = clampf(scroll.size.x / float(clip.duration), ZOOM_MIN, ZOOM_MAX)
		_update_bounds()
		_update_graph_size()
		scroll.scroll_horizontal = 0
		graph.queue_redraw()


func _focus_on_playhead() -> void:
	if clip:
		var playhead_frame_nr: float = clampf(float(EditorCore.visual_frame_nr - clip.start), 0.0, float(clip.duration))
		var playhead_x: float = _frame_to_x(playhead_frame_nr)
		var max_scroll: int = maxi(0, int(graph.custom_minimum_size.x - scroll.size.x))
		scroll.scroll_horizontal = clampi(int(playhead_x - (scroll.size.x / 2.0)), 0, max_scroll)


func _get_parent_scroll_container() -> ScrollContainer:
	var parent_node: Node = get_parent()
	while parent_node:
		if parent_node is ScrollContainer:
			return parent_node as ScrollContainer
		parent_node = parent_node.get_parent()
	return null


func _update_scroll(target_scroll: int) -> void:
	scroll.scroll_horizontal = target_scroll


#region:--- Drawing logic ---

func _on_y_axis_draw() -> void:
	y_axis.draw_rect(Rect2(Vector2.ZERO, y_axis.size), Color(0.1, 0.1, 0.1))
	y_axis.draw_line(Vector2(y_axis.size.x - 1, 0), Vector2(y_axis.size.x - 1, y_axis.size.y), Color(1, 1, 1, 0.3), 1.0)
	if graph_value_range.y > graph_value_range.x:
		var param: EffectParam = _get_current_param()
		var default_value: float = _get_component_value(param.default_value) if param else 0.0
		var font: Font = ThemeDB.fallback_font
		var font_size: int = 10
		for value: float in _get_y_ticks():
			var y: float = _value_to_y(value)
			var text: String = str(snappedf(value, 0.01))
			var draw_y: float = clampf(y + 4, font_size, y_axis.size.y - 2)

			var is_default_value: bool = is_equal_approx(value, default_value)
			var color: Color = Color.WHITE if is_default_value else Color(1, 1, 1, 0.6)
			y_axis.draw_string(font, Vector2(2, draw_y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
			y_axis.draw_line(Vector2(y_axis.size.x - 6, y), Vector2(y_axis.size.x, y), color, 1.0)


func _on_graph_draw() -> void:
	if not clip or not effect:
		return

	graph.draw_rect(Rect2(Vector2.ZERO, graph.size), Color(0.05, 0.05, 0.05))

	var fps: float = Project.data.framerate
	var major_step: int = maxi(1, int(fps))
	var minor_step: int = maxi(1, int(fps / 5.0))
	for frame_nr: int in range(0, clip.duration + 1, minor_step):
		var x: float = _frame_to_x(float(frame_nr))
		if frame_nr % major_step == 0:
			graph.draw_line(Vector2(x, 0), Vector2(x, graph.size.y), Color(1, 1, 1, 0.2), 2.0)
		else:
			graph.draw_line(Vector2(x, 0), Vector2(x, graph.size.y), Color(1, 1, 1, 0.05), 1.0)

	var param: EffectParam = _get_current_param()
	var default_value: float = _get_component_value(param.default_value) if param else 0.0
	for value: float in _get_y_ticks():
		var is_default_value: bool = is_equal_approx(value, default_value)
		var color: Color = Color(1, 1, 1, 0.3) if is_default_value else Color(1, 1, 1, 0.05)
		var thickness: float = 2.0 if is_default_value else 1.0
		var y: float = _value_to_y(value)
		graph.draw_line(Vector2(0, y), Vector2(graph.size.x, y), color, thickness)

	var keyframes: Array[int] = _get_sorted_keyframes()
	var param_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}) as Dictionary
	if keyframes.size() > 0:
		var first_frame: int = keyframes[0]
		var first_value: float = _get_component_value(param_keyframes[first_frame])
		if first_frame > 0:
			graph.draw_line(
					Vector2(0, _value_to_y(first_value)),
					Vector2(_frame_to_x(float(first_frame)), _value_to_y(first_value)),
					Color(0.4, 0.6, 1.0, 0.5),
					2.0)

		var screen_points: PackedVector2Array = PackedVector2Array()
		for segment_index: int in keyframes.size() - 1:
			var frame_a: int = keyframes[segment_index]
			var frame_b: int = keyframes[segment_index + 1]
			var value_a: float = _get_component_value(param_keyframes[frame_a])
			var value_b: float = _get_component_value(param_keyframes[frame_b])
			var handle_a: Vector4 = _get_handle_for_frame(frame_a)
			var handle_b: Vector4 = _get_handle_for_frame(frame_b)
			var frame_span: float = float(frame_b - frame_a)
			# X
			var p0_x: float = float(frame_a)
			var p1_x: float = float(frame_a) + handle_a.z * frame_span
			var p2_x: float = float(frame_b) - handle_b.x * frame_span
			var p3_x: float = float(frame_b)
			# Y
			var p0_y: float = value_a
			var p1_y: float = value_a + handle_a.w
			var p2_y: float = value_b + handle_b.y
			var p3_y: float = value_b
			for step_index: int in CURVE_DRAW_SEGMENTS + 1:
				if segment_index > 0 and step_index == 0:
					continue
				var t: float = float(step_index) / float(CURVE_DRAW_SEGMENTS)
				var sample_x: float = Effect._bezier_value(t, p0_x, p1_x, p2_x, p3_x)
				var sample_y: float = Effect._bezier_value(t, p0_y, p1_y, p2_y, p3_y)
				screen_points.append(Vector2(_frame_to_x(sample_x), _value_to_y(sample_y)))
		if screen_points.size() >= 2:
			graph.draw_polyline(screen_points, Color(0.4, 0.6, 1.0), 2.0)
		var last_frame: int = keyframes[-1]
		var last_value: float = _get_component_value(param_keyframes[last_frame])
		graph.draw_line(
				Vector2(_frame_to_x(float(last_frame)), _value_to_y(last_value)),
				Vector2(_frame_to_x(float(clip.duration)), _value_to_y(last_value)),
				Color(0.4, 0.6, 1.0, 0.5),
				2.0)

	for keyframe_index: int in keyframes.size():
		var frame_nr: int = keyframes[keyframe_index]
		var value: float = _get_component_value(param_keyframes[frame_nr])
		var pos: Vector2 = Vector2(_frame_to_x(float(frame_nr)), _value_to_y(value))
		var handle_data: Vector4 = _get_handle_for_frame(frame_nr)
		if frame_nr == selected_keyframe:
			if keyframe_index > 0:
				var previous_frame: int = keyframes[keyframe_index - 1]
				var frame_distance: float = float(frame_nr - previous_frame)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(float(frame_nr) - handle_data.x * frame_distance),
						_value_to_y(value + handle_data.y))
				graph.draw_line(pos, handle_position, Color.YELLOW, 1.0)
				graph.draw_circle(handle_position, 4.0, Color.YELLOW if (hovered_frame == frame_nr and hovered_type == HoverType.HANDLE_IN) else Color.WHITE)

			if keyframe_index < keyframes.size() - 1:
				var next_frame: int = keyframes[keyframe_index + 1]
				var frame_distance: float = float(next_frame - frame_nr)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(float(frame_nr) + handle_data.z * frame_distance),
						_value_to_y(value + handle_data.w))
				graph.draw_line(pos, handle_position, Color.YELLOW, 1.0)
				graph.draw_circle(handle_position, 4.0, Color.YELLOW if (hovered_frame == frame_nr and hovered_type == HoverType.HANDLE_OUT) else Color.WHITE)
		var color: Color = Color.RED if frame_nr == selected_keyframe else Color.WHITE
		if hovered_frame == frame_nr and hovered_type == HoverType.KEYFRAME:
			color = Color.ORANGE
		graph.draw_circle(pos, 5.0, color)
	var playhead_frame_nr: float = float(EditorCore.visual_frame_nr - clip.start)
	if playhead_frame_nr >= 0.0 and playhead_frame_nr <= float(clip.duration):
		var pixels: float = _frame_to_x(playhead_frame_nr)
		graph.draw_line(Vector2(pixels, 0), Vector2(pixels, graph.size.y), Color(1, 0.2, 0.2, 0.8), 2.0)
#endregion
