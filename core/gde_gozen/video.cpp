#include "video.hpp"


double Video::get_duration(const String& video_path) {
	AVFormatContext* format_ctx = nullptr;
	String path = video_path;

	if (path.begins_with("res://") || path.begins_with("user://")) {
		path = ProjectSettings::get_singleton()->globalize_path(path);
	}

	CharString local_path = path.utf8();
	if (avformat_open_input(&format_ctx, local_path.get_data(), nullptr, nullptr) != 0) {
		return -1.0; // Error opening file.
	} else if (avformat_find_stream_info(format_ctx, nullptr) < 0) {
		avformat_close_input(&format_ctx);
		return -1.0; // Error finding stream info.
	}

	int64_t duration = format_ctx->duration;
	if (duration != AV_NOPTS_VALUE) {
		// The container duration can include a lead from streams which don't get played.
		int64_t container_start = FFmpeg::get_start_time(format_ctx);
		if (container_start != AV_NOPTS_VALUE && format_ctx->start_time != AV_NOPTS_VALUE) {
			duration = std::max<int64_t>(0, duration - (container_start - format_ctx->start_time));
		}
		avformat_close_input(&format_ctx);
		return (double)duration / AV_TIME_BASE; // Convert to seconds.
	}
	// Fallback.
	double duration_seconds = 0.0;
	for (unsigned int i = 0; i < format_ctx->nb_streams; i++) {
		if (format_ctx->streams[i]->duration != AV_NOPTS_VALUE) {
			double stream_dur = (double)format_ctx->streams[i]->duration * av_q2d(format_ctx->streams[i]->time_base);
			if (stream_dur > duration_seconds) {
				duration_seconds = stream_dur;
			}
		}
	}
	avformat_close_input(&format_ctx);
	return duration_seconds;
}


