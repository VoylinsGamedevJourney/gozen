extends Node


signal update_encoder_status(status: Status)


enum Status { ## The progress amounts.
	ERROR_OPEN = -1,
	ERROR_AUDIO = -2,
	ERROR_CANCELED = -3,
	ERROR_VIDEO = -4,
	SETUP = 0,
	COMPILING_AUDIO = 3,
	SENDING_AUDIO = 4,
	SENDING_FRAMES = 5,
	FRAMES_SEND = 6,
	LAST_FRAMES = 99,
	FINISHED = 100,
}


const RENDER_PROFILE_YOUTUBE: String = "uid://bp6oahvgcklvc"
const RENDER_PROFILE_YOUTUBE_HQ: String = "uid://f5ffyfe5gb5b"
const RENDER_PROFILE_AV1: String = "uid://du35gfskoijp"
const RENDER_PROFILE_VP9: String = "uid://b8lmmvi0gnujr"
const RENDER_PROFILE_VP8: String = "uid://drlbs008bf7so"

const MIX_RATE: float = 44100.0
const AUDIO_MIN: int = -32768
const AUDIO_MAX: int = 32767


var project_data: ProjectData
var encoder: Encoder
var viewport: ViewportTexture

var is_encoding: bool = false
var cancel_encoding: bool = false
var start_time: int = 0
var encoding_time: int = 0

var current_render_resolution: Vector2i
var current_render_path: String

var buffer_size: int = 5
var frame_queue: Array[Dictionary] = []
var thread: Thread

var rendering_device: RenderingDevice
var yuv_shader: RID
var yuv_pipeline: RID
var yuv_output_tex: RID
var yuv_sampler: RID
var yuv_params_buffer: RID
var yuv_input_texture: RID

var proxies_used: bool
var original_vsync_mode: DisplayServer.VSyncMode = DisplayServer.VSYNC_ENABLED
var original_video_frame_cache_size: int = 30

var stop_encoding: bool = false
var encoding_error: Status = Status.SETUP

var progress_overlay: ProgressOverlay = null
var progress_frame_increase: float = 0.0
var current_progress: float = 0.0
var last_displayed_progress: int = -1
var status_indicator_id: int



func _ready() -> void:
	Project.project_ready.connect(func() -> void: project_data = Project.data)
	update_encoder_status.connect(_on_update_encoder_status)


#--- Render logic ---

func get_all_profile_names() -> Array[String]:
	var names: Array[String] = []
	var defaults: Array[String] = [
		RENDER_PROFILE_YOUTUBE,
		RENDER_PROFILE_YOUTUBE_HQ,
		RENDER_PROFILE_AV1,
		RENDER_PROFILE_VP9,
		RENDER_PROFILE_VP8,
	]
	for path: String in defaults:
		var profile: RenderProfile = load(path)
		if profile:
			names.append(profile.profile_name)

	var user_path: String = Utils.get_config_dir().path_join("profiles/render")
	if DirAccess.dir_exists_absolute(user_path):
		for file_name: String in DirAccess.get_files_at(user_path):
			file_name = file_name.trim_suffix(".remap")
			if not file_name.ends_with(".tres") and not file_name.ends_with(".res"): continue
			var profile: RenderProfile = load(user_path.path_join(file_name))
			if profile:
				names.append(profile.profile_name)
	return names


func get_render_profile(profile_name: String) -> RenderProfile:
	var defaults: Array[String] = [
		RENDER_PROFILE_YOUTUBE,
		RENDER_PROFILE_YOUTUBE_HQ,
		RENDER_PROFILE_AV1,
		RENDER_PROFILE_VP9,
		RENDER_PROFILE_VP8,
	]
	for path: String in defaults:
		var profile: RenderProfile = load(path)
		if profile and profile.profile_name == profile_name:
			return profile

	var user_path: String = Utils.get_config_dir().path_join("profiles/render")
	if DirAccess.dir_exists_absolute(user_path):
		for file_name: String in DirAccess.get_files_at(user_path):
			file_name = file_name.trim_suffix(".remap")
			if not file_name.ends_with(".tres") and not file_name.ends_with(".res"): continue
			var profile: RenderProfile = load(user_path.path_join(file_name))
			if profile and profile.profile_name == profile_name:
				return profile
	return null


