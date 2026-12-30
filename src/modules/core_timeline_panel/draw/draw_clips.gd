extends Control

const FADE_HANDLE_SIZE: float = 3.5
const CLIP_TEXT_OFFSET: Vector2 = Vector2(5, 12)

const SPLIT_PREVIEW_TRACK_HEIGHT: float = 60.0
const WAVE_HEIGHT_RATIO: float = 0.4

const PREVIEW_MARGIN: float = 3.0 ## Border spacing.
const PREVIEW_CELL_WIDTH: float = 96.0
const PREVIEW_CELL_HEIGHT: float = 54.0
const PREVIEW_SHEET_COLUMNS: int = 15
const PREVIEW_SHEET_ROWS: int = 8
const PREVIEW_THUMBS_PER_SHEET: int = PREVIEW_SHEET_COLUMNS * PREVIEW_SHEET_ROWS

const FOCUS_FLAG: int = 1 << 30


@onready var scroll_container: ScrollContainer = get_parent().get_parent()


var _audio_wave: PackedFloat32Array
var _has_visual_preview: bool

# Module settings:
var _clip_preview_mode: int = 1
var _preview_overlap_mode: int = 0

# Theme stuff:
var _theme_font: Font = get_theme_default_font()
var _theme_color_clip_text: Color = Color.WHITE
var _theme_color_speed_tint: Color = Color.GRAY
	# fade colors.
var _theme_color_fade_line: Color = Color.LIGHT_GRAY
var _theme_color_fade_area: Color = Color.WHITE_SMOKE
var _theme_color_fade_handle: Color = Color.LIGHT_BLUE
	# track colors.
var _theme_color_track_muted: Color = Color.RED
var _theme_color_track_locked: Color = Color.DARK_GRAY
	# Wave colors.
var _theme_color_wave: Color = Color.PURPLE
var _theme_color_wave_muted: Color = Color.LIGHT_PINK
	# Style boxes for clips.
var _theme_styles: Dictionary[int, StyleBox] = {
	Type.TEXT: StyleBox.new(), Type.IMAGE: StyleBox.new(),
	Type.AUDIO: StyleBox.new(), Type.VIDEO: StyleBox.new(),
	Type.COLOR: StyleBox.new(), Type.SCENE: StyleBox.new(),
	Type.TEXT | FOCUS_FLAG: StyleBox.new(), Type.IMAGE | FOCUS_FLAG: StyleBox.new(),
	Type.AUDIO | FOCUS_FLAG: StyleBox.new(), Type.VIDEO | FOCUS_FLAG: StyleBox.new(),
	Type.COLOR | FOCUS_FLAG: StyleBox.new(), Type.SCENE | FOCUS_FLAG: StyleBox.new()}


var _current_clip: ClipData = null



func _ready() -> void:
	Settings.on_waveform_update.connect(queue_redraw)
	Thumbnailer.thumb_generated.connect(queue_redraw.unbind(1))
	Thumbnailer.clip_preview_sheets_generated.connect(queue_redraw.unbind(1))
	Settings.on_module_setting_changed.connect(_on_module_setting_changed)
	_on_module_setting_changed("", "", "") # Just quick setting of module settings.
	_on_theme_changed()


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_on_theme_changed()


func _on_module_setting_changed(module_folder: String, setting_id: String, _value: Variant) -> void:
	_clip_preview_mode = Settings.get_module_setting("core_timeline_panel", "clip_previews", 1) as int
	_preview_overlap_mode = Settings.get_module_setting("core_timeline_panel", "allow_preview_overlapping", 0) as int
	if module_folder == "core_timeline_panel" and setting_id in ["clip_previews", "allow_preview_overlapping"]:
		queue_redraw()


