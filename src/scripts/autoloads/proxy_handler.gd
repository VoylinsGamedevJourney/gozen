extends Node


signal proxy_loading(file: FileData, progress: int) ## Progess is 0/100.


const PROXY_HEIGHT: int = 540


var active_generations: Array[int] = []



func _ready() -> void:
	var proxy_path: String = Settings.get_proxies_path()
	if not DirAccess.dir_exists_absolute(proxy_path) and DirAccess.make_dir_absolute(proxy_path):
		_error("Couldn't create directory at '%s'!" % proxy_path)


func request_generation(file: FileData) -> void:
	if OS.has_feature("lite") or file.type != Type.VIDEO or file.id in active_generations:
		return # Only proxies for videos possible, and avoid duplicate generation tasks.
	elif FileAccess.file_exists(file.path):
		var proxy_path: String = Settings.get_proxies_path()
		if not DirAccess.dir_exists_absolute(proxy_path) and DirAccess.make_dir_recursive_absolute(proxy_path):
			_error("Couldn't create directory at '%s'!" % proxy_path)

		# Check if already exists, if yes, we link.
		var new_path: String = proxy_path.path_join(_create_proxy_name(file.path))
		if not FileAccess.file_exists(new_path):
			active_generations.append(file.id)
			Threader.add_task( _generate_proxy_task.bind(file, new_path), _on_proxy_finished.bind(file))
		else:
			FileLogic.set_proxy_path(file, new_path)
			if Settings.get_use_proxies():
				FileLogic.reload(file)


func generate_missing_proxies() -> void:
	if not OS.has_feature("lite") and not RenderManager.is_encoding:
		for file: FileData in FileLogic.get_all_video_files():
			if file.proxy_path.is_empty() or not FileAccess.file_exists(file.proxy_path):
				request_generation(file)


func find_existing_proxy(file_path: String) -> String:
	var proxies_dir: String = Settings.get_proxies_path()
	if DirAccess.dir_exists_absolute(proxies_dir):
		var expected_suffix: String = "_" + file_path.get_file().get_basename() + "_proxy.mp4"
		var directory: DirAccess = DirAccess.open(proxies_dir)
		directory.list_dir_begin()

		var file_name: String = directory.get_next()
		while file_name != "":
			if file_name.ends_with(expected_suffix):
				return proxies_dir.path_join(file_name)
			file_name = directory.get_next()
	return ""


func delete_proxy(file: FileData) -> void:
	if not file.proxy_path.is_empty():
		if DirAccess.remove_absolute(file.proxy_path):
			_error("Couldn't remove directory at '%s'!" % file.proxy_path)
		FileLogic.set_proxy_path(file, "")


#--- Helper functions ---