func start_cli_render(export_path: String, profile_name: String, video_only: bool = false, audio_only: bool = false, draft: bool = false) -> void:
	current_render_path = export_path
	if profile_name.is_empty():
		profile_name = Settings.get_default_render_profile()

	var profile: RenderProfile = get_render_profile(profile_name)
	if not profile:
		profile = get_render_profile("YouTube")
		_error("Profile '%s' not found, falling back to 'YouTube'." % profile_name)

	if video_only:
		profile.audio_codec = Encoder.AudioCodec.A_NONE
	if audio_only:
		profile.video_codec = Encoder.VideoCodec.V_NONE

	var extension: String
	if audio_only:
		extension = Utils.get_audio_extension(profile.audio_codec)
	else:
		extension = Utils.get_video_extension(profile.video_codec)

	if export_path.is_empty():
		export_path = Project.get_project_path().get_basename() + extension
	elif export_path.get_extension().to_lower() != extension.replace(".", ""):
		export_path = export_path.get_basename() + extension

	var start_frame: int = 0
	var end_frame: int = Project.data.timeline_end
	if Project.data.use_render_region:
		start_frame = Project.data.render_region.x
		end_frame = Project.data.render_region.y
		if start_frame > end_frame:
			_error("Render region start frame cannot be after the end frame.")
			return

	await start_render(export_path, profile, OS.get_processor_count() - 1, start_frame, end_frame, draft)


func start_render(export_path: String, profile: RenderProfile, threads: int, start_frame: int = 0, end_frame: int = -1, draft: bool = false) -> void:
	current_render_path = export_path
	if end_frame == -1:
		end_frame = project_data.timeline_end

	var render_resolution: Vector2i = project_data.resolution
	if draft:
		var target_height: int = 480
		var aspect: float = float(render_resolution.x) / float(render_resolution.y)
		render_resolution = Vector2i(int(target_height * aspect), target_height)
		_debug("Draft mode enabled. Scaling to ", render_resolution)

	if render_resolution.x % 2 != 0:
		render_resolution.x += 1
	if render_resolution.y % 2 != 0:
		render_resolution.y += 1

	current_render_resolution = render_resolution

	_header("Rendering process started")
	_info("Path", export_path)
	_info("Resolution", render_resolution)
	_info("Framerate", project_data.framerate)
	_info("Video codec", profile.video_codec)
	_info("CRF", profile.crf)
	_info("GOP", profile.gop)
	_info("B-frames", profile.b_frames)
	if profile.video_codec == Encoder.VideoCodec.V_H264:
		_info("h264 preset", profile.h264_preset)
	_info("Audio codec", profile.audio_codec)
	_info("Audio channels", profile.audio_channels)
	if profile.audio_codec not in [Encoder.AudioCodec.A_NONE, Encoder.AudioCodec.A_PCM, Encoder.AudioCodec.A_WAV, Encoder.AudioCodec.A_FLAC]:
		_info("Audio bit-rate", "%d kbps" % profile.audio_bit_rate)
	_info("Cores/threads", threads)
	_info("Frames to process", end_frame - start_frame + 1)
	_footer()

	# Resetting progress values.
	progress_frame_increase = 94.0 / maxi(1, end_frame - start_frame)
	current_progress = 6.0

	var rendering_icon: Texture2D = load(Library.ICON_RENDERING)
	if OS.get_name().to_lower() == "windows":
		DisplayServer.set_icon(rendering_icon.get_image())
		status_indicator_id = DisplayServer.create_status_indicator(
				rendering_icon, tr("Rendering"), Callable())

	if progress_overlay != null:
		PopupManager.close(PopupManager.PROGRESS)
		progress_overlay = null

	progress_overlay = PopupManager.get_popup(PopupManager.PROGRESS) as ProgressOverlay
	progress_overlay.update_title(tr("Rendering"))
	_on_update_encoder_status(Status.SETUP)

	var button: Button = Button.new()
	var status_hbox: HBoxContainer = progress_overlay.get("status_hbox")
	var status_label: Label = status_hbox.get_child(0)

	button.text = tr("Cancel rendering")
	button.pressed.connect(_cancel_render)
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	status_hbox.add_child(button)

	encoder = Encoder.new()
	encoder.set_resolution(render_resolution)
	encoder.set_framerate(project_data.framerate)
	encoder.set_file_path(export_path)
	encoder.set_video_codec_id(profile.video_codec)
	encoder.set_crf(profile.crf)
	encoder.set_h264_preset(profile.h264_preset)
	encoder.set_gop_size(profile.gop)
	encoder.set_b_frames(profile.b_frames)
	encoder.set_audio_codec_id(profile.audio_codec)
	encoder.set_audio_channels(profile.audio_channels)
	encoder.set_audio_bit_rate(profile.audio_bit_rate * 1000)
	encoder.set_threads(threads)

	await start_encoder(start_frame, end_frame)


