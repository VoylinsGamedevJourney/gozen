extends Control

const MAX_DURATION_DEFAULT: float = 300.0


@export var video_file_label: Label
@export var audio_play_button: TextureButton
@export var offset_spinbox: SpinBox
@export var file_b_list: OptionButton

@export var file_a_wave: ATOWave
@export var file_b_wave: ATOWave

@export var file_a_player: AudioStreamPlayer
@export var file_b_player: AudioStreamPlayer


var current_file_id: int = -1
var current_clip_id: int = -1
var file_b_id: int = -1

var _scrub_time: float = -1.0



func _ready() -> void:
	for wave: ATOWave in [file_a_wave, file_b_wave]:
		if wave.zoom_requested.connect(_on_wave_zoom_requested):
			_error("Couldn't connect 'zoom_requested' on '%s'!" % wave)
	file_b_list.grab_focus()


func _on_wave_zoom_requested(new_duration: float) -> void:
	for wave: ATOWave in [file_a_wave, file_b_wave]:
		wave.preview_duration = new_duration
		wave.queue_redraw()


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		_on_cancel_button_pressed()
	elif event.is_action_pressed("timeline_play_pause"):
		if not file_a_player.playing:
			_start_playback(file_a_wave.get("playback_position") as float)
		else:
			_stop_playback()
		get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	var is_playing: bool = file_a_player.playing or file_b_player.playing
	if _scrub_time != -1.0:
		if is_playing: _stop_playback()

		for wave: ATOWave in [file_a_wave, file_b_wave]:
			wave.set("playback_position", _scrub_time)
			wave.queue_redraw()

		if is_playing: _start_playback(_scrub_time)
		_scrub_time = -1.0
	is_playing = file_a_player.playing or file_b_player.playing
	if not is_playing: return

	var playback_position: float = file_a_player.get_playback_position()
	if file_b_id != -1 and not file_b_player.playing and playback_position >= offset_spinbox.value:
		var b_len: float = file_b_player.stream.get_length() if file_b_player.stream else 0.0
		if b_len == 0.0 or (playback_position - offset_spinbox.value) < b_len:
			if file_b_player.stream:
				file_b_player.play(playback_position - offset_spinbox.value)

	var max_duration: float = MAX_DURATION_DEFAULT
	if file_a_player.stream and file_a_player.stream.get_length() > 0.0:
		max_duration = file_a_player.stream.get_length()
	elif file_b_player.stream and file_b_player.stream.get_length() > 0.0:
		max_duration = file_b_player.stream.get_length() + offset_spinbox.value

	if playback_position >= max_duration:
		_stop_playback()
		playback_position = 0.0

	for wave: ATOWave in [file_a_wave, file_b_wave]:
		wave.set("playback_position", playback_position)
		wave.queue_redraw()


func load_data(id: int, is_file: bool) -> void:
	var file_a: FileData
	var target_file_b_id: int = -1
	var target_offset: float = 0.0

	if is_file:
		current_file_id = id
		current_clip_id = -1
		file_a = FileLogic.get_data(current_file_id)
		file_a_wave.set("file_id", current_file_id)
		if file_a.ato_active:
			target_file_b_id = file_a.ato_file
			target_offset = file_a.ato_offset
	else:
		current_file_id = -1
		current_clip_id = id
		var clip: ClipData = ClipLogic.get_data(current_clip_id)
		file_a = FileLogic.get_data(clip.file)
		file_a_wave.set("file_id", file_a.id)
		if clip.effects.ato_active:
			target_file_b_id = clip.effects.ato_file
			target_offset = clip.effects.ato_offset

	var item_id: int = 1 # We start at 1 due to adding "None".
	var audio_files: Array[FileData] = FileLogic.get_all_audio_files()
	file_b_list.clear()

	# Add none option. (For deleting ATO)
	file_b_list.add_item(tr("None"))
	file_b_list.set_item_metadata(0, -1)

	var selected_idx: int = 0
	for audio_file: FileData in audio_files:
		if audio_file.id == file_a.id: continue

		file_b_list.add_item(audio_file.nickname)
		file_b_list.set_item_metadata(item_id, audio_file.id)
		if audio_file.id == target_file_b_id:
			selected_idx = item_id
		item_id += 1

	file_b_list.select(selected_idx)
	offset_spinbox.value = target_offset
	_on_audio_file_option_button_item_selected(selected_idx)

	video_file_label.text = file_a.nickname
	file_a_player.stream = FileLogic.get_audio_stream(file_a, 0)


func _on_replace_audio_button_pressed() -> void:
	var file_b: FileData = FileLogic.get_data(file_b_id)
	if file_b == null:
		file_b = FileData.new()
		file_b.id = -1

	if current_file_id != -1:
		var file_a: FileData = FileLogic.get_data(current_file_id)
		if file_a:
			FileLogic.apply_replace_audio(file_a, file_b, offset_spinbox.value)
	elif current_clip_id != -1:
		var clip: ClipData = ClipLogic.get_data(current_clip_id)
		if clip:
			ClipLogic.apply_replace_audio(clip, file_b_id, offset_spinbox.value)
	_on_cancel_button_pressed()