int Video::open(const String& video_path) {
	if (loaded) {
		_log_err("Already open");
		return ERR_ALREADY_IN_USE;
	}
	// Allocate video file context.
	AVFormatContext* temp_format_ctx = nullptr;
	path = video_path;
	resolution = Vector2i(0, 0);
	last_decoded_frame = -1;

	String actual_path = path;
	if (actual_path.begins_with("user://")) {
		actual_path = ProjectSettings::get_singleton()->globalize_path(actual_path);
	}
	CharString local_path = actual_path.utf8();

	if (actual_path.begins_with("res://")) {
		if (!(temp_format_ctx = avformat_alloc_context())) {
			_log_err("Failed to allocate AVFormatContext");
			return ERR_CANT_CREATE;
		}
		file_buffer = FileAccess::get_file_as_bytes(path);
		if (file_buffer.is_empty()) {
			avformat_free_context(temp_format_ctx);
			close();
			_log_err("Couldn't load file from res:// at path '" + path + "'");
			return ERR_FILE_NOT_FOUND;
		}

		buffer_data.ptr = file_buffer.ptrw();
		buffer_data.size = file_buffer.size();
		buffer_data.offset = 0;

		avio_ctx_buffer = (unsigned char*)av_malloc(FFmpeg::AVIO_CTX_BUFFER_SIZE);
		avio_ctx = make_unique_ffmpeg<AVIOContext, AVIOContextDeleter>(
			avio_alloc_context(avio_ctx_buffer, FFmpeg::AVIO_CTX_BUFFER_SIZE, 0, &buffer_data,
							   &FFmpeg::read_buffer_packet, nullptr, &FFmpeg::seek_buffer));

		if (!avio_ctx) {
			av_free(avio_ctx_buffer);
			avio_ctx_buffer = nullptr;
			avformat_free_context(temp_format_ctx);
			close();
			_log_err("Failed to create avio_ctx");
			return ERR_CANT_CREATE;
		}

		temp_format_ctx->pb = avio_ctx.get();

		if (avformat_open_input(&temp_format_ctx, nullptr, nullptr, nullptr) != 0) {
			close();
			_log_err("Failed to open input from memory buffer");
			return ERR_CANT_OPEN;
		}
	} else if (avformat_open_input(&temp_format_ctx, local_path.get_data(), NULL, NULL)) {
		close();
		_log_err("Couldn't open video");
		return ERR_CANT_OPEN;
	}

	av_format_ctx = make_unique_ffmpeg<AVFormatContext, AVFormatCtxInputDeleter>(temp_format_ctx);

	// Speed up stream info extraction for large files so the editor doesn't freeze.
	av_format_ctx->probesize = 5000000;						// 5 MB.
	av_format_ctx->max_analyze_duration = 2 * AV_TIME_BASE; // 2 seconds.

	// Getting video stream information.
	avformat_find_stream_info(av_format_ctx.get(), NULL);

	for (int i = 0; i < av_format_ctx->nb_streams; i++) {
		AVCodecParameters* av_codec_params = av_format_ctx->streams[i]->codecpar;

		if (!avcodec_find_decoder(av_codec_params->codec_id)) {
			av_format_ctx->streams[i]->discard = AVDISCARD_ALL;
			continue;
		} else if (av_codec_params->codec_type == AVMEDIA_TYPE_VIDEO &&
				   !(av_format_ctx->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
			av_stream = av_format_ctx->streams[i];
			resolution.x = av_codec_params->width;
			resolution.y = av_codec_params->height;
			color_profile = av_codec_params->color_primaries;

			AVDictionaryEntry* rotate_tag = av_dict_get(av_stream->metadata, "rotate", nullptr, 0);
			int raw_rotation = rotate_tag ? atoi(rotate_tag->value) : 0;
			if (raw_rotation == 0) { // Check modern rotation detecting.
				for (int i = 0; i < av_stream->codecpar->nb_coded_side_data; ++i) {
					const AVPacketSideData* side_data = &av_stream->codecpar->coded_side_data[i];
					if (side_data->type == AV_PKT_DATA_DISPLAYMATRIX && side_data->size == sizeof(int32_t) * 9) {
						double display_rotation =
							av_display_rotation_get(reinterpret_cast<const int32_t*>(side_data->data));
						if (!std::isnan(display_rotation)) {
							raw_rotation = static_cast<int>(std::round(-display_rotation));
						}
						break;
					}
				}
			}
			rotation = ((raw_rotation % 360) + 360) % 360;
			continue;
		}
		av_format_ctx->streams[i]->discard = AVDISCARD_ALL;
	}
	if (!av_stream) {
		close();
		_log_err("No video stream found");
		return ERR_CANT_OPEN;
	}

	// Get all streams.
	video_streams = PackedInt32Array();
	audio_streams = PackedInt32Array();

	for (int i = 0; i < av_format_ctx->nb_streams; i++) {
		AVCodecParameters* av_codec_params = av_format_ctx->streams[i]->codecpar;

		if (!avcodec_find_decoder(av_codec_params->codec_id)) {
			continue;
		}

		if (av_codec_params->codec_type == AVMEDIA_TYPE_VIDEO &&
			!(av_format_ctx->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
			video_streams.append(i);
		} else if (av_codec_params->codec_type == AVMEDIA_TYPE_AUDIO) {
			audio_streams.append(i);
		}
	}

	// Initialize audio.
	if (!audio_streams.is_empty()) {
		audio_stream.instantiate();
		if (audio_stream->open(path) != 0) {
			_log_err("Failed to open audio stream for video");
			// We don't fail the whole video load just because audio failed,
			// but you could return an error here if preferred.
			audio_stream.unref();
		}
	} else {
		audio_stream.unref();
	}

	// WebM stores VP9 alpha as BlockAdditional data. The libvpx VP9 decoder consumes that side data and outputs
	// YUVA420P; the generic VP9 decoder does not expose the alpha.
	AVDictionaryEntry* alpha_mode = av_dict_get(av_stream->metadata, "alpha_mode", nullptr, 0);
	bool vp9_has_alpha = av_stream->codecpar->codec_id == AV_CODEC_ID_VP9 && alpha_mode && atoi(alpha_mode->value) != 0;

	// Setup Decoder codec context.
	const AVCodec* av_codec = nullptr;
	if (vp9_has_alpha) {
		av_codec = avcodec_find_decoder_by_name("libvpx-vp9");
	} else {
		av_codec = avcodec_find_decoder(av_stream->codecpar->codec_id);
	}

	if (av_codec == NULL) {
		close();
		_log_err(vp9_has_alpha ? "Transparent VP9 requires the libvpx-vp9 decoder" : "Couldn't find decoder");
		return ERR_CANT_OPEN;
	}

	// Allocate codec context for decoder.
	av_codec_ctx = make_unique_ffmpeg<AVCodecContext, AVCodecCtxDeleter>(avcodec_alloc_context3(av_codec));
	if (!av_codec_ctx) {
		close();
		_log_err("Couldn't alloc codec");
		return ERR_CANT_OPEN;
	}
	// Copying parameters.
	if (avcodec_parameters_to_context(av_codec_ctx.get(), av_stream->codecpar)) {
		close();
		_log_err("Failed to init codec");
		return ERR_CANT_OPEN;
	}
	FFmpeg::enable_multithreading(av_codec_ctx.get(), av_codec);

	AVDictionary* codec_options = nullptr;

	// AV1 is a memory lover.
	if (String(av_codec->name) == "libdav1d") {
		// Max concurrent tiles (Normally square root of thread count).
		av_dict_set(&codec_options, "max_frame_delay", "2", 0);
	}

	// Open codec - Video.
	int err = avcodec_open2(av_codec_ctx.get(), av_codec, &codec_options);
	av_dict_free(&codec_options);
	if (err) {
		close();
		_log_err("Failed to open codec");
		return ERR_CANT_OPEN;
	}

	// Adjust resolution according to the aspect ratio.
	sar = av_q2d(av_stream->codecpar->sample_aspect_ratio);
	actual_resolution = resolution;

	if (sar > 1.0) {
		resolution.x *= sar;
	} else if (sar != 0.0 && sar != 1.0) {
		resolution.x /= sar;
	}

	// Getting some data out of first frame.
	av_packet = make_unique_avpacket();
	av_frame = make_unique_avframe();
	av_next_frame = make_unique_avframe();
	av_sws_frame = make_unique_avframe();
	if (!av_packet || !av_frame || !av_next_frame || !av_sws_frame) {
		close();
		_log_err("Couldn't create frame/packet");
		return ERR_CANT_CREATE;
	}

	// Keyframe Index Build - For hopefully faster/instant seeking.
	_populate_keyframes();

	avcodec_flush_buffers(av_codec_ctx.get());
	bool duration_from_bitrate = av_format_ctx->duration_estimation_method == AVFMT_DURATION_FROM_BITRATE;
	if (duration_from_bitrate) {
		close();
		_log_err("Invalid video");
		return ERR_CANT_OPEN;
	}

	int response = 0;
	int attempts = 0;
	while (true) {
		response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, av_frame.get(),
									 av_packet.get());

		if (response == 0) {
			break;
		} else if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
			if (attempts > 10) {
				FFmpeg::print_av_error("Video: Reached max attempts trying to get first frame!", response);
				break;
			}
			attempts++;
		} else if (response == AVERROR_EOF) {
			FFmpeg::print_av_error("Video: Reached EOF trying to get first frame!", response);
			break;
		} else {
			FFmpeg::print_av_error("Video: Something went wrong getting first frame!", response);
			break;
		}
	}

	// Checking for interlacing and what type of interlacing.
	if (av_frame->flags & AV_FRAME_FLAG_INTERLACED) {
		interlaced = av_frame->flags & AV_FRAME_FLAG_TOP_FIELD_FIRST ? 1 : 2;
	}
	full_color_range = av_frame->color_range == AVCOL_RANGE_JPEG;

	// Getting frame rate.
	// - Average framerate.
	if (av_stream->avg_frame_rate.num > 0 && av_stream->avg_frame_rate.den > 0) {
		double avg_rate = av_q2d(av_stream->avg_frame_rate);
		if (avg_rate > 0.1) {
			framerate = avg_rate;
		}
	}
	// - Real framerate (not always correct).
	if (framerate <= 0.1 && av_stream->r_frame_rate.num > 0 && av_stream->r_frame_rate.den > 0) {
		double r_rate = av_q2d(av_stream->r_frame_rate);
		if (r_rate > 0.1) {
			framerate = r_rate;
		}
	}
	// - Guess the framerate.
	if (framerate <= 0.1) {
		AVRational guessed_rate_q = av_guess_frame_rate(av_format_ctx.get(), av_stream, av_frame.get());
		double guessed_rate = av_q2d(guessed_rate_q);

		if (guessed_rate > 0.1) {
			framerate = guessed_rate;
		}
	}
	// - Make sure we have a valid framerate after all checks.
	if (framerate <= 0) {
		close();
		_log_err("Invalid framerate (could not be determined)");
		return ERR_CANT_OPEN;
	}
	// Setting variables.
	average_frame_duration = 10000000.0 / framerate; // eg. 1 sec / 25 fps = 400.000 ticks (40ms).
	stream_time_base_video = av_q2d(av_stream->time_base) * 1000.0 * 10000.0; // Converting timebase to ticks.
	int64_t container_start = FFmpeg::get_start_time(av_format_ctx.get());
	start_time_video = container_start == AV_NOPTS_VALUE ? 0 : container_start * 10;
	has_timestamps = av_stream->start_time != AV_NOPTS_VALUE || av_frame->best_effort_timestamp != AV_NOPTS_VALUE ||
					 av_frame->pts != AV_NOPTS_VALUE;
	ts_format =
		(av_format_ctx->iformat->flags & AVFMT_TS_DISCONT) && !(av_format_ctx->iformat->flags & AVFMT_GENERIC_INDEX);
	if (av_stream->start_time != AV_NOPTS_VALUE) {
		// Align the frame grid to the first video frame, keeping the gap to the container start in whole frames.
		int64_t stream_start = (int64_t)(av_stream->start_time * stream_time_base_video);
		int64_t gap_frames = std::llround((stream_start - start_time_video) / average_frame_duration);
		start_time_video = stream_start - (int64_t)(gap_frames * average_frame_duration);
	}
	first_frame_ticks = _get_frame_pts_ticks(av_frame.get());

	// Check for alpha layer.
	const AVPixFmtDescriptor* pixel_format_descriptor = av_pix_fmt_desc_get((AVPixelFormat)av_frame->format);
	has_alpha = pixel_format_descriptor && (pixel_format_descriptor->flags & AV_PIX_FMT_FLAG_ALPHA);
	pixel_format = av_get_pix_fmt_name((AVPixelFormat)av_frame->format);

	// Preparing the data images.
	if (av_frame->format == AV_PIX_FMT_YUV420P || av_frame->format == AV_PIX_FMT_YUVJ420P ||
		av_frame->format == AV_PIX_FMT_YUVA420P) {
		padding = av_frame->linesize[0] - resolution.x;
		y_data = Image::create_empty(av_frame->linesize[0], resolution.y, false, Image::FORMAT_R8);
		u_data = Image::create_empty(av_frame->linesize[1], resolution.y / 2, false, Image::FORMAT_R8);
		v_data = Image::create_empty(av_frame->linesize[2], resolution.y / 2, false, Image::FORMAT_R8);

		if (has_alpha) {
			a_data = Image::create_empty(av_frame->linesize[3], resolution.y, false, Image::FORMAT_R8);
		}
	} else {
		AVPixelFormat new_format = has_alpha ? AV_PIX_FMT_YUVA420P : AV_PIX_FMT_YUV420P;

		using_sws = true;
		sws_ctx = make_unique_ffmpeg<SwsContext, SwsCtxDeleter>(
			sws_getContext(resolution.x, resolution.y, (AVPixelFormat)av_frame->format, resolution.x, resolution.y,
						   new_format, sws_flag, NULL, NULL, NULL));

		// We will use av_hw_frame to convert the frame data to as we won't use keyframe_pos anyway without hw
		// decoding.
		av_sws_frame = make_unique_avframe();
		av_sws_frame->format = new_format;
		av_sws_frame->width = resolution.x;
		av_sws_frame->height = resolution.y;
		av_frame_get_buffer(av_sws_frame.get(), 0);
		sws_scale_frame(sws_ctx.get(), av_sws_frame.get(), av_frame.get());

		// NOTE: It's possible that linesize is empty so we should switch to resolution.x and to resolution.x / 2.
		// If that's the case, padding is automatically 0 due to how SWR works.
		padding = av_sws_frame->linesize[0] - resolution.x;
		y_data = Image::create_empty(av_sws_frame->linesize[0], resolution.y, false, Image::FORMAT_R8);
		u_data = Image::create_empty(av_sws_frame->linesize[1], resolution.y / 2, false, Image::FORMAT_R8);
		v_data = Image::create_empty(av_sws_frame->linesize[2], resolution.y / 2, false, Image::FORMAT_R8);

		if (has_alpha) {
			a_data = Image::create_empty(av_sws_frame->linesize[3], resolution.y, false, Image::FORMAT_R8);
		}
		av_frame_unref(av_sws_frame.get());
	}

	duration = av_format_ctx->duration;
	if (av_stream->duration == AV_NOPTS_VALUE || duration_from_bitrate) {
		if (duration == AV_NOPTS_VALUE || duration_from_bitrate) {
			close();
			_log_err("Invalid video duration");
			return ERR_CANT_OPEN;
		} else {
			AVRational temp_rational = AVRational{1, AV_TIME_BASE};
			av_stream->duration = duration;
			if (temp_rational.num != av_stream->time_base.num || temp_rational.den != av_stream->time_base.den) {
				av_stream->duration =
					std::ceil(static_cast<double>(duration) * av_q2d(temp_rational) / av_q2d(av_stream->time_base));
			}
		}
	}

	if (av_stream->nb_frames > 0) {
		int64_t start_gap = av_stream->start_time == AV_NOPTS_VALUE
								? 0
								: (int64_t)(av_stream->start_time * stream_time_base_video) - start_time_video;
		frame_count = av_stream->nb_frames + std::max<int64_t>(0, std::llround(start_gap / average_frame_duration));
	} else if (duration != AV_NOPTS_VALUE) {
		// The container duration can include a lead from streams which don't get played.
		int64_t lead = container_start == AV_NOPTS_VALUE || av_format_ctx->start_time == AV_NOPTS_VALUE
						   ? 0
						   : container_start - av_format_ctx->start_time;
		frame_count = static_cast<int>(std::round(
			(static_cast<double>(std::max<int64_t>(0, duration - lead)) / static_cast<double>(AV_TIME_BASE)) *
			framerate));
	} else {
		int64_t start_gap = av_stream->start_time == AV_NOPTS_VALUE
								? 0
								: (int64_t)(av_stream->start_time * stream_time_base_video) - start_time_video;
		int64_t total_ticks = (int64_t)(av_stream->duration * stream_time_base_video) + std::max<int64_t>(0, start_gap);
		frame_count = static_cast<int>(std::max<int64_t>(0, std::llround(total_ticks / average_frame_duration)));
	}

	loaded = true;
	current_frame = 0;
	last_decoded_frame = 0;
	if (_decode_to_frame(0, false) < 0) {
		last_decoded_frame = -1; // Decoder state is unknown after an error, so the next frame needs a seek.
	}

	_add_to_cache(0);
	_copy_frame_data();

	if (av_packet) {
		av_packet_unref(av_packet.get());
	}
	return OK;
}


