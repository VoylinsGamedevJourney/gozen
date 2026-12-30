extends Control

enum SPLIT_AUDIO { NONE, SHIFT, CTRL }


const WAVE_HEIGHT_RATIO: float = 0.4


@onready var scroll_container: ScrollContainer = get_parent().get_parent()


var _draggable: Draggable = null

var _offset_frames: int = 0
var _split_audio: SPLIT_AUDIO = SPLIT_AUDIO.NONE

var _preview_size: Vector2 = Vector2.ZERO
var _preview_pos: Vector2 = Vector2.ZERO

var _box_pos: Vector2 = Vector2.ZERO
var _clip_rect: Rect2 = Rect2()

var _wave_file_id: int = 0
var _wave_offset: float = 0.0 ## In seconds.
var _wave_streams: Dictionary = {}
var _wave_dict: Dictionary = {}
var _is_muted: bool = false

# Theming colors.
var _theme_color_speeding: Color = Color.ORANGE
var _theme_color_resizing: Color = Color.WHEAT
	# Wave colors.
var _theme_color_wave: Color = Color.PURPLE
var _theme_color_wave_muted: Color = Color.LIGHT_PINK

# Theming styles.
var _theme_style_preview: StyleBox = StyleBox.new()
var _theme_style_invalid: StyleBox = StyleBox.new()



func _ready() -> void:
	_on_theme_changed()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_on_theme_changed()


func _on_theme_changed() -> void:
	_theme_color_speeding = get_theme_color("speeding", "Timeline")
	_theme_color_resizing = get_theme_color("resizing", "Timeline")
	# Wave colors.
	_theme_color_wave = get_theme_color("audio_wave", "Timeline")
	_theme_color_wave_muted = get_theme_color("audio_wave_muted", "Timeline")

	# Styles.
	_theme_style_preview = get_theme_stylebox("ClipPreview", "Timeline")
	_theme_style_invalid = get_theme_stylebox("ClipInvalid", "Timeline")


func _draw() -> void:
	if Timeline.current_state == Timeline.State.RESIZING:
		_handle_clip(false)
	if Timeline.current_state == Timeline.State.SPEEDING:
		_handle_clip(true)
	elif Timeline.current_state in [Timeline.State.DROPPING, Timeline.State.MOVING]:
		if Timeline.draggable != null:
			_handle_draggable()


func _get_wave_dict(index: int) -> Dictionary:
	if _wave_streams.is_empty():
		return {}
	elif _wave_streams.has(index):
		return _wave_streams[index]
	elif index != -1:
		return {}
	return _wave_streams[-1] if _wave_streams.has(-1) else _wave_streams.values()[0]


func _set_wave_source(clip: ClipData) -> void:
	_wave_file_id = clip.file
	_wave_offset = 0.0
	var effects: ClipEffects = clip.effects

	if clip.effects and effects.ato_active and effects.ato_file != -1:
		_wave_file_id = effects.ato_file
		_wave_offset = effects.ato_offset
		return

	var target_file: FileData = FileLogic.get_data(clip.file)
	if target_file and target_file.ato_active and target_file.ato_file != -1:
		_wave_file_id = target_file.ato_file
		_wave_offset = target_file.ato_offset


#--- HANDLERS ---

func _handle_draggable() -> void:
	_draggable = Timeline.draggable
	var default_split: bool = Settings.get_module_setting("core_timeline_panel", "video_drag_default_split", false)
	if _draggable.is_file:
		var split_all_audio: bool = Input.is_key_pressed(KEY_SHIFT)
		if default_split:
			split_all_audio = not split_all_audio

		if split_all_audio:
			_split_audio = SPLIT_AUDIO.SHIFT
		elif Utils.is_command_or_control_key_pressed():
			_split_audio = SPLIT_AUDIO.NONE
		else:
			_split_audio = SPLIT_AUDIO.CTRL
		_offset_frames = 0
		for file: FileData in _draggable.get_preview_files():
			_offset_frames += _handle_draggable_file(file)
		return

	# For preview clips only.
	for clip_id: int in _draggable.ids:
		var clip: ClipData = ClipLogic.get_data(clip_id)
		var track: int = clip.track
		_preview_pos.x = (clip.start + _draggable.frame_offset) * Timeline.zoom
		_preview_pos.y = (track + _draggable.track_offset) * Timeline.track_total_size
		_preview_size.x = clip.duration * Timeline.zoom
		_preview_size.y = Timeline.track_height

		_clip_rect = Rect2(_preview_pos, _preview_size)
		_draw_preview_box(_clip_rect)
		_set_wave_source(clip)

		_wave_streams = FileLogic.audio_wave.get(_wave_file_id, {})
		_wave_dict = _get_wave_dict(clip.effects.audio_stream_index)
		if not _wave_dict.is_empty():
			var begin: int = (clip.begin - int(_wave_offset * Project.data.framerate))
			_is_muted = TrackLogic.tracks[track].is_muted or clip.effects.is_muted
			_draw_wave(begin, clip.duration, clip.speed, _should_draw_wave_bottom_section(clip.type))


