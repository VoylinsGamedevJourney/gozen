class_name VideoDecodeScheduler
extends RefCounted


var _active_tasks: Dictionary[int, int]
var _clip_instances: Dictionary[int, int]



func _init(shared_active_tasks: Dictionary[int, int], shared_clip_instances: Dictionary[int, int]) -> void:
	_active_tasks = shared_active_tasks
	_clip_instances = shared_clip_instances


func get_instance_for_clip(clip_data: ClipData) -> int:
	if _clip_instances.has(clip_data.id):
		return _clip_instances[clip_data.id]

	var used_indices: Array[int] = []
	for other_clip_id: int in _clip_instances:
		var other_clip: ClipData = ClipLogic.get_data(other_clip_id)
		if not other_clip or other_clip.file != clip_data.file:
			continue

		if other_clip.end == clip_data.start and is_equal_approx(other_clip.speed, clip_data.speed):
			if other_clip.begin + int(other_clip.duration * other_clip.speed) == clip_data.begin:
				var shared_index: int = _clip_instances[other_clip_id]
				_clip_instances[clip_data.id] = shared_index
				return shared_index

		var clip_source_frames: int = int(clip_data.duration * clip_data.speed)
		if clip_data.end == other_clip.start and clip_data.begin + clip_source_frames == other_clip.begin:
			if is_equal_approx(other_clip.speed, clip_data.speed):
				var shared_index: int = _clip_instances[other_clip_id]
				_clip_instances[clip_data.id] = shared_index
				return shared_index
		used_indices.append(_clip_instances[other_clip_id])
	var instance_index: int = 0
	while instance_index in used_indices:
		instance_index += 1
	_clip_instances[clip_data.id] = instance_index
	return instance_index


func cleanup_unused_instances(current_frame_nr: int, lookahead_seconds: float) -> void:
	var needed_clip_ids: Array[int] = []
	var lookahead_frames: int = int(Project.data.framerate * lookahead_seconds)
	for track_index: int in TrackLogic.tracks.size():
		var current_clip: ClipData = TrackLogic.get_clip_at_overlap(track_index, current_frame_nr)
		if current_clip:
			needed_clip_ids.append(current_clip.id)

		var upcoming_clips: Array[ClipData] = TrackLogic.get_clips_in_range(
				track_index, current_frame_nr, current_frame_nr + lookahead_frames)
		for upcoming_clip: ClipData in upcoming_clips:
			if upcoming_clip.id not in needed_clip_ids:
				needed_clip_ids.append(upcoming_clip.id)
	for existing_clip_id: int in _clip_instances.keys():
		if existing_clip_id not in needed_clip_ids and not _clip_instances.erase(existing_clip_id):
			_error("Couldn't erase '%s' from clip_instances!" % existing_clip_id)


func prefetch_upcoming_clips(current_frame_nr: int, lookahead_seconds: float, loaded_clips: Array[ClipData], clips_index: Array[int]) -> void:
	var lookahead_frames: int = int(Project.data.framerate * lookahead_seconds)
	for track_index: int in TrackLogic.tracks.size():
		var current_clip: ClipData = TrackLogic.get_clip_at_overlap(track_index, current_frame_nr)
		var upcoming_clips: Array[ClipData] = TrackLogic.get_clips_in_range(
				track_index, current_frame_nr + 1, current_frame_nr + lookahead_frames)

		for upcoming_clip: ClipData in upcoming_clips:
			_check_upcoming_clips(upcoming_clip, current_clip, loaded_clips, clips_index)


func _check_upcoming_clips(upcoming_clip: ClipData, current_clip: ClipData, loaded_clips: Array[ClipData], clips_index: Array[int]) -> void:
	if upcoming_clip == current_clip or upcoming_clip.type != Type.VIDEO:
		return

	var index: int = get_instance_for_clip(upcoming_clip)
	for loaded_track_index: int in loaded_clips.size():
		var playing_clip: ClipData = loaded_clips[loaded_track_index]
		if playing_clip and playing_clip.file == upcoming_clip.file and clips_index[loaded_track_index] == index:
			return

	var file_data: FileData = FileLogic.get_data(upcoming_clip.file)
	var video_reader: Video = FileLogic.get_video_reader(file_data, index) if file_data else null
	if not video_reader:
		return

	var video_id: int = video_reader.get_instance_id()
	if _active_tasks.has(video_id):
		return

	var target_frame_nr: int = calc_video_target_frame(file_data, video_reader, upcoming_clip.begin)
	if video_reader.get_current_frame() != target_frame_nr:
		_active_tasks[video_id] = WorkerThreadPool.add_task(video_reader.seek_frame.bind(target_frame_nr))


func poll_completed_tasks() -> void:
	var completed_video_ids: Array[int] = []
	for video_id: int in _active_tasks:
		var task_id: int = _active_tasks[video_id]
		if WorkerThreadPool.is_task_completed(task_id):
			if WorkerThreadPool.wait_for_task_completion(task_id):
				_error("Something went wrong waiting for task completion!")
			completed_video_ids.append(video_id)

	for video_id: int in completed_video_ids:
		if not _active_tasks.erase(video_id):
			_error("Couldn't erase '%s' from active_tasks!" % video_id)


func has_active_tasks(video_instance_ids: Array[int]) -> bool:
	for video_id: int in video_instance_ids:
		if _active_tasks.has(video_id):
			return true
	return false


func wait_for_video_task(video_id: int) -> void:
	if not _active_tasks.has(video_id):
		return

	var task_id: int = _active_tasks[video_id]
	if WorkerThreadPool.wait_for_task_completion(task_id):
		_error("Something went wrong waiting for task completion!")
	if not _active_tasks.erase(video_id):
		_error("Couldn't erase '%s' from active_tasks!" % video_id)


