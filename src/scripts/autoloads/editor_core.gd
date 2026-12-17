extends Node

signal frame_changed
signal visual_frame_changed
signal play_changed(value: bool)
signal playback_speed_changed
signal is_prefetching_before_play
signal done_prefetching_before_play


const PLAYBACK_SPEEDS: Array[float] = [0.25, 0.5, 1.0, 1.5, 2.0, 4.0]

const FINAL_AUDIO_SEEK_DELAY: int = 300 ## Milliseconds
const SCRUB_THROTTLE_MS: int = 33 ## Milliseconds
const SCRUB_EXACT_REFINE_DELAY_MS: int = 120 ## Milliseconds
const INSTANCE_LOOKAHEAD_SECONDS: float = 2.0
const PREFETCH_LOOKAHEAD_SECONDS: float = 1.3


var viewport: SubViewport = SubViewport.new()
var track_viewports: Array[SubViewport]

var view_textures: Array[TextureRect] = []
var audio_players: Array[AudioPlayer] = []
var compositors: Array[VisualCompositor] = []
var background: ColorRect = ColorRect.new()

var frame_nr: int = 0: set = set_frame_nr
var visual_frame_nr: int = 0
var prev_frame: int = -1

var is_playing: bool = false: set = _set_is_playing
var loaded_clips: Array[ClipData] = [] ## Currently visible clips.
var clips_to_update: Array[bool] = []
var clips_instance_index: Array[int] = []

var playback_speed: float = 1.0: set = set_playback_speed
var pitch_shift_effect: AudioEffectPitchShift = AudioEffectPitchShift.new()

var time_elapsed: float = 0.0
var frame_time: float = 0.0 ## Get's set when changing framerate.
var skips: int = 0

var data_ready: bool = false
var _needs_draw: bool = false

var clip_instances: Dictionary = {} ## { clip id: instance index }
var active_tasks: Dictionary = {} ## { video instance id: task_id }

var _scrub_frame: int = -1
var _last_scrub_time: int = 0
var _is_scrubbing: bool = false
var _scrub_dragging: bool = false
var _scrub_one_shot: bool = false
var _scrub_mouse_held: bool = false
var _scrub_video_ids: Array[int] = []
var _scrub_last_input_time: int = 0
var _needs_exact_scrub_refine: bool = false
var _suppress_frame_setter: bool = false
var _setting_is_playing: bool = false

# Audio variables to fix audio glitching on playing after seek.
var _last_frame_change_time: int = 0
var _needs_final_audio_seek: bool = false



func _ready() -> void:
	Project.project_ready.connect(_on_project_ready)
	Project.resolution_changed.connect(_on_resolution_changed)

	EffectsHandler.effects_updated.connect(_on_clips_updated)

	ClipLogic.updated.connect(_on_clips_updated)
	TrackLogic.updated.connect(_rebuild_structure)
	FileLogic.reloaded.connect(_on_file_reloaded)
	FileLogic.video_loaded.connect(_on_clips_updated.unbind(1))
	FileLogic.audio_loaded.connect(_on_clips_updated.unbind(1))
	FileLogic.ato_changed.connect(_on_clips_updated.unbind(1))

	tree_exiting.connect(_on_closing_editor)

	# TODO: Find out why FFT_SIZE_4096 and FFT_SIZE_MAX don't work.
	pitch_shift_effect.fft_size = AudioEffectPitchShift.FFT_SIZE_2048
	AudioServer.add_bus_effect(0, pitch_shift_effect)

	RenderingServer.frame_post_draw.connect(func() -> void: _needs_draw = false)

	# Preparing viewport.
	viewport.size = Vector2i(1920, 1080) # Just a default size, get's changed later.
	viewport.size_2d_override_stretch = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	background.color = Color.BLACK # Just a default color, get's changed later.
	background.size = viewport.size
	viewport.add_child(background)
	add_child(viewport)



func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and _is_scrubbing and not _scrub_one_shot:
		finish_scrub()


