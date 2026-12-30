extends Node


signal project_ready
signal timeline_end_update(new_end: int)
signal render_region_updated

signal resolution_changed
signal framerate_changed


const EXTENSION: String = ".gozen"
const RECENT_PROJECTS_FILE: String = "user://recent_projects"

const AUTO_SAVE_TIME: int = 5 * 60


var data: ProjectData = ProjectData.new()
var is_loaded: bool = false

var unsaved_changes: bool = false : set = _unsaved_changes
var auto_save_timer: Timer



func _ready() -> void:
	get_window().close_requested.connect(_on_close)


func _unsaved_changes(value: bool) -> void:
	if unsaved_changes != value:
		unsaved_changes = value
		if is_loaded:
			var title: String = "GoZen - " + get_project_name()
			if unsaved_changes:
				title += " (*)"
			get_window().title = title


func _setup_logic() -> void:
	FileLogic.files = data.files
	ClipLogic.clips = data.clips
	TrackLogic.tracks = data.tracks
	MarkerLogic.markers = data.markers
	FolderLogic.folders = data.folders

	TrackLogic.prepare_data()


func new_project(request: RequestProjectNew) -> void:
	var loading_overlay: ProgressOverlay = PopupManager.get_popup(PopupManager.PROGRESS)

	loading_overlay.update_title(tr("New project"))
	loading_overlay.update(0, tr("Initialize new project ..."))

	set_project_path(request.project_path)
	set_resolution(request.resolution)
	set_framerate(request.framerate, true)
	data.render_region = Vector2i(0, int(request.framerate * 60.0))
	_setup_logic()

	loading_overlay.update(50, tr("Setting up playback ..."))
	for index: int in request.track_amount:
		TrackLogic._add_track(index)

	loading_overlay.update(99, tr("Finalizing ..."))
	get_window().title = "GoZen - %s" % get_project_name()
	_update_recent_projects(get_project_path())
	PopupManager.close_all()
	if not data.project_path.is_empty():
		save()

	set_background_color(request.background_color)

	is_loaded = true
	if not data.project_path.is_empty():
		_auto_save()
	project_ready.emit()
	Timeline.focus_on_playhead.call_deferred()


func save(auto_saved: bool = false) -> void:
	if data.project_path.is_empty():
		return save_as()

	FileLogic.move_cached_images()
	data.playhead = EditorCore.frame_nr

	# Capture project thumbnail.
	# We check if image is not fully black, else we skip.
	var thumb: Image = EditorCore.viewport.get_texture().get_image()
	if thumb and not thumb.is_empty():
		var is_black: bool = true
		var sample_img: Image = thumb.duplicate()
		sample_img.resize(16, 16, Image.INTERPOLATE_NEAREST)
		for y: int in 16:
			for x: int in 16:
				if sample_img.get_pixel(x, y).get_luminance() > 0.05:
					is_black = false
					break
			if not is_black:
				break
		if not is_black:
			Thumbnailer.save_project_thumb(get_project_path(), thumb)

	var was_unsaved: bool = unsaved_changes
	unsaved_changes = false
	if DataManager.save_data(get_project_path(), data):
		unsaved_changes = was_unsaved
		if auto_saved:
			NotificationManager.error(tr("Something went wrong whilst auto-saving project!") + str(FileAccess.get_open_error()))
		else:
			NotificationManager.error(tr("Something went wrong whilst saving project!") + str(FileAccess.get_open_error()))
		return
	elif was_unsaved and auto_saved:
		NotificationManager.info(tr("Project auto-saved successfully!"))
	elif not auto_saved:
		NotificationManager.info(tr("Project saved successfully!"))


func save_as() -> void:
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Save project as ..."),
			FileDialog.FILE_MODE_SAVE_FILE,
			["*%s;%s" % [EXTENSION, tr("GoZen project file")]])
	dialog.current_dir = get_picker_path(OS.SYSTEM_DIR_MOVIES)

	dialog.file_selected.connect(_save_as)
	add_child(dialog)
	dialog.popup_centered()


func archive_as() -> void:
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Archive project as ..."),
			FileDialog.FILE_MODE_SAVE_FILE,
			["*.zip;" + tr("ZIP Archive")])
	dialog.current_dir = get_picker_path(OS.SYSTEM_DIR_MOVIES)

	dialog.file_selected.connect(_archive_project)
	add_child(dialog)
	dialog.popup_centered()