func _on_update_encoder_status(status: Status) -> void:
	if progress_overlay == null:
		return

	var status_str: String = ""
	if status < 0: # Handle errors.
		if status == Status.ERROR_OPEN: show_error(tr("Error opening file"))
		elif status == Status.ERROR_AUDIO: show_error(tr("Error whilst sending audio"))
		elif status == Status.ERROR_VIDEO: show_error(tr("Error whilst sending video frame"))
		elif status == Status.ERROR_CANCELED:
			PopupManager.close(PopupManager.PROGRESS)
			progress_overlay = null
	else: # Handle other updates.
		if status == Status.SETUP: status_str = tr("Setting up ...")
		elif status == Status.FRAMES_SEND: status_str = tr("Sending data ...")
		elif status == Status.COMPILING_AUDIO: status_str = tr("Compiling audio ...")
		elif status == Status.SENDING_AUDIO: status_str = tr("Compiling audio ...")
		elif status == Status.SENDING_FRAMES: status_str = tr("Sending data ...")
		elif status == Status.LAST_FRAMES: status_str = tr("Sending final frame ...")
		elif status == Status.FINISHED: _render_finished()

		if status == Status.FRAMES_SEND:
			current_progress += progress_frame_increase
		else:
			current_progress = status
	var progress_int: int = floori(current_progress)
	if progress_int == last_displayed_progress and status == Status.FRAMES_SEND:
		return
	last_displayed_progress = progress_int
	progress_overlay.update(progress_int, status_str)


func _render_finished() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.RENDER_FINISHED)
	popup.call("set_data", encoding_time, current_render_path)
	PopupManager.close(PopupManager.PROGRESS)
	progress_overlay = null


func _cancel_render() -> void:
	cancel_encoding = true


func show_error(message: String) -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.RENDER_FAILED)
	popup.call("set_data", message)
	PopupManager.close(PopupManager.PROGRESS)
	progress_overlay = null