func _process(delta: float) -> void:
	# Poll PCM jobs and fill preview buffers without waiting for audio workers.
	AudioClipPreviewJob.collect_retired()
	for player: AudioPlayer in audio_players:
		if player: player.collect_pcm_preview()

	if _is_scrubbing and _scrub_mouse_held and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		finish_scrub()

	var completed: Array[int] = []
	for video_id: int in active_tasks:
		if !WorkerThreadPool.is_task_completed(active_tasks[video_id] as int): continue
		if WorkerThreadPool.wait_for_task_completion(active_tasks[video_id] as int):
			_error("Something went wrong waiting for task completion!")
		completed.append(video_id)
	for video_id: int in completed:
		if !active_tasks.erase(video_id):
			_error("Couldn't erase '%s' from active_tasks!" % video_id)

	if not _scrub_video_ids.is_empty():
		var all_done: bool = true
		for video_id: int in _scrub_video_ids:
			if active_tasks.has(video_id):
				all_done = false
				break
		if all_done and not _needs_draw:
			_scrub_video_ids.clear()
			_last_scrub_time = Time.get_ticks_msec()
			_end_one_shot_scrub()
			if Project.is_loaded and not data_ready: # A set_frame() during the seek already asks for a full update.
				update_views(false)
				_needs_draw = true # The render thread reads the frame data, so no new seeks before it's drawn.

	if _scrub_video_ids.is_empty() and not _needs_draw and not data_ready:
		if _scrub_frame != -1 and Time.get_ticks_msec() - _last_scrub_time >= SCRUB_THROTTLE_MS:
			var target_scrub_frame: int = _scrub_frame
			_scrub_frame = -1
			var use_fast: bool = _scrub_dragging and not _scrub_one_shot and Settings.get_fast_scrubbing()
			_needs_exact_scrub_refine = use_fast
			if frame_nr != target_scrub_frame or prev_frame == -1: # -1 when the clips got updated.
				_start_async_scrub(target_scrub_frame, use_fast)
			elif not use_fast:
				_end_one_shot_scrub()
		elif _is_scrubbing and _needs_exact_scrub_refine and _scrub_frame == -1:
			if Time.get_ticks_msec() - _scrub_last_input_time >= SCRUB_EXACT_REFINE_DELAY_MS:
				_needs_exact_scrub_refine = false
				_start_async_scrub(frame_nr, false)

	if not is_playing and not _is_scrubbing and _needs_final_audio_seek:
		if Time.get_ticks_msec() - _last_frame_change_time > FINAL_AUDIO_SEEK_DELAY:
			_needs_final_audio_seek = false
			_sync_final_audio_seek()

	if data_ready and !_needs_draw:
		update_views()
		if _is_scrubbing:
			_needs_draw = true

	if is_playing and not _is_scrubbing:
		_prefetch_upcoming_clips()
		time_elapsed += delta * playback_speed

		if time_elapsed >= frame_time:
			skips = int(time_elapsed / frame_time)
			time_elapsed -= skips * frame_time
			set_frame(frame_nr + skips)


func _on_project_ready() -> void:
	_rebuild_structure()
	set_frame(Project.data.playhead)


func _on_resolution_changed() -> void:
	background.size = Project.data.resolution
	viewport.size = background.size
	for texture_rect: TextureRect in view_textures:
		if texture_rect: texture_rect.size = Project.data.resolution
	for track_viewport: SubViewport in track_viewports:
		if track_viewport:
			track_viewport.size = Project.data.resolution
			(track_viewport.get_child(0) as Control).size = Project.data.resolution
	set_frame(frame_nr)
	if not is_playing:
		get_tree().create_timer(0.1).timeout.connect(func() -> void: set_frame(frame_nr))


func _rebuild_structure() -> void:
	_wait_for_scrub_tasks()
	var track_size: int = TrackLogic.tracks.size()
	background.size = Project.data.resolution
	viewport.size = background.size

	# Loaded clips setup.
	loaded_clips.resize(track_size)
	loaded_clips.fill(null)
	clips_to_update.resize(track_size)
	clips_to_update.fill(false)
	clips_instance_index.resize(track_size)
	clips_instance_index.fill(-1)

	# Audio setup.
	for player: AudioPlayer in audio_players:
		if player == null: continue
		remove_child(player.player)
		player.cleanup()
	audio_players.resize(track_size) # RefCounted so should be fine. (I hope :p)

	for index: int in track_size:
		audio_players[index] = AudioPlayer.new()
		add_child(audio_players[index].player)

	# Visual setup.
	for compositor: VisualCompositor in compositors:
		if compositor: compositor.cleanup()

	for rect: TextureRect in view_textures:
		if rect: rect.queue_free()

	for track_viewport: SubViewport in track_viewports:
		if track_viewport: track_viewport.queue_free()

	compositors.resize(track_size)
	view_textures.resize(track_size)
	track_viewports.resize(track_size)

	for index: int in track_size:
		compositors[index] = VisualCompositor.new()
		RenderingServer.call_on_render_thread(compositors[index].initialize_texture.bind(Project.data.resolution))

		# View stuff.
		var texture_rect: TextureRect = TextureRect.new()
		texture_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		texture_rect.size = Project.data.resolution
		viewport.add_child(texture_rect)
		viewport.move_child(texture_rect, 1)
		view_textures[index] = texture_rect

		# Text + Scene stuff.
		var track_viewport: SubViewport = SubViewport.new()
		var text_label: Label = Label.new()
		text_label.label_settings = LabelSettings.new()
		track_viewport.size = Project.data.resolution
		track_viewport.transparent_bg = true
		track_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		text_label.size = Project.data.resolution
		track_viewport.add_child(text_label)

		add_child(track_viewport)
		track_viewports[index] = track_viewport

	if _is_scrubbing: # The loaded clips got cleared, so the scrub has to start over.
		prev_frame = -1
		data_ready = false
		_scrub_frame = visual_frame_nr


