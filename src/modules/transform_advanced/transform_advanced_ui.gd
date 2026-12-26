extends VBoxContainer


enum HoverType { NONE, KEYFRAME, HANDLE_IN, HANDLE_OUT }


const ZOOM_MIN: float = 0.001
const ZOOM_MAX: float = 200.0
const ZOOM_STEP: float = 1.1

const PAN_ZOOM_DELTA_CLAMP: float = 3.0


@export var param_option: OptionButton
@export var frame_spinbox: SpinBox
@export var value_spinbox: SpinBox
@export var graph: Control
@export var scroll: ScrollContainer
@export var y_axis: Control


var clip: ClipData
var effect: Effect
var is_visual: bool

var current_param_id: String = ""
var current_component: String = ""

var current_zoom_x: float = 5.0
var graph_value_range: Vector2 = Vector2(0.0, 100.0) ## The vertical bar on the left with values.

var selected_keyframe: int = -1
var hovered_type: HoverType = HoverType.NONE
var hovered_frame: int = -1

var drag_mode: HoverType = HoverType.NONE
var drag_frame: int = -1
var drag_start_frame: int = -1
var drag_start_value: float
var drag_start_mouse_pos: Vector2
var drag_start_keyframes: Dictionary
var drag_start_keyframes_advanced: Dictionary

var _is_scrubbing: bool = false



func setup(_effect: Effect, _clip: ClipData, _is_visual: bool) -> void:
	clip = _clip
	effect = _effect
	is_visual = _is_visual

	_rebuild_param_options()
	_setup_spinbox_input(frame_spinbox)
	_setup_spinbox_input(value_spinbox)
	EditorCore.visual_frame_changed.connect(graph.queue_redraw)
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
		_on_param_selected(0)


func _on_module_setting_changed(module_folder: String, setting_id: String, value: Variant) -> void:
	if module_folder == "core_timeline_panel" and setting_id == "scroll_horizontal_by_default":
		_update_scroll_horizontal_by_default(value as bool)


func _update_scroll_horizontal_by_default(value: bool = Settings.get_module_setting("core_timeline_panel", "scroll_horizontal_by_default", true) as bool) -> void:
	scroll.scroll_horizontal_by_default = value


func _unhandled_input(event: InputEvent) -> void:
	if !PopupManager._open_popups.is_empty():
		return

	var focus_owner: Control = get_window().gui_get_focus_owner()
	if !is_visible_in_tree() or !Project.is_loaded or focus_owner is LineEdit or focus_owner is TextEdit:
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
	var previous_param_id: String = current_param_id
	var previous_component: String = current_component
	var selection_changed: bool = false
	param_option.clear()
	var index: int = 0
	var target_selection: int = -1
	for param: EffectParam in effect.params:
		if !param.keyframeable:
			continue

		var value: Variant = param.default_value
		if typeof(value) == TYPE_VECTOR2 or typeof(value) == TYPE_VECTOR2I:
			if param.is_linkable and param.is_linked:
				param_option.add_item(tr(param.nickname), index)
				param_option.set_item_metadata(index, {"id": param.id, "component": "xy"})
				if param.id == previous_param_id:
					target_selection = index
				index += 1
			else:
				param_option.add_item(tr(param.nickname) + " X", index)
				param_option.set_item_metadata(index, {"id": param.id, "component": "x"})
				if param.id == previous_param_id and previous_component in ["x", "xy"]:
					target_selection = index
				index += 1

				param_option.add_item(tr(param.nickname) + " Y", index)
				param_option.set_item_metadata(index, {"id": param.id, "component": "y"})
				if param.id == previous_param_id and previous_component == "y":
					target_selection = index
				index += 1
		else:
			param_option.add_item(tr(param.nickname), index)
			param_option.set_item_metadata(index, {"id": param.id, "component": ""})
			if param.id == previous_param_id:
				target_selection = index
			index += 1

	if param_option.item_count > 0:
		if target_selection == -1:
			target_selection = 0
		param_option.select(target_selection)
		var metadata: Dictionary = param_option.get_item_metadata(target_selection)
		selection_changed = (
				metadata["id"] != previous_param_id
				or metadata["component"] != previous_component)
		current_param_id = metadata["id"]
		current_component = metadata["component"]
		if selection_changed:
			selected_keyframe = -1
			drag_mode = HoverType.NONE
	return selection_changed


func _on_param_selected(index: int) -> void:
	var metadata: Dictionary = param_option.get_item_metadata(index)
	current_param_id = metadata.id
	current_component = metadata.component
	selected_keyframe = -1
	drag_mode = HoverType.NONE

	_sync_from_main_keyframes()
	_update_bounds()
	_update_graph_size()
	_update_keyframe_spinboxes()
	graph.queue_redraw()


