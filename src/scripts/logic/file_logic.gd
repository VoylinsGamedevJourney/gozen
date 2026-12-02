extends Node


signal added(file: FileData)
signal moved(file: FileData)
signal deleted(file_id: int)
signal reloaded(file: FileData)
signal path_updated(file: FileData)
signal nickname_changed(file: FileData)
signal ato_changed(file: FileData)
signal audio_wave_generated(file: FileData)
signal wave_loading(file: FileData, progress: int)

signal video_loaded(file: FileData)
signal audio_loaded(file: FileData)

signal request_drop_folder(screen_pos: Vector2)
signal files_dropped_and_loaded(files: Array[FileData], screen_pos: Vector2)


const MAX_16_BIT_VALUE: float = 32767.0 ## For the audio 16 bits/2 (stereo).
const MAX_CONCURRENT_VIDEO_LOADS: int = 4


var files: Dictionary[int, FileData]

# Runtime file data.
var data: Dictionary[int, Variant] = {} ## Can be Video, AudioStreamFFmpeg, Texture2D, Color, or Scene.
var scene_instances: Dictionary[int, Node] = {} ## { file: Scene instance }
var scene_module_paths: Dictionary[int, String] = {} ## { file_id: module_tres_path }
var audio_wave: Dictionary[int, Dictionary] = {} ## { file: { 1: wave_1, 5: wave_4, 16: wave_16 }} - Different detail levels.
var video_pools: Dictionary[int, Array] = {} ## { file: [Video] }
var audio_pools: Dictionary[int, Array] = {} ## { file: [AudioStreamFFmpeg] }

var files_dropping: bool = false
var drop_mouse_pos: Vector2 = Vector2.ZERO
var current_drop_folder: String = "/"

var wave_folder: String = OS.get_cache_dir().path_join("gozen").path_join("waves")

var _mutex: Mutex = Mutex.new()
var _video_load_queue: Array[FileData] = []
var _active_video_loads: int = 0



func has(id: int) -> bool: return files.has(id)
func get_data(id: int) -> FileData: return files.get(id)
func get_new_id(ids: Array = files.keys()) -> int: return Utils.get_unique_id(ids)


func _ready() -> void:
	Project.get_window().files_dropped.connect(dropped)
	Settings.on_video_cache_size_changed.connect(_update_video_cache_size)
	Settings.on_video_smart_seek_threshold.connect(_update_video_smart_seek_threshold)
	Project.resolution_changed.connect(_on_project_resolution_changed)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_check_external_modifications()


## Load everything on startup and give user indication of the progress.
func _startup_loading() -> void:
	for file: FileData in files.values():
		if not file.path.begins_with("temp://") and FileAccess.file_exists(file.path):
			var modified_time: int = FileAccess.get_modified_time(file.path)
			if modified_time != file.modified_time:
				file.modified_time = modified_time
				var extension: String = file.path.get_extension().to_lower()
				var is_audio: bool = extension in ProjectSettings.get_setting("extensions/audio")
				if is_audio or extension in ProjectSettings.get_setting("extensions/video"):
					file.duration = maxi(1, floori(Video.get_duration(file.path) * Project.data.framerate))
		load_data(file)


func _on_project_resolution_changed() -> void:
	for file: FileData in files.values():
		if file.type == Type.IMAGE:
			load_data(file)
			reloaded.emit(file)


#--- Handling ---

func add(paths: Array[String]) -> void:
	var existing_file_paths: Array[String] = []
	for file: FileData in files.values():
		existing_file_paths.append(file.path)

	UndoManager.create_action("Add file(s)")
	for path: String in paths:
		if path in existing_file_paths and not path.begins_with("temp://"):
			continue # Duplication check.
		var file: FileData = _create_file(path)
		if file:
			UndoManager.add_do(_restore.bind(file))
			UndoManager.add_undo(_delete.bind(file))
	UndoManager.commit_action()


func add_colors(html_colors: Array[String]) -> void:
	var paths: Array[String] = []
	for color: String in html_colors:
		paths.append("temp://color#" + color)
	add(paths)


func _create_file(path: String) -> FileData:
	var extension: String = path.get_extension().to_lower()
	var file: FileData = FileData.new()
	file.id = get_new_id()
	file.path = path
	file.nickname = path.get_file()

	if extension in ProjectSettings.get_setting("extensions/image"):
		file.type = Type.IMAGE
		file.duration = Settings.get_image_duration()
	elif extension in ProjectSettings.get_setting("extensions/audio"):
		file.type = Type.AUDIO
		file.duration = floori(Video.get_duration(path) * Project.data.framerate)
	elif extension in ProjectSettings.get_setting("extensions/video"):
		file.type = Type.VIDEO # We check later if the video is audio only.
		file.duration = floori(Video.get_duration(path) * Project.data.framerate)
	elif extension in ProjectSettings.get_setting("extensions/scene"):
		file.type = Type.SCENE
		file.duration = 300 # Temporary default.
	elif !path.contains("temp://"):
		printerr("FileLogic: Invalid file:", path)

	if !path.contains("temp://"):
		# This is the same function for all actual files, so we put it once here.
		file.modified_time = FileAccess.get_modified_time(path)
	else:
		var time_dict: Dictionary = Time.get_datetime_dict_from_system()
		if path == "temp://text":
			file.type = Type.TEXT
			file.duration = Settings.get_text_duration()
			file.nickname = "Text: Empty text"
			file.text_effect = (load(Library.EFFECT_TEXT) as Effect).deep_copy()
			file.text_effect.set_default_keyframe()
		elif path.begins_with("temp://image"):
			file.type = Type.IMAGE
			file.duration = Settings.get_image_duration()
			file.nickname = "Image %04d-%02d-%02d %02d:%02d:%02d" % [
					time_dict.year, time_dict.month, time_dict.day,
					time_dict.hour, time_dict.minute, time_dict.second]
		elif path.begins_with("temp://color"):
			file.type = Type.COLOR
			file.duration = Settings.get_color_duration()
			file.nickname = "Color #" + path.get_slice("#", 1)
	return null if file.type == Type.EMPTY else file


func delete(ids: Array[int]) -> void:
	UndoManager.create_action("Delete file")
	for clip: ClipData in ClipLogic.clips.values():
		if clip.file in ids:
			UndoManager.add_do(ClipLogic._delete.bind(clip))
			UndoManager.add_undo(ClipLogic._restore_clip.bind(clip))

	for file_id: int in ids:
		if has(file_id):
			UndoManager.add_do(_delete.bind(files[file_id]))
			UndoManager.add_undo(_restore.bind(files[file_id]))
	UndoManager.commit_action()


func _delete(file: FileData) -> void:
	for other_file: FileData in files.values():
		if other_file.ato_active and other_file.ato_file == file.id:
			other_file.ato_active = false
			other_file.ato_file = -1
			ato_changed.emit(other_file)

	for clip: ClipData in ClipLogic.clips.values():
		if clip.effects.ato_active and clip.effects.ato_file == file.id:
			clip.effects.ato_active = false
			clip.effects.ato_file = -1

	_mutex.lock()
	if !files.erase(file.id) or !data.erase(file.id):
		printerr("FileLogic: File id '%s' isn't present in files/data!" % file.id)

	if video_pools.has(file.id):
		video_pools.erase(file.id)

	scene_module_paths.erase(file.id)
	audio_pools.erase(file.id)
	audio_wave.erase(file.id)
	_mutex.unlock()

	Project.unsaved_changes = true
	FFmpeg.free_memory()
	deleted.emit(file.id)


func _restore(snapshot: FileData) -> void:
	files[snapshot.id] = snapshot
	load_data(snapshot)
	Project.unsaved_changes = true
	added.emit(snapshot)


