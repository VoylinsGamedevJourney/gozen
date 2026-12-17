#include "video_thumbnailer.hpp"


int VideoThumbnailer::generate_thumb_sheets(const String& video_path, const String& output_dir,
											int target_sheet_index) {
	if (cancel_requested.load()) {
		return ERR_SKIP;
	}

	_close();

	video_file_path = video_path;

	String output_folder = output_dir;
	if (output_folder.is_empty()) {
		output_folder = OS::get_singleton()->get_cache_dir().path_join("gozen").path_join("clip_previews");
	} else if (output_folder.begins_with("user://") || output_folder.begins_with("res://")) {
		output_folder = ProjectSettings::get_singleton()->globalize_path(output_folder);
	}

	if (!DirAccess::dir_exists_absolute(output_folder)) {
		Error dir_err = DirAccess::make_dir_recursive_absolute(output_folder);
		if (dir_err != OK && dir_err != ERR_ALREADY_EXISTS) {
			_log_err(String("Couldn't create thumbnail sheet output directory at '") + output_folder + String("'"));
			return dir_err;
		}
	}

	// Allocate video file context.
	AVFormatContext* temp_format_ctx = nullptr;
	String actual_path = video_file_path;
	if (actual_path.begins_with("user://")) {
		actual_path = ProjectSettings::get_singleton()->globalize_path(actual_path);
	}
	CharString local_path = actual_path.utf8();

	if (actual_path.begins_with("res://")) {
		if (!(temp_format_ctx = avformat_alloc_context())) {
			_log_err("Failed to allocate AVFormatContext");
			return ERR_CANT_CREATE;
		}
		file_buffer = FileAccess::get_file_as_bytes(video_file_path);
		if (file_buffer.is_empty()) {
			avformat_free_context(temp_format_ctx);
			_close();
			_log_err(String("Couldn't load file from res:// at path '") + video_file_path + String("'"));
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
			_close();
			_log_err("Failed to create avio_ctx");
			return ERR_CANT_CREATE;
		}

		temp_format_ctx->pb = avio_ctx.get();
		if (avformat_open_input(&temp_format_ctx, nullptr, nullptr, nullptr) != 0) {
			_close();
			_log_err("Failed to open input from memory buffer");
			return ERR_CANT_OPEN;
		}
	} else if (avformat_open_input(&temp_format_ctx, local_path.get_data(), nullptr, nullptr)) {
		_close();
		_log_err("Couldn't open video");
		return ERR_CANT_OPEN;
	}

	av_format_ctx = make_unique_ffmpeg<AVFormatContext, AVFormatCtxInputDeleter>(temp_format_ctx);

	// Speed up stream info extraction for large files so the editor doesn't freeze.
	av_format_ctx->probesize = 5000000;						// 5 MB.
	av_format_ctx->max_analyze_duration = 2 * AV_TIME_BASE; // 2 seconds.

	if (avformat_find_stream_info(av_format_ctx.get(), nullptr) < 0) {
		_close();
		_log_err("Couldn't find stream info");
		return ERR_CANT_OPEN;
	}

	for (unsigned int i = 0; i < av_format_ctx->nb_streams; i++) {
		AVCodecParameters* codec_params = av_format_ctx->streams[i]->codecpar;

		if (!avcodec_find_decoder(codec_params->codec_id)) {
			av_format_ctx->streams[i]->discard = AVDISCARD_ALL;
			continue;
		} else if (!av_stream && codec_params->codec_type == AVMEDIA_TYPE_VIDEO &&
				   !(av_format_ctx->streams[i]->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
			av_stream = av_format_ctx->streams[i];

			AVDictionaryEntry* rotate_tag = av_dict_get(av_stream->metadata, "rotate", nullptr, 0);
			int raw_rotation = rotate_tag ? atoi(rotate_tag->value) : 0;
			if (raw_rotation == 0) { // Check modern rotation detecting.
				for (int side_idx = 0; side_idx < av_stream->codecpar->nb_coded_side_data; ++side_idx) {
					const AVPacketSideData* side_data = &av_stream->codecpar->coded_side_data[side_idx];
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
		_close();
		_log_err("No video stream found");
		return ERR_CANT_OPEN;
	}

	const AVCodec* av_codec = avcodec_find_decoder(av_stream->codecpar->codec_id);
	if (av_codec == nullptr) {
		_close();
		_log_err("Couldn't find decoder");
		return ERR_CANT_OPEN;
	}

	av_codec_ctx = make_unique_ffmpeg<AVCodecContext, AVCodecCtxDeleter>(avcodec_alloc_context3(av_codec));
	if (!av_codec_ctx) {
		_close();
		_log_err("Couldn't alloc codec");
		return ERR_CANT_OPEN;
	}
	if (avcodec_parameters_to_context(av_codec_ctx.get(), av_stream->codecpar)) {
		_close();
		_log_err("Failed to init codec");
		return ERR_CANT_OPEN;
	}
	int thumbnailer_threads = std::clamp(OS::get_singleton()->get_processor_count() / 2, 2, 4);
	FFmpeg::enable_multithreading(av_codec_ctx.get(), av_codec, thumbnailer_threads);

	AVDictionary* codec_options = nullptr;
	if (String(av_codec->name) == "libdav1d") {
		av_dict_set(&codec_options, "max_frame_delay", "2", 0);
	}

	int open_err = avcodec_open2(av_codec_ctx.get(), av_codec, &codec_options);
	av_dict_free(&codec_options);
	if (open_err) {
		_close();
		_log_err("Failed to open codec");
		return ERR_CANT_OPEN;
	}

	double raw_sar = av_q2d(av_stream->codecpar->sample_aspect_ratio);
	sample_aspect_ratio = (raw_sar > 0.0 && !std::isnan(raw_sar)) ? static_cast<float>(raw_sar) : 1.0;

	av_packet = make_unique_avpacket();
	av_frame = make_unique_avframe();
	if (!av_packet || !av_frame) {
		_close();
		_log_err("Couldn't create frame/packet");
		return ERR_CANT_CREATE;
	}

	_populate_keyframes();
	avcodec_flush_buffers(av_codec_ctx.get());

	if (av_format_ctx->duration_estimation_method == AVFMT_DURATION_FROM_BITRATE) {
		_close();
		_log_err("Invalid video");
		return ERR_CANT_OPEN;
	}

	// Decode the very first frame (at second 0).
	int response = 0;
	int attempts = 0;
	bool first_frame_decoded = false;
	while (true) {
		response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, av_frame.get(),
									 av_packet.get());
		if (response == 0) {
			first_frame_decoded = true;
			break;
		} else if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
			if (attempts > 10) {
				FFmpeg::print_av_error("VideoThumbnailer: Reached max attempts trying to get first frame!", response);
				break;
			}
			attempts++;
		} else if (response == AVERROR_EOF) {
			break;
		} else {
			FFmpeg::print_av_error("VideoThumbnailer: Error getting first frame!", response);
			break;
		}
	}

	if (!first_frame_decoded) {
		_close();
		_log_err("Could not decode any video frames");
		return ERR_CANT_OPEN;
	}

	// Determine framerate.
	framerate = 0.0;
	if (av_stream->avg_frame_rate.num > 0 && av_stream->avg_frame_rate.den > 0) {
		double avg_rate = av_q2d(av_stream->avg_frame_rate);
		if (avg_rate > 0.1) {
			framerate = static_cast<float>(avg_rate);
		}
	}
	if (framerate <= 0.1 && av_stream->r_frame_rate.num > 0 && av_stream->r_frame_rate.den > 0) {
		double r_rate = av_q2d(av_stream->r_frame_rate);
		if (r_rate > 0.1) {
			framerate = static_cast<float>(r_rate);
		}
	}
	if (framerate <= 0.1) {
		AVRational guessed_rate_q = av_guess_frame_rate(av_format_ctx.get(), av_stream, av_frame.get());
		double guessed_rate = av_q2d(guessed_rate_q);
		if (guessed_rate > 0.1) {
			framerate = static_cast<float>(guessed_rate);
		}
	}
	if (framerate <= 0.0) {
		_close();
		_log_err("Invalid framerate (could not be determined)");
		return ERR_CANT_OPEN;
	}

	average_frame_duration = 10000000.0 / static_cast<double>(framerate);
	stream_time_base_video = av_q2d(av_stream->time_base) * 10000000.0;

	current_pts = (av_frame->best_effort_timestamp == AV_NOPTS_VALUE) ? av_frame->pts : av_frame->best_effort_timestamp;
	current_frame = 0;

	if (av_stream->start_time != AV_NOPTS_VALUE) {
		start_time_video = static_cast<int64_t>(av_stream->start_time * stream_time_base_video);
	} else if (current_pts != AV_NOPTS_VALUE) {
		start_time_video = static_cast<int64_t>(current_pts * stream_time_base_video);
	} else {
		start_time_video = 0;
	}

	double total_duration_seconds = 0.0;
	if (av_stream->duration != AV_NOPTS_VALUE && av_stream->duration > 0) {
		total_duration_seconds = static_cast<double>(av_stream->duration) * av_q2d(av_stream->time_base);
	} else if (av_format_ctx->duration != AV_NOPTS_VALUE && av_format_ctx->duration > 0) {
		total_duration_seconds = static_cast<double>(av_format_ctx->duration) / static_cast<double>(AV_TIME_BASE);
	}

	if (av_stream->nb_frames > 0) {
		frame_count = av_stream->nb_frames;
	} else if (total_duration_seconds > 0.0) {
		frame_count = static_cast<int64_t>(std::round(total_duration_seconds * static_cast<double>(framerate)));
	} else {
		_close();
		_log_err("Invalid video duration");
		return ERR_CANT_OPEN;
	}

	if (total_duration_seconds <= 0.0) {
		total_duration_seconds = static_cast<double>(frame_count) / static_cast<double>(framerate);
	}

	const int max_second = std::max(0, static_cast<int>(std::floor(total_duration_seconds)));
	const int start_second = (target_sheet_index >= 0) ? (target_sheet_index * THUMBS_PER_SHEET) : 0;
	if (start_second > max_second) {
		_close();
		return ERR_SKIP;
	}
	const int end_second =
		(target_sheet_index >= 0) ? std::min(max_second, start_second + THUMBS_PER_SHEET - 1) : max_second;
	const String base_name = video_file_path.md5_text();

	Ref<Image> sheet_image =
		Image::create_empty(THUMB_WIDTH * SHEET_COLUMNS, THUMB_HEIGHT * SHEET_ROWS, false, Image::FORMAT_RGB8);
	sheet_image->fill(Color(0.0, 0.0, 0.0, 1.0));

	int sheet_index = (target_sheet_index >= 0) ? target_sheet_index : 0;
	int thumb_index_in_sheet = 0;
	int64_t last_seek_keyframe_pts = INT64_MIN;
	Ref<Image> last_thumb_image;
	Error save_error = OK;

	for (int target_second = start_second; target_second <= end_second; ++target_second) {
		if (cancel_requested.load()) {
			save_error = ERR_SKIP;
			break;
		}
		Ref<Image> thumb_image;
		if (target_second == 0) {
			thumb_image = _generate_thumbnail_at_current_frame();
		} else {
			int64_t target_timestamp = av_rescale_q(start_time_video + static_cast<int64_t>(target_second) * 10000000LL,
													AVRational{1, 10000000}, av_stream->time_base);
			int target_frame = static_cast<int>(std::round(static_cast<double>(target_second) * framerate));

			bool already_at_or_past_target =
				(current_pts != AV_NOPTS_VALUE) ? (current_pts >= target_timestamp) : (current_frame >= target_frame);

			if (already_at_or_past_target && last_thumb_image.is_valid()) {
				thumb_image = last_thumb_image;
			} else {
				if (!_seek_or_advance_to(target_second, target_timestamp, target_frame, last_seek_keyframe_pts)) {
					if (cancel_requested.load()) {
						save_error = ERR_SKIP;
					}
					break; // EOF or cancelled.
				}
				thumb_image = _generate_thumbnail_at_current_frame();
			}
		}

		if (thumb_image.is_null() || thumb_image->is_empty()) {
			thumb_image = last_thumb_image;
		} else {
			last_thumb_image = thumb_image;
		}

		if (thumb_image.is_valid() && !thumb_image->is_empty()) {
			const int column = thumb_index_in_sheet % SHEET_COLUMNS;
			const int row = thumb_index_in_sheet / SHEET_COLUMNS;
			const int offset_x = (THUMB_WIDTH - thumb_image->get_width()) / 2;
			const int offset_y = (THUMB_HEIGHT - thumb_image->get_height()) / 2;

			sheet_image->blit_rect(thumb_image, Rect2i(0, 0, thumb_image->get_width(), thumb_image->get_height()),
								   Vector2i(column * THUMB_WIDTH + offset_x, row * THUMB_HEIGHT + offset_y));
		}
		thumb_index_in_sheet++;

		if (thumb_index_in_sheet >= THUMBS_PER_SHEET) {
			save_error = _save_sheet_image(sheet_image, output_folder, base_name, sheet_index);
			if (save_error != OK) {
				break;
			}
			sheet_index++;
			thumb_index_in_sheet = 0;
			sheet_image->fill(Color(0.0, 0.0, 0.0, 1.0));
		}
	}
	if (save_error == OK && !cancel_requested.load() && thumb_index_in_sheet > 0) {
		save_error = _save_sheet_image(sheet_image, output_folder, base_name, sheet_index);
	}
	_close();
	return save_error;
}


bool VideoThumbnailer::_seek_or_advance_to(int target_second, int64_t target_timestamp, int target_frame,
										   int64_t& last_seek_keyframe_pts) {
	const int discard_margin = _get_discard_margin();
	const int seek_overhead_frames = 16;
	if (!keyframes.empty() && current_pts != AV_NOPTS_VALUE) {
		auto keyframe_pos = std::upper_bound(keyframes.begin(), keyframes.end(), target_timestamp,
											 [](int64_t ts, const KeyframeEntry& entry) { return ts < entry.pts; });
		if (keyframe_pos != keyframes.begin()) {
			--keyframe_pos;
		}

		int keyframe_frame_nr = static_cast<int>(
			std::round(((keyframe_pos->pts * stream_time_base_video) - start_time_video) / average_frame_duration));
		if (keyframe_pos->pts > current_pts && keyframe_pos->pts > last_seek_keyframe_pts &&
			(keyframe_frame_nr - current_frame) > seek_overhead_frames) {
			if (av_seek_frame(av_format_ctx.get(), av_stream->index, keyframe_pos->pts, AVSEEK_FLAG_BACKWARD) >= 0) {
				avcodec_flush_buffers(av_codec_ctx.get());
				last_seek_keyframe_pts = keyframe_pos->pts;
				current_frame = std::max(current_frame, keyframe_frame_nr);
			}
		}
	} else if (keyframes.empty() && current_pts != AV_NOPTS_VALUE && (target_frame - current_frame) > 300) {
		if (av_seek_frame(av_format_ctx.get(), av_stream->index, target_timestamp, AVSEEK_FLAG_BACKWARD) >= 0) {
			avcodec_flush_buffers(av_codec_ctx.get());
			last_seek_keyframe_pts = target_timestamp;
		}
	}

	UniqueAVFrame temp_frame = make_unique_avframe();
	if (!temp_frame) {
		return _log_err("Couldn't allocate frame while seeking");
	}

	const AVDiscard original_skip_loop_filter = av_codec_ctx->skip_loop_filter;
	const AVDiscard original_skip_frame = av_codec_ctx->skip_frame;
	const AVDiscard original_skip_idct = av_codec_ctx->skip_idct;
	bool using_discard = false;

	if ((target_frame - current_frame) > discard_margin) {
		av_codec_ctx->skip_loop_filter = AVDISCARD_NONREF;
		av_codec_ctx->skip_idct = AVDISCARD_NONREF;
		av_codec_ctx->skip_frame = AVDISCARD_NONREF;
		using_discard = true;
	}

	bool reached_target = false;
	int attempts = 0;

	while (!cancel_requested.load()) {
		int response = FFmpeg::get_frame(av_format_ctx.get(), av_codec_ctx.get(), av_stream->index, temp_frame.get(),
										 av_packet.get());
		if (response != 0) {
			if (response == AVERROR(EAGAIN) || response == AVERROR(EWOULDBLOCK)) {
				if (attempts > 10) {
					FFmpeg::print_av_error("VideoThumbnailer: Reached max attempts while advancing!", response);
					break;
				}
				attempts++;
				continue;
			} else if (response == AVERROR_EOF) {
				break;
			}
			FFmpeg::print_av_error("VideoThumbnailer: Error getting frame!", response);
			break;
		}

		attempts = 0;
		av_frame_unref(av_frame.get());
		av_frame_move_ref(av_frame.get(), temp_frame.get());

		int64_t decoded_pts =
			(av_frame->best_effort_timestamp == AV_NOPTS_VALUE) ? av_frame->pts : av_frame->best_effort_timestamp;
		if (decoded_pts != AV_NOPTS_VALUE) {
			current_pts = decoded_pts;
			current_frame = static_cast<int>(
				std::round(((current_pts * stream_time_base_video) - start_time_video) / average_frame_duration));
		} else {
			current_frame++;
		}

		if (using_discard && current_frame >= (target_frame - discard_margin)) {
			av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
			av_codec_ctx->skip_frame = original_skip_frame;
			av_codec_ctx->skip_idct = original_skip_idct;
			using_discard = false;
		}

		bool target_hit =
			(decoded_pts != AV_NOPTS_VALUE) ? (decoded_pts >= target_timestamp) : (current_frame >= target_frame);
		if (target_hit) {
			reached_target = true;
			break;
		}
	}

	if (using_discard) {
		av_codec_ctx->skip_loop_filter = original_skip_loop_filter;
		av_codec_ctx->skip_frame = original_skip_frame;
		av_codec_ctx->skip_idct = original_skip_idct;
	}

	return reached_target;
}


Ref<Image> VideoThumbnailer::_generate_thumbnail_at_current_frame() {
	if (!av_frame || av_frame->width <= 0 || av_frame->height <= 0) {
		return Ref<Image>();
	}

	const AVPixelFormat source_pix_fmt = static_cast<AVPixelFormat>(av_frame->format);
	const bool swap_dimensions = (rotation == 90 || rotation == 270);

	double display_width = static_cast<double>(av_frame->width) * static_cast<double>(sample_aspect_ratio);
	double display_height = static_cast<double>(av_frame->height);
	if (swap_dimensions) {
		std::swap(display_width, display_height);
	}

	double scale =
		std::min(static_cast<double>(THUMB_WIDTH) / display_width, static_cast<double>(THUMB_HEIGHT) / display_height);
	int final_width = std::clamp(static_cast<int>(std::round(display_width * scale)), 1, THUMB_WIDTH);
	int final_height = std::clamp(static_cast<int>(std::round(display_height * scale)), 1, THUMB_HEIGHT);

	int target_width = swap_dimensions ? final_height : final_width;
	int target_height = swap_dimensions ? final_width : final_height;

	if (!sws_ctx_thumb || sws_source_width != av_frame->width || sws_source_height != av_frame->height ||
		sws_source_format != source_pix_fmt || sws_target_width != target_width || sws_target_height != target_height) {
		sws_ctx_thumb = make_unique_ffmpeg<SwsContext, SwsCtxDeleter>(
			sws_getContext(av_frame->width, av_frame->height, source_pix_fmt, target_width, target_height,
						   AV_PIX_FMT_RGB24, SWS_AREA, nullptr, nullptr, nullptr));
		if (!sws_ctx_thumb) {
			_log_err("Failed to create SWS context for RGB24 conversion");
			return Ref<Image>();
		}

		av_rgb_frame = make_unique_avframe();
		if (!av_rgb_frame) {
			_log_err("Failed to allocate AVFrame for RGB24 data");
			sws_ctx_thumb.reset();
			return Ref<Image>();
		}
		av_rgb_frame->format = AV_PIX_FMT_RGB24;
		av_rgb_frame->width = target_width;
		av_rgb_frame->height = target_height;

		int response = av_frame_get_buffer(av_rgb_frame.get(), 0);
		if (response < 0) {
			FFmpeg::print_av_error("VideoThumbnailer: Failed to allocate buffer for RGB24 frame: ", response);
			av_rgb_frame.reset();
			sws_ctx_thumb.reset();
			return Ref<Image>();
		}

		sws_source_width = av_frame->width;
		sws_source_height = av_frame->height;
		sws_source_format = source_pix_fmt;
		sws_target_width = target_width;
		sws_target_height = target_height;
	}

	sws_scale(sws_ctx_thumb.get(), (const uint8_t* const*)av_frame->data, av_frame->linesize, 0, av_frame->height,
			  av_rgb_frame->data, av_rgb_frame->linesize);

	const int row_bytes = target_width * 3;
	const int rgb_data_size = row_bytes * target_height;
	PackedByteArray pixel_data;
	pixel_data.resize(rgb_data_size);

	if (av_rgb_frame->linesize[0] == row_bytes) {
		memcpy(pixel_data.ptrw(), av_rgb_frame->data[0], rgb_data_size);
	} else {
		uint8_t* dest_ptr = pixel_data.ptrw();
		const uint8_t* src_ptr = av_rgb_frame->data[0];
		for (int y = 0; y < target_height; ++y) {
			memcpy(dest_ptr, src_ptr, row_bytes);
			dest_ptr += row_bytes;
			src_ptr += av_rgb_frame->linesize[0];
		}
	}

	Ref<Image> thumbnail_image =
		Image::create_from_data(target_width, target_height, false, Image::FORMAT_RGB8, pixel_data);
	if (thumbnail_image.is_valid()) {
		if (rotation == 90) {
			thumbnail_image->rotate_90(CLOCKWISE);
		} else if (rotation == 180) {
			thumbnail_image->rotate_180();
		} else if (rotation == 270) {
			thumbnail_image->rotate_90(COUNTERCLOCKWISE);
		}
	}
	return thumbnail_image;
}


Error VideoThumbnailer::_save_sheet_image(const Ref<Image>& sheet_image, const String& output_folder,
										  const String& base_name, int sheet_index) {
	const String file_name = base_name + String("_") + String::num_int64(sheet_index) + String(".webp");
	const String save_path = output_folder.path_join(file_name);
	const String temp_path = save_path + String(".temp");

	if (FileAccess::file_exists(temp_path)) {
		DirAccess::remove_absolute(temp_path);
	}

	Error save_err = sheet_image->save_webp(temp_path, true, 0.7f);
	if (save_err != OK) {
		if (FileAccess::file_exists(temp_path)) {
			DirAccess::remove_absolute(temp_path);
		}
		_log_err(String("Failed to save temporary thumbnail sheet at '") + temp_path + String("'"));
		return save_err;
	}

	if (cancel_requested.load()) {
		if (FileAccess::file_exists(temp_path)) {
			DirAccess::remove_absolute(temp_path);
		}
		return ERR_SKIP;
	}

	if (FileAccess::file_exists(save_path)) {
		DirAccess::remove_absolute(save_path);
	}

	Error rename_err = DirAccess::rename_absolute(temp_path, save_path);
	if (rename_err != OK) {
		if (FileAccess::file_exists(temp_path)) {
			DirAccess::remove_absolute(temp_path);
		}
		_log_err(String("Failed to finalize thumbnail sheet at '") + save_path + String("'"));
		return rename_err;
	}

	call_deferred("emit_signal", "sheet_generated", sheet_index);
	return OK;
}


void VideoThumbnailer::_populate_keyframes() {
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
	} else if (!std::is_sorted(
				   keyframes.begin(), keyframes.end(),
				   [](const KeyframeEntry& first, const KeyframeEntry& second) { return first.pts < second.pts; })) {
		std::sort(keyframes.begin(), keyframes.end(),
				  [](const KeyframeEntry& first, const KeyframeEntry& second) { return first.pts < second.pts; });
	}
#endif
}


int VideoThumbnailer::_get_discard_margin() const {
	int effective_threads = 1;
	if (av_codec_ctx && (av_codec_ctx->thread_type & FF_THREAD_FRAME)) {
		effective_threads = av_codec_ctx->thread_count > 0 ? av_codec_ctx->thread_count
														   : std::min(16, OS::get_singleton()->get_processor_count());
	}
	int b_frame_delay = av_codec_ctx ? av_codec_ctx->has_b_frames : 0;
	return std::max(8, effective_threads + b_frame_delay + 4);
}


void VideoThumbnailer::_close() {
	keyframes.clear();
	av_stream = nullptr;

	sws_ctx_thumb.reset();
	av_rgb_frame.reset();
	sws_source_width = 0;
	sws_source_height = 0;
	sws_source_format = AV_PIX_FMT_NONE;
	sws_target_width = 0;
	sws_target_height = 0;

	av_packet.reset();
	av_frame.reset();
	av_codec_ctx.reset();
	av_format_ctx.reset();

	avio_ctx.reset();
	avio_ctx_buffer = nullptr;

	file_buffer.clear();
	current_frame = 0;
	current_pts = AV_NOPTS_VALUE;
	rotation = 0;
	frame_count = 0;
	start_time_video = 0;
	average_frame_duration = 0.0;
	stream_time_base_video = 0.0;
	sample_aspect_ratio = 1.0;
	framerate = 0.0;
}


void VideoThumbnailer::_bind_methods() {
	ADD_SIGNAL(MethodInfo("sheet_generated", PropertyInfo(Variant::INT, "sheet_index")));
	ClassDB::bind_method(D_METHOD("generate_thumb_sheets", "video_path", "output_dir", "target_sheet_index"),
						 &VideoThumbnailer::generate_thumb_sheets, DEFVAL(""), DEFVAL(-1));
	ClassDB::bind_method(D_METHOD("cancel"), &VideoThumbnailer::cancel);
}