func _archive_project(zip_path: String) -> void:
	if not zip_path.ends_with(".zip"):
		zip_path += ".zip"

	var loading_overlay: ProgressOverlay = PopupManager.get_popup(PopupManager.PROGRESS)
	loading_overlay.update_title(tr("Archiving project"))
	loading_overlay.update(0, tr("Preparing files ..."))

	var archive_data: Dictionary = data.serialize()
	var file_count: int = data.files.size()

	Threader.add_task(
			_archive_task.bind(zip_path, archive_data, file_count, loading_overlay),
			_on_archive_finished)


func _archive_task(zip_path: String, archive_data: Dictionary, file_count: int, loading_overlay: ProgressOverlay) -> void:
	var packer: ZIPPacker = ZIPPacker.new()
	var err: int = packer.open(zip_path)
	if err:
		_error("open zip packer at ", zip_path)
		loading_overlay.update.call_deferred(0, tr("Failed to open zip packer!"))
		return

	var current_file: int = 0
	var project_name: String = get_project_name() + EXTENSION
	archive_data["project_path"] = "./" + project_name

	for file_id: int in archive_data["files"]:
		var file_dict: Dictionary = archive_data["files"][file_id]
		var old_path: String = file_dict["path"]
		if not old_path.begins_with("temp://"):
			var new_name: String = str(file_id) + "_" + old_path.get_file()
			var new_path: String = "./raw/" + new_name
			file_dict["path"] = new_path

			err = packer.start_file("raw/" + new_name)
			var file: FileAccess = FileAccess.open(old_path, FileAccess.READ)
			if file:
				var chunk_size: int = 1024 * 1024 * 10 # 10MB chunks.
				var file_len: int = file.get_length()
				var bytes_read: int = 0

				while true:
					var buffer: PackedByteArray = file.get_buffer(chunk_size)
					if buffer.size() > 0:
						err = packer.write_file(buffer)
						bytes_read += buffer.size()

						var file_progress: float = float(bytes_read) / float(maxi(1, file_len))
						var total_progress: int = int(((float(current_file) + file_progress) / float(maxi(1, file_count))) * 90)
						loading_overlay.update.call_deferred(total_progress, tr("Zipping: %s") % new_name)

					if buffer.size() < chunk_size:
						break
				file.close()
			err = packer.close_file()

		current_file += 1
		loading_overlay.update.call_deferred(int((float(current_file) / float(maxi(1, file_count))) * 90), tr("Zipping files ..."))
	err = packer.start_file(project_name)

	var project_str: String = var_to_str(archive_data)
	err = packer.write_file(project_str.to_utf8_buffer())
	err = packer.close_file()
	err = packer.close()
	loading_overlay.update.call_deferred(100, tr("Archive complete!"))


func _on_archive_finished() -> void:
	await get_tree().create_timer(1.0).timeout
	NotificationManager.info(tr("Archiving finished"))
	PopupManager.close(PopupManager.PROGRESS)


func open(new_project_path: String) -> void:
	var loading_overlay: ProgressOverlay = PopupManager.get_popup(PopupManager.PROGRESS)

	loading_overlay.update_title(tr("Loading project"))
	loading_overlay.update(0, tr("Initializing ..."))
	loading_overlay.update_bar(1)

	data = ProjectData.new()

	if DataManager.load_data(new_project_path, data):
		_error("Something went wrong whilst loading project! ", FileAccess.get_open_error())

	set_project_path(new_project_path)
	_print_project_info()
	var base_dir: String = new_project_path.get_base_dir()
	for file: FileData in data.files.values():
		if file.path.begins_with("./"):
			file.path = base_dir.path_join(file.path.trim_prefix("./"))

	loading_overlay.update(5, tr("Setting up timeline ..."))
	set_framerate(data.framerate, true)
	_setup_logic()

	# 7% = Timeline ready to accept clips.
	loading_overlay.update(7, tr("Loading project files ..."))

	var missing_files: Array[FileData] = []
	for file: FileData in data.files.values():
		if not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path):
			missing_files.append(file)

	FileLogic._startup_loading()
	loading_overlay.update_bar(98)

	var all_loaded: bool = false
	while not all_loaded:
		all_loaded = true
		for file: FileData in data.files.values():
			if file.type & (Type.VIDEO | Type.AUDIO) and not FileLogic.data.has(file.id):
				all_loaded = false
				break
		if not all_loaded:
			await get_tree().process_frame

	EffectsHandler.sync_project_effects(data.clips, data.files)

	# 99% = Finalizing.
	loading_overlay.update(99, tr("Finalizing ..."))
	_update_recent_projects(get_project_path())

	loading_overlay.set_bar(100)
	get_window().title = "GoZen - %s" % get_project_path().get_file().get_basename()
	PopupManager.close(PopupManager.PROGRESS)

	is_loaded = true
	project_ready.emit()
	update_timeline_end()
	unsaved_changes = false
	_auto_save()
	await get_tree().process_frame
	EditorCore.set_frame(data.playhead)
	Timeline.focus_on_playhead.call_deferred()

	if not missing_files.is_empty():
		var popup: Control = PopupManager.get_popup(PopupManager.FILES_MISSING)
		popup.call("set_data", missing_files)