func move(files_to_move: Array[FileData], target: String) -> void:
	UndoManager.create_action("Move file(s)")
	for file: FileData in files_to_move:
		UndoManager.add_do(_move.bind(file, target))
		UndoManager.add_undo(_move.bind(file, file.folder))
	UndoManager.commit_action()


func _move(file: FileData, target: String) -> void:
	file.folder = target
	Project.unsaved_changes = true
	moved.emit(file)


func change_nickname(file: FileData, new_name: String) -> void:
	UndoManager.create_action("Change file nickname")
	UndoManager.add_do(_change_nickname.bind(file, new_name))
	UndoManager.add_undo(_change_nickname.bind(file, file.nickname))
	UndoManager.commit_action()


func _change_nickname(file: FileData, new_name: String) -> void:
	file.nickname = new_name
	Project.unsaved_changes = true
	nickname_changed.emit(file)


## Pasting from clipboard (through InputManager).
func paste_image(image: Image) -> FileData:
	# Pasting images has changed, before (pre 0.20-beta) we would save the
	# image data directly to the `*.gozen` file which was bad for bigger
	# projects which have a lot of pastes/temp images.
	var path: String = save_pasted_image(image)

	# Add file to project.
	UndoManager.create_action("Paste Image")
	var file: FileData = FileData.new()
	file.id = get_new_id()
	file.path = path
	file.type = Type.IMAGE
	file.modified_time = FileAccess.get_modified_time(path)
	file.duration = Settings.get_image_duration()
	file.nickname = path.get_file()

	UndoManager.add_do(_restore.bind(file))
	UndoManager.add_undo(_delete.bind(file))
	UndoManager.commit_action()
	return file


func save_pasted_image(image: Image) -> String:
	# Quick create project, use cache folder.
	var folder: String = Project.get_project_base_folder()
	if folder.is_empty() or folder == "." or not DirAccess.dir_exists_absolute(folder):
		folder = OS.get_cache_dir().path_join("gozen")

	var date: String = Time.get_date_string_from_system()
	var file_name: String
	var saved_path: String
	var counter: int = 0
	folder = folder.path_join("images")
	DirAccess.make_dir_recursive_absolute(folder)

	# First check for webp, it's better than png imo. :p
	if image.get_size().x <= 16000 and image.get_size().y <= 16000:
		while true:
			file_name = "image_%s_%d.webp" % [date, counter]
			saved_path = folder.path_join(file_name)
			if !FileAccess.file_exists(saved_path):
				break
			counter += 1
		image.save_webp(saved_path, false, 0.8)
	else:
		while true:
			file_name = "image_%s_%d.png" % [date, counter]
			saved_path = folder.path_join(file_name)
			if !FileAccess.file_exists(saved_path):
				break
			counter += 1
		image.save_png(saved_path)
	return saved_path


func move_cached_images() -> void:
	var path: String = Project.get_project_base_folder()
	if path.is_empty() or path == "." or not DirAccess.dir_exists_absolute(path):
		return # Probably a temporary project?

	path = path.path_join("images")
	var cache_path: String = OS.get_cache_dir().path_join("gozen").path_join("images")
	for file: FileData in files.values():
		if file.type == Type.IMAGE and file.path.begins_with(cache_path) and FileAccess.file_exists(file.path):
			if not DirAccess.dir_exists_absolute(path): # Else there'll be an empty folder.
				DirAccess.make_dir_recursive_absolute(path)
			_move_cached_image(file, path)


func _move_cached_image(file: FileData, folder: String) -> void:
	var base_name: String = file.path.get_file().get_basename()
	var extension: String = file.path.get_extension()
	var target_path: String = folder.path_join(file.path.get_file())
	var counter: int = 1
	while FileAccess.file_exists(target_path):
		target_path = folder.path_join("%s_%d.%s" % [base_name, counter, extension])
		counter += 1

	var image_moved: bool = DirAccess.rename_absolute(file.path, target_path) == OK
	if not image_moved:
		if DirAccess.copy_absolute(file.path, target_path) == OK:
			DirAccess.remove_absolute(file.path)
			image_moved = true
		else:
			printerr("FileLogic: Failed to move cached image '%s' to '%s'!" % [file.path, target_path])

	if image_moved:
		file.path = target_path
		file.modified_time = FileAccess.get_modified_time(target_path)
		path_updated.emit(file)


func apply_replace_audio(file: FileData, audio_file: FileData, offset: float) -> void:
	var active: bool = audio_file.id != -1
	var affected_clips: Array[ClipData] = []
	for clip: ClipData in ClipLogic.clips.values():
		if clip.file == file.id:
			affected_clips.append(clip)

	if affected_clips.is_empty():
		_commit_ato(file, active, audio_file.id, offset, false,[])
		return

	var popup: Control = PopupManager.get_popup(PopupManager.APPLY_REPLACE_AUDIO)
	(popup.get("confirm_clips") as Signal).connect(
			_commit_ato.bind(file, active, audio_file.id, offset, true, affected_clips))
	(popup.get("confirm_file") as Signal).connect(
			_commit_ato.bind(file, active, audio_file.id, offset, false, []))
	popup.call("set_data", affected_clips.size())


func _commit_ato(file: FileData, active: bool, audio_file_id: int, offset: float, update_clips: bool, clips: Array[ClipData]) -> void:
	var old_active: bool = file.ato_active
	var old_file: int = file.ato_file
	var old_offset: float = file.ato_offset

	UndoManager.create_action("Replace file audio")
	UndoManager.add_do(_apply_replace_audio.bind(file, active, audio_file_id, offset))
	UndoManager.add_undo(_apply_replace_audio.bind(file, old_active, old_file, old_offset))

	if update_clips: # Clips Undo/Redo
		for clip: ClipData in clips:
			var effects: ClipEffects = clip.effects
			UndoManager.add_do(ClipLogic._apply_replace_audio.bind(
					clip, active, audio_file_id, offset))
			UndoManager.add_undo(ClipLogic._apply_replace_audio.bind(
					clip, effects.ato_active, effects.ato_file, effects.ato_offset))
	UndoManager.commit_action()


func _apply_replace_audio(file: FileData, active: bool, audio_file_id: int, offset: float) -> void:
	file.ato_active = active
	file.ato_file = audio_file_id
	file.ato_offset = offset
	Project.unsaved_changes = true
	ato_changed.emit(file)


func duplicate_text(file: FileData) -> FileData:
	var new_file: FileData = file.duplicate(true)
	if file.text_effect:
		new_file.text_effect = file.text_effect.deep_copy()
		new_file.text_effect.keyframes = file.text_effect.keyframes.duplicate(true)
	new_file.id = get_new_id()
	new_file.nickname = file.nickname + " (copy)"

	UndoManager.create_action("Duplicate Text File")
	UndoManager.add_do(_restore.bind(new_file))
	UndoManager.add_undo(_delete.bind(new_file))
	UndoManager.commit_action()
	return new_file


#--- File dropping ---

func dropped_single(file: String) -> void:
	await dropped([file])

