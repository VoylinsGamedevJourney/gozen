extends Node

signal frame_changed
signal visual_frame_changed
signal play_changed(value: bool)
signal playback_speed_changed
signal is_prefetching_before_play
signal done_prefetching_before_play


const PLAYBACK_SPEEDS: Array[float] = [0.25, 0.5, 1.0, 1.5, 2.0, 4.0]

const FINAL_AUDIO_SEEK_DELAY: int = 300 ## Milliseconds
const SCRUB_MS: Vector2i = Vector2i(33, 120) ## (Throttle, Exact refine delay) Milliseconds
const LOOKAHEAD_SECONDS: Vector2 = Vector2(2.0, 1.3) ## (Instance, prefetch)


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

var clip_instances: Dictionary[int, int] = {} ## { clip id: instance index }
var active_tasks: Dictionary[int, int] = {} ## { video instance id: task_id }

var _video_decode_scheduler: VideoDecodeScheduler = VideoDecodeScheduler.new(active_tasks, clip_instances)
var _visual_renderer: VisualRenderer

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
	_visual_renderer = VisualRenderer.new(viewport, track_viewports, view_textures, compositors, self)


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

	_video_decode_scheduler.poll_completed_tasks()
	if not _scrub_video_ids.is_empty() and not _video_decode_scheduler.has_active_tasks(_scrub_video_ids) and not _needs_draw:
		_scrub_video_ids.clear()
		_last_scrub_time = Time.get_ticks_msec()
		_end_one_shot_scrub()
		if Project.is_loaded and not data_ready: # A set_frame() during the seek already asks for a full update.
			update_views(false)
			_needs_draw = true # The render thread reads the frame data, so no new seeks before it's drawn.

	if _scrub_video_ids.is_empty() and not _needs_draw and not data_ready:
		if _scrub_frame != -1 and Time.get_ticks_msec() - _last_scrub_time >= SCRUB_MS.x:
			var target_scrub_frame: int = _scrub_frame
			_scrub_frame = -1
			var use_fast: bool = _scrub_dragging and not _scrub_one_shot and Settings.get_fast_scrubbing()
			_needs_exact_scrub_refine = use_fast
			if frame_nr != target_scrub_frame or prev_frame == -1: # -1 when the clips got updated.
				_start_async_scrub(target_scrub_frame, use_fast)
			elif not use_fast:
				_end_one_shot_scrub()
		elif _is_scrubbing and _needs_exact_scrub_refine and _scrub_frame == -1:
			if Time.get_ticks_msec() - _scrub_last_input_time >= SCRUB_MS.y:
				_needs_exact_scrub_refine = false
				_start_async_scrub(frame_nr, false)

	if not is_playing and not _is_scrubbing and _needs_final_audio_seek:
		if Time.get_ticks_msec() - _last_frame_change_time > FINAL_AUDIO_SEEK_DELAY:
			_needs_final_audio_seek = false
			_sync_final_audio_seek()

	if data_ready and not _needs_draw:
		update_views()
		if _is_scrubbing:
			_needs_draw = true

	if is_playing and not _is_scrubbing:
		_video_decode_scheduler.prefetch_upcoming_clips(
				frame_nr, LOOKAHEAD_SECONDS.y, loaded_clips, clips_instance_index)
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
	_visual_renderer.on_resolution_changed(Project.data.resolution)
	set_frame(frame_nr)
	if not is_playing:
		get_tree().create_timer(0.1).timeout.connect(func() -> void: set_frame(frame_nr))


func _rebuild_structure() -> void:
	_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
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
	audio_players.resize(track_size)

	for track_index: int in track_size:
		audio_players[track_index] = AudioPlayer.new()
		add_child(audio_players[track_index].player)

	_visual_renderer.rebuild(track_size, Project.data.resolution)
	if _is_scrubbing: # The loaded clips got cleared, so the scrub has to start over.
		prev_frame = -1
		data_ready = false
		_scrub_frame = visual_frame_nr


