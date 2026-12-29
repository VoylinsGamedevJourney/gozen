## Shared clip preparation and per-frame audio processing for preview and export.
class_name AudioClipProcessor
extends RefCounted


## The sample rate and PCM layout must match the native Audio decoder.
const MIX_RATE: float = 44100.0
## Built-in effects handled by the shared PCM path (pitch is prepared separately).
const EXPORT_EFFECTS: Array[String] = ["volume", "normalize", "pan", "pitch", "channel_swap", "stereo_to_mono", "retro_filter"]



## True when an effect has a custom processor or is handled by the shared PCM path.
static func supports_effect(effect: Effect) -> bool:
	return effect.audio_processor != null or effect.id in EXPORT_EFFECTS


## Only enabled custom processors opt a clip into PCM preview playback.
static func has_processor(effects: Array[Effect]) -> bool:
	for effect: Effect in effects:
		if effect.is_enabled and effect.audio_processor:
			return true
	return false


## Whether the built-in Normalize effect requires a clip peak lookup.
static func needs_peak(effects: Array[Effect]) -> bool:
	for effect: Effect in effects:
		if effect.is_enabled and effect.id == "normalize" and not effect.audio_processor:
			return true
	return false


## Byte offset relative to the clip, using absolute timeline sample boundaries.
## Rounding absolute boundaries avoids drift at fractional samples per video frame.
static func get_frame_byte_offset(frame_nr: int, clip_start: int, framerate: float) -> int:
	var frame_sample: int = int((float(frame_nr) / framerate) * MIX_RATE)
	var clip_sample: int = int((float(clip_start) / framerate) * MIX_RATE)
	return (frame_sample - clip_sample) * 4


#--- Shared preview and export processing ---

## Decode and prepare the full source clip using the existing speed, pitch and fade logic.
## Info contains the resolved path, stream index, start time and duration in seconds.
## The result is 44.1 kHz signed 16-bit stereo PCM aligned to the timeline.
## Custom per-frame effects are applied later so parameter edits can reuse this source.
static func prepare_audio(clip: ClipData, info: Dictionary, framerate: float) -> PackedByteArray:
	var clip_global_start: int = int((float(clip.start) / framerate) * MIX_RATE)
	var clip_global_end: int = int((float(clip.end) / framerate) * MIX_RATE)
	var expected_bytes: int = (clip_global_end - clip_global_start) * 4

	# Get full audio for clip.
	var file_path: String = info.path as String
	if file_path.is_empty() or not FileAccess.file_exists(file_path):
		var silent_audio: PackedByteArray = []
		if silent_audio.resize(expected_bytes):
			push_error("Couldn't resize silent_audio array!")
		return silent_audio
	var fetch_duration: float = info.duration * clip.speed
	var audio_data: PackedByteArray = Audio.get_audio_data(file_path, info.stream_index as int, info.start as float, fetch_duration)
	if not is_equal_approx(clip.speed, 1.0):
		audio_data = Audio.change_speed(audio_data, clip.speed)
		if clip.preserve_pitch:
			audio_data = Audio.apply_pitch(audio_data, clampf(1.0 / clip.speed, 0.01, 16.0))

	# Apply static effects.
	for effect: Effect in clip.effects.audio:
		if not effect.is_enabled: continue
		if effect.id == "pitch" and not effect.audio_processor and not effect.params.is_empty():
			var pitch_scale: float = effect.get_value(effect.params[0], 0)
			if not is_equal_approx(pitch_scale, 1.0):
				audio_data = Audio.apply_pitch(audio_data, pitch_scale)

	if audio_data.size() < expected_bytes:
		var padding: int = expected_bytes - audio_data.size()
		var zeros: PackedByteArray = []
		if zeros.resize(padding):
			push_error("Couldn't resize zeros array!")
		audio_data.append_array(zeros)
	elif audio_data.size() > expected_bytes:
		audio_data = audio_data.slice(0, expected_bytes)

	# Apply effects like fade, ...
	var fade_in: int = clip.effects.fade_audio.x
	var fade_out: int = clip.effects.fade_audio.y
	if fade_in > 0 or fade_out > 0:
		var total_samples: int = int(expected_bytes / 4.0)
		var fade_in_samples: int = int((float(fade_in) / framerate) * MIX_RATE)
		var fade_out_samples: int = int((float(fade_out) / framerate) * MIX_RATE)
		audio_data = Audio.apply_fade(audio_data, fade_in_samples, fade_out_samples, 0, total_samples)
	return audio_data