void Video::close() {
	_clear_cache();
	keyframes.clear();
	keyframe_index_size = -1;
	has_timestamps = true;
	ts_format = false;

	loaded = false;
	av_stream = nullptr;
	framerate = 0;
	current_frame = -1;
	last_decoded_frame = -1;
	fast_seek_keyframe_pts = AV_NOPTS_VALUE;
	frame_dirty = false;
	at_eof = false;
	using_sws = false;

	av_packet.reset();
	av_frame.reset();
	av_next_frame.reset();
	av_sws_frame.reset();
	av_codec_ctx.reset();
	av_format_ctx.reset();

	sws_ctx.reset();
	avio_ctx.reset();
	avio_ctx_buffer = nullptr;

	if (audio_stream.is_valid()) {
		audio_stream->close();
		audio_stream.unref();
	}

	file_buffer.clear();
}

bool Video::seek_frame(int frame_nr) {
	if (!loaded) {
		return _log_err("Not open");
	}

	frame_nr = std::max(frame_nr, 0);
	if ((current_frame == frame_nr && av_frame->data[0] != nullptr) || _load_from_cache(frame_nr)) {
		if (frame_dirty) {
			_copy_frame_data();
		}
		return true;
	}

	int decode_difference = frame_nr - last_decoded_frame;
	bool can_decode_forward =
		last_decoded_frame >= 0 && decode_difference > 0 &&
		(current_frame == last_decoded_frame || frame_cache_map.find(last_decoded_frame) != frame_cache_map.end());

	const int discard_margin = _get_discard_margin();
	const int seek_overhead_frames = 16;
	int keyframe_distance_to_target = frame_nr;
	bool has_keyframe_distance = false;
	bool should_forward_decode = can_decode_forward && decode_difference <= std::max(1, smart_seek_threshold);

	int64_t target_timestamp = av_rescale_q(start_time_video + (int64_t)(frame_nr * average_frame_duration),
											AVRational{1, 10000000}, av_stream->time_base);
	if (av_stream->start_time != AV_NOPTS_VALUE) { // Leading gap frames come before the first video frame.
		target_timestamp = std::max(target_timestamp, av_stream->start_time);
	}
	if (keyframes.empty() || target_timestamp > index_end_pts) {
		_populate_keyframes();
	}
	const Keyframe* keyframe = _find_keyframe(target_timestamp);
	if (keyframe) {
		int keyframe_frame_nr =
			std::round(((keyframe->pts * stream_time_base_video) - start_time_video) / average_frame_duration);
		keyframe_distance_to_target = frame_nr - keyframe_frame_nr;
		has_keyframe_distance = true;

		// keyframe is too close to last_decoded_frame to justify flushing the decoder.
		if (can_decode_forward && !should_forward_decode &&
			keyframe_frame_nr <= last_decoded_frame + seek_overhead_frames) {
			should_forward_decode = true;
		}
	}

	if (should_forward_decode && current_frame != last_decoded_frame) {
		should_forward_decode = _load_from_cache(last_decoded_frame, false);
	}

	// Without timestamps frames get counted, so none of them can be skipped.
	bool landed_late = false;
	if (!should_forward_decode ||
		_decode_to_frame(frame_nr, has_timestamps && decode_difference > discard_margin) < 0) {
		bool skip_non_ref = has_timestamps && frame_nr > discard_margin &&
							(!has_keyframe_distance || keyframe_distance_to_target > discard_margin);
		const int back_off_step = std::max(1, (int)std::ceil(framerate));

		auto fail_seek = [this, frame_nr](const String& message) {
			av_frame_unref(av_frame.get());
			frame_dirty = false;
			current_frame = frame_nr; // So the editor, which checks the current frame first, doesn't keep retrying.
			return _log_err(message);
		};

		last_decoded_frame = -1;
		// Retry further back if the demuxer lands past the target.
		for (int back_off = 0;;) {
			// Without timestamps we can only count frames from the start.
			int seek_nr = has_timestamps ? std::max(0, frame_nr - back_off) : 0;
			av_frame_unref(av_frame.get());
			av_frame_unref(av_next_frame.get());
			at_eof = false;

			if (_seek_frame(seek_nr) < 0) {
				return fail_seek("Couldn't seek");
			}
			int response = _decode_to_frame(frame_nr, skip_non_ref);
			if (response == AVERROR(EAGAIN)) { // Retry with a full decode.
				skip_non_ref = false;
				continue;
			} else if (response < 0) {
				return fail_seek("Couldn't decode frame");
			}

			int64_t frame_pts = _get_frame_pts_ticks(av_frame.get());
			if (seek_nr > 0 && av_frame->data[0] != nullptr && frame_pts == AV_NOPTS_VALUE) {
				// Frames without timestamps can only be counted from the start, and all of them need to be there.
				back_off = frame_nr;
				skip_non_ref = false;
				continue;
			}
			// Nothing comes before the first decodable frame, so landing on it is never late.
			landed_late = av_frame->data[0] == nullptr ||
						  (frame_pts > _get_frame_end_ticks(frame_nr) &&
						   (first_frame_ticks == AV_NOPTS_VALUE || frame_pts > first_frame_ticks));
			if (!landed_late || seek_nr == 0 || back_off >= back_off_step * 8) {
				break;
			}
			back_off = back_off == 0 ? back_off_step : back_off * 2;
		}
		if (av_frame->data[0] == nullptr) {
			return fail_seek("Couldn't find frame");
		}
	}

	if (frame_dirty) {
		_copy_frame_data();
	}
	current_frame = frame_nr;
	if (landed_late) {
		// The decoder is past frame_nr, so this frame can't be cached or decoded on from.
		last_decoded_frame = -1;
	} else {
		_add_to_cache(frame_nr);
		last_decoded_frame = frame_nr;
	}
	return true;
}