func _on_closing_editor() -> void:
	_scrub_video_ids.clear()
	_video_decode_scheduler.wait_all_tasks()

	for player: AudioPlayer in audio_players:
		if player == null: continue
		player.cleanup()

	# Join retired PCM workers only when closing the editor.
	AudioClipPreviewJob.finish_retired()

	_visual_renderer.cleanup()

	loaded_clips.clear()
	clips_to_update.clear()
	clips_instance_index.clear()
	clip_instances.clear()
	audio_players.clear()


func _on_file_reloaded(file: FileData) -> void:
	if file and file.type == Type.SCENE:
		clear_scene_instances(file.id)
	_on_clips_updated()


## PCM preview snapshots are invalidated by the existing clip/effect update signals.
func _on_clips_updated() -> void:
	_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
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
	if not clip: return false
	elif not ClipLogic.has(clip.id): # Check if clip really still exists or not.
		loaded_clips[track] = null
		return false
	elif clip.track != track: # Track check.
		return false
	return Math.in_range(new_frame_nr, clip.start, clip.end, false)


#--- Playback logic ---

func on_play_pressed() -> void:
	is_playing = false if frame_nr == Project.data.timeline_end else !is_playing
	if not is_playing: Project.data.playhead = frame_nr


func set_frame_nr(value: int) -> void:
	if _suppress_frame_setter:
		frame_nr = value
		return
	if not Project.is_loaded:
		return

	_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
	_reset_scrub_state()

	var timeline_end: int = Project.data.timeline_end
	if value > timeline_end:
		if is_playing:
			is_playing = false
		value = timeline_end
		for player: AudioPlayer in audio_players:
			player.stop()

	frame_nr = value
	visual_frame_nr = value
	visual_frame_changed.emit()
	var is_seek: bool = frame_nr != prev_frame + 1

	if is_playing:
		for track_index: int in TrackLogic.tracks.size():
			var audio_clip: ClipData = find_audio(frame_nr, track_index)
			if audio_clip:
				var instance_index: int = _video_decode_scheduler.get_instance_for_clip(audio_clip)
				audio_players[track_index].set_audio(audio_clip, instance_index)
			elif is_seek or audio_players[track_index].stop_frame == frame_nr:
				# Stop track on seek, or if we naturally reached the end of the clip.
				audio_players[track_index].stop()
	else:
		for player: AudioPlayer in audio_players:
			if player.is_playing():
				player.stop()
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
	_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
	var was_scrubbing: bool = _is_scrubbing or _scrub_frame != -1 or _needs_exact_scrub_refine
	var final_target: int = _scrub_frame if _scrub_frame != -1 else visual_frame_nr
	_reset_scrub_state()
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


func _reset_scrub_state() -> void:
	_scrub_frame = -1
	_is_scrubbing = false
	_scrub_dragging = false
	_scrub_mouse_held = false
	_needs_exact_scrub_refine = false


func _update_loaded_clips() -> bool:
	_video_decode_scheduler.cleanup_unused_instances(frame_nr, LOOKAHEAD_SECONDS.x)

	for track_index: int in TrackLogic.tracks.size():
		var clip_data: ClipData = loaded_clips[track_index]
		if _check_clip(track_index, frame_nr):
			clips_instance_index[track_index] = _video_decode_scheduler.get_instance_for_clip(clip_data)
			_visual_renderer.update_track_data(track_index, clip_data, frame_nr)
			continue

		clip_data = TrackLogic.get_clip_at_overlap(track_index, frame_nr)
		if clip_data:
			loaded_clips[track_index] = clip_data
			clips_to_update[track_index] = true
			clips_instance_index[track_index] = _video_decode_scheduler.get_instance_for_clip(clip_data)
			_visual_renderer.update_track_data(track_index, clip_data, frame_nr)
			continue

		loaded_clips[track_index] = null
		_visual_renderer.clear_track_texture(track_index)

	for clip_data: ClipData in loaded_clips:
		if clip_data and clip_data.type & Type.GROUP_EXTRA:
			return true
	return false


