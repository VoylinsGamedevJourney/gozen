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
signal library_updated


const MAX_16_BIT_VALUE: float = 32767.0 ## For the audio 16 bits/2 (stereo).
const MAX_CONCURRENT_VIDEO_LOADS: int = 4


var files: Dictionary[int, FileData]

var library_folders: Array[String] = []
var library_items: Dictionary[String, Dictionary] = {}
var library_module_scene_folders: Dictionary[String, String] = {}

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
var _pending_scene_security: Dictionary[int, bool] = {}
var _missing_file_ids: Dictionary[int, bool] = {}



func has(id: int) -> bool: return files.has(id)
func get_data(id: int) -> FileData: return files.get(id)
func get_new_id(ids: Array = files.keys()) -> int: return Utils.get_unique_id(ids)


func _ready() -> void:
	Project.get_window().files_dropped.connect(dropped)
	Settings.on_video_cache_size_changed.connect(_update_video_cache_size)
	Settings.on_video_smart_seek_threshold.connect(_update_video_smart_seek_threshold)
	Project.resolution_changed.connect(_on_project_resolution_changed)
	if not OS.has_feature("lite"):
		_load_library()
		ModuleManager.modules_updated.connect(func() -> void: library_updated.emit())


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
		if file.type == Type.IMAGE or _missing_file_ids.has(file.id):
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
	elif not path.contains("temp://"):
		_error("Invalid file:", path)

	if not path.contains("temp://"):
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
		elif path.begins_with("temp://scene#"):
			file.type = Type.SCENE
			var module_scene: GoZenModuleScene = get_module_scene_from_path(path)
			file.duration = module_scene.default_duration if module_scene else 300
			if module_scene and not module_scene.resource_name.is_empty():
				file.nickname = module_scene.resource_name
			elif module_scene and module_scene.scene and not module_scene.scene.resource_path.is_empty() and not module_scene.scene.resource_path.contains("::"):
				file.nickname = Format.clean_file_name(module_scene.scene.resource_path.get_file().get_basename())
			else:
				file.nickname = "Scene"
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
	var old_video: Variant = data.get(file.id)
	var old_pool: Array = video_pools.get(file.id, [])
	if not files.erase(file.id) or not data.erase(file.id):
		_error("File id '%s' isn't present in files/data!" % file.id)

	if video_pools.has(file.id):
		video_pools.erase(file.id)

	scene_module_paths.erase(file.id)
	audio_pools.erase(file.id)
	audio_wave.erase(file.id)

	_pending_scene_security.erase(file.id)
	_missing_file_ids.erase(file.id)
	_mutex.unlock()
	if old_video is Video or not old_pool.is_empty():
		_close_old_videos.call_deferred(old_video, old_pool)

	Project.unsaved_changes = true
	FFmpeg.free_memory()
	deleted.emit(file.id)


func _restore(snapshot: FileData) -> void:
	files[snapshot.id] = snapshot
	load_data(snapshot, false)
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
			if not FileAccess.file_exists(saved_path):
				break
			counter += 1
		image.save_webp(saved_path, false, 0.8)
	else:
		while true:
			file_name = "image_%s_%d.png" % [date, counter]
			saved_path = folder.path_join(file_name)
			if not FileAccess.file_exists(saved_path):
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
			_error("Failed to move cached image '%s' to '%s'!" % [file.path, target_path])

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
			_commit_ato.bind(file, active, audio_file.id, offset, true, affected_clips), CONNECT_ONE_SHOT)
	(popup.get("confirm_file") as Signal).connect(
			_commit_ato.bind(file, active, audio_file.id, offset, false, []), CONNECT_ONE_SHOT)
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
	new_file.id = get_new_id()
	new_file.nickname = tr("%s (copy)") % file.nickname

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
		else:
			NotificationManager.info(tr("File with path '%s' has already been added to the project!") % path)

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
			progress.update_hint(tr("Processing file: ") + path.get_file())
			await get_tree().process_frame

	progress.update(10, tr("Files loading ..."))

	var final_dropped_files: Array[FileData] = []
	while !dropped_files.is_empty(): # Looping till all files are loaded.
		await get_tree().process_frame
		for file: FileData in dropped_files:
			if _pending_scene_security.has(file.id):
				continue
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
			elif not Threader.check_tasks(file) and not _video_load_queue.has(file):
				progress.update_file(file.path, -1)
				error_occured = true
				dropped_files.erase(file)
				break
	Project.unsaved_changes = true
	await RenderingServer.frame_post_draw
	if not error_occured:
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
			tr("Add files ..."), FileDialog.FILE_MODE_OPEN_ANY)
	dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_MOVIES)
	add_child(dialog)
	dialog.dir_selected.connect(dropped_single)
	dialog.file_selected.connect(dropped_single)
	dialog.files_selected.connect(dropped)
	dialog.popup_centered()


#--- Data loading ---