bool Video::seek_frame_fast(int frame_nr) {
	if (!loaded) {
		return _log_err("Not open");
	}

	frame_nr = std::max(frame_nr, 0);
	if ((current_frame == frame_nr && av_frame->data[0] != nullptr) || _load_from_cache(frame_nr)) {
		if (frame_dirty) {
			_copy_frame_data();
		}
		return true;
	}

	if (!has_timestamps) {
		return seek_frame(frame_nr);
	}

	// Only decode forward a few frames; larger jumps are faster via keyframe seek on heavy codecs (e.g. 4K HEVC).
	const int fast_forward_limit = std::min(std::max(1, smart_seek_threshold), 12);
	if (last_decoded_frame >= 0 &&
		(current_frame == last_decoded_frame || frame_cache_map.find(last_decoded_frame) != frame_cache_map.end())) {
		int decode_difference = frame_nr - last_decoded_frame;
		if (decode_difference > 0 && decode_difference <= fast_forward_limit) {
			return seek_frame(frame_nr);
		}
	}

	int64_t target_timestamp = av_rescale_q(start_time_video + (int64_t)(frame_nr * average_frame_duration),
											AVRational{1, 10000000}, av_stream->time_base);
	if (av_stream->start_time != AV_NOPTS_VALUE) { // Leading gap frames come before the first video frame.
		target_timestamp = std::max(target_timestamp, av_stream->start_time);
	}
	if (keyframes.empty() || target_timestamp > index_end_pts) {
		_populate_keyframes();
	}

	const Keyframe* keyframe = _find_keyframe(target_timestamp);
	int64_t keyframe_pts = keyframe ? keyframe->pts : AV_NOPTS_VALUE;
	// current_frame == -1 marks a fast-seek preview, so check against its keyframe timestamp to avoid re-decoding.
	if (keyframe_pts != AV_NOPTS_VALUE && keyframe_pts == fast_seek_keyframe_pts && current_frame == -1 &&
		av_frame->data[0] != nullptr) {
		if (frame_dirty) {
			_copy_frame_data();
		}
		return true;
	}

	avcodec_flush_buffers(av_codec_ctx.get());
	av_frame_unref(av_frame.get());
	av_frame_unref(av_next_frame.get());
	at_eof = false;
	frame_dirty = false;
	current_frame = -1;
	fast_seek_keyframe_pts = AV_NOPTS_VALUE;
	// The reader is past a keyframe now and the decoder is flushed, so the next
	// seek_frame() has to do a real seek instead of decoding forward from here.
	last_decoded_frame = -1;

	int seek_res = -1;
	if (frame_nr == 0 && ts_format) {
		seek_res = av_seek_frame(av_format_ctx.get(), -1, 0, AVSEEK_FLAG_BYTE);
	} else if (keyframe_pts != AV_NOPTS_VALUE) {
		seek_res = av_seek_frame(av_format_ctx.get(), av_stream->index, keyframe_pts, AVSEEK_FLAG_BACKWARD);
	}
	if (seek_res < 0) {
		keyframe_pts = AV_NOPTS_VALUE;
		seek_res = av_seek_frame(av_format_ctx.get(), av_stream->index, target_timestamp, AVSEEK_FLAG_BACKWARD);
		if (seek_res >= 0) {
			_populate_keyframes(); // The demuxer could have indexed more while seeking.
		}
	}
	if (seek_res < 0) {
		return seek_frame(frame_nr);
	}

	// Read and decode only the keyframe packet, draining immediately so FF_THREAD_FRAME
	// doesn't require filling the entire thread pipeline with subsequent P/B frames.
	// A flushed decoder can only start from a keyframe, so packets before one get skipped.
	const int max_packets_read = 256;
	const int max_skipped_video_packets = 16;
	bool got_frame = false;
	bool needs_keyframe = true;
	int packets_sent = 0;
	int skipped_video_packets = 0;
	for (int packets_read = 0; packets_sent < 8 && packets_read < max_packets_read; packets_read++) {
		av_packet_unref(av_packet.get());
		if (av_read_frame(av_format_ctx.get(), av_packet.get()) < 0) {
			break;
		}
		if (av_packet->stream_index != av_stream->index) {
			continue;
		}
		if (needs_keyframe && !(av_packet->flags & AV_PKT_FLAG_KEY)) {
			// Bail early on formats without keyframe flags (e.g. unindexed AVI or intra-refresh H.264).
			if (++skipped_video_packets >= max_skipped_video_packets) {
				break;
			}
			continue;
		}
		skipped_video_packets = 0;
		needs_keyframe = false;
		int send_res = avcodec_send_packet(av_codec_ctx.get(), av_packet.get());
		av_packet_unref(av_packet.get());
		if (send_res < 0 && send_res != AVERROR_INVALIDDATA) {
			break;
		}
		packets_sent++;
		int recv_res = avcodec_receive_frame(av_codec_ctx.get(), av_frame.get());
		if (recv_res == 0) {
			got_frame = true;
			break;
		} else if (recv_res == AVERROR(EAGAIN)) {
			avcodec_send_packet(av_codec_ctx.get(), nullptr);
			if (avcodec_receive_frame(av_codec_ctx.get(), av_frame.get()) == 0) {
				got_frame = true;
			}
			avcodec_flush_buffers(av_codec_ctx.get());
			if (got_frame) {
				break;
			}
			needs_keyframe = true;
		} else {
			break; // Broken keyframe, the normal seek can deal with this.
		}
	}
	av_packet_unref(av_packet.get());

	if (!got_frame || av_frame->data[0] == nullptr) {
		return seek_frame(frame_nr);
	}

	int64_t frame_pts = _get_frame_pts_ticks(av_frame.get());
	// Nothing comes before the first decodable frame, so landing on it is never late.
	bool landed_late = frame_pts != AV_NOPTS_VALUE && frame_pts > _get_frame_end_ticks(frame_nr) &&
					   (first_frame_ticks == AV_NOPTS_VALUE || frame_pts > first_frame_ticks);
	if (landed_late) {
		return seek_frame(frame_nr); // Landed past the target, can happen with formats without a proper index.
	}

	if (keyframe_pts == AV_NOPTS_VALUE && frame_pts != AV_NOPTS_VALUE) {
		_populate_keyframes(); // The demuxer could have indexed the keyframe while seeking or reading.
		int64_t decoded_raw_pts =
			av_frame->best_effort_timestamp == AV_NOPTS_VALUE ? av_frame->pts : av_frame->best_effort_timestamp;
		const Keyframe* indexed_kf = _find_keyframe(target_timestamp);
		// Only reuse if we actually decoded at or after this indexed keyframe (avoid sticking on an earlier one).
		if (indexed_kf && indexed_kf->pts <= decoded_raw_pts) {
			keyframe_pts = indexed_kf->pts;
		}
	}

	_copy_frame_data();
	// Keep current_frame at -1 so the exact seek always runs after the preview.
	fast_seek_keyframe_pts = keyframe_pts;
	return true;
}