func _generate_proxy_task(file: FileData, output_path: String) -> void:
	var video: Video = Video.new()
	var encoder: Encoder = Encoder.new()
	var tmp_path: String = output_path + "_tmp"
	if video.open(ProjectSettings.globalize_path(file.path)):
		return _error("Failed to open source!")

	var original_resolution: Vector2i = video.get_resolution()
	var scale: float = float(PROXY_HEIGHT) / float(original_resolution.y)
	var target_resolution: Vector2i = Vector2i(int(original_resolution.x * scale), PROXY_HEIGHT)
	if target_resolution.x % 2 != 0:
		target_resolution.x += 1 # Width needs to be equal.

	# Encoder setup.
	encoder.set_file_path(ProjectSettings.globalize_path(tmp_path))
	encoder.set_resolution(target_resolution)
	encoder.set_framerate(video.get_framerate())
	encoder.set_audio_codec_id(Encoder.AudioCodec.A_NONE) # Only visual is needed.
	encoder.set_video_codec_id(Encoder.VideoCodec.V_H264)
	encoder.set_h264_preset(Encoder.H264Presets.H264_PRESET_ULTRAFAST)
	encoder.set_crf(32)
	if not encoder.open(true):
		_error("Failed to open encoder!")
		return video.close()

	# RGBA to YUV stuff.
	var rendering_device: RenderingDevice = RenderingServer.create_local_rendering_device()
	var shader_file: RDShaderFile = load("uid://de0r3l6ipvr0y")
	var rd_yuv_shader: RID = rendering_device.shader_create_from_spirv(shader_file.get_spirv())
	var rd_yuv_pipeline: RID = rendering_device.compute_pipeline_create(rd_yuv_shader)

	var format_in: RDTextureFormat = RDTextureFormat.new()
	format_in.width = target_resolution.x
	format_in.height = target_resolution.y
	format_in.format = RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM
	format_in.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	var input_tex: RID = rendering_device.texture_create(format_in, RDTextureView.new())

	var format_out: RDTextureFormat = RDTextureFormat.new()
	format_out.width = target_resolution.x
	format_out.height = int(target_resolution.y * 1.5)
	format_out.format = RenderingDevice.DATA_FORMAT_R8_UNORM
	format_out.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	var yuv_output_tex: RID = rendering_device.texture_create(format_out, RDTextureView.new())

	# BT709 limited matrix. (This should be equal to the RenderManager's matrix).
	var bt709_rgb_to_yuv: PackedFloat32Array = PackedFloat32Array([
			0.182586, -0.100642,  0.439216, 0.0,
			0.614231, -0.338574, -0.398942, 0.0,
			0.062007,  0.439216, -0.040276, 0.0,
			0.062745,  0.500000,  0.500000, 1.0 ])
	var yuv_sampler: RID = rendering_device.sampler_create(RDSamplerState.new())
	var params_bytes: PackedByteArray = PackedByteArray()
	if params_bytes.resize(80):
		_error("Couldn't resize params_bytes!")
	for index: int in 16:
		params_bytes.encode_float(index * 4, bt709_rgb_to_yuv[index])
	params_bytes.encode_s32(64, target_resolution.x)
	params_bytes.encode_s32(68, target_resolution.y)
	var yuv_params_buffer: RID = rendering_device.uniform_buffer_create(params_bytes.size(), params_bytes)

	var uniform_input: RDUniform = RDUniform.new()
	uniform_input.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform_input.binding = 0
	uniform_input.add_id(yuv_sampler)
	uniform_input.add_id(input_tex)

	var uniform_output: RDUniform = RDUniform.new()
	uniform_output.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform_output.binding = 1
	uniform_output.add_id(yuv_output_tex)

	var uniform_params: RDUniform = RDUniform.new()
	uniform_params.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
	uniform_params.binding = 2
	uniform_params.add_id(yuv_params_buffer)

	# Encoding of the proxy.
	var uniform_set: RID = rendering_device.uniform_set_create([uniform_input, uniform_output, uniform_params], rd_yuv_shader, 0)
	var total_frames: float = float(video.get_frame_count())
	var loaded_amount: int = 0
	video.seek_frame(0)

	for i: int in video.get_frame_count():
		var image: Image = video.generate_thumbnail_at_current_frame() # RGBA Image
		if image:
			image.resize(target_resolution.x, target_resolution.y, Image.INTERPOLATE_BILINEAR)
			if rendering_device.texture_update(input_tex, 0, image.get_data()):
				_error("Couldn't update texture for rendering device!")

			var compute_list: int = rendering_device.compute_list_begin()
			rendering_device.compute_list_bind_compute_pipeline(compute_list, rd_yuv_pipeline)
			rendering_device.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
			rendering_device.compute_list_dispatch(compute_list, ceili(target_resolution.x / 8.0), ceili(target_resolution.y / 8.0), 1)
			rendering_device.compute_list_end()
			rendering_device.submit()
			rendering_device.sync()
			var yuv_data: PackedByteArray = rendering_device.texture_get_data(yuv_output_tex, 0)
			if not encoder.send_frame(yuv_data):
				_error("Couldn't send yuv_data frame to encoder!")
				break

		# We skip decoding since generate_thumbnail_at_frame handles that.
		if not video.next_frame(true): break
		loaded_amount += 1
		proxy_loading.emit.call_deferred(file, int((loaded_amount / total_frames) * 100.0))
	proxy_loading.emit.call_deferred(file, 100)
	encoder.close()
	video.close()

	# Cleanup RD Resources.
	rendering_device.free_rid(uniform_set)
	rendering_device.free_rid(rd_yuv_pipeline)
	rendering_device.free_rid(rd_yuv_shader)
	rendering_device.free_rid(input_tex)
	rendering_device.free_rid(yuv_output_tex)
	rendering_device.free_rid(yuv_sampler)
	rendering_device.free_rid(yuv_params_buffer)
	rendering_device.free()

	if FileAccess.file_exists(tmp_path):
		DirAccess.rename_absolute(tmp_path, output_path)
		FileLogic.set_proxy_path(file, output_path)
	FFmpeg.free_memory()


func _create_proxy_name(file_path: String) -> String:
	return  "%s_%s_proxy.mp4" % [FileAccess.get_md5(file_path).left(6), file_path.get_file().get_basename()]


func _on_proxy_finished(file: FileData) -> void:
	active_generations.erase(file.id)
	if not FileLogic.has(file.id): return
	if Settings.get_use_proxies():
		FileLogic.reload(file)
	FileLogic.nickname_changed.emit(file) # To update the name.


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
