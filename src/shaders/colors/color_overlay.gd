extends EffectOverlay


const HANDLE_RADIUS: float = 6.0
const HANDLE_HOVER_RADIUS: float = 8.0


var clip: ClipData
var effect: Effect

var param_shape: EffectParam
var param_color_1: EffectParam
var param_color_2: EffectParam
var param_position_1: EffectParam
var param_position_2: EffectParam

var _drag_index: int = -1
var _hovered_index: int = -1
var _drag_start_value: Vector2i = Vector2i.ZERO
var _drag_target_frame: int = 0
var _drag_had_keyframe: bool = false
var _drag_has_moved: bool = false



func initialize(clip_data: ClipData, effect_visual: Effect) -> void:
	clip = clip_data
	effect = effect_visual
	param_shape = _get_param("color_shape")
	param_color_1 = _get_param("color_1")
	param_color_2 = _get_param("color_2")
	param_position_1 = _get_param("pos_1")
	param_position_2 = _get_param("pos_2")


#region: --- Input handling ---

func input(event: InputEvent, control: Control) -> void:
	var frame: int = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
	if (effect.get_value(param_shape, frame) as int) == 0:
		_drag_index = -1
		_hovered_index = -1
		return

	if event is InputEventMouseMotion:
		_input_mouse_motion(event as InputEventMouseMotion, control, frame)
	elif event is InputEventMouseButton and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		_input_mouse_button_left(event as InputEventMouseButton, control, frame)


func _input_mouse_motion(event: InputEventMouseMotion, control: Control, frame: int) -> void:
	if _drag_index != -1:
		if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
			_drag_index = -1
			_drag_has_moved = false
			return
		_drag_has_moved = true
		var project_position: Vector2 = _control_to_project(event.position, control)
		if event.shift_pressed:
			var anchor_param: EffectParam = param_position_2 if _drag_index == 0 else param_position_1
			var anchor_position: Vector2 = Vector2(effect.get_value(anchor_param, frame) as Vector2i)
			var offset: Vector2 = project_position - anchor_position
			if offset.length_squared() > 0.0001:
				var snapped_angle: float = snappedf(offset.angle(), deg_to_rad(15.0))
				project_position = anchor_position + Vector2.from_angle(snapped_angle) * offset.length()

		var param_id: String = "pos_1" if _drag_index == 0 else "pos_2"
		_set_keyframe_raw(_drag_target_frame, param_id, Vector2i(roundi(project_position.x), roundi(project_position.y)))
		control.queue_redraw()
		control.accept_event()
	else:
		var new_hovered: int = _get_hovered_handle_index(event.position, frame, control)
		if _hovered_index != new_hovered:
			_hovered_index = new_hovered
			control.queue_redraw()


func _input_mouse_button_left(event: InputEventMouseButton, control: Control, frame: int) -> void:
	if event.pressed:
		_hovered_index = _get_hovered_handle_index(event.position, frame, control)
		if _hovered_index != -1:
			var param_id: String = "pos_1" if _hovered_index == 0 else "pos_2"
			var position_keyframes: Dictionary = effect.keyframes.get(param_id, {}) as Dictionary
			if position_keyframes.size() == 1:
				_drag_target_frame = position_keyframes.keys()[0] as int
			else:
				_drag_target_frame = 0 if position_keyframes.is_empty() else frame
			_drag_had_keyframe = position_keyframes.has(_drag_target_frame)
			_drag_has_moved = false
			_drag_index = _hovered_index
			_drag_start_value = Vector2i(effect.get_value(param_position_1 if _hovered_index == 0 else param_position_2, frame) as Vector2i)
			control.accept_event()
	elif _drag_index != -1:
		if _drag_has_moved:
			var param_id: String = "pos_1" if _drag_index == 0 else "pos_2"
			var final_value: Vector2i = Vector2i(effect.get_value(param_position_1 if _drag_index == 0 else param_position_2, frame) as Vector2i)
			if _drag_had_keyframe:
				_set_keyframe_raw(_drag_target_frame, param_id, _drag_start_value)
			else:
				_erase_keyframe_raw(_drag_target_frame, param_id)
			EffectsHandler.update_param(clip, -2, true, param_id, final_value, false)
		_drag_index = -1
		_drag_has_moved = false
		control.accept_event()

