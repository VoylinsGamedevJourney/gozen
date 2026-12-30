extends Node


signal video_loaded(file: FileData)


const MAX_CONCURRENT_VIDEO_LOADS: int = 4


var video_pools: Dictionary[int, Array] = {} ## { file_id: [Video] }
var active_tasks: Dictionary[int, int] = {} ## { video_instance_id: task_id }


var _mutex: Mutex = Mutex.new()
var _video_load_queue: Array[FileData] = []
var _active_video_loads: int = 0



func _ready() -> void:
	Settings.on_video_cache_size_changed.connect(_update_video_cache_size)
	Settings.on_video_smart_seek_threshold.connect(_update_video_smart_seek_threshold)


func queue_video_load(file_data: FileData) -> void:
	_mutex.lock()
	var already_queued: bool = _video_load_queue.has(file_data)
	if not already_queued:
		_video_load_queue.append(file_data)
	_mutex.unlock()
	if not already_queued:
		_process_video_load_queue()


func is_loading_video(file_data: FileData) -> bool:
	_mutex.lock()
	var is_queued: bool = _video_load_queue.has(file_data)
	_mutex.unlock()
	return is_queued


func has_active_loads() -> bool:
	return _active_video_loads > 0


func get_all_video_files() -> Array[FileData]:
	var video_files: Array[FileData] = []
	for file_data: FileData in Files.files.values():
		if file_data.type == Type.VIDEO:
			video_files.append(file_data)
	return video_files


func set_proxy_path(file_data: FileData, proxy_path: String) -> void:
	file_data.proxy_path = proxy_path
	Project.unsaved_changes = true


func reload_videos() -> void:
	for file_data: FileData in get_all_video_files():
		if not FileAccess.file_exists(file_data.path):
			Files.load_data(file_data)
		else:
			queue_video_load(file_data)


func get_video_reader(file_data: FileData, instance_index: int) -> Video:
	if file_data == null or Files.is_missing(file_data.id):
		return null
	elif (not file_data.path.begins_with("temp://") and not FileAccess.file_exists(file_data.path)):
		return null

	if instance_index == 0:
		return Files.get_media_data(file_data.id) as Video

	_mutex.lock()
	if not video_pools.has(file_data.id):
		video_pools[file_data.id] = []

	var pool: Array = video_pools[file_data.id]
	var pool_index: int = instance_index - 1
	if pool_index < pool.size():
		var cached_video: Video = pool[pool_index] as Video
		_mutex.unlock()
		return cached_video
	_mutex.unlock()

	var new_video: Video = Video.new()
	if Settings.get_use_proxies() and not file_data.proxy_path.is_empty() and FileAccess.file_exists(file_data.proxy_path):
		if new_video.open(file_data.proxy_path):
			_error("Failed to create pool instance for '%s'!" % file_data.proxy_path)
			return Files.get_media_data(file_data.id) as Video

	if not new_video.is_open() and new_video.open(file_data.path):
		_error("Failed to create pool instance for '%s'!" % file_data.path)
		return Files.get_media_data(file_data.id) as Video

	new_video.set_cache_size(ceili(Settings.get_video_cache_size() / 2.0))
	new_video.set_smart_seek_threshold(Settings.get_video_smart_seek_threshold())

	_mutex.lock()
	if video_pools.has(file_data.id):
		video_pools[file_data.id].append(new_video)
	_mutex.unlock()
	return new_video


func cleanup_file(file_id: int, old_video: Variant = null) -> void:
	_mutex.lock()
	var old_pool: Array = video_pools.get(file_id, [])
	video_pools.erase(file_id)
	for queue_index: int in range(_video_load_queue.size() - 1, -1, -1):
		if _video_load_queue[queue_index].id == file_id:
			_video_load_queue.remove_at(queue_index)
	_mutex.unlock()
	if old_video is Video or not old_pool.is_empty():
		_close_old_videos.call_deferred(old_video, old_pool)


func clear_all() -> void:
	_mutex.lock()
	video_pools.clear()
	_video_load_queue.clear()
	_mutex.unlock()


func _process_video_load_queue() -> void:
	while _active_video_loads < MAX_CONCURRENT_VIDEO_LOADS:
		_mutex.lock()
		if _video_load_queue.is_empty():
			_mutex.unlock()
			return
		var file_data: FileData = _video_load_queue.pop_front()
		_mutex.unlock()

		_active_video_loads += 1
		Threader.add_task(_load_video.bind(file_data), _on_video_loaded_from_queue.bind(file_data))


