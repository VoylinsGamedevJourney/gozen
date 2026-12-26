extends Control


const DEFAULT_THRESHOLD_DB: float = -25.0
const DEFAULT_MIN_DURATION_SEC: float = 2.0
const DEFAULT_PADDING_FRAMES: float = 10.0
const DEFAULT_APPLY_TO_GROUP: bool = true
const DEFAULT_RIPPLE_DELETE: bool = true


@export var threshold_spinbox: SpinBox
@export var min_duration_spinbox: SpinBox
@export var padding_spinbox: SpinBox
@export var apply_group_checkbox: CheckButton
@export var ripple_checkbox: CheckButton
@export var wave_preview: AutoCutWave
@export var audio_play_button: Button
@export var audio_player: AudioStreamPlayer

@export var waveform_amplifier: SpinBox

@export var preset_option_button: OptionButton
@export var preset_save_button: TextureButton
@export var preset_delete_button: TextureButton


var current_clip_id: int = -1
var target_file_id: int = -1
var local_ranges: Array[Vector2i] = []

var _scrub_time: float = -1.0
var _is_loading_preset: bool = false
var _active_dialog: ConfirmationDialog = null



func _ready() -> void:
	wave_preview.zoom_requested.connect(_on_wave_zoom_requested)
	_load_presets()
	preset_option_button.select(0)
	_apply_preset_at_index(0)
	preset_option_button.grab_focus()

	padding_spinbox.suffix = tr("frames")


func _on_wave_zoom_requested(new_duration: float) -> void:
	wave_preview.set("preview_duration", new_duration)
	wave_preview.queue_redraw()


func _input(event: InputEvent) -> void:
	if _active_dialog == null:
		if event.is_action_pressed("ui_cancel"):
			_on_cancel_pressed()
			get_viewport().set_input_as_handled()
		elif event.is_action_pressed("timeline_play_pause"):
			if !audio_player.playing:
				_start_playback(wave_preview.get("playback_position") as float)
			else:
				_stop_playback()
			get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	var is_playing: bool = audio_player.playing
	if _scrub_time != -1.0:
		if is_playing: _stop_playback()
		wave_preview.set("playback_position", _scrub_time)
		wave_preview.queue_redraw()
		if is_playing: _start_playback(_scrub_time)
		_scrub_time = -1.0
	is_playing = audio_player.playing
	if is_playing:
		var playback_position: float = audio_player.get_playback_position()
		var clip_offset_sec: float = wave_preview.get("clip_offset_sec")
		var clip_duration_sec: float = wave_preview.get("clip_duration_sec")
		var max_duration: float = clip_offset_sec + clip_duration_sec

		if playback_position >= max_duration:
			_stop_playback()
			playback_position = clip_offset_sec

		wave_preview.set("playback_position", playback_position)
		wave_preview.queue_redraw()


func load_data(id: int) -> void:
	current_clip_id = id
	var clip: ClipData = ClipLogic.get_data(current_clip_id)
	var file: FileData = FileLogic.get_data(clip.file)

	target_file_id = file.id
	var time_offset: float = 0.0
	if clip.effects.ato_active and clip.effects.ato_file != -1:
		target_file_id = clip.effects.ato_file
		time_offset = clip.effects.ato_offset
	elif file.ato_active and file.ato_file != -1:
		target_file_id = file.ato_file
		time_offset = file.ato_offset
	wave_preview.set("file_id", target_file_id)

	var framerate: float = Project.data.framerate
	var start_sec: float = float(clip.begin) / framerate - time_offset
	var duration_sec: float = float(clip.duration * clip.speed) / framerate
	wave_preview.set("clip_offset_sec", start_sec)
	wave_preview.set("clip_duration_sec", duration_sec)
	wave_preview.set("playback_position", start_sec)

	var target_file: FileData = FileLogic.get_data(target_file_id)
	var stream_index: int = clip.effects.audio_stream_index
	if (clip.effects.ato_active and clip.effects.ato_file != -1) or (file.ato_active and file.ato_file != -1):
		stream_index = -1
	wave_preview.set("audio_stream_index", stream_index)
	audio_player.stream = FileLogic.get_audio_stream(target_file, 0, stream_index)

	_calculate_silences()


func get_user_presets_path() -> String:
	return Utils.get_config_dir().path_join("presets").path_join("auto_cut")


