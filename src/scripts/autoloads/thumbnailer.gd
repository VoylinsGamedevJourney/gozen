extends Node

signal thumb_generated(id: int)
signal clip_preview_sheets_generated(file: FileData)


const FILE_NAME: String = "%s.webp"
const DATA_NAME: String = "data"
const CLIP_PREVIEW_SHEET_HEIGHT: int = 8 * 54


var folder_files: String = OS.get_cache_dir().path_join("gozen").path_join("thumbs")
var folder_projects: String = OS.get_cache_dir().path_join("gozen").path_join("project_thumbs")
var folder_clip_previews: String = OS.get_cache_dir().path_join("gozen").path_join("clip_previews")

var data: Dictionary[String, int] = {}  ## { thumb_path : file_id }
var thumbs_todo: Array[FileData] = []
var thumb_cache: Dictionary[String, Texture2D] = {} ## { cache_key : Texture2D }

var clip_previews_todo: Array[Array] = [] ## [ [FileData, sheet_index] ]
var clip_preview_cache: Dictionary[String, Texture2D] = {} ## { sheet_path : Texture2D }

var _preview_generating: bool = false
var _current_preview_job: Array = []
var _failed_thumbs: Dictionary[String, bool] = {}



func _ready() -> void:
	FileLogic.audio_wave_generated.connect(_on_audio_wave_generated)
	FileLogic.reloaded.connect(_on_file_reloaded)
	Settings.on_theme_updated.connect(func() -> void: thumb_cache.clear())

	# Create the thumb directory if not existing.
	if not DirAccess.dir_exists_absolute(folder_files):
		var base_cache_dir: String = folder_files.get_base_dir()
		if DirAccess.make_dir_absolute(base_cache_dir):
			_error("Couldn't create folder at %s!" % base_cache_dir)
		if DirAccess.make_dir_absolute(folder_files):
			_error("Couldn't create folder at %s!" % folder_files)

	if not DirAccess.dir_exists_absolute(folder_projects):
		if DirAccess.make_dir_recursive_absolute(folder_projects):
			_error("Couldn't create folder at %s!" % folder_projects)

	if not DirAccess.dir_exists_absolute(folder_clip_previews):
		if DirAccess.make_dir_recursive_absolute(folder_clip_previews):
			_error("Couldn't create folder at %s!" % folder_clip_previews)

	# Create the thumb data file if not existing.
	var data_path: String = folder_files.path_join(DATA_NAME)
	if FileAccess.file_exists(data_path):
		var file: FileAccess = FileAccess.open(data_path, FileAccess.READ)
		data = file.get_var()
	else:
		_save_data()


func _process(_delta: float) -> void:
	if thumbs_todo.size():
		# We only do one at the time to avoid issues.
		var file: FileData = thumbs_todo[0]
		Threader.add_task(_generate_thumb.bind(file), thumb_generated.emit.bind(file))
		thumbs_todo.remove_at(0)

	if not _preview_generating and clip_previews_todo.size() and Project.is_loaded and not RenderManager.is_encoding:
		_current_preview_job = clip_previews_todo.pop_front() as Array
		var preview_file: FileData = _current_preview_job[0] as FileData
		var sheet_index: int = _current_preview_job[1] as int
		if FileLogic.has(preview_file.id) and FileAccess.file_exists(preview_file.path):
			_preview_generating = true
			Threader.add_task(
					_generate_clip_preview_sheet.bind(preview_file.path, sheet_index),
					_on_clip_preview_sheet_done.bind(preview_file, sheet_index))
		else:
			_current_preview_job = []


func save_project_thumb(project_path: String, image: Image) -> void:
	if image and not image.is_empty():
		var scaled: Image = scale_thumbnail(image.duplicate() as Image)
		var save_path: String = folder_projects.path_join(project_path.md5_text() + ".webp")
		scaled.save_webp(save_path, true, 0.7)