func _on_effects_updated() -> void:
	if drag_mode == HoverType.NONE:
		hovered_frame = -1
		hovered_type = HoverType.NONE
		_sync_from_main_keyframes()
		if _rebuild_param_options():
			_update_bounds()
		_get_advanced_keyframes()
		_update_graph_size()
		_update_keyframe_spinboxes()
		graph.queue_redraw()


func _sync_from_main_keyframes() -> void:
	var param: EffectParam = _get_current_param()
	if not param:
		return

	var main_keyframes: Dictionary = effect.keyframes.get(current_param_id, {})
	var components: Array[String] = [""]
	if typeof(param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		components = ["x", "y"]

	var changed: bool = false
	var relative_frame: int = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1))

	var is_integer_param: bool = typeof(param.default_value) in [TYPE_INT, TYPE_VECTOR2I]
	var frames_to_check: Array[int] = [relative_frame]
	if main_keyframes.size() == 1 and main_keyframes.has(0) and 0 not in frames_to_check:
		frames_to_check.append(0)

	for component: String in components:
		var advanced_keyframes: Dictionary = _get_advanced_keyframes(component)
		if main_keyframes.is_empty() and not advanced_keyframes.is_empty():
			advanced_keyframes.clear()
			_set_advanced_keyframes(advanced_keyframes, component)
			changed = true
			continue

		var component_frames: Array[int] = frames_to_check.duplicate()
		for frame_nr: int in advanced_keyframes:
			if frame_nr not in component_frames:
				component_frames.append(frame_nr)

		for check_frame: int in component_frames:
			if not main_keyframes.has(check_frame) and advanced_keyframes.has(check_frame):
				advanced_keyframes.erase(check_frame)
				_set_advanced_keyframes(advanced_keyframes, component)
				changed = true
			elif main_keyframes.has(check_frame):
				var component_value: float = _get_component_value(main_keyframes[check_frame], component)
				if advanced_keyframes.has(check_frame):
					if absf((advanced_keyframes[check_frame]["value"] as float) - component_value) > 0.0001:
						advanced_keyframes[check_frame]["value"] = component_value
						_set_advanced_keyframes(advanced_keyframes, component)
						changed = true
					continue

				var expected_value: float = 0.0
				if advanced_keyframes.is_empty():
					expected_value = _get_component_value(param.default_value, component)
				else:
					var curve: Curve2D = _build_curve2d(component)
					expected_value = _get_y_on_curve(curve, float(check_frame))

				var value_differs: bool = (
						roundi(component_value) != roundi(expected_value)
						if is_integer_param
						else absf(component_value - expected_value) > 0.0001)
				if value_differs:
					advanced_keyframes[check_frame] = {
						"value": component_value,
						"in_x": 0.33, "in_y": 0.0,
						"out_x": 0.33, "out_y": 0.0
					}
					_set_advanced_keyframes(advanced_keyframes, component)
					changed = true
	if changed:
		_bake_keyframes()


func _update_bounds() -> void:
	var param: EffectParam = _get_current_param()
	var default_value: float = _get_component_value(param.default_value) if param else 0.0
	var min_value: float = default_value
	var max_value: float = default_value

	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	for frame_nr: int in advanced_keyframes:
		var value: float = advanced_keyframes[frame_nr]["value"] as float
		min_value = minf(min_value, value)
		max_value = maxf(max_value, value)

	if param and param.min_value != null and param.max_value != null:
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
	graph.custom_minimum_size.x = maxf(scroll.size.x, clip.duration * current_zoom_x)


#--- Keyframes & curve stuff ---

func _get_storage_components(component: String = current_component) -> Array[String]:
	if component == "xy":
		return ["x", "y"]
	return [component]


func _get_advanced_keyframes(component: String = current_component, param_id: String = current_param_id) -> Dictionary:
	var lookup_component: String = "x" if component == "xy" else component
	var hidden_keyframe_id: String = "_adv_" + param_id + "_" + lookup_component
	if not effect.keyframes.has(hidden_keyframe_id):
		var advanced_keyframes: Dictionary = {}
		var velocities: Dictionary = {}
		if "velocities" in effect:
			velocities = effect.get("velocities")
		elif effect.has_meta("velocities"):
			velocities = effect.get_meta("velocities")

		if effect.keyframes.has(param_id):
			var original_keyframes: Dictionary = effect.keyframes[param_id]
			for frame_nr: int in original_keyframes:
				var handle_data: Vector4 = Vector4(0.33, 0.0, 0.33, 0.0)
				var velocity_key: String = param_id + ":" + lookup_component + ":" + str(frame_nr)
				if velocities.has(velocity_key):
					handle_data = velocities[velocity_key]
				elif velocities.has(frame_nr):
					var legacy_handle_data: Vector4 = velocities[frame_nr]
					handle_data = Vector4(legacy_handle_data.x, 0.0, legacy_handle_data.z, 0.0)

				advanced_keyframes[frame_nr] = {
					"value": _get_component_value(original_keyframes[frame_nr], lookup_component),
					"in_x": handle_data.x,
					"in_y": handle_data.y,
					"out_x": handle_data.z,
					"out_y": handle_data.w
				}
		effect.keyframes[hidden_keyframe_id] = advanced_keyframes
	return effect.keyframes[hidden_keyframe_id]