func _get_instance_for_clip(clip: ClipData) -> int:
	if clip_instances.has(clip.id):
		return clip_instances[clip.id]

	var file_id: int = clip.file
	var used_indices: Array[int] = []

	for clip_id: int in clip_instances:
		var clip_data: ClipData = ClipLogic.get_data(clip_id)
		if !clip_data or clip_data.file != file_id:
			continue

		var clip_data_frames: int = int(clip_data.duration * clip_data.speed)
		if clip_data.end == clip.start and clip_data.begin + clip_data_frames == clip.begin:
			if is_equal_approx(clip_data.speed, clip.speed):
				var shared_index: int = clip_instances[clip_id]
				clip_instances[clip.id] = shared_index
				return shared_index

		var clip_frames: int = int(clip.duration * clip.speed)
		if clip.end == clip_data.start and clip.begin + clip_frames == clip_data.begin:
			if is_equal_approx(clip.speed, clip_data.speed):
				var shared_index: int = clip_instances[clip_id]
				clip_instances[clip.id] = shared_index
				return shared_index
		used_indices.append(clip_instances[clip_id])
	var index: int = 0
	while index in used_indices:
		index += 1
	clip_instances[clip.id] = index
	return index


func _prefetch_upcoming_clips() -> void:
	var look_ahead: int = int(Project.data.framerate * PREFETCH_LOOKAHEAD_SECONDS)
	for track: int in TrackLogic.tracks.size():
		var current_clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame_nr)
		var upcoming: Array[ClipData] = TrackLogic.get_clips_in_range(track, frame_nr + 1, frame_nr + look_ahead)
		for upcoming_clip: ClipData in upcoming:
			if upcoming_clip == current_clip or upcoming_clip.type != Type.VIDEO:
				continue

			var index: int = _get_instance_for_clip(upcoming_clip)
			var instance_in_use: bool = false
			for track_idx: int in loaded_clips.size():
				var playing_clip: ClipData = loaded_clips[track_idx]
				if playing_clip and playing_clip.file == upcoming_clip.file and clips_instance_index[track_idx] == index:
					instance_in_use = true
					break
			if instance_in_use:
				continue

			var file: FileData = FileLogic.get_data(upcoming_clip.file)
			var video: Video = FileLogic.get_video_reader(file, index) if file else null
			if !video:
				continue
			var video_id: int = video.get_instance_id()
			if active_tasks.has(video_id):
				continue

			var target: int = roundi((float(upcoming_clip.begin) / Project.data.framerate) * video.get_framerate())
			if file.path.to_lower().ends_with(".gif"):
				var frame_count: int = maxi(1, video.get_frame_count())
				target = target % frame_count
				if target < 0:
					target += frame_count
			else:
				target = clampi(target, 0, maxi(0, video.get_frame_count() - 1))

			if video.get_current_frame() != target:
				active_tasks[video_id] = WorkerThreadPool.add_task(video.seek_frame.bind(target))


func _on_closing_editor() -> void:
	_scrub_video_ids.clear()
	for video_id: int in active_tasks:
		if WorkerThreadPool.wait_for_task_completion(active_tasks[video_id] as int):
			_error("Failed waiting for task completion on exit.")
	active_tasks.clear()

	for player: AudioPlayer in audio_players:
		if player == null: continue
		player.cleanup()

	# Join retired PCM workers only when closing the editor.
	AudioClipPreviewJob.finish_retired()

	for compositor: VisualCompositor in compositors:
		if compositor == null: continue
		compositor.cleanup()

	loaded_clips.clear()
	clips_to_update.clear()
	clips_instance_index.clear()
	clip_instances.clear()

	view_textures.clear()
	audio_players.clear()
	track_viewports.clear()
	compositors.clear()


func _on_file_reloaded(file: FileData) -> void:
	if file and file.type == Type.SCENE:
		clear_scene_instances(file.id)
	_on_clips_updated()


## PCM preview snapshots are invalidated by the existing clip/effect update signals.
func _on_clips_updated() -> void:
	_wait_for_scrub_tasks()
	for player: AudioPlayer in audio_players:
		if player: player.invalidate_pcm_preview()
	prev_frame = -1
	loaded_clips.fill(null)
	clips_to_update.fill(false)
	clips_instance_index.fill(-1)
	if _is_scrubbing:
		data_ready = false
		_scrub_frame = visual_frame_nr
		return
	set_frame_nr(frame_nr)


## Update display/audio and continue if within clip bounds.
func _check_clip(track: int, new_frame_nr: int) -> bool:
	var clip: ClipData = loaded_clips[track]
	if !clip: return false
	elif !ClipLogic.has(clip.id): # Check if clip really still exists or not.
		loaded_clips[track] = null
		return false
	elif clip.track != track: # Track check.
		return false
	return Math.in_range(new_frame_nr, clip.start, clip.end, false)


#--- Playback logic ---

func on_play_pressed() -> void:
	is_playing = false if frame_nr == Project.data.timeline_end else !is_playing
	if !is_playing: Project.data.playhead = frame_nr