## (Re)load the data of a file.
func load_data(file: FileData, is_already_in_project: bool = true) -> void:
	if not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path):
		if not _missing_file_ids.has(file.id):
			NotificationManager.warning(tr("File missing or moved: ") + file.path.get_file())
		var missing_replacement: Variant = null
		if (file.type & Type.GROUP_VISUAL) != 0:
			missing_replacement = _get_missing_texture()
		elif file.type == Type.AUDIO:
			missing_replacement = AudioStreamWAV.new()
		_mutex.lock()
		var old_video: Variant = data.get(file.id)
		var old_pool: Array = video_pools.get(file.id, [])
		_missing_file_ids[file.id] = true
		data[file.id] = missing_replacement
		if video_pools.has(file.id):
			video_pools[file.id] = []
		_mutex.unlock()
		if old_video is Video or not old_pool.is_empty():
			_close_old_videos.call_deferred(old_video, old_pool)
		return
	_missing_file_ids.erase(file.id)

	var scene_data: GoZenModuleScene = null
	if file.path.begins_with("temp://"):
		if file.path.begins_with("temp://color"):
			var color_hex: String = file.path.get_slice("#", 1) if file.path.contains("#") else "ffffffff"
			data[file.id] = Color.from_string(color_hex, Color.WHITE)
		elif file.path == "temp://text":
			if not file.text_effect:
				file.text_effect = (load(Library.EFFECT_TEXT) as Effect).deep_copy()
			if file.text_effect.keyframes.is_empty():
				file.text_effect.set_default_keyframe()
			data[file.id] = file.text_effect
		elif file.path.begins_with("temp://scene#"):
			scene_data = get_module_scene_from_path(file.path)
			if scene_data != null:
				data[file.id] = scene_data
				file.duration = scene_data.default_duration
			else:
				if not _missing_file_ids.has(file.id):
					NotificationManager.warning(tr("Module scene not found: ") + file.nickname)
				_missing_file_ids[file.id] = true
				data[file.id] = _get_missing_texture()
		else:
			data[file.id] = null
		return

	if file.type == Type.IMAGE:
		var image: Image = Image.load_from_file(file.path)
		if image and not image.is_empty():
			if image.get_format() != Image.FORMAT_RGBA8:
				image.convert(Image.FORMAT_RGBA8)
			if image.get_size() != Project.data.resolution:
				_scale_image_to_fit(image, Project.data.resolution)
			data[file.id] = ImageTexture.create_from_image(image)
		else:
			_error("Couldn't load image at path '%s'!" % file.path)
			data[file.id] = null
	elif file.type == Type.VIDEO:
		if not _video_load_queue.has(file):
			_video_load_queue.append(file)
		_process_video_load_queue()
	elif file.type == Type.AUDIO:
		Threader.add_task(_load_audio.bind(file), audio_loaded.emit.bind(file))

	if file.type != Type.SCENE:
		return
	if OS.get_cmdline_args().has("--safe-mode"):
		data[file.id] = null
		return

	# Type.SCENE from here!
	var scene_md5: String = FileAccess.get_md5(file.path)
	if not ModuleManager.is_scene_pck_trusted(file.path, scene_md5):
		var security_issues: PackedStringArray = PCKChecker.submit(file.path)
		if not security_issues.is_empty():
			_pending_scene_security[file.id] = true
			ModuleManager.show_security_popup(
					file.nickname,
					security_issues,
					func() -> void:
						_pending_scene_security.erase(file.id)
						ModuleManager.trust_scene_pck(file.path, scene_md5)
						if has(file.id):
							load_data(file, is_already_in_project)
							EffectsHandler.sync_project_effects(ClipLogic.clips, files)
							EffectsHandler.effects_updated.emit()
							reloaded.emit(file),
					func() -> void:
						_pending_scene_security.erase(file.id)
						data[file.id] = null,
					is_already_in_project)
			return
		else:
			ModuleManager.trust_scene_pck(file.path, scene_md5)
	EditorCore.clear_scene_instances(file.id)
	var existing_dirs: Array[String] = []
	if DirAccess.dir_exists_absolute(ModuleManager.PATH_MODULES_LOCAL):
		existing_dirs.assign(DirAccess.get_directories_at(ModuleManager.PATH_MODULES_LOCAL))

	if not ProjectSettings.load_resource_pack(file.path):
		_error("Something went wrong loading scene data from '%s'!" % file.path)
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

	if not ResourceLoader.exists(module_path) and DirAccess.dir_exists_absolute(ModuleManager.PATH_MODULES_LOCAL):
		for module_dir: String in DirAccess.get_directories_at(ModuleManager.PATH_MODULES_LOCAL):
			if module_dir.begins_with("."):
				continue
			if module_dir not in existing_dirs:
				var candidate_path: String = ModuleManager.PATH_MODULES_LOCAL.path_join(module_dir).path_join("module.tres")
				if ResourceLoader.exists(candidate_path):
					module_path = candidate_path
					break

	if not ResourceLoader.exists(module_path):
		for loaded_mod: GoZenModule in ModuleManager.loaded_gozen_modules:
			if loaded_mod.name == module_name or loaded_mod.resource_path.get_base_dir().get_file() == module_name:
				module_path = loaded_mod.resource_path
				break

	if not ResourceLoader.exists(module_path):
		_error("Scene is missing the required `module.tres` for '%s'!" % module_name)
		data[file.id] = null
		return

	scene_module_paths[file.id] = module_path
	ModuleManager.register_module_uids(module_path.get_base_dir())
	var module_data: GoZenModule = ResourceLoader.load(
			module_path, "", ResourceLoader.CACHE_MODE_REPLACE_DEEP) as GoZenModule
	if not module_data or module_data.custom_scenes.is_empty():
		_error("Failed to load `module.tres` or it isn't a GoZenModule with scenes!")
		data[file.id] = null
		return

	if ModuleManager.load_module_localization(module_data):
		Settings.on_localization_updated.emit()
	scene_data = module_data.custom_scenes[0]
	data[file.id] = scene_data
	file.duration = scene_data.default_duration
	for clip: ClipData in ClipLogic.clips.values():
		if clip.file == file.id:
			EffectsHandler.sync_project_effects(ClipLogic.clips, files)
			EffectsHandler.effects_updated.emit()
			break