func _set_advanced_keyframes(keyframes: Dictionary, component: String = current_component, param_id: String = current_param_id) -> void:
	for storage_component: String in _get_storage_components(component):
		var hidden_id: String = "_adv_" + param_id + "_" + storage_component
		effect.keyframes[hidden_id] = keyframes.duplicate(true)


func _capture_advanced_state(param_id: String = current_param_id, component: String = current_component) -> Dictionary:
	var state: Dictionary = {}
	for storage_component: String in _get_storage_components(component):
		state[storage_component] = _get_advanced_keyframes(storage_component, param_id).duplicate(true)
	return state


func _restore_advanced_state(state: Dictionary, param_id: String = current_param_id) -> void:
	for storage_component: String in state:
		var hidden_id: String = "_adv_" + param_id + "_" + str(storage_component)
		effect.keyframes[hidden_id] = (state[storage_component] as Dictionary).duplicate(true)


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


func _get_sorted_advanced_keyframes() -> Array[int]:
	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	var keyframes: Array[int] = []
	keyframes.assign(advanced_keyframes.keys())
	keyframes.sort()
	return keyframes


func _build_curve2d(component: String = current_component) -> Curve2D:
	var curve: Curve2D = Curve2D.new()
	var advanced_keyframes: Dictionary = _get_advanced_keyframes(component)
	var sorted_frames: Array = advanced_keyframes.keys()
	sorted_frames.sort()

	for i: int in sorted_frames.size():
		var frame_nr: int = sorted_frames[i]
		var keyframe_data: Dictionary = advanced_keyframes[frame_nr]
		var prev_frame: int = sorted_frames[i-1] if i > 0 else frame_nr
		var next_frame: int = sorted_frames[i+1] if i < sorted_frames.size() - 1 else frame_nr

		var frame_distance_in: float = float(frame_nr - prev_frame)
		var frame_distance_out: float = float(next_frame - frame_nr)
		var handle_position_in: Vector2 = Vector2(-keyframe_data["in_x"] * frame_distance_in as float, keyframe_data["in_y"] as float)
		var handle_position_out: Vector2 = Vector2(keyframe_data["out_x"] * frame_distance_out as float, keyframe_data["out_y"] as float)
		curve.add_point(Vector2(float(frame_nr), keyframe_data["value"] as float), handle_position_in, handle_position_out)
	return curve


func _get_y_on_curve(curve: Curve2D, x: float) -> float:
	var pts: PackedVector2Array = curve.tessellate(8, 0.1)
	if pts.is_empty():
		return 0.0
	elif x <= pts[0].x:
		return pts[0].y
	elif x >= pts[-1].x:
		return pts[-1].y

	for i: int in pts.size() - 1:
		var p1: Vector2 = pts[i]
		var p2: Vector2 = pts[i+1]
		if x >= p1.x and x <= p2.x:
			if p1.x == p2.x:
				return p1.y
			var weight: float = (x - p1.x) / (p2.x - p1.x)
			return lerpf(p1.y, p2.y, weight)
	return pts[-1].y


