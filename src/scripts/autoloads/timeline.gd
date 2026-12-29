extends Node


signal draw_requested
signal state_changed(new_state: State)
signal zoom_changed(new_zoom: float)
signal scroll_changed(new_zoom: float)


enum State {
	SELECT, SPLIT, SCRUBBING, MOVING, DROPPING,
	RESIZING, SPEEDING, FADING, BOX_SELECTING }


var current_state: State = State.SELECT: set = set_state
var zoom: float = 1.0: set = set_zoom
var scroll_x: float: set = set_scroll_x
var scroll_y: float: set = set_scroll_y

var track_height: float = 34.0 ## Default minimum is 34.
var track_total_size: float = track_height + 1 # 1 == track line

var draggable: Draggable = null
var drop_valid: bool = false

var hovered_clip: ClipData = null
var resize_target: ResizeTarget = null
var fade_target: FadeTarget = null

var box_select_start: Vector2
var box_select_end: Vector2

var snap_enabled: bool = true
var group_enabled: bool = true

var is_mouse_over: bool = false
var mouse_track: int = 0
var mouse_frame: int = 0



func _ready() -> void:
	InputManager.switch_timeline_mode_select.connect(set_state.bind(State.SELECT))
	InputManager.switch_timeline_mode_split.connect(set_state.bind(State.SPLIT))


#--- Setters ---

func set_state(val: State) -> void:
	if current_state != val:
		current_state = val
		state_changed.emit(current_state)


func set_zoom(value: float) -> void:
	if zoom != value:
		zoom = value
		zoom_changed.emit(zoom)


func set_scroll_x(value: float) -> void:
	if scroll_x != value:
		scroll_x = value
		scroll_changed.emit(Vector2(scroll_x, scroll_y))


func set_scroll_y(value: float) -> void:
	if scroll_y != value:
		scroll_y = value
		scroll_changed.emit(Vector2(scroll_x, scroll_y))


#--- Logic ---

func find_snap_offset(edges: Array[int], threshold: int, ignores: Array[int] = []) -> int:
	if snap_enabled:
		var snap_points: Array[int] = [EditorCore.frame_nr]
		for marker: MarkerData in MarkerLogic.markers:
			snap_points.append(marker.frame_nr)
		for track_data: TrackLogic.TrackClips in TrackLogic.track_clips:
			for clip: ClipData in track_data.clips:
				if clip.id not in ignores:
					snap_points.append(clip.start)
					snap_points.append(clip.end)
		var best_delta: int = 0
		var min_distance: int = threshold + 1
		for edge: int in edges:
			for snap_point: int in snap_points:
				var distance: int = abs(snap_point - edge)
				if distance < min_distance:
					min_distance = distance
					best_delta = snap_point - edge
		if min_distance <= threshold:
			return best_delta
	return 0


func find_fade_snap_offset(target_frame: int, threshold: int, current_clip: ClipData, is_visual: bool, ignore_self_fades: bool = false) -> int:
	if not snap_enabled:
		return 0

	var snap_points: Array[int] = [EditorCore.frame_nr]
	for marker: MarkerData in MarkerLogic.markers:
		snap_points.append(marker.frame_nr)

	for track_data: TrackLogic.TrackClips in TrackLogic.track_clips:
		for clip: ClipData in track_data.clips:
			if ignore_self_fades and clip == current_clip:
				continue
			_find_fade_snap_offset(clip, current_clip, is_visual, snap_points)
	var best_delta: int = 0
	var min_distance: int = threshold + 1
	for snap_point: int in snap_points:
		var distance: int = abs(snap_point - target_frame)
		if distance < min_distance:
			min_distance = distance
			best_delta = snap_point - target_frame
	if min_distance <= threshold:
		return best_delta
	return 0


