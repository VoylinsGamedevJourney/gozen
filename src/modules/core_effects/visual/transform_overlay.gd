extends EffectOverlay


enum DragMode { NONE, POSITION, ROTATION, SCALE }


const CORNER_HIT_RADIUS: float = 12.0


var clip: ClipData
var effect: Effect

var drag_mode: DragMode = DragMode.NONE
var drag_start_val: Variant
var drag_start_mouse: Vector2

var drag_had_keyframe: bool = false
var drag_has_moved: bool = false

# Variables for unbounded rotation tracking.
var drag_prev_angle: float = 0.0
var drag_accumulated_rot: float = 0.0

# Variables for corner scale tracking.
var drag_corner_index: int = -1
var drag_corner_offset: Vector2 = Vector2.ZERO
var hovered_corner_index: int = -1


var param_position: EffectParam
var param_rotation: EffectParam
var param_pivot: EffectParam
var param_scale: EffectParam

var current_position: Vector2
var current_rotation: float
var current_pivot: Vector2
var current_scale: Vector2

var control_center: Vector2
var control_corners: PackedVector2Array

var frame: int
var current_control: Control



func initialize(clip_data: ClipData, effect_visual: Effect) -> void:
	clip = clip_data
	effect = effect_visual

	param_position = _get_param("position")
	param_rotation = _get_param("rotation")
	param_pivot = _get_param("pivot")
	param_scale = _get_param("scale")


#--- Input logic ---

func input(event: InputEvent, control: Control) -> void:
	if event is InputEventMouseButton:
		frame = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
		current_control = control
		_input_mouse_button(event as InputEventMouseButton)
	elif event is InputEventMouseMotion:
		frame = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1))
		current_control = control
		if drag_mode != DragMode.NONE:
			_input_mouse_motion(event as InputEventMouseMotion)
			return
		var motion_event: InputEventMouseMotion = event
		control_corners = _get_transformed_corners()
		var new_hovered_corner: int = _get_hovered_corner_index(motion_event.position)
		if hovered_corner_index != new_hovered_corner:
			hovered_corner_index = new_hovered_corner
			current_control.queue_redraw()


func _input_mouse_button(event: InputEventMouseButton) -> void:
	current_position = effect.get_value(param_position, frame)
	current_rotation = effect.get_value(param_rotation, frame)

	control_center = _project_to_control(Vector2(Project.get_resolution_center()) + current_position)
	control_corners = _get_transformed_corners()

	var handle_rotation_position: Vector2 = control_center
	handle_rotation_position += Vector2(25.0, 0).rotated(deg_to_rad(current_rotation))

	if event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_input_mouse_button_pressed_left(event, event.position.distance_to(handle_rotation_position))
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_input_mouse_button_pressed_right(event)
		elif event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN] and event.is_command_or_control_pressed():
			_input_mouse_button_pressed_wheel(event)
	elif drag_mode != DragMode.NONE and event.button_index == MOUSE_BUTTON_LEFT:
		# Button released.
		if drag_has_moved:
			var param_name: String = "position"
			if drag_mode == DragMode.ROTATION:
				param_name = "rotation"
			elif drag_mode == DragMode.SCALE:
				param_name = "scale"
			var effect_index: int = clip.effects.video.find(effect)
			var final_val: Variant = effect.get_value(_get_param(param_name), frame)
			if drag_had_keyframe:
				_set_keyframe_raw(param_name, drag_start_val)
			else:
				_erase_keyframe_raw(param_name)
			EffectsHandler.update_param(clip, effect_index, true, param_name, final_val, false)
		drag_mode = DragMode.NONE
		drag_corner_index = -1
		drag_has_moved = false
		current_control.accept_event()