func _bake_keyframes() -> void:
	var param: EffectParam = _get_current_param()
	if not param:
		return

	var components: Array[String] = [""]
	if typeof(param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		components = ["x", "y"]

	var curves: Dictionary = {}
	var baked_keyframes: Dictionary = {}
	var advanced_keyframes_by_component: Dictionary = {}
	var frame_nr_range: Vector2i = Vector2i(9999999, -1)

	for component: String in components:
		var hidden_id: String = "_adv_" + current_param_id + "_" + component
		if not effect.keyframes.has(hidden_id):
			_get_advanced_keyframes(component)
		var advanced_keyframes: Dictionary = effect.keyframes.get(hidden_id, {})
		advanced_keyframes_by_component[component] = advanced_keyframes
		for frame_nr: int in advanced_keyframes:
			frame_nr_range.x = mini(frame_nr_range.x, frame_nr)
			frame_nr_range.y = maxi(frame_nr_range.y, frame_nr)
		curves[component] = _build_curve2d(component)

	if frame_nr_range.x > frame_nr_range.y:
		effect.keyframes[current_param_id] = {}
		effect._cache_dirty = true
		return

	for frame_nr: int in range(frame_nr_range.x, frame_nr_range.y + 1):
		var baked_value: Variant = param.default_value
		for component: String in components:
			var advanced_keyframes: Dictionary = advanced_keyframes_by_component[component]
			var evaluated_v: float = 0.0
			if advanced_keyframes.is_empty():
				evaluated_v = _get_component_value(param.default_value, component)
			elif frame_nr <= frame_nr_range.x:
				evaluated_v = _get_y_on_curve(curves[component] as Curve2D, float(frame_nr_range.x))
			elif frame_nr >= frame_nr_range.y:
				evaluated_v = _get_y_on_curve(curves[component] as Curve2D, float(frame_nr_range.y))
			else:
				evaluated_v = _get_y_on_curve(curves[component] as Curve2D, float(frame_nr))
			baked_value = _set_component_value(baked_value, evaluated_v, component)
		baked_keyframes[frame_nr] = baked_value
	effect.keyframes[current_param_id] = baked_keyframes
	effect._cache_dirty = true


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
	if component == "x":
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


#region: --- Input handling ---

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
	if event.double_click:
		if hovered_type != HoverType.NONE:
			return

		var frame_nr: int = clampi(roundi(_x_to_frame(event.position.x)), 0, maxi(0, clip.duration - 1))
		var param: EffectParam = _get_current_param()
		if param:
			var old_advanced_state: Dictionary = _capture_advanced_state()

			@warning_ignore("unsafe_method_access")
			var old_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)
			var new_advanced_keyframes: Dictionary = _get_advanced_keyframes().duplicate(true)
			var new_keyframe_value: float = _get_component_value(effect.get_value(param, frame_nr))
			new_advanced_keyframes[frame_nr] = {
				"value": new_keyframe_value,
				"in_x": 0.33, "in_y": 0.0,
				"out_x": 0.33, "out_y": 0.0
			}
			_set_advanced_keyframes(new_advanced_keyframes)
			_bake_keyframes()

			var new_advanced_state: Dictionary = _capture_advanced_state()
			@warning_ignore("unsafe_method_access")
			var new_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)

			_restore_advanced_state(old_advanced_state)
			effect.keyframes[current_param_id] = old_baked_keyframes

			UndoManager.create_action("Add Keyframe")
			UndoManager.add_do(_swap_state.bind(
					effect, current_param_id, new_advanced_state, new_baked_keyframes))
			UndoManager.add_undo(_swap_state.bind(
					effect, current_param_id, old_advanced_state, old_baked_keyframes))
			UndoManager.commit_action()

			selected_keyframe = frame_nr
			drag_mode = HoverType.NONE
			_is_scrubbing = false
			_update_keyframe_spinboxes()
			graph.queue_redraw()
			graph.accept_event()
	elif event.pressed:
		if hovered_type != HoverType.NONE:
			drag_mode = hovered_type
			drag_frame = hovered_frame
			drag_start_frame = hovered_frame
			drag_start_mouse_pos = event.position
			drag_start_keyframes_advanced = _capture_advanced_state()
			if drag_mode == HoverType.KEYFRAME:
				selected_keyframe = drag_frame
				drag_start_value = _get_advanced_keyframes()[drag_frame]["value"] as float
				_update_keyframe_spinboxes()
			@warning_ignore("unsafe_method_access")
			drag_start_keyframes = effect.keyframes.get(current_param_id, {}).duplicate(true)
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
	else: # Released.
		if drag_mode in [HoverType.KEYFRAME, HoverType.HANDLE_IN, HoverType.HANDLE_OUT]:
			drag_mode = HoverType.NONE
			var new_advanced_state: Dictionary = _capture_advanced_state()

			@warning_ignore("unsafe_method_access")
			var new_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)
			if new_advanced_state != drag_start_keyframes_advanced or new_baked_keyframes != drag_start_keyframes:
				_restore_advanced_state(drag_start_keyframes_advanced)
				effect.keyframes[current_param_id] = drag_start_keyframes

				UndoManager.create_action("Edit Keyframe Curve")
				UndoManager.add_do(_swap_state.bind(
						effect, current_param_id, new_advanced_state, new_baked_keyframes))
				UndoManager.add_undo(_swap_state.bind(
						effect, current_param_id, drag_start_keyframes_advanced, drag_start_keyframes))
				UndoManager.commit_action()
		elif _is_scrubbing:
			EditorCore.finish_scrub()
		drag_mode = HoverType.NONE
		hovered_frame = -1
		hovered_type = HoverType.NONE
		_is_scrubbing = false