func _on_theme_changed() -> void:
	_theme_font = get_theme_default_font()
	_theme_color_clip_text = get_theme_color("clip_text", "Timeline")
	_theme_color_speed_tint = get_theme_color("speed_tint", "Timeline")
	# Fade colors.
	_theme_color_fade_line = get_theme_color("fade_line", "Timeline")
	_theme_color_fade_area = get_theme_color("fade_area", "Timeline")
	_theme_color_fade_handle = get_theme_color("fade_handle", "Timeline")
	# Track colors.
	_theme_color_track_muted = get_theme_color("track_muted", "Timeline")
	_theme_color_track_locked = get_theme_color("track_locked", "Timeline")
	# Wave colors.
	_theme_color_wave = get_theme_color("audio_wave", "Timeline")
	_theme_color_wave_muted = get_theme_color("audio_wave_muted", "Timeline")
	# Clip styles.
	_theme_styles[Type.TEXT] = get_theme_stylebox("ClipTextNormal", "Timeline")
	_theme_styles[Type.IMAGE] = get_theme_stylebox("ClipImageNormal", "Timeline")
	_theme_styles[Type.AUDIO] = get_theme_stylebox("ClipAudioNormal", "Timeline")
	_theme_styles[Type.VIDEO] = get_theme_stylebox("ClipVideoNormal", "Timeline")
	_theme_styles[Type.COLOR] = get_theme_stylebox("ClipColorNormal", "Timeline")
	_theme_styles[Type.SCENE] = get_theme_stylebox("ClipSceneNormal", "Timeline")
	_theme_styles[Type.TEXT | FOCUS_FLAG] = get_theme_stylebox("ClipTextFocus", "Timeline")
	_theme_styles[Type.IMAGE | FOCUS_FLAG] = get_theme_stylebox("ClipImageFocus", "Timeline")
	_theme_styles[Type.AUDIO | FOCUS_FLAG] = get_theme_stylebox("ClipAudioFocus", "Timeline")
	_theme_styles[Type.VIDEO | FOCUS_FLAG] = get_theme_stylebox("ClipVideoFocus", "Timeline")
	_theme_styles[Type.COLOR | FOCUS_FLAG] = get_theme_stylebox("ClipColorFocus", "Timeline")
	_theme_styles[Type.SCENE | FOCUS_FLAG] = get_theme_stylebox("ClipSceneFocus", "Timeline")


func _draw() -> void:
	var visible_start: int = floori(Timeline.scroll_x / Timeline.zoom)
	var visible_end: int = ceili(visible_start + (scroll_container.size.x / Timeline.zoom))

	var visible_clips: Array[ClipData] = _get_visible(visible_start, visible_end)
	var handled_clips: Array[ClipData] = []

	# Remove preview from visible clips.
	if Timeline.draggable != null and not Timeline.draggable.is_file:
		if Timeline.current_state in [Timeline.State.MOVING, Timeline.State.DROPPING, Timeline.State.RESIZING]:
			for clip_id: int in Timeline.draggable.ids:
				_current_clip = ClipLogic.get_data(clip_id)
				visible_clips.erase(_current_clip)

	# - Clip blocks
	for clip: ClipData in visible_clips:
		if clip not in handled_clips:
			_current_clip = clip
			_draw_clip()

	# - Draw track state overlays (locked, muted, invisible)
	for i: int in TrackLogic.tracks.size():
		var track: TrackData = TrackLogic.tracks[i]
		var y_pos: float = Timeline.track_total_size * i
		var track_rect: Rect2 = Rect2(Timeline.scroll_x, y_pos, scroll_container.size.x, Timeline.track_total_size)

		if track.is_muted or not track.is_visible:
			draw_rect(track_rect, _theme_color_track_muted)

		if track.is_locked:
			draw_rect(track_rect, _theme_color_track_locked)


func _get_visible(start: int, end: int) -> Array[ClipData]:
	var data: Array[ClipData] = []
	for track: int in TrackLogic.tracks.size():
		data.append_array(TrackLogic.get_clips_in_range(track, start, end))
	return data


