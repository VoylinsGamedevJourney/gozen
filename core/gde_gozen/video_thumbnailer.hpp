#pragma once
// Every 2 minutes, will have a sprite-sheet.
// 15 images in a row and 8 rows in total (120 seconds aka 2 minutes).
// Each thumb is from a second marker.
// Each thumb size: 48x27

#include "ffmpeg.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <vector>


using namespace godot;


class VideoThumbnailer : public Resource {
	GDCLASS(VideoThumbnailer, Resource);

  private:
	static constexpr int THUMB_WIDTH = 48;
	static constexpr int THUMB_HEIGHT = 27;
	static constexpr int SHEET_COLUMNS = 15;
	static constexpr int SHEET_ROWS = 8;
	static constexpr int THUMBS_PER_SHEET = SHEET_COLUMNS * SHEET_ROWS;

	struct KeyframeEntry {
		int64_t pts;
		int64_t file_pos;
	};

	// FFmpeg classes.
	UniqueAVFormatCtxInput av_format_ctx;
	UniqueAVCodecCtx av_codec_ctx;
	UniqueAVIOContext avio_ctx;
	AVStream* av_stream = nullptr;

	UniqueAVPacket av_packet;
	UniqueAVFrame av_frame;
	UniqueAVFrame av_rgb_frame;
	UniqueSwsCtx sws_ctx_thumb;

	unsigned char* avio_ctx_buffer = nullptr;
	BufferData buffer_data;

	int sws_source_width = 0;
	int sws_source_height = 0;
	AVPixelFormat sws_source_format = AV_PIX_FMT_NONE;
	int sws_target_width = 0;
	int sws_target_height = 0;

	int current_frame = 0;
	int rotation = 0;

	int64_t frame_count = 0;
	int64_t start_time_video = 0;
	int64_t current_pts = AV_NOPTS_VALUE;

	double average_frame_duration = 0.0;
	double stream_time_base_video = 0.0;

	float sample_aspect_ratio = 1.0;
	float framerate = 0.0;

	std::vector<KeyframeEntry> keyframes;
	std::atomic<bool> cancel_requested{false};

	// Godot data.
	String video_file_path = "";
	PackedByteArray file_buffer; // For `res://` videos.

	// Private functions.
	void _close();
	void _populate_keyframes();
	int _get_discard_margin() const;
	bool _seek_or_advance_to(int target_second, int64_t target_timestamp, int target_frame,
							 int64_t& last_seek_keyframe_pts);
	Ref<Image> _generate_thumbnail_at_current_frame();
	Error _save_sheet_image(const Ref<Image>& sheet_image, const String& output_folder, const String& base_name,
							int sheet_index);

	inline bool _log_err(const String& message) const {
		UtilityFunctions::printerr("VideoThumbnailer: ", message, "!");
		return false;
	}

  public:
	VideoThumbnailer() = default;
	~VideoThumbnailer() { _close(); }

	int generate_thumb_sheets(const String& video_path, const String& output_dir = "", int target_sheet_index = -1);
	void cancel() { cancel_requested.store(true); }

  protected:
	static void _bind_methods();
};