func _on_graph_mouse_button_right() -> void:
	var old_advanced_state: Dictionary = _capture_advanced_state()

	@warning_ignore("unsafe_method_access")
	var old_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)
	var new_advanced_keyframes: Dictionary = _get_advanced_keyframes().duplicate(true)
	new_advanced_keyframes.erase(hovered_frame)
	_set_advanced_keyframes(new_advanced_keyframes)
	_bake_keyframes()

	var new_advanced_state: Dictionary = _capture_advanced_state()
	@warning_ignore("unsafe_method_access")
	var new_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)
	_restore_advanced_state(old_advanced_state)
	effect.keyframes[current_param_id] = old_baked_keyframes

	UndoManager.create_action("Delete Keyframe")
	UndoManager.add_do(_swap_state.bind(
			effect, current_param_id, new_advanced_state, new_baked_keyframes))
	UndoManager.add_undo(_swap_state.bind(
			effect, current_param_id, old_advanced_state, old_baked_keyframes))
	UndoManager.commit_action()

	if selected_keyframe == hovered_frame:
		selected_keyframe = -1
	hovered_type = HoverType.NONE
	hovered_frame = -1
	_update_keyframe_spinboxes()
	graph.queue_redraw()


func _on_graph_mouse_motion(event: InputEventMouseMotion) -> void:
	if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
		scroll.scroll_horizontal = maxi(0, roundi(float(scroll.scroll_horizontal) - event.relative.x))
		if !is_zero_approx(event.relative.y) and graph.size.y > 0.0:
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

		var sorted_frames: Array[int] = _get_sorted_advanced_keyframes()
		if drag_frame not in sorted_frames:
			sorted_frames.append(drag_frame)
			sorted_frames.sort()

		var index: int = sorted_frames.find(drag_frame)
		var min_frame: int = sorted_frames[index - 1] + 1 if index > 0 else 0
		var max_frame: int = sorted_frames[index + 1] - 1 if index < sorted_frames.size() - 1 else maxi(0, clip.duration - 1)
		new_frame = clampi(new_frame, min_frame, maxi(min_frame, max_frame))

		var new_value: float = _y_to_value(event.position.y)
		var param: EffectParam = _get_current_param()
		if param.min_value != null:
			new_value = maxf(new_value, _get_component_value(param.min_value))
		if param.max_value != null:
			new_value = minf(new_value, _get_component_value(param.max_value))

		var advanced_keyframes: Dictionary = _get_advanced_keyframes()
		var keyframe_data: Dictionary = advanced_keyframes[drag_frame]
		advanced_keyframes.erase(drag_frame)
		keyframe_data["value"] = new_value
		advanced_keyframes[new_frame] = keyframe_data

		drag_frame = new_frame
		selected_keyframe = new_frame
		_set_advanced_keyframes(advanced_keyframes)
		_bake_keyframes()
		_update_keyframe_spinboxes()
		graph.queue_redraw()
		EffectsHandler.effects_updated.emit()
	elif drag_mode in [HoverType.HANDLE_IN, HoverType.HANDLE_OUT]:
		var sorted_keyframes: Array[int] = _get_sorted_advanced_keyframes()
		var index: int = sorted_keyframes.find(drag_frame)
		var frame_nr: int = drag_frame
		var advanced_keyframes: Dictionary = _get_advanced_keyframes()
		var keyframe_data: Dictionary = advanced_keyframes[frame_nr]
		var value: float = keyframe_data["value"]

		if drag_mode == HoverType.HANDLE_OUT and index < sorted_keyframes.size() - 1:
			var next_frame: int = sorted_keyframes[index+1]
			var frame_distance: float = float(next_frame - frame_nr)
			var mouse_frame: float = _x_to_frame(event.position.x)
			var mouse_value: float = _y_to_value(event.position.y)
			var out_handle_x: float = (mouse_frame - frame_nr) / frame_distance if frame_distance != 0 else 0.33
			var out_handle_y: float = mouse_value - value
			keyframe_data["out_x"] = clampf(out_handle_x, 0.0, 1.0)
			keyframe_data["out_y"] = out_handle_y
		elif drag_mode == HoverType.HANDLE_IN and index > 0:
			var prev_frame: int = sorted_keyframes[index-1]
			var frame_distance: float = float(frame_nr - prev_frame)
			var mouse_frame: float = _x_to_frame(event.position.x)
			var mouse_value: float = _y_to_value(event.position.y)
			var in_handle_x: float = (frame_nr - mouse_frame) / frame_distance if frame_distance != 0 else 0.33
			var in_handle_y: float = mouse_value - value
			keyframe_data["in_x"] = clampf(in_handle_x, 0.0, 1.0)
			keyframe_data["in_y"] = in_handle_y
		advanced_keyframes[frame_nr] = keyframe_data
		_set_advanced_keyframes(advanced_keyframes)
		_bake_keyframes()
		graph.queue_redraw()
		EffectsHandler.effects_updated.emit()