func _find_fade_snap_offset(clip: ClipData, current_clip: ClipData, is_visual: bool, snap_points: Array[int]) -> void:
	if clip == current_clip:
		if not is_visual and (clip.type & Type.GROUP_VISUAL):
			if clip.effects.fade_visual.x > 0:
				snap_points.append(clip.start + clip.effects.fade_visual.x)
			if clip.effects.fade_visual.y > 0:
				snap_points.append(clip.end - clip.effects.fade_visual.y)
		elif is_visual and (clip.type & Type.GROUP_AUDIO):
			if clip.effects.fade_audio.x > 0:
				snap_points.append(clip.start + clip.effects.fade_audio.x)
			if clip.effects.fade_audio.y > 0:
				snap_points.append(clip.end - clip.effects.fade_audio.y)
	else:
		snap_points.append(clip.start)
		snap_points.append(clip.end)
		if clip.type & Type.GROUP_VISUAL:
			if clip.effects.fade_visual.x > 0:
				snap_points.append(clip.start + clip.effects.fade_visual.x)
			if clip.effects.fade_visual.y > 0:
				snap_points.append(clip.end - clip.effects.fade_visual.y)
		if clip.type & Type.GROUP_AUDIO:
			if clip.effects.fade_audio.x > 0:
				snap_points.append(clip.start + clip.effects.fade_audio.x)
			if clip.effects.fade_audio.y > 0:
				snap_points.append(clip.end - clip.effects.fade_audio.y)


func can_drop_new_clips(track: int, frame: int, safe_zone: int, split_audio: bool = false, split_extra_audio: bool = false) -> bool:
	draggable.track_offset = track
	var preview_files: Array[FileData] = draggable.get_preview_files()
	if preview_files.is_empty():
		return false

	if draggable.is_library:
		for file: FileData in preview_files:
			if not file.path.begins_with("temp://") and not FileAccess.file_exists(file.path):
				return false

	var max_track_needed: int = track
	if split_audio or split_extra_audio:
		for file: FileData in preview_files:
			if file.type == Type.VIDEO and file.audio_streams.size() > 0:
				var added_tracks: int = file.audio_streams.size()
				if split_extra_audio:
					added_tracks -= 1
				max_track_needed = maxi(max_track_needed, track + added_tracks)

	var target_frame: int = frame - draggable.mouse_offset
	var target_end: int = target_frame + draggable.duration
	var snap_delta: int = find_snap_offset([target_frame, target_end], maxi(1, int(10.0 / zoom)))
	target_frame += snap_delta
	target_end += snap_delta

	if target_frame < 0:
		target_end += abs(target_frame)
		target_frame = 0

	if track < TrackLogic.tracks.size() and TrackLogic.tracks[draggable.track_offset].is_locked:
		draggable.frame_offset = target_frame
		return false

	var clip_at_pos: ClipData = TrackLogic.get_clip_at_overlap(draggable.track_offset, target_frame) if track < TrackLogic.tracks.size() else null
	var clip_at_end: ClipData = TrackLogic.get_clip_at_overlap(draggable.track_offset, target_end) if track < TrackLogic.tracks.size() else null
	var free_region: Vector2i

	var found_offset: bool = false
	if not clip_at_pos:
		free_region = TrackLogic.get_free_region(draggable.track_offset, target_frame) if track < TrackLogic.tracks.size() else Vector2i(0, Utils.INT_32_MAX)

		if free_region.y > target_end:
			draggable.frame_offset = target_frame
			found_offset = true # Space fully available from target_frame to target_end.
		elif free_region.y - free_region.x >= draggable.duration:
			var distance_necessary: int = target_end - free_region.y
			if distance_necessary <= safe_zone and target_frame - free_region.x >= distance_necessary:
				draggable.frame_offset = target_frame - distance_necessary
				found_offset = true
	elif not clip_at_end:
		free_region = TrackLogic.get_free_region(draggable.track_offset, target_end) if track < TrackLogic.tracks.size() else Vector2i(0, Utils.INT_32_MAX)
		if free_region.y - free_region.x >= draggable.duration:
			var distance_necessary: int = target_frame - free_region.x
			if distance_necessary <= safe_zone and target_end - free_region.y <= distance_necessary:
				draggable.frame_offset = target_frame - distance_necessary
				found_offset = true

	if not found_offset:
		draggable.frame_offset = target_frame
		return false # Not possible to find space.

	if split_audio or split_extra_audio:
		for check_track: int in range(track + 1, max_track_needed + 1):
			if check_track < TrackLogic.tracks.size():
				if TrackLogic.tracks[check_track].is_locked:
					return false
				var track_free_region: Vector2i = TrackLogic.get_free_region(check_track, draggable.frame_offset)
				var clip_at_start: ClipData = TrackLogic.get_clip_at_overlap(check_track, draggable.frame_offset)
				var clip_at_track_end: ClipData = TrackLogic.get_clip_at_overlap(check_track, draggable.frame_offset + draggable.duration - 1)
				if clip_at_start or clip_at_track_end:
					return false
				if track_free_region.y < draggable.frame_offset + draggable.duration:
					return false
	return true