func open_project() -> void:
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Open project"), FileDialog.FILE_MODE_OPEN_FILE,
			["*%s;%s" % [EXTENSION, tr("GoZen project files")]])

	var default_dir: String = Settings.get_default_project_path()
	var current_base: String = get_project_base_folder()
	if not current_base.is_empty():
		dialog.current_dir = current_base
	elif not default_dir.is_empty():
		dialog.current_dir = default_dir
	else:
		dialog.current_dir = get_picker_path(OS.SYSTEM_DIR_MOVIES)

	dialog.file_selected.connect(_open_project)
	add_child(dialog)
	dialog.popup_centered()


func _auto_save() -> void:
	if auto_save_timer == null:
		auto_save_timer = Timer.new()
		add_child(auto_save_timer)
		auto_save_timer.timeout.connect(_auto_save)
		auto_save_timer.start(AUTO_SAVE_TIME)
		return

	if Settings.get_auto_save():
		if is_loaded and not RenderManager.is_encoding and not data.project_path.is_empty() and unsaved_changes:
			save.call_deferred(true)
		auto_save_timer.start(AUTO_SAVE_TIME)
	else:
		auto_save_timer.stop()


func _update_recent_projects(new_path: String) -> void:
	if new_path.is_empty():
		return

	var paths: Array[String] = []
	var file: FileAccess
	if FileAccess.file_exists(RECENT_PROJECTS_FILE):
		file = FileAccess.open(RECENT_PROJECTS_FILE, FileAccess.READ)
		while not file.eof_reached():
			var line: String = file.get_line().strip_edges()
			if not line.is_empty() and line != new_path and not paths.has(line):
				paths.append(line)
		file.close()
	paths.insert(0, new_path)

	file = FileAccess.open(RECENT_PROJECTS_FILE, FileAccess.WRITE)
	for project_path: String in paths:
		file.store_line(project_path)
	file.close()


func _open_project(file_path: String) -> void:
	check_unsaved_and_perform(func() -> void:
			_cleanup()
			await get_tree().process_frame
			await open(file_path))


func _save_as(new_project_path: String) -> void:
	if new_project_path.get_extension().to_lower() != EXTENSION.replace(".", ""):
		new_project_path += EXTENSION
	set_project_path(new_project_path)
	save()
	_update_recent_projects(new_project_path)


func _on_close() -> void:
	check_unsaved_and_perform(func() -> void: get_tree().quit())


func check_unsaved_and_perform(callback: Callable) -> void:
	if not unsaved_changes or (data.files.is_empty() and data.clips.is_empty()):
		callback.call()
		return

	if auto_save_timer != null:
		auto_save_timer.paused = true

	var popup: Control = PopupManager.get_popup(PopupManager.SAVE_ON_EXIT)
	popup.call("set_data", callback)