## File dropping can't be un-done with the UndoManager system!
func dropped(dropped_file_paths: Array[String]) -> void:
	drop_mouse_pos = get_viewport().get_mouse_position()
	files_dropping = true
	current_drop_folder = "/"
	request_drop_folder.emit(drop_mouse_pos)

	var progress: ProgressOverlay = PopupManager.get_popup(PopupManager.PROGRESS)
	progress.set_state_file_loading(0)
	progress.update_title(tr("Files dropped"))
	progress.update(0, tr("Scanning files ..."))
	await get_tree().process_frame

	var existing_paths: Array[String] = []
	for file: FileData in files.values():
		existing_paths.append(file.path)

	var paths_dict: Dictionary = await _find_subfolder_files_async(dropped_file_paths, progress)
	var paths_to_process: Dictionary = {}
	var missing_folders: Dictionary = {}
	for path: String in paths_dict:
		if path not in existing_paths:
			var virtual_folder: String = paths_dict[path]
			if current_drop_folder != "/":
				virtual_folder = current_drop_folder + virtual_folder.trim_prefix("/")
			paths_to_process[path] = virtual_folder # Duplicate check.

			if virtual_folder != "/":
				var parts: PackedStringArray = virtual_folder.split("/", false)
				var current_path: String = "/"
				for part: String in parts:
					current_path += part + "/"
					if not FolderLogic.folders.has(current_path) and not missing_folders.has(current_path):
						missing_folders[current_path] = true

	if paths_to_process.is_empty():
		files_dropping = false
		PopupManager.close(PopupManager.PROGRESS)
		return

	for folder: String in missing_folders:
		FolderLogic._add(folder)

	var progress_increment: float = (1.0 / float(paths_to_process.size())) * 50.0
	progress.set_state_file_loading(paths_to_process.size())
	progress.update(0, "")

	var error_occured: bool = false
	var dropped_files: Array[FileData] = []

	var files_processed: int = 0
	for path: String in paths_to_process:
		var file: FileData = _create_file(path)
		if file:
			file.folder = paths_to_process[path]
			_restore(file)
			progress.update_file(path, 0)
			dropped_files.append(file)
		else:
			progress.update_file(path, -1)
			error_occured = true

		files_processed += 1
		if files_processed % 5 == 0:
			if is_instance_valid(progress):
				progress.update_hint(tr("Processing file: ") + path.get_file())
			await get_tree().process_frame

	progress.update(10, tr("Files loading ..."))

	var final_dropped_files: Array[FileData] = []
	while !dropped_files.is_empty(): # Looping till all files are loaded.
		await get_tree().process_frame
		for file: FileData in dropped_files:
			if data.has(file.id):
				if data[file.id] != null:
					progress.update_file(file.path, 1)
					progress.increment_bar(progress_increment)
					final_dropped_files.append(file)
				else:
					progress.update_file(file.path, -1)
					error_occured = true
				dropped_files.erase(file)
				break
			elif !Threader.check_tasks(file) and not _video_load_queue.has(file):
				progress.update_file(file.path, -1)
				error_occured = true
				dropped_files.erase(file)
				break
	Project.unsaved_changes = true
	await RenderingServer.frame_post_draw
	if !error_occured:
		PopupManager.close(PopupManager.PROGRESS)
		files_dropped_and_loaded.emit(final_dropped_files, drop_mouse_pos)
	else:
		progress.show_close()


func set_nickname(file: FileData, new_nickname: String) -> void:
	UndoManager.create_action("Renaming file")
	UndoManager.add_do(_set_nickname.bind(file, new_nickname))
	UndoManager.add_undo(_set_nickname.bind(file, file.nickname))
	UndoManager.commit_action()


func _set_nickname(file: FileData, nickname: String) -> void:
	file.nickname = nickname
	Project.unsaved_changes = true
	nickname_changed.emit(file)


#--- File import dialog ---

func open_import_files_dialog() -> void:
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Add files ..."), FileDialog.FILE_MODE_OPEN_FILES)
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_MOVIES)
	add_child(dialog)
	dialog.dir_selected.connect(dropped_single)
	dialog.file_selected.connect(dropped_single)
	dialog.files_selected.connect(dropped)
	dialog.popup_centered()


func open_import_folder_dialog() -> void:
	var dialog: FileDialog = PopupManager.create_file_dialog(
			tr("Add files ..."), FileDialog.FILE_MODE_OPEN_DIR)
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_MOVIES)
	add_child(dialog)
	dialog.dir_selected.connect(dropped_single)
	dialog.file_selected.connect(dropped_single)
	dialog.files_selected.connect(dropped)
	dialog.popup_centered()


#--- Data loading ---

## (Re)load the data of a file.
func load_data(file: FileData) -> void:
	if not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path):
		if not data.has(file.id) or data[file.id] != null:
			NotificationManager.warning(tr("File missing or moved: ") + file.path.get_file())
		data[file.id] = null
		return
	elif file.path.begins_with("temp://"):
		if file.path.begins_with("temp://color"):
			var color_hex: String = file.path.get_slice("#", 1) if file.path.contains("#") else "ffffffff"
			data[file.id] = Color.from_string(color_hex, Color.WHITE)
		elif file.path == "temp://text":
			if !file.text_effect:
				file.text_effect = (load(Library.EFFECT_TEXT) as Effect).deep_copy()
			if file.text_effect.keyframes.is_empty():
				file.text_effect.set_default_keyframe()
			data[file.id] = file.text_effect
		else:
			data[file.id] = null
		return

	match file.type:
		Type.IMAGE:
			var image: Image = Image.load_from_file(file.path)
			if image and not image.is_empty():
				if image.get_format() != Image.FORMAT_RGBA8:
					image.convert(Image.FORMAT_RGBA8)
				if image.get_size() != Project.data.resolution:
					_scale_image_to_fit(image, Project.data.resolution)
				data[file.id] = ImageTexture.create_from_image(image)
			else:
				printerr("FileLogic: Couldn't load image at path '%s'!" % file.path)
				data[file.id] = null
		Type.VIDEO:
			if not _video_load_queue.has(file):
				_video_load_queue.append(file)
			_process_video_load_queue()
		Type.AUDIO:
			Threader.add_task(_load_audio.bind(file), audio_loaded.emit.bind(file))
		Type.SCENE:
			if OS.get_cmdline_args().has("--safe-mode"):
				data[file.id] = null
				return

			EditorCore.clear_scene_instances(file.id)
			var existing_dirs: Array[String] = []
			if DirAccess.dir_exists_absolute(ModuleManager.PATH_MODULES_LOCAL):
				existing_dirs.assign(DirAccess.get_directories_at(ModuleManager.PATH_MODULES_LOCAL))

			if !ProjectSettings.load_resource_pack(file.path):
				printerr("FileLogic: Something went wrong loading scene data from '%s'!" % file.path)
				data[file.id] = null
				return

			var module_name: String = file.path.get_file().get_basename()
			if module_name.begins_with(str(file.id) + "_"):
				module_name = module_name.trim_prefix(str(file.id) + "_")

			var module_path: String = ""
			if scene_module_paths.has(file.id) and ResourceLoader.exists(scene_module_paths[file.id]):
				module_path = scene_module_paths[file.id]
			else:
				module_path = ModuleManager.PATH_MODULES_LOCAL.path_join(module_name).path_join("module.tres")

			if !ResourceLoader.exists(module_path) and DirAccess.dir_exists_absolute(ModuleManager.PATH_MODULES_LOCAL):
				for module_dir: String in DirAccess.get_directories_at(ModuleManager.PATH_MODULES_LOCAL):
					if module_dir.begins_with("."):
						continue
					if module_dir not in existing_dirs:
						var candidate_path: String = ModuleManager.PATH_MODULES_LOCAL.path_join(module_dir).path_join("module.tres")
						if ResourceLoader.exists(candidate_path):
							module_path = candidate_path
							break

			if !ResourceLoader.exists(module_path):
				for loaded_mod: GoZenModule in ModuleManager.loaded_gozen_modules:
					if loaded_mod.name == module_name or loaded_mod.resource_path.get_base_dir().get_file() == module_name:
						module_path = loaded_mod.resource_path
						break

			if !ResourceLoader.exists(module_path):
				printerr("FileLogic: Scene is missing the required `module.tres` for '%s'!" % module_name)
				data[file.id] = null
				return

			scene_module_paths[file.id] = module_path
			ModuleManager.register_module_uids(module_path.get_base_dir())
			var module_data: GoZenModule = ResourceLoader.load(
					module_path, "", ResourceLoader.CACHE_MODE_REPLACE_DEEP) as GoZenModule
			if !module_data or module_data.custom_scenes.is_empty():
				printerr("FileLogic: Failed to load `module.tres` or it isn't a GoZenModule with scenes!")
				data[file.id] = null
				return

			var scene_data: GoZenModuleScene = module_data.custom_scenes[0]
			data[file.id] = scene_data
			file.duration = scene_data.default_duration