#endregion


func _hit_test(mouse_pos: Vector2) -> void:
	var best_distance: float = 12.0
	var best_type: HoverType = HoverType.NONE
	var best_frame: int = -1

	var keyframes: Array[int] = _get_sorted_advanced_keyframes()
	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	for i: int in keyframes.size():
		var frame_nr: int = keyframes[i]
		var keyframe_data: Dictionary = advanced_keyframes[frame_nr]
		var value: float = keyframe_data["value"]
		var keyframe_position: Vector2 = Vector2(_frame_to_x(frame_nr), _value_to_y(value))

		if frame_nr == selected_keyframe:
			if i > 0:
				var prev_frame: int = keyframes[i-1]
				var frame_distance: float = float(frame_nr - prev_frame)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(frame_nr - keyframe_data["in_x"] * frame_distance as float),
						_value_to_y(value + keyframe_data["in_y"] as float))
				var handle_distance_in: float = mouse_pos.distance_to(handle_position)
				if handle_distance_in < best_distance:
					best_distance = handle_distance_in
					best_type = HoverType.HANDLE_IN
					best_frame = frame_nr
			if i < keyframes.size() - 1:
				var next_frame: int = keyframes[i+1]
				var frame_distance: float = float(next_frame - frame_nr)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(frame_nr + keyframe_data["out_x"] * frame_distance as float),
						_value_to_y(value + keyframe_data["out_y"] as float))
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
				if !mouse_event.pressed:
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
	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	var param: EffectParam = _get_current_param()
	frame_spinbox.set_block_signals(true)
	value_spinbox.set_block_signals(true)
	if selected_keyframe == -1 or not advanced_keyframes.has(selected_keyframe) or param == null:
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
	var sorted_frames: Array[int] = _get_sorted_advanced_keyframes()
	var keyframe_index: int = sorted_frames.find(selected_keyframe)
	var min_frame: int = sorted_frames[keyframe_index - 1] + 1 if keyframe_index > 0 else 0
	var max_frame: int = maxi(min_frame,
			sorted_frames[keyframe_index + 1] - 1
			if keyframe_index < sorted_frames.size() - 1
			else maxi(0, clip.duration - 1))
	frame_spinbox.allow_lesser = false
	frame_spinbox.allow_greater = false
	frame_spinbox.step = 1.0
	frame_spinbox.custom_arrow_step = 1.0
	frame_spinbox.min_value = 0.0
	frame_spinbox.max_value = float(maxi(0, clip.duration - 1))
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
	value_spinbox.set_value_no_signal(advanced_keyframes[selected_keyframe]["value"] as float)

	frame_spinbox.set_block_signals(false)
	value_spinbox.set_block_signals(false)


func _on_frame_spinbox_value_changed(value: float) -> void:
	if frame_spinbox.get_line_edit().has_focus():
		frame_spinbox.get_line_edit().release_focus()
	if selected_keyframe <= 0:
		_update_keyframe_spinboxes()
		return

	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	if not advanced_keyframes.has(selected_keyframe):
		_update_keyframe_spinboxes()
		return

	var sorted_frames: Array[int] = _get_sorted_advanced_keyframes()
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

	var old_advanced_state: Dictionary = _capture_advanced_state()
	@warning_ignore("unsafe_method_access")
	var old_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)

	var new_advanced_keyframes: Dictionary = advanced_keyframes.duplicate(true)
	var keyframe_data: Dictionary = (new_advanced_keyframes[selected_keyframe] as Dictionary).duplicate(true)
	new_advanced_keyframes.erase(selected_keyframe)
	new_advanced_keyframes[new_frame] = keyframe_data
	_set_advanced_keyframes(new_advanced_keyframes)
	_bake_keyframes()

	var new_advanced_state: Dictionary = _capture_advanced_state()
	@warning_ignore("unsafe_method_access")
	var new_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)

	_restore_advanced_state(old_advanced_state)
	effect.keyframes[current_param_id] = old_baked_keyframes

	selected_keyframe = new_frame
	UndoManager.create_action("Move Keyframe")
	UndoManager.add_do(_swap_state.bind(
			effect, current_param_id, new_advanced_state, new_baked_keyframes))
	UndoManager.add_undo(_swap_state.bind(
			effect, current_param_id, old_advanced_state, old_baked_keyframes))
	UndoManager.commit_action()