func start_encoder(start_frame: int = 0, end_frame: int = -1) -> void:
	is_encoding = true
	encoding_error = Status.SETUP
	EditorCore.is_playing = false

	if end_frame == -1:
		end_frame = project_data.timeline_end
	if encoder != null and encoder.is_open():
		is_encoding = false
		return _error("Can't encode whilst another encoder is still busy!")
	if viewport == null:
		viewport = EditorCore.viewport.get_texture()

	# VSync stuff.
	original_vsync_mode = DisplayServer.window_get_vsync_mode()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)

	original_video_frame_cache_size = Settings.get_video_cache_size()
	Settings.set_video_cache_size(0)

	# Making certain proxies aren't being used for this.
	proxies_used = Settings.get_use_proxies()
	if proxies_used:
		Settings.set_use_proxies(false)

		# Wait for tasks like video loading to finish first.
		while Threader.tasks.size() > 0 or FileLogic._active_video_loads > 0:
			await get_tree().process_frame

		# Necessary waiting time to make certain all clips are ready..
		await RenderingServer.frame_post_draw
		await get_tree().process_frame

	# Setup encoder.
	update_encoder_status.emit(Status.SETUP)
	await RenderingServer.frame_post_draw
	start_time = Time.get_ticks_msec()
	encoding_time = 0

	if !encoder.open(viewport.get_image().get_format() == Image.FORMAT_RGBA8):
		stop_encoder()
		update_encoder_status.emit(Status.ERROR_OPEN)
		await RenderingServer.frame_post_draw
		is_encoding = false
		return _error("Couldn't open encoder!")

	var use_audio: bool = encoder.audio_codec_set()
	var use_video: bool = encoder.video_codec_set()
	if use_video:
		_on_update_encoder_status(Status.SENDING_FRAMES)
		await get_tree().process_frame

		# RGBA to YUV shader setup.
		if !rendering_device:
			rendering_device = RenderingServer.get_rendering_device()
		var render_resolution: Vector2i = current_render_resolution
		var shader_file: RDShaderFile = load("uid://de0r3l6ipvr0y")
		yuv_shader = rendering_device.shader_create_from_spirv(shader_file.get_spirv())
		yuv_pipeline = rendering_device.compute_pipeline_create(yuv_shader)

		var texture_format: RDTextureFormat = RDTextureFormat.new()
		texture_format.width = render_resolution.x
		texture_format.height = int(render_resolution.y * 1.5)
		texture_format.format = RenderingDevice.DATA_FORMAT_R8_UNORM
		texture_format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
		yuv_output_tex = rendering_device.texture_create(texture_format, RDTextureView.new())

		var sampler_state: RDSamplerState = RDSamplerState.new()
		sampler_state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		sampler_state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
		yuv_sampler = rendering_device.sampler_create(sampler_state)

		# BT709 Limited range matrix.
		var bt709_rgb_to_yuv: PackedFloat32Array = PackedFloat32Array([
			0.182586, -0.100642,  0.439216, 0.0,
			0.614231, -0.338574, -0.398942, 0.0,
			0.062007,  0.439216, -0.040276, 0.0,
			0.062745,  0.500000,  0.500000, 1.0 ])
		var params_bytes: PackedByteArray = PackedByteArray()
		if params_bytes.resize(80):
			_error("Couldn't resize params_bytes array!")

		for index: int in 16:
			params_bytes.encode_float(index * 4, bt709_rgb_to_yuv[index])

		params_bytes.encode_s32(64, render_resolution.x)
		params_bytes.encode_s32(68, render_resolution.y)
		yuv_params_buffer = rendering_device.uniform_buffer_create(params_bytes.size(), params_bytes)

	# Sending the video frame data.
	update_encoder_status.emit(Status.SENDING_FRAMES)

	frame_queue.clear()
	stop_encoding = false
	thread = Thread.new()
	if thread.start(_encoding_loop.bind(use_audio, use_video)):
		_error("Couldn't start encoder thread!")
		stop_encoder()
		update_encoder_status.emit(Status.ERROR_CANCELED)
		await EditorCore.frame_changed
		is_encoding = false
		return

	# Because of labels and other draw() stuff which takes a frame to show, we
	# need to prepare the data in one frame and show it in the next frame.
	for i: int in range(start_frame, end_frame + 1):
		if cancel_encoding or encoding_error != Status.SETUP:
			break

		await get_tree().process_frame
		if cancel_encoding or encoding_error != Status.SETUP:
			break

		EditorCore.frame_nr = i
		if EditorCore.data_ready:
			await EditorCore.frame_changed
		await RenderingServer.frame_post_draw

		var frame_data: PackedByteArray = PackedByteArray()
		if use_video:
			frame_data = _convert_rgba_to_yuv(viewport.get_rid(), current_render_resolution)

		var frame_pushed: bool = false
		while not frame_pushed and not cancel_encoding:
			if not thread.is_alive():
				break # Error happened in Encoder.

			Threader.mutex.lock()
			if frame_queue.size() < buffer_size: # Limiting RAM usage.
				frame_queue.append({"frame_data": frame_data, "frame_nr": i})
				frame_pushed = true
			Threader.mutex.unlock()
			if frame_pushed:
				Threader.semaphore.post()
			else:
				await get_tree().process_frame

	# Flushing the system.
	stop_encoding = true
	Threader.semaphore.post() # Wake up Encoder one last time to flush.
	if thread.is_started():
		while thread.is_alive():
			await get_tree().process_frame
		thread.wait_to_finish()

	if cancel_encoding:
		update_encoder_status.emit(Status.ERROR_CANCELED)
		await RenderingServer.frame_post_draw
		is_encoding = false
		return stop_encoder()

	if encoding_error != Status.SETUP:
		update_encoder_status.emit(encoding_error)
		await RenderingServer.frame_post_draw
		NotificationManager.error("Render failed!")
		return stop_encoder()

	encoding_time = Time.get_ticks_msec() - start_time
	update_encoder_status.emit(Status.FINISHED)
	await RenderingServer.frame_post_draw
	NotificationManager.info("Render finished!")
	stop_encoder()