func _cleanup() -> void:
	is_loaded = false
	unsaved_changes = false
	if auto_save_timer != null:
		auto_save_timer.stop()

	EditorCore.is_playing = false
	for video_id: int in EditorCore.active_tasks:
		WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int)
	EditorCore.active_tasks.clear()

	for player: AudioPlayer in EditorCore.audio_players:
		if player != null:
			player.stop()

	EditorCore.loaded_clips.clear()
	EditorCore.clips_to_update.clear()
	EditorCore.clips_instance_index.clear()
	EditorCore.clip_instances.clear()

	FileLogic._mutex.lock()
	FileLogic.video_pools.clear()
	FileLogic.audio_pools.clear()
	FileLogic.audio_wave.clear()
	FileLogic.data.clear()
	FileLogic.scene_module_paths.clear()
	FileLogic._pending_scene_security.clear()
	FileLogic._missing_file_ids.clear()
	FileLogic._mutex.unlock()

	for file_id: int in FileLogic.files:
		FileLogic.deleted.emit(file_id)
	FileLogic.files.clear()

	ClipLogic.clips.clear()
	ClipLogic.clear_selection()
	ClipLogic.copied_clips.clear()

	TrackLogic.tracks.clear()
	TrackLogic.track_clips.clear()

	MarkerLogic.markers.clear()
	MarkerLogic.dragged_marker = null

	for folder: String in FolderLogic.folders:
		FolderLogic.deleted.emit(folder)
	FolderLogic.folders.clear()

	Thumbnailer.clear_file_thumbs()
	Thumbnailer.clear_clip_previews()

	UndoManager.clear_history()

	data = ProjectData.new()


#--- Project setters & getters ---

func set_project_path(new_project_path: String) -> void:
	data.project_path = new_project_path
	unsaved_changes = true


func get_project_path() -> String: return data.project_path
func get_project_name() -> String: return data.project_path.get_file().get_basename()
func get_project_base_folder() -> String: return data.project_path.get_base_dir()


func get_picker_path(fallback: OS.SystemDir) -> String:
	var dir: String = get_project_base_folder()
	if not dir.is_empty():
		return dir

	dir = OS.get_system_dir(fallback)
	if dir.is_empty():
		dir = OS.get_environment("USERPROFILE") if OS.has_feature("windows") else OS.get_environment("HOME")

	if dir.is_empty():
		_error("Failed to get any path for picker")
	return dir


func set_resolution(resolution: Vector2i) -> void:
	var old_resolution: Vector2i = data.resolution
	resolution.x += resolution.x % 2
	resolution.y += resolution.y % 2
	if old_resolution == resolution:
		return

	var ratio: Vector2 = Vector2(resolution) / Vector2(old_resolution)
	data.resolution = resolution

	# Made this build in as it only needs to happen here. Not clean, I know, but
	# don't care for now. XD
	var _update_effect: Callable = func(effect: Effect, new_ratio: Vector2) -> void:
		var scale_params: Array[String] = []
		if effect.id == "transform":
			scale_params = ["pivot", "position"]
		elif effect.id == "rounded_corners":
			scale_params = ["size", "center"]
		elif effect.id == "vignette":
			scale_params = ["center"]
		elif effect.id == "color":
			scale_params = ["pos_1", "pos_2"]

		if scale_params.is_empty():
			return

		for param_id: String in scale_params:
			if effect.keyframes.has(param_id):
				var frames: Dictionary = effect.keyframes[param_id]
				for frame: int in frames.keys():
					var value: Variant = frames[frame]
					if typeof(value) == TYPE_VECTOR2I or typeof(value) == TYPE_VECTOR2:
						frames[frame] = Vector2i(value as Vector2 * new_ratio)
					elif typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT:
						if param_id.ends_with("y") or param_id == "height":
							frames[frame] = value as float * new_ratio.y
						else:
							frames[frame] = value as float * new_ratio.x

			if effect.keyframe_handles.has(param_id):
				var param_handles: Dictionary = effect.keyframe_handles[param_id] as Dictionary
				for component_key: String in param_handles:
					var component_handles: Dictionary = param_handles[component_key] as Dictionary
					var scale_factor: float = new_ratio.y if (component_key == "y" or (component_key == "" and (param_id.ends_with("y") or param_id == "height"))) else new_ratio.x
					for frame: int in component_handles.keys():
						var handle_value: Vector4 = component_handles[frame] as Vector4
						handle_value.y *= scale_factor
						handle_value.w *= scale_factor
						component_handles[frame] = handle_value

			for param: EffectParam in effect.params:
				if param.id == param_id:
					var value: Variant = param.default_value
					if typeof(value) == TYPE_VECTOR2I or typeof(value) == TYPE_VECTOR2:
						param.default_value = Vector2i(value as Vector2 * ratio)
					elif typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT:
						if param_id.ends_with("y") or param_id == "height":
							param.default_value = value as float * ratio.y
						else:
							param.default_value = value as float * ratio.x
		effect._cache_dirty = true

	if is_loaded:
		for file: FileData in FileLogic.files.values():
			if file.text_effect:
				_update_effect.call(file.text_effect, ratio)

		for clip: ClipData in ClipLogic.clips.values():
			if clip.effects.color_effect:
				_update_effect.call(clip.effects.color_effect, ratio)
			for effect: Effect in clip.effects.video:
				_update_effect.call(effect, ratio)

		EffectsHandler.effects_updated.emit()

	unsaved_changes = true
	resolution_changed.emit()


