#include "ffmpeg.hpp"

#if defined(__GLIBC__)
#include <malloc.h>
#elif defined(__APPLE__)
#include <malloc/malloc.h>
#elif defined(_WIN32)
#include <malloc.h>
#endif


int FFmpeg::decoder_thread_count = 0;


void FFmpeg::set_decoder_thread_count(int thread_count) { decoder_thread_count = thread_count; }
int FFmpeg::get_decoder_thread_count() { return decoder_thread_count; }


void FFmpeg::print_av_error(const char* message, int error) {
	char error_buffer[AV_ERROR_MAX_STRING_SIZE];

	av_strerror(error, error_buffer, sizeof(error_buffer));
	FFmpeg::_log_err(String(message) + " " + error_buffer);
}

void FFmpeg::enable_multithreading(AVCodecContext* codec_ctx, const AVCodec* codec, int thread_count) {
	codec_ctx->thread_count = thread_count >= 0 ? thread_count : OS::get_singleton()->get_processor_count() - 1;

	int thread_type = 0;
	if (codec->capabilities & AV_CODEC_CAP_FRAME_THREADS)
		thread_type |= FF_THREAD_FRAME;
	if (!av_codec_is_encoder(codec) && (codec->capabilities & AV_CODEC_CAP_SLICE_THREADS))
		thread_type |= FF_THREAD_SLICE;

	if (thread_type != 0)
		codec_ctx->thread_type = thread_type;
}

int FFmpeg::get_frame(AVFormatContext* format_ctx, AVCodecContext* codec_ctx, int stream_id, AVFrame* frame,
					  AVPacket* packet, const std::function<void(const AVPacket*)>& on_send) {
	int response = 0;
	bool eof = false;

	av_frame_unref(frame);
	while ((response = avcodec_receive_frame(codec_ctx, frame)) == AVERROR(EAGAIN) && !eof) {
		do {
			av_packet_unref(packet);
			response = av_read_frame(format_ctx, packet);
		} while (packet->stream_index != stream_id && response >= 0);

		if (response == AVERROR_EOF) {
			eof = true;
			avcodec_send_packet(codec_ctx, nullptr); // Send null packet to signal end
		} else if (response < 0) {
			FFmpeg::_log_err("Error reading frame! " + String::num_int64(response));
			break;
		} else {
			if (on_send)
				on_send(packet);
			response = avcodec_send_packet(codec_ctx, packet);
			av_packet_unref(packet);
			if (response < 0 && response != AVERROR_INVALIDDATA) {
				FFmpeg::_log_err("Problem sending package! " + String::num_int64(response));
				break;
			}
		}
		av_frame_unref(frame);
	}

	return response;
}

int64_t FFmpeg::get_start_time(AVFormatContext* format_ctx) {
	// Only audio and video count, subtitle and data streams can start a lot earlier but never get played.
	int64_t start_time = AV_NOPTS_VALUE;
	for (unsigned int i = 0; i < format_ctx->nb_streams; i++) {
		const AVStream* stream = format_ctx->streams[i];
		AVMediaType type = stream->codecpar->codec_type;
		if (stream->start_time == AV_NOPTS_VALUE || (stream->disposition & AV_DISPOSITION_ATTACHED_PIC) ||
			(type != AVMEDIA_TYPE_VIDEO && type != AVMEDIA_TYPE_AUDIO))
			continue;

		int64_t stream_start = av_rescale_q(stream->start_time, stream->time_base, AV_TIME_BASE_Q);
		if (start_time == AV_NOPTS_VALUE || stream_start < start_time)
			start_time = stream_start;
	}
	return start_time == AV_NOPTS_VALUE ? format_ctx->start_time : start_time;
}

enum AVPixelFormat FFmpeg::get_hw_format(const enum AVPixelFormat* pix_fmt, enum AVPixelFormat* hw_pix_fmt) {
	const enum AVPixelFormat* p;

	for (p = pix_fmt; *p != -1; p++)
		if (*p == *hw_pix_fmt)
			return *p;

	FFmpeg::_log_err("Failed to get HW surface format!");
	return AV_PIX_FMT_NONE;
}

// For `res://` videos.
int FFmpeg::read_buffer_packet(void* opaque, uint8_t* buffer, int buffer_size) {
	BufferData* buffer_data = (BufferData*)opaque;
	size_t remaining = buffer_data->size - buffer_data->offset;

	if (remaining == 0)
		return AVERROR_EOF;

	// Change buffer size if not enough data remaining.
	size_t new_size = (remaining < (size_t)buffer_size ? remaining : (size_t)buffer_size);

	memcpy(buffer, buffer_data->ptr + buffer_data->offset, new_size);
	buffer_data->offset += new_size;
	return (int)new_size;
}

// For `res://` videos.
int64_t FFmpeg::seek_buffer(void* opaque, int64_t offset, int where) {
	BufferData* buffer_data = (BufferData*)opaque;
	int64_t new_offset = 0;

	switch (where) {
	case SEEK_SET: // 0
		new_offset = offset;
		break;
	case SEEK_CUR: // 1
		new_offset = buffer_data->offset + offset;
		break;
	case SEEK_END: // 2
		new_offset = buffer_data->size + offset;
		break;
	case AVSEEK_SIZE: // 1
		return buffer_data->size;
	default: // Error
		return -1;
	}

	if (new_offset < 0)
		return -1;

	buffer_data->offset = new_offset;
	return buffer_data->offset;
}


void FFmpeg::free_memory() {
#if defined(__GLIBC__)
	malloc_trim(0);
#elif defined(__APPLE__)
	malloc_zone_pressure_relief(NULL, 0);
#elif defined(_WIN32)
	_heapmin();
#endif
}

void FFmpeg::_bind_methods() {
	ClassDB::bind_static_method("FFmpeg", D_METHOD("set_decoder_thread_count", "thread_count"),
								&FFmpeg::set_decoder_thread_count);
	ClassDB::bind_static_method("FFmpeg", D_METHOD("get_decoder_thread_count"), &FFmpeg::get_decoder_thread_count);
	ClassDB::bind_static_method("FFmpeg", D_METHOD("free_memory"), &FFmpeg::free_memory);
}