func _on_play_audio_button_pressed() -> void:
	if file_a_player.playing or file_b_player.playing:
		_stop_playback()
	else:
		_start_playback(file_a_wave.get("playback_position") as float)


func _on_audio_file_offset_spin_box_value_changed(value: float) -> void:
	file_b_wave.set("wave_offset", value)
	if file_a_player.playing:
		var playback_position: float = file_a_player.get_playback_position()
		_stop_playback()
		_start_playback(playback_position)


func _on_audio_file_option_button_item_selected(index: int) -> void:
	file_b_id = file_b_list.get_item_metadata(index)
	if file_b_id == -1:
		file_b_wave.set("file_id", -1)
		file_b_player.stream = null
	else:
		var file_b: FileData = FileLogic.get_data(file_b_id)
		file_b_wave.set("file_id", file_b_id)
		file_b_player.stream = FileLogic.get_audio_stream(file_b, 0)


func _on_cancel_button_pressed() -> void:
	_stop_playback()
	PopupManager.close(PopupManager.REPLACE_AUDIO)


func _start_playback(start_time: float) -> void:
	audio_play_button.texture_normal = load(Library.ICON_PAUSE)
	var played_anything: bool = false

	if file_a_player.stream:
		file_a_player.play(start_time)
		played_anything = true

	if file_b_id != -1: # Start B only if valid and time is past offset.
		var offset: float = offset_spinbox.value
		var b_time: float = start_time - offset
		if b_time < 0:
			file_b_player.stop()
		elif file_b_player.stream:
				file_b_player.play(b_time)
				played_anything = true

	if not played_anything: _stop_playback()


func _stop_playback() -> void:
	audio_play_button.texture_normal = load(Library.ICON_PLAY)
	for player: AudioStreamPlayer in [file_a_player, file_b_player]:
		player.stop()


func _on_wave_seek_request(playback_position: float) -> void:
	_scrub_time = playback_position


func _on_audio_wave_modifier_spin_box_value_changed(value: float) -> void:
	for wave: ATOWave in [file_a_wave, file_b_wave]:
		wave.set("wave_modifier", int(value))


## Try to do a good attempt on auto aligning the waveforms.
func _on_auto_align_button_pressed() -> void:
	if file_b_id == -1: return
	var file_a_id: int = current_file_id
	if current_file_id == -1 and current_clip_id != -1:
		file_a_id = ClipLogic.get_data(current_clip_id).file

	var wave_streams_a: Dictionary = FileLogic.audio_wave.get(file_a_id, {})
	var wave_streams_b: Dictionary = FileLogic.audio_wave.get(file_b_id, {})
	var wave_dict_a: Dictionary = wave_streams_a.get(-1, wave_streams_a.values()[0] if wave_streams_a.size() > 0 else {})
	var wave_dict_b: Dictionary = wave_streams_b.get(-1, wave_streams_b.values()[0] if wave_streams_b.size() > 0 else {})

	if wave_dict_a.is_empty() or wave_dict_b.is_empty():
		return

	var wave_a: PackedFloat32Array = wave_dict_a.get(1, PackedFloat32Array())
	var wave_b: PackedFloat32Array = wave_dict_b.get(1, PackedFloat32Array())
	if wave_a.is_empty() or wave_b.is_empty():
		return

	var framerate: float = Project.data.framerate
	var window_frames: int = int(120.0 * framerate) # 2 minute window.
	if wave_a.size() < window_frames or wave_b.size() < window_frames:
		window_frames = min(wave_a.size(), wave_b.size())
	if window_frames <= 0:
		return

	var best_a_start: int = 0
	var max_a_energy: float = -1.0
	var step_a: int = max(1, int(framerate)) # Check every second.
	for i: int in range(0, wave_a.size() - window_frames + 1, step_a):
		var energy: float = 0.0
		for j: int in window_frames:
			energy += wave_a[i + j]

		if energy > max_a_energy:
			max_a_energy = energy
			best_a_start = i

	var best_b_start: int = 0
	var max_dot: float = -1.0
	var coarse_step: int = max(1, int(framerate / 5.0)) # Check 5 times per second.
	var best_coarse_b: int = 0
	for i: int in range(0, wave_b.size() - window_frames + 1, coarse_step):
		var dot: float = 0.0
		for j: int in range(0, window_frames, 2): # Check every other sample for speed.
			dot += wave_a[best_a_start + j] * wave_b[i + j]

		if dot > max_dot:
			max_dot = dot
			best_coarse_b = i

	max_dot = -1.0
	var refine_start: int = max(0, best_coarse_b - coarse_step)
	var refine_end: int = min(wave_b.size() - window_frames, best_coarse_b + coarse_step)
	for i: int in range(refine_start, refine_end + 1):
		var dot: float = 0.0
		for j: int in window_frames:
			dot += wave_a[best_a_start + j] * wave_b[i + j]

		if dot > max_dot:
			max_dot = dot
			best_b_start = i

	var time_a: float = float(best_a_start) / framerate
	var time_b: float = float(best_b_start) / framerate
	var calculated_offset: float = time_a - time_b
	offset_spinbox.value = calculated_offset


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
