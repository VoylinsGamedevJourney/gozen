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
			close();
			av_free(avio_ctx_buffer);
			avio_ctx_buffer = nullptr;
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

		if (!avcodec_find_decoder(av_codec_params->codec_id))
			continue;

		if (av_codec_params->codec_type == AVMEDIA_TYPE_VIDEO &&
			!(av_format_ctx->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC))
			video_streams.append(i);
		else if (av_codec_params->codec_type == AVMEDIA_TYPE_AUDIO)
			audio_streams.append(i);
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
	av_sws_frame = make_unique_avframe();
	if (!av_packet || !av_frame || !av_sws_frame) {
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
	if (av_frame->flags & AV_FRAME_FLAG_INTERLACED)
		interlaced = av_frame->flags & AV_FRAME_FLAG_TOP_FIELD_FIRST ? 1 : 2;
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

		if (guessed_rate > 0.1)
			framerate = guessed_rate;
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
	if (av_stream->start_time != AV_NOPTS_VALUE) {
		start_time_video = (int64_t)(av_stream->start_time * stream_time_base_video);
	} else {
		start_time_video = 0;
	}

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

		// We will use av_hw_frame to convert the frame data to as we won't use keyframe_pos anyway without hw decoding.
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
			if (temp_rational.num != av_stream->time_base.num || temp_rational.num != av_stream->time_base.num) {
				duration =
					std::ceil(static_cast<double>(duration) * av_q2d(temp_rational) / av_q2d(av_stream->time_base));
			}
		}
		av_stream->duration = duration;
	}

	if (av_stream->nb_frames > 0) {
		frame_count = av_stream->nb_frames;
	} else {
		frame_count = static_cast<int>(
			std::round((static_cast<double>(duration) / static_cast<double>(AV_TIME_BASE)) * framerate));
	}

	loaded = true;
	current_frame = 0;
	last_decoded_frame = 0;

	if (av_frame->best_effort_timestamp == AV_NOPTS_VALUE) {
		current_pts = av_frame->pts;
	} else {
		current_pts = av_frame->best_effort_timestamp;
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

	loaded = false;
	current_frame = -1;
	last_decoded_frame = -1;

	av_packet.reset();
	av_frame.reset();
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
	} else if (current_frame == frame_nr || _load_from_cache(frame_nr)) {
		return true;
	}

	int response = 0;
	int attempts = 0;
	int decode_difference = frame_nr - last_decoded_frame;

	if (decode_difference == 1) {
		current_frame = last_decoded_frame;
		return next_frame(false);
	}

	const int discard_margin = _get_discard_margin();
	const int seek_overhead_frames = 16;
	int keyframe_distance_to_target = frame_nr;
	bool has_keyframe_distance = false;
	bool should_forward_decode = decode_difference > 1 && decode_difference <= smart_seek_threshold;

	if (decode_difference > 1) {
		if (keyframes.empty()) {
			_populate_keyframes();
		}
		if (!keyframes.empty()) {
			int64_t target_timestamp = av_rescale_q(start_time_video + (int64_t)(frame_nr * average_frame_duration),
													AVRational{1, 10000000}, av_stream->time_base);
			auto keyframe_pos =
				std::upper_bound(keyframes.begin(), keyframes.end(), target_timestamp,
								 [](int64_t ts, const Keyframe& keyframe) { return ts < keyframe.pts; });
			if (keyframe_pos != keyframes.begin()) {
				--keyframe_pos;
			}
			int keyframe_frame_nr =
				std::round(((keyframe_pos->pts * stream_time_base_video) - start_time_video) / average_frame_duration);
			keyframe_distance_to_target = frame_nr - keyframe_frame_nr;
			has_keyframe_distance = true;

			// keyframe is too close to last_decoded_frame to justify flushing the decoder.
			if (!should_forward_decode && keyframe_frame_nr <= last_decoded_frame + seek_overhead_frames) {
				should_forward_decode = true;
			}
		}
	}

	if (should_forward_decode) {
		UniqueAVFrame temp_frame = make_unique_avframe();
		if (!temp_frame) {
			return _log_err("Couldn't allocate frame for forward seek");
		}

		AVDiscard original_skip_loop_filter = av_codec_ctx->skip_loop_filter;
		AVDiscard original_skip_frame = av_codec_ctx->skip_frame;
		AVDiscard original_skip_idct = av_codec_ctx->skip_idct;
		bool using_discard = decode_difference > discard_margin;

		if (using_discard) {
			av_codec_ctx->skip_loop_filter = AVDISCARD_NONREF;
			av_codec_ctx->skip_idct = AVDISCARD_NONREF;
			av_codec_ctx->skip_frame = AVDISCARD_NONREF;
		}

		bool frame_found = false;
		bool reached_target = false;
		int forward_attempts = 0;

		while (true) {
			response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, temp_frame.get(),
										 av_packet.get());
			if (response != 0) {
				if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
					if (forward_attempts > 10) {
						FFmpeg::print_av_error("Video: Reached max attempts during forward seek!", response);
						break;
					}
					forward_attempts++;
					continue;
				} else if (response == AVERROR_EOF) {
					break;
				}

				FFmpeg::print_av_error("Video: Problem happened getting frame in forward seek! ", response);
				break;
			}

			forward_attempts = 0;
			av_frame_unref(av_frame.get());
			av_frame_move_ref(av_frame.get(), temp_frame.get());
			frame_found = true;

			int64_t decoded_pts =
				av_frame->best_effort_timestamp == AV_NOPTS_VALUE ? av_frame->pts : av_frame->best_effort_timestamp;
			int decoded_frame_nr = 0;
			if (decoded_pts == AV_NOPTS_VALUE) {
				decoded_frame_nr = last_decoded_frame + 1;
			} else {
				current_pts = decoded_pts;
				decoded_frame_nr =
					std::round(((current_pts * stream_time_base_video) - start_time_video) / average_frame_duration);
			}
			last_decoded_frame = decoded_frame_nr;

			if (using_discard && decoded_frame_nr >= frame_nr - discard_margin) {
				av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
				av_codec_ctx->skip_frame = original_skip_frame;
				av_codec_ctx->skip_idct = original_skip_idct;
				using_discard = false;
			}

			if (decoded_frame_nr >= frame_nr) {
				reached_target = true;
				break;
			}
		}

		if (using_discard) {
			av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
			av_codec_ctx->skip_frame = original_skip_frame;
			av_codec_ctx->skip_idct = original_skip_idct;
		}

		if (reached_target || (response == AVERROR_EOF && frame_found)) {
			_copy_frame_data();
			_add_to_cache(frame_nr);
			current_frame = frame_nr;
			last_decoded_frame = current_frame;
			return true;
		}
		if (response == AVERROR_EOF && !frame_found && current_frame == last_decoded_frame) {
			_copy_frame_data();
			current_frame = frame_nr;
			return true;
		}
	}

	// Video seeking.
	if ((response = _seek_frame(frame_nr)) < 0)
		return _log_err("Couldn't seek");

	UniqueAVFrame temp_frame = make_unique_avframe();
	bool frame_found = false;

	// Skip non-reference frames during catch-up decoding to improve performance.
	AVDiscard original_skip_loop_filter = av_codec_ctx->skip_loop_filter;
	AVDiscard original_skip_frame = av_codec_ctx->skip_frame;
	AVDiscard original_skip_idct = av_codec_ctx->skip_idct;
	bool using_discard =
		frame_nr > discard_margin && (!has_keyframe_distance || keyframe_distance_to_target > discard_margin);

	if (using_discard) {
		av_codec_ctx->skip_loop_filter = AVDISCARD_NONREF;
		av_codec_ctx->skip_idct = AVDISCARD_NONREF;
		av_codec_ctx->skip_frame = AVDISCARD_NONREF;
	}

	while (true) {
		if ((response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, temp_frame.get(),
										  av_packet.get()))) {
			if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
				if (attempts > 10) {
					FFmpeg::print_av_error("Video: Reached max attempts trying to get first frame!", response);
					break;
				}
				attempts++;
				continue;
			} else if (response == AVERROR_EOF) {
				_log_err("End of file reached during seek!");
				if (frame_found) {
					av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
					av_codec_ctx->skip_frame = original_skip_frame;
					av_codec_ctx->skip_idct = original_skip_idct;
					using_discard = false;
					_copy_frame_data();
				}
				break;
			}

			FFmpeg::print_av_error("Video: Problem happened getting frame in seek_frame! ", response);
			response = 1;
			break;
		}

		av_frame_unref(av_frame.get());
		av_frame_move_ref(av_frame.get(), temp_frame.get());
		frame_found = true;

		// Get frame pts.
		if (av_frame->best_effort_timestamp == AV_NOPTS_VALUE) {
			current_pts = av_frame->pts;
		} else {
			current_pts = av_frame->best_effort_timestamp;
		}

		if (current_pts == AV_NOPTS_VALUE) {
			continue;
		}

		int decoded_frame_nr =
			std::round(((current_pts * stream_time_base_video) - start_time_video) / average_frame_duration);

		// If we are getting close to the target frame, stop skipping non-reference frames
		// so we don't overshoot the exact target if keyframe_pos happens to be a B-frame.
		if (using_discard && decoded_frame_nr >= frame_nr - discard_margin) {
			av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
			av_codec_ctx->skip_frame = original_skip_frame;
			av_codec_ctx->skip_idct = original_skip_idct;
			using_discard = false;
		}

		if (decoded_frame_nr >= frame_nr) {
			if (using_discard) {
				av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
				av_codec_ctx->skip_frame = original_skip_frame;
				av_codec_ctx->skip_idct = original_skip_idct;
				using_discard = false;
			}
			_copy_frame_data();
			_add_to_cache(frame_nr);
			break;
		}
	}
	if (using_discard) {
		av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
		av_codec_ctx->skip_frame = original_skip_frame;
		av_codec_ctx->skip_idct = original_skip_idct;
	}

	current_frame = frame_nr;
	last_decoded_frame = current_frame;

	if (!frame_found) {
		av_frame_unref(av_frame.get());
		av_packet_unref(av_packet.get());

		return false;
	}
	return true;
}