func _start_async_scrub(target_frame: int, fast: bool) -> void:
	if not Project.is_loaded:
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
	var decode_requests: Array[Dictionary] = _video_decode_scheduler.collect_video_decode_requests(
			loaded_clips, clips_instance_index, frame_nr, shared_video_ids)
	if not shared_video_ids.is_empty():
		_last_scrub_time = Time.get_ticks_msec()
		data_ready = true
		return
	if decode_requests.is_empty():
		_last_scrub_time = Time.get_ticks_msec()
		if not fast:
			_end_one_shot_scrub()
		if has_extra_clip:
			data_ready = true
		else:
			update_views(false)
			_needs_draw = true # The render thread reads the frame data, so no new seeks before it's drawn.
		return
	_video_decode_scheduler.start_scrub_tasks(decode_requests, fast, _scrub_video_ids)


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
	for track_index: int in TrackLogic.tracks.size():
		var audio_clip: ClipData = find_audio(frame_nr, track_index)
		if audio_clip:
			var instance_index: int = _video_decode_scheduler.get_instance_for_clip(audio_clip)
			audio_players[track_index]._last_seek_time = 0
			audio_players[track_index].set_audio(audio_clip, instance_index)
		else:
			audio_players[track_index].stop()


#--- Audio handling ---

func find_audio(frame: int, track: int) -> ClipData:
	var clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame)
	if clip and clip.type & Type.GROUP_AUDIO:
		return clip
	return null


#--- Playback & Visuals ---

func update_views(decode_videos: bool = true) -> void:
	var shared_video_ids: Dictionary = {}
	if decode_videos:
		_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
		_end_one_shot_scrub() # The refine could have finished here, nothing else would end it.
		shared_video_ids = _video_decode_scheduler.decode_loaded_videos_parallel(
				loaded_clips, clips_instance_index, frame_nr)

	for track_index: int in loaded_clips.size():
		if TrackLogic.tracks[track_index].is_visible and loaded_clips[track_index]:
			var decode_track: bool = false
			if decode_videos and not shared_video_ids.is_empty():
				var clip_data: ClipData = loaded_clips[track_index]
				if clip_data.type == Type.VIDEO:
					var file_data: FileData = FileLogic.get_data(clip_data.file)
					var video_reader: Video = FileLogic.get_video_reader(file_data, clips_instance_index[track_index]) if file_data else null
					decode_track = video_reader != null and shared_video_ids.has(video_reader.get_instance_id())

			_visual_renderer.update_track_view(
					track_index,
					loaded_clips[track_index],
					clips_to_update[track_index],
					clips_instance_index[track_index],
					frame_nr,
					decode_track,
					_video_decode_scheduler)
			clips_to_update[track_index] = false
		else:
			_visual_renderer.clear_track_texture(track_index)

	data_ready = false
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	frame_changed.emit()


func clear_scene_instances(file_id: int = -1) -> void:
	_visual_renderer.clear_scene_instances(file_id)


#--- Setters ---

## Should not be set outside of this script.
func _set_is_playing(value: bool) -> void:
	if _setting_is_playing:
		return
	var was_scrubbing: bool = _is_scrubbing or _scrub_frame != -1 or _needs_exact_scrub_refine
	var scrub_target: int = _scrub_frame if _scrub_frame != -1 else visual_frame_nr
	_video_decode_scheduler.wait_for_tasks(_scrub_video_ids)
	_reset_scrub_state()
	if not value:
		is_playing = false
	if was_scrubbing: # Seek to the exact frame, as the scrub won't refine its preview anymore.
		_setting_is_playing = true
		set_frame_nr(scrub_target)
		_setting_is_playing = false
		if value and Project.is_loaded and frame_nr >= Project.data.timeline_end:
			value = false
	if value:
		_video_decode_scheduler.prefetch_upcoming_clips(
				frame_nr, LOOKAHEAD_SECONDS.y, loaded_clips, clips_instance_index)
		if not active_tasks.is_empty():
			is_prefetching_before_play.emit()
			await RenderingServer.frame_pre_draw
			_video_decode_scheduler.wait_all_tasks()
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