func _load_video(file: FileData) -> void:
	var temp_video: Video = Video.new()
	var path_to_load: String = file.path

	if file.proxy_path.is_empty():
		var proxy: String = ProxyHandler.find_existing_proxy(file.path)
		if not proxy.is_empty():
			file.proxy_path = proxy

	var is_proxy_loaded: bool = false
	if Settings.get_use_proxies() and !file.proxy_path.is_empty():
		if FileAccess.file_exists(file.proxy_path) and temp_video.open(file.proxy_path) == OK:
			is_proxy_loaded = true
		else:
			printerr("FileLogic: Couldn't open proxy video at path '%s'!" % file.proxy_path)

	if !is_proxy_loaded and temp_video.open(path_to_load) != OK:
		_mutex.lock()
		data[file.id] = null
		_mutex.unlock()
		return printerr("FileLogic: Couldn't open video at path '%s'!" % file.path)

	temp_video.set_smart_seek_threshold(Settings.get_video_smart_seek_threshold())
	temp_video.set_cache_size(Settings.get_video_cache_size())

	_mutex.lock()
	data[file.id] = temp_video
	if video_pools.has(file.id):
		for video: Video in video_pools[file.id]:
			video.close()
		video_pools.erase(file.id)
	video_pools[file.id] = []
	_mutex.unlock()

	var audio_source: Video = temp_video
	var close_audio_source: bool = false

	if is_proxy_loaded:
		audio_source = Video.new()
		if audio_source.open(file.path) == OK:
			close_audio_source = true
		else:
			audio_source = null

	if audio_source:
		file.audio_streams.assign(audio_source.get_streams(1))
		if audio_source.get_audio() != null:
			var wave_streams: Dictionary = audio_wave.get(file.id, {})
			var has_waves: bool = true
			if wave_streams.is_empty():
				has_waves = false
			else:
				for stream_index: int in file.audio_streams:
					if not wave_streams.has(stream_index) or (wave_streams[stream_index] as Dictionary).is_empty():
						has_waves = false
						break
			if !has_waves:
				Threader.add_task(_create_wave.bind(file), _on_wave_ready.bind(file))
			else:
				_on_wave_ready.call_deferred(file)
		else:
			_mutex.lock()
			audio_wave[file.id] = { -1: { 1: PackedFloat32Array(), 4: PackedFloat32Array(), 16: PackedFloat32Array() } }
			_mutex.unlock()
			_on_wave_ready.call_deferred(file)

		if close_audio_source:
			audio_source.close()
	else:
		_mutex.lock()
		audio_wave[file.id] = { -1: { 1: PackedFloat32Array(), 4: PackedFloat32Array(), 16: PackedFloat32Array() } }
		_mutex.unlock()
		_on_wave_ready.call_deferred(file)
	FFmpeg.free_memory()


func _load_audio(file: FileData) -> void:
	_mutex.lock()
	if audio_pools.has(file.id):
		audio_pools[file.id] = []
	_mutex.unlock()

	var stream: AudioStreamFFmpeg = AudioStreamFFmpeg.new()
	if stream.open(file.path) == OK and stream.get_length() != 0:
		_mutex.lock()
		data[file.id] = stream
		_mutex.unlock()
		Threader.add_task(_create_wave.bind(file), _on_wave_ready.bind(file))
	else:
		printerr("FileLogic: Couldn't open audio stream!")
		_mutex.lock()
		data[file.id] = AudioStreamWAV.new()
		_mutex.unlock()


func _create_wave(file: FileData) -> void:
	if not audio_wave.has(file.id):
		audio_wave[file.id] = {}

	var streams_to_process: Array[int] = [-1]
	if not file.audio_streams.is_empty():
		streams_to_process.assign(file.audio_streams)

	var num_streams: int = streams_to_process.size()
	var current_index: int = 0

	for stream_index: int in streams_to_process:
		_create_wave_for_stream(file, stream_index, current_index, num_streams)
		current_index += 1

	emit_signal.call_deferred("wave_loading", file, 100)
	_on_wave_ready.call_deferred(file)


func _create_wave_for_stream(file: FileData, stream_index: int, current_index: int = 0, num_streams: int = 1) -> void:
	if !DirAccess.dir_exists_absolute(wave_folder) and DirAccess.make_dir_recursive_absolute(wave_folder):
		printerr("FileLogic: Couldn't create folder '%s'!" % wave_folder)

	var cache_path: String = wave_folder.path_join(file.path.md5_text() + "_" + str(file.modified_time) + "_" + str(Project.data.framerate) + "_" + str(stream_index) + ".wave")
	if FileAccess.file_exists(cache_path):
		var temp_file: FileAccess = FileAccess.open(cache_path, FileAccess.READ)
		if temp_file.get_length() > 0:
			var loaded_wave: Variant = temp_file.get_var()
			if typeof(loaded_wave) == TYPE_DICTIONARY:
				audio_wave[file.id][stream_index] = loaded_wave
				_mutex.lock()
				_on_wave_ready.call_deferred(file)
				_mutex.unlock()
				return

	# Calculate actual mix rate based on the audio length.
	_mutex.lock()
	var stream_length: float = 0.0
	var raw_data: Variant = data.get(file.id)
	_mutex.unlock()

	if raw_data != null:
		if raw_data is Video:
			var audio_stream: AudioStream = (raw_data as Video).get_audio()
			if audio_stream != null:
				stream_length = audio_stream.get_length()
		elif raw_data is AudioStream:
			stream_length = (raw_data as AudioStream).get_length()

	if stream_length <= 0.0: # Simple fallback just in case. :p
		stream_length = float(file.duration) / Project.data.framerate

	var mix_rate: float = RenderManager.MIX_RATE
	var frames_per_block: float = mix_rate / Project.data.framerate
	var total_blocks: int = ceili(stream_length * Project.data.framerate)

	var local_wave_1: PackedFloat32Array = PackedFloat32Array()
	var local_wave_4: PackedFloat32Array = PackedFloat32Array()
	var local_wave_16: PackedFloat32Array = PackedFloat32Array()
	if local_wave_1.resize(total_blocks) or local_wave_4.resize(ceili(total_blocks / 4.0)) or local_wave_16.resize(ceili(total_blocks / 16.0)):
		printerr("FileLogic: Couldn't resize local wave array's!")
	audio_wave[file.id][stream_index] = { 1: local_wave_1, 4: local_wave_4, 16: local_wave_16 }

	var chunk_duration: float = 10.0 # 10 seconds.
	var current_time: float = 0.0
	var block_index: int = 0
	var bytes_size: float = 4.0 # 16 bit * stereo.
	var sample_step: int = 15

	var audio_reader: Audio = Audio.new()
	if audio_reader.open(file.path, stream_index) != OK:
		return

	while current_time < stream_length:
		var audio_data: PackedByteArray = audio_reader.get_audio_data_chunk(current_time, chunk_duration)
		if audio_data.is_empty(): break

		var chunk_total_frames: int = int(audio_data.size() / bytes_size)
		var chunk_blocks: int = ceili(float(chunk_total_frames) / frames_per_block)

		for i: int in chunk_blocks:
			if block_index >= total_blocks: break

			var max_abs_amplitude: float = 0.0
			var start_frame: int = floori(i * frames_per_block)
			var end_frame: int = mini(floori((i + 1) * frames_per_block), chunk_total_frames)

			for frame_index: int in range(start_frame, end_frame, sample_step):
				var byte_offset: int = int(frame_index * bytes_size)
				if byte_offset + 3 >= audio_data.size(): break

				var left_sample: int = audio_data.decode_s16(byte_offset)
				var right_sample: int = audio_data.decode_s16(byte_offset + 2)
				var frame_max_abs_amplitude: float = max(abs(float(left_sample)), abs(float(right_sample)))
				if frame_max_abs_amplitude > max_abs_amplitude:
					max_abs_amplitude = frame_max_abs_amplitude

			var normalized: float = clamp(max_abs_amplitude / MAX_16_BIT_VALUE, 0.0, 1.0)
			local_wave_1[block_index] = normalized

			var i4: int = int(block_index / 4.0)
			if i4 < local_wave_4.size() and normalized > local_wave_4[i4]:
				local_wave_4[i4] = normalized

			var i16: int = int(block_index / 16.0)
			if i16 < local_wave_16.size() and normalized > local_wave_16[i16]:
				local_wave_16[i16] = normalized
			block_index += 1

		var base_progress: float = float(current_index) / float(num_streams)
		var stream_progress: float = (current_time / stream_length) / float(num_streams)
		var total_progress: int = int((base_progress + stream_progress) * 100.0)

		_mutex.lock()
		_on_wave_ready.call_deferred(file) # Wave isn't ready, but yeah. :p This should probably be replaced at some point to use the wave_loading signal
		emit_signal.call_deferred("wave_loading", file, total_progress)
		_mutex.unlock()
		current_time += chunk_duration

	var save_file: FileAccess = FileAccess.open(cache_path, FileAccess.WRITE)
	if !save_file or !save_file.store_var(audio_wave[file.id][stream_index]) or save_file.get_error():
		printerr("FileLogic: Couldn't save wave file for file '%s'!" % file.path)
	audio_reader.close()