func get_resolution() -> Vector2i: 		  return data.resolution
func get_resolution_center() -> Vector2i: return data.resolution / 2.0


func set_framerate(new_framerate: float, force: bool = false) -> void:
	if not force and is_equal_approx(data.framerate, new_framerate): return

	var old_framerate: float = data.framerate
	data.framerate = new_framerate
	EditorCore.frame_time = 1.0 / data.framerate
	unsaved_changes = true

	if is_loaded:
		data.playhead = EditorCore.frame_nr
		var ratio: float = new_framerate / old_framerate

		for file: FileData in FileLogic.files.values():
			file.duration = maxi(1, roundi(file.duration * ratio))
			if file.text_effect:
				_scale_keyframes(file.text_effect, ratio)

			if file.type & (Type.AUDIO | Type.VIDEO):
				FileLogic.clear_audio_wave(file.id)
				Threader.add_task(FileLogic._create_wave.bind(file), FileLogic._on_wave_ready.bind(file))

		for clip: ClipData in ClipLogic.clips.values():
			clip.start = roundi(clip.start * ratio)
			clip.begin = roundi(clip.begin * ratio)
			clip.duration = maxi(1, roundi(clip.duration * ratio))
			clip.effects.fade_visual = Vector2i(roundi(clip.effects.fade_visual.x * ratio), roundi(clip.effects.fade_visual.y * ratio))
			clip.effects.fade_audio = Vector2i(roundi(clip.effects.fade_audio.x * ratio), roundi(clip.effects.fade_audio.y * ratio))

			for effect: Effect in clip.effects.video:
				_scale_keyframes(effect, ratio)
			for effect: Effect in clip.effects.audio:
				_scale_keyframes(effect, ratio)
			if clip.effects.color_effect:
				_scale_keyframes(clip.effects.color_effect, ratio)

		for marker: MarkerData in MarkerLogic.markers:
			marker.frame_nr = roundi(marker.frame_nr * ratio)

		MarkerLogic.markers.sort_custom(MarkerLogic._sort)

		data.playhead = roundi(data.playhead * ratio)
		data.render_region = Vector2i(roundi(data.render_region.x * ratio), roundi(data.render_region.y * ratio))

		for track_data: TrackLogic.TrackClips in TrackLogic.track_clips:
			track_data.sort()

		Timeline.zoom = clampf(Timeline.zoom / ratio, 0.01, 200.0)

		update_timeline_end()
		EditorCore.is_playing = false
		EditorCore.frame_nr = data.playhead
		EditorCore.visual_frame_nr = data.playhead
		render_region_updated.emit()
		ClipLogic.updated.emit()

		UndoManager.clear_history()

	framerate_changed.emit()


func _scale_keyframes(effect: Effect, ratio: float) -> void:
	for param_id: String in effect.keyframes.keys():
		var new_keys: Dictionary[int, Variant] = {}
		var frames: Dictionary = effect.keyframes[param_id]
		for frame: int in frames.keys():
			new_keys[roundi(frame * ratio)] = frames[frame]
		effect.keyframes[param_id] = new_keys

	for param_id: String in effect.keyframe_transitions.keys():
		var new_transitions: Dictionary[int, int] = {}
		var transitions: Dictionary = effect.keyframe_transitions[param_id] as Dictionary
		for frame: int in transitions.keys():
			new_transitions[roundi(frame * ratio)] = transitions[frame] as int
		effect.keyframe_transitions[param_id] = new_transitions

	for param_id: String in effect.keyframe_handles.keys():
		var param_handles: Dictionary = effect.keyframe_handles[param_id] as Dictionary
		for component_key: String in param_handles.keys():
			var new_handles: Dictionary[int, Vector4] = {}
			var handles: Dictionary = param_handles[component_key] as Dictionary
			for frame: int in handles.keys():
				new_handles[roundi(frame * ratio)] = handles[frame] as Vector4
			param_handles[component_key] = new_handles
	effect._cache_dirty = true