func set_frame_nr(value: int) -> void:
	if _suppress_frame_setter:
		frame_nr = value
		return
	if !Project.is_loaded: return
	_wait_for_scrub_tasks()
	_scrub_frame = -1
	_is_scrubbing = false
	_scrub_dragging = false
	_scrub_mouse_held = false
	_needs_exact_scrub_refine = false

	var end: int = Project.data.timeline_end
	if value > end:
		if is_playing:
			is_playing = false
		value = end
		for i: int in audio_players.size():
			audio_players[i].stop()

	frame_nr = value
	visual_frame_nr = value
	visual_frame_changed.emit()
	var is_seek: bool = frame_nr != prev_frame + 1

	if is_playing:
		for track: int in TrackLogic.tracks.size():
			var audio_clip: ClipData = find_audio(frame_nr, track)
			if audio_clip:
				var instance_index: int = _get_instance_for_clip(audio_clip)
				audio_players[track].set_audio(audio_clip, instance_index)
			elif is_seek or audio_players[track].stop_frame == frame_nr:
				# Stop track on seek, or if we naturally reached the end of the clip.
				audio_players[track].stop()
	else:
		for track: int in audio_players.size():
			if audio_players[track].is_playing():
				audio_players[track].stop()
	prev_frame = frame_nr
	set_frame(frame_nr)

	if not is_playing:
		_last_frame_change_time = Time.get_ticks_msec()
		_needs_final_audio_seek = true


func next_frame() -> void: frame_nr = clampi(frame_nr + 1, 0, Project.data.timeline_end)
func previous_frame() -> void: frame_nr = clampi(frame_nr - 1, 0, Project.data.timeline_end)


func set_frame(new_frame: int = frame_nr + 1) -> void:
	if frame_nr != new_frame:
		frame_nr = new_frame
		return

	var has_extra_clip: bool = _update_loaded_clips()
	if frame_nr == Project.data.timeline_end and is_playing:
		is_playing = false

	data_ready = true
	_needs_draw = _needs_draw or has_extra_clip


## One-shot scrubs (undo/redo) end by themselves, drags end with finish_scrub().
func scrub_to_frame(frame_target: int, one_shot: bool = false) -> void:
	frame_target = maxi(frame_target, 0)
	if Project.is_loaded and not one_shot: # Undo/redo update the timeline end deferred, so it can't be trusted here.
		frame_target = mini(frame_target, Project.data.timeline_end)
	if frame_target != visual_frame_nr:
		visual_frame_nr = frame_target
		visual_frame_changed.emit()
		_scrub_frame = frame_target
		_scrub_dragging = _is_scrubbing and not one_shot
		_scrub_one_shot = one_shot
		_scrub_mouse_held = not one_shot and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		_scrub_last_input_time = Time.get_ticks_msec()
		if not _is_scrubbing and is_playing:
			for player: AudioPlayer in audio_players:
				player.play(false)
		_is_scrubbing = true


func finish_scrub() -> void:
	_wait_for_scrub_tasks()
	var was_scrubbing: bool = _is_scrubbing or _scrub_frame != -1 or _needs_exact_scrub_refine
	var final_target: int = _scrub_frame if _scrub_frame != -1 else visual_frame_nr
	_scrub_frame = -1
	_is_scrubbing = false
	_scrub_dragging = false
	_scrub_mouse_held = false
	_needs_exact_scrub_refine = false
	if was_scrubbing and Project.is_loaded:
		if is_playing:
			for player: AudioPlayer in audio_players:
				player._last_seek_time = 0
		prev_frame = -1
		set_frame_nr(final_target)
		if is_playing:
			time_elapsed = 0.0
			_needs_final_audio_seek = false
			for player: AudioPlayer in audio_players:
				player.play(true)


func _update_loaded_clips() -> bool:
	# Cleanup of unused instances.
	var needed_clips: Array[int] = []
	var look_ahead: int = int(Project.data.framerate * INSTANCE_LOOKAHEAD_SECONDS)
	for track: int in TrackLogic.tracks.size():
		var clip_data: ClipData = TrackLogic.get_clip_at_overlap(track, frame_nr)
		if clip_data:
			needed_clips.append(clip_data.id)

		var next_clips: Array[ClipData] = TrackLogic.get_clips_in_range(track, frame_nr, frame_nr + look_ahead)
		for next_clip: ClipData in next_clips:
			if next_clip.id not in needed_clips:
				needed_clips.append(next_clip.id)

	var keys: Array = clip_instances.keys()
	for key: int in keys:
		if key not in needed_clips and !clip_instances.erase(key):
			_error("Couldn't erase '%s' from clip_instances!" % key)

	# Setting the next frame.
	for track: int in TrackLogic.tracks.size():
		# Check if current clip is correct.
		var clip: ClipData = loaded_clips[track]
		if _check_clip(track, frame_nr):
			clips_instance_index[track] = _get_instance_for_clip(clip)
			update_data(track)
			continue

		# Getting the next frame if possible.
		clip = TrackLogic.get_clip_at_overlap(track, frame_nr)
		if clip:
			loaded_clips[track] = clip
			clips_to_update[track] = true
			clips_instance_index[track] = _get_instance_for_clip(clip)
			update_data(track)
			continue

		# No clip at position.
		loaded_clips[track] = null
		if view_textures[track].texture != null:
			view_textures[track].texture = null

	for clip: ClipData in loaded_clips:
		if clip and clip.type & Type.GROUP_EXTRA:
			return true
	return false