bool Video::next_frame(bool skip) {
	if (!loaded) {
		return false;
	} else if (!skip && _load_from_cache(current_frame + 1)) {
		return true;
	} else if (last_decoded_frame != current_frame) {
		return seek_frame(current_frame + 1);
	}

	UniqueAVFrame temp_frame = make_unique_avframe();
	int response =
		FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, temp_frame.get(), av_packet.get());

	if (response < 0 && response != AVERROR_EOF) {
		FFmpeg::print_av_error("Video: Error in next_frame", response);
	}

	if (response == 0) {
		av_frame_unref(av_frame.get());
		av_frame_ref(av_frame.get(), temp_frame.get());

		if (av_frame->best_effort_timestamp == AV_NOPTS_VALUE)
			current_pts = av_frame->pts;
		else
			current_pts = av_frame->best_effort_timestamp;

		if (!skip)
			_copy_frame_data();
	}

	current_frame++;
	last_decoded_frame = current_frame;
	if (response == 0) { // ALWAYS cache frames (even if skipped visually).
		_add_to_cache(current_frame);
	}

	return true;
}


Ref<Image> Video::generate_thumbnail_at_frame(int frame_nr) {
	// This is identical to the seek_frame() function, but instead of copying
	// the data to Y,U,V we create an RGBA Image.
	if (!loaded) {
		_log_err("Not open");
		return Ref<Image>();
	}

	int response = 0;
	bool frame_found = false;
	int attempts = 0;

	if ((response = _seek_frame(frame_nr)) < 0) {
		_log_err("Couldn't seek");
		return Ref<Image>();
	}

	UniqueAVFrame temp_frame = make_unique_avframe();

	AVDiscard original_skip_loop_filter = av_codec_ctx->skip_loop_filter;
	AVDiscard original_skip_frame = av_codec_ctx->skip_frame;
	AVDiscard original_skip_idct = av_codec_ctx->skip_idct;
	int discard_margin = _get_discard_margin();

	av_codec_ctx->skip_loop_filter = AVDISCARD_NONREF;
	av_codec_ctx->skip_idct = AVDISCARD_NONREF;
	av_codec_ctx->skip_frame = AVDISCARD_NONREF;

	while (true) {
		response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, temp_frame.get(),
									 av_packet.get());
		if (response) {
			if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
				if (attempts > 10) {
					FFmpeg::print_av_error("Video: Reached max attempts trying to get first frame!", response);
					break;
				}
				attempts++;
				continue;
			} else if (response == AVERROR_EOF) {
				_log_err("End of file reached! Using last decoded frame.");
				break;
			}

			FFmpeg::print_av_error("Video: Problem happened getting frame in seek_frame! ", response);
			response = 1;
			break;
		}

		av_frame_unref(av_frame.get());
		av_frame_ref(av_frame.get(), temp_frame.get());
		frame_found = true;

		// Get frame pts.
		current_pts =
			av_frame->best_effort_timestamp == AV_NOPTS_VALUE ? av_frame->pts : av_frame->best_effort_timestamp;
		if (current_pts == AV_NOPTS_VALUE)
			continue;

		int decoded_frame_nr =
			std::round(((current_pts * stream_time_base_video) - start_time_video) / average_frame_duration);

		if (decoded_frame_nr >= frame_nr - discard_margin) {
			av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
			av_codec_ctx->skip_frame = original_skip_frame;
			av_codec_ctx->skip_idct = original_skip_idct;
		}

		if (decoded_frame_nr >= frame_nr) {
			av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
			av_codec_ctx->skip_frame = original_skip_frame;
			av_codec_ctx->skip_idct = original_skip_idct;
			_copy_frame_data();
			current_frame = decoded_frame_nr;
			last_decoded_frame = current_frame;
			break;
		}
	}

	av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
	av_codec_ctx->skip_frame = original_skip_frame;
	av_codec_ctx->skip_idct = original_skip_idct;

	if (!frame_found) {
		av_frame_unref(av_frame.get());
		av_packet_unref(av_packet.get());

		return Ref<Image>();
	}

	return generate_thumbnail_at_current_frame();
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

	if (!dict.has("title"))
		dict.set("title", "");
	if (!dict.has("language"))
		dict.set("language", "");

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
	if (y_data.is_valid())
		memory += y_data->get_data().size();
	if (u_data.is_valid())
		memory += u_data->get_data().size();
	if (v_data.is_valid())
		memory += v_data->get_data().size();
	if (a_data.is_valid())
		memory += a_data->get_data().size();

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
	if (using_sws && av_sws_frame && av_sws_frame->width > 0 && av_sws_frame->height > 0) {
		memory += av_image_get_buffer_size(static_cast<AVPixelFormat>(av_sws_frame->format), av_sws_frame->width,
										   av_sws_frame->height, 1);
	}
	return memory;
}