func _on_wave_ready(file: FileData) -> void:
	Settings.on_waveform_update.emit()
	audio_wave_generated.emit(file)


func get_clip_peak_db(clip: ClipData) -> float:
	var file_id: int = clip.file
	var time_offset: float = 0.0
	var audio_stream_index: int = clip.effects.audio_stream_index

	if clip.effects.ato_active and clip.effects.ato_file != -1:
		file_id = clip.effects.ato_file
		time_offset = clip.effects.ato_offset
		audio_stream_index = -1
	else:
		var target_file: FileData = files.get(file_id)
		if target_file and target_file.ato_active and target_file.ato_file != -1:
			file_id = target_file.ato_file
			time_offset = target_file.ato_offset
			audio_stream_index = -1

	var state_hash: int = hash([clip.begin, clip.duration, clip.speed, file_id, time_offset, audio_stream_index])
	if clip.has_meta("peak_hash") and clip.get_meta("peak_hash") == state_hash:
		return clip.get_meta("peak_db")

	var wave_streams: Dictionary = audio_wave.get(file_id, {})
	var wave_dict: Dictionary = {}
	if wave_streams.has(audio_stream_index):
		wave_dict = wave_streams[audio_stream_index]
	elif audio_stream_index == -1:
		wave_dict = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})

	if wave_dict.is_empty():
		return 0.0 # Default if wave not ready yet.

	var wave_1: PackedFloat32Array = wave_dict.get(1, PackedFloat32Array())
	if wave_1.is_empty():
		return 0.0

	var wave_begin: int = int(clip.begin - int(time_offset * Project.data.framerate))
	var wave_end: int = wave_begin + int(clip.duration * clip.speed)
	wave_begin = clampi(wave_begin, 0, wave_1.size() - 1)
	wave_end = clampi(wave_end, 0, wave_1.size())

	var max_amp: float = 0.0
	for i: int in range(wave_begin, wave_end):
		if wave_1[i] > max_amp: max_amp = wave_1[i]

	var peak_db: float = linear_to_db(max_amp) if max_amp > 0.0001 else -60.0

	clip.set_meta("peak_hash", state_hash)
	clip.set_meta("peak_db", peak_db)
	return peak_db


func generate_audio_thumb(file: FileData) -> Image:
	var wave_streams: Dictionary = audio_wave.get(file.id, {})
	var wave_dict: Dictionary = wave_streams.get(-1, wave_streams.values()[0] if wave_streams.size() > 0 else {})
	if wave_dict.is_empty():
		return null # Up to the file panel to try and fetch later.

	var wave_data: PackedFloat32Array = wave_dict.get(4, PackedFloat32Array())
	var thumb_size: Vector2i = Vector2i(854, 480)
	var thumb: Image = Image.create_empty(thumb_size.x, thumb_size.y, false, Image.FORMAT_RGB8)

	var data_size: int = wave_data.size()
	var data_per_pixel: float = float(data_size) / thumb_size.x
	var center: int = int(float(thumb_size.y) / 2)
	var amp: int = int(float(thumb_size.y) / 2 * 0.9)

	thumb.fill(Color.DIM_GRAY) # Background color.
	for x_pos: int in thumb_size.x: # Data color.
		var start_index: int = floori(x_pos * data_per_pixel)
		var end_index: int = min(ceili((x_pos + 1) * data_per_pixel), data_size)
		var max_amp: float = 0.0
		if start_index >= end_index:
			continue # No data/End of data
		for i: int in range(start_index, end_index):
			max_amp = max(max_amp, wave_data[i])

		var half_height: int = floori(max_amp * amp)
		var y_top: int = clamp(center - half_height, 0, thumb_size.y - 1)
		var y_bottom: int = clamp(center + half_height, 0, thumb_size.y - 1)

		for y_pos: int in range(y_top, y_bottom + 1):
			thumb.set_pixel(x_pos, y_pos, Color.GHOST_WHITE)

	# Center line.
	for x_pos: int in thumb_size.x:
		thumb.set_pixel(x_pos, center, Color.GRAY)
	return thumb


func reload(file: FileData) -> void:
	if not files.has(file.id): return
	if not file.path.begins_with("temp://") and FileAccess.file_exists(file.path):
		file.modified_time = FileAccess.get_modified_time(file.path)
	load_data(file)
	if file.type == Type.SCENE:
		EffectsHandler.sync_project_effects(ClipLogic.clips, files)
		EffectsHandler.effects_updated.emit()
	reloaded.emit(file)


func get_video_reader(file: FileData, instance_index: int) -> Video:
	_mutex.lock()
	if instance_index == 0:
		var res: Video = data.get(file.id) as Video
		_mutex.unlock()
		return res

	if not video_pools.has(file.id):
		video_pools[file.id] = []

	var pool: Array = video_pools[file.id]
	var pool_index: int = instance_index - 1
	if pool_index < pool.size():
		var video: Video = pool[pool_index]
		_mutex.unlock()
		return video
	_mutex.unlock()

	# No instance found so we create a new one.
	var new_video: Video = Video.new()
	if Settings.get_use_proxies() and !file.proxy_path.is_empty() and FileAccess.file_exists(file.proxy_path):
		if new_video.open(file.proxy_path) != OK:
			printerr("FileLogic: Failed to create pool instance for '%s'!" % file.proxy_path)
			_mutex.lock()
			var res: Video = data.get(file.id) as Video
			_mutex.unlock()
			return res # Return main video as fallback.

	if !new_video.is_open() and new_video.open(file.path) != OK:
			printerr("FileLogic: Failed to create pool instance for '%s'!" % file.path)
			_mutex.lock()
			var res: Video = data.get(file.id) as Video
			_mutex.unlock()
			return res # Return main video as fallback.

	# Lower cache for extra instances might help with ram consumption.
	new_video.set_cache_size(ceili(Settings.get_video_cache_size() / 2.0))
	new_video.set_smart_seek_threshold(Settings.get_video_smart_seek_threshold())

	_mutex.lock()
	if video_pools.has(file.id):
		video_pools[file.id].append(new_video)
	_mutex.unlock()
	return new_video


