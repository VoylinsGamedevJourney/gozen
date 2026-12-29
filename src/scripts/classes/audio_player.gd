class_name AudioPlayer
extends RefCounted


## Worker block duration, desired queued audio and allowed timeline drift (seconds).
const PCM_BLOCK_TIME: float = 0.10
const PCM_BUFFER_TIME: float = 0.18
const PCM_SYNC_TIME: float = 0.25


var player: AudioStreamPlayer

var bus_name: String
var bus_index: int = -1

var stop_frame: int = -1
var file: FileData = null
var clip: ClipData = null

var preserve_pitch_effect: AudioEffectPitchShift

var project_data: ProjectData

var _last_seek_time: int = 0

#--- Custom PCM playback state ---
var _using_pcm: bool = false
## Key for decoded source PCM. Parameter-only changes usually do not change this key.
var _pcm_key: Array = []
var _pcm_source: PackedByteArray = []
var _pcm_source_failed: bool = false
## Invalidates results from older source preparation jobs.
var _pcm_source_revision: int = 0
var _pcm_source_path: String = ""
var _pcm_source_mtime: int = 0
var _pcm_info: Dictionary = {}
var _pcm_snapshot: ClipData
var _pcm_effects_dirty: bool = true
## Effect slot identities and enabled states; used to decide when history must reset.
var _pcm_layout: Array = []
var _pcm_processor_layout: Array = []
## DSP state owned by this track, temporarily transferred to an active block job.
var _pcm_processors: Dictionary = {}
var _pcm_peak_db: float = 0.0
var _pcm_job: AudioClipPreviewJob
var _pcm_job_revision: int = -1
## Invalidates old block results after a stream reset, without discarding source PCM.
var _pcm_generation: int = 0
var _pcm_next_frame: int = -1
var _pcm_last_frame: int = -1
## Completed samples not yet queued to the generator, with clip-relative sample offsets.
var _pcm_pending: PackedVector2Array = []
var _pcm_pending_start: int = 0
var _pcm_push_sample: int = 0
## Generator capacity at start, used to estimate queued frames.
var _pcm_capacity: int = 0
var _pcm_playback: AudioStreamGeneratorPlayback
var _pcm_instance_index: int = 0
var _pcm_block_failed: bool = false



func _init() -> void:
	player = AudioStreamPlayer.new()
	preserve_pitch_effect = AudioEffectPitchShift.new()
	preserve_pitch_effect.fft_size = AudioEffectPitchShift.FFT_SIZE_2048

	project_data = Project.data
	AudioServer.add_bus()
	bus_index = AudioServer.bus_count - 1
	bus_name = "TrackBus_%d" % bus_index
	AudioServer.set_bus_name(bus_index, bus_name)
	player.bus = bus_name


func cleanup() -> void:
	if _using_pcm: _clear_pcm_preview()
	_discard_pcm_job()
	if player != null:
		if player.is_inside_tree():
			player.queue_free()
		else:
			player.free()
		player = null
	var actual_index: int = AudioServer.get_bus_index(bus_name)
	if actual_index >= 0:
		AudioServer.remove_bus(actual_index)


func is_playing() -> bool:
	return player.playing


func play(value: bool) -> void:
	if _using_pcm:
		if value and clip:
			set_audio(clip, _pcm_instance_index)
		else:
			_reset_pcm_stream()
		return
	if stop_frame != -1 or clip:
		player.stream_paused = not value


func stop() -> void:
	if _using_pcm: _clear_pcm_preview()
	if player.playing:
		player.stop()
	player.stream_paused = true
	stop_frame = -1
	clip = null
	_using_pcm = false