func _handle_draggable_file(file: FileData) -> int: ## Returns file duration.
	if not file:
		return 0
	var multi_audio_streams: bool = file.audio_streams.size() > 0
	var is_video: bool = file.type & Type.VIDEO
	var is_split_video: bool = multi_audio_streams and is_video and _split_audio != 0
	_preview_size = Vector2(file.duration * Timeline.zoom, Timeline.track_height)
	if is_split_video:
		_draw_split_video_preview(file)
	else:
		_draw_clip_preview(file)
	return file.duration


func _handle_clip(is_speeding: bool) -> void:
	_draw_clip_resize_preview(Timeline.resize_target.clip, is_speeding)
	for linked_clip: ClipData in Timeline.resize_target.linked_clips:
		_draw_clip_resize_preview(linked_clip, is_speeding)


func _draw_clip_resize_preview(clip: ClipData, is_speeding: bool) -> void:
	var draw_start: float = clip.start
	var draw_length: int = clip.duration
	var draw_begin: int = clip.begin
	var draw_speed: float = clip.speed

	if not Timeline.resize_target.is_end:
		draw_start += Timeline.resize_target.delta
		draw_length -= Timeline.resize_target.delta
		if Timeline.current_state == Timeline.State.RESIZING:
			draw_begin += int(Timeline.resize_target.delta * clip.speed)
	else: draw_length += Timeline.resize_target.delta

	if is_speeding: draw_speed = (clip.duration * clip.speed) / float(maxi(draw_length, 1))

	_preview_pos = Vector2(draw_start * Timeline.zoom, clip.track * Timeline.track_total_size)
	_preview_size = Vector2(draw_length * Timeline.zoom, Timeline.track_height)
	_box_pos = Vector2(clip.start * Timeline.zoom, Timeline.track_total_size * clip.track)

	var clip_size: Vector2 = Vector2(clip.duration * Timeline.zoom, Timeline.track_height)
	_clip_rect = Rect2(_box_pos, clip_size)

	# Drawing the original clip box and actual resized box.
	draw_rect(_clip_rect, _theme_color_speeding if is_speeding else _theme_color_resizing)

	# Clip rect is re-used for the preview.
	_clip_rect = Rect2(_preview_pos, _preview_size)
	draw_style_box(_theme_style_preview, _clip_rect)

	_set_wave_source(clip)
	_wave_streams = FileLogic.audio_wave.get(_wave_file_id, {})
	_wave_dict = _get_wave_dict(clip.effects.audio_stream_index)
	if not _wave_dict.is_empty():
		var begin: int = (draw_begin - int(_wave_offset * Project.data.framerate))
		_is_muted = TrackLogic.tracks[clip.track].is_muted or clip.effects.is_muted
		_draw_wave(begin, draw_length, draw_speed, _should_draw_wave_bottom_section(clip.type))


#--- DRAW LOGIC ---

func _draw_split_video_preview(file: FileData) -> void:
	var video_preview_position: Vector2 = Vector2(
			(_draggable.frame_offset + _offset_frames) * Timeline.zoom,
			_draggable.track_offset * Timeline.track_total_size)
	_draw_preview_box(Rect2(video_preview_position, _preview_size))

	_wave_streams = FileLogic.audio_wave.get(file.id, {})
	if _split_audio == SPLIT_AUDIO.CTRL:
		var stream_index: int = file.audio_streams[0]
		_wave_dict = _get_wave_dict(stream_index)
		if not _wave_dict.is_empty():
			_clip_rect = Rect2(video_preview_position, _preview_size)
			_is_muted = false
			_draw_wave(0, file.duration, 1.0, _should_draw_wave_bottom_section(file.type))

	# Draw audio previews.
	var start_i: int = 0 if _split_audio == SPLIT_AUDIO.SHIFT else 1
	for i: int in range(start_i, file.audio_streams.size()):
		var audio_track_idx: int = _draggable.track_offset + 1 + (i - start_i)
		var audio_preview_position: Vector2 = Vector2(
				(_draggable.frame_offset + _offset_frames) * Timeline.zoom,
				audio_track_idx * Timeline.track_total_size)
		_clip_rect = Rect2(audio_preview_position, _preview_size)
		_draw_preview_box(_clip_rect)

		var stream_index: int = file.audio_streams[i]
		_wave_dict = _get_wave_dict(stream_index)
		if not _wave_dict.is_empty():
			_is_muted = false
			_draw_wave(0, file.duration, 1.0)