func _input_mouse_button_pressed_left(event: InputEventMouseButton, rotation_distance: float) -> void:
	var position_distance: float = event.position.distance_to(control_center)
	var corner_index: int = _get_hovered_corner_index(event.position)
	drag_has_moved = false
	if rotation_distance <= 10.0 and param_rotation:
		var rotation_keyframes: Dictionary = effect.keyframes.get("rotation", {})
		drag_had_keyframe = rotation_keyframes.size() <= 1 or rotation_keyframes.has(frame)
		drag_mode = DragMode.ROTATION
		drag_start_val = current_rotation
		drag_prev_angle = control_center.angle_to_point(event.position)
		drag_accumulated_rot = current_rotation
		current_control.accept_event()
	elif position_distance <= 10.0:
		var position_keyframes: Dictionary = effect.keyframes.get("position", {})
		drag_had_keyframe = position_keyframes.size() <= 1 or position_keyframes.has(frame)
		drag_mode = DragMode.POSITION
		drag_start_val = Vector2i(current_position)
		drag_start_mouse = event.position
		current_control.accept_event()
	elif corner_index != -1 and param_scale:
		var scale_keyframes: Dictionary = effect.keyframes.get("scale", {})
		drag_had_keyframe = scale_keyframes.size() <= 1 or scale_keyframes.has(frame)
		drag_mode = DragMode.SCALE
		drag_corner_index = corner_index
		drag_start_val = effect.get_value(param_scale, frame)
		drag_corner_offset = control_corners[corner_index] - event.position
		current_control.accept_event()
	else:
		var position_keyframes: Dictionary = effect.keyframes.get("position", {})
		drag_had_keyframe = position_keyframes.size() <= 1 or position_keyframes.has(frame)
		drag_mode = DragMode.POSITION
		drag_start_val = Vector2i(current_position)
		drag_start_mouse = event.position
		current_control.accept_event()


func _input_mouse_button_pressed_right(event: InputEventMouseButton) -> void:
	var current_view_zoom: Variant = current_control.get("view_zoom")
	var is_default_zoom: bool = current_view_zoom is float
	if is_default_zoom and not is_equal_approx(current_view_zoom as float, 1.0):
		is_default_zoom = false

	if event.is_command_or_control_pressed() or is_default_zoom:
		var project_mouse: Vector2 = _control_to_project(event.position)
		var new_pivot: Vector2 = project_mouse - current_position
		var effect_index: int = clip.effects.video.find(effect)
		EffectsHandler.update_param(clip, effect_index, true, "pivot", Vector2i(new_pivot), false)
		current_control.queue_redraw()
		current_control.accept_event()


func _input_mouse_button_pressed_wheel(event: InputEventMouseButton) -> void:
	current_scale = effect.get_value(param_scale, frame)
	var scale_step: float = 0.05 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -0.05
	var new_scale: Vector2 = current_scale
	new_scale += Vector2(scale_step, scale_step)

	new_scale.x = maxf(0.01, new_scale.x) if new_scale.x >= 0 else minf(-0.01, new_scale.x)
	new_scale.y = maxf(0.01, new_scale.y) if new_scale.y >= 0 else minf(-0.01, new_scale.y)

	var effect_index: int = clip.effects.video.find(effect)
	EffectsHandler.update_param(clip, effect_index, true, "scale", new_scale, false)
	current_control.queue_redraw()
	current_control.accept_event()