func _load_video(file: FileData) -> void:
	var temp_video: Video = Video.new()
	var path_to_load: String = file.path

	if file.proxy_path.is_empty():
		var proxy: String = ProxyHandler.find_existing_proxy(file.path)
		if not proxy.is_empty():
			file.proxy_path = proxy

	var is_proxy_loaded: bool = false
	if Settings.get_use_proxies() and not file.proxy_path.is_empty():
		if FileAccess.file_exists(file.proxy_path) and temp_video.open(file.proxy_path) == OK:
			is_proxy_loaded = true
		else:
			_error("Couldn't open proxy video at path '%s'!" % file.proxy_path)

	var old_video: Variant
	var old_pool: Array
	if not is_proxy_loaded and temp_video.open(path_to_load):
		_mutex.lock()
		old_video = data.get(file.id)
		old_pool = video_pools.get(file.id, [])
		data[file.id] = null
		video_pools[file.id] = []
		_mutex.unlock()
		if old_video is Video or not old_pool.is_empty():
			_close_old_videos.call_deferred(old_video, old_pool)
		return _error("Couldn't open video at path '%s'!" % file.path)

	temp_video.set_smart_seek_threshold(Settings.get_video_smart_seek_threshold())
	temp_video.set_cache_size(Settings.get_video_cache_size())

	_mutex.lock()
	old_video = data.get(file.id)
	old_pool = video_pools.get(file.id, [])
	data[file.id] = temp_video
	video_pools[file.id] = []
	_mutex.unlock()
	# EditorCore could still be seeking on the old instances, so they get closed on the main thread.
	if old_video is Video or not old_pool.is_empty():
		_close_old_videos.call_deferred(old_video, old_pool)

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
			if not _has_waves_for_streams(file):
				Threader.add_task(_create_wave.bind(file), _on_wave_ready.bind(file))
			else:
				_on_wave_ready.call_deferred(file)
		else:
			_set_audio_wave_stream(file.id, -1, {
				1: PackedFloat32Array(),
				4: PackedFloat32Array(),
				16: PackedFloat32Array()})
			_on_wave_ready.call_deferred(file)

		if close_audio_source:
			audio_source.close()
	else:
		_set_audio_wave_stream(file.id, -1, {
				1: PackedFloat32Array(),
				4: PackedFloat32Array(),
				16: PackedFloat32Array()})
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
		_error("Couldn't open audio stream!")
		_mutex.lock()
		data[file.id] = AudioStreamWAV.new()
		_mutex.unlock()


func get_audio_wave(file_id: int, stream_index: int = -1) -> Dictionary:
	_mutex.lock()
	var wave_streams: Dictionary = audio_wave.get(file_id, {}) as Dictionary
	var wave_dict: Dictionary = {}
	if wave_streams.has(stream_index):
		wave_dict = wave_streams[stream_index] as Dictionary
	elif stream_index == -1 and not wave_streams.is_empty():
		wave_dict = wave_streams.get(-1, wave_streams.values()[0]) as Dictionary
	_mutex.unlock()
	return wave_dict


func clear_audio_wave(file_id: int) -> void:
	_mutex.lock()
	audio_wave.erase(file_id)
	_mutex.unlock()


func _has_waves_for_streams(file: FileData) -> bool:
	_mutex.lock()
	var wave_streams: Dictionary = audio_wave.get(file.id, {}) as Dictionary
	var has_waves: bool = not wave_streams.is_empty()
	if has_waves:
		for stream_index: int in file.audio_streams:
			if not wave_streams.has(stream_index) or (wave_streams[stream_index] as Dictionary).is_empty():
				has_waves = false
				break
	_mutex.unlock()
	return has_waves


func _set_audio_wave_stream(file_id: int, stream_index: int, wave_data: Dictionary) -> bool:
	_mutex.lock()
	var file_exists: bool = files.has(file_id)
	if file_exists:
		if not audio_wave.has(file_id):
			audio_wave[file_id] = {}
		audio_wave[file_id][stream_index] = wave_data
	_mutex.unlock()
	return file_exists