func _on_value_spinbox_value_changed(value: float) -> void:
	if value_spinbox.get_line_edit().has_focus():
		value_spinbox.get_line_edit().release_focus()

	var param: EffectParam = _get_current_param()
	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	if selected_keyframe == -1 or param == null or not advanced_keyframes.has(selected_keyframe):
		_update_keyframe_spinboxes()
		return

	var clamped_value: float = value
	if param.min_value != null:
		clamped_value = maxf(clamped_value, _get_component_value(param.min_value))
	if param.max_value != null:
		clamped_value = minf(clamped_value, _get_component_value(param.max_value))
	if typeof(param.default_value) in [TYPE_INT, TYPE_VECTOR2I]:
		clamped_value = float(roundi(clamped_value))

	var old_value: float = advanced_keyframes[selected_keyframe]["value"] as float
	if is_equal_approx(old_value, clamped_value):
		_update_keyframe_spinboxes()
		return

	var old_advanced_state: Dictionary = _capture_advanced_state()
	@warning_ignore("unsafe_method_access")
	var old_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)

	var new_advanced_keyframes: Dictionary = advanced_keyframes.duplicate(true)
	var keyframe_data: Dictionary = (new_advanced_keyframes[selected_keyframe] as Dictionary).duplicate(true)
	keyframe_data["value"] = clamped_value
	new_advanced_keyframes[selected_keyframe] = keyframe_data
	_set_advanced_keyframes(new_advanced_keyframes)
	_bake_keyframes()

	var new_advanced_state: Dictionary = _capture_advanced_state()
	@warning_ignore("unsafe_method_access")
	var new_baked_keyframes: Dictionary = effect.keyframes.get(current_param_id, {}).duplicate(true)

	_restore_advanced_state(old_advanced_state)
	effect.keyframes[current_param_id] = old_baked_keyframes

	var action_name: String = "Edit Keyframe Value_%s_%s_%d" % [current_param_id, current_component, selected_keyframe]
	UndoManager.create_action(action_name, UndoRedo.MERGE_ENDS)
	UndoManager.add_do(_swap_state.bind(
			effect, current_param_id, new_advanced_state, new_baked_keyframes))
	UndoManager.add_undo(_swap_state.bind(
			effect, current_param_id, old_advanced_state, old_baked_keyframes))
	UndoManager.commit_action()


static func _swap_state(target_effect: Effect, param_id: String, advanced_by_component: Dictionary, baked_keyframes: Dictionary) -> void:
	for storage_component: String in advanced_by_component:
		var hidden_id: String = "_adv_" + param_id + "_" + str(storage_component)
		target_effect.keyframes[hidden_id] = (advanced_by_component[storage_component] as Dictionary).duplicate(true)
	if baked_keyframes.is_empty():
		target_effect.keyframes.erase(param_id)
	else:
		target_effect.keyframes[param_id] = baked_keyframes.duplicate(true)
	target_effect._cache_dirty = true
	EffectsHandler.effects_updated.emit()


func _on_graph_magnify_gesture(event: InputEventMagnifyGesture) -> void:
	if !is_equal_approx(event.factor, 1.0):
		_zoom_at_mouse(event.factor)
	graph.accept_event()


func _on_graph_pan_gesture(event: InputEventPanGesture) -> void:
	if !event.is_command_or_control_pressed():
		return

	var pan_delta: float = event.delta.y if absf(event.delta.y) >= absf(event.delta.x) else event.delta.x
	if event.shift_pressed:
		if !is_zero_approx(pan_delta):
			_zoom_y_axis(pow(ZOOM_STEP, clampf(pan_delta, -PAN_ZOOM_DELTA_CLAMP, PAN_ZOOM_DELTA_CLAMP)))
		graph.accept_event()
	elif !is_zero_approx(pan_delta):
		_zoom_at_mouse(pow(ZOOM_STEP, clampf(-pan_delta, -PAN_ZOOM_DELTA_CLAMP, PAN_ZOOM_DELTA_CLAMP)))
		graph.accept_event()
	else:
		graph.accept_event()


func _zoom_at_mouse(factor: float) -> void:
	var old_zoom: float = current_zoom_x
	var new_zoom: float = clampf(current_zoom_x * factor, ZOOM_MIN, ZOOM_MAX)
	if !is_equal_approx(old_zoom, new_zoom):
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