func get_project_thumb(project_path: String) -> Texture2D:
	var path: String = folder_projects.path_join(project_path.md5_text() + ".webp")
	if FileAccess.file_exists(path):
		var image: Image = Image.load_from_file(ProjectSettings.globalize_path(path))
		if image and not image.is_empty():
			if image.get_format() != Image.FORMAT_RGBA8:
				image.convert(Image.FORMAT_RGBA8)
			return ImageTexture.create_from_image(image)
	return _get_default_thumb(Library.THUMB_DEFAULT_VIDEO)


func has_thumb(file: FileData) -> bool:
	if file.path.begins_with("temp://"):
		return true
	Threader.mutex.lock()
	var thumb_exists: bool = data.has(file.path)
	Threader.mutex.unlock()
	return thumb_exists


func clear_file_thumbs(clear_index: bool = false) -> void:
	thumbs_todo.clear()
	thumb_cache.clear()
	if clear_index:
		Threader.mutex.lock()
		data.clear()
		_failed_thumbs.clear()
		Threader.mutex.unlock()


func get_thumb(file: FileData) -> Texture2D:
	# Check if color or image.
	var image: Image
	if file.path.begins_with("temp://color"):
		if thumb_cache.has(file.path):
			return thumb_cache[file.path]

		var color_value: Variant = FileLogic.data.get(file.id)
		image = Image.create_empty(107, 60, false, Image.FORMAT_RGBA8)
		if color_value is Color:
			image.fill(color_value as Color)
		else:
			image.fill(Color.from_string(file.path.get_slice("#", 1), Color.WHITE))

		var color_texture: Texture2D = ImageTexture.create_from_image(image)
		thumb_cache[file.path] = color_texture
		return color_texture
	elif file.path.begins_with("temp://image"):
		var temp_image_key: String = "temp://image_%d" % file.id
		if thumb_cache.has(temp_image_key):
			return thumb_cache[temp_image_key]

		var temp: Variant = FileLogic.data.get(file.id)
		if not temp or temp is not ImageTexture:
			return null

		var image_tex: ImageTexture = temp
		image = scale_thumbnail(image_tex.get_image())
		var cached_temp_texture: Texture2D = ImageTexture.create_from_image(image)
		thumb_cache[temp_image_key] = cached_temp_texture
		return cached_temp_texture
	elif file.path == "temp://text":
		return _get_default_thumb(Library.THUMB_DEFAULT_TEXT)
	elif file.path.begins_with("temp://scene"):
		return _get_default_thumb(Library.THUMB_DEFAULT_SCENE)

	if not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path):
		return _get_default_thumb("res://assets/missing.webp")

	# Check if thumb has been made and actually exists.
	# If file didn't exist, deleting entry to create new.
	Threader.mutex.lock()
	if data.has(file.path):
		var existing_thumb_path: String = folder_files.path_join(FILE_NAME % data[file.path])
		if not FileAccess.file_exists(existing_thumb_path):
			thumb_cache.erase(existing_thumb_path)
			if not data.erase(file.path):
				_error("Couldn't erase '%s' from data!" % file.path)
			_save_data()

	# No thumb has been made yet, return default and put id in waiting line.
	var thumb_available: bool = data.has(file.path)
	var thumb_id: int = data.get(file.path, 0)
	Threader.mutex.unlock()

	if not thumb_available:
		if file.id < 0 and file.type == Type.AUDIO:
			return _get_default_thumb(Library.THUMB_DEFAULT_AUDIO)
		if not _failed_thumbs.has(file.path) and FileAccess.file_exists(file.path) and not thumbs_todo.has(file):
			thumbs_todo.append(file)
		match file.type: # Add the correct placeholder image.
			Type.AUDIO: return _get_default_thumb(Library.THUMB_DEFAULT_AUDIO)
			Type.TEXT: return _get_default_thumb(Library.THUMB_DEFAULT_TEXT)
			Type.SCENE: return _get_default_thumb(Library.THUMB_DEFAULT_SCENE)
			_: return _get_default_thumb(Library.THUMB_DEFAULT_VIDEO) # Video.

	# Return the saved thumbnail.
	var raw_path: String = folder_files.path_join(FILE_NAME % thumb_id)
	if thumb_cache.has(raw_path):
		return thumb_cache[raw_path]

	image = Image.load_from_file(ProjectSettings.globalize_path(raw_path))
	if not image or image.is_empty():
		return _get_default_thumb(Library.THUMB_DEFAULT_VIDEO)

	var thumb_texture: Texture2D = ImageTexture.create_from_image(image)
	thumb_cache[raw_path] = thumb_texture
	return thumb_texture