func set_audio(audio_clip: ClipData, instance_index: int = 0) -> void:
	if not audio_clip or TrackLogic.tracks[audio_clip.track].is_muted or audio_clip.effects.is_muted:
		return stop()
	elif RenderManager.encoder != null and RenderManager.encoder.is_open():
		return stop()
	elif not ClipLogic.has(audio_clip.id):
		return stop()

	# Replace audio logic.
	var target_file: FileData = FileLogic.get_data(audio_clip.file)
	var time_offset: float = 0.0
	var stream_index: int = audio_clip.effects.audio_stream_index
	if audio_clip.effects.ato_active and audio_clip.effects.ato_file != -1:
		target_file = FileLogic.get_data(audio_clip.effects.ato_file)
		time_offset = audio_clip.effects.ato_offset
		stream_index = -1
	elif target_file.ato_active:
		if target_file.ato_file != -1:
			time_offset = target_file.ato_offset
			target_file = FileLogic.get_data(target_file.ato_file)
			stream_index = -1

	# Getting file_id data.
	if not FileLogic.has(target_file.id):
		return stop()
	# Only opt in to PCM playback for clips with an enabled custom processor.
	if AudioClipProcessor.has_processor(audio_clip.effects.audio):
		_set_pcm_audio(audio_clip, target_file, time_offset, stream_index, instance_index)
		return
	if _using_pcm: _clear_pcm_preview()
	_using_pcm = false
	var stream: AudioStream = FileLogic.get_audio_stream(target_file, instance_index, stream_index)
	if stream == null:
		return stop() # No valid data found for stream.

	# Managing state.
	var old_file: FileData = file
	var old_clip: ClipData = clip
	file = target_file
	clip = audio_clip
	stop_frame = clip.end

	var contiguous: bool = false
	if old_file == file and old_clip != null and old_clip.end == clip.start:
		var expected_begin: int = old_clip.begin + int(old_clip.duration * old_clip.speed)
		if expected_begin == clip.begin:
			contiguous = true

	# Effects setup.
	_ensure_bus_effects(_get_bus_effects())
	update_effects()
	player.pitch_scale = clip.speed * EditorCore.playback_speed

	# Boundary check.
	var framerate: float = project_data.framerate
	var audio_duration: float = stream.get_length()
	var time_from_start: float = float(EditorCore.frame_nr - clip.start) / framerate
	var position: float = (time_from_start * clip.speed) + (float(clip.begin) / framerate) - time_offset
	if position < 0.0 or position >= audio_duration:
		if not player.playing:
			return
		player.stream_paused = true
		return # No seeking out of bounds.

	# Set stream if changed.
	if old_file != file or player.stream != stream:
		player.stream = stream
		player.play(position)
		_last_seek_time = Time.get_ticks_msec()
		player.stream_paused = not EditorCore.is_playing
		return

	if Time.get_ticks_msec() - _last_seek_time < 150:
		player.stream_paused = not EditorCore.is_playing
		return

	var frame_duration: float = 1.0 / framerate
	var sync_threshold: float = maxf(frame_duration * 2.0 * clip.speed, 0.06)
	var current_audio_time: float = player.get_playback_position() + (AudioServer.get_time_since_last_mix() * player.pitch_scale)
	if player.playing and (contiguous or abs(current_audio_time - position) < sync_threshold):
		player.stream_paused = not EditorCore.is_playing
		return
	elif Time.get_ticks_msec() - _last_seek_time < 250:
		player.stream_paused = not EditorCore.is_playing
		return

	player.play(position)
	_last_seek_time = Time.get_ticks_msec()
	player.stream_paused = not EditorCore.is_playing


func update_effects() -> void:
	var effects: Array[Effect] = _get_bus_effects()
	var relative_frame_nr: int = EditorCore.frame_nr - clip.start

	# Apply fade.
	# PCM source preparation already applies the clip fade.
	var fade_volume: float = 1.0 if _using_pcm else Math.calculate_fade(relative_frame_nr, clip, false)
	player.volume_db = linear_to_db(maxf(fade_volume, 0.0001)) # Just 0 can give issues.

	# Apply other effects.
	for i: int in effects.size():
		var effect: Effect = effects[i]
		if i >= AudioServer.get_bus_effect_count(bus_index): break

		var effect_instance: AudioEffect = AudioServer.get_bus_effect(bus_index, i)

		AudioServer.set_bus_effect_enabled(bus_index, i, effect.is_enabled)
		if not effect.is_enabled: continue

		if effect.id == "normalize":
			var target_db: float = effect.get_value(effect.params[0], relative_frame_nr)
			var peak_db: float = FileLogic.get_clip_peak_db(clip)
			effect_instance.set("volume_db", target_db - peak_db)
		elif effect.id == "retro_filter":
			var bit_depth: float = effect.get_value(effect.params[0], relative_frame_nr)
			effect_instance.set("drive", 1.0 - ((bit_depth - 1.0) / 15.0))
		elif effect.id == "stereo_to_mono":
			var mono_active: bool = effect.get_value(effect.params[0], relative_frame_nr)
			effect_instance.set("pan_pullout", 0.0 if mono_active else 1.0)
		else:
			for effect_param: EffectParam in effect.params:
				var value: Variant = effect.get_value(effect_param, relative_frame_nr)
				effect_instance.set(effect_param.id, value)

	var pitch_effect_index: int = effects.size()
	if pitch_effect_index < AudioServer.get_bus_effect_count(bus_index):
		# Speed and pitch preservation are already applied to the prepared PCM.
		var should_preserve_pitch: bool = not _using_pcm and clip.preserve_pitch and not is_equal_approx(clip.speed, 1.0)
		AudioServer.set_bus_effect_enabled(bus_index, pitch_effect_index, should_preserve_pitch)
		if should_preserve_pitch:
			preserve_pitch_effect.pitch_scale = clampf(1.0 / clip.speed, 0.01, 16.0)


