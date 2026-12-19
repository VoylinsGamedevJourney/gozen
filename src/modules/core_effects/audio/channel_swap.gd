class_name AudioEffectChannelSwap
extends AudioEffectProcessor


func process_pcm(audio_data: PackedByteArray, sample_rate: int, params: Dictionary[String, Variant]) -> PackedByteArray:
	if audio_data.is_empty():
		return audio_data
	if sample_rate <= 0 or audio_data.size() % 4 != 0:
		push_error("Invalid audio effect PCM block!")
		return audio_data

	var is_channel_swap_active: bool = params.get("active", true) as bool
	if is_channel_swap_active:
		return Audio.apply_channel_swap(audio_data)
	return audio_data