func _draw_clip() -> void:
	var box_type: int = 1 if _current_clip in ClipLogic.active_clips else 0
	var box_pos: Vector2 = Vector2(_current_clip.start * Timeline.zoom, Timeline.track_total_size * _current_clip.track)
	var clip_rect: Rect2 = Rect2(box_pos, Vector2(_current_clip.duration * Timeline.zoom, Timeline.track_height))
	var text_pos_x: float = box_pos.x
	var clip_end_x: float = box_pos.x + (_current_clip.duration * Timeline.zoom)
	if text_pos_x < Timeline.scroll_x and text_pos_x + CLIP_TEXT_OFFSET.x <= clip_end_x:
		text_pos_x = Timeline.scroll_x

	var visible_rect: Rect2 = Rect2(Timeline.scroll_x - 100, box_pos.y, scroll_container.size.x + 200, Timeline.track_height)
	var final_rect: Rect2 = clip_rect.intersection(visible_rect)
	if final_rect.size.x > 0:
		var style_id: int = _current_clip.type
		if box_type == 1:
			style_id |= FOCUS_FLAG
		draw_style_box(_theme_styles[style_id], final_rect)

	# - Create audio wave data
	var wave_file_id: int = _current_clip.file
	var wave_offset_sec: float = 0.0
	if _current_clip.effects.ato_active and _current_clip.effects.ato_file != -1:
		wave_file_id = _current_clip.effects.ato_file
		wave_offset_sec = _current_clip.effects.ato_offset
	else:
		var target_file: FileData = FileLogic.get_data(_current_clip.file)
		if target_file and target_file.ato_active and target_file.ato_file != -1:
			wave_file_id = target_file.ato_file
			wave_offset_sec = target_file.ato_offset

	var wave_streams: Dictionary = FileLogic.audio_wave.get(wave_file_id, {})
	var wave_dict: Dictionary = {}
	if wave_streams.has(_current_clip.effects.audio_stream_index):
		wave_dict = wave_streams[_current_clip.effects.audio_stream_index]
	elif _current_clip.effects.audio_stream_index == -1:
		wave_dict = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})

	var lod: int = 1
	if Timeline.zoom < 0.2:
		lod = 16
	elif Timeline.zoom < 0.8:
		lod = 4

	_audio_wave = wave_dict.get(lod, PackedFloat32Array()) as PackedFloat32Array
	_has_visual_preview = _clip_preview_mode != 0 and (_current_clip.type & (Type.VIDEO | Type.IMAGE)) != 0

	var is_muted: bool = TrackLogic.tracks[_current_clip.track].is_muted or _current_clip.effects.is_muted
	var allow_preview_split: bool = false
	if _preview_overlap_mode == 0: # Auto.
		allow_preview_split = Timeline.track_height >= SPLIT_PREVIEW_TRACK_HEIGHT
	elif _preview_overlap_mode == 2: # False (never overlap).
		allow_preview_split = true

	# - Clip previews (Drawn behind audio waves when overlapping)
	if _clip_preview_mode != 0 and final_rect.size.x >= 4.0 and clip_rect.size.x >= 8.0:
		var preview_rect: Rect2 = clip_rect
		var is_preview_split: bool = _has_visual_preview and not _audio_wave.is_empty() and allow_preview_split
		if is_preview_split:
			preview_rect.size.y = clip_rect.size.y * (1.0 - WAVE_HEIGHT_RATIO)
		_draw_clip_previews(preview_rect, visible_rect, _clip_preview_mode, !is_preview_split)

	# - Audio waves
	if not _audio_wave.is_empty() and (Timeline.zoom >= 0.01 or final_rect.size.x >= 4):
		var wave_begin: int = int((_current_clip.begin - int(wave_offset_sec * Project.data.framerate)) / float(lod))
		var wave_rect: Rect2 = clip_rect
		if _has_visual_preview:
			var wave_height: float = clip_rect.size.y * WAVE_HEIGHT_RATIO
			wave_rect = Rect2(
					clip_rect.position.x,
					clip_rect.position.y + (clip_rect.size.y - wave_height),
					clip_rect.size.x,
					wave_height)
		_draw_wave(wave_begin, int(_current_clip.duration / float(lod)), wave_rect, _current_clip.speed, lod, is_muted)

	# - Fading handles + amount
	var show_handles: bool = false
	if (_current_clip.duration * Timeline.zoom) >= 20.0:
		show_handles = Timeline.hovered_clip == _current_clip or (Timeline.current_state == Timeline.State.FADING and Timeline.fade_target != null and Timeline.fade_target.clip == _current_clip)

	if _current_clip.type & Type.GROUP_VISUAL:
		_draw_fade_handles(_current_clip, box_pos, true, show_handles) # Bottom.
	if _current_clip.type & Type.GROUP_AUDIO:
		_draw_fade_handles(_current_clip, box_pos, false, show_handles) # Top.

	# - Clip speed tint
	if not is_equal_approx(_current_clip.speed, 1.0):
		draw_rect(final_rect, _theme_color_speed_tint)

	# - Clip nickname
	if clip_rect.size.x > 20:
		var speed: float = _current_clip.speed
		var text: String = FileLogic.get_data(_current_clip.file).nickname

		if not is_equal_approx(speed, 1.0):
			var speed_text: String = tr("speed: %d%%") % int(speed * 100)
			draw_string(
					_theme_font,
					Vector2(text_pos_x, box_pos.y + Timeline.track_height - 4),
					speed_text,
					HORIZONTAL_ALIGNMENT_LEFT,
					clip_end_x - text_pos_x - CLIP_TEXT_OFFSET.x,
					10,
					Color(1.0, 1.0, 1.0, 0.5))
		draw_string(
				_theme_font,
				Vector2(text_pos_x, box_pos.y) + CLIP_TEXT_OFFSET,
				text,
				HORIZONTAL_ALIGNMENT_LEFT,
				clip_end_x - text_pos_x - CLIP_TEXT_OFFSET.x,
				11, # Font size.
				_theme_color_clip_text)


