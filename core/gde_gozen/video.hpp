#pragma once

#include "audio_stream_ffmpeg.hpp"
#include "ffmpeg.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <deque>
#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/classes/control.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/gd_extension_manager.hpp>
#include <godot_cpp/classes/image_texture.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>


using namespace godot;

struct Keyframe {
	int64_t pts;
	int64_t file_pos;
};

class Video : public Resource {
	GDCLASS(Video, Resource);

  private:
	// FFmpeg classes
	UniqueAVFormatCtxInput av_format_ctx;
	UniqueAVCodecCtx av_codec_ctx;
	UniqueAVIOContext avio_ctx;
	AVStream* av_stream = nullptr;

	UniqueAVPacket av_packet;
	UniqueAVFrame av_frame;
	UniqueAVFrame av_next_frame;
	UniqueAVFrame av_sws_frame;
	UniqueSwsCtx sws_ctx;

	unsigned char* avio_ctx_buffer = nullptr;

	enum AVColorPrimaries color_profile;
	enum StreamType { STREAM_VIDEO = 0, STREAM_AUDIO = 1 };

	BufferData buffer_data;

	Ref<AudioStreamFFmpeg> audio_stream;

	// Default variable types.
	int current_frame = 0;
	int last_decoded_frame = -1;
	int padding = 0;

	int rotation = 0;
	int8_t interlaced = 0; // 0 = no interlacing, 1 = interlaced top first, 2 interlaced bottom first

	int64_t duration = 0;
	int64_t frame_count = 0;

	int64_t start_time_video = 0;
	int64_t first_frame_ticks = AV_NOPTS_VALUE; // First frame that could be decoded, can come after the stream start.
	int64_t frame_timestamp = 0;

	double average_frame_duration = 0;
	double stream_time_base_video = 0;

	float sar = 0;
	float framerate = 0;

	bool loaded = false;	// Is true after open().
	bool using_sws = false; // This is set for when the pixel format is foreign and not directly supported by the addon.
	bool full_color_range = true;
	bool frame_dirty = false;
	bool at_eof = false;
	bool has_timestamps = true;
	bool ts_format = false; // MPEG-TS/PS, their index only has the keyframes they ran into while seeking.

	int sws_flag = SWS_BILINEAR;
	int smart_seek_threshold = 100;

	// Keyframe timestamp of the last seek_frame_fast() preview, to skip decoding it again.
	int64_t fast_seek_keyframe_pts = AV_NOPTS_VALUE;

	// Caching - Increases ram usage, but provides smoother backwards seeking.
	std::unordered_map<int, AVFrame*> frame_cache_map;
	std::deque<int> frame_cache_queue;
	int max_cache_size = 100;

	std::vector<Keyframe> keyframes;
	int keyframe_index_size = -1;
	int64_t index_end_pts = 0; // Last timestamp in the demuxer index, not just keyframes.

	// Godot classes.
	String path = "";
	String pixel_format = "";

	Vector2i resolution = Vector2i(0, 0);
	Vector2i actual_resolution = Vector2i(0, 0);

	Ref<Image> y_data;
	Ref<Image> u_data;
	Ref<Image> v_data;
	Ref<Image> a_data;

	bool has_alpha = false;

	PackedByteArray file_buffer; // For `res://` videos.

	PackedInt32Array video_streams;
	PackedInt32Array audio_streams;

	// Private functions.
	void _copy_frame_data();
	void _clean_frame_data();

	int _seek_frame(int frame_nr);
	int _decode_to_frame(int frame_nr, bool skip_non_ref);
	const Keyframe* _find_keyframe(int64_t target_timestamp) const;
	int64_t _get_frame_pts_ticks(const AVFrame* frame) const;
	inline int64_t _get_ticks(int64_t pts) const { return (int64_t)(pts * stream_time_base_video) - start_time_video; }
	inline int64_t _get_frame_end_ticks(int frame_nr) const {
		return (int64_t)((frame_nr + 0.5) * average_frame_duration);
	}
	void _populate_keyframes();
	int _get_discard_margin() const;

	Ref<Image> _generate_thumb_image();

	void _add_to_cache(int frame_nr);
	bool _load_from_cache(int frame_nr, bool copy_data = true);
	void _clear_cache();

	inline bool _log_err(const String& message) {
		UtilityFunctions::printerr("Video: ", message, "!");
		return false;
	}

  public:
	static double get_duration(const String& video_path);

	Video() {}
	~Video() { close(); }

	int open(const String& video_path);
	void close();

	inline bool is_open() { return loaded; }

	bool seek_frame(int frame_nr);
	bool seek_frame_fast(int frame_nr);
	bool next_frame(bool skip = false);

	PackedInt32Array get_streams(int stream_type);
	Dictionary get_stream_metadata(int stream_index);

	int get_chapter_count();
	float get_chapter_start(int chapter_index);
	float get_chapter_end(int chapter_index);
	Dictionary get_chapter_metadata(int chapter_index);

	Ref<Image> generate_thumbnail_at_frame(int frame_nr);
	Ref<Image> generate_thumbnail_at_current_frame();

	inline void set_sws_flag_bilinear() { sws_flag = SWS_BILINEAR; }
	inline void set_sws_flag_bicubic() { sws_flag = SWS_BICUBIC; }

	inline void set_smart_seek_threshold(int frames) { smart_seek_threshold = frames; }
	inline void set_cache_size(int size) {
		max_cache_size = size;
		_clear_cache();
	}

	inline Ref<Image> get_y_data() const { return y_data; }
	inline Ref<Image> get_u_data() const { return u_data; }
	inline Ref<Image> get_v_data() const { return v_data; }
	inline Ref<Image> get_a_data() const { return a_data; }

	inline Ref<AudioStreamFFmpeg> get_audio() const { return audio_stream; }

	// Metadata getters
	inline String get_video_path() const { return path; }

	inline Vector2i get_resolution() const { return resolution; }
	inline Vector2i get_actual_resolution() const { return actual_resolution; }

	inline int get_width() const { return resolution.x; }
	inline int get_height() const { return resolution.y; }
	inline int get_actual_width() const { return actual_resolution.x; }
	inline int get_actual_height() const { return actual_resolution.y; }

	inline int get_padding() const { return padding; }
	inline int get_rotation() const { return rotation; }
	inline int get_interlaced() const { return interlaced; }
	inline int get_frame_count() const { return static_cast<int>(frame_count); }
	inline int get_current_frame() const { return current_frame; }
	inline int get_last_decoded_frame() const { return last_decoded_frame; }

	inline float get_sar() const { return sar; }
	inline float get_framerate() const { return framerate; }

	inline String get_video_codec() const {
		return av_stream && av_stream->codecpar ? avcodec_get_name(av_stream->codecpar->codec_id) : "N/A";
	}

	inline int64_t get_video_bitrate() const {
		if (av_stream && av_stream->codecpar && av_stream->codecpar->bit_rate > 0) {
			return av_stream->codecpar->bit_rate;
		} else if (av_format_ctx && av_format_ctx->bit_rate > 0) {
			return av_format_ctx->bit_rate;
		}
		return 0;
	}

	inline int get_b_frames() const { return av_codec_ctx ? av_codec_ctx->has_b_frames : 0; }

	inline String get_pixel_format() const { return pixel_format; }
	inline String get_color_profile() { return av_color_primaries_name(color_profile); }

	inline bool get_has_alpha() const { return has_alpha; }

	inline bool is_full_color_range() const { return full_color_range; }
	inline bool is_using_sws() const { return using_sws; }

	int64_t get_memory_usage() const;

  protected:
	static void _bind_methods();
};