func _input_mouse_motion(event: InputEventMouseMotion) -> void:
	drag_has_moved = true
	if drag_mode == DragMode.POSITION:
		var project_delta: Vector2 = _control_to_project(event.position - drag_start_mouse)
		var new_position: Vector2 = (drag_start_val as Vector2) + project_delta
		if event.shift_pressed:
			if abs(project_delta.x) > abs(project_delta.y):
				new_position.y = (drag_start_val as Vector2).y
			else:
				new_position.x = (drag_start_val as Vector2).x
		_set_keyframe_raw("position", Vector2i(new_position))
	elif drag_mode == DragMode.ROTATION:
		current_position = effect.get_value(param_position, frame)
		control_center = _project_to_control(Vector2(Project.get_resolution_center()) + current_position)

		var current_angle: float = control_center.angle_to_point(event.position)
		var angle_delta: float = rad_to_deg(angle_difference(drag_prev_angle, current_angle))
		drag_prev_angle = current_angle
		drag_accumulated_rot += angle_delta

		var new_rotation: float = drag_accumulated_rot
		if event.is_command_or_control_pressed():
			new_rotation = snappedf(new_rotation, 90.0)
		elif event.shift_pressed:
			new_rotation = snappedf(new_rotation, 15.0)
		_set_keyframe_raw("rotation", new_rotation)
	elif drag_mode == DragMode.SCALE:
		current_position = effect.get_value(param_position, frame)
		current_rotation = effect.get_value(param_rotation, frame)
		var rotation_rad: float = deg_to_rad(current_rotation)
		current_pivot = effect.get_value(param_pivot, frame) as Vector2

		var source_corners: Array[Vector2] = _get_source_corners()
		var local_offset: Vector2 = source_corners[drag_corner_index] - current_pivot
		var pivot_project: Vector2 = current_pivot + current_position
		var target_project: Vector2 = _control_to_project(event.position + drag_corner_offset)
		var unrotated_delta: Vector2 = (target_project - pivot_project).rotated(-rotation_rad)

		var new_scale: Vector2 = drag_start_val as Vector2
		var use_uniform_scale: bool = (param_scale != null and param_scale.is_linked) or event.shift_pressed
		if use_uniform_scale:
			if local_offset.length_squared() > 0.0001:
				var temp_scale: float = unrotated_delta.dot(local_offset) / local_offset.length_squared()
				var uniform_scale: float = maxf(0.01, temp_scale)
				if event.is_command_or_control_pressed():
					uniform_scale = maxf(0.01, snappedf(uniform_scale, 0.1))
				new_scale = Vector2(uniform_scale, uniform_scale)
		else:
			if absf(local_offset.x) > 0.0001:
				new_scale.x = maxf(0.01, unrotated_delta.x / local_offset.x)
			if absf(local_offset.y) > 0.0001:
				new_scale.y = maxf(0.01, unrotated_delta.y / local_offset.y)
			if event.is_command_or_control_pressed():
				new_scale.x = maxf(0.01, snappedf(new_scale.x, 0.1))
				new_scale.y = maxf(0.01, snappedf(new_scale.y, 0.1))
		_set_keyframe_raw("scale", new_scale)
	current_control.queue_redraw()
	current_control.accept_event()


func _set_keyframe_raw(param_id: String, value: Variant) -> void:
	if not effect.keyframes.has(param_id):
		effect.keyframes[param_id] = {}

	var target_frame: int = frame
	var param_keyframes: Dictionary = effect.keyframes[param_id]
	if param_keyframes.size() <= 1 and not param_keyframes.has(frame):
		target_frame = 0

	effect.keyframes[param_id][target_frame] = value
	effect._cache_dirty = true
	EffectsHandler.effects_updated.emit()


func _erase_keyframe_raw(param_id: String) -> void:
	if effect.keyframes.has(param_id):
		(effect.keyframes[param_id] as Dictionary).erase(frame)
		effect._cache_dirty = true
		EffectsHandler.effects_updated.emit()


