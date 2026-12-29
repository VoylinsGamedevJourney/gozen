class_name KeyframeTrack
extends ColorRect

signal keyframe_added_effect(frame: int)
signal keyframe_moved_effect(old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool)
signal keyframe_deleted_effect(frame: int)
signal keyframe_dragged_to(frame: int)


const MARGIN: float = 8.0
const KEYFRAME_RADIUS: float = 6.0
const HEIGHT: float = 24.0

const MIN_ZOOM: float = 0.01
const MAX_ZOOM: float = 200.0


var effect: Effect
var clip_duration: int
var current_relative_frame: int = 0
var selected_param_id: String = ""

var zoom: float = 1.0

var _hovered_frame: int = -1
var _dragged_frame: int = -1
var _is_dragging: bool = false
var _is_scrubbing: bool = false
var _drag_start_pos: Vector2 = Vector2.ZERO



func setup(p_effect: Effect, p_duration: int, p_current_frame: int, p_selected_param_id: String = "") -> void:
	effect = p_effect
	clip_duration = p_duration
	current_relative_frame = p_current_frame
	selected_param_id = p_selected_param_id
	custom_minimum_size.y = HEIGHT
	color = get_theme_color("bg_color", "KeyframeTrack")
	queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		color = get_theme_color("bg_color", "KeyframeTrack")


func _gui_input(event: InputEvent) -> void:
	if event.is_action("timeline_zoom_in") and event.is_pressed():
		set_zoom(zoom * 1.2, get_global_mouse_position().x)
		accept_event()
		return
	elif event.is_action("timeline_zoom_out") and event.is_pressed():
		set_zoom(zoom / 1.2, get_global_mouse_position().x)
		accept_event()
		return

	if event is InputEventMouseMotion:
		_gui_mouse_motion(event as InputEventMouseMotion)
	elif event is InputEventMouseButton:
		_gui_mouse_button(event as InputEventMouseButton)
	elif event is InputEventMagnifyGesture:
		_gui_magnify_gesture(event as InputEventMagnifyGesture)
	elif event is InputEventPanGesture:
		_gui_pan_gesture(event as InputEventPanGesture)


func _gui_mouse_motion(event: InputEventMouseMotion) -> void:
	var mouse_x: float = get_local_mouse_position().x
	var frame: int = _get_frame_at_x(mouse_x)

	var max_frame_index: int = maxi(0, clip_duration - 1)
	if _is_dragging:
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			if get_local_mouse_position().distance_to(_drag_start_pos) > 3.0:
				frame = clampi(frame, 0, max_frame_index)
				keyframe_dragged_to.emit(frame)
				queue_redraw()
		else:
			_is_dragging = false
			_dragged_frame = -1
			EditorCore.finish_scrub()
			queue_redraw()
	elif _is_scrubbing:
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			frame = clampi(frame, 0, max_frame_index)
			keyframe_dragged_to.emit(frame)
			queue_redraw()
		else:
			_is_scrubbing = false
			EditorCore.finish_scrub()
	else:
		_hovered_frame = _find_closest_keyframe(frame)
		if _hovered_frame != -1:
			mouse_default_cursor_shape = CURSOR_POINTING_HAND
		else:
			mouse_default_cursor_shape = CURSOR_ARROW
		queue_redraw()