#--- Helper functions ---

func _save_data() -> void:
	var file: FileAccess = FileAccess.open(folder_files.path_join(DATA_NAME), FileAccess.WRITE)
	if not file.store_var(data) or file.get_error():
		_error("Error happened when storing empty thumb data!")


func _get_default_thumb(icon_uid: String) -> Texture2D:
	if thumb_cache.has(icon_uid):
		return thumb_cache[icon_uid]

	var image_tex: Texture2D = load(icon_uid)
	var image: Image = scale_thumbnail(image_tex.get_image())
	var default_texture: Texture2D = ImageTexture.create_from_image(image)
	thumb_cache[icon_uid] = default_texture
	return default_texture


func _get_video_thumb(file: FileData) -> Image:
	var image: Image = null
	var video: Video = Video.new()
	if video.open(file.path) == OK:
		var frame_count: int = video.get_frame_count()
		var framerate: float = video.get_framerate()
		image = video.generate_thumbnail_at_frame(0)
		if (not image or image.is_empty()) and frame_count > 1:
			image = video.generate_thumbnail_at_frame(mini(1, frame_count - 1))
		if (not image or image.is_empty()) and frame_count > 2:
			image = video.generate_thumbnail_at_frame(int(frame_count * 0.5))

		if image and not image.is_empty() and frame_count > 1:
			var is_black: bool = true
			var sample_img: Image = image.duplicate()
			sample_img.resize(16, 16, Image.INTERPOLATE_NEAREST)
			for y: int in 16:
				for x: int in 16:
					if sample_img.get_pixel(x, y).get_luminance() > 0.05:
						is_black = false
						break
			if is_black:
				var fallback_frame: int = clampi(int(framerate * 5.0), 1, frame_count - 1)
				if framerate <= 0.0 or int(framerate * 5.0) >= frame_count:
					fallback_frame = maxi(1, int(frame_count * 0.5))
				var fallback_image: Image = video.generate_thumbnail_at_frame(fallback_frame)
				if fallback_image and not fallback_image.is_empty():
					image = fallback_image
		video.close()
	return image


## This function is for generating thumbnails, should only be called from the
## _process function and in a thread through Threader.
## NOTE: Scene files only use a placeholder for now!
func _generate_thumb(file: FileData, try: int = 0) -> void:
	var image: Image
	match file.type:
		Type.IMAGE: image = Image.load_from_file(file.path)
		Type.AUDIO: image = FileLogic.generate_audio_thumb(file)
		Type.VIDEO: image = _get_video_thumb(file)
		Type.SCENE: image = (load(Library.THUMB_DEFAULT_SCENE) as Texture2D).get_image()

	if not image:
		if try < 2:
			_generate_thumb.call_deferred(file, try + 1)
	else: # Resizing the image with correct aspect ratio for non-audio thumbs.
		if file.type != Type.AUDIO:
			image = scale_thumbnail(image)
		if image.save_webp(folder_files.path_join(FILE_NAME % file.id), true, 0.6):
			return _error("Something went wrong saving thumb!")

	if not image or image.is_empty():
		Threader.mutex.lock()
		_failed_thumbs[file.path] = true
		Threader.mutex.unlock()
		return

	Threader.mutex.lock()
	_failed_thumbs.erase(file.path)
	data[file.path] = file.id
	_save_data()
	Threader.mutex.unlock()


func _on_audio_wave_generated(file: FileData) -> void:
	if file.type == Type.AUDIO:
		# Remove the potentially flat/empty cached thumbnail data.
		Threader.mutex.lock()
		_failed_thumbs.erase(file.path)
		if data.has(file.path):
			thumb_cache.erase(folder_files.path_join(FILE_NAME % data[file.path]))
			if not data.erase(file.path):
				_error("Couldn't erase '%s' from data!" % file.path)
			_save_data()
		Threader.mutex.unlock()

		# Queue this file for immediate thumbnail regeneration.
		if not thumbs_todo.has(file):
			thumbs_todo.insert(0, file)


