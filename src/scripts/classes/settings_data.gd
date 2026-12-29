class_name SettingsData
extends RefCounted


const VERSION: int = 2


enum AudioWaveformStyle { CENTER, BOTTOM_TO_TOP, TOP_TO_BOTTOM }
enum KeyframeType { LINEAR, SMOOTH }


var version: int = VERSION
var is_first_time: bool = true


# Appearance
var language: String = "en"
var display_scale: float = 1.0
var theme: String = Library.THEME_DEFAULT
var show_menu_bar: bool = true
var show_safe_areas_on_startup: bool = false
var audio_waveform_style: AudioWaveformStyle = AudioWaveformStyle.CENTER
var audio_waveform_amp: float = 1.0
var panel_tabs_position: int = 0

# Defaults
var image_duration: int = 300
var color_duration: int = 300
var text_duration: int = 300
var default_project_path: String = OS.get_system_dir(OS.SYSTEM_DIR_MOVIES)
var default_resolution: Vector2i = Vector2i(1920, 1080)
var default_framerate: float = 30.0
var quick_create_horizontal_res: Vector2i = Vector2i(1920, 1080)
var quick_create_horizontal_fps: float = 30.0
var quick_create_vertical_res: Vector2i = Vector2i(1080, 1920)
var quick_create_vertical_fps: float = 30.0
var default_keyframe_type: int = KeyframeType.LINEAR
var default_advanced_keyframing: bool = false

# Rendering
var default_render_profile: String = "YouTube"

# Performance
var video_smart_seek_threshold: int = 30
var video_cache_size: int = 15 ## This is a ram eater, we should NOT set this too high.
var fast_scrubbing: bool = true
var video_decoder_threads: int = 0
var use_proxies: bool = false
var auto_generate_proxies: bool = false
var proxies_path: String = "user://proxies"

# Markers
var marker_names: Array[String] = [ "Marker type 1", "Marker type 2", "Marker type 3", "Marker type 4", "Marker type 5" ]
var marker_colors: Array[Color] = [ Color.PURPLE, Color.GREEN, Color.BLUE, Color.ORANGE, Color.RED ]

# Extra
var auto_save: bool = true
var auto_update_modules: bool = true

# Input
var shortcuts: Dictionary = {} # { action_name: [InputEvent, InputEvent] }

# Modules
var module_settings: Dictionary = {}



func check_version() -> void:
	if version == VERSION:
		return
	if version < 2:
		for action: Variant in shortcuts.keys():
			var events: Array = shortcuts[action] as Array
			for event: Variant in events:
				if event is InputEventWithModifiers:
					var modifier_event: InputEventWithModifiers = event as InputEventWithModifiers
					if modifier_event.ctrl_pressed and not modifier_event.meta_pressed and not modifier_event.command_or_control_autoremap:
						modifier_event.command_or_control_autoremap = true
		version = 2