func _draw_clip_preview(file: FileData) -> void:
	_preview_pos.x = (_draggable.frame_offset + _offset_frames) * Timeline.zoom
	_preview_pos.y = _draggable.track_offset * Timeline.track_total_size
	_clip_rect = Rect2(_preview_pos, _preview_size)
	_draw_preview_box(_clip_rect)
	if file.type & Type.GROUP_AUDIO:
		_wave_streams = FileLogic.audio_wave.get(file.id, {})
		_wave_dict = _get_wave_dict(-1)
		if not _wave_dict.is_empty():
			_is_muted = false
			_draw_wave(0, file.duration, 1.0, _should_draw_wave_bottom_section(file.type))


func _draw_preview_box(target_rect: Rect2) -> void:
	if Timeline.drop_valid:
		draw_style_box(_theme_style_preview, target_rect)
	elif has_theme_stylebox("ClipInvalid", "Timeline"):
		draw_style_box(_theme_style_invalid, target_rect)
	else:
		print("DrawPreview: The current theme does not have a ClipInvalid stylebox! (Drawing no invalid preview)")


func _should_draw_wave_bottom_section(type_flags: int) -> bool:
	if (type_flags & (Type.VIDEO | Type.IMAGE)) == 0:
		return false
	return (Settings.get_module_setting("core_timeline_panel", "clip_previews", 1) as int) != 0


func _draw_wave(begin: int, total_duration: int, speed: float, use_bottom_section: bool = false) -> void:
	var lod: int = 1
	if Timeline.zoom < 0.2:
		lod = 16
	elif Timeline.zoom < 0.8:
		lod = 4
	begin /= lod

	var duration: int = int(total_duration / float(lod))
	var wave_data: PackedFloat32Array = _wave_dict.get(lod, [])
	if wave_data.is_empty():
		return

	var zoom: float = Timeline.zoom * lod
	var height: float = _clip_rect.size.y * WAVE_HEIGHT_RATIO if use_bottom_section else _clip_rect.size.y
	var base_x: float = _clip_rect.position.x
	var base_y: float = _clip_rect.position.y + (_clip_rect.size.y - height if use_bottom_section else 0.0)
	var step: int = maxi(1, int(2.0 / zoom))

	var start_i: int = 0
	var end_i: int = duration

	var scroll_start: float = Timeline.scroll_x
	var scroll_end: float = scroll_start + scroll_container.size.x
	if base_x < scroll_start:
		start_i = floori((scroll_start - base_x) / zoom)
	if base_x + (duration * zoom) > scroll_end:
		end_i = ceili((scroll_end - base_x) / zoom)
	start_i -= start_i % step

	var waveform_style: int = Settings.get_audio_waveform_style()
	var waveform_amp: float = Settings.get_audio_waveform_amp()

	for i: int in range(start_i, end_i, step):
		var wave_index: int = begin + int(i * speed)
		if wave_index < 0 or wave_index >= wave_data.size():
			continue

		var max_value: float = 0.0
		var end: int = mini(wave_index + maxi(1, int(step * speed)), wave_data.size())
		for index: int in range(wave_index, end):
			if wave_data[index] > max_value:
				max_value = wave_data[index]

		var normalized_height: float = max_value * waveform_amp
		var block_height: float = clampf(normalized_height * (height * 0.9), 0, height)
		var block_pos_y: float = base_y
		if waveform_style == SettingsData.AudioWaveformStyle.CENTER:
			block_pos_y = base_y + (height - block_height) / 2.0
		elif waveform_style == SettingsData.AudioWaveformStyle.BOTTOM_TO_TOP:
				block_pos_y = base_y + height - block_height

		var block_x: float = base_x + (i * zoom)
		var block_w: float = zoom * step
		if block_x + block_w > base_x + _clip_rect.size.x:
			block_w = (base_x + _clip_rect.size.x) - block_x

		if block_w > 0:
			var color: Color = _theme_color_wave_muted if _is_muted else _theme_color_wave
			draw_rect(Rect2(block_x, block_pos_y, block_w, block_height), color)
