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


var _audio_wave: PackedFloat32Array
var _has_visual_preview: bool



func _ready() -> void:
	Settings.on_waveform_update.connect(queue_redraw)
	Thumbnailer.thumb_generated.connect(queue_redraw.unbind(1))
	Thumbnailer.clip_preview_sheets_generated.connect(queue_redraw.unbind(1))
	Settings.on_module_setting_changed.connect(_on_module_setting_changed)


func _on_module_setting_changed(module_folder: String, setting_id: String, _value: Variant) -> void:
	if module_folder == "core_timeline_panel" and setting_id in ["clip_previews", "allow_preview_overlapping"]:
		queue_redraw()


func _draw() -> void:
	var scroll_container: ScrollContainer = get_parent().get_parent()
	var zoom: float = Timeline.zoom
	var scroll_amount: float = Timeline.scroll_x
	var visible_start: int = floori(scroll_amount / zoom)
	var visible_end: int = ceili(visible_start + (scroll_container.size.x / zoom))
	var clip_preview_mode: int = Settings.get_module_setting("core_timeline_panel", "clip_previews", 1) as int
	var preview_overlap_mode: int = Settings.get_module_setting("core_timeline_panel", "allow_preview_overlapping", 0) as int

	var visible_clips: Array[ClipData] = _get_visible(visible_start, visible_end)
	var handled_clips: Array[ClipData] = []

	# Remove preview from visible clips.
	if Timeline.draggable != null and not Timeline.draggable.is_file:
		if Timeline.current_state in [Timeline.State.MOVING, Timeline.State.DROPPING, Timeline.State.RESIZING]:
			for clip_id: int in Timeline.draggable.ids:
				var clip: ClipData = ClipLogic.get_data(clip_id)
				if clip: visible_clips.erase(clip)

	# - Clip blocks
	for clip: ClipData in visible_clips:
		if clip in handled_clips:
			continue
		var box_type: int = 1 if clip in ClipLogic.active_clips else 0
		var box_pos: Vector2 = Vector2(clip.start * zoom, Timeline.track_total_size * clip.track)
		var clip_rect: Rect2 = Rect2(box_pos, Vector2(clip.duration * zoom, Timeline.track_height))
		var text_pos_x: float = box_pos.x
		var clip_end_x: float = box_pos.x + (clip.duration * zoom)
		if text_pos_x < scroll_amount and text_pos_x + CLIP_TEXT_OFFSET.x <= clip_end_x:
			text_pos_x = scroll_amount

		var visible_rect: Rect2 = Rect2(scroll_amount - 100, box_pos.y, scroll_container.size.x + 200, Timeline.track_height)
		var final_rect: Rect2 = clip_rect.intersection(visible_rect)
		if final_rect.size.x > 0:
			# Match statements in GDScript are slower and since this runs too much, we do it this way.
			var type_str: String = "Unknown"
			if clip.type == Type.IMAGE: type_str = "Image"
			elif clip.type == Type.AUDIO: type_str = "Audio"
			elif clip.type == Type.VIDEO: type_str = "Video"
			elif clip.type == Type.COLOR: type_str = "Color"
			elif clip.type == Type.SCENE: type_str = "Scene"
			elif clip.type == Type.TEXT: type_str = "Text"
			var state_suffix: String = "Focus" if box_type == 1 else "Normal"
			var style_name: String = "Clip" + type_str + state_suffix
			if not has_theme_stylebox(style_name, "Timeline") and clip.type == Type.SCENE:
				style_name = "ClipScene" + state_suffix
			if has_theme_stylebox(style_name, "Timeline"):
				var style: StyleBox = get_theme_stylebox(style_name, "Timeline")
				draw_style_box(style, final_rect)

		# - Create audio wave data
		var wave_file_id: int = clip.file
		var wave_offset_sec: float = 0.0
		if clip.effects.ato_active and clip.effects.ato_file != -1:
			wave_file_id = clip.effects.ato_file
			wave_offset_sec = clip.effects.ato_offset
		else:
			var target_file: FileData = FileLogic.get_data(clip.file)
			if target_file and target_file.ato_active and target_file.ato_file != -1:
				wave_file_id = target_file.ato_file
				wave_offset_sec = target_file.ato_offset

		var wave_streams: Dictionary = FileLogic.audio_wave.get(wave_file_id, {})
		var wave_dict: Dictionary = {}
		if wave_streams.has(clip.effects.audio_stream_index):
			wave_dict = wave_streams[clip.effects.audio_stream_index]
		elif clip.effects.audio_stream_index == -1:
			wave_dict = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})

		var lod: int = 1
		if zoom < 0.2:
			lod = 16
		elif zoom < 0.8:
			lod = 4

		_audio_wave = wave_dict.get(lod, PackedFloat32Array()) as PackedFloat32Array
		_has_visual_preview = clip_preview_mode != 0 and (clip.type & (Type.VIDEO | Type.IMAGE)) != 0

		var is_muted: bool = TrackLogic.tracks[clip.track].is_muted or clip.effects.is_muted
		var allow_preview_split: bool = false
		if preview_overlap_mode == 0: # Auto.
			allow_preview_split = Timeline.track_height >= SPLIT_PREVIEW_TRACK_HEIGHT
		elif preview_overlap_mode == 2: # False (never overlap).
			allow_preview_split = true

		# - Clip previews (Drawn behind audio waves when overlapping)
		if clip_preview_mode != 0 and final_rect.size.x >= 4.0 and clip_rect.size.x >= 8.0:
			var preview_rect: Rect2 = clip_rect
			var is_preview_split: bool = _has_visual_preview and not _audio_wave.is_empty() and allow_preview_split
			if is_preview_split:
				preview_rect.size.y = clip_rect.size.y * (1.0 - WAVE_HEIGHT_RATIO)
			_draw_clip_previews(clip, preview_rect, visible_rect, clip_preview_mode, !is_preview_split)

		# - Audio waves
		if not _audio_wave.is_empty() and (zoom >= 0.01 or final_rect.size.x >= 4):
			var wave_begin: int = int((clip.begin - int(wave_offset_sec * Project.data.framerate)) / float(lod))
			var wave_rect: Rect2 = clip_rect
			if _has_visual_preview:
				var wave_height: float = clip_rect.size.y * WAVE_HEIGHT_RATIO
				wave_rect = Rect2(
						clip_rect.position.x,
						clip_rect.position.y + (clip_rect.size.y - wave_height),
						clip_rect.size.x,
						wave_height)
			_draw_wave(clip, wave_begin, int(clip.duration / float(lod)), wave_rect, clip.speed, lod, scroll_container, is_muted)

		# - Fading handles + amount
		var show_handles: bool = false
		if (clip.duration * zoom) >= 20.0:
			show_handles = Timeline.hovered_clip == clip or (Timeline.current_state == Timeline.State.FADING and Timeline.fade_target != null and Timeline.fade_target.clip == clip)

		if clip.type & Type.GROUP_VISUAL:
			_draw_fade_handles(clip, box_pos, true, show_handles) # Bottom.
		if clip.type & Type.GROUP_AUDIO:
			_draw_fade_handles(clip, box_pos, false, show_handles) # Top.

		# - Clip speed tint
		if not is_equal_approx(clip.speed, 1.0):
			draw_rect(final_rect, get_theme_color("speed_tint", "Timeline"))

		# - Clip nickname
		if clip_rect.size.x > 20:
			var speed: float = clip.speed
			var text: String = FileLogic.get_data(clip.file).nickname

			if not is_equal_approx(speed, 1.0):
				var speed_text: String = tr("speed: %d%%") % int(speed * 100)
				draw_string(
						get_theme_default_font(),
						Vector2(text_pos_x, box_pos.y + Timeline.track_height - 4),
						speed_text,
						HORIZONTAL_ALIGNMENT_LEFT,
						clip_end_x - text_pos_x - CLIP_TEXT_OFFSET.x,
						10,
						Color(1.0, 1.0, 1.0, 0.5))
			draw_string(
					get_theme_default_font(),
					Vector2(text_pos_x, box_pos.y) + CLIP_TEXT_OFFSET,
					text,
					HORIZONTAL_ALIGNMENT_LEFT,
					clip_end_x - text_pos_x - CLIP_TEXT_OFFSET.x,
					11, # Font size.
					get_theme_color("clip_text", "Timeline"))

	# - Draw track state overlays (locked, muted, invisible)
	for i: int in TrackLogic.tracks.size():
		var track: TrackData = TrackLogic.tracks[i]
		var y_pos: float = Timeline.track_total_size * i
		var track_rect: Rect2 = Rect2(scroll_amount, y_pos, scroll_container.size.x, Timeline.track_total_size)

		if track.is_muted or not track.is_visible:
			draw_rect(track_rect, get_theme_color("track_muted", "Timeline"))

		if track.is_locked:
			draw_rect(track_rect, get_theme_color("track_locked", "Timeline"))