func get_audio_stream(file: FileData, instance_index: int, stream_index: int = -1) -> AudioStreamFFmpeg:
	if file.type == Type.VIDEO:
		_mutex.lock()
		var empty_wave: bool = audio_wave.has(file.id) and audio_wave[file.id].is_empty()
		_mutex.unlock()
		if empty_wave:
			return null
		elif stream_index == -1:
			var video: Video = get_video_reader(file, instance_index)
			var audio: AudioStreamFFmpeg = video.get_audio() if video else null
			if audio != null:
				return audio
			elif file.audio_streams.size() > 0:
				stream_index = file.audio_streams[0]
			else:
				return null

	_mutex.lock()
	if instance_index == 0 and file.type == Type.AUDIO:
		var res: AudioStreamFFmpeg = data.get(file.id) as AudioStreamFFmpeg
		_mutex.unlock()
		return res
	elif not audio_pools.has(file.id):
		audio_pools[file.id] = []

	var pool: Array = audio_pools[file.id]

	var stream_offset: int = 0
	var total_streams: int = 1
	if file.audio_streams.size() > 0:
		total_streams = file.audio_streams.size()
		var idx: int = file.audio_streams.find(stream_index)
		if idx != -1:
			stream_offset = idx

	var pool_index: int
	if file.type == Type.VIDEO:
		pool_index = (instance_index * total_streams) + stream_offset
	else:
		pool_index = ((instance_index - 1) * total_streams) + stream_offset
		if pool_index < 0:
			pool_index = 0

	while pool.size() <= pool_index:
		pool.append(null) # Padding.

	if pool[pool_index] != null:
		var res: AudioStreamFFmpeg = pool[pool_index]
		_mutex.unlock()
		return res
	_mutex.unlock()

	var new_stream: AudioStreamFFmpeg = AudioStreamFFmpeg.new()
	if new_stream.open(file.path, stream_index) != OK:
		printerr("FileLogic: Failed to create audio pool instance for '%s'!" % file.path)
		return null

	_mutex.lock()
	if audio_pools.has(file.id):
		var active_pool: Array = audio_pools[file.id]
		if active_pool.size() > pool_index:
			active_pool[pool_index] = new_stream
	_mutex.unlock()
	return new_stream


#-- File creators ---

## Save the image (from temp_file) and replace the path in the file data to point to the new image file.
func save_image_to_file(file: FileData, path: String) -> void:
	const ERROR_MESSAGE: String = "FileLogic: Couldn't save image to %s!\n"
	var image_texture: Variant = data.get(file.id)
	if image_texture is not ImageTexture:
		return printerr("FileLogic: No image data found for file '%s'!" % file.id)
	var image: Image = (image_texture as ImageTexture).get_image()

	match path.get_extension().to_lower():
		"png":
			if image.save_png(path):
				return printerr(ERROR_MESSAGE % "png", get_stack())
		"webp":
			if image.save_webp(path, false, 1.0):
				return printerr(ERROR_MESSAGE % "webp", get_stack())
		_: # JPG is default.
			if image.save_jpg(path, 1.0):
				return printerr(ERROR_MESSAGE % "jpg", get_stack())
	file.path = path
	file.modified_time = FileAccess.get_modified_time(path)
	load_data(file)
	Project.unsaved_changes = true
	path_updated.emit(file)


func save_audio_to_wav(file: FileData, save_path: String) -> void:
	var audio_stream: AudioStreamWAV = AudioStreamWAV.new()
	audio_stream.stereo = true
	audio_stream.format = AudioStreamWAV.FORMAT_16_BITS
	audio_stream.mix_rate = int(RenderManager.MIX_RATE)
	audio_stream.data = Audio.get_audio_data(file.path, -1)
	if audio_stream.save_to_wav(save_path):
		printerr("FileLogic: Error occured when saving to WAV!")


#--- Private functions ---

func _check_external_modifications() -> void:
	if not Project.is_loaded:
		return

	var modified_files: Array[FileData] = []
	var missing_files: Array[int] = []
	var shortened_files: Array[FileData] = []

	for file: FileData in files.values():
		if file.path.begins_with("temp://"):
			continue
		elif not FileAccess.file_exists(file.path):
			if data.has(file.id):
				missing_files.append(file.id)
			continue

		var current_mod_time: int = FileAccess.get_modified_time(file.path)
		var is_restored_missing: bool = data.get(file.id) == null and not (file.type == Type.SCENE and OS.get_cmdline_args().has("--safe-mode"))
		if current_mod_time != file.modified_time or is_restored_missing:
			var extension: String = file.path.get_extension().to_lower()
			var is_audio: bool = extension in ProjectSettings.get_setting("extensions/audio")
			if is_audio or extension in ProjectSettings.get_setting("extensions/video"):
				var new_duration: int = maxi(1, floori(Video.get_duration(file.path) * Project.data.framerate))
				if new_duration < file.duration:
					shortened_files.append(file)
				file.duration = new_duration
			file.modified_time = current_mod_time
			modified_files.append(file)

	if not missing_files.is_empty() and not PopupManager._open_popups.has(PopupManager.FILES_MISSING):
		var missing_file_data: Array[FileData] = []
		for file_id: int in missing_files:
			missing_file_data.append(files[file_id])
			load_data(files[file_id])
			reloaded.emit(files[file_id])

		var popup: Control = PopupManager.get_popup(PopupManager.FILES_MISSING)
		popup.call("set_data", missing_file_data)

	if not modified_files.is_empty():
		var file_names: Array[String] = []
		var has_modified_scene: bool = false
		for file: FileData in modified_files:
			file_names.append(file.nickname)
			load_data(file)
			if file.type == Type.SCENE:
				has_modified_scene = true
		if has_modified_scene:
			EffectsHandler.sync_project_effects(ClipLogic.clips, files)
			EffectsHandler.effects_updated.emit()

		for file: FileData in modified_files:
			reloaded.emit(file)

		if not shortened_files.is_empty():
			_handle_shortened_files(shortened_files, file_names)
		else:
			var popup: Control = PopupManager.get_popup(PopupManager.FILES_UPDATED)
			popup.call("set_data", file_names)
		ClipLogic.updated.emit()
		EffectsHandler.effects_updated.emit()


func _handle_shortened_files(shortened_files: Array[FileData], modified_names: Array[String]) -> void:
	var affected_clips: Array[ClipData] = []
	for file: FileData in shortened_files:
		for clip: ClipData in ClipLogic.clips.values():
			if clip.file == file.id:
				var required_duration: int = clip.begin + int(clip.duration * clip.speed)
				if required_duration > file.duration:
					affected_clips.append(clip)

	var popup: Control
	if affected_clips.is_empty():
		popup = PopupManager.get_popup(PopupManager.FILES_UPDATED)
		popup.call("set_data", modified_names)
		return

	popup = PopupManager.get_popup(PopupManager.FILES_SHORTENED)
	(popup.get("confirmed") as Signal).connect(func() -> void:
			var requests: Array[RequestClipResize] = []
			for clip: ClipData in affected_clips:
				var file: FileData = files[clip.file]
				var max_clip_duration: int = int((file.duration - clip.begin) / clip.speed)
				if max_clip_duration < 1:
					max_clip_duration = 1
				var difference: int = max_clip_duration - clip.duration
				if difference < 0:
					var request: RequestClipResize = RequestClipResize.new()
					request.clip = clip
					request.resize_amount = difference
					request.from_end = true
					requests.append(request)
			if not requests.is_empty():
				ClipLogic.resize(requests))
	popup.call("set_data", shortened_files)