func can_move_clips(track: int, frame: int, safe_zone: int) -> bool:
	var anchor_clip: ClipData = ClipLogic.get_data(draggable.ids[0])
	var target_start: int = frame - draggable.mouse_offset
	var track_difference: int = track - anchor_clip.track
	var frame_difference: int = target_start - anchor_clip.start
	var ignore_ids: Array[int] = []
	ignore_ids.assign(draggable.ids)

	var edges: Array[int] = []
	var minimum_clip_start: int = Utils.INT_32_MAX
	for clip_id: int in draggable.ids:
		var clip: ClipData = ClipLogic.get_data(clip_id)
		edges.append(clip.start + frame_difference)
		edges.append(clip.end + frame_difference)
		minimum_clip_start = mini(minimum_clip_start, clip.start)
	var snap_delta: int = find_snap_offset(edges, maxi(1, int(10.0 / zoom)), ignore_ids)
	frame_difference += snap_delta
	var fallback_frame_difference: int = maxi(frame_difference, -minimum_clip_start)

	var candidates: Array[int] = [frame_difference]
	for clip_id: int in draggable.ids:
		var clip: ClipData = ClipLogic.get_data(clip_id)
		var new_track: int = clip.track + track_difference
		if new_track < 0 or new_track >= TrackLogic.tracks.size() or TrackLogic.tracks[new_track].is_locked:
			draggable.track_offset = track_difference
			draggable.frame_offset = fallback_frame_difference
			return false

		candidates.append(0 - clip.start)
		for other: ClipData in TrackLogic.track_clips[new_track].clips:
			if other.id in ignore_ids:
				continue
			candidates.append(other.start - clip.end)
			candidates.append(other.end - clip.start)

	var best_frame_difference: int = frame_difference
	var best_distance: int = Utils.INT_32_MAX
	var valid_found: bool = false
	for difference: int in candidates:
		var distance: int = abs(difference - frame_difference)
		if distance <= safe_zone and distance < best_distance:
			var is_valid: bool = true
			for clip_id: int in draggable.ids:
				var clip: ClipData = ClipLogic.get_data(clip_id)
				var new_track: int = clip.track + track_difference
				var new_start: int = clip.start + difference
				var new_end: int = clip.end + difference
				if new_start < 0:
					is_valid = false
					break
				for other: ClipData in TrackLogic.track_clips[new_track].clips:
					if other.id in ignore_ids:
						continue
					if new_start < other.end and new_end > other.start:
						is_valid = false
						break
				if not is_valid:
					break
			if is_valid:
				best_distance = distance
				best_frame_difference = difference
				valid_found = true
	if not valid_found:
		draggable.track_offset = track_difference
		draggable.frame_offset = fallback_frame_difference
		return false
	draggable.track_offset = track_difference
	draggable.frame_offset = best_frame_difference
	return true


func focus_on_playhead() -> void:
	var scroll_container: ScrollContainer = get_tree().root.find_child("TimelineScroll", true, false)
	if scroll_container:
		var playhead_x: float = EditorCore.frame_nr * zoom
		var new_scroll: float = playhead_x - (scroll_container.size.x / 2.0)
		scroll_x = maxi(0, int(new_scroll))


func zoom_to_fit() -> void:
	var scroll_container: ScrollContainer = get_tree().root.find_child("TimelineScroll", true, false)
	if scroll_container and Project.data.timeline_end > 0:
		var panel_width: float = scroll_container.size.x
		var new_zoom: float = panel_width / float(Project.data.timeline_end + (Project.data.framerate * 2.0))
		zoom = clampf(new_zoom, 0.001, 200.0)
		scroll_x = 0


func split_clip_at(clip: ClipData, frame_pos: int = EditorCore.frame_nr) -> void:
	var clips_to_split: Array[ClipData] = []
	if clip in ClipLogic.active_clips:
		clips_to_split = ClipLogic.active_clips
	else:
		clips_to_split = ClipLogic.get_clips_to_select(clip)

	var requests: Array[RequestClipSplit] = []
	for clip_data: ClipData in clips_to_split:
		if TrackLogic.tracks[clip_data.track].is_locked: continue
		elif clip_data.start < frame_pos and clip_data.end > frame_pos:
			var request: RequestClipSplit = RequestClipSplit.new()
			request.clip = clip_data
			request.frame = frame_pos - clip_data.start
			requests.append(request)

	if not requests.is_empty():
		var new_clips: Array[ClipData] = ClipLogic.split(requests)
		if new_clips.size() > 0 and clip in ClipLogic.active_clips:
			ClipLogic.active_clips = new_clips
			ClipLogic.selected.emit(ClipLogic.active_clips[-1])
	draw_requested.emit()