func _create_wave(file: FileData) -> void:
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
	if not DirAccess.dir_exists_absolute(wave_folder) and DirAccess.make_dir_recursive_absolute(wave_folder):
		_error("Couldn't create folder '%s'!" % wave_folder)

	var cache_path: String = wave_folder.path_join(file.path.md5_text() + "_" + str(file.modified_time) + "_" + str(Project.data.framerate) + "_" + str(stream_index) + ".wave")
	if FileAccess.file_exists(cache_path):
		var temp_file: FileAccess = FileAccess.open(cache_path, FileAccess.READ)
		if temp_file and temp_file.get_length() > 0:
			var loaded_wave: Variant = temp_file.get_var()
			if typeof(loaded_wave) == TYPE_DICTIONARY:
				_set_audio_wave_stream(file.id, stream_index, loaded_wave as Dictionary)
				_on_wave_ready.call_deferred(file)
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
		_error("Couldn't resize local wave array's!")

	var chunk_duration: float = 10.0 # 10 seconds.
	var current_time: float = 0.0
	var block_index: int = 0
	var bytes_size: float = 4.0 # 16 bit * stereo.
	var sample_step: int = 15

	if not FileAccess.file_exists(file.path):
		return
	var audio_reader: Audio = Audio.new()
	if audio_reader.open(file.path, stream_index):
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

		var chunk_snapshot: Dictionary = {
				1: local_wave_1.duplicate(),
				4: local_wave_4.duplicate(),
				16: local_wave_16.duplicate()}
		if not _set_audio_wave_stream(file.id, stream_index, chunk_snapshot):
			audio_reader.close()
			return

		_on_wave_ready.call_deferred(file)
		emit_signal.call_deferred("wave_loading", file, total_progress)
		current_time += chunk_duration

	var final_wave_data: Dictionary = { 1: local_wave_1, 4: local_wave_4, 16: local_wave_16 }
	if _set_audio_wave_stream(file.id, stream_index, final_wave_data):
		var save_file: FileAccess = FileAccess.open(cache_path, FileAccess.WRITE)
		if not save_file or not save_file.store_var(final_wave_data) or save_file.get_error():
			_error("Couldn't save wave file for file '%s'!" % file.path)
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

	var wave_dict: Dictionary = get_audio_wave(file_id, audio_stream_index)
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
	var wave_dict: Dictionary = get_audio_wave(file.id, -1)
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
	if file == null or _missing_file_ids.has(file.id) or (not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path)):
		return null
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
	if Settings.get_use_proxies() and not file.proxy_path.is_empty() and FileAccess.file_exists(file.proxy_path):
		if new_video.open(file.proxy_path):
			_error("Failed to create pool instance for '%s'!" % file.proxy_path)
			_mutex.lock()
			var res: Video = data.get(file.id) as Video
			_mutex.unlock()
			return res # Return main video as fallback.

	if not new_video.is_open() and new_video.open(file.path):
			_error("Failed to create pool instance for '%s'!" % file.path)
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
	if file == null or _missing_file_ids.has(file.id) or (not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path)):
		return null
	elif file.type == Type.VIDEO:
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
	if new_stream.open(file.path, stream_index):
		_error("Failed to create audio pool instance for '%s'!" % file.path)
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
	const ERROR_MESSAGE: String = "Couldn't save image to %s!\n"
	var image_texture: Variant = data.get(file.id)
	if image_texture is not ImageTexture:
		return _error("No image data found for file '%s'!" % file.id)
	var image: Image = (image_texture as ImageTexture).get_image()

	match path.get_extension().to_lower():
		"png":
			if image.save_png(path):
				return _error(ERROR_MESSAGE % "png", get_stack())
		"webp":
			if image.save_webp(path, false, 1.0):
				return _error(ERROR_MESSAGE % "webp", get_stack())
		_: # JPG is default.
			if image.save_jpg(path, 1.0):
				return _error(ERROR_MESSAGE % "jpg", get_stack())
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
		_error("Error occured when saving to WAV!")


#--- Private functions ---

func _check_external_modifications() -> void:
	if not Project.is_loaded:
		return

	var modified_files: Array[FileData] = []
	var missing_files: Array[int] = []
	var shortened_files: Array[FileData] = []
	for file: FileData in files.values():
		if file.path.begins_with("temp://") or _pending_scene_security.has(file.id):
			continue
		elif not FileAccess.file_exists(file.path):
			if data.has(file.id) and not _missing_file_ids.has(file.id) and not missing_files.has(file.id):
				missing_files.append(file.id)
			continue

		var current_mod_time: int = FileAccess.get_modified_time(file.path)
		var is_restored_missing: bool = _missing_file_ids.has(file.id)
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
				ClipLogic.resize(requests), CONNECT_ONE_SHOT)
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
	var offset: Vector2i = Vector2i(
			int((target_size.x - new_size.x) / 2.0),
			int((target_size.y - new_size.y) / 2.0))
	padded_image.blit_rect(image, Rect2i(Vector2i.ZERO, new_size), offset)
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
						ClipLogic.resize(requests), CONNECT_ONE_SHOT)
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
		if not FileAccess.file_exists(file.path):
			load_data(file)
		elif not _video_load_queue.has(file):
			_video_load_queue.append(file)
	_process_video_load_queue()


func _process_video_load_queue() -> void:
	while _active_video_loads < MAX_CONCURRENT_VIDEO_LOADS and not _video_load_queue.is_empty():
		_active_video_loads += 1
		var file: FileData = _video_load_queue.pop_front()
		Threader.add_task(_load_video.bind(file), _on_video_loaded_from_queue.bind(file))


func _wait_for_video_task(video: Video) -> void:
	var video_id: int = video.get_instance_id()
	if EditorCore.active_tasks.has(video_id):
		if WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int):
			_error("Something went wrong waiting for task completion!")
		EditorCore.active_tasks.erase(video_id)


## The old main video only gets kept alive here until its tasks are done.
func _close_old_videos(old_video: Variant, old_pool: Array) -> void:
	for video: Variant in old_pool + [old_video]:
		if video is Video:
			_wait_for_video_task(video as Video)
	for video: Video in old_pool:
		video.close()


func _on_video_loaded_from_queue(file: FileData) -> void:
	video_loaded.emit(file)
	_active_video_loads -= 1
	_process_video_load_queue()
	if Settings.get_auto_generate_proxies() and not RenderManager.is_encoding:
		if has(file.id) and data.get(file.id) != null:
			if file.proxy_path.is_empty() or not FileAccess.file_exists(file.proxy_path):
				ProxyHandler.request_generation(file)