func _wait_for_scrub_tasks() -> void:
	if _scrub_video_ids.is_empty():
		return
	for video_id: int in _scrub_video_ids:
		if active_tasks.has(video_id):
			if WorkerThreadPool.wait_for_task_completion(active_tasks[video_id] as int):
				_error("Something went wrong waiting for scrub task completion!")
			active_tasks.erase(video_id)
	_scrub_video_ids.clear()


func _start_async_scrub(target_frame: int, fast: bool) -> void:
	if !Project.is_loaded:
		return
	data_ready = false
	target_frame = clampi(target_frame, 0, Project.data.timeline_end)
	if _scrub_frame == -1 and visual_frame_nr != target_frame:
		visual_frame_nr = target_frame
		visual_frame_changed.emit()
	_suppress_frame_setter = true
	frame_nr = target_frame
	_suppress_frame_setter = false
	prev_frame = frame_nr
	_last_frame_change_time = Time.get_ticks_msec()
	_needs_final_audio_seek = true

	var has_extra_clip: bool = _update_loaded_clips()
	_needs_draw = has_extra_clip
	var shared_video_ids: Dictionary = {}
	var requests: Array[Dictionary] = _collect_video_decode_requests(shared_video_ids)
	if not shared_video_ids.is_empty():
		_last_scrub_time = Time.get_ticks_msec()
		data_ready = true
		return
	if requests.is_empty():
		_last_scrub_time = Time.get_ticks_msec()
		if not fast:
			_end_one_shot_scrub()
		if has_extra_clip:
			data_ready = true
		else:
			update_views(false)
			_needs_draw = true # The render thread reads the frame data, so no new seeks before it's drawn.
		return

	for req: Dictionary in requests:
		var video: Video = req["video"] as Video
		var video_id: int = video.get_instance_id()
		var target_nr: int = req["target"] as int
		var seek_call: Callable = video.seek_frame_fast.bind(target_nr) if fast else video.seek_frame.bind(target_nr)
		active_tasks[video_id] = WorkerThreadPool.add_task(seek_call)
		_scrub_video_ids.append(video_id)


## Ends a one-shot scrub once its exact frame is in, resuming playback from there if playing.
func _end_one_shot_scrub() -> void:
	if not _is_scrubbing or not _scrub_one_shot or _needs_exact_scrub_refine or _scrub_frame != -1:
		return
	_is_scrubbing = false
	_scrub_dragging = false
	_scrub_mouse_held = false
	if is_playing:
		if Project.is_loaded and frame_nr >= Project.data.timeline_end:
			is_playing = false
			return
		time_elapsed = 0.0
		_needs_final_audio_seek = false
		_sync_final_audio_seek()
		for player: AudioPlayer in audio_players:
			player.play(true)


func _sync_final_audio_seek() -> void:
	for track: int in TrackLogic.tracks.size():
		var audio_clip: ClipData = find_audio(frame_nr, track)
		if audio_clip:
			var instance_index: int = _get_instance_for_clip(audio_clip)
			audio_players[track]._last_seek_time = 0
			audio_players[track].set_audio(audio_clip, instance_index)
		else:
			audio_players[track].stop()


#--- Audio handling ---

func find_audio(frame: int, track: int) -> ClipData:
	var clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame)
	if clip and clip.type & Type.GROUP_AUDIO:
		return clip
	return null


#--- playback handling ---

