class_name ATOWave
extends ColorRect

signal seek_requested(position: float)
signal zoom_requested(new_duration: float)


const PREVIEW_DURATION: float = 30 ## Seconds of duration shown.


var file_id: int = -1: set = set_file_id
var wave_offset: float = 0.0: set = set_wave_offset
var wave_modifier: int = 1: set = set_wave_modifier
var playback_position: float = 0.0
var preview_duration: float = 30.0

var _seeking: bool = false



func set_file_id(new_file_id: int) -> void:
	file_id = new_file_id
	queue_redraw()


func set_wave_offset(new_wave_offset: float) -> void:
	wave_offset = new_wave_offset
	queue_redraw()


func set_wave_modifier(new_wave_modifier: int) -> void:
	wave_modifier = new_wave_modifier
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event
		match (event as InputEventMouseButton).button_index:
			MOUSE_BUTTON_LEFT: _seeking = mouse_event.pressed
			MOUSE_BUTTON_WHEEL_UP: zoom_requested.emit(maxf(1.0, preview_duration / 1.2))
			MOUSE_BUTTON_WHEEL_DOWN: zoom_requested.emit(minf(300.0, preview_duration * 1.2))

		if _seeking:
			var seek_time: float = (mouse_event.position.x / size.x) * preview_duration
			seek_requested.emit(clampf(seek_time, 0.0, preview_duration))
	elif event is InputEventMouseMotion and _seeking:
		var seek_time: float = (get_local_mouse_position().x / size.x) * preview_duration
		seek_requested.emit(clampf(seek_time, 0.0, preview_duration))
	elif event is InputEventMagnifyGesture:
		var magnify_event: InputEventMagnifyGesture = event as InputEventMagnifyGesture
		if not is_equal_approx(magnify_event.factor, 1.0):
			zoom_requested.emit(clampf(preview_duration / magnify_event.factor, 1.0, 300.0))
		accept_event()
	elif event is InputEventPanGesture:
		var pan_event: InputEventPanGesture = event as InputEventPanGesture
		var pan_delta: float = pan_event.delta.y if absf(pan_event.delta.y) >= absf(pan_event.delta.x) else pan_event.delta.x
		if not is_zero_approx(pan_delta):
			zoom_requested.emit(clampf(preview_duration * pow(1.2, clampf(pan_delta, -3.0, 3.0)), 1.0, 300.0))
		accept_event()


func _draw() -> void:
	if file_id == -1 or not FileLogic.audio_wave.has(file_id): return

	var wave_streams: Dictionary = FileLogic.audio_wave[file_id]
	var wave_dict: Dictionary = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})
	if wave_dict.is_empty(): return

	var wave_data: PackedFloat32Array = wave_dict.get(1, PackedFloat32Array())
	var area_width: float = size.x
	var area_height: float = size.y
	var center_y: float = area_height / 2.0

	# Calculating preview duration scale.
	var pixels_per_sec: float = area_width / preview_duration
	var pixel_offset: float = wave_offset * pixels_per_sec

	var framerate: float = Project.data.framerate
	var total_frames: int = wave_data.size()
	var max_visible_frames: int = floori(preview_duration * framerate)

	var step: float = maxi(1, int(max_visible_frames/ area_width))
	var start_index: int = 0
	if pixel_offset < 0:
		start_index = int(absf(pixel_offset) / (pixels_per_sec / framerate))
	var end_index: int = min(total_frames, start_index + max_visible_frames + 1)

	# - Draw wave.
	for i: int in range(start_index, end_index, step):
		var value: float = wave_data[i]
		var time: float = i / framerate
		var pos_x: float = (time * pixels_per_sec) + pixel_offset
		if pos_x > area_width: break

		var height: float = clampf(value * wave_modifier, 0.0, 1.0) * (area_height * 0.9)
		var from: Vector2 = Vector2(pos_x, center_y - height / 2.0)
		var to: Vector2 = Vector2(pos_x, center_y + height / 2.0)
		draw_line(from, to, get_theme_color("wave_color", "ATOWave"))

	# - Draw playhead.
	var playhead_x: float = (playback_position / preview_duration) * size.x
	if playhead_x >= 0 and playhead_x <= size.x:
		draw_line(Vector2(playhead_x, 0), Vector2(playhead_x, size.y), get_theme_color("playhead_color", "ATOWave"), 2.0)