func _get_loaded_videos() -> Array[Video]:
	var videos: Array[Video] = []
	for file: FileData in get_all_video_files():
		_mutex.lock()
		var temp_video: Variant = data.get(file.id)
		if temp_video is Video:
			videos.append(temp_video as Video)
			if video_pools.has(file.id):
				for video_instance: Video in video_pools[file.id]:
					videos.append(video_instance)
		_mutex.unlock()
	return videos


func _update_video_cache_size(value: int) -> void:
	for video: Video in _get_loaded_videos():
		_wait_for_video_task(video)
		video.set_cache_size(value)


func _update_video_smart_seek_threshold(value: int) -> void:
	for video: Video in _get_loaded_videos():
		_wait_for_video_task(video)
		video.set_smart_seek_threshold(value)


## Check if a file is (still) valid or not.
func check(file_path: String) -> bool:
	if not FileAccess.file_exists(file_path):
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
				progress.update_hint(tr("Scanning folder: ") + virtual_path)
				await get_tree().process_frame
		folders = new_folders
	return result


#--- Missing logic ---

func is_missing(file_id: int) -> bool: ## Check if a file is present or missing.
	return _missing_file_ids.has(file_id)


func _get_missing_texture() -> ImageTexture:
	var missing_image: Image = (load("uid://clx4bs11xyg7v") as Texture2D).get_image() # missing.webp in assets.
	missing_image.convert(Image.FORMAT_RGBA8)
	if missing_image.get_size() != Project.data.resolution:
		_scale_image_to_fit(missing_image, Project.data.resolution)
	return ImageTexture.create_from_image(missing_image)


#--- Library stuff ---

func get_library_path() -> String:
	return Utils.get_config_dir().path_join("library")