#endregion

#region: --- Drawing logic ---

func draw(control: Control) -> void:
	var frame: int = clampi(EditorCore.visual_frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
	if (effect.get_value(param_shape, frame) as int) == 0:
		return

	var screen_pos_1: Vector2 = _project_to_control(Vector2(effect.get_value(param_position_1, frame) as Vector2i), control)
	var screen_pos_2: Vector2 = _project_to_control(Vector2(effect.get_value(param_position_2, frame) as Vector2i), control)
	control.draw_line(screen_pos_1, screen_pos_2, Color(0.0, 0.0, 0.0, 0.6), 3.0)
	control.draw_line(screen_pos_1, screen_pos_2, Color(1.0, 1.0, 1.0, 0.85), 1.5)

	var color_1: Color = effect.get_value(param_color_1, frame) as Color if param_color_1 else Color.WHITE
	var color_2: Color = effect.get_value(param_color_2, frame) as Color if param_color_2 else Color.BLACK
	_draw_handle(control, screen_pos_1, color_1, 0)
	_draw_handle(control, screen_pos_2, color_2, 1)


func _draw_handle(control: Control, screen_position: Vector2, swatch_color: Color, handle_index: int) -> void:
	var is_active: bool = (_drag_index == handle_index) or (_drag_index == -1 and _hovered_index == handle_index)
	var radius: float = HANDLE_HOVER_RADIUS if is_active else HANDLE_RADIUS
	var ring_color: Color = Settings.get_theme_accent_color() if is_active else Color.WHITE
	var fill_color: Color = Color(swatch_color.r, swatch_color.g, swatch_color.b, 1.0)
	control.draw_circle(screen_position, radius + 3.0, Color(0.0, 0.0, 0.0, 0.65))
	control.draw_circle(screen_position, radius + 1.5, ring_color)
	control.draw_circle(screen_position, radius - 0.5, fill_color)

#endregion

#region: --- Keyframe handling ---

func _set_keyframe_raw(frame: int, param_id: String, value: Variant) -> void:
	if not effect.keyframes.has(param_id):
		effect.keyframes[param_id] = {}

	effect.keyframes[param_id][frame] = value
	effect._cache_dirty = true
	EffectsHandler.effects_updated.emit()


func _erase_keyframe_raw(frame: int, param_id: String) -> void:
	if effect.keyframes.has(param_id):
		(effect.keyframes[param_id] as Dictionary).erase(frame)
		effect._cache_dirty = true
		EffectsHandler.effects_updated.emit()

#endregion


func _get_param(id: String) -> EffectParam:
	for effect_param: EffectParam in effect.params:
		if effect_param.id == id:
			return effect_param
	return null


func _project_to_control(project_position: Vector2, control: Control) -> Vector2:
	var ratio: Vector2 = control.size / Vector2(Project.data.resolution)
	return project_position * ratio


func _control_to_project(control_position: Vector2, control: Control) -> Vector2:
	if control.size.x <= 0.0 or control.size.y <= 0.0:
		return Vector2.ZERO
	var ratio: Vector2 = Vector2(Project.data.resolution) / control.size
	return control_position * ratio


func _get_hovered_handle_index(mouse_position: Vector2, frame: int, control: Control) -> int:
	var screen_pos_1: Vector2 = _project_to_control(Vector2(effect.get_value(param_position_1, frame) as Vector2i), control)
	var screen_pos_2: Vector2 = _project_to_control(Vector2(effect.get_value(param_position_2, frame) as Vector2i), control)
	var distance_1: float = mouse_position.distance_to(screen_pos_1)
	var distance_2: float = mouse_position.distance_to(screen_pos_2)
	var best_index: int = -1
	var best_distance: float = 12.0
	if distance_1 <= best_distance:
		best_distance = distance_1
		best_index = 0
	if distance_2 <= best_distance:
		best_index = 1
	return best_index