func stop_encoder() -> void:
	if encoder.is_open():
		encoder.close()
	if proxies_used:
		Settings.set_use_proxies(true)
	cancel_encoding = false

	Threader.mutex.lock()
	frame_queue.clear()
	Threader.mutex.unlock()

	DisplayServer.window_set_vsync_mode(original_vsync_mode)
	Settings.set_video_cache_size(original_video_frame_cache_size)

	if rendering_device:
		if yuv_pipeline.is_valid():
			rendering_device.free_rid(yuv_pipeline)
			yuv_pipeline = RID()
		if yuv_shader.is_valid():
			rendering_device.free_rid(yuv_shader)
			yuv_shader = RID()
		if yuv_output_tex.is_valid():
			rendering_device.free_rid(yuv_output_tex)
			yuv_output_tex = RID()
		if yuv_sampler.is_valid():
			rendering_device.free_rid(yuv_sampler)
			yuv_sampler = RID()
		if yuv_params_buffer.is_valid():
			rendering_device.free_rid(yuv_params_buffer)
			yuv_params_buffer = RID()
	FFmpeg.free_memory()
	is_encoding = false

	var gozen_icon: Texture2D = load(Library.ICON_GOZEN)
	if OS.get_name().to_lower() == "windows":
		DisplayServer.set_icon(gozen_icon.get_image())
		DisplayServer.delete_status_indicator(status_indicator_id)


func _encoding_loop(use_audio: bool, use_video: bool) -> void:
	var active_audio_tracks: Array[Dictionary] = []
	if use_audio:
		for i: int in TrackLogic.tracks.size():
			active_audio_tracks.append({})

	while true:
		Threader.semaphore.wait()
		Threader.mutex.lock()
		var has_frames: bool = not frame_queue.is_empty()
		var frame_data: PackedByteArray = PackedByteArray()
		var frame_nr: int = -1
		if has_frames:
			var item: Dictionary = frame_queue.pop_front()
			frame_data = item["frame_data"]
			frame_nr = item["frame_nr"]
		update_encoder_status.emit.call_deferred(Status.FRAMES_SEND)
		Threader.mutex.unlock()

		if has_frames:
			if use_audio:
				var audio_data: PackedByteArray = _get_audio_for_frame(frame_nr, active_audio_tracks)
				if not audio_data.is_empty() and not encoder.send_audio(audio_data):
					Threader.mutex.lock()
					encoding_error = Status.ERROR_AUDIO
					Threader.mutex.unlock()
					_error("Something went wrong sending audio frame!")
					break
			if use_video and not frame_data.is_empty() and not encoder.send_frame(frame_data):
				Threader.mutex.lock()
				encoding_error = Status.ERROR_VIDEO
				Threader.mutex.unlock()
				_error("Something went wrong sending frame(s)!")
				break # Error happened in encoder.

		if stop_encoding:
			Threader.mutex.lock()
			var is_empty: bool = frame_queue.is_empty()
			Threader.mutex.unlock()
			if is_empty:
				update_encoder_status.emit.call_deferred(Status.LAST_FRAMES)
				encoder.close()
				break