func _setup_bus_effects(effects: Array[Effect]) -> void:
	for i: int in range(AudioServer.get_bus_effect_count(bus_index) - 1, -1, -1):
		AudioServer.remove_bus_effect(bus_index, i)
	for i: int in effects.size():
		AudioServer.add_bus_effect(bus_index, effects[i].audio_effect.duplicate() as AudioEffect)
		AudioServer.set_bus_effect_enabled(bus_index, i, effects[i].is_enabled)
	AudioServer.add_bus_effect(bus_index, preserve_pitch_effect)
	AudioServer.set_bus_effect_enabled(bus_index, effects.size(), false)


## Keep native bus effects that have not already been applied by the PCM chain.
## Native-only effects on PCM clips run after that chain and are not exported.
func _get_bus_effects() -> Array[Effect]:
	var effects: Array[Effect] = []
	for effect: Effect in clip.effects.audio:
		if not effect.audio_effect: continue
		if _using_pcm and AudioClipProcessor.supports_effect(effect): continue
		effects.append(effect)
	return effects


## Rebuild the native bus only if the required effect classes or count changed.
func _ensure_bus_effects(effects: Array[Effect]) -> void:
	var need_rebuild: bool = false
	if AudioServer.get_bus_effect_count(bus_index) != effects.size() + 1:
		need_rebuild = true
	else:
		for i: int in effects.size():
			var current_effect: AudioEffect = AudioServer.get_bus_effect(bus_index, i)
			var target_effect: AudioEffect = effects[i].audio_effect
			if current_effect.get_class() != target_effect.get_class():
				need_rebuild = true
				break
		if not need_rebuild and AudioServer.get_bus_effect(bus_index, effects.size()) != preserve_pitch_effect:
			need_rebuild = true

	if need_rebuild:
		_setup_bus_effects(effects)


#--- Custom PCM playback ---

## PCM already includes clip speed; only the editor playback speed remains.
func get_pitch_scale() -> float:
	return EditorCore.playback_speed * (1.0 if _using_pcm else clip.speed)


## Refresh the effect snapshot on the next set_audio() call without rebuilding unchanged source PCM.
func invalidate_pcm_preview() -> void:
	# Parameter changes only affect blocks that have not been processed yet.
	_pcm_effects_dirty = true
	_pcm_block_failed = false
	_pcm_source_failed = false


## Main-thread polling and buffer pumping, also called between timeline frame updates.
func collect_pcm_preview() -> void:
	_collect_pcm_job()
	if _using_pcm and clip:
		if RenderManager.encoder != null and RenderManager.encoder.is_open():
			stop()
			return
		_pump_pcm_preview()


## Retire an obsolete task without joining it on the main thread.
func _discard_pcm_job() -> void:
	if _pcm_job:
		AudioClipPreviewJob.retire(_pcm_job)
		_pcm_job = null


## Reset playback buffers and DSP history after a seek, pause or sync correction.
## Keep the decoded source available for the next playback position.
func _reset_pcm_stream() -> void:
	player.stop()
	player.stream_paused = true
	player.stream = null
	_pcm_playback = null
	_pcm_pending = PackedVector2Array()
	_pcm_processors = {}
	_pcm_processor_layout = []
	_pcm_next_frame = -1
	_pcm_capacity = 0
	_pcm_push_sample = 0
	_pcm_generation += 1
	_pcm_block_failed = false
	if _pcm_job and not _pcm_job.preparing_source:
		_pcm_job.cancel()


## Invalidate the source as well as the stream when leaving a PCM clip.
func _clear_pcm_preview() -> void:
	_reset_pcm_stream()
	_pcm_source_revision += 1
	if _pcm_job: _pcm_job.cancel()
	_pcm_source = PackedByteArray()
	_pcm_key.clear()
	_pcm_snapshot = null
	_pcm_effects_dirty = true
	_pcm_source_failed = false
	_pcm_last_frame = -1