bool Video::next_frame(bool skip) {
	if (!loaded) {
		return false;
	}
	if (current_frame < 0) {
		int64_t pts = av_frame && av_frame->data[0] != nullptr ? _get_frame_pts_ticks(av_frame.get()) : AV_NOPTS_VALUE;
		int next_nr = pts != AV_NOPTS_VALUE ? std::max(0, (int)std::llround(pts / average_frame_duration)) + 1 : 0;
		return seek_frame(next_nr);
	}
	if (!skip && _load_from_cache(current_frame + 1)) {
		return true;
	}
	if (last_decoded_frame < 0 || last_decoded_frame != current_frame) {
		return seek_frame(current_frame + 1);
	}

	int next_frame_nr = current_frame + 1;
	int decoded = _decode_to_frame(next_frame_nr, false);
	if (decoded == 0 && at_eof && next_frame_nr >= frame_count) {
		return false;
	}

	if (!skip && frame_dirty) {
		_copy_frame_data();
	}
	current_frame = next_frame_nr;
	if (decoded < 0) {
		last_decoded_frame = -1; // Decoder state is unknown after an error, so the next frame needs a seek.
	} else {
		last_decoded_frame = next_frame_nr;
		_add_to_cache(current_frame);
	}
	return true;
}


Ref<Image> Video::generate_thumbnail_at_frame(int frame_nr) {
	if (!loaded) {
		_log_err("Not open");
		return Ref<Image>();
	}
	return seek_frame(frame_nr) ? generate_thumbnail_at_current_frame() : Ref<Image>();
}


Ref<Image> Video::generate_thumbnail_at_current_frame() {
	if (!loaded) {
		_log_err("Not open");
		return Ref<Image>();
	}

	// Creation of the thumbnail.
	AVPixelFormat source_pix_fmt = static_cast<AVPixelFormat>(av_frame->format);

	UniqueSwsCtx sws_ctx_thumb = make_unique_ffmpeg<SwsContext, SwsCtxDeleter>(
		sws_getContext(av_frame->width, av_frame->height, source_pix_fmt, // Source
					   resolution.x, resolution.y, AV_PIX_FMT_RGBA,		  // Target
					   SWS_FAST_BILINEAR, nullptr, nullptr, nullptr));

	if (!sws_ctx_thumb) {
		_log_err("Failed to create SWS context for RGBA conversion");
		return Ref<Image>();
	}

	UniqueAVFrame rgba_frame = make_unique_avframe();
	if (!rgba_frame) {
		_log_err("Failed to allocate AVFrame for RGBA data");
		return Ref<Image>();
	}
	rgba_frame->format = AV_PIX_FMT_RGBA;
	rgba_frame->width = resolution.x;
	rgba_frame->height = resolution.y;

	// Allocate buffer for the RGBA frame.
	int response = av_frame_get_buffer(rgba_frame.get(), 0); // Use default alignment (usually 32)
	if (response < 0) {
		FFmpeg::print_av_error("Video: Failed to allocate buffer for RGBA frame: ", response);
		return Ref<Image>();
	}

	sws_scale(sws_ctx_thumb.get(), (const uint8_t* const*)av_frame->data, av_frame->linesize, 0, resolution.y,
			  rgba_frame->data, rgba_frame->linesize);

	PackedByteArray pixel_data = PackedByteArray();
	int rgba_data_size = resolution.x * resolution.y * 4;
	pixel_data.resize(rgba_data_size);

	if (rgba_frame->linesize[0] == resolution.x * 4) {
		memcpy(pixel_data.ptrw(), rgba_frame->data[0], rgba_data_size);
	} else {
		// Handle potential padding in linesize.
		uint8_t* dest_ptr = pixel_data.ptrw();
		const uint8_t* src_ptr = rgba_frame->data[0];
		for (int y = 0; y < resolution.y; ++y) {
			memcpy(dest_ptr, src_ptr, resolution.x * 4);
			dest_ptr += resolution.x * 4;
			src_ptr += rgba_frame->linesize[0];
		}
	}

	Ref<Image> thumbnail_image =
		Image::create_from_data(resolution.x, resolution.y, false, Image::FORMAT_RGBA8, pixel_data);

	return thumbnail_image;
}