func _draw_clip_previews(clip_rect: Rect2, visible_rect: Rect2, preview_mode: int, has_bottom_margin: bool = true) -> void:
	if not (_current_clip.type & (Type.VIDEO | Type.IMAGE)):
		return

	var file: FileData = FileLogic.get_data(_current_clip.file)
	if not file:
		return

	var bottom_margin: float = -PREVIEW_MARGIN if has_bottom_margin else 0.0
	var preview_bounds: Rect2 = clip_rect.grow_individual(-PREVIEW_MARGIN, -PREVIEW_MARGIN, -PREVIEW_MARGIN, bottom_margin)
	var visible_preview_bounds: Rect2 = preview_bounds.intersection(visible_rect)
	if visible_preview_bounds.size.x <= 0.0 or visible_preview_bounds.size.y <= 0.0:
		return

	var preview_height: float = preview_bounds.size.y
	var preview_width: float = preview_height * (PREVIEW_CELL_WIDTH / PREVIEW_CELL_HEIGHT)
	var border_color: Color = Color(_theme_color_fade_line.r, _theme_color_fade_line.g, _theme_color_fade_line.b, 0.35)

	if preview_mode == 1: # Minimal: start (and end if wide enough).
		var start_slot_rect: Rect2 = Rect2(
				preview_bounds.position.x,
				preview_bounds.position.y,
				preview_width,
				preview_height)
		var start_drawn_rect: Rect2 = _draw_single_clip_preview(file, start_slot_rect, visible_preview_bounds, _current_clip.begin)
		if start_drawn_rect.size.x >= 4.0 and start_drawn_rect.size.y >= 4.0:
			draw_rect(start_drawn_rect, border_color, false, 1.0)

		if preview_bounds.size.x >= (preview_width * 2.0) + PREVIEW_MARGIN:
			var end_slot_rect: Rect2 = Rect2(
					preview_bounds.end.x - preview_width,
					preview_bounds.position.y,
					preview_width,
					preview_height)
			var end_source_frame: int = _current_clip.begin + floori(float(maxi(0, _current_clip.duration - 1)) * _current_clip.speed)
			var end_drawn_rect: Rect2 = _draw_single_clip_preview(file, end_slot_rect, visible_preview_bounds, end_source_frame)
			if end_drawn_rect.size.x >= 4.0 and end_drawn_rect.size.y >= 4.0:
				draw_rect(end_drawn_rect, border_color, false, 1.0)
	elif preview_mode == 2: # Continuous.
		var zoom: float = Timeline.zoom
		var first_slot: int = maxi(0, floori((visible_preview_bounds.position.x - preview_bounds.position.x) / preview_width))
		var last_slot: int = floori((visible_preview_bounds.end.x - preview_bounds.position.x) / preview_width)
		var strip_rect: Rect2 = Rect2()

		for slot_index: int in range(first_slot, last_slot + 1):
			var slot_x: float = preview_bounds.position.x + (float(slot_index) * preview_width)
			var slot_rect: Rect2 = Rect2(slot_x, preview_bounds.position.y, preview_width, preview_height)
			var timeline_frame_offset: float = (float(slot_index) * preview_width) / zoom
			var source_frame: int = _current_clip.begin + floori(timeline_frame_offset * _current_clip.speed)
			var drawn_rect: Rect2 = _draw_single_clip_preview(file, slot_rect, visible_preview_bounds, source_frame)

			if drawn_rect.size.x > 0.0 and drawn_rect.size.y > 0.0:
				if strip_rect.size.x <= 0.0:
					strip_rect = drawn_rect
				else:
					draw_line(
							Vector2(drawn_rect.position.x, drawn_rect.position.y),
							Vector2(drawn_rect.position.x, drawn_rect.end.y),
							border_color,
							1.0)
					strip_rect = strip_rect.merge(drawn_rect)
			elif strip_rect.size.x >= 4.0 and strip_rect.size.y >= 4.0:
				draw_rect(strip_rect, border_color, false, 1.0)
				strip_rect = Rect2()

		if strip_rect.size.x >= 4.0 and strip_rect.size.y >= 4.0:
			draw_rect(strip_rect, border_color, false, 1.0)