func split_clips_at(frame_pos: int = EditorCore.frame_nr) -> void:
	# Check if any of the clips in the tracks is in selected clips
	# if there are selected clips present, we only split the selected ones
	var requests: Array[RequestClipSplit] = []
	var new_clips: Array[ClipData]
	for clip: ClipData in ClipLogic.active_clips: # Checking if we only want selected clips to be split.
		if clip.start < frame_pos and clip.end > frame_pos:
			var request: RequestClipSplit = RequestClipSplit.new()
			request.clip = clip
			request.frame = frame_pos - clip.start
			requests.append(request)

	if not requests.is_empty():
		new_clips = ClipLogic.split(requests)
		if new_clips.size() > 0:
			ClipLogic.active_clips = new_clips
			ClipLogic.selected.emit(ClipLogic.active_clips[-1])
		draw_requested.emit()
	elif ClipLogic.active_clips.is_empty(): # No selected clips present so splitting all possible clips.
		for track: int in TrackLogic.tracks.size():
			if not TrackLogic.tracks[track].is_locked:
				var clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame_pos)
				if clip and clip.start < frame_pos and clip.end > frame_pos:
					var request: RequestClipSplit = RequestClipSplit.new()
					request.clip = clip
					request.frame = frame_pos - clip.start
					requests.append(request)

		if not requests.is_empty():
			new_clips = ClipLogic.split(requests)
			if new_clips.size() > 0:
				ClipLogic.active_clips = new_clips
				ClipLogic.selected.emit(ClipLogic.active_clips[-1])
			draw_requested.emit()


func trim_clips_to_start(frame_pos: int = EditorCore.frame_nr) -> void: trim_clips_at(frame_pos, false, false)
func trim_clips_to_end(frame_pos: int = EditorCore.frame_nr) -> void: trim_clips_at(frame_pos, true, false)
func ripple_trim_clips_to_start(frame_pos: int = EditorCore.frame_nr) -> void: trim_clips_at(frame_pos, false, true)
func ripple_trim_clips_to_end(frame_pos: int = EditorCore.frame_nr) -> void: trim_clips_at(frame_pos, true, true)


func trim_clips_at(frame_pos: int, from_end: bool, ripple: bool = false) -> void:
	var requests: Array[RequestClipResize] = []

	for clip: ClipData in ClipLogic.active_clips:
		if not TrackLogic.tracks[clip.track].is_locked and clip.start < frame_pos and clip.end > frame_pos:
			var request: RequestClipResize = RequestClipResize.new()
			var amount: int = frame_pos - clip.end if from_end else frame_pos - clip.start
			request.clip = clip
			request.from_end = from_end
			request.resize_amount = amount
			requests.append(request)

	if requests.is_empty():
		for track: int in TrackLogic.tracks.size():
			if not TrackLogic.tracks[track].is_locked:
				var clip: ClipData = TrackLogic.get_clip_at_overlap(track, frame_pos)
				if clip and clip.start < frame_pos and clip.end > frame_pos:
					var request: RequestClipResize = RequestClipResize.new()
					var amount: int = frame_pos - clip.end if from_end else frame_pos - clip.start

					request.clip = clip
					request.from_end = from_end
					request.resize_amount = amount
					requests.append(request)
	if ripple:
		ClipLogic.ripple_resize(requests)
	else:
		ClipLogic.resize(requests)
	draw_requested.emit()




class ResizeTarget:
	var clip: ClipData
	var linked_clips: Array[ClipData] = []
	var is_end: bool
	var original_start: int = 0
	var original_duration: int = 0
	var delta: int = 0

	func _init(clip_data: ClipData, _is_end: bool, start: int, duration: int) -> void:
		clip = clip_data
		is_end = _is_end
		original_start = start
		original_duration = duration


class FadeTarget:
	var clip: ClipData
	var is_end: bool
	var is_visual: bool
	var original_fade: Vector2i
	var original_other_fade: Vector2i
	var has_dragged: bool = false

	func _init(clip_data: ClipData, _is_end: bool, _is_visual: bool) -> void:
		clip = clip_data
		is_end = _is_end
		is_visual = _is_visual
		original_fade = clip.effects.fade_visual if is_visual else clip.effects.fade_audio
		original_other_fade = clip.effects.fade_audio if is_visual else clip.effects.fade_visual