func wait_for_tasks(video_instance_ids: Array[int]) -> void:
	if video_instance_ids.is_empty():
		return

	for video_id: int in video_instance_ids:
		wait_for_video_task(video_id)
	video_instance_ids.clear()


func wait_all_tasks() -> void:
	for video_id: int in _active_tasks.keys():
		wait_for_video_task(video_id)


func calc_video_target_frame(file_data: FileData, video_reader: Video, relative_frame: int) -> int:
	var target_frame_nr: int = roundi((float(relative_frame) / Project.data.framerate) * video_reader.get_framerate())
	if file_data.path.to_lower().ends_with(".gif"):
		var frame_count: int = maxi(1, video_reader.get_frame_count())
		target_frame_nr = target_frame_nr % frame_count
		if target_frame_nr < 0:
			target_frame_nr += frame_count
	else:
		target_frame_nr = clampi(target_frame_nr, 0, maxi(0, video_reader.get_frame_count() - 1))
	return target_frame_nr


func collect_video_decode_requests(loaded_clips: Array[ClipData], clips_instance_index: Array[int], current_frame_nr: int, shared_video_ids: Dictionary = {}) -> Array[Dictionary]:
	var decode_requests: Array[Dictionary] = []
	var seen_targets: Dictionary = {} ## { video_id: target_frame_nr }
	for track_index: int in loaded_clips.size():
		if not TrackLogic.tracks[track_index].is_visible:
			continue
		var clip_data: ClipData = loaded_clips[track_index]
		if not clip_data or clip_data.type != Type.VIDEO or not clip_data.effects.is_showing:
			continue
		var file_data: FileData = FileLogic.get_data(clip_data.file)
		if not file_data:
			continue
		var video_reader: Video = FileLogic.get_video_reader(file_data, clips_instance_index[track_index])
		if not video_reader:
			continue

		var video_id: int = video_reader.get_instance_id()
		var clip_frame: int = current_frame_nr - clip_data.start
		var relative_frame: int = int(clip_frame * clip_data.speed) + clip_data.begin
		var target_frame_nr: int = calc_video_target_frame(file_data, video_reader, relative_frame)
		if seen_targets.has(video_id):
			if (seen_targets[video_id]) != target_frame_nr:
				shared_video_ids[video_id] = true
			continue

		seen_targets[video_id] = target_frame_nr
		wait_for_video_task(video_id)
		if video_reader.get_current_frame() == target_frame_nr:
			continue
		decode_requests.append({ "video": video_reader, "target": target_frame_nr })
	return decode_requests


func start_scrub_tasks(decode_requests: Array[Dictionary], use_fast_seek: bool, scrub_video_ids: Array[int]) -> void:
	for decode_request: Dictionary in decode_requests:
		var video_reader: Video = decode_request["video"] as Video
		var video_id: int = video_reader.get_instance_id()
		var target_frame_nr: int = decode_request["target"]
		var seek_call: Callable = video_reader.seek_frame_fast.bind(target_frame_nr) if use_fast_seek else video_reader.seek_frame.bind(target_frame_nr)
		_active_tasks[video_id] = WorkerThreadPool.add_task(seek_call)
		scrub_video_ids.append(video_id)


func decode_loaded_videos_parallel(loaded_clips: Array[ClipData], clips_instance_index: Array[int], current_frame_nr: int) -> Dictionary:
	var shared_video_ids: Dictionary = {}
	var decode_requests: Array[Dictionary] = collect_video_decode_requests(
			loaded_clips, clips_instance_index, current_frame_nr, shared_video_ids)
	if not shared_video_ids.is_empty():
		var filtered_requests: Array[Dictionary] = []
		for decode_request: Dictionary in decode_requests:
			var video_reader: Video = decode_request["video"] as Video
			if not shared_video_ids.has(video_reader.get_instance_id()):
				filtered_requests.append(decode_request)
		decode_requests = filtered_requests

	if decode_requests.is_empty():
		return shared_video_ids
	elif decode_requests.size() == 1:
		if not (decode_requests[0]["video"] as Video).seek_frame(decode_requests[0]["target"] as int):
			_error("Error occured when seeking video relative_frame!")
		return shared_video_ids

	var seek_failed: Array[bool] = []
	var task_ids: Array[int] = []
	seek_failed.resize(decode_requests.size())
	for request_index: int in decode_requests.size():
		var video_reader: Video = decode_requests[request_index]["video"] as Video
		var target_frame_nr: int = decode_requests[request_index]["target"]
		task_ids.append(WorkerThreadPool.add_task(func() -> void:
				seek_failed[request_index] = not video_reader.seek_frame(target_frame_nr)))

	for task_id: int in task_ids:
		if WorkerThreadPool.wait_for_task_completion(task_id):
			_error("Something went wrong waiting for parallel video seek task!")
	if seek_failed.has(true):
		_error("Error occured when seeking video relative_frame!")
	return shared_video_ids


func load_video_frame(clip_data: ClipData, relative_frame: int, instance_index: int = 0) -> void:
	if not clip_data or clip_data.type != Type.VIDEO:
		return

	var file_data: FileData = FileLogic.get_data(clip_data.file)
	var video_reader: Video = FileLogic.get_video_reader(file_data, instance_index)
	if not video_reader:
		return

	var video_id: int = video_reader.get_instance_id()
	var target_frame_nr: int = calc_video_target_frame(file_data, video_reader, relative_frame)
	wait_for_video_task(video_id)
	if video_reader.get_current_frame() != target_frame_nr and not video_reader.seek_frame(target_frame_nr):
		_error("Error occured when seeking video relative_frame!")


#--- Print logic ---

func _error(...args: Array) -> void: push_error(Format.ERROR % ["VideoDecodeScheduler", " ".join(args)])