func _draw_single_clip_preview(file: FileData, slot_rect: Rect2, visible_preview_bounds: Rect2, source_frame: int) -> Rect2:
	var draw_rect_clipped: Rect2 = slot_rect.intersection(visible_preview_bounds)
	if draw_rect_clipped.size.x <= 0.0 or draw_rect_clipped.size.y <= 0.0:
		return Rect2()

	var u_start: float = (draw_rect_clipped.position.x - slot_rect.position.x) / slot_rect.size.x
	var u_width: float = draw_rect_clipped.size.x / slot_rect.size.x
	if _current_clip.type == Type.IMAGE:
		var thumb_texture: Texture2D = Thumbnailer.get_thumb(file)
		if not thumb_texture or not Thumbnailer.has_thumb(file):
			return Rect2()
		var tex_size: Vector2 = thumb_texture.get_size()
		var image_src_rect: Rect2 = Rect2(u_start * tex_size.x, 0.0, u_width * tex_size.x, tex_size.y)
		draw_texture_rect_region(thumb_texture, draw_rect_clipped, image_src_rect)
		return draw_rect_clipped

	var second_index: int = maxi(0, floori(float(source_frame) / Project.data.framerate))
	var sheet_index: int = int(second_index / float(PREVIEW_THUMBS_PER_SHEET))
	var index_in_sheet: int = second_index % PREVIEW_THUMBS_PER_SHEET
	var column: int = index_in_sheet % PREVIEW_SHEET_COLUMNS
	var row: int = int(index_in_sheet / float(PREVIEW_SHEET_COLUMNS))
	var sheet_texture: Texture2D = Thumbnailer.get_clip_preview_sheet(file, sheet_index)
	if not sheet_texture:
		return Rect2()

	var sheet_src_rect: Rect2 = Rect2(
			(float(column) + u_start) * PREVIEW_CELL_WIDTH,
			float(row) * PREVIEW_CELL_HEIGHT,
			u_width * PREVIEW_CELL_WIDTH,
			PREVIEW_CELL_HEIGHT)
	draw_texture_rect_region(sheet_texture, draw_rect_clipped, sheet_src_rect)
	return draw_rect_clipped