func _load_video(file_data: FileData) -> void:
	var loaded_video: Video = Video.new()
	var path_to_load: String = file_data.path

	if file_data.proxy_path.is_empty():
		var existing_proxy: String = ProxyHandler.find_existing_proxy(file_data.path)
		if not existing_proxy.is_empty():
			file_data.proxy_path = existing_proxy

	var is_proxy_loaded: bool = false
	if Settings.get_use_proxies() and not file_data.proxy_path.is_empty():
		if FileAccess.file_exists(file_data.proxy_path) and loaded_video.open(file_data.proxy_path) == OK:
			is_proxy_loaded = true
		else:
			_error("Couldn't open proxy video at path '%s'!" % file_data.proxy_path)

	if not is_proxy_loaded and loaded_video.open(path_to_load):
		var failed_old_video: Variant = Files.set_media_data(file_data.id, null)
		cleanup_file(file_data.id, failed_old_video)
		return _error("Couldn't open video at path '%s'!" % file_data.path)

	loaded_video.set_smart_seek_threshold(Settings.get_video_smart_seek_threshold())
	loaded_video.set_cache_size(Settings.get_video_cache_size())

	var old_video: Variant = Files.set_media_data(file_data.id, loaded_video)
	cleanup_file(file_data.id, old_video)

	var audio_source: Video = loaded_video
	var close_audio_source: bool = false
	if is_proxy_loaded:
		audio_source = Video.new()
		if audio_source.open(file_data.path) == OK:
			close_audio_source = true
		else:
			audio_source = null

	if audio_source:
		file_data.audio_streams.assign(audio_source.get_streams(1))
		if audio_source.get_audio() != null:
			if not AudioHandler.has_waves_for_streams(file_data):
				AudioHandler.request_wave_generation(file_data)
			else:
				AudioHandler.notify_wave_ready_deferred(file_data)
		else:
			AudioHandler.set_wave_stream(file_data.id, -1, {
					1: PackedFloat32Array(),
					4: PackedFloat32Array(),
					16: PackedFloat32Array()})
			AudioHandler.notify_wave_ready_deferred(file_data)

		if close_audio_source:
			audio_source.close()
	else:
		AudioHandler.set_wave_stream(file_data.id, -1, {
				1: PackedFloat32Array(),
				4: PackedFloat32Array(),
				16: PackedFloat32Array()})
		AudioHandler.notify_wave_ready_deferred(file_data)
	FFmpeg.free_memory()


func _on_video_loaded_from_queue(file_data: FileData) -> void:
	video_loaded.emit(file_data)
	_active_video_loads -= 1
	_process_video_load_queue()
	if Settings.get_auto_generate_proxies() and not RenderManager.is_encoding:
		if Files.has(file_data.id) and Files.get_media_data(file_data.id) != null:
			if file_data.proxy_path.is_empty() or not FileAccess.file_exists(file_data.proxy_path):
				ProxyHandler.request_generation(file_data)


func _wait_for_video_task(video_reader: Video) -> void:
	var video_id: int = video_reader.get_instance_id()
	if EditorCore.active_tasks.has(video_id):
		if WorkerThreadPool.wait_for_task_completion(EditorCore.active_tasks[video_id] as int):
			_error("Something went wrong waiting for task completion!")
		EditorCore.active_tasks.erase(video_id)


func _close_old_videos(old_video: Variant, old_pool: Array) -> void:
	for video_item: Variant in old_pool + [old_video]:
		if video_item is Video:
			_wait_for_video_task(video_item as Video)
	for pool_video: Video in old_pool:
		pool_video.close()


func _get_loaded_videos() -> Array[Video]:
	var loaded_videos: Array[Video] = []
	for file_data: FileData in get_all_video_files():
		var primary_video: Variant = Files.get_media_data(file_data.id)
		if primary_video is Video:
			loaded_videos.append(primary_video as Video)
			_mutex.lock()
			if video_pools.has(file_data.id):
				for pool_video: Video in video_pools[file_data.id]:
					loaded_videos.append(pool_video)
			_mutex.unlock()
	return loaded_videos


func _update_video_cache_size(cache_size: int) -> void:
	for video_reader: Video in _get_loaded_videos():
		_wait_for_video_task(video_reader)
		video_reader.set_cache_size(cache_size)


func _update_video_smart_seek_threshold(threshold: int) -> void:
	for video_reader: Video in _get_loaded_videos():
		_wait_for_video_task(video_reader)
		video_reader.set_smart_seek_threshold(threshold)


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