func _load_library() -> void:
	library_folders.clear()
	library_items.clear()
	library_module_scene_folders.clear()

	var library_path: String = get_library_path()
	if not FileAccess.file_exists(library_path):
		return

	var file: FileAccess = FileAccess.open(library_path, FileAccess.READ)
	if not file:
		return _error("Couldn't open library file at '%s'!" % library_path)
	var parsed: Variant = str_to_var(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return _error("Invalid library file format at '%s'!" % library_path)

	var library_dict: Dictionary = parsed as Dictionary
	if library_dict.has("folders"):
		for folder_value: Variant in (library_dict["folders"] as Array):
			var folder: String = str(folder_value)
			if folder.begins_with("/") and folder.ends_with("/") and folder != "/":
				if folder not in library_folders:
					library_folders.append(folder)
		library_folders.sort()

	if library_dict.has("items"):
		var raw_items: Dictionary = library_dict["items"] as Dictionary
		for item_key: Variant in raw_items:
			var item_id: String = str(item_key)
			var raw_entry: Variant = raw_items[item_key]
			if typeof(raw_entry) == TYPE_DICTIONARY:
				var entry: Dictionary = (raw_entry as Dictionary).duplicate(true)
				entry["id"] = item_id
				var item_folder: String = str(entry.get("folder", "/"))
				if item_folder != "/" and item_folder not in library_folders:
					item_folder = "/"
				entry["folder"] = item_folder
				library_items[item_id] = entry

	if library_dict.has("module_scene_folders"):
		var raw_mod_folders: Dictionary = library_dict["module_scene_folders"] as Dictionary
		for key: Variant in raw_mod_folders:
			var folder: String = str(raw_mod_folders[key])
			if folder == "/" or folder in library_folders:
				library_module_scene_folders[str(key)] = folder


func _save_library() -> void:
	if OS.has_feature("lite"):
		return # Library is a "full" version feature.

	var library_path: String = get_library_path()
	var temp_path: String = library_path + ".tmp"
	var file: FileAccess = FileAccess.open(temp_path, FileAccess.WRITE)
	if not file:
		return _error("Couldn't open library file for writing at '%s'!" % temp_path)

	var save_dict: Dictionary = {
			"folders": library_folders,
			"items": library_items,
			"module_scene_folders": library_module_scene_folders}
	if not file.store_string(var_to_str(save_dict)) or file.get_error():
		file.close()
		return _error("Couldn't write library file at '%s'!" % temp_path)
	file.close()

	if FileAccess.file_exists(library_path) and DirAccess.remove_absolute(library_path):
		_error("Couldn't remove old library file at '%s'!" % library_path)
	if DirAccess.rename_absolute(temp_path, library_path):
		_error("Couldn't rename temp library file to '%s'!" % library_path)


func get_library_module_scenes() -> Array[Dictionary]:
	if OS.has_feature("lite"):
		return []

	var result: Array[Dictionary] = []
	for module: GoZenModule in ModuleManager.loaded_gozen_modules:
		if not module or module.custom_scenes.is_empty():
			continue
		var module_folder: String = module.resource_path.get_base_dir().get_file()
		var module_name: String = module.name if not module.name.is_empty() else module_folder
		for scene_index: int in module.custom_scenes.size():
			var module_scene: GoZenModuleScene = module.custom_scenes[scene_index]
			if not module_scene or not module_scene.scene:
				continue

			var item_id: String = "module:%s:%d" % [module_folder, scene_index]
			var scene_name: String = ""
			if not module_scene.resource_name.is_empty():
				scene_name = module_scene.resource_name
			elif not module_scene.scene.resource_path.is_empty() and not module_scene.scene.resource_path.contains("::"):
				scene_name = Format.clean_file_name(module_scene.scene.resource_path.get_file().get_basename())
			elif module.custom_scenes.size() > 1:
				scene_name = "%s (%d)" % [module_name, scene_index + 1]
			else:
				scene_name = module_name

			var target_folder: String = library_module_scene_folders.get(item_id, "/")
			if target_folder != "/" and target_folder not in library_folders:
				target_folder = "/"
			result.append({
					"id": item_id,
					"path": "temp://scene#%s/%d" % [module_folder, scene_index],
					"type": Type.SCENE,
					"nickname": scene_name,
					"folder": target_folder,
					"duration": module_scene.default_duration,
					"audio_streams": [],
					"is_module_scene": true,
					"module_name": module_name,
					"module_folder": module_folder,
					"scene_index": scene_index})
	return result


func get_all_library_items() -> Dictionary[String, Dictionary]:
	var all_items: Dictionary[String, Dictionary] = {}
	for item_id: String in library_items:
		all_items[item_id] = library_items[item_id]
	for module_entry: Dictionary in get_library_module_scenes():
		all_items[str(module_entry["id"])] = module_entry
	return all_items


func add_files_to_library(files_to_add: Array[FileData], target_folder: String = "/") -> int:
	if OS.has_feature("lite") or files_to_add.is_empty():
		return 0
	var added_count: int = 0
	var used_numeric_ids: Array[int] = []
	for existing_id: String in library_items:
		var numeric_part: String = existing_id.trim_prefix("item_")
		if numeric_part.is_valid_int():
			used_numeric_ids.append(numeric_part.to_int())

	_ensure_library_folder_chain(target_folder)
	for file_data: FileData in files_to_add:
		if file_data == null or file_data.path.begins_with("temp://scene#"):
			continue
		if _has_library_duplicate(file_data, target_folder):
			continue

		var numeric_id: int = Utils.get_unique_id(used_numeric_ids)
		used_numeric_ids.append(numeric_id)
		var item_id: String = "item_%d" % numeric_id
		var entry: Dictionary = {
				"id": item_id,
				"path": file_data.path,
				"type": file_data.type,
				"nickname": file_data.nickname,
				"folder": target_folder,
				"duration": file_data.duration,
				"audio_streams": file_data.audio_streams.duplicate()}
		if file_data.type == Type.TEXT and file_data.text_effect:
			entry["text_effect"] = file_data.text_effect.serialize()
		library_items[item_id] = entry
		added_count += 1
	if added_count > 0:
		_save_library()
		library_updated.emit()
	return added_count


func add_folder_to_library(folder_path: String) -> int:
	if OS.has_feature("lite") or folder_path == "/" or not folder_path.ends_with("/"):
		return 0

	var parts: PackedStringArray = folder_path.split("/", false)
	if parts.is_empty():
		return 0

	var root_target: String = "/" + parts[-1] + "/"
	var folder_created: bool = _ensure_library_folder_chain(root_target)
	for sub_folder: String in FolderLogic.folders:
		if sub_folder.begins_with(folder_path):
			var relative_sub: String = sub_folder.trim_prefix(folder_path)
			if _ensure_library_folder_chain(root_target + relative_sub):
				folder_created = true
	var added_count: int = 0
	var used_numeric_ids: Array[int] = []
	for existing_id: String in library_items:
		var numeric_part: String = existing_id.trim_prefix("item_")
		if numeric_part.is_valid_int():
			used_numeric_ids.append(numeric_part.to_int())

	for file_data: FileData in files.values():
		if not file_data.folder.begins_with(folder_path):
			continue
		if file_data.path.begins_with("temp://scene#"):
			continue

		var target_folder: String = root_target + file_data.folder.trim_prefix(folder_path)
		_ensure_library_folder_chain(target_folder)
		if _has_library_duplicate(file_data, target_folder):
			continue

		var numeric_id: int = Utils.get_unique_id(used_numeric_ids)
		used_numeric_ids.append(numeric_id)
		var item_id: String = "item_%d" % numeric_id
		var entry: Dictionary = {
				"id": item_id,
				"path": file_data.path,
				"type": file_data.type,
				"nickname": file_data.nickname,
				"folder": target_folder,
				"duration": file_data.duration,
				"audio_streams": file_data.audio_streams.duplicate()}
		if file_data.type == Type.TEXT and file_data.text_effect:
			entry["text_effect"] = file_data.text_effect.serialize()
		library_items[item_id] = entry
		added_count += 1
	if added_count > 0 or folder_created:
		_save_library()
		library_updated.emit()
	return added_count


func _has_library_duplicate(file_data: FileData, target_folder: String) -> bool:
	var is_temporary: bool = file_data.path.begins_with("temp://")
	for existing_entry: Dictionary in library_items.values():
		if not is_temporary:
			if str(existing_entry.get("path", "")) == file_data.path:
				return true
		elif str(existing_entry.get("path", "")) == file_data.path \
				and str(existing_entry.get("nickname", "")) == file_data.nickname \
				and str(existing_entry.get("folder", "/")) == target_folder:
			return true
	return false


func _ensure_library_folder_chain(folder_path: String) -> bool:
	if folder_path == "/":
		return false

	var parts: PackedStringArray = folder_path.split("/", false)
	var current_path: String = "/"
	var created: bool = false
	for part: String in parts:
		current_path += part + "/"
		if current_path not in library_folders:
			library_folders.append(current_path)
			created = true
	if created:
		library_folders.sort()
	return created


func remove_from_library(item_ids: Array[String]) -> void:
	if OS.has_feature("lite") or item_ids.is_empty():
		return

	var changed: bool = false
	for item_id: String in item_ids:
		if library_items.has(item_id):
			library_items.erase(item_id)
			changed = true
	if changed:
		_save_library()
		library_updated.emit()


func rename_library_item(item_id: String, new_nickname: String) -> void:
	if OS.has_feature("lite") or not library_items.has(item_id):
		return

	var clean_name: String = new_nickname.strip_edges()
	if not clean_name.is_empty():
		library_items[item_id]["nickname"] = clean_name
		_save_library()
		library_updated.emit()


func create_library_folder(folder_path: String) -> void:
	if OS.has_feature("lite") or folder_path == "/" or not folder_path.ends_with("/"):
		return
	elif _ensure_library_folder_chain(folder_path):
		_save_library()
		library_updated.emit()


func rename_library_folder(old_path: String, new_path: String) -> void:
	if OS.has_feature("lite") or old_path == "/" or new_path == "/" or old_path == new_path:
		return
	elif new_path in library_folders or new_path.begins_with(old_path):
		return

	var changed: bool = false
	for i: int in library_folders.size():
		if library_folders[i].begins_with(old_path):
			library_folders[i] = new_path + library_folders[i].trim_prefix(old_path)
			changed = true

	if changed:
		library_folders.sort()
		for item_id: String in library_items:
			var item_folder: String = str(library_items[item_id].get("folder", "/"))
			if item_folder.begins_with(old_path):
				library_items[item_id]["folder"] = new_path + item_folder.trim_prefix(old_path)
		for module_key: String in library_module_scene_folders:
			var mod_folder: String = library_module_scene_folders[module_key]
			if mod_folder.begins_with(old_path):
				library_module_scene_folders[module_key] = new_path + mod_folder.trim_prefix(old_path)
		_save_library()
		library_updated.emit()


func delete_library_folder(folder_path: String) -> void:
	if OS.has_feature("lite") or folder_path == "/":
		return

	var changed: bool = false
	for i: int in range(library_folders.size() - 1, -1, -1):
		if library_folders[i].begins_with(folder_path):
			library_folders.remove_at(i)
			changed = true

	for item_id: String in library_items.keys():
		var item_folder: String = str(library_items[item_id].get("folder", "/"))
		if item_folder.begins_with(folder_path):
			library_items.erase(item_id)
			changed = true

	for module_key: String in library_module_scene_folders.keys():
		if library_module_scene_folders[module_key].begins_with(folder_path):
			library_module_scene_folders.erase(module_key)
			changed = true

	if changed:
		_save_library()
		library_updated.emit()


func move_library_items(item_ids: Array[String], folder_paths: Array[String], target_folder: String) -> void:
	if OS.has_feature("lite"):
		return

	var changed: bool = false
	for item_id: String in item_ids:
		if library_items.has(item_id):
			var in_dragged_folder: bool = false
			var current_folder: String = str(library_items[item_id].get("folder", "/"))
			for dragged_folder: String in folder_paths:
				if current_folder.begins_with(dragged_folder):
					in_dragged_folder = true
					break
			if not in_dragged_folder and current_folder != target_folder:
				library_items[item_id]["folder"] = target_folder
				changed = true
		elif item_id.begins_with("module:"):
			var in_dragged_folder: bool = false
			var current_mod_folder: String = library_module_scene_folders.get(item_id, "/")
			for dragged_folder: String in folder_paths:
				if current_mod_folder.begins_with(dragged_folder):
					in_dragged_folder = true
					break
			if not in_dragged_folder and current_mod_folder != target_folder:
				if target_folder == "/":
					library_module_scene_folders.erase(item_id)
				else:
					library_module_scene_folders[item_id] = target_folder
				changed = true
	var top_folders: Array[String] = []
	for folder_path: String in folder_paths:
		if folder_path != "/":
			var is_sub: bool = false
			for other: String in folder_paths:
				if folder_path != other and folder_path.begins_with(other):
					is_sub = true
					break
			if not is_sub:
				top_folders.append(folder_path)

	for folder_path: String in top_folders:
		var folder_name: String = folder_path.trim_suffix("/").get_file()
		var new_path: String = target_folder + folder_name + "/"
		if not target_folder.begins_with(folder_path) and folder_path != new_path and new_path not in library_folders:
			for i: int in library_folders.size():
				if library_folders[i].begins_with(folder_path):
					library_folders[i] = new_path + library_folders[i].trim_prefix(folder_path)
					changed = true
			for item_id: String in library_items:
				var item_folder: String = str(library_items[item_id].get("folder", "/"))
				if item_folder.begins_with(folder_path):
					library_items[item_id]["folder"] = new_path + item_folder.trim_prefix(folder_path)
			for module_key: String in library_module_scene_folders:
				var mod_folder: String = library_module_scene_folders[module_key]
				if mod_folder.begins_with(folder_path):
					library_module_scene_folders[module_key] = new_path + mod_folder.trim_prefix(folder_path)
	if changed:
		library_folders.sort()
		_save_library()
		library_updated.emit()


func create_preview_file_for_library_item(entry: Dictionary, refresh_media_duration: bool = false) -> FileData:
	var preview_file: FileData = FileData.new()
	var item_id: String = str(entry.get("id", ""))
	preview_file.id = -maxi(1, absi(item_id.hash()))
	preview_file.path = str(entry.get("path", ""))
	preview_file.type = entry.get("type", Type.EMPTY) as int
	preview_file.nickname = str(entry.get("nickname", ""))
	preview_file.folder = str(entry.get("folder", "/"))
	preview_file.duration = entry.get("duration", 300) as int

	var raw_streams: Array = entry.get("audio_streams", []) as Array
	preview_file.audio_streams.assign(raw_streams)
	if refresh_media_duration:
		if preview_file.type == Type.IMAGE:
			preview_file.duration = Settings.get_image_duration()
		elif preview_file.type == Type.COLOR:
			preview_file.duration = Settings.get_color_duration()
		elif preview_file.type == Type.TEXT:
			preview_file.duration = Settings.get_text_duration()
		elif preview_file.type in [Type.VIDEO, Type.AUDIO] and FileAccess.file_exists(preview_file.path):
			var calculated_duration: int = floori(Video.get_duration(preview_file.path) * Project.data.framerate)
			if calculated_duration > 0:
				preview_file.duration = calculated_duration
		elif preview_file.type == Type.SCENE and preview_file.path.begins_with("temp://scene#"):
			var module_scene: GoZenModuleScene = get_module_scene_from_path(preview_file.path)
			if module_scene:
				preview_file.duration = module_scene.default_duration
	return preview_file


func create_file_from_library(entry: Dictionary, existing_ids: Array = files.keys()) -> FileData:
	var entry_path: String = str(entry.get("path", ""))
	if entry_path.is_empty():
		return null

	var file_data: FileData = _create_file(entry_path)
	if not file_data:
		return null

	file_data.id = get_new_id(existing_ids)
	var entry_nickname: String = str(entry.get("nickname", ""))
	if not entry_nickname.is_empty():
		file_data.nickname = entry_nickname

	if file_data.type == Type.TEXT:
		if entry.has("text_effect") and typeof(entry["text_effect"]) == TYPE_DICTIONARY:
			file_data.text_effect = (load(Library.EFFECT_TEXT) as Effect).deep_copy()
			file_data.text_effect.deserialize(entry["text_effect"] as Dictionary)
			file_data.text_effect.set_default_keyframe()
	elif file_data.type == Type.VIDEO:
		var raw_streams: Array = entry.get("audio_streams", []) as Array
		file_data.audio_streams.assign(raw_streams)
	return file_data


func import_library_item_to_project(entry: Dictionary) -> void:
	var entry_path: String = str(entry.get("path", ""))
	if entry_path.is_empty():
		return
	if not entry_path.begins_with("temp://") and not FileAccess.file_exists(entry_path):
		NotificationManager.warning(tr("File missing or moved: ") + entry_path.get_file())
		return

	if not entry_path.begins_with("temp://") or entry_path.begins_with("temp://scene#"):
		for existing_file: FileData in files.values():
			if existing_file.path == entry_path:
				NotificationManager.info(tr("File '%s' is already in the project.") % existing_file.nickname)
				return

	var new_file: FileData = create_file_from_library(entry, files.keys())
	if new_file:
		UndoManager.create_action(tr("Add library file to project"))
		UndoManager.add_do(_restore.bind(new_file))
		UndoManager.add_undo(_delete.bind(new_file))
		UndoManager.commit_action()


func resolve_library_drag(draggable: Draggable) -> Dictionary:
	var resolved_file_ids: Array[int] = []
	var new_files: Array[FileData] = []
	var used_ids: Array[int] = files.keys()
	var path_to_file: Dictionary[String, FileData] = {}
	for existing_file: FileData in files.values():
		path_to_file[existing_file.path] = existing_file

	for entry: Dictionary in draggable.library_items:
		var entry_path: String = str(entry.get("path", ""))
		var entry_type: int = entry.get("type", Type.EMPTY) as int
		if entry_path.is_empty() or entry_type == Type.EMPTY:
			continue
		if not entry_path.begins_with("temp://") and not FileAccess.file_exists(entry_path):
			continue

		var reusable_file: FileData = null
		if (!entry_path.begins_with("temp://") or entry_path.begins_with("temp://scene#")) and path_to_file.has(entry_path):
			reusable_file = path_to_file[entry_path]

		if reusable_file != null:
			resolved_file_ids.append(reusable_file.id)
		else:
			var new_file: FileData = create_file_from_library(entry, used_ids)
			if new_file != null:
				used_ids.append(new_file.id)
				if not entry_path.begins_with("temp://") or entry_path.begins_with("temp://scene#"):
					path_to_file[entry_path] = new_file
				new_files.append(new_file)
				resolved_file_ids.append(new_file.id)
	return {"file_ids": resolved_file_ids, "new_files": new_files}


func get_module_scene_from_path(scene_path: String) -> GoZenModuleScene:
	if scene_path.begins_with("temp://scene#"):
		var scene_ref: String = scene_path.trim_prefix("temp://scene#")
		var parts: PackedStringArray = scene_ref.split("/", false)
		if parts.size() >= 2 and parts[1].is_valid_int():
			return ModuleManager.get_module_scene(parts[0], parts[1].to_int())
	return null


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