func _calculate_silences() -> void:
	local_ranges.clear()
	var silences_sec: Array[Vector2] = []

	var wave_streams: Dictionary = FileLogic.audio_wave.get(target_file_id, {})
	var stream_index: int = wave_preview.get("audio_stream_index") as int
	var wave_dict: Dictionary = {}
	if wave_streams.has(stream_index):
		wave_dict = wave_streams[stream_index]
	elif stream_index == -1:
		wave_dict = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})

	if wave_dict.is_empty():
		wave_preview.set("silences", silences_sec)
		return

	var wave_data: PackedFloat32Array = wave_dict.get(1, PackedFloat32Array())
	if wave_data.is_empty():
		wave_preview.set("silences", silences_sec)
		return

	var framerate: float = Project.data.framerate
	var clip: ClipData = ClipLogic.get_data(current_clip_id)

	var start_sec: float = wave_preview.get("clip_offset_sec")
	var duration_sec: float = wave_preview.get("clip_duration_sec")
	var start_frame: int = floori(start_sec * framerate)
	var end_frame: int = floori((start_sec + duration_sec) * framerate)

	start_frame = clampi(start_frame, 0, wave_data.size())
	end_frame = clampi(end_frame, 0, wave_data.size())

	var threshold_linear: float = db_to_linear(threshold_spinbox.value)
	var min_duration_frames: int = floori(min_duration_spinbox.value * framerate)
	var padding_frames: int = floori(padding_spinbox.value)

	var in_silence: bool = false
	var silence_start: int = start_frame
	var raw_silences: Array[Vector2i] = []
	for i: int in range(start_frame, end_frame):
		if wave_data[i] <= threshold_linear:
			if not in_silence:
				in_silence = true
				silence_start = i
		elif in_silence:
			in_silence = false
			if i - silence_start >= min_duration_frames:
				raw_silences.append(Vector2i(silence_start, i))

	if in_silence and end_frame - silence_start >= min_duration_frames:
		raw_silences.append(Vector2i(silence_start, end_frame))

	for silence: Vector2i in raw_silences:
		var padded_start: int = silence.x + padding_frames
		var padded_end: int = silence.y - padding_frames

		if silence.x == start_frame:
			padded_start = silence.x
		if silence.y == end_frame:
			padded_end = silence.y

		if padded_end - padded_start > 0:
			var silence_start_sec: float = float(padded_start) / framerate
			var silence_end_sec: float = float(padded_end) / framerate
			silences_sec.append(Vector2(silence_start_sec, silence_end_sec))

			var start: int = roundi(float(padded_start - start_frame) / clip.speed)
			var end: int = roundi(float(padded_end - start_frame) / clip.speed)
			local_ranges.append(Vector2i(start, end))
	wave_preview.set("silences", silences_sec)
	wave_preview.queue_redraw()


func _on_play_audio_button_pressed() -> void:
	if audio_player.playing:
		_stop_playback()
	else:
		_start_playback(wave_preview.get("playback_position") as float)


func _start_playback(start_time: float) -> void:
	var clip_offset_sec: float = wave_preview.get("clip_offset_sec")
	var clip_duration_sec: float = wave_preview.get("clip_duration_sec")
	if start_time < clip_offset_sec or start_time >= clip_offset_sec + clip_duration_sec:
		start_time = clip_offset_sec

	audio_play_button.icon = load(Library.ICON_PAUSE)
	if audio_player.stream:
		audio_player.play(start_time)


func _stop_playback() -> void:
	audio_play_button.icon = load(Library.ICON_PLAY)
	audio_player.stop()


func _on_wave_seek_request(playback_position: float) -> void:
	_scrub_time = playback_position


func _on_audio_wave_modifier_spin_box_value_changed(value: float) -> void:
	wave_preview.wave_modifier = int(value)


func _on_settings_changed(_value: float) -> void:
	if !_is_loading_preset:
		_mark_preset_modified()
		_calculate_silences()


func _on_toggle_setting_changed(_toggled_on: bool) -> void:
	if !_is_loading_preset:
		_mark_preset_modified()


func _mark_preset_modified() -> void:
	preset_option_button.selected = -1
	_update_preset_buttons_state()