func _draw_wave(begin: int, duration: int, rect: Rect2, speed: float, lod: int, is_muted: bool) -> void:
	var zoom_lod: float = Timeline.zoom * lod
	var height: float = rect.size.y
	var base_x: float = rect.position.x
	var base_y: float = rect.position.y
	var step: int = maxi(1, int(2.0 / zoom_lod))

	var start_i: int = 0
	var end_i: int = duration

	var scroll_start: float = Timeline.scroll_x
	var scroll_end: float = scroll_start + scroll_container.size.x

	if base_x < scroll_start:
		start_i = floori((scroll_start - base_x) / zoom_lod)
	if base_x + (duration * zoom_lod) > scroll_end:
		end_i = ceili((scroll_end - base_x) / zoom_lod)
	start_i -= start_i % step

	var waveform_style: int = Settings.get_audio_waveform_style()
	var waveform_amp: float = Settings.get_audio_waveform_amp()
	var volume_effects: Array[Effect] = []
	var peak_db: float = 0.0
	for effect: Effect in _current_clip.effects.audio:
		if effect.is_enabled and effect.id in ["volume", "normalize"]:
			volume_effects.append(effect)
			if effect.id == "normalize":
				peak_db = FileLogic.get_clip_peak_db(_current_clip)

	for i: int in range(start_i, end_i, step):
		var wave_index: int = begin + int(i * speed)
		if wave_index < 0 or wave_index >= _audio_wave.size():
			continue

		var max_value: float = 0.0
		var check_end: int = mini(wave_index + maxi(1, int(step * speed)), _audio_wave.size())
		for index: int in range(wave_index, check_end):
			if _audio_wave[index] > max_value:
				max_value = _audio_wave[index]

		var volume_linear: float = 1.0
		var frame_offset: int = i * lod
		for effect: Effect in volume_effects:
			if effect.id == "volume":
				var vol_db: float = effect.get_value(effect.params[0], frame_offset)
				volume_linear *= db_to_linear(vol_db)
			elif effect.id == "normalize":
				var target_db: float = effect.get_value(effect.params[0], frame_offset)
				volume_linear *= db_to_linear(target_db - peak_db)
		volume_linear *= Math.calculate_fade(frame_offset, _current_clip, false)

		var normalized_height: float = max_value * waveform_amp * volume_linear
		var block_height: float = clampf(normalized_height * (height * 0.9), 0, height)
		var block_pos_y: float = base_y # TOP_TO_BOTTOM style.
		if waveform_style == SettingsData.AudioWaveformStyle.CENTER:
			block_pos_y = base_y + (height - block_height) / 2.0
		elif waveform_style == SettingsData.AudioWaveformStyle.BOTTOM_TO_TOP:
			block_pos_y = base_y + height - block_height

		var wave_color: Color = _theme_color_wave_muted if is_muted else _theme_color_wave
		if (max_value * volume_linear) > 1.0:
			wave_color.r = 1
			wave_color.b *= 0.5
			wave_color.g *= 0.5
		var block_x: float = base_x + (i * zoom_lod)
		var block_w: float = zoom_lod * step
		if block_x + block_w > base_x + rect.size.x:
			block_w = (base_x + rect.size.x) - block_x

		if block_w > 0:
			draw_rect(Rect2(block_x, block_pos_y, block_w, block_height), wave_color)


func _draw_fade_handles(clip: ClipData, box_pos: Vector2, is_visual: bool, show_handles: bool) -> void:
	var zoom: float = Timeline.zoom
	var duration: float = (clip.duration * zoom)
	var fade: Vector2 = clip.effects.fade_visual if is_visual else clip.effects.fade_audio
	var corner_y: float = box_pos.y + (Timeline.track_height if is_visual else 0.0)
	var opposite_y: float = box_pos.y + (0.0 if is_visual else Timeline.track_height)

	# Draw background and lines. (if fade present)
	if fade.x > 0: # Draw line fade in.
		var fade_in_pts: PackedVector2Array = [
				Vector2(box_pos.x, opposite_y),
				Vector2(box_pos.x, corner_y),
				Vector2(box_pos.x + fade.x * zoom, corner_y)]
		draw_colored_polygon(fade_in_pts, _theme_color_fade_area)
		draw_line(fade_in_pts[2], fade_in_pts[0], _theme_color_fade_line, 1.0, true)

	if fade.y > 0: # Draw line fade out.
		var fade_out_pts: PackedVector2Array = [
				Vector2(box_pos.x + duration, opposite_y),
				Vector2(box_pos.x + duration, corner_y),
				Vector2(box_pos.x + duration - fade.y * zoom, corner_y)]
		draw_colored_polygon(fade_out_pts, _theme_color_fade_area)
		draw_line(fade_out_pts[2], fade_out_pts[0], _theme_color_fade_line, 1.0, true)

	# Draw handles.
	if show_handles:
		var handle_size: float = FADE_HANDLE_SIZE * 2.0
		var in_x: float = clampf(box_pos.x + fade.x * zoom - handle_size, box_pos.x, box_pos.x + duration - handle_size)
		var out_x: float = clampf(box_pos.x + duration - fade.y * zoom, box_pos.x, box_pos.x + duration - handle_size)

		var in_rect: Rect2
		var out_rect: Rect2
		if is_visual:
			in_rect = Rect2(in_x, corner_y - handle_size, handle_size, handle_size)
			out_rect = Rect2(out_x, corner_y - handle_size, handle_size, handle_size)
		else:
			in_rect = Rect2(in_x, corner_y, handle_size, handle_size)
			out_rect = Rect2(out_x, corner_y, handle_size, handle_size)

		draw_rect(in_rect, _theme_color_fade_handle)
		draw_rect(out_rect, _theme_color_fade_handle)