## Process one video frame using clip-relative keyframes and the supplied peak level.
## Audio processors is the caller-owned state dictionary, keyed by effect slot.
## Reuse it for successive frames of this clip; never share it across independent clips.
## The result must have the same byte count as the input.
static func process_frame(frame_audio: PackedByteArray, clip: ClipData, frame_nr: int, framerate: float, audio_processors: Dictionary, peak_db: float) -> PackedByteArray:
	# Apply per-frame effects.
	for i: int in clip.effects.audio.size():
		var effect: Effect = clip.effects.audio[i]
		if not effect.is_enabled: continue

		# Custom processors take precedence over the built-in handler for this effect.
		if effect.audio_processor:
			# Create a private DSP instance for this slot on its first enabled frame.
			if not audio_processors.has(i):
				var instance: AudioEffectProcessor = effect.audio_processor.duplicate(true) as AudioEffectProcessor
				audio_processors[i] = instance
				if instance:
					instance.initialize(int(MIX_RATE))
				else:
					push_error("Couldn't initialize audio processor for effect '%s'!" % effect.id)
			var processor: AudioEffectProcessor = audio_processors[i] as AudioEffectProcessor
			if processor:
				# Use GoZen's interpolation for both preview and export.
				var params: Dictionary[String, Variant] = {}
				for effect_param: EffectParam in effect.params:
					params[effect_param.id] = effect.get_value(effect_param, frame_nr - clip.start)
				var processed: PackedByteArray = processor.process_pcm(frame_audio, int(MIX_RATE), params)
				if processed.size() == frame_audio.size():
					frame_audio = processed
				else:
					push_error("Audio effects must preserve the PCM frame count!")
			continue

		var volume_db: float = 0.0
		var apply: bool = false

		if effect.id == "volume":
			var offset_in_clip_frames: int = frame_nr - clip.start
			volume_db = effect.get_value(effect.params[0], offset_in_clip_frames)
			apply = true
		elif effect.id == "normalize":
			var offset_in_clip_frames: int = frame_nr - clip.start
			var target_db: float = effect.get_value(effect.params[0], offset_in_clip_frames)
			volume_db = target_db - peak_db
			apply = true
		elif effect.id == "pan":
			var offset_in_clip_frames: int = frame_nr - clip.start
			var pan_val: float = effect.get_value(effect.params[0], offset_in_clip_frames)
			if not is_equal_approx(pan_val, 0.0):
				frame_audio = Audio.apply_pan(frame_audio, pan_val)
		elif effect.id == "channel_swap":
			var offset_in_clip_frames: int = frame_nr - clip.start
			var swap_active: bool = effect.get_value(effect.params[0], offset_in_clip_frames)
			if swap_active:
				frame_audio = Audio.apply_channel_swap(frame_audio)
		elif effect.id == "stereo_to_mono":
			var offset_in_clip_frames: int = frame_nr - clip.start
			var mono_active: bool = effect.get_value(effect.params[0], offset_in_clip_frames)
			if mono_active:
				frame_audio = Audio.apply_stereo_to_mono(frame_audio)
		elif effect.id == "retro_filter":
			var offset_in_clip_frames: int = frame_nr - clip.start
			var depth: int = effect.get_value(effect.params[0], offset_in_clip_frames) as int
			if depth < 16:
				frame_audio = Audio.apply_retro_filter(frame_audio, depth)

		if apply:
			var volume_linear: float = db_to_linear(volume_db)
			if not is_equal_approx(volume_linear, 1.0):
				var frame_volumes: PackedFloat32Array = PackedFloat32Array([volume_linear])
				frame_audio = Audio.apply_dynamic_volume(frame_audio, frame_volumes, MIX_RATE, framerate)
	return frame_audio
