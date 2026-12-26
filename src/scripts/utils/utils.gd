class_name Utils
extends Node

# TODO in Godot 4.8: Move over to the build in fuzzy searching.


# Const variables for get_fuzzy_score().
const FUZZY_SCORE_POINT: int = 1
const FUZZY_SCORE_BONUS: int = 10

const INT_32_MAX: int = 2_147_483_647



static func get_config_dir() -> String:
	var app_dir: String = OS.get_config_dir().path_join("gozen")
	if not DirAccess.dir_exists_absolute(app_dir):
		if DirAccess.make_dir_recursive_absolute(app_dir):
			_error("Couldn't create config folder!")
	return app_dir


static func get_unique_id(keys: Array[int]) -> int:
	var id: int = abs(randi())
	while keys.has(id):
		randomize()
		if keys.has(id):
			id = get_unique_id(keys)
	return id


static func get_video_extension(video_codec: Encoder.VideoCodec) -> String:
	match video_codec:
		Encoder.VideoCodec.V_H264: return ".mp4"
		Encoder.VideoCodec.V_MPEG4: return ".mp4"
		Encoder.VideoCodec.V_MPEG2: return ".mpg"
		Encoder.VideoCodec.V_MPEG1: return ".mpg"
		Encoder.VideoCodec.V_MJPEG: return ".mov"
		Encoder.VideoCodec.V_AV1: return ".webm"
		Encoder.VideoCodec.V_VP9: return ".webm"
		Encoder.VideoCodec.V_VP8: return ".webm"
	_error("Unrecognized codec! ", video_codec)
	return ""


static func get_audio_extension(audio_codec: Encoder.AudioCodec) -> String:
	match audio_codec:
		Encoder.AudioCodec.A_WAV: return ".wav"
		Encoder.AudioCodec.A_PCM: return ".wav"
		Encoder.AudioCodec.A_MP2: return ".mp2"
		Encoder.AudioCodec.A_MP3: return ".mp3"
		Encoder.AudioCodec.A_AAC: return ".aac"
		Encoder.AudioCodec.A_OPUS: return ".opus"
		Encoder.AudioCodec.A_VORBIS: return ".ogg"
		Encoder.AudioCodec.A_FLAC: return ".flac"
	return ".wav"


## A function to help getting the number lower than the given number.
static func get_previous_in_array(frame: int, array: Array[int]) -> int:
	var prev: int = -1

	for i: int in array:
		if i >= frame:
			break
		prev = i

	return prev


## A function to help getting the number higher than the given number.
static func get_next_in_array(frame: int, array: Array[int]) -> int:
	for i: int in array:
		if i > frame:
			return i

	return -1


## Cleaning up render stuff.
static func cleanup_rid(device: RenderingDevice, rid: RID) -> void:
	if rid.is_valid():
		device.free_rid(rid)


## For fuzzy searching.
static func get_fuzzy_score(query: String, text: String) -> int:
	if query.is_empty():
		return 1
	elif query.length() > text.length():
		return 0

	var query_index: int = 0
	var text_index: int = 0
	var score : int = 0

	query = query.to_lower()
	text = text.to_lower()

	while query_index < query.length() and text_index < text.length():
		if query[query_index] == text[text_index]:
			score += FUZZY_SCORE_POINT # Match found

			# Bonus for start of word
			if text_index == 0 or text[text_index - 1] == " " or text[text_index - 1] == "_":
				score += FUZZY_SCORE_BONUS # Start word found so extra bonus
			query_index += 1
		text_index += 1

	return score if query_index == query.length() else 0


static func get_event_key(event_key: InputEventKey) -> Key:
	if event_key == null:
		return KEY_NONE
	if event_key.keycode != KEY_NONE:
		return event_key.keycode
	if event_key.physical_keycode != KEY_NONE:
		var layout_keycode: Key = DisplayServer.keyboard_get_keycode_from_physical(event_key.physical_keycode)
		if layout_keycode != KEY_NONE:
			return layout_keycode
		return event_key.physical_keycode
	if event_key.key_label != KEY_NONE:
		return event_key.key_label
	return KEY_NONE


static func get_event_text(event: InputEvent) -> String:
	if event == null:
		return ""
	elif event is not InputEventKey:
		return event.as_text()

	var event_key: InputEventKey = event as InputEventKey
	if event_key.keycode != KEY_NONE:
		return event_key.as_text_keycode()

	var base_key: Key = get_event_key(event_key)
	if base_key != KEY_NONE:
		return OS.get_keycode_string((base_key | event_key.get_modifiers_mask()) as Key)
	return ""


static func get_action_key_event(action: String) -> InputEventKey:
	var events: Array[InputEvent] = Settings.get_events_for_action(action)
	for event: InputEvent in events:
		if event is InputEventKey:
			return event as InputEventKey

	for event: InputEvent in InputMap.action_get_events(action):
		if event is InputEventKey:
			return event as InputEventKey
	return null


static func set_menu_action_shortcut(popup: PopupMenu, item_id: int, action: String) -> void:
	var key_event: InputEventKey = get_action_key_event(action)
	if key_event == null:
		return

	var base_key: Key = get_event_key(key_event)
	if base_key == KEY_NONE:
		return

	popup.set_item_accelerator(popup.get_item_index(item_id), (base_key | key_event.get_modifiers_mask()) as Key)


static func is_command_or_control_key_pressed() -> bool:
	return Input.is_key_pressed(KEY_META if OS.get_name() == "macOS" else KEY_CTRL)



#--- Print logic ---

static func _debug(...args: Array) -> void: print_rich(Format.DEBUG % ["Utils", " ".join(args)])
static func _error(...args: Array) -> void: push_error(Format.ERROR % ["Utils", " ".join(args)])