func scale_thumbnail(image: Image) -> Image:
	if image and not image.is_empty():
		var image_scale: float = min(107 / float(image.get_width()), 60 / float(image.get_height()))
		image.resize(
				int(image.get_width() * image_scale),
				int(image.get_height() * image_scale),
				Image.INTERPOLATE_BILINEAR)

		var border_extra: int = int(float(107 - image.get_width()) / 2.0)
		if border_extra != 0:
			image.flip_x()
			image.crop(image.get_width() + border_extra, 60)
			image.flip_x()
			image.crop(107, 60)
		return image
	return null


func get_clip_preview_sheet(file: FileData, sheet_index: int) -> Texture2D:
	if not file or file.type != Type.VIDEO or file.path.begins_with("temp://"):
		return null

	var sheet_path: String = folder_clip_previews.path_join("%s_%d.webp" % [file.path.md5_text(), sheet_index])
	if clip_preview_cache.has(sheet_path):
		return clip_preview_cache[sheet_path]

	if FileAccess.file_exists(sheet_path):
		var image: Image = Image.load_from_file(ProjectSettings.globalize_path(sheet_path))
		if image and not image.is_empty() and image.get_height() == CLIP_PREVIEW_SHEET_HEIGHT:
			var sheet_texture: Texture2D = ImageTexture.create_from_image(image)
			clip_preview_cache[sheet_path] = sheet_texture
			return sheet_texture

	if FileAccess.file_exists(file.path):
		var preview_job: Array = [file, sheet_index]
		if preview_job not in clip_previews_todo and preview_job != _current_preview_job:
			clip_previews_todo.append(preview_job)
	return null


func clear_clip_previews() -> void:
	clip_previews_todo.clear()
	clip_preview_cache.clear()


func _generate_clip_preview_sheet(video_path: String, sheet_index: int) -> void:
	var video_thumbnailer: VideoThumbnailer = VideoThumbnailer.new()
	var err: int = video_thumbnailer.generate_thumb_sheets(video_path, folder_clip_previews, sheet_index)
	if err and err != ERR_SKIP:
		_error("Failed to generate clip preview sheet %d for '%s' (err: %d)!" % [sheet_index, video_path, err])


func _on_clip_preview_sheet_done(file: FileData, sheet_index: int) -> void:
	_preview_generating = false
	_current_preview_job = []
	if not FileLogic.has(file.id):
		return

	var sheet_path: String = folder_clip_previews.path_join("%s_%d.webp" % [file.path.md5_text(), sheet_index])
	if not FileAccess.file_exists(sheet_path):
		clip_preview_cache[sheet_path] = null
	clip_preview_sheets_generated.emit(file)


func _on_file_reloaded(file: FileData) -> void:
	Threader.mutex.lock()
	_failed_thumbs.erase(file.path)
	if data.has(file.path):
		var thumb_path: String = folder_files.path_join(FILE_NAME % data[file.path])
		thumb_cache.erase(thumb_path)
		if FileAccess.file_exists(thumb_path):
			DirAccess.remove_absolute(thumb_path)
		if not data.erase(file.path):
			_error("Couldn't erase '%s' from data!" % file.path)
		_save_data()
	Threader.mutex.unlock()

	if not thumbs_todo.has(file):
		thumbs_todo.insert(0, file)

	if file.type == Type.VIDEO:
		var prefix: String = file.path.md5_text() + "_"
		for cached_path: String in clip_preview_cache.keys():
			if cached_path.get_file().begins_with(prefix):
				clip_preview_cache.erase(cached_path)
		for file_name: String in DirAccess.get_files_at(folder_clip_previews):
			if file_name.begins_with(prefix):
				DirAccess.remove_absolute(folder_clip_previews.path_join(file_name))



#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