func draw(control: Control) -> void:
	current_control = control
	frame = clampi(EditorCore.visual_frame_nr - clip.start, 0, maxi(0, clip.duration - 1))

	# - Corner bounding box & handles.
	control_corners = _get_transformed_corners()
	for corner_index: int in control_corners.size():
		var next_corner_index: int = (corner_index + 1) % control_corners.size()
		current_control.draw_line(
				control_corners[corner_index],
				control_corners[next_corner_index],
				Color(1.0, 1.0, 1.0, 0.2),
				1.5)

	for corner_index: int in control_corners.size():
		var is_active: bool = (
				(drag_mode == DragMode.SCALE and drag_corner_index == corner_index)
				or (drag_mode == DragMode.NONE and hovered_corner_index == corner_index))
		var handle_size: float = 12.0 if is_active else 10.0
		var handle_rect: Rect2 = Rect2(
				control_corners[corner_index] - Vector2(handle_size * 0.5, handle_size * 0.5),
				Vector2(handle_size, handle_size))
		current_control.draw_rect(handle_rect.grow(1.5), Color(0.0, 0.0, 0.0, 0.3))

		if is_active:
			var accent_color: Color = Settings.get_theme_accent_color()
			accent_color.a = 0.8
			current_control.draw_rect(handle_rect, accent_color)
		else:
			current_control.draw_rect(handle_rect, Color(1, 1, 1, 0.6))

	# - Position.
	current_position = effect.get_value(param_position, frame)
	control_center = _project_to_control(Vector2(Project.get_resolution_center()) + current_position)

	# - Rotation Ring.
	current_rotation = effect.get_value(param_rotation, frame)
	current_control.draw_arc(control_center, 27.0, 0, TAU, 64, Color(0.5, 0.5, 0.5, 0.2), 2.0) # Outline.
	current_control.draw_arc(control_center, 25.0, 0, TAU, 64, Color(1, 1, 1, 0.5), 2.0)
	var handle_rotation: Vector2 = control_center + Vector2(25.0, 0).rotated(deg_to_rad(current_rotation))
	var outline_color: Color = Color(0.5, 0.5, 0.5, 0.5)
	var handle_color: Color = Color(1, 1, 1, 0.5)
	current_control.draw_circle(handle_rotation, 8.0, outline_color)
	current_control.draw_circle(handle_rotation, 6.0, handle_color)

	# - Pivot.
	current_pivot = effect.get_value(param_pivot, frame)
	var pivot_project: Vector2 = current_pivot + current_position
	var control_pivot: Vector2 = _project_to_control(pivot_project)
	var color_pivot : Color = Color.GREEN
	var color_outline: Color = Color.DARK_GREEN
	color_pivot.a = 0.5
	color_outline.a = 0.4

	current_control.draw_circle(control_pivot, 6.0, color_outline) # Outline.
	current_control.draw_circle(control_pivot, 4.0, color_pivot)
	current_control.draw_line(control_pivot - Vector2(8, 0), control_pivot + Vector2(8, 0), color_pivot, 2.0)
	current_control.draw_line(control_pivot - Vector2(0, 8), control_pivot + Vector2(0, 8), color_pivot, 2.0)


func _get_param(id: String) -> EffectParam:
	for effect_param: EffectParam in effect.params:
		if effect_param.id == id:
			return effect_param
	return null


func _project_to_control(project_position: Vector2) -> Vector2:
	var ratio: Vector2 = current_control.size / Vector2(Project.data.resolution)
	return project_position * ratio


func _control_to_project(control_delta: Vector2) -> Vector2:
	var ratio: Vector2 = Vector2(Project.data.resolution) / current_control.size
	return control_delta * ratio


func _get_source_corners() -> Array[Vector2]:
	var resolution: Vector2 = Vector2(Project.get_resolution())
	return [Vector2.ZERO, Vector2(resolution.x, 0.0), resolution, Vector2(0.0, resolution.y)]


func _get_transformed_corners() -> PackedVector2Array:
	current_position = effect.get_value(param_position, frame)
	current_scale = effect.get_value(param_scale, frame)
	current_rotation = effect.get_value(param_rotation, frame)
	var rotation_rad: float = deg_to_rad(current_rotation)
	current_pivot = Vector2(effect.get_value(param_pivot, frame) as Vector2)
	var transformed_corners: PackedVector2Array = PackedVector2Array()
	for source_corner: Vector2 in _get_source_corners():
		var transformed_corner: Vector2 = ((source_corner - current_pivot) * current_scale)
		transformed_corner = transformed_corner.rotated(rotation_rad) + current_pivot + current_position
		transformed_corners.append(_project_to_control(transformed_corner))
	return transformed_corners


func _get_hovered_corner_index(mouse_position: Vector2) -> int:
	var best_index: int = -1
	var best_distance: float = CORNER_HIT_RADIUS
	for corner_index: int in control_corners.size():
		var distance: float = mouse_position.distance_to(control_corners[corner_index])
		if distance <= best_distance:
			best_distance = distance
			best_index = corner_index
	return best_index
