class_name AudioWaveHandler
extends RefCounted


const MAX_16_BIT_VALUE: float = 32767.0 ## 16-bit signed audio range.
const CHUNK_DURATION_SECONDS: float = 10.0
const SAMPLE_STEP: int = 15


var wave_folder: String = OS.get_cache_dir().path_join("gozen").path_join("waves")

var _audio_wave: Dictionary[int, Dictionary]
var _files: Dictionary[int, FileData]
var _file_data: Dictionary[int, Variant]
var _mutex: Mutex

var _on_wave_loading_callback: Callable
var _on_wave_ready_callback: Callable



func _init(wave: Dictionary[int, Dictionary], files: Dictionary[int, FileData], file_data: Dictionary[int, Variant], mutex: Mutex, loading_callback: Callable, ready_callback: Callable) -> void:
	_audio_wave = wave
	_files = files
	_file_data = file_data
	_mutex = mutex
	_on_wave_loading_callback = loading_callback
	_on_wave_ready_callback = ready_callback


func get_wave(file_id: int, stream_index: int = -1) -> Dictionary:
	_mutex.lock()
	var wave_streams: Dictionary = _audio_wave.get(file_id, {}) as Dictionary
	var wave_dict: Dictionary = {}
	if wave_streams.has(stream_index):
		wave_dict = wave_streams[stream_index] as Dictionary
	elif stream_index == -1 and not wave_streams.is_empty():
		wave_dict = wave_streams.get(-1, wave_streams.values()[0]) as Dictionary
	_mutex.unlock()
	return wave_dict


func has_waves_for_streams(file_data: FileData) -> bool:
	_mutex.lock()
	var wave_streams: Dictionary = _audio_wave.get(file_data.id, {}) as Dictionary
	var has_waves: bool = not wave_streams.is_empty()
	if has_waves:
		for stream_index: int in file_data.audio_streams:
			if not wave_streams.has(stream_index) or (wave_streams[stream_index] as Dictionary).is_empty():
				has_waves = false
				break
	_mutex.unlock()
	return has_waves


func is_wave_empty(file_id: int) -> bool:
	_mutex.lock()
	var is_empty: bool = _audio_wave.has(file_id) and (_audio_wave[file_id] as Dictionary).is_empty()
	_mutex.unlock()
	return is_empty


func set_wave_stream(file_id: int, stream_index: int, wave_data: Dictionary) -> bool:
	_mutex.lock()
	var file_exists: bool = _files.has(file_id)
	if file_exists:
		if not _audio_wave.has(file_id):
			_audio_wave[file_id] = {}
		_audio_wave[file_id][stream_index] = wave_data
	_mutex.unlock()
	return file_exists


func clear_wave(file_id: int) -> void:
	_mutex.lock()
	_audio_wave.erase(file_id)
	_mutex.unlock()


func request_wave_generation(file_data: FileData) -> void:
	Threader.add_task(create_wave.bind(file_data), _on_wave_ready_callback.bind(file_data))


func create_wave(file_data: FileData) -> void:
	var streams_to_process: Array[int] = [-1]
	if not file_data.audio_streams.is_empty():
		streams_to_process.assign(file_data.audio_streams)

	var total_streams: int = streams_to_process.size()
	for stream_position: int in total_streams:
		_create_wave_for_stream(file_data, streams_to_process[stream_position], stream_position, total_streams)

	_on_wave_loading_callback.call_deferred(file_data, 100)
	_on_wave_ready_callback.call_deferred(file_data)