func _scale_image_to_fit(image: Image, target_size: Vector2i) -> void:
	var aspect: float = float(image.get_width()) / float(image.get_height())
	var target_aspect: float = float(target_size.x) / float(target_size.y)
	var new_size: Vector2i = Vector2i()
	if aspect > target_aspect:
		new_size.x = target_size.x
		new_size.y = int(target_size.x / aspect)
	else:
		new_size.y = target_size.y
		new_size.x = int(target_size.y * aspect)
	image.resize(new_size.x, new_size.y, Image.INTERPOLATE_BILINEAR)

	var padded_image: Image = Image.create_empty(target_size.x, target_size.y, false, Image.FORMAT_RGBA8)
	padded_image.fill(Color.TRANSPARENT)
	var offset: Vector2i = Vector2i(
			int((target_size.x - new_size.x) / 2.0),
			int((target_size.y - new_size.y) / 2.0))
	padded_image.blend_rect(image, Rect2i(Vector2i.ZERO, new_size), offset)
	image.copy_from(padded_image)


#--- Getters ---

## Returns all audio file id's.
func get_all_audio_files() -> Array[FileData]:
	var audio_files: Array[FileData] = []
	for file: FileData in files.values():
		if file.type == Type.AUDIO:
			audio_files.append(file)
	return audio_files


## Returns all video file id's.
func get_all_video_files() -> Array[FileData]:
	var video_files: Array[FileData] = []
	for file: FileData in files.values():
		if file.type == Type.VIDEO:
			video_files.append(file)
	return video_files


func set_proxy_path(file: FileData, path: String) -> void:
	file.proxy_path = path
	Project.unsaved_changes = true


func update_text_param(file: FileData, param_id: String, new_value: Variant, old_value: Variant) -> void:
	var action_name: String = "Update text %s_%d" % [param_id, file.id]

	UndoManager.create_action(action_name, UndoRedo.MERGE_ENDS)
	UndoManager.add_do(_set_text_param.bind(file, param_id, new_value))
	UndoManager.add_undo(_set_text_param.bind(file, param_id, old_value))
	UndoManager.commit_action()


func _set_text_param(file: FileData, param_id: String, value: Variant) -> void:
	var text_effect: Effect = file.text_effect
	if not text_effect.keyframes.has(param_id):
		var typed_dict: Dictionary = {}
		text_effect.keyframes[param_id] = typed_dict
	text_effect.keyframes[param_id][0] = value

	text_effect._cache_dirty = true

	if param_id == "text_data":
		var text_str: String = str(value).strip_edges().replace("\n", " ")
		if text_str == "":
			text_str = "Empty text"

		var new_nickname: String = "Text: " + text_str
		if file.nickname != new_nickname:
			file.nickname = new_nickname
			ClipLogic.updated.emit()
			nickname_changed.emit(file)
	Project.unsaved_changes = true
	EffectsHandler.effects_updated.emit()


func update_color(file: FileData, new_color: Color) -> void:
	var old_color: Color = Color.WHITE
	var raw_data: Variant = data.get(file.id)
	if raw_data is Color:
		old_color = raw_data as Color
	else:
		old_color = Color.from_string(file.path.get_slice("#", 1), Color.WHITE)

	if old_color.is_equal_approx(new_color):
		return

	var action_name: String = "Update color_%d" % file.id
	UndoManager.create_action(action_name, UndoRedo.MERGE_ENDS)
	UndoManager.add_do(_set_color.bind(file, new_color))
	UndoManager.add_undo(_set_color.bind(file, old_color))
	UndoManager.commit_action()


func _set_color(file: FileData, new_color: Color) -> void:
	var old_hex: String = file.path.get_slice("#", 1)
	var new_hex: String = new_color.to_html()

	data[file.id] = new_color
	file.path = "temp://color#" + new_hex
	Project.unsaved_changes = true

	if file.nickname == "Color #" + old_hex or file.nickname.begins_with("Color #"):
		file.nickname = "Color #" + new_hex
		nickname_changed.emit(file)

	path_updated.emit(file)
	EffectsHandler.effects_updated.emit()


func toggle_ato(file: FileData) -> void:
	if file.ato_active:
		UndoManager.create_action("Disable file 'replace audio'")
	else:
		UndoManager.create_action("Enable file 'replace audio'")
	UndoManager.add_do(_toggle_ato.bind(file, !file.ato_active))
	UndoManager.add_undo(_toggle_ato.bind(file, file.ato_active))
	UndoManager.commit_action()


func _toggle_ato(file: FileData, value: bool) -> void:
	file.ato_active = value
	Project.unsaved_changes = true


func relink_file(file: FileData, new_path: String) -> void:
	var previous_path: String = file.path
	var previous_nickname: String = file.nickname
	UndoManager.create_action("Relink file")
	UndoManager.add_do(_relink_file.bind(file, new_path, new_path.get_file()))
	UndoManager.add_undo(_relink_file.bind(file, previous_path, previous_nickname))
	UndoManager.commit_action()

	var new_duration: int = file.duration
	var extension: String = new_path.get_extension().to_lower()
	var is_audio: bool = extension in ProjectSettings.get_setting("extensions/audio")
	if is_audio or extension in ProjectSettings.get_setting("extensions/video"):
		new_duration = maxi(1, floori(Video.get_duration(new_path) * Project.data.framerate))

	if new_duration < file.duration:
		var affected_clips: Array[ClipData] = []
		for clip: ClipData in ClipLogic.clips.values():
			if clip.file == file.id:
				var required_duration: int = clip.begin + int(clip.duration * clip.speed)
				if required_duration > new_duration:
					affected_clips.append(clip)

		if not affected_clips.is_empty():
			var popup: Control = PopupManager.get_popup(PopupManager.FILES_SHORTENED)
			(popup.get("confirmed") as Signal).connect(func() -> void:
					var requests: Array[RequestClipResize] = []
					for clip: ClipData in affected_clips:
						var max_clip_duration: int = int((new_duration - clip.begin) / clip.speed)
						if max_clip_duration < 1:
							max_clip_duration = 1
						var difference: int = max_clip_duration - clip.duration
						if difference < 0:
							var request: RequestClipResize = RequestClipResize.new()
							request.clip = clip
							request.resize_amount = difference
							request.from_end = true
							requests.append(request)
					if not requests.is_empty():
						ClipLogic.resize(requests))
			popup.call("set_data", [file])


func _relink_file(file: FileData, new_path: String, new_nickname: String) -> void:
	file.path = new_path
	file.nickname = new_nickname
	file.modified_time = FileAccess.get_modified_time(new_path)

	var extension: String = file.path.get_extension().to_lower()
	var is_audio: bool = extension in ProjectSettings.get_setting("extensions/audio")
	if is_audio or extension in ProjectSettings.get_setting("extensions/video"):
		file.duration = maxi(1, floori(Video.get_duration(file.path) * Project.data.framerate))
	elif extension in ProjectSettings.get_setting("extensions/image"):
		file.duration = Settings.get_image_duration()

	if file.type == Type.SCENE:
		scene_module_paths.erase(file.id)

	load_data(file)
	if file.type == Type.SCENE:
		EffectsHandler.sync_project_effects(ClipLogic.clips, files)
		EffectsHandler.effects_updated.emit()
	reloaded.emit(file)
	nickname_changed.emit(file)
	path_updated.emit(file)
	ClipLogic.updated.emit()