func _load_presets() -> void:
	preset_option_button.clear()
	preset_option_button.add_item(tr("Default"))
	preset_option_button.set_item_metadata(0, "")

	var user_presets_path: String = get_user_presets_path()
	if not DirAccess.dir_exists_absolute(user_presets_path):
		if DirAccess.make_dir_recursive_absolute(user_presets_path) != OK:
			_error("Couldn't create presets directory at '%s'!" % user_presets_path)
			return

	var preset_entries: Array[Dictionary] = []
	for file_name: String in DirAccess.get_files_at(user_presets_path):
		if not file_name.ends_with(".preset"):
			continue
		var full_path: String = user_presets_path.path_join(file_name)
		var preset_data: Variant = _read_preset_file(full_path)
		if typeof(preset_data) != TYPE_DICTIONARY:
			continue
		var preset_dict: Dictionary = preset_data as Dictionary
		var display_name: String = str(preset_dict.get("name", file_name.get_basename()))
		preset_entries.append({ "name": display_name, "path": full_path })
	preset_entries.sort_custom(func(entry_a: Dictionary, entry_b: Dictionary) -> bool:
			return str(entry_a["name"]).naturalnocasecmp_to(str(entry_b["name"])) < 0)

	if not preset_entries.is_empty():
		preset_option_button.add_separator(tr("User presets"))
		for entry: Dictionary in preset_entries:
			preset_option_button.add_item(str(entry["name"]))
			var item_index: int = preset_option_button.item_count - 1
			preset_option_button.set_item_metadata(item_index, str(entry["path"]))


func _read_preset_file(preset_path: String) -> Variant:
	var file: FileAccess = FileAccess.open(preset_path, FileAccess.READ)
	if file == null:
		_error("Couldn't read preset at '%s'!" % preset_path)
		return null
	var preset_data: Variant = file.get_var()
	file.close()
	return preset_data


func _apply_preset_at_index(index: int) -> void:
	if index < 0 or index >= preset_option_button.item_count or preset_option_button.is_item_separator(index):
		return

	var preset_path: String = str(preset_option_button.get_item_metadata(index))
	_is_loading_preset = true
	if preset_path.is_empty():
		threshold_spinbox.set_value_no_signal(DEFAULT_THRESHOLD_DB)
		min_duration_spinbox.set_value_no_signal(DEFAULT_MIN_DURATION_SEC)
		padding_spinbox.set_value_no_signal(DEFAULT_PADDING_FRAMES)
		apply_group_checkbox.set_pressed_no_signal(DEFAULT_APPLY_TO_GROUP)
		ripple_checkbox.set_pressed_no_signal(DEFAULT_RIPPLE_DELETE)
	else:
		var raw_data: Variant = _read_preset_file(preset_path)
		if typeof(raw_data) == TYPE_DICTIONARY:
			var preset_data: Dictionary = raw_data as Dictionary
			threshold_spinbox.set_value_no_signal(preset_data.get("threshold", DEFAULT_THRESHOLD_DB) as float)
			min_duration_spinbox.set_value_no_signal(preset_data.get("min_duration", DEFAULT_MIN_DURATION_SEC) as float)
			padding_spinbox.set_value_no_signal(preset_data.get("padding", DEFAULT_PADDING_FRAMES) as float)
			apply_group_checkbox.set_pressed_no_signal(preset_data.get("apply_to_group", DEFAULT_APPLY_TO_GROUP) as bool)
			ripple_checkbox.set_pressed_no_signal(preset_data.get("ripple_delete", DEFAULT_RIPPLE_DELETE) as bool)
	_is_loading_preset = false

	_update_preset_buttons_state()
	if current_clip_id != -1:
		_calculate_silences()


func _update_preset_buttons_state() -> void:
	var selected_index: int = preset_option_button.selected
	var is_modified: bool = selected_index == -1
	var is_user_preset: bool = false
	if selected_index >= 0 and not preset_option_button.is_item_separator(selected_index):
		is_user_preset = not str(preset_option_button.get_item_metadata(selected_index)).is_empty()

	preset_save_button.disabled = not is_modified
	preset_save_button.modulate = _get_icon_color(not preset_save_button.disabled)

	preset_delete_button.disabled = not is_user_preset
	preset_delete_button.modulate = _get_icon_color(not preset_delete_button.disabled)