func _get_visible(start: int, end: int) -> Array[ClipData]:
	var data: Array[ClipData] = []
	for track: int in TrackLogic.tracks.size():
		data.append_array(TrackLogic.get_clips_in_range(track, start, end))
	return data


func _draw_clip_previews(clip: ClipData, clip_rect: Rect2, visible_rect: Rect2, preview_mode: int, has_bottom_margin: bool = true) -> void:
	if not (clip.type & (Type.VIDEO | Type.IMAGE)):
		return

	var file: FileData = FileLogic.get_data(clip.file)
	if not file:
		return

	var bottom_margin: float = -PREVIEW_MARGIN if has_bottom_margin else 0.0
	var preview_bounds: Rect2 = clip_rect.grow_individual(-PREVIEW_MARGIN, -PREVIEW_MARGIN, -PREVIEW_MARGIN, bottom_margin)
	var visible_preview_bounds: Rect2 = preview_bounds.intersection(visible_rect)
	if visible_preview_bounds.size.x <= 0.0 or visible_preview_bounds.size.y <= 0.0:
		return

	var preview_height: float = preview_bounds.size.y
	var preview_width: float = preview_height * (PREVIEW_CELL_WIDTH / PREVIEW_CELL_HEIGHT)
	var border_color: Color = _get_preview_border_color()

	if preview_mode == 1: # Minimal: start (and end if wide enough).
		var start_slot_rect: Rect2 = Rect2(
				preview_bounds.position.x,
				preview_bounds.position.y,
				preview_width,
				preview_height)
		var start_drawn_rect: Rect2 = _draw_single_clip_preview(
				clip, file, start_slot_rect, visible_preview_bounds, clip.begin)
		if start_drawn_rect.size.x >= 4.0 and start_drawn_rect.size.y >= 4.0:
			draw_rect(start_drawn_rect, border_color, false, 1.0)

		if preview_bounds.size.x >= (preview_width * 2.0) + PREVIEW_MARGIN:
			var end_slot_rect: Rect2 = Rect2(
					preview_bounds.end.x - preview_width,
					preview_bounds.position.y,
					preview_width,
					preview_height)
			var end_source_frame: int = clip.begin + floori(float(maxi(0, clip.duration - 1)) * clip.speed)
			var end_drawn_rect: Rect2 = _draw_single_clip_preview(
					clip, file, end_slot_rect, visible_preview_bounds, end_source_frame)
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
			var source_frame: int = clip.begin + floori(timeline_frame_offset * clip.speed)
			var drawn_rect: Rect2 = _draw_single_clip_preview(
					clip, file, slot_rect, visible_preview_bounds, source_frame)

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