#--- Updaters ---

func update_audio_waves() -> void:
	for file: FileData in get_all_audio_files():
		load_data(file)


func reload_videos() -> void:
	for file: FileData in get_all_video_files():
		if not _video_load_queue.has(file):
			_video_load_queue.append(file)
	_process_video_load_queue()


func _process_video_load_queue() -> void:
	while _active_video_loads < MAX_CONCURRENT_VIDEO_LOADS and not _video_load_queue.is_empty():
		_active_video_loads += 1
		var file: FileData = _video_load_queue.pop_front()
		Threader.add_task(_load_video.bind(file), _on_video_loaded_from_queue.bind(file))


func _on_video_loaded_from_queue(file: FileData) -> void:
	video_loaded.emit(file)
	_active_video_loads -= 1
	_process_video_load_queue()
	if Settings.get_auto_generate_proxies() and not RenderManager.is_encoding:
		if has(file.id) and data.get(file.id) != null:
			if file.proxy_path.is_empty() or not FileAccess.file_exists(file.proxy_path):
				ProxyHandler.request_generation(file)


func _update_video_cache_size(value: int) -> void:
	for file: FileData in get_all_video_files():
		_mutex.lock()
		var temp_video: Variant = data.get(file.id)
		if temp_video is Video:
			var video: Video = temp_video
			video.set_cache_size(value)
			if video_pools.has(file.id):
				for video_instance: Video in video_pools[file.id]:
					video_instance.set_cache_size(value)
		_mutex.unlock()


func _update_video_smart_seek_threshold(value: int) -> void:
	for file: FileData in get_all_video_files():
		_mutex.lock()
		var temp_video: Variant = data.get(file.id)
		if temp_video is Video:
			var video: Video = temp_video
			video.set_smart_seek_threshold(value)
			if video_pools.has(file.id):
				for video_instance: Video in video_pools[file.id]:
					video_instance.set_smart_seek_threshold(value)
		_mutex.unlock()


## Check if a file is (still) valid or not.
func check(file_path: String) -> bool:
	if !FileAccess.file_exists(file_path):
		return false # Probably a temp file.

	var ext: String = file_path.get_extension().to_lower()
	return (
		ext in ProjectSettings.get_setting("extensions/image") or
		ext in ProjectSettings.get_setting("extensions/audio") or
		ext in ProjectSettings.get_setting("extensions/video") or
		ext in ProjectSettings.get_setting("extensions/scene"))


func _find_subfolder_files_async(dropped_paths: Array[String], progress: ProgressOverlay) -> Dictionary:
	var result: Dictionary = {}
	var folders: Array[Dictionary] = []

	var exts_img: PackedStringArray = ProjectSettings.get_setting("extensions/image")
	var exts_aud: PackedStringArray = ProjectSettings.get_setting("extensions/audio")
	var exts_vid: PackedStringArray = ProjectSettings.get_setting("extensions/video")
	var exts_scn: PackedStringArray = ProjectSettings.get_setting("extensions/scene")

	for path: String in dropped_paths:
		path = path.replace("\\", "/")
		if FileAccess.file_exists(path):
			var ext: String = path.get_extension().to_lower()
			if ext in exts_img or ext in exts_aud or ext in exts_vid or ext in exts_scn:
				result[path] = "/"
		elif DirAccess.dir_exists_absolute(path):
			var folder_name: String = path.trim_suffix("/").get_file()
			folders.append({"path": path, "virtual": "/" + folder_name + "/"})

	var folders_processed: int = 0
	while !folders.is_empty():
		var new_folders: Array[Dictionary] = []

		for folder_data: Dictionary in folders:
			var dir_path: String = folder_data["path"]
			var virtual_path: String = folder_data["virtual"]

			var dir_files: PackedStringArray = DirAccess.get_files_at(dir_path)
			for file_name: String in dir_files:
				var ext: String = file_name.get_extension().to_lower()
				if ext in exts_img or ext in exts_aud or ext in exts_vid or ext in exts_scn:
					var full_path: String = dir_path.path_join(file_name)
					result[full_path] = virtual_path

			for subdir_name: String in DirAccess.get_directories_at(dir_path):
				new_folders.append({
						"path": dir_path.path_join(subdir_name),
						"virtual": virtual_path + subdir_name + "/" })

			folders_processed += 1
			if folders_processed % 10 == 0:
				if is_instance_valid(progress):
					progress.update_hint(tr("Scanning folder: ") + virtual_path)
				await get_tree().process_frame

		folders = new_folders
	return result


func print_memory_debug() -> void:
	var total_video_mem: int = 0
	var total_audio_mem: int = 0
	var total_video_instances: int = 0
	var total_audio_instances: int = 0
	var video_stats: Array[Dictionary] = [] # { name: String, instances: int, mem: int }

	_mutex.lock()
	for file_id: int in video_pools.keys():
		var file_name: String = "Unknown"
		if files.has(file_id):
			file_name = files[file_id].nickname

		var instances: int = 0
		var memory: int = 0

		# Main instance.
		if data.has(file_id) and data[file_id] is Video:
			instances += 1
			memory += (data[file_id] as Video).get_memory_usage()

		# Pool instances.
		for video: Video in video_pools[file_id]:
			if video != null:
				instances += 1
				memory += video.get_memory_usage()

		if instances > 0:
			total_video_instances += instances
			total_video_mem += memory
			video_stats.append({ "name": file_name, "instances": instances, "mem": memory })

	for file_id: int in audio_pools.keys():
		# Main instance.
		if data.has(file_id) and data[file_id] is AudioStreamFFmpeg:
			total_audio_instances += 1
			total_audio_mem += (data[file_id] as AudioStreamFFmpeg).get_memory_usage()

		# Pool instances.
		for audio: AudioStreamFFmpeg in audio_pools[file_id]:
			if audio != null:
				total_audio_instances += 1
				total_audio_mem += audio.get_memory_usage()

	var total_wave_mem: int = 0
	for file_id: int in audio_wave.keys():
		for stream_index: Variant in audio_wave[file_id]:
			for lod: Variant in audio_wave[file_id][stream_index]:
				total_wave_mem += (audio_wave[file_id][stream_index][lod] as PackedFloat32Array).size() * 4

	_mutex.unlock()
	video_stats.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.mem > b.mem)

	Print.header("--==  Memory debug info  ==--")
	if OS.is_debug_build():
		Print.info("Godot instance", String.humanize_size(OS.get_static_memory_usage())) # NO_TRANSLATE
	Print.info("Video instances", "%d - %s" % [total_video_instances, String.humanize_size(total_video_mem)]) # NO_TRANSLATE
	Print.info("Audio instances", "%d - %s" % [total_audio_instances, String.humanize_size(total_audio_mem)]) # NO_TRANSLATE
	Print.info("Wave cache", String.humanize_size(total_wave_mem)) # NO_TRANSLATE
	Print.info("Top 5 video memory consumers") # NO_TRANSLATE
	for i: int in mini(5, video_stats.size()):
		var video_stat: Dictionary = video_stats[i]
		print("  %2d. %s: %d instances - %s" % [i + 1, video_stat.name, video_stat.instances, String.humanize_size(video_stat.mem as int)]) # NO_TRANSLATE
	Print.header("--==--================--==--")