PackedInt32Array Video::get_streams(int stream_type) {
	if (!loaded) {
		_log_err("file is not open");
		return PackedInt32Array();
	}

	switch (stream_type) {
	case STREAM_VIDEO:
		return video_streams;
	case STREAM_AUDIO:
		return audio_streams;
	}

	_log_err("invalid stream type requested");
	return PackedInt32Array();
}


Dictionary Video::get_stream_metadata(int stream_index) {
	if (!loaded) {
		_log_err("file is not open");
		return Dictionary();
	}

	if (stream_index < 0 || stream_index >= av_format_ctx->nb_streams) {
		_log_err("invalid stream index");
		return Dictionary();
	}

	Dictionary dict = Dictionary();

	AVDictionaryEntry* entry = nullptr;
	while ((entry = av_dict_get(av_format_ctx->streams[stream_index]->metadata, "", entry, AV_DICT_IGNORE_SUFFIX))) {
		dict[entry->key] = entry->value;
	}

	if (!dict.has("title")) {
		dict.set("title", "");
	}
	if (!dict.has("language")) {
		dict.set("language", "");
	}
	return dict;
}


int Video::get_chapter_count() {
	if (!loaded) {
		_log_err("file is not open");
		return 0;
	}
	return av_format_ctx->nb_chapters;
}


float Video::get_chapter_start(int chapter_index) {
	if (!loaded) {
		_log_err("file is not open");
		return -1.0f;
	}
	if (chapter_index < 0 || chapter_index >= av_format_ctx->nb_chapters) {
		_log_err("invalid chapter index");
		return -1.0f;
	}
	AVChapter* chapter = av_format_ctx->chapters[chapter_index];
	return chapter->start * av_q2d(chapter->time_base);
}


float Video::get_chapter_end(int chapter_index) {
	if (!loaded) {
		_log_err("file is not open");
		return -1.0f;
	}
	if (chapter_index < 0 || chapter_index >= av_format_ctx->nb_chapters) {
		_log_err("invalid chapter index");
		return -1.0f;
	}
	AVChapter* chapter = av_format_ctx->chapters[chapter_index];
	return chapter->end * av_q2d(chapter->time_base);
}


Dictionary Video::get_chapter_metadata(int chapter_index) {
	if (!loaded) {
		_log_err("file is not open");
		return Dictionary();
	}
	if (chapter_index < 0 || chapter_index >= av_format_ctx->nb_chapters) {
		_log_err("invalid chapter index");
		return Dictionary();
	}
	Dictionary dict = Dictionary();
	AVDictionaryEntry* entry = nullptr;
	while ((entry = av_dict_get(av_format_ctx->chapters[chapter_index]->metadata, "", entry, AV_DICT_IGNORE_SUFFIX))) {
		dict[entry->key] = entry->value;
	}
	return dict;
}


int64_t Video::get_memory_usage() const {
	int64_t memory = 0;
	memory += file_buffer.size();
	if (y_data.is_valid()) {
		memory += y_data->get_data().size();
	}
	if (u_data.is_valid()) {
		memory += u_data->get_data().size();
	}
	if (v_data.is_valid()) {
		memory += v_data->get_data().size();
	}
	if (a_data.is_valid()) {
		memory += a_data->get_data().size();
	}
	for (const auto& pair : frame_cache_map) {
		if (pair.second) {
			memory += av_image_get_buffer_size(static_cast<AVPixelFormat>(pair.second->format), pair.second->width,
											   pair.second->height, 1);
		}
	}
	memory += keyframes.capacity() * sizeof(Keyframe);

	if (avio_ctx_buffer) {
		memory += FFmpeg::AVIO_CTX_BUFFER_SIZE;
	}
	if (av_frame && av_frame->width > 0 && av_frame->height > 0) {
		memory += av_image_get_buffer_size(static_cast<AVPixelFormat>(av_frame->format), av_frame->width,
										   av_frame->height, 1);
	}
	if (av_next_frame && av_next_frame->width > 0 && av_next_frame->height > 0) {
		memory += av_image_get_buffer_size(static_cast<AVPixelFormat>(av_next_frame->format), av_next_frame->width,
										   av_next_frame->height, 1);
	}
	if (using_sws && av_sws_frame && av_sws_frame->width > 0 && av_sws_frame->height > 0) {
		memory += av_image_get_buffer_size(static_cast<AVPixelFormat>(av_sws_frame->format), av_sws_frame->width,
										   av_sws_frame->height, 1);
	}
	return memory;
}


void Video::_copy_frame_data() {
	frame_dirty = false;
	if (av_frame->data[0] == nullptr) {
		_log_err("Frame is empty");
		return;
	}

	if (using_sws) {
		av_sws_frame->format = has_alpha ? AV_PIX_FMT_YUVA420P : AV_PIX_FMT_YUV420P;
		av_sws_frame->width = resolution.x;
		av_sws_frame->height = resolution.y;
		av_frame_get_buffer(av_sws_frame.get(), 0);
		sws_scale_frame(sws_ctx.get(), av_sws_frame.get(), av_frame.get());

		memcpy(y_data->ptrw(), av_sws_frame->data[0], y_data->get_size().x * y_data->get_size().y);
		memcpy(u_data->ptrw(), av_sws_frame->data[1], u_data->get_size().x * u_data->get_size().y);
		memcpy(v_data->ptrw(), av_sws_frame->data[2], v_data->get_size().x * v_data->get_size().y);

		if (has_alpha) {
			memcpy(a_data->ptrw(), av_sws_frame->data[3], a_data->get_size().x * a_data->get_size().y);
		}
		av_frame_unref(av_sws_frame.get());
	} else {
		memcpy(y_data->ptrw(), av_frame->data[0], y_data->get_size().x * y_data->get_size().y);
		memcpy(u_data->ptrw(), av_frame->data[1], u_data->get_size().x * u_data->get_size().y);
		memcpy(v_data->ptrw(), av_frame->data[2], v_data->get_size().x * v_data->get_size().y);

		if (has_alpha) {
			memcpy(a_data->ptrw(), av_frame->data[3], a_data->get_size().x * a_data->get_size().y);
		}
	}
}