## Update the PCM clip, resolved source, effect snapshot and timeline position.
## Source changes invalidate the decoded audio; parameter edits normally affect future blocks only.
func _set_pcm_audio(audio_clip: ClipData, target_file: FileData, time_offset: float, stream_index: int, instance_index: int) -> void:
	_using_pcm = true
	clip = audio_clip
	file = target_file
	stop_frame = clip.end
	_pcm_instance_index = instance_index
	var framerate: float = project_data.framerate
	if _pcm_effects_dirty or _pcm_source_path != file.path:
		_pcm_source_path = file.path
		_pcm_source_mtime = FileAccess.get_modified_time(file.path) if FileAccess.file_exists(file.path) else 0
	var key: Array = [clip.id, clip.start, clip.begin, clip.duration, clip.speed, clip.preserve_pitch,
		file.id, file.path, time_offset, stream_index, framerate, clip.effects.fade_audio, _pcm_source_mtime]
	# Pitch is a whole-clip operation in the existing export pipeline.
	for effect: Effect in clip.effects.audio:
		if effect.is_enabled and effect.id == "pitch" and not effect.audio_processor and not effect.params.is_empty():
			key.append(effect.get_value(effect.params[0], 0))
	# A changed source key invalidates both the cached audio and any old worker results.
	if _pcm_key != key:
		_reset_pcm_stream()
		_pcm_source_revision += 1
		if _pcm_job: _pcm_job.cancel()
		_pcm_key = key
		_pcm_source = PackedByteArray()
		_pcm_source_failed = false
		_pcm_effects_dirty = true
		_pcm_last_frame = -1
		_pcm_info = { "path": file.path, "start": float(clip.begin) / framerate - time_offset,
			"duration": float(clip.duration) / framerate, "stream_index": stream_index }

	# The worker reads a private snapshot rather than the live effect resources.
	if _pcm_effects_dirty:
		_pcm_effects_dirty = false
		_pcm_snapshot = AudioClipPreviewJob.snapshot(clip)
		_pcm_peak_db = FileLogic.get_clip_peak_db(clip) if AudioClipProcessor.needs_peak(clip.effects.audio) else 0.0
		_pcm_layout = []
		for effect: Effect in clip.effects.audio:
			_pcm_layout.append([effect.get_instance_id(), effect.id, effect.is_enabled,
				effect.audio_processor.get_instance_id() if effect.audio_processor else 0])

	# Reset state on seeks, but not on ordinary consecutive playback frames.
	var frame_nr: int = EditorCore.frame_nr
	var seek_threshold: int = maxi(3, ceili(framerate * 0.15 * EditorCore.playback_speed))
	if _pcm_last_frame != -1 and (frame_nr < _pcm_last_frame or frame_nr - _pcm_last_frame > seek_threshold):
		_reset_pcm_stream()
	_pcm_last_frame = frame_nr
	_ensure_bus_effects(_get_bus_effects())
	update_effects()
	player.pitch_scale = get_pitch_scale()
	_collect_pcm_job()
	_pump_pcm_preview()


## Collect completed worker results on the main thread.
## Source revisions and stream generations prevent obsolete jobs replacing current data.
func _collect_pcm_job() -> void:
	if not _pcm_job or not _pcm_job.is_complete(): return
	_pcm_job.collect()
	if _using_pcm:
		if _pcm_job.preparing_source and _pcm_job_revision == _pcm_source_revision:
			if _pcm_job.success:
				_pcm_source = _pcm_job.audio_data
			else:
				_pcm_source_failed = true
				push_error("Couldn't prepare PCM preview source!")
		elif not _pcm_job.preparing_source and _pcm_job_revision == _pcm_generation:
			if _pcm_job.success:
				_pcm_processors = _pcm_job.processors
				_pcm_pending = _pcm_job.samples
				_pcm_pending_start = AudioClipProcessor.get_frame_byte_offset(_pcm_job.first_frame, clip.start, project_data.framerate) >> 2
				_pcm_next_frame = _pcm_job.end_frame
			else:
				_pcm_processors = {}
				_pcm_block_failed = true
				push_error("Couldn't process PCM preview blocks!")
	_pcm_job = null