func update_data(track: int) -> void:
	var clip: ClipData = loaded_clips[track]
	var raw_data: Variant = FileLogic.data.get(clip.file)
	if raw_data == null: return
	var clip_frame: int = frame_nr - clip.start

	if clip.type == Type.TEXT:
		var text_effect: Effect = raw_data as Effect

		var text_data: String = text_effect.get_value(text_effect.params[0], clip_frame)
		var text_font: String = text_effect.get_value(text_effect.params[1], clip_frame)
		var text_h_align: int = text_effect.get_value(text_effect.params[2], clip_frame)
		var text_v_align: int = text_effect.get_value(text_effect.params[3], clip_frame)
		var text_size: int = text_effect.get_value(text_effect.params[4], clip_frame)
		var text_color: Color = text_effect.get_value(text_effect.params[5], clip_frame)
		var text_weight: int = text_effect.get_value(text_effect.params[6], clip_frame)
		var text_italic: bool = text_effect.get_value(text_effect.params[7], clip_frame)

		var font: Font = Settings.get_system_font(text_font, text_weight, text_italic)

		var text_viewport: SubViewport = track_viewports[track]
		var text_label: Label = text_viewport.get_child(0) as Label
		var text_label_settings: LabelSettings = text_label.label_settings

		if text_viewport.get_child_count() > 1:
			(text_viewport.get_child(1) as Control).visible = false # Hide the Scene.
		(text_viewport.get_child(0) as Control).visible = true # Showing the label.

		text_label.text = text_data
		text_label.horizontal_alignment = text_h_align as HorizontalAlignment
		text_label.vertical_alignment = text_v_align as VerticalAlignment

		text_label_settings.font = font
		text_label_settings.font_size = text_size
		text_label_settings.font_color = text_color

		if text_label.size != Vector2(Project.data.resolution):
			text_label.size = Project.data.resolution
		if text_viewport.size != Project.data.resolution:
			text_viewport.size = Project.data.resolution
		text_label.label_settings = text_label_settings

		text_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	elif clip.type == Type.SCENE:
		var module: GoZenModuleScene = raw_data
		var scene_viewport: SubViewport = track_viewports[track]
		(scene_viewport.get_child(0) as Control).visible = false # Hiding the label.

		# Re-instantiate if clip has changed.
		if scene_viewport.has_meta("file_id") and scene_viewport.get_meta("file_id") != clip.file:
			while scene_viewport.get_child_count() > 1:
				var scene_child: Node = scene_viewport.get_child(1)
				scene_child.call("cleanup")
				scene_viewport.remove_child(scene_child)
				scene_child.queue_free()
			scene_viewport.remove_meta("file_id")
		if scene_viewport.get_child_count() > 1:
			(scene_viewport.get_child(1) as Control).visible = true

		# First time scene loading.
		if scene_viewport.get_child_count() == 1 and not scene_viewport.has_meta("file_id"):
			if module.scene:
				var instance: Node = module.scene.instantiate()
				scene_viewport.add_child(instance)
				if instance.has_method("setup"):
					instance.call("setup", Project.data.framerate, Project.data.resolution)
			scene_viewport.set_meta("file_id", clip.file)

		# Updating the frame/scene/instance.
		if scene_viewport.get_child_count() > 1:
			var instance: Node = scene_viewport.get_child(1) # First child is label
			var scene_effect_params: Dictionary = {}

			# Gathering the current values for the params.
			for effect: Effect in clip.effects.video:
				if effect.id == "scene_effect_params":
					for param: EffectParam in effect.params:
						scene_effect_params[param.id] = effect.get_value(param, clip_frame)
					break

			instance.call("update_frame", clip_frame, clip.duration, scene_effect_params)
			scene_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


func update_views(decode_videos: bool = true) -> void:
	var shared_video_ids: Dictionary = {}
	if decode_videos:
		_wait_for_scrub_tasks()
		_end_one_shot_scrub() # The refine could have finished here, nothing else would end it.
		shared_video_ids = _decode_loaded_videos_parallel()
	for track_id: int in loaded_clips.size():
		if TrackLogic.tracks[track_id].is_visible and loaded_clips[track_id]:
			var decode_track: bool = false
			if decode_videos and not shared_video_ids.is_empty():
				var clip: ClipData = loaded_clips[track_id]
				if clip.type == Type.VIDEO:
					var file: FileData = FileLogic.get_data(clip.file)
					var video: Video = FileLogic.get_video_reader(file, clips_instance_index[track_id]) if file else null
					decode_track = video != null and shared_video_ids.has(video.get_instance_id())
			update_view(track_id, clips_to_update[track_id], clips_instance_index[track_id], decode_track)
			clips_to_update[track_id] = false
		elif view_textures[track_id].texture != null:
			view_textures[track_id].texture = null
	data_ready = false
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	frame_changed.emit()