#--- Audio handling ---

func _get_clip_audio_info(clip: ClipData) -> Dictionary:
	var framerate: float = project_data.framerate
	var start_sec: float = float(clip.begin) / framerate
	var duration_sec: float = float(clip.duration) / framerate
	var stream_index: int = clip.effects.audio_stream_index
	var file_path: String

	if clip.effects.ato_active and clip.effects.ato_file != -1:
		start_sec -= clip.effects.ato_offset
		file_path = FileLogic.get_data(clip.effects.ato_file).path
		stream_index = -1
	else:
		var target_file: FileData = FileLogic.get_data(clip.file)
		if target_file.ato_active and target_file.ato_file != -1:
			start_sec -= target_file.ato_offset
			file_path = FileLogic.get_data(target_file.ato_file).path
			stream_index = -1
		else:
			file_path = target_file.path

	return { "path": file_path, "start": start_sec, "duration": duration_sec, "stream_index": stream_index }


func _get_audio_for_frame(frame_nr: int, active_audio_tracks: Array[Dictionary]) -> PackedByteArray:
	var framerate: float = project_data.framerate

	var global_start_sample: int = int((float(frame_nr) / framerate) * MIX_RATE)
	var global_end_sample: int = int((float(frame_nr + 1) / framerate) * MIX_RATE)
	var samples_count: int = global_end_sample - global_start_sample
	var length_bytes: int = samples_count * 4

	var master_audio: PackedByteArray = []
	if master_audio.resize(length_bytes):
		_error("Couldn't resize master_audio")

	for track: int in TrackLogic.tracks.size():
		if TrackLogic.tracks[track].is_muted: continue
		var active_dict: Dictionary = active_audio_tracks[track]

		# Check if clip is still valid.
		if not active_dict.is_empty():
			var clip: ClipData = active_dict.clip
			if frame_nr >= clip.end or clip.effects.is_muted:
				active_dict.clear() # Clip ended or muted.

		if active_dict.is_empty():
			var clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame_nr)
			if clip and clip.type & Type.GROUP_AUDIO and not clip.effects.is_muted:
				var info: Dictionary = _get_clip_audio_info(clip)
				var clip_global_start: int = int((float(clip.start) / framerate) * MIX_RATE)
				var clip_global_end: int = int((float(clip.end) / framerate) * MIX_RATE)
				var expected_bytes: int = (clip_global_end - clip_global_start) * 4

				# Get full audio for clip.
				var fetch_duration: float = info.duration * clip.speed
				var audio_data: PackedByteArray = Audio.get_audio_data(info.path as String, info.stream_index as int, info.start as float, fetch_duration)
				if not is_equal_approx(clip.speed, 1.0):
					audio_data = Audio.change_speed(audio_data, clip.speed)
					if clip.preserve_pitch:
						audio_data = Audio.apply_pitch(audio_data, clampf(1.0 / clip.speed, 0.01, 16.0))

				# Apply static effects.
				for effect: Effect in clip.effects.audio:
					if not effect.is_enabled: continue
					if effect.id == "pitch":
						var pitch_scale: float = effect.get_value(effect.params[0], 0)
						if not is_equal_approx(pitch_scale, 1.0):
							audio_data = Audio.apply_pitch(audio_data, pitch_scale)

				if audio_data.size() < expected_bytes:
					var padding: int = expected_bytes - audio_data.size()
					var zeros: PackedByteArray = []
					if zeros.resize(padding):
						_error("Couldn't resize zeros array!")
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

				active_dict["clip"] = clip
				active_dict["audio_data"] = audio_data
				active_audio_tracks[track] = active_dict

		if not active_dict.is_empty():
			var clip: ClipData = active_dict.clip
			if frame_nr >= clip.start and frame_nr < clip.end:
				var clip_global_start: int = int((float(clip.start) / framerate) * MIX_RATE)
				var frame_global_start: int = int((float(frame_nr) / framerate) * MIX_RATE)
				var frame_global_end: int = int((float(frame_nr + 1) / framerate) * MIX_RATE)

				var start_byte: int = (frame_global_start - clip_global_start) * 4
				var bytes_to_copy: int = (frame_global_end - frame_global_start) * 4

				var clip_audio: PackedByteArray = active_dict.audio_data

				if start_byte >= 0 and start_byte < clip_audio.size():
					var slice_end: int = mini(start_byte + bytes_to_copy, clip_audio.size())
					var frame_audio: PackedByteArray = clip_audio.slice(start_byte, slice_end)

					# Add padding if needed.
					if frame_audio.size() < bytes_to_copy:
						var padding: int = bytes_to_copy - frame_audio.size()
						var zeros: PackedByteArray = []
						if zeros.resize(padding):
							_error("Couldn't resize zeros array!")
						frame_audio.append_array(zeros)

					# Apply per-frame effects.
					for effect: Effect in clip.effects.audio:
						if not effect.is_enabled: continue

						var volume_db: float = 0.0
						var apply: bool = false

						if effect.id == "volume":
							var offset_in_clip_frames: int = frame_nr - clip.start
							volume_db = effect.get_value(effect.params[0], offset_in_clip_frames)
							apply = true
						elif effect.id == "normalize":
							var offset_in_clip_frames: int = frame_nr - clip.start
							var target_db: float = effect.get_value(effect.params[0], offset_in_clip_frames)
							var peak_db: float = FileLogic.get_clip_peak_db(clip)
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
					master_audio = Audio.combine_data(master_audio, frame_audio, 0)
	return master_audio