func get_clip_peak_db(clip_data: ClipData) -> float:
	var file_id: int = clip_data.file
	var time_offset: float = 0.0
	var audio_stream_index: int = clip_data.effects.audio_stream_index

	if clip_data.effects.ato_active and clip_data.effects.ato_file != -1:
		file_id = clip_data.effects.ato_file
		time_offset = clip_data.effects.ato_offset
		audio_stream_index = -1
	else:
		var target_file: FileData = _files.get(file_id) as FileData
		if target_file and target_file.ato_active and target_file.ato_file != -1:
			file_id = target_file.ato_file
			time_offset = target_file.ato_offset
			audio_stream_index = -1

	var state_hash: int = hash([clip_data.begin, clip_data.duration, clip_data.speed, file_id, time_offset, audio_stream_index])
	if clip_data.has_meta("peak_hash") and (clip_data.get_meta("peak_hash") as int) == state_hash:
		return clip_data.get_meta("peak_db") as float

	var wave_dict: Dictionary = get_wave(file_id, audio_stream_index)
	if wave_dict.is_empty():
		return 0.0 # Default if wave not ready yet.

	var wave_lod_1: PackedFloat32Array = wave_dict.get(1, PackedFloat32Array()) as PackedFloat32Array
	if wave_lod_1.is_empty():
		return 0.0

	var wave_begin: int = int(clip_data.begin - int(time_offset * Project.data.framerate))
	var wave_end: int = wave_begin + int(clip_data.duration * clip_data.speed)
	wave_begin = clampi(wave_begin, 0, wave_lod_1.size() - 1)
	wave_end = clampi(wave_end, 0, wave_lod_1.size())

	var max_amplitude: float = 0.0
	for sample_index: int in range(wave_begin, wave_end):
		if wave_lod_1[sample_index] > max_amplitude:
			max_amplitude = wave_lod_1[sample_index]

	var peak_db: float = linear_to_db(max_amplitude) if max_amplitude > 0.0001 else -60.0
	clip_data.set_meta("peak_hash", state_hash)
	clip_data.set_meta("peak_db", peak_db)
	return peak_db


func generate_audio_thumb(file_data: FileData) -> Image:
	var wave_dict: Dictionary = get_wave(file_data.id, -1)
	if wave_dict.is_empty():
		return null # Up to the file panel to try and fetch later.

	var wave_lod_4: PackedFloat32Array = wave_dict.get(4, PackedFloat32Array()) as PackedFloat32Array
	var thumb_size: Vector2i = Vector2i(854, 480)
	var thumb_image: Image = Image.create_empty(thumb_size.x, thumb_size.y, false, Image.FORMAT_RGB8)

	var data_size: int = wave_lod_4.size()
	var data_per_pixel: float = float(data_size) / thumb_size.x
	var center_y: int = int(float(thumb_size.y) / 2.0)
	var amplitude_scale: int = int(float(thumb_size.y) / 2.0 * 0.9)

	thumb_image.fill(Color.DIM_GRAY)
	for pixel_x: int in thumb_size.x:
		var start_index: int = floori(pixel_x * data_per_pixel)
		var end_index: int = mini(ceili((pixel_x + 1) * data_per_pixel), data_size)
		if start_index >= end_index:
			continue

		var max_amplitude: float = 0.0
		for wave_index: int in range(start_index, end_index):
			max_amplitude = maxf(max_amplitude, wave_lod_4[wave_index])

		var half_height: int = floori(max_amplitude * amplitude_scale)
		var top_y: int = clampi(center_y - half_height, 0, thumb_size.y - 1)
		var bottom_y: int = clampi(center_y + half_height, 0, thumb_size.y - 1)
		for pixel_y: int in range(top_y, bottom_y + 1):
			thumb_image.set_pixel(pixel_x, pixel_y, Color.GHOST_WHITE)
	for pixel_x: int in thumb_size.x:
		thumb_image.set_pixel(pixel_x, center_y, Color.GRAY)
	return thumb_image