## Keep a short queue of processed samples ahead of the timeline.
## Schedule at most one current job for this player; never wait for it here.
func _pump_pcm_preview() -> void:
	if not _pcm_snapshot or _pcm_source_failed: return
	if _pcm_source.is_empty():
		if not _pcm_job:
			_pcm_job = AudioClipPreviewJob.new()
			_pcm_job_revision = _pcm_source_revision
			_pcm_job.start_source(_pcm_snapshot, _pcm_info, project_data.framerate)
		return
	if not EditorCore.is_playing or _pcm_block_failed: return
	var framerate: float = project_data.framerate
	var desired_sample: int = AudioClipProcessor.get_frame_byte_offset(EditorCore.frame_nr, clip.start, framerate) >> 2
	if desired_sample < 0 or EditorCore.frame_nr >= clip.end: return

	# Start the generator only once there is audio available to play.
	if not _pcm_pending.is_empty():
		if not _pcm_playback:
			var skip: int = maxi(0, desired_sample - _pcm_pending_start)
			if skip >= _pcm_pending.size():
				# The timeline moved past this block before it was ready.
				_pcm_pending = PackedVector2Array()
				if skip > int(AudioClipProcessor.MIX_RATE * PCM_SYNC_TIME):
					_reset_pcm_stream()
			elif skip > 0:
				_pcm_pending = _pcm_pending.slice(skip)
				_pcm_pending_start += skip
			if not _pcm_pending.is_empty():
				var stream: AudioStreamGenerator = AudioStreamGenerator.new()
				stream.mix_rate_mode = AudioStreamGenerator.MIX_RATE_CUSTOM
				stream.mix_rate = AudioClipProcessor.MIX_RATE
				stream.buffer_length = 0.75
				player.stream = stream
				player.play()
				player.stream_paused = true
				_pcm_playback = player.get_stream_playback() as AudioStreamGeneratorPlayback
				if not _pcm_playback:
					_reset_pcm_stream()
					return
				_pcm_capacity = _pcm_playback.get_frames_available()
				_pcm_push_sample = _pcm_pending_start
				_last_seek_time = Time.get_ticks_msec()

		if _pcm_playback and not _pcm_pending.is_empty():
			var amount: int = mini(_pcm_playback.get_frames_available(), _pcm_pending.size())
			if amount <= 0: return
			var buffer: PackedVector2Array = _pcm_pending if amount == _pcm_pending.size() else _pcm_pending.slice(0, amount)
			if not _pcm_playback.push_buffer(buffer): return
			_pcm_push_sample += amount
			_pcm_pending_start += amount
			_pcm_pending = PackedVector2Array() if amount == _pcm_pending.size() else _pcm_pending.slice(amount)
			player.stream_paused = false

	# Estimate the consumed sample position from the number of frames left in the generator.
	var queued: int = 0
	if _pcm_playback:
		queued = maxi(0, _pcm_capacity - _pcm_playback.get_frames_available())
		var audio_sample: int = _pcm_push_sample - queued
		var tolerance: int = ceili(maxf(PCM_SYNC_TIME * maxf(EditorCore.playback_speed, 1.0), 3.0 / framerate) * AudioClipProcessor.MIX_RATE)
		if Time.get_ticks_msec() - _last_seek_time > 150 and abs(audio_sample - desired_sample) > tolerance:
			_reset_pcm_stream()
			return
	if _pcm_job or not _pcm_pending.is_empty(): return

	# Scale the target buffer by playback speed to retain a similar wall-clock duration.
	var speed: float = maxf(EditorCore.playback_speed, 0.1)
	var target_frames: int = ceili(AudioClipProcessor.MIX_RATE * PCM_BUFFER_TIME * speed)
	if _pcm_playback and queued >= mini(target_frames, _pcm_capacity): return
	if _pcm_next_frame < 0:
		_pcm_next_frame = clampi(EditorCore.frame_nr, clip.start, clip.end)
	if _pcm_next_frame >= clip.end: return

	# Keep processor instances across adjacent blocks. Reordering or enabling effects
	# starts a new chain; editing a parameter does not reset its DSP history.
	if _pcm_processor_layout != _pcm_layout:
		_pcm_processors = {}
		_pcm_processor_layout = _pcm_layout.duplicate(true)
	var block_time: float = PCM_BLOCK_TIME if _pcm_playback else PCM_BUFFER_TIME
	var block_frames: int = maxi(1, ceili(framerate * minf(block_time * speed, 0.25)))
	var end_frame: int = mini(_pcm_next_frame + block_frames, clip.end)
	_pcm_job = AudioClipPreviewJob.new()
	_pcm_job_revision = _pcm_generation
	_pcm_job.start_blocks(_pcm_snapshot, _pcm_source, framerate, _pcm_peak_db, _pcm_next_frame, end_frame, _pcm_processors)