func _get_icon_color(enabled: bool) -> Color:
	if enabled:
		return get_theme_color("icon_enabled", "StartupScreen") if has_theme_color("icon_enabled", "StartupScreen") else Color.WHITE
	return get_theme_color("icon_disabled", "StartupScreen") if has_theme_color("icon_disabled", "StartupScreen") else Color(1.0, 1.0, 1.0, 0.2)


func _on_preset_option_button_item_selected(index: int) -> void:
	_apply_preset_at_index(index)


func _on_preset_save_button_pressed() -> void:
	if _active_dialog != null:
		return

	var dialog: ConfirmationDialog = ConfirmationDialog.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	var line_edit: LineEdit = LineEdit.new()
	dialog.title = tr("Save preset")
	line_edit.placeholder_text = tr("Preset name")
	line_edit.select_all_on_focus = true
	vbox.add_child(line_edit)
	dialog.add_child(vbox)
	_active_dialog = dialog

	var confirm_lambda: Callable = func() -> void:
			_save_custom_preset(line_edit.text)
			_clear_active_dialog.call_deferred(dialog)
			dialog.queue_free.call_deferred()

	dialog.confirmed.connect(confirm_lambda)
	dialog.canceled.connect(func() -> void:
			_clear_active_dialog.call_deferred(dialog)
			dialog.queue_free.call_deferred())
	dialog.close_requested.connect(func() -> void:
			_clear_active_dialog.call_deferred(dialog)
			dialog.queue_free.call_deferred())
	line_edit.text_submitted.connect(func(_text: String) -> void:
			confirm_lambda.call())

	dialog.content_scale_factor = Settings.data.display_scale
	add_child(dialog)
	dialog.popup_centered(Vector2i(Vector2(300, 100) * Settings.data.display_scale))
	line_edit.grab_focus()


func _save_custom_preset(preset_name: String) -> void:
	var clean_name: String = preset_name.strip_edges()
	if clean_name.is_empty():
		clean_name = tr("Custom")

	var user_presets_path: String = get_user_presets_path()
	if not DirAccess.dir_exists_absolute(user_presets_path):
		if DirAccess.make_dir_recursive_absolute(user_presets_path) != OK:
			_error("Couldn't create presets directory at '%s'!" % user_presets_path)
			return

	var file_base_name: String = clean_name.to_lower().validate_filename()
	if file_base_name.is_empty():
		file_base_name = "custom"
	var save_path: String = user_presets_path.path_join(file_base_name + ".preset")

	var preset_data: Dictionary = {
			"name": clean_name,
			"threshold": threshold_spinbox.value,
			"min_duration": min_duration_spinbox.value,
			"padding": padding_spinbox.value,
			"apply_to_group": apply_group_checkbox.button_pressed,
			"ripple_delete": ripple_checkbox.button_pressed }

	var file: FileAccess = FileAccess.open(save_path, FileAccess.WRITE)
	if file == null:
		_error("Couldn't save preset to '%s'!" % save_path)
		return
	file.store_var(preset_data)
	file.close()

	_load_presets()
	for i: int in preset_option_button.item_count:
		if not preset_option_button.is_item_separator(i) and str(preset_option_button.get_item_metadata(i)) == save_path:
			preset_option_button.select(i)
			break
	_update_preset_buttons_state()


func _on_preset_delete_button_pressed() -> void:
	var selected_index: int = preset_option_button.selected
	if selected_index <= 0 or preset_option_button.is_item_separator(selected_index):
		return

	var preset_path: String = str(preset_option_button.get_item_metadata(selected_index))
	if not preset_path.is_empty() and FileAccess.file_exists(preset_path):
		if DirAccess.remove_absolute(preset_path) != OK:
			_error("Couldn't delete preset at '%s'!" % preset_path)
	_load_presets()
	preset_option_button.select(0)
	_apply_preset_at_index(0)


func _clear_active_dialog(dialog: ConfirmationDialog) -> void:
	if _active_dialog == dialog:
		_active_dialog = null


func _on_cancel_pressed() -> void:
	if _active_dialog == null:
		_stop_playback()
		PopupManager.close(PopupManager.AUTO_CUT)


func _on_confirm_pressed() -> void:
	_stop_playback()
	var clip: ClipData = ClipLogic.get_data(current_clip_id)
	ClipLogic.auto_cut_silence(clip, local_ranges, apply_group_checkbox.button_pressed, ripple_checkbox.button_pressed)
	PopupManager.close_all()


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