func _gui_mouse_button(event: InputEventMouseButton) -> void:
	if event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.double_click:
				if _is_scrubbing:
					_is_scrubbing = false
					EditorCore.finish_scrub()
				_is_dragging = false
				_dragged_frame = -1

				var mouse_x: float = get_local_mouse_position().x
				var frame: int = clampi(_get_frame_at_x(mouse_x), 0, maxi(0, clip_duration - 1))
				var target_frame: int = _find_closest_keyframe(frame)
				if target_frame == -1:
					target_frame = frame
				keyframe_added_effect.emit(target_frame)
				_hovered_frame = target_frame
				queue_redraw()
				accept_event()
				return

			if _hovered_frame != -1:
				_is_dragging = true
				_dragged_frame = _hovered_frame
				_drag_start_pos = get_local_mouse_position()
				if EditorCore.is_playing and Settings.get_module_setting("core_timeline_panel", "pause_after_drag", false):
					EditorCore.is_playing = false
				keyframe_dragged_to.emit(_dragged_frame)
			else:
				_is_scrubbing = true
				if EditorCore.is_playing and Settings.get_module_setting("core_timeline_panel", "pause_after_drag", false):
					EditorCore.is_playing = false
				var mouse_x: float = get_local_mouse_position().x
				var frame: int = clampi(_get_frame_at_x(mouse_x), 0, maxi(0, clip_duration - 1))
				keyframe_dragged_to.emit(frame)
				queue_redraw()
		elif event.button_index == MOUSE_BUTTON_RIGHT and _hovered_frame > 0:
			keyframe_deleted_effect.emit(_hovered_frame)
			_hovered_frame = -1
			mouse_default_cursor_shape = CURSOR_ARROW
			queue_redraw()
	else: # Not pressed.
		if _is_dragging and event.button_index == MOUSE_BUTTON_LEFT:
			var final_pos: Vector2 = get_local_mouse_position()
			var new_frame: int = clampi(_get_frame_at_x(final_pos.x), 0, maxi(0, clip_duration - 1))
			if _dragged_frame != -1 and new_frame != _dragged_frame and final_pos.distance_to(_drag_start_pos) > 3.0:
				var preserve_existing: bool = Input.is_key_pressed(KEY_SHIFT)
				var is_copy: bool = Utils.is_command_or_control_key_pressed()
				keyframe_moved_effect.emit(_dragged_frame, new_frame, preserve_existing, is_copy)
			_is_dragging = false
			_dragged_frame = -1
			EditorCore.finish_scrub()
			queue_redraw()

		elif _is_scrubbing and event.button_index == MOUSE_BUTTON_LEFT:
			_is_scrubbing = false
			EditorCore.finish_scrub()


func _gui_magnify_gesture(event: InputEventMagnifyGesture) -> void:
	if not is_equal_approx(event.factor, 1.0):
		set_zoom(zoom * event.factor, get_global_mouse_position().x)
	accept_event()


func _gui_pan_gesture(event: InputEventPanGesture) -> void:
	if event.is_command_or_control_pressed():
		var pan_delta: float = event.delta.y if absf(event.delta.y) >= absf(event.delta.x) else event.delta.x
		if not is_zero_approx(pan_delta):
			set_zoom(zoom * pow(1.2, clampf(-pan_delta, -3.0, 3.0)), get_global_mouse_position().x)
		accept_event()


func _draw() -> void:
	var width: float = size.x - (MARGIN * 2)
	var mid_y: float = size.y / 2.0

	draw_rect(Rect2(MARGIN, mid_y - 2, width, 4), get_theme_color("track_bar_color", "KeyframeTrack"))

	if clip_duration > 0:
		var line_color: Color = get_theme_color("track_bar_color", "KeyframeTrack")
		line_color.a = 0.8
		var max_frame: float = maxf(1.0, float(clip_duration - 1))
		var pixels_per_frame: float = width / max_frame
		var step: int = maxi(1, int(5.0 / pixels_per_frame))
		for i: int in range(0, clip_duration, step):
			var frame_x: float = MARGIN + (float(i) / max_frame) * width
			var line_h: float = 6.0 if i % (step * 5) == 0 else 3.0
			draw_line(Vector2(frame_x, mid_y - 2 - line_h), Vector2(frame_x, mid_y - 2), line_color, 1.0)

		var playhead_x: float = MARGIN + (float(current_relative_frame) / max_frame) * width
		playhead_x = clamp(playhead_x, MARGIN, size.x - MARGIN)
		draw_line(Vector2(playhead_x, 2), Vector2(playhead_x, size.y - 2), Color(1, 1, 1, 0.5), 1.0)
		draw_line(Vector2(playhead_x + 1, 2), Vector2(playhead_x + 1, size.y - 2), Color(1, 1, 1, 0.3), 1.0)
	if not effect:
		return

	var unique_frames: Dictionary = {}
	for param: EffectParam in effect.params:
		if not param.keyframeable:
			continue
		if not selected_param_id.is_empty() and param.id != selected_param_id:
			continue
		if effect.keyframes.has(param.id):
			for frame: int in effect.keyframes[param.id]:
				unique_frames[int(frame)] = true

	for frame_int: int in unique_frames.keys():
		var draw_frame_val: int = frame_int

		# If dragging this specific keyframe, verify position based on mouse.
		if _is_dragging and frame_int == _dragged_frame:
			if get_local_mouse_position().distance_to(_drag_start_pos) > 3.0:
				draw_frame_val = clampi(_get_frame_at_x(get_local_mouse_position().x), 0, maxi(0, clip_duration - 1))

		var max_frame: float = maxf(1.0, float(clip_duration - 1))
		var ratio: float = float(draw_frame_val) / max_frame
		var pos: Vector2 = Vector2(MARGIN + (ratio * width), mid_y)
		var keyframe_color: Color = get_theme_color("keyframe_color", "KeyframeTrack")

		if frame_int == _hovered_frame or (_is_dragging and frame_int == _dragged_frame):
			keyframe_color = get_theme_color("selected_color", "KeyframeTrack")

		var points: PackedVector2Array = [
			pos + Vector2(0, -KEYFRAME_RADIUS),
			pos + Vector2(KEYFRAME_RADIUS, 0),
			pos + Vector2(0, KEYFRAME_RADIUS),
			pos + Vector2(-KEYFRAME_RADIUS, 0)
		]
		draw_colored_polygon(points, keyframe_color)
		draw_polyline(points, keyframe_color.darkened(0.2), 1.0)