func get_framerate() -> float:
	return data.framerate


func update_timeline_end() -> void:
	var end: int = 0
	for track: int in TrackLogic.tracks.size():
		if TrackLogic.track_clips[track].clips.size() != 0:
			var clip: ClipData = TrackLogic.track_clips[track].clips[-1]
			if clip:
				end = max(end, clip.end)
	data.timeline_end = maxi(end - 1, 0)
	unsaved_changes = true
	timeline_end_update.emit(end)


func set_background_color(color: Color) -> void:
	data.background_color = color
	EditorCore.set_background_color(color)
	unsaved_changes = true


func set_render_toggle(value: bool) -> void:
	if data.use_render_region != value:
		var previous_value: bool = data.use_render_region
		UndoManager.create_action("Toggle render region")
		UndoManager.add_do(_set_render_toggle.bind(value))
		UndoManager.add_undo(_set_render_toggle.bind(previous_value))
		UndoManager.commit_action()


func _set_render_toggle(value: bool) -> void:
	data.use_render_region = value
	unsaved_changes = true
	render_region_updated.emit()


func set_render_region_in(new_in: int = EditorCore.frame_nr) -> void:
	var region: Vector2i = data.render_region
	region.x = new_in
	set_render_region(region)


func set_render_region_out(new_out: int = EditorCore.frame_nr) -> void:
	if new_out == data.render_region.x:
		if data.render_region == Vector2i.ZERO and not data.use_render_region:
			return

		var previous_region: Vector2i = data.render_region
		var previous_use_region: bool = data.use_render_region
		UndoManager.create_action("Clear render region")
		UndoManager.add_do(_set_render_state.bind(Vector2i.ZERO, false))
		UndoManager.add_undo(_set_render_state.bind(previous_region, previous_use_region))
		UndoManager.commit_action()
	else:
		var region: Vector2i = data.render_region
		region.y = new_out
		set_render_region(region)


func set_render_region(region: Vector2i) -> void:
	if region != Vector2i.ZERO and region.x >= region.y: # Invalid region.
		region.y = region.x + int(data.framerate)
	if data.render_region != region:
		var previous_region: Vector2i = data.render_region
		UndoManager.create_action("Set render region")
		UndoManager.add_do(_set_render_region.bind(region))
		UndoManager.add_undo(_set_render_region.bind(previous_region))
		UndoManager.commit_action()


func _set_render_region(region: Vector2i) -> void:
	data.render_region = region
	unsaved_changes = true
	render_region_updated.emit()


func _set_render_state(region: Vector2i, use_region: bool) -> void:
	data.render_region = region
	data.use_render_region = use_region
	unsaved_changes = true
	render_region_updated.emit()


#--- Print logic ---

func _print_project_info() -> void:
	print_rich(Format.HEADER % ["purple", "Project opened"])
	_info("Name", get_project_name())
	_info("Path", get_project_path())
	_info("Resolution", "%dx%d" % [data.resolution.x, data.resolution.y])
	_info("Framerate", data.framerate)
	_info("Tracks amount", data.tracks.size())
	_info("Files amount", data.files.size())
	_info("Clips amount", data.clips.size())
	_info("Markers amount", data.markers.size())
	_info("Playhead position", data.playhead)
	_info("Timeline end", data.timeline_end)
	_info("Background color", "#" + data.background_color.to_html())
	_info("Render region", "%s (%s)" % [data.render_region, "Enabled" if data.use_render_region else "Disabled"])
	print_rich(Format.FOOTER % "purple")


func _info(title: String, ...args: Array) -> void: print_rich(Format.DEBUG % [title, " ".join(args)])
func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
