#pragma once

#include "audio.hpp"
#include "audio_stream_ffmpeg.hpp"
#include "encoder.hpp"
#include "ffmpeg.hpp"
#include "video.hpp"
#include "video_thumbnailer.hpp"

#ifdef GOZEN_STEAM_ENABLED
#include "steam_workshop.hpp"
#endif

#include <gdextension_interface.h>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

using namespace godot;


void initialize_gozen_library_init_module();
void uninitialize_gozen_library_init_module();