void Video::_copy_frame_data() {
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

		if (has_alpha)
			memcpy(a_data->ptrw(), av_sws_frame->data[3], a_data->get_size().x * a_data->get_size().y);

		av_frame_unref(av_sws_frame.get());
	} else {
		memcpy(y_data->ptrw(), av_frame->data[0], y_data->get_size().x * y_data->get_size().y);
		memcpy(u_data->ptrw(), av_frame->data[1], u_data->get_size().x * u_data->get_size().y);
		memcpy(v_data->ptrw(), av_frame->data[2], v_data->get_size().x * v_data->get_size().y);

		if (has_alpha)
			memcpy(a_data->ptrw(), av_frame->data[3], a_data->get_size().x * a_data->get_size().y);
	}
}

int Video::_seek_frame(int frame_nr) {
	avcodec_flush_buffers(av_codec_ctx.get());
	frame_timestamp = (int64_t)(frame_nr * average_frame_duration);
	int64_t target_timestamp =
		av_rescale_q(start_time_video + frame_timestamp, AVRational{1, 10000000}, av_stream->time_base);

	// Find the exact keyframe to jump to using binary search on our custom index.
	if (!keyframes.empty()) {
		auto keyframe_pos = std::upper_bound(keyframes.begin(), keyframes.end(), target_timestamp,
											 [](int64_t ts, const Keyframe& kf) { return ts < kf.pts; });
		if (keyframe_pos != keyframes.begin()) {
			--keyframe_pos; // The keyframe right before or at our target timestamp.
		}

		int response = av_seek_frame(av_format_ctx.get(), av_stream->index, keyframe_pos->pts, AVSEEK_FLAG_BACKWARD);
		if (response >= 0) {
			return response;
		}
	}
	// Fallback to standard seeking if the index lookup fails for some reason.
	int response = av_seek_frame(av_format_ctx.get(), av_stream->index, target_timestamp, AVSEEK_FLAG_BACKWARD);
	if (response >= 0 && keyframes.empty()) {
		_populate_keyframes();
	}
	return response;
}


void Video::_populate_keyframes() {
#if LIBAVFORMAT_VERSION_INT >= AV_VERSION_INT(58, 44, 100)
	keyframes.clear();
	int entries_count = avformat_index_get_entries_count(av_stream);
	if (entries_count > 0) {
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


bool Video::_load_from_cache(int frame_nr) {
	auto it = frame_cache_map.find(frame_nr);
	if (it == frame_cache_map.end()) {
		return false;
	}

	av_frame_unref(av_frame.get());
	if (av_frame_ref(av_frame.get(), it->second) < 0) {
		return false;
	}

	// Updating PTS.
	current_frame = frame_nr;
	if (av_frame->best_effort_timestamp == AV_NOPTS_VALUE) {
		current_pts = av_frame->pts;
	} else {
		current_pts = av_frame->best_effort_timestamp;
	}
	_copy_frame_data();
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