int Video::_seek_frame(int frame_nr) {
	avcodec_flush_buffers(av_codec_ctx.get());
	if (frame_nr == 0 && ts_format) {
		// Timestamp seeks in TS formats can skip past the first keyframe, so rewind by bytes instead.
		return av_seek_frame(av_format_ctx.get(), -1, 0, AVSEEK_FLAG_BYTE);
	}
	frame_timestamp = (int64_t)(frame_nr * average_frame_duration);
	int64_t target_timestamp =
		av_rescale_q(start_time_video + frame_timestamp, AVRational{1, 10000000}, av_stream->time_base);
	if (av_stream->start_time != AV_NOPTS_VALUE) { // Leading gap frames come before the first video frame.
		target_timestamp = std::max(target_timestamp, av_stream->start_time);
	}

	// Find the exact keyframe to jump to using binary search on our custom index.
	const Keyframe* keyframe = _find_keyframe(target_timestamp);
	if (keyframe) {
		int response = av_seek_frame(av_format_ctx.get(), av_stream->index, keyframe->pts, AVSEEK_FLAG_BACKWARD);
		if (response >= 0) {
			return response;
		}
	}
	// Fallback to standard seeking if the index lookup fails for some reason or can't be trusted.
	int response = av_seek_frame(av_format_ctx.get(), av_stream->index, target_timestamp, AVSEEK_FLAG_BACKWARD);
	if (response >= 0) {
		_populate_keyframes(); // The demuxer could have indexed more while seeking.
	}
	return response;
}

int Video::_decode_to_frame(int frame_nr, bool skip_non_ref) {
	auto set_skip_non_ref = [&](bool skip) {
		AVDiscard discard = skip ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
		skip_non_ref = skip;
		av_codec_ctx->skip_loop_filter = discard;
		av_codec_ctx->skip_idct = discard;
		av_codec_ctx->skip_frame = discard;
	};
	const int64_t target_ts = _get_frame_end_ticks(frame_nr);
	const int64_t full_decode_ts = (int64_t)((frame_nr - _get_discard_margin()) * average_frame_duration);
	const int max_attempts = 10;
	int64_t discarded_ts = AV_NOPTS_VALUE; // Latest packet that got sent while discarding.
	int attempts = 0;
	int decoded = 0;

	// The decoder runs behind the packets, so go by the packets to stop discarding in time.
	auto on_send = [&](const AVPacket* packet) {
		if (!skip_non_ref) {
			return;
		}
		int64_t packet_pts = packet->pts == AV_NOPTS_VALUE ? packet->dts : packet->pts;
		if (packet_pts == AV_NOPTS_VALUE || _get_ticks(packet_pts) >= full_decode_ts) {
			set_skip_non_ref(false); // Without a timestamp we can't tell, so everything from here gets decoded.
		} else {
			discarded_ts = std::max(discarded_ts, _get_ticks(packet_pts));
		}
	};

	set_skip_non_ref(skip_non_ref);
	while (true) {
		if (av_next_frame->data[0] == nullptr) {
			if (at_eof) {
				break;
			}
			int response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index,
											 av_next_frame.get(), av_packet.get(), on_send);
			if (response == AVERROR_EOF) {
				at_eof = true;
				break;
			} else if (response < 0) {
				bool recoverable =
					response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK) || response == AVERROR_INVALIDDATA;
				if (recoverable && ++attempts <= max_attempts) {
					continue;
				}
				FFmpeg::print_av_error("Video: Couldn't decode frame!", response);
				decoded = -1;
				break;
			}
			attempts = 0;
		}

		int64_t pts = _get_frame_pts_ticks(av_next_frame.get());
		bool has_frame = av_frame->data[0] != nullptr;
		if (pts == AV_NOPTS_VALUE && has_frame) {
			int64_t previous_pts = _get_frame_pts_ticks(av_frame.get());
			if (previous_pts != AV_NOPTS_VALUE) {
				pts = previous_pts + (int64_t)average_frame_duration;
				av_next_frame->best_effort_timestamp = std::llround((pts + start_time_video) / stream_time_base_video);
			}
		}
		// Without timestamps we can only count frames.
		bool past_target = pts == AV_NOPTS_VALUE ? decoded >= frame_nr - last_decoded_frame : pts > target_ts;
		if (past_target && has_frame) {
			break;
		}
		av_frame_unref(av_frame.get());
		av_frame_move_ref(av_frame.get(), av_next_frame.get());
		frame_dirty = true;
		decoded++;

		if (skip_non_ref && (pts == AV_NOPTS_VALUE || pts >= full_decode_ts))
			set_skip_non_ref(false);
	}
	set_skip_non_ref(false);
	av_packet_unref(av_packet.get());
	// A packet after our frame got discarded, it could have been the one for the target.
	if (decoded >= 0 && discarded_ts > _get_frame_pts_ticks(av_frame.get())) {
		return AVERROR(EAGAIN);
	}
	return decoded;
}

const Keyframe* Video::_find_keyframe(int64_t target_timestamp) const {
	// Past the end of the index there could be keyframes we don't know about yet.
	if (keyframes.empty() || target_timestamp > index_end_pts) {
		return nullptr;
	}
	auto keyframe_pos = std::upper_bound(keyframes.begin(), keyframes.end(), target_timestamp,
										 [](int64_t ts, const Keyframe& keyframe) { return ts < keyframe.pts; });
	if (keyframe_pos != keyframes.begin()) {
		--keyframe_pos; // The keyframe right before or at our target timestamp.
	}
	// TS formats only index the keyframes they ran into while seeking, so only nearby ones can be trusted.
	if (ts_format &&
		(keyframe_pos->pts > target_timestamp || (target_timestamp - keyframe_pos->pts) * stream_time_base_video >
													 std::max(1, smart_seek_threshold) * average_frame_duration)) {
		return nullptr;
	}
	return &*keyframe_pos;
}

int64_t Video::_get_frame_pts_ticks(const AVFrame* frame) const {
	int64_t pts = frame->best_effort_timestamp == AV_NOPTS_VALUE ? frame->pts : frame->best_effort_timestamp;
	return pts == AV_NOPTS_VALUE ? AV_NOPTS_VALUE : _get_ticks(pts);
}


void Video::_populate_keyframes() {
#if LIBAVFORMAT_VERSION_INT >= AV_VERSION_INT(58, 44, 100)
	int entries_count = avformat_index_get_entries_count(av_stream);
	if (entries_count == keyframe_index_size) {
		return; // Nothing new got indexed since the last scan.
	}
	keyframe_index_size = entries_count;
	keyframes.clear();
	if (entries_count > 0) {
		index_end_pts = avformat_index_get_entry(av_stream, entries_count - 1)->timestamp;
		keyframes.reserve(entries_count);
		for (int i = 0; i < entries_count; i++) {
			const AVIndexEntry* entry = avformat_index_get_entry(av_stream, i);
			if (entry && (entry->flags & AVINDEX_KEYFRAME)) {
				keyframes.push_back({entry->timestamp, entry->pos});
			}
		}
	}
	if (keyframes.size() < 3) {
		keyframes.clear();
	} else if (!std::is_sorted(keyframes.begin(), keyframes.end(),
							   [](const Keyframe& first, const Keyframe& second) { return first.pts < second.pts; })) {
		std::sort(keyframes.begin(), keyframes.end(),
				  [](const Keyframe& first, const Keyframe& second) { return first.pts < second.pts; });
	}
#endif
}

