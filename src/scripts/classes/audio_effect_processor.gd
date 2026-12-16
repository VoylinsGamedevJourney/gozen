## Base resource for module-defined PCM effects.
## Playback and export use separate instances of this resource for their DSP state.
class_name AudioEffectProcessor
extends Resource


## Called once for each effect instance when a clip enters the PCM pipeline.
## Also called for new processor chains after a seek or a change in effect layout.
## Reset any history here; do not store mutable DSP state in static variables.
func initialize(_sample_rate: int) -> void:
	pass


## Process one block of stereo PCM in place. The frame count must not change.
## Left and right contain normalized float samples at the given sample rate.
## Params holds the effect parameter values evaluated for the current video frame.
## This runs on a worker thread or the export thread; do not access live editor state.
func process_samples(_left: PackedFloat32Array, _right: PackedFloat32Array, _sample_rate: int, _params: Dictionary[String, Variant]) -> void:
	pass


## Convert GoZen's interleaved signed 16-bit PCM to floating point and back.
## The default implementation calls process_samples() once and keeps the input byte count.
## Invalid buffers, allocation failures and non-finite output return the original audio.
func process_pcm(audio_data: PackedByteArray, sample_rate: int, params: Dictionary[String, Variant]) -> PackedByteArray:
	if audio_data.is_empty():
		return audio_data
	if sample_rate <= 0 or audio_data.size() % 4 != 0:
		push_error("Invalid audio effect PCM block!")
		return audio_data

	# Each stereo frame contains two signed 16-bit samples (4 bytes total).
	var frame_count: int = audio_data.size() >> 2
	var left: PackedFloat32Array = []
	var right: PackedFloat32Array = []
	if left.resize(frame_count) != OK or right.resize(frame_count) != OK:
		push_error("Couldn't allocate audio effect PCM block!")
		return audio_data
	for i: int in frame_count:
		var offset: int = i * 4
		left[i] = float(audio_data.decode_s16(offset)) / 32768.0
		right[i] = float(audio_data.decode_s16(offset + 2)) / 32768.0

	# The processor may keep filter/delay history, but must not change the duration.
	process_samples(left, right, sample_rate, params)
	if left.size() != frame_count or right.size() != frame_count:
		push_error("Audio effects must preserve the PCM frame count!")
		return audio_data

	# Convert back to the original PCM format, clipping to the signed 16-bit range.
	var output: PackedByteArray = []
	if output.resize(audio_data.size()) != OK:
		push_error("Couldn't allocate processed audio block!")
		return audio_data
	for i: int in frame_count:
		if !is_finite(left[i]) or !is_finite(right[i]):
			push_error("Audio effect returned a non-finite sample!")
			return audio_data
		var offset: int = i * 4
		output.encode_s16(offset, clampi(roundi(clampf(left[i], -1.0, 1.0) * 32768.0), -32768, 32767))
		output.encode_s16(offset + 2, clampi(roundi(clampf(right[i], -1.0, 1.0) * 32768.0), -32768, 32767))
	return output