#region --- Drawing logic ---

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
	# - Background.
	graph.draw_rect(Rect2(Vector2.ZERO, graph.size), Color(0.05, 0.05, 0.05))

	# - Grid lines.
	var fps: float = Project.data.framerate
	var major_step: int = maxi(1, int(fps))
	var minor_step: int = maxi(1, int(fps / 5.0))
	for frame_nr: int in range(0, clip.duration + 1, minor_step):
		var x: float = _frame_to_x(float(frame_nr))
		if frame_nr % major_step == 0:
			graph.draw_line(Vector2(x, 0), Vector2(x, graph.size.y), Color(1, 1, 1, 0.2), 2.0)
		else:
			graph.draw_line(Vector2(x, 0), Vector2(x, graph.size.y), Color(1, 1, 1, 0.05), 1.0)

	# - Y-axis grid lines.
	var param: EffectParam = _get_current_param()
	var default_value: float = _get_component_value(param.default_value) if param else 0.0
	for value: float in _get_y_ticks():
		var is_default_value: bool = is_equal_approx(value, default_value)
		var color: Color = Color(1, 1, 1, 0.3) if is_default_value else Color(1, 1, 1, 0.05)
		var thickness: float = 2.0 if is_default_value else 1.0
		var y: float = _value_to_y(value)
		graph.draw_line(Vector2(0, y), Vector2(graph.size.x, y), color, thickness)

	# - Curve.
	var keyframes: Array[int] = _get_sorted_advanced_keyframes()
	var advanced_keyframes: Dictionary = _get_advanced_keyframes()
	if keyframes.size() > 0:
		var first_frame: int = keyframes[0]
		var first_value: float = advanced_keyframes[first_frame]["value"]
		graph.draw_line(
				Vector2(0, _value_to_y(first_value)),
				Vector2(_frame_to_x(first_frame),
				_value_to_y(first_value)),
				Color(0.4, 0.6, 1.0, 0.5),
				2.0)

		var curve: Curve2D = _build_curve2d()
		var curve_points: PackedVector2Array = curve.tessellate(8, 0.1)
		var screen_points: PackedVector2Array = PackedVector2Array()
		for curve_point: Vector2 in curve_points:
			screen_points.append(Vector2(_frame_to_x(curve_point.x), _value_to_y(curve_point.y)))
		if screen_points.size() >= 2:
			graph.draw_polyline(screen_points, Color(0.4, 0.6, 1.0), 2.0)

		var last_frame: int = keyframes[-1]
		var last_value: float = advanced_keyframes[last_frame]["value"]
		graph.draw_line(
				Vector2(_frame_to_x(last_frame),
				_value_to_y(last_value)),
				Vector2(_frame_to_x(clip.duration),
				_value_to_y(last_value)),
				Color(0.4, 0.6, 1.0, 0.5),
				2.0)

	# - Keyframes & handles.
	for keyframe_index: int in keyframes.size():
		var frame_nr: int = keyframes[keyframe_index]
		var keyframe_data: Dictionary = advanced_keyframes[frame_nr]
		var value: float = keyframe_data["value"]
		var pos: Vector2 = Vector2(_frame_to_x(frame_nr), _value_to_y(value))

		if frame_nr == selected_keyframe:
			if keyframe_index > 0:
				var previous_frame: int = keyframes[keyframe_index-1]
				var frame_distance: float = float(frame_nr - previous_frame)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(frame_nr - keyframe_data["in_x"] * frame_distance as float),
						_value_to_y(value + keyframe_data["in_y"] as float))
				graph.draw_line(pos, handle_position, Color.YELLOW, 1.0)
				graph.draw_circle(handle_position, 4.0, Color.YELLOW if (hovered_frame == frame_nr and hovered_type == HoverType.HANDLE_IN) else Color.WHITE)

			if keyframe_index < keyframes.size() - 1:
				var next_frame: int = keyframes[keyframe_index+1]
				var frame_distance: float = float(next_frame - frame_nr)
				var handle_position: Vector2 = Vector2(
						_frame_to_x(frame_nr + keyframe_data["out_x"] * frame_distance as float),
						_value_to_y(value + keyframe_data["out_y"] as float))
				graph.draw_line(pos, handle_position, Color.YELLOW, 1.0)
				graph.draw_circle(handle_position, 4.0, Color.YELLOW if (hovered_frame == frame_nr and hovered_type == HoverType.HANDLE_OUT) else Color.WHITE)
		var color: Color = Color.RED if frame_nr == selected_keyframe else Color.WHITE
		if hovered_frame == frame_nr and hovered_type == HoverType.KEYFRAME:
			color = Color.ORANGE
		graph.draw_circle(pos, 5.0, color)

	# - Playhead.
	var playhead_frame_nr: float = EditorCore.visual_frame_nr - clip.start
	if playhead_frame_nr >= 0 and playhead_frame_nr <= clip.duration:
		var pixels: float = _frame_to_x(playhead_frame_nr)
		graph.draw_line(Vector2(pixels, 0), Vector2(pixels, graph.size.y), Color(1, 0.2, 0.2, 0.8), 2.0)

#endregion