func _create_wave_for_stream(file_data: FileData, stream_index: int, stream_position: int, total_streams: int) -> void:
	if not DirAccess.dir_exists_absolute(wave_folder) and DirAccess.make_dir_recursive_absolute(wave_folder):
		_error("Couldn't create folder '%s'!" % wave_folder)

	var cache_path: String = wave_folder.path_join(
			"%s_%d_%s_%d.wave" % [file_data.path.md5_text(), file_data.modified_time, str(Project.data.framerate), stream_index])
	if FileAccess.file_exists(cache_path):
		var cached_file: FileAccess = FileAccess.open(cache_path, FileAccess.READ)
		if cached_file and cached_file.get_length() > 0:
			var loaded_wave: Variant = cached_file.get_var()
			cached_file.close()
			if typeof(loaded_wave) == TYPE_DICTIONARY:
				set_wave_stream(file_data.id, stream_index, loaded_wave as Dictionary)
				_on_wave_ready_callback.call_deferred(file_data)
				return

	_mutex.lock()
	var stream_length: float = 0.0
	var raw_media_data: Variant = _file_data.get(file_data.id)
	_mutex.unlock()

	if raw_media_data != null:
		if raw_media_data is Video:
			var audio_stream: AudioStream = (raw_media_data as Video).get_audio()
			if audio_stream != null:
				stream_length = audio_stream.get_length()
		elif raw_media_data is AudioStream:
			stream_length = (raw_media_data as AudioStream).get_length()

	if stream_length <= 0.0:
		stream_length = float(file_data.duration) / Project.data.framerate

	var frames_per_block: float = RenderManager.MIX_RATE / Project.data.framerate
	var total_blocks: int = ceili(stream_length * Project.data.framerate)

	var local_wave_1: PackedFloat32Array = PackedFloat32Array()
	var local_wave_4: PackedFloat32Array = PackedFloat32Array()
	var local_wave_16: PackedFloat32Array = PackedFloat32Array()
	if local_wave_1.resize(total_blocks) or local_wave_4.resize(ceili(total_blocks / 4.0)) or local_wave_16.resize(ceili(total_blocks / 16.0)):
		_error("Couldn't resize local wave arrays!")

	if not FileAccess.file_exists(file_data.path):
		return
	var audio_reader: Audio = Audio.new()
	if audio_reader.open(file_data.path, stream_index):
		return

	var current_time: float = 0.0
	var block_index: int = 0
	var bytes_per_stereo_frame: float = 4.0 # 16-bit * stereo.

	while current_time < stream_length:
		var chunk_audio_data: PackedByteArray = audio_reader.get_audio_data_chunk(current_time, CHUNK_DURATION_SECONDS)
		if chunk_audio_data.is_empty():
			break

		var chunk_total_frames: int = int(chunk_audio_data.size() / bytes_per_stereo_frame)
		var chunk_blocks: int = ceili(float(chunk_total_frames) / frames_per_block)

		for chunk_block_index: int in chunk_blocks:
			if block_index >= total_blocks:
				break

			var max_abs_amplitude: float = 0.0
			var start_frame: int = floori(chunk_block_index * frames_per_block)
			var end_frame: int = mini(floori((chunk_block_index + 1) * frames_per_block), chunk_total_frames)

			for frame_index: int in range(start_frame, end_frame, SAMPLE_STEP):
				var byte_offset: int = int(frame_index * bytes_per_stereo_frame)
				if byte_offset + 3 >= chunk_audio_data.size():
					break

				var left_sample: int = chunk_audio_data.decode_s16(byte_offset)
				var right_sample: int = chunk_audio_data.decode_s16(byte_offset + 2)
				var frame_max_amplitude: float = maxf(absf(float(left_sample)), absf(float(right_sample)))
				if frame_max_amplitude > max_abs_amplitude:
					max_abs_amplitude = frame_max_amplitude

			var normalized: float = clampf(max_abs_amplitude / MAX_16_BIT_VALUE, 0.0, 1.0)
			local_wave_1[block_index] = normalized

			var lod_4_index: int = int(block_index / 4.0)
			if lod_4_index < local_wave_4.size() and normalized > local_wave_4[lod_4_index]:
				local_wave_4[lod_4_index] = normalized

			var lod_16_index: int = int(block_index / 16.0)
			if lod_16_index < local_wave_16.size() and normalized > local_wave_16[lod_16_index]:
				local_wave_16[lod_16_index] = normalized
			block_index += 1

		var base_progress: float = float(stream_position) / float(total_streams)
		var stream_progress: float = (current_time / stream_length) / float(total_streams)
		var total_progress: int = int((base_progress + stream_progress) * 100.0)

		var chunk_snapshot: Dictionary = {
				1: local_wave_1.duplicate(),
				4: local_wave_4.duplicate(),
				16: local_wave_16.duplicate()}
		if not set_wave_stream(file_data.id, stream_index, chunk_snapshot):
			audio_reader.close()
			return

		_on_wave_ready_callback.call_deferred(file_data)
		_on_wave_loading_callback.call_deferred(file_data, total_progress)
		current_time += CHUNK_DURATION_SECONDS
	var final_wave_data: Dictionary = { 1: local_wave_1, 4: local_wave_4, 16: local_wave_16 }
	if set_wave_stream(file_data.id, stream_index, final_wave_data):
		var save_file: FileAccess = FileAccess.open(cache_path, FileAccess.WRITE)
		if not save_file or not save_file.store_var(final_wave_data) or save_file.get_error():
			_error("Couldn't save wave file for file '%s'!" % file_data.path)
		if save_file:
			save_file.close()
	audio_reader.close()


#--- Print logic ---

func _error(...args: Array) -> void: push_error(Format.ERROR % ["AudioWaveHandler", " ".join(args)])