func _get_frame_at_x(x_pos: float) -> int:
	if clip_duration <= 1:
		return 0
	var width: float = size.x - (MARGIN * 2)
	if width <= 0:
		return 0
	var ratio: float = (x_pos - MARGIN) / width
	return roundi(ratio * float(clip_duration - 1))


func _find_closest_keyframe(target_frame: int) -> int:
	if not effect:
		return -1

	var width: float = size.x - (MARGIN * 2)
	var pixel_per_frame: float = width / maxf(1.0, float(clip_duration - 1))
	var threshold_frames: int = int(8.0 / pixel_per_frame)
	if threshold_frames < 2:
		threshold_frames = 2

	# Check matching params for closest frame.
	var found_frame: int = -1
	var min_dist: int = 9999999
	for param: EffectParam in effect.params:
		if not param.keyframeable or not effect.keyframes.has(param.id):
			continue
		if not selected_param_id.is_empty() and param.id != selected_param_id:
			continue
		for frame: int in effect.keyframes[param.id]:
			var dist: int = abs(frame - target_frame)
			if dist <= threshold_frames and dist < min_dist:
				min_dist = dist
				found_frame = frame
	return found_frame


func set_zoom(new_zoom: float, global_mouse_x: float = -1.0) -> void:
	var scroll: ScrollContainer = get_parent() as ScrollContainer
	if not scroll:
		return
	var old_zoom: float = zoom
	var clamped_new_zoom: float = clampf(new_zoom, MIN_ZOOM, MAX_ZOOM)
	if clamped_new_zoom == old_zoom:
		return

	var base_width: float = scroll.size.x
	var new_size_x: float = base_width * clamped_new_zoom if clamped_new_zoom > 1.0 else base_width
	var target_scroll: int = scroll.scroll_horizontal
	if global_mouse_x >= 0:
		var mouse_viewport_offset: float = global_mouse_x - scroll.global_position.x
		var absolute_x: float = scroll.scroll_horizontal + mouse_viewport_offset
		var zoom_ratio: float = clamped_new_zoom / old_zoom
		var new_absolute_x: float = absolute_x * zoom_ratio
		target_scroll = maxi(0, int(new_absolute_x - mouse_viewport_offset))
	if clamped_new_zoom < old_zoom:
		scroll.scroll_horizontal = target_scroll

	zoom = clamped_new_zoom
	custom_minimum_size.x = base_width * zoom if zoom > 1.0 else 0.0
	scroll.get_h_scroll_bar().max_value = new_size_x
	if clamped_new_zoom >= old_zoom:
		scroll.scroll_horizontal = target_scroll

	queue_redraw()


func set_selected_param_id(param_id: String) -> void:
	selected_param_id = param_id
	_hovered_frame = -1
	queue_redraw()