func _get_preview_border_color() -> Color:
	var line_color: Color = get_theme_color("fade_line", "Timeline")
	return Color(line_color.r, line_color.g, line_color.b, 0.35)


func _draw_single_clip_preview(clip: ClipData, file: FileData, slot_rect: Rect2, visible_preview_bounds: Rect2, source_frame: int) -> Rect2:
	var draw_rect_clipped: Rect2 = slot_rect.intersection(visible_preview_bounds)
	if draw_rect_clipped.size.x <= 0.0 or draw_rect_clipped.size.y <= 0.0:
		return Rect2()

	var u_start: float = (draw_rect_clipped.position.x - slot_rect.position.x) / slot_rect.size.x
	var u_width: float = draw_rect_clipped.size.x / slot_rect.size.x
	if clip.type == Type.IMAGE:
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


func _draw_wave(clip: ClipData, begin: int, duration: int, rect: Rect2, speed: float, lod: int, scroll_container: ScrollContainer, is_muted: bool) -> void:
	var zoom: float = Timeline.zoom * lod
	var height: float = rect.size.y
	var base_x: float = rect.position.x
	var base_y: float = rect.position.y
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
	var volume_effects: Array[Effect] = []
	var peak_db: float = 0.0
	for effect: Effect in clip.effects.audio:
		if effect.is_enabled and effect.id in ["volume", "normalize"]:
			volume_effects.append(effect)
			if effect.id == "normalize":
				peak_db = FileLogic.get_clip_peak_db(clip)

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
		volume_linear *= Math.calculate_fade(frame_offset, clip, false)

		var normalized_height: float = max_value * waveform_amp * volume_linear
		var block_height: float = clampf(normalized_height * (height * 0.9), 0, height)
		var block_pos_y: float = base_y # TOP_TO_BOTTOM style.
		if waveform_style == SettingsData.AudioWaveformStyle.CENTER:
			block_pos_y = base_y + (height - block_height) / 2.0
		elif waveform_style == SettingsData.AudioWaveformStyle.BOTTOM_TO_TOP:
			block_pos_y = base_y + height - block_height

		var wave_color: Color = get_theme_color("audio_wave", "Timeline")
		if is_muted:
			wave_color = get_theme_color("audio_wave_muted", "Timeline")
		elif (max_value * volume_linear) > 1.0:
			wave_color = Color.RED

		var block_x: float = base_x + (i * zoom)
		var block_w: float = zoom * step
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
			Vector2(box_pos.x + fade.x * zoom, corner_y)
		]
		draw_colored_polygon(fade_in_pts, get_theme_color("fade_area", "Timeline"))
		draw_line(fade_in_pts[2], fade_in_pts[0], get_theme_color("fade_line", "Timeline"), 1.0, true)

	if fade.y > 0: # Draw line fade out.
		var fade_out_pts: PackedVector2Array = [
			Vector2(box_pos.x + duration, opposite_y),
			Vector2(box_pos.x + duration, corner_y),
			Vector2(box_pos.x + duration - fade.y * zoom, corner_y)
		]
		draw_colored_polygon(fade_out_pts, get_theme_color("fade_area", "Timeline"))
		draw_line(fade_out_pts[2], fade_out_pts[0], get_theme_color("fade_line", "Timeline"), 1.0, true)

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

		draw_rect(in_rect, get_theme_color("fade_handle", "Timeline"))
		draw_rect(out_rect, get_theme_color("fade_handle", "Timeline"))