#--- RGBA to YUV handling ---

func _convert_rgba_to_yuv(input_texture_rid: RID, res: Vector2i) -> PackedByteArray:
	var rd_input_tex: RID = RenderingServer.texture_get_rd_texture(input_texture_rid)

	var uniform_input: RDUniform = RDUniform.new()
	uniform_input.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform_input.binding = 0
	uniform_input.add_id(yuv_sampler)
	uniform_input.add_id(rd_input_tex)

	var uniform_output: RDUniform = RDUniform.new()
	uniform_output.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform_output.binding = 1
	uniform_output.add_id(yuv_output_tex)

	var uniform_params: RDUniform = RDUniform.new()
	uniform_params.uniform_type = RenderingDevice.UNIFORM_TYPE_UNIFORM_BUFFER
	uniform_params.binding = 2
	uniform_params.add_id(yuv_params_buffer)

	var yuv_set: RID = UniformSetCacheRD.get_cache(yuv_shader, 0, [uniform_input, uniform_output, uniform_params])
	var compute_list: int = rendering_device.compute_list_begin()
	rendering_device.compute_list_bind_compute_pipeline(compute_list, yuv_pipeline)
	rendering_device.compute_list_bind_uniform_set(compute_list, yuv_set, 0)
	rendering_device.compute_list_dispatch(compute_list, ceili(res.x / 8.0), ceili(res.y / 8.0), 1)
	rendering_device.compute_list_end()
	return rendering_device.texture_get_data(yuv_output_tex, 0)


#--- Print logic ---

func _info(title: String, ...args: Array) -> void: print_rich(Format.DEBUG % [title, " ".join(args)])
func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
func _header(title: String) -> void: print_rich(Format.HEADER % ["purple", title])
func _footer() -> void: print_rich(Format.FOOTER % "purple")