func update_view(track_id: int, update: bool, instance_index: int, decode_video: bool = true) -> void:
	var clip: ClipData = loaded_clips[track_id]
	if not clip.effects.is_showing:
		if view_textures[track_id].texture != null:
			view_textures[track_id].texture = null
		return

	var file: FileData = FileLogic.get_data(clip.file)
	if file == null:
		return
	var raw_data: Variant = FileLogic.data.get(file.id)

	var clip_frame: int = frame_nr - clip.start
	var relative_frame: int = int(clip_frame * clip.speed) + clip.begin

	var fade_in: float = Math.calculate_fade_in(clip_frame, clip)
	var fade_out: float = Math.calculate_fade_out(clip_frame, clip)
	var transition_left: Effect = clip.effects.transition_left
	var transition_right: Effect = clip.effects.transition_right
	var effects: Array[Effect] = clip.effects.video
	if decode_video:
		_load_video_frame(clip, relative_frame, instance_index)

	if clip.type == Type.TEXT:
		var texture_rid: RID = track_viewports[track_id].get_texture().get_rid()
		if update or Project.data.resolution != compositors[track_id].resolution:
			RenderingServer.call_on_render_thread(compositors[track_id].initialize_texture.bind(Project.data.resolution))

		RenderingServer.call_on_render_thread(compositors[track_id].process_texture_frame.bind(
				texture_rid, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		view_textures[track_id].texture = compositors[track_id].display_texture
		view_textures[track_id].queue_redraw()
	elif clip.type == Type.SCENE:
		var texture_rid: RID = track_viewports[track_id].get_texture().get_rid()
		if update or Project.data.resolution != compositors[track_id].resolution:
			RenderingServer.call_on_render_thread(compositors[track_id].initialize_texture.bind(Project.data.resolution))

		RenderingServer.call_on_render_thread(compositors[track_id].process_texture_frame.bind(
				texture_rid, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		view_textures[track_id].texture = compositors[track_id].display_texture
		view_textures[track_id].queue_redraw()
	elif clip.type == Type.COLOR:
		var clip_color: Color = raw_data as Color
		if update or Project.data.resolution != compositors[track_id].resolution:
			RenderingServer.call_on_render_thread(compositors[track_id].initialize_texture.bind(Project.data.resolution))

		RenderingServer.call_on_render_thread(compositors[track_id].process_color_frame.bind(
				clip_color, clip.effects.color_effect, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		view_textures[track_id].texture = compositors[track_id].display_texture
		view_textures[track_id].queue_redraw()
	elif raw_data is Video and clip.type == Type.VIDEO:
		var video: Video = FileLogic.get_video_reader(file, instance_index)
		if update or Project.data.resolution != compositors[track_id].resolution:
			RenderingServer.call_on_render_thread(compositors[track_id].initialize_video.bind(video))

		RenderingServer.call_on_render_thread(compositors[track_id].process_video_frame.bind(
				video, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		view_textures[track_id].texture = compositors[track_id].display_texture
		view_textures[track_id].queue_redraw()
	elif raw_data is Texture2D:
		var image: Texture2D = raw_data
		var texture_rid: RID = image.get_rid()
		if update or Project.data.resolution != compositors[track_id].resolution:
			RenderingServer.call_on_render_thread(compositors[track_id].initialize_texture.bind(Project.data.resolution))

		RenderingServer.call_on_render_thread(compositors[track_id].process_texture_frame.bind(
				texture_rid, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		view_textures[track_id].texture = compositors[track_id].display_texture
		view_textures[track_id].queue_redraw()

	# Apply blend mode.
	var target_blend_mode: int = 0
	for effect: Effect in effects:
		if effect.id == "blend_mode" and effect.is_enabled:
			target_blend_mode = effect.get_value(effect.params[0], clip_frame)
			break

	var current_material: CanvasItemMaterial = view_textures[track_id].material as CanvasItemMaterial
	if current_material == null or current_material.blend_mode != target_blend_mode:
		var new_material: CanvasItemMaterial = CanvasItemMaterial.new()
		new_material.blend_mode = target_blend_mode as CanvasItemMaterial.BlendMode
		view_textures[track_id].material = new_material


func clear_scene_instances(file_id: int = -1) -> void:
	for track_viewport: SubViewport in track_viewports:
		var viewport_file_id: int = track_viewport.get_meta("file_id", -1) as int
		if file_id != -1 and viewport_file_id != file_id:
			continue
		while track_viewport.get_child_count() > 1:
			var scene_child: Node = track_viewport.get_child(1)
			if scene_child.has_method("cleanup"):
				scene_child.call("cleanup")
			track_viewport.remove_child(scene_child)
			scene_child.free()
		track_viewport.remove_meta("file_id")


func _calc_video_target_frame(file: FileData, video: Video, relative_frame: int) -> int:
	var target_frame_nr: int = roundi((float(relative_frame) / Project.data.framerate) * video.get_framerate())
	if file.path.to_lower().ends_with(".gif"):
		var frame_count: int = maxi(1, video.get_frame_count())
		target_frame_nr = target_frame_nr % frame_count
		if target_frame_nr < 0:
			target_frame_nr += frame_count
	else:
		target_frame_nr = clampi(target_frame_nr, 0, maxi(0, video.get_frame_count() - 1))
	return target_frame_nr


func _collect_video_decode_requests(shared_video_ids: Dictionary = {}) -> Array[Dictionary]:
	var requests: Array[Dictionary] = []
	var seen_targets: Dictionary = {} # { video_id: target_frame_nr }
	for track_id: int in loaded_clips.size():
		if !TrackLogic.tracks[track_id].is_visible:
			continue
		var clip: ClipData = loaded_clips[track_id]
		if !clip or clip.type != Type.VIDEO or !clip.effects.is_showing:
			continue
		var file: FileData = FileLogic.get_data(clip.file)
		if !file:
			continue
		var video: Video = FileLogic.get_video_reader(file, clips_instance_index[track_id])
		if !video:
			continue
		var video_id: int = video.get_instance_id()
		var clip_frame: int = frame_nr - clip.start
		var relative_frame: int = int(clip_frame * clip.speed) + clip.begin
		var target_frame_nr: int = _calc_video_target_frame(file, video, relative_frame)
		if seen_targets.has(video_id):
			if seen_targets[video_id] != target_frame_nr:
				shared_video_ids[video_id] = true
			continue
		seen_targets[video_id] = target_frame_nr
		# Wait for any running prefetch task before reading or mutating this Video.
		if active_tasks.has(video_id):
			if WorkerThreadPool.wait_for_task_completion(active_tasks[video_id] as int):
				_error("Something went wrong waiting for task completion!")
			active_tasks.erase(video_id)
		if video.get_current_frame() == target_frame_nr:
			continue
		requests.append({ "video": video, "target": target_frame_nr })
	return requests


func _decode_loaded_videos_parallel() -> Dictionary:
	var shared_video_ids: Dictionary = {}
	var requests: Array[Dictionary] = _collect_video_decode_requests(shared_video_ids)
	if not shared_video_ids.is_empty():
		requests = requests.filter(func(req: Dictionary) -> bool:
				return not shared_video_ids.has((req["video"] as Video).get_instance_id()))
	if requests.is_empty():
		return shared_video_ids

	if requests.size() == 1:
		var video: Video = requests[0]["video"] as Video
		var target_nr: int = requests[0]["target"] as int
		if !video.seek_frame(target_nr):
			_error("Error occured when seeking video relative_frame!")
		return shared_video_ids

	# Each task only writes its own index, which is thread safe as the size doesn't change.
	var seek_failed: Array[bool] = []
	var task_ids: Array[int] = []
	seek_failed.resize(requests.size())
	for i: int in requests.size():
		var video: Video = requests[i]["video"] as Video
		var target_nr: int = requests[i]["target"] as int
		task_ids.append(WorkerThreadPool.add_task(func() -> void: seek_failed[i] = !video.seek_frame(target_nr)))

	for task_id: int in task_ids:
		if WorkerThreadPool.wait_for_task_completion(task_id):
			_error("Something went wrong waiting for parallel video seek task!")
	if seek_failed.has(true):
		_error("Error occured when seeking video relative_frame!")
	return shared_video_ids


func _load_video_frame(clip: ClipData, relative_frame: int, instance_index: int = 0) -> void:
	if !clip or clip.type != Type.VIDEO:
		return

	var file: FileData = FileLogic.get_data(clip.file)
	var video: Video = FileLogic.get_video_reader(file, instance_index)
	if !video: return # Check if video is done loading.

	var video_id: int = video.get_instance_id()
	var target_frame_nr: int = _calc_video_target_frame(file, video, relative_frame)

	# If a prefetch task is currently running on this video instance,
	# we MUST wait for it to finish to prevent multi-threading crashes in C++.
	if active_tasks.has(video_id):
		var task_id: int = active_tasks[video_id]
		if WorkerThreadPool.wait_for_task_completion(task_id):
			_error("Something went wrong waiting for task completion!")
		if !active_tasks.erase(video_id):
			_error("Couldn't erase '%s' from active_tasks!" % video_id)

	if video.get_current_frame() != target_frame_nr and !video.seek_frame(target_frame_nr):
		_error("Error occured when seeking video relative_frame!")


#--- Setters ---

## Should not be set outside of this script.
func _set_is_playing(value: bool) -> void:
	if _setting_is_playing:
		return
	var was_scrubbing: bool = _is_scrubbing or _scrub_frame != -1 or _needs_exact_scrub_refine
	var scrub_target: int = _scrub_frame if _scrub_frame != -1 else visual_frame_nr
	_wait_for_scrub_tasks()
	_scrub_frame = -1
	_is_scrubbing = false
	_scrub_dragging = false
	_scrub_mouse_held = false
	_needs_exact_scrub_refine = false
	if not value:
		is_playing = false
	if was_scrubbing: # Seek to the exact frame, as the scrub won't refine its preview anymore.
		_setting_is_playing = true
		set_frame_nr(scrub_target)
		_setting_is_playing = false
		if value and Project.is_loaded and frame_nr >= Project.data.timeline_end:
			value = false
	if value:
		_prefetch_upcoming_clips()
		if active_tasks.size() != 0:
			is_prefetching_before_play.emit()
			await RenderingServer.frame_pre_draw

			var completed: Array[int] = []
			for video_id: int in active_tasks:
				var task_id: int = active_tasks[video_id]
				if WorkerThreadPool.wait_for_task_completion(task_id):
					_error("Something went wrong waiting for task completion!")
				completed.append(video_id)
			for video_id: int in completed:
				if !active_tasks.erase(video_id):
					_error("Couldn't erase '%s' from active_tasks!" % video_id)
			done_prefetching_before_play.emit()
	if value and not Project.is_loaded:
		value = false
	is_playing = value
	var play_audio: bool = is_playing and not _is_scrubbing
	if play_audio:
		time_elapsed = 0.0 # Reset timing on play to ensure perfect sync.
		if _needs_final_audio_seek:
			_needs_final_audio_seek = false
			_sync_final_audio_seek()
	for player: AudioPlayer in audio_players:
		player.play(play_audio)
	play_changed.emit(is_playing)


func set_playback_speed(value: float) -> void:
	playback_speed = value
	for player: AudioPlayer in audio_players:
		# PCM previews already include the clip speed.
		if player.clip: player.player.pitch_scale = player.get_pitch_scale()
	pitch_shift_effect.pitch_scale = 1.0 / playback_speed
	playback_speed_changed.emit()


func playback_speed_increase() -> void:
	for speed: float in PLAYBACK_SPEEDS:
		if speed > playback_speed and not is_equal_approx(speed, playback_speed):
			playback_speed = speed
			return


func playback_speed_decrease() -> void:
	for index: int in range(PLAYBACK_SPEEDS.size() - 1, -1, -1):
		if PLAYBACK_SPEEDS[index] < playback_speed and not is_equal_approx(PLAYBACK_SPEEDS[index], playback_speed):
			playback_speed = PLAYBACK_SPEEDS[index]
			return


func set_background_color(color: Color) -> void:
	background.color = color
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