int Video::_get_discard_margin() const {
	int effective_threads = 1;
	if (av_codec_ctx && (av_codec_ctx->thread_type & FF_THREAD_FRAME)) {
		effective_threads = av_codec_ctx->thread_count > 0 ? av_codec_ctx->thread_count
														   : std::min(16, OS::get_singleton()->get_processor_count());
	}
	int b_frame_delay = av_codec_ctx ? av_codec_ctx->has_b_frames : 0;
	return std::max(8, effective_threads + b_frame_delay + 4);
}

void Video::_add_to_cache(int frame_nr) {
	if (max_cache_size <= 0) {
		return;
	}
	// Check if cached already.
	if (frame_cache_map.find(frame_nr) != frame_cache_map.end()) {
		return;
	}
	// Create a new ref-counted frame.
	AVFrame* new_frame = av_frame_alloc();
	if (!new_frame) {
		return;
	} else if (av_frame_ref(new_frame, av_frame.get()) < 0) {
		av_frame_free(&new_frame);
		return;
	}
	frame_cache_map[frame_nr] = new_frame;
	frame_cache_queue.push_back(frame_nr);

	// Checking/Fixing max size.
	while (frame_cache_queue.size() > max_cache_size) {
		int oldest_frame_nr = frame_cache_queue.front();
		frame_cache_queue.pop_front();

		auto it = frame_cache_map.find(oldest_frame_nr);
		if (it != frame_cache_map.end()) {
			av_frame_free(&it->second);
			frame_cache_map.erase(it);
		}
	}
}


bool Video::_load_from_cache(int frame_nr, bool copy_data) {
	auto it = frame_cache_map.find(frame_nr);
	if (it == frame_cache_map.end()) {
		return false;
	}
	av_frame_unref(av_frame.get());
	if (av_frame_ref(av_frame.get(), it->second) < 0) {
		return false;
	}
	current_frame = frame_nr;
	if (copy_data) {
		_copy_frame_data();
	} else {
		frame_dirty = true;
	}
	return true;
}


void Video::_clear_cache() {
	for (auto& pair : frame_cache_map) {
		av_frame_free(&pair.second);
	}
	frame_cache_map.clear();
	frame_cache_queue.clear();
}


void Video::_bind_methods() {
	ClassDB::bind_static_method("Video", D_METHOD("get_duration", "video_path"), &Video::get_duration);

	ClassDB::bind_method(D_METHOD("open", "video_path"), &Video::open);
	ClassDB::bind_method(D_METHOD("close"), &Video::close);

	ClassDB::bind_method(D_METHOD("is_open"), &Video::is_open);

	ClassDB::bind_method(D_METHOD("seek_frame", "frame_nr"), &Video::seek_frame);
	ClassDB::bind_method(D_METHOD("seek_frame_fast", "frame_nr"), &Video::seek_frame_fast);
	ClassDB::bind_method(D_METHOD("next_frame", "skip"), &Video::next_frame);

	ClassDB::bind_method(D_METHOD("get_streams", "stream_type"), &Video::get_streams);
	ClassDB::bind_method(D_METHOD("get_stream_metadata", "stream_index"), &Video::get_stream_metadata);

	ClassDB::bind_method(D_METHOD("get_chapter_count"), &Video::get_chapter_count);
	ClassDB::bind_method(D_METHOD("get_chapter_start", "chapter_index"), &Video::get_chapter_start);
	ClassDB::bind_method(D_METHOD("get_chapter_end", "chapter_index"), &Video::get_chapter_end);
	ClassDB::bind_method(D_METHOD("get_chapter_metadata", "chapter_index"), &Video::get_chapter_metadata);

	ClassDB::bind_method(D_METHOD("generate_thumbnail_at_frame", "frame_nr"), &Video::generate_thumbnail_at_frame);
	ClassDB::bind_method(D_METHOD("generate_thumbnail_at_current_frame"), &Video::generate_thumbnail_at_current_frame);

	ClassDB::bind_method(D_METHOD("set_sws_flag_bilinear"), &Video::set_sws_flag_bilinear);
	ClassDB::bind_method(D_METHOD("set_sws_flag_bicubic"), &Video::set_sws_flag_bicubic);

	ClassDB::bind_method(D_METHOD("set_smart_seek_threshold", "frames"), &Video::set_smart_seek_threshold);
	ClassDB::bind_method(D_METHOD("set_cache_size", "size"), &Video::set_cache_size);

	ClassDB::bind_method(D_METHOD("get_y_data"), &Video::get_y_data);
	ClassDB::bind_method(D_METHOD("get_u_data"), &Video::get_u_data);
	ClassDB::bind_method(D_METHOD("get_v_data"), &Video::get_v_data);
	ClassDB::bind_method(D_METHOD("get_a_data"), &Video::get_a_data);

	ClassDB::bind_method(D_METHOD("get_audio"), &Video::get_audio);

	// Metadata getters
	ClassDB::bind_method(D_METHOD("get_video_path"), &Video::get_video_path);

	ClassDB::bind_method(D_METHOD("get_resolution"), &Video::get_resolution);
	ClassDB::bind_method(D_METHOD("get_actual_resolution"), &Video::get_actual_resolution);

	ClassDB::bind_method(D_METHOD("get_width"), &Video::get_width);
	ClassDB::bind_method(D_METHOD("get_height"), &Video::get_height);
	ClassDB::bind_method(D_METHOD("get_actual_width"), &Video::get_actual_width);
	ClassDB::bind_method(D_METHOD("get_actual_height"), &Video::get_actual_height);

	ClassDB::bind_method(D_METHOD("get_padding"), &Video::get_padding);
	ClassDB::bind_method(D_METHOD("get_rotation"), &Video::get_rotation);
	ClassDB::bind_method(D_METHOD("get_interlaced"), &Video::get_interlaced);
	ClassDB::bind_method(D_METHOD("get_frame_count"), &Video::get_frame_count);
	ClassDB::bind_method(D_METHOD("get_current_frame"), &Video::get_current_frame);
	ClassDB::bind_method(D_METHOD("get_last_decoded_frame"), &Video::get_last_decoded_frame);

	ClassDB::bind_method(D_METHOD("get_sar"), &Video::get_sar);
	ClassDB::bind_method(D_METHOD("get_framerate"), &Video::get_framerate);

	ClassDB::bind_method(D_METHOD("get_video_codec"), &Video::get_video_codec);
	ClassDB::bind_method(D_METHOD("get_video_bitrate"), &Video::get_video_bitrate);
	ClassDB::bind_method(D_METHOD("get_b_frames"), &Video::get_b_frames);

	ClassDB::bind_method(D_METHOD("get_pixel_format"), &Video::get_pixel_format);
	ClassDB::bind_method(D_METHOD("get_color_profile"), &Video::get_color_profile);

	ClassDB::bind_method(D_METHOD("get_has_alpha"), &Video::get_has_alpha);

	ClassDB::bind_method(D_METHOD("is_full_color_range"), &Video::is_full_color_range);
	ClassDB::bind_method(D_METHOD("is_using_sws"), &Video::is_using_sws);

	ClassDB::bind_method(D_METHOD("get_memory_usage"), &Video::get_memory_usage);
}
