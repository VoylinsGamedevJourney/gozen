extends Node

signal added(clip: ClipData)
signal deleted(clip_id: int)
signal selected(clip: ClipData)
signal updated ## Signal for when all clips got updated.


var clips: Dictionary[int, ClipData] = {}
var active_clips: Array[ClipData] = []

var copied_clips: Array[ClipData] = []
var copied_min_start: int = 0
var copied_min_track: int = 0



func has(id: int) -> bool: return clips.has(id)
func get_data(id: int) -> ClipData: return clips.get(id)
func get_new_id(ids: Array = clips.keys()) -> int: return Utils.get_unique_id(ids)


#--- Handling ---

func add(requests: Array[RequestClipAdd], files_to_insert: Array[FileData] = []) -> void:
	if requests.is_empty(): return

	UndoManager.create_action("Add new clip(s)")

	for file: FileData in files_to_insert:
		UndoManager.add_do(FileLogic._restore.bind(file))

	var current_track_size: int = TrackLogic.tracks.size()
	var existing_keys: Array[int] = clips.keys()
	active_clips = []

	for request: RequestClipAdd in requests:
		for i: int in range(current_track_size, request.track + 1):
			UndoManager.add_do(TrackLogic._add_track.bind(i))
			UndoManager.add_undo(TrackLogic._remove_track.bind(i))
		current_track_size = maxi(current_track_size, request.track + 1)

	for request: RequestClipAdd in requests:
		var new_clip: ClipData = ClipData.new()
		new_clip.id = get_new_id(existing_keys)
		existing_keys.append(new_clip.id)

		new_clip.type = request.type
		if new_clip.type == Type.EMPTY:
			_error("Clip to add has type 'EMPTY'!")

		new_clip.file = request.file.id
		new_clip.track = request.track
		new_clip.start = request.frame
		new_clip.duration = request.file.duration
		if request.duration > 0:
			new_clip.duration = request.duration

		new_clip.effects = _create_default_effects(new_clip.type, request.file.id, request.file)

		new_clip.effects.is_muted = request.is_muted
		new_clip.effects.audio_stream_index = request.audio_index
		if request.group_id != -1:
			new_clip.groups.append(request.group_id)

		if request.file.path.to_lower().ends_with(".gif"):
			new_clip.effects.is_muted = true
		UndoManager.add_do(_restore_clip.bind(new_clip))
		UndoManager.add_undo(_delete.bind(new_clip))
		active_clips.append(new_clip)
	for file_index: int in range(files_to_insert.size() - 1, -1, -1):
		UndoManager.add_undo(FileLogic._delete.bind(files_to_insert[file_index]))

	UndoManager.commit_action()
	if active_clips.size() > 0:
		selected.emit(active_clips[-1])


func create_clip_with_file(file_data: FileData, track_index: int, start_frame: int, clip_duration: int, action_name: String) -> ClipData:
	var new_clip: ClipData = ClipData.new()
	new_clip.id = get_new_id()
	new_clip.type = file_data.type
	new_clip.file = file_data.id
	new_clip.track = track_index
	new_clip.start = start_frame
	new_clip.duration = clip_duration if clip_duration > 0 else file_data.duration
	new_clip.effects = _create_default_effects(new_clip.type, file_data.id)
	insert_clips([new_clip], action_name, [file_data])
	return new_clip


func _restore_clip(snapshot: ClipData) -> void:
	clips[snapshot.id] = snapshot
	TrackLogic.add_clip_to_track(snapshot.track, snapshot)
	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()

	added.emit(snapshot)
	updated.emit.call_deferred()


func delete_selected_clips() -> void: delete(active_clips)
func delete(clips_to_delete: Array[ClipData]) -> void:
	var unlocked_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_delete:
		if clip and not TrackLogic.tracks[clip.track].is_locked:
			unlocked_clips.append(clip)
	if not unlocked_clips.is_empty():
		UndoManager.create_action("Delete clip_data(s)")
		for clip: ClipData in unlocked_clips:
			UndoManager.add_do(_delete.bind(clip))
			UndoManager.add_undo(_restore_clip.bind(clip))
		UndoManager.commit_action()


func _delete(clip: ClipData) -> void:
	TrackLogic.remove_clip_from_track(clip.track, clip)
	if not clips.erase(clip.id):
		_error("Couldn't erase clip '%s' in clips!" % clip.id)

	active_clips.erase(clip)
	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()
	deleted.emit(clip.id)
	updated.emit.call_deferred()


func ripple_delete_selected_clips() -> void: ripple_delete(active_clips)
func ripple_delete(clips_to_delete: Array[ClipData]) -> void:
	var unlocked_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_delete:
		if not TrackLogic.tracks[clip.track].is_locked:
			unlocked_clips.append(clip)
	if unlocked_clips.is_empty(): return

	# Group deleted clip ranges per track and merge contiguous/overlapping gaps.
	var clips_by_track: Dictionary[int, Array] = {}
	for clip: ClipData in unlocked_clips:
		if not clips_by_track.has(clip.track):
			clips_by_track[clip.track] = []
		clips_by_track[clip.track].append(clip)

	var gaps_by_track: Dictionary[int, Array] = {}
	var leftmost_frame: int = Utils.INT_32_MAX
	for track: int in clips_by_track:
		var track_deleted: Array = clips_by_track[track]
		track_deleted.sort_custom(func(a: ClipData, b: ClipData) -> bool: return a.start < b.start)
		var merged_gaps: Array[Vector2i] = []
		for clip: ClipData in track_deleted:
			leftmost_frame = mini(leftmost_frame, clip.start)
			if merged_gaps.is_empty() or clip.start > merged_gaps[-1].y:
				merged_gaps.append(Vector2i(clip.start, clip.end))
			else:
				merged_gaps[-1].y = maxi(merged_gaps[-1].y, clip.end)
		gaps_by_track[track] = merged_gaps

	UndoManager.create_action("Ripple delete clip_data(s)")
	for clip: ClipData in unlocked_clips: # First delete the clips.
		UndoManager.add_do(_delete.bind(clip))
		UndoManager.add_undo(_restore_clip.bind(clip))

	for track: int in gaps_by_track: # Move remaining clips left by the sum of preceding gaps.
		var gaps: Array = gaps_by_track[track]
		var first_gap_start: int = (gaps[0] as Vector2i).x
		for move_clip: ClipData in TrackLogic.get_clips_after(track, first_gap_start):
			if move_clip in unlocked_clips: continue
			var shift: int = 0
			for gap: Vector2i in gaps:
				if gap.x < move_clip.start:
					shift += gap.y - gap.x
			if shift > 0:
				UndoManager.add_do(_move.bind(
						move_clip, track, maxi(0, move_clip.start - shift)))
				UndoManager.add_undo(_move.bind(
						move_clip, track, move_clip.start))

	if not EditorCore.is_playing:
		UndoManager.add_do(
				EditorCore.scrub_to_frame.bind(leftmost_frame, true))
		UndoManager.add_undo(
				EditorCore.scrub_to_frame.bind(EditorCore.visual_frame_nr, true))
	UndoManager.commit_action()


func ripple_delete_selected_clips_all_tracks() -> void: ripple_delete_all_tracks(active_clips)
func ripple_delete_all_tracks(clips_to_delete: Array[ClipData]) -> void:
	if clips_to_delete.is_empty():
		return

	var valid_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_delete:
		if not TrackLogic.tracks[clip.track].is_locked:
			valid_clips.append(clip)
	if valid_clips.is_empty():
		return

	var gap_start: int = Utils.INT_32_MAX
	var gap_end: int = 0
	for clip: ClipData in valid_clips:
		gap_start = mini(gap_start, clip.start)
		gap_end = maxi(gap_end, clip.end)

	var shift_amount: int = gap_end - gap_start
	var clips_to_move: Array[ClipData] = []
	for track_index: int in TrackLogic.tracks.size():
		if TrackLogic.tracks[track_index].is_locked:
			continue

		var left_bound: int = 0
		var right_bound: int = Utils.INT_32_MAX
		for clip: ClipData in TrackLogic.track_clips[track_index].clips:
			if clip in valid_clips:
				continue
			if clip.start < gap_start:
				left_bound = maxi(left_bound, clip.end)
			else:
				right_bound = mini(right_bound, clip.start)
				clips_to_move.append(clip)
		shift_amount = mini(shift_amount, right_bound - left_bound)

	UndoManager.create_action("Ripple delete clip_data(s) (all tracks)")
	for clip: ClipData in valid_clips:
		UndoManager.add_do(_delete.bind(clip))
		UndoManager.add_undo(_restore_clip.bind(clip))

	if shift_amount > 0:
		for move_clip: ClipData in clips_to_move:
			UndoManager.add_do(_move.bind(
					move_clip, move_clip.track, move_clip.start - shift_amount))
			UndoManager.add_undo(_move.bind(
					move_clip, move_clip.track, move_clip.start))

		for marker: MarkerData in MarkerLogic.markers:
			if marker.frame_nr >= gap_end:
				UndoManager.add_do(MarkerLogic._update.bind(
						marker.frame_nr - shift_amount, marker.text, marker.type, marker))
				UndoManager.add_undo(MarkerLogic._update.bind(
						marker.frame_nr, marker.text, marker.type, marker))

	if not EditorCore.is_playing:
		UndoManager.add_do(
				EditorCore.scrub_to_frame.bind(gap_start, true))
		UndoManager.add_undo(
				EditorCore.scrub_to_frame.bind(EditorCore.visual_frame_nr, true))
	UndoManager.commit_action()


func move(requests: Array[RequestClipMove]) -> void:
	if requests.is_empty(): return

	UndoManager.create_action("Move clip_data(s)")
	for request: RequestClipMove in requests:
		var clip: ClipData = request.clip
		var new_track: int = clip.track + request.offset_track
		var new_start: int = clip.start + request.offset_frame
		UndoManager.add_do(_move.bind(clip, new_track, new_start))
		UndoManager.add_undo(_move.bind(clip, clip.track, clip.start))
	UndoManager.commit_action()


func _move(clip: ClipData, new_track: int, new_frame: int) -> void:
	TrackLogic.remove_clip_from_track(clip.track, clip)
	clip.start = new_frame
	clip.track = new_track
	TrackLogic.add_clip_to_track(new_track, clip)

	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


func split(requests: Array[RequestClipSplit]) -> Array[ClipData]:
	if requests.is_empty(): return []

	var new_clips: Array[ClipData] = []
	var existing_group_ids: Array[int] = _get_all_group_ids()
	var group_id_map: Dictionary = {}
	UndoManager.create_action("Split clip_data(s)")

	for request: RequestClipSplit in requests:
		var clip: ClipData = request.clip
		var split_offset: int = request.frame
		var duration_left: int = split_offset
		var duration_right: int = clip.duration - split_offset
		if duration_left <= 0 or duration_right <= 0:
			continue # Check for invalid splits.

		# Splitting the main clip.
		var v_fade_in: int = clip.effects.fade_visual.x
		var v_fade_out: int = clip.effects.fade_visual.y
		var a_fade_in: int = clip.effects.fade_audio.x
		var a_fade_out: int = clip.effects.fade_audio.y
		var old_transition_left: Effect = clip.effects.transition_left
		var old_transition_right: Effect = clip.effects.transition_right
		var left_transition_left: Effect = old_transition_left if v_fade_in > 0 else _create_default_transition()
		var left_transition_right: Effect = _create_default_transition()
		UndoManager.add_do(_resize_and_fade.bind(
				clip, -duration_right, true, v_fade_in, 0, a_fade_in, 0))
		UndoManager.add_do(_set_transitions.bind(
				clip, left_transition_left, left_transition_right))
		UndoManager.add_undo(_resize_and_fade.bind(
				clip, duration_right, true, v_fade_in, v_fade_out, a_fade_in, a_fade_out))
		UndoManager.add_undo(_set_transitions.bind(
				clip, old_transition_left, old_transition_right))

		# Construct the new clip snapshot.
		var snapshot: ClipData = request.clip.duplicate(true)
		var effects: ClipEffects = snapshot.effects

		# Reset fade-in on the new right-hand clip.
		effects.fade_visual = Vector2i(0, request.clip.effects.fade_visual.y)
		effects.fade_audio = Vector2i(0, request.clip.effects.fade_audio.y)

		effects.ato_active = request.clip.effects.ato_active
		effects.ato_offset = request.clip.effects.ato_offset
		effects.ato_file = request.clip.effects.ato_file
		effects.is_muted = request.clip.effects.is_muted
		effects.audio_stream_index = request.clip.effects.audio_stream_index
		snapshot.id = get_new_id()
		snapshot.start += duration_left
		snapshot.begin += int(duration_left * request.clip.speed)
		snapshot.duration = duration_right
		effects.video.assign(_copy_effects(request.clip.effects.video, split_offset))
		effects.audio.assign(_copy_effects(request.clip.effects.audio, split_offset))
		if request.clip.effects.color_effect:
			effects.color_effect = _copy_effects([request.clip.effects.color_effect], split_offset)[0]

		effects.transition_left = _create_default_transition()
		if v_fade_out > 0 and old_transition_right:
			effects.transition_right = old_transition_right.deep_copy()
		else:
			effects.transition_right = _create_default_transition()

		if not clip.groups.is_empty():
			var old_group: int = clip.groups[-1]
			if not group_id_map.has(old_group):
				var new_id: int = get_new_id(existing_group_ids)
				group_id_map[old_group] = new_id
				existing_group_ids.append(new_id)
			snapshot.groups[-1] = group_id_map[old_group]
		UndoManager.add_do(_restore_clip.bind(snapshot))
		UndoManager.add_undo(_delete.bind(snapshot))
		new_clips.append(snapshot)
	UndoManager.commit_action()
	return new_clips


func resize(requests: Array[RequestClipResize]) -> void:
	if requests.is_empty():
		return

	UndoManager.create_action("Resize clip_data(s)")
	for request: RequestClipResize in requests:
		var clip: ClipData = request.clip
		var old_v_fade: Vector2i = clip.effects.fade_visual
		var old_a_fade: Vector2i = clip.effects.fade_audio
		UndoManager.add_do(_resize.bind(
				clip, request.resize_amount, request.from_end))
		UndoManager.add_undo(_resize_restore.bind(
				clip, clip.start, clip.duration, clip.begin, old_v_fade, old_a_fade))
	UndoManager.commit_action()


func ripple_resize(requests: Array[RequestClipResize]) -> void:
	if requests.is_empty():
		return

	UndoManager.create_action("Ripple trim clip_data(s)")
	var leftmost_frame: int = Utils.INT_32_MAX
	var has_start_trim: bool = false
	for request: RequestClipResize in requests:
		var clip: ClipData = request.clip
		var original_start: int = clip.start
		var original_duration: int = clip.duration
		var original_begin: int = clip.begin
		var original_end: int = clip.end
		var original_visual_fade: Vector2i = clip.effects.fade_visual
		var original_audio_fade: Vector2i = clip.effects.fade_audio
		UndoManager.add_do(_resize.bind(
				clip, request.resize_amount, request.from_end))
		UndoManager.add_undo(_resize_restore.bind(
				clip, original_start, original_duration, original_begin, original_visual_fade, original_audio_fade))

		var ripple_shift_amount: int = 0
		if request.from_end:
			ripple_shift_amount = -request.resize_amount
		else:
			ripple_shift_amount = request.resize_amount
			has_start_trim = true
			leftmost_frame = mini(leftmost_frame, original_start)
			UndoManager.add_do(_move.bind(clip, clip.track, original_start))

		if ripple_shift_amount != 0:
			for following_clip: ClipData in TrackLogic.get_clips_after(clip.track, original_end):
				UndoManager.add_do(_move.bind(
						following_clip, following_clip.track, following_clip.start - ripple_shift_amount))
				UndoManager.add_undo(_move.bind(
						following_clip, following_clip.track, following_clip.start))
	if has_start_trim and not EditorCore.is_playing:
		UndoManager.add_do(EditorCore.scrub_to_frame.bind(leftmost_frame, true))
		UndoManager.add_undo(EditorCore.scrub_to_frame.bind(EditorCore.visual_frame_nr, true))
	UndoManager.commit_action()


func _resize(clip: ClipData, amount: int, from_end: bool) -> void:
	if from_end:
		clip.duration += amount
	else:
		clip.start += amount
		clip.begin += int(amount * clip.speed)
		clip.duration -= amount

	_clamp_fades(clip)

	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


func _resize_and_fade(clip: ClipData, amount: int, from_end: bool, v_fade_in: int, v_fade_out: int, a_fade_in: int, a_fade_out: int) -> void:
	_resize(clip, amount, from_end)
	clip.effects.fade_visual = Vector2i(v_fade_in, v_fade_out)
	clip.effects.fade_audio = Vector2i(a_fade_in, a_fade_out)
	_clamp_fades(clip)


func _clamp_fades(clip: ClipData) -> void:
	if clip.type & Type.GROUP_VISUAL:
		if clip.effects.fade_visual.x + clip.effects.fade_visual.y > clip.duration:
			var ratio: float = float(clip.duration) / float(maxi(1, clip.effects.fade_visual.x + clip.effects.fade_visual.y))
			clip.effects.fade_visual.x = floori(clip.effects.fade_visual.x * ratio)
			clip.effects.fade_visual.y = clip.duration - clip.effects.fade_visual.x

	if clip.type & Type.GROUP_AUDIO:
		if clip.effects.fade_audio.x + clip.effects.fade_audio.y > clip.duration:
			var ratio: float = float(clip.duration) / float(maxi(1, clip.effects.fade_audio.x + clip.effects.fade_audio.y))
			clip.effects.fade_audio.x = floori(clip.effects.fade_audio.x * ratio)
			clip.effects.fade_audio.y = clip.duration - clip.effects.fade_audio.x


func _resize_restore(clip: ClipData, start: int, duration: int, begin: int, old_v_fade: Vector2i, old_a_fade: Vector2i) -> void:
	clip.start = start
	clip.begin = begin
	clip.duration = duration
	clip.effects.fade_visual = old_v_fade
	clip.effects.fade_audio = old_a_fade
	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


func copy_selected_clips() -> void:
	copied_clips.clear()
	if active_clips.is_empty(): return

	# 32 bit max.
	copied_min_start = Utils.INT_32_MAX
	copied_min_track = Utils.INT_32_MAX
	for clip: ClipData in active_clips:
		var snapshot: ClipData = clip.duplicate(true)
		snapshot.effects = ClipEffects.new()
		snapshot.effects.fade_visual = clip.effects.fade_visual
		snapshot.effects.fade_audio = clip.effects.fade_audio
		snapshot.effects.ato_active = clip.effects.ato_active
		snapshot.effects.ato_offset = clip.effects.ato_offset
		snapshot.effects.ato_file = clip.effects.ato_file
		snapshot.effects.is_muted = clip.effects.is_muted
		snapshot.effects.audio_stream_index = clip.effects.audio_stream_index
		snapshot.effects.video.assign(_copy_effects(clip.effects.video, 0))
		snapshot.effects.audio.assign(_copy_effects(clip.effects.audio, 0))
		if clip.effects.color_effect:
			snapshot.effects.color_effect = _copy_effects([clip.effects.color_effect], 0)[0]
		snapshot.effects.transition_left = clip.effects.transition_left.deep_copy() if clip.effects.transition_left else null
		snapshot.effects.transition_right = clip.effects.transition_right.deep_copy() if clip.effects.transition_right else null
		copied_clips.append(snapshot)

		if clip.start < copied_min_start: copied_min_start = clip.start
		if clip.track < copied_min_track: copied_min_track = clip.track


## Cut as in Ctrl+X.
func cut_selected_clips() -> void:
	copy_selected_clips()
	delete(active_clips)


func paste_copied_clips() -> void:
	if copied_clips.is_empty(): return

	var track_offset: int = 0
	if Timeline.is_mouse_over:
		track_offset = Timeline.mouse_track - copied_min_track

	var base_frame: int = EditorCore.frame_nr
	var valid_placement: bool = false
	while not valid_placement:
		valid_placement = true
		var push_forward_to: int = base_frame
		for copied_clip: ClipData in copied_clips:
			var check_track: int = maxi(0, copied_clip.track + track_offset)
			var check_start: int = base_frame + (copied_clip.start - copied_min_start)
			var check_end: int = check_start + copied_clip.duration

			if check_track < TrackLogic.tracks.size():
				for other_clip: ClipData in TrackLogic.track_clips[check_track].clips:
					if other_clip.start < check_end and other_clip.end > check_start:
						valid_placement = false
						var required_base: int = other_clip.end - (copied_clip.start - copied_min_start)
						if required_base > push_forward_to:
							push_forward_to = required_base

		if not valid_placement:
			base_frame = push_forward_to

	var clips_to_paste: Array[ClipData] = []
	var existing_keys: Array[int] = clips.keys()

	var existing_group_ids: Array[int] = _get_all_group_ids()
	var group_id_map: Dictionary = {}

	for copied_clip: ClipData in copied_clips:
		var new_clip: ClipData = copied_clip.duplicate(true)
		var mapped_groups: Array[int] = []

		for group: int in new_clip.groups:
			if not group_id_map.has(group):
				var new_group: int = get_new_id(existing_group_ids)
				existing_group_ids.append(new_group)
				group_id_map[group] = new_group
			mapped_groups.append(group_id_map[group])
		new_clip.groups = mapped_groups

		new_clip.effects = ClipEffects.new()
		new_clip.effects.fade_visual = copied_clip.effects.fade_visual
		new_clip.effects.fade_audio = copied_clip.effects.fade_audio
		new_clip.effects.ato_active = copied_clip.effects.ato_active
		new_clip.effects.ato_offset = copied_clip.effects.ato_offset
		new_clip.effects.ato_file = copied_clip.effects.ato_file
		new_clip.effects.is_muted = copied_clip.effects.is_muted
		new_clip.effects.audio_stream_index = copied_clip.effects.audio_stream_index
		new_clip.effects.video.assign(_copy_effects(copied_clip.effects.video, 0))
		new_clip.effects.audio.assign(_copy_effects(copied_clip.effects.audio, 0))
		if copied_clip.effects.color_effect:
			new_clip.effects.color_effect = _copy_effects([copied_clip.effects.color_effect], 0)[0]
		new_clip.effects.transition_left = copied_clip.effects.transition_left.deep_copy() if copied_clip.effects.transition_left else null
		new_clip.effects.transition_right = copied_clip.effects.transition_right.deep_copy() if copied_clip.effects.transition_right else null

		var relative_start: int = copied_clip.start - copied_min_start
		new_clip.start = base_frame + relative_start
		new_clip.track = maxi(0, copied_clip.track + track_offset)
		new_clip.id = get_new_id(existing_keys)
		existing_keys.append(new_clip.id)
		clips_to_paste.append(new_clip)
	insert_clips(clips_to_paste, "Paste clip(s)")


func insert_clips(clips_to_insert: Array[ClipData], action_name: String, files_to_insert: Array[FileData] = []) -> void:
	UndoManager.create_action(action_name)
	var new_selected: Array[ClipData] = []

	for file: FileData in files_to_insert:
		UndoManager.add_do(FileLogic._restore.bind(file))
		UndoManager.add_undo(FileLogic._delete.bind(file))

	var current_track_size: int = TrackLogic.tracks.size()
	for clip: ClipData in clips_to_insert:
		for i: int in range(current_track_size, clip.track + 1):
			UndoManager.add_do(TrackLogic._add_track.bind(i))
			UndoManager.add_undo(TrackLogic._remove_track.bind(i))
		current_track_size = maxi(current_track_size, clip.track + 1)

	for clip: ClipData in clips_to_insert:
		UndoManager.add_do(_restore_clip.bind(clip))
		UndoManager.add_undo(_delete.bind(clip))
		new_selected.append(clip)
	UndoManager.commit_action()

	active_clips = new_selected
	if new_selected.size() > 0:
		selected.emit(active_clips[-1])


func duplicate_selected_clips() -> int:
	return duplicate_clips(active_clips)


func duplicate_clips(clips_to_duplicate: Array[ClipData], duplicate_files: bool = true) -> int:
	if clips_to_duplicate.is_empty():
		return 0

	var new_clips: Array[ClipData] = []
	var new_files: Array[FileData] = []
	var failed_duplicates: int = 0
	var existing_keys: Array[int] = clips.keys()
	var existing_file_keys: Array[int] = FileLogic.files.keys()

	var existing_group_ids: Array[int] = _get_all_group_ids()
	var group_id_map: Dictionary = {}
	var duplicated_file_ids: Dictionary[int, int] = {}

	var selection_start: int = Utils.INT_32_MAX
	var selection_end: int = 0
	var sorted_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_duplicate:
		if not clip:
			continue
		sorted_clips.append(clip)
		selection_start = mini(selection_start, clip.start)
		selection_end = maxi(selection_end, clip.end)

	if sorted_clips.is_empty():
		return 0
	sorted_clips.sort_custom(func(clip_a: ClipData, clip_b: ClipData) -> bool:
			if clip_a.start != clip_b.start:
				return clip_a.start < clip_b.start
			return clip_a.track < clip_b.track)

	var duplicate_offset: int = selection_end - selection_start
	for clip: ClipData in sorted_clips:
		if TrackLogic.tracks[clip.track].is_locked:
			failed_duplicates += 1
			continue

		var target_frame: int = clip.start + duplicate_offset
		var free_region: Vector2i = TrackLogic.get_free_region(clip.track, target_frame)
		var has_space: bool = free_region.x != -1 and (free_region.y - target_frame) >= clip.duration
		if has_space:
			for placed_clip: ClipData in new_clips:
				if placed_clip.track == clip.track and target_frame < placed_clip.end and (target_frame + clip.duration) > placed_clip.start:
					has_space = false
					break
		if has_space:
			var new_clip: ClipData = clip.duplicate(true)
			var mapped_groups: Array[int] = []

			for group: int in new_clip.groups:
				if not group_id_map.has(group):
					var new_group: int = get_new_id(existing_group_ids)
					existing_group_ids.append(new_group)
					group_id_map[group] = new_group
				mapped_groups.append(group_id_map[group])
			new_clip.groups = mapped_groups

			new_clip.effects = ClipEffects.new()
			new_clip.effects.fade_visual = clip.effects.fade_visual
			new_clip.effects.fade_audio = clip.effects.fade_audio
			new_clip.effects.ato_active = clip.effects.ato_active
			new_clip.effects.ato_offset = clip.effects.ato_offset
			new_clip.effects.ato_file = clip.effects.ato_file
			new_clip.effects.is_showing = clip.effects.is_showing
			new_clip.effects.is_muted = clip.effects.is_muted
			new_clip.effects.audio_stream_index = clip.effects.audio_stream_index
			new_clip.effects.video.assign(_copy_effects(clip.effects.video, 0))
			new_clip.effects.audio.assign(_copy_effects(clip.effects.audio, 0))
			if clip.effects.color_effect:
				new_clip.effects.color_effect = _copy_effects([clip.effects.color_effect], 0)[0]
			new_clip.effects.transition_left = clip.effects.transition_left.deep_copy() if clip.effects.transition_left else null
			new_clip.effects.transition_right = clip.effects.transition_right.deep_copy() if clip.effects.transition_right else null
			new_clip.start = target_frame
			new_clip.id = get_new_id(existing_keys)

			if duplicate_files and clip.type == Type.TEXT:
				if duplicated_file_ids.has(clip.file):
					new_clip.file = duplicated_file_ids[clip.file]
				else:
					var original_file: FileData = FileLogic.get_data(clip.file)
					if original_file:
						var new_file: FileData = original_file.duplicate(true)
						if original_file.text_effect:
							new_file.text_effect = original_file.text_effect.deep_copy()
						new_file.id = get_new_id(existing_file_keys)
						new_file.nickname = tr("%s (copy)") % original_file.nickname
						existing_file_keys.append(new_file.id)
						duplicated_file_ids[clip.file] = new_file.id
						new_clip.file = new_file.id
						new_files.append(new_file)
			existing_keys.append(new_clip.id)
			new_clips.append(new_clip)
		else:
			failed_duplicates += 1
	if not new_clips.is_empty():
		insert_clips(new_clips, "Duplicate clip(s)", new_files)
	return failed_duplicates


func slip_selected_clips(amount: int) -> void:
	if active_clips.is_empty():
		return
	slip(active_clips, amount)


func slip(clips_to_slip: Array[ClipData], amount: int) -> void:
	var requests: Array[Dictionary] = []
	for clip: ClipData in clips_to_slip:
		var file: FileData = FileLogic.get_data(clip.file)
		if not file or not (file.type & (Type.VIDEO | Type.AUDIO)):
			continue

		var new_begin: int = clip.begin + amount
		if new_begin < 0:
			continue

		var max_begin: int = file.duration - int(clip.duration * clip.speed)
		if new_begin > max_begin:
			continue

		requests.append({"clip": clip, "new_begin": new_begin, "old_begin": clip.begin})
	if requests.is_empty():
		return

	UndoManager.create_action("Slip clip(s)")
	for req: Dictionary in requests:
		UndoManager.add_do(_slip.bind(req.clip, req.new_begin))
		UndoManager.add_undo(_slip.bind(req.clip, req.old_begin))
	UndoManager.commit_action()


func _slip(clip: ClipData, new_begin: int) -> void:
	clip.begin = new_begin
	Project.unsaved_changes = true
	updated.emit.call_deferred()


func get_group_clips(clip: ClipData) -> Array[ClipData]:
	if clip.groups.is_empty():
		return []

	var out_group: int = clip.groups[-1]
	var group_clips_data: Array[ClipData] = []
	for clip_data: ClipData in clips.values():
		if clip_data == clip:
			continue

		if not clip_data.groups.is_empty() and clip_data.groups[-1] == out_group:
			group_clips_data.append(clip_data)
	return group_clips_data


func get_clips_to_select(clip: ClipData) -> Array[ClipData]:
	var result: Array[ClipData] = [clip]
	if Timeline.group_enabled:
		result.append_array(get_group_clips(clip))
	return result


func _get_all_group_ids() -> Array[int]:
	var ids: Array[int] = []
	for clip: ClipData in clips.values():
		for group: int in clip.groups:
			if group not in ids:
				ids.append(group)
	return ids


func group_selected_clips() -> void:
	group_clips(active_clips)


func group_clips(clips_to_group: Array[ClipData]) -> void:
	if clips_to_group.size() > 1:
		var group_id: int = get_new_id(_get_all_group_ids())
		UndoManager.create_action("Group clips")

		for clip: ClipData in clips_to_group:
			var new_groups: Array[int] = clip.groups.duplicate()
			new_groups.append(group_id)
			UndoManager.add_do(_set_clip_groups.bind(clip, new_groups))
			UndoManager.add_undo(_set_clip_groups.bind(clip, clip.groups))
		UndoManager.commit_action()


func ungroup_selected_clips() -> void:
	ungroup_clips(active_clips)


func ungroup_clips(clips_to_ungroup: Array[ClipData]) -> void:
	if clips_to_ungroup.is_empty(): return

	var groups_to_remove: Array[int] = []
	for clip: ClipData in clips_to_ungroup:
		if not clip.groups.is_empty():
			var out_group: int = clip.groups[-1]
			if out_group in groups_to_remove: continue
			groups_to_remove.append(out_group)

	if not groups_to_remove.is_empty():
		var ungrouped_clips: Array[ClipData] = []
		UndoManager.create_action("Ungroup clips")
		for clip: ClipData in clips.values():
			if not clip.groups.is_empty() and clip.groups[-1] in groups_to_remove:
				var new_groups: Array[int] = clip.groups.duplicate()
				new_groups.pop_back()
				UndoManager.add_do(_set_clip_groups.bind(clip, new_groups))
				UndoManager.add_undo(_set_clip_groups.bind(clip, clip.groups))
				ungrouped_clips.append(clip)
		UndoManager.commit_action()

		if not ungrouped_clips.is_empty():
			ungrouped_clips.sort_custom(func(clip_a: ClipData, clip_b: ClipData) -> bool:
					if clip_a.start != clip_b.start:
						return clip_a.start < clip_b.start
					return clip_a.track < clip_b.track)
			var first_clip: ClipData = ungrouped_clips[0]
			active_clips = [first_clip]
			selected.emit(first_clip)


func _set_clip_groups(clip: ClipData, new_groups: Array[int]) -> void:
	clip.groups = new_groups
	Project.unsaved_changes = true
	updated.emit.call_deferred()


#---- Helper functions ----

## This function is intended to be used when splitting clips to copy over the effects.
func _copy_effects(effects: Array, split_pos: int) -> Array:
	var new_effects: Array = []
	for effect: Effect in effects:
		var new_effect: Effect = effect.deep_copy()
		new_effect.use_curve_keyframes = effect.use_curve_keyframes
		new_effect.keyframes = {}
		new_effect.keyframe_transitions = {}
		new_effect.keyframe_handles = {}
		new_effect._cache_dirty = true

		for param: EffectParam in new_effect.params:
			var param_id: String = param.id
			var value_at_split: Variant = effect.get_value(param, split_pos)

			if not new_effect.keyframes.has(param_id):
				new_effect.keyframes[param_id] = {}
			new_effect.keyframes[param_id][0] = value_at_split

			if effect.keyframe_transitions.has(param_id):
				var old_transitions: Dictionary = effect.keyframe_transitions[param_id]
				var new_transitions: Dictionary[int, int] = {}
				var sorted_keys: PackedInt64Array = effect._validate_cache(param_id)
				var prev_frame: int = 0
				for key: int in sorted_keys:
					if key <= split_pos:
						prev_frame = key
					else:
						break
				if old_transitions.has(prev_frame):
					new_transitions[0] = old_transitions[prev_frame] as int

				for frame: int in old_transitions:
					if frame > split_pos:
						new_transitions[frame - split_pos] = old_transitions[frame] as int

				if not new_transitions.is_empty():
					new_effect.keyframe_transitions[param_id] = new_transitions

			# Shift existing keyframes that appear after the split.
			if not effect.keyframes.has(param_id):
				continue
			for frame: int in effect.keyframes[param_id]:
				if frame <= split_pos:
					continue

				var value: Variant = effect.keyframes[param_id][frame]
				var new_frame: int = frame - split_pos
				if value is Resource:
					new_effect.keyframes[param_id][new_frame] = (value as Resource).duplicate(true)
				elif typeof(value) == TYPE_ARRAY:
					new_effect.keyframes[param_id][new_frame] = (value as Array).duplicate(true)
				elif typeof(value) == TYPE_DICTIONARY:
					new_effect.keyframes[param_id][new_frame] = (value as Dictionary).duplicate(true)
				else:
					new_effect.keyframes[param_id][new_frame] = value

		if effect.use_curve_keyframes:
			for param: EffectParam in new_effect.params:
				if not Effect.is_curve_param(param):
					continue
				var param_id: String = param.id
				var components: Array[String] = [""]
				if typeof(param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
					components = ["x", "y"]

				new_effect.keyframe_handles[param_id] = {}
				var target_param_handles: Dictionary = new_effect.keyframe_handles[param_id] as Dictionary
				var source_param_handles: Dictionary = effect.keyframe_handles.get(param_id, {}) as Dictionary
				var sorted_keys: PackedInt64Array = effect._validate_cache(param_id)

				var prev_frame: int = -1
				var next_frame: int = -1
				if split_pos > 0 and not sorted_keys.is_empty():
					for key: int in sorted_keys:
						if key <= split_pos:
							prev_frame = key
						else:
							next_frame = key
							break

				for component_key: String in components:
					var typed_handles: Dictionary[int, Vector4] = {}
					var source_component_handles: Dictionary = source_param_handles.get(component_key, {}) as Dictionary

					if split_pos == 0:
						for frame_nr: int in source_component_handles:
							typed_handles[frame_nr] = source_component_handles[frame_nr] as Vector4
					else:
						for frame_nr: int in source_component_handles:
							if frame_nr >= split_pos:
								typed_handles[frame_nr - split_pos] = source_component_handles[frame_nr] as Vector4

						if prev_frame != -1 and prev_frame < split_pos and next_frame != -1 and effect.keyframes.has(param_id):
							var param_keyframes: Dictionary = effect.keyframes[param_id] as Dictionary
							var duration: float = float(next_frame - prev_frame)
							var start: float = Effect._get_component_float(param_keyframes[prev_frame], component_key)
							var end: float = Effect._get_component_float(param_keyframes[next_frame], component_key)
							var start_out_handle: Vector2 = effect._get_bezier_handle(param_id, component_key, prev_frame, true)
							var end_in_handle: Vector2 = effect._get_bezier_handle(param_id, component_key, next_frame, false)
							var weight: float = float(split_pos - prev_frame) / duration
							var bezier_t: float = effect._solve_bezier_param(weight, start_out_handle.x, end_in_handle.x)

							var start_point: Vector2 = Vector2(float(prev_frame), start)
							var start_control: Vector2 = Vector2(float(prev_frame) + start_out_handle.x * duration, start + start_out_handle.y)
							var end_control: Vector2 = Vector2(float(prev_frame) + end_in_handle.x * duration, end + end_in_handle.y)
							var end_point: Vector2 = Vector2(float(next_frame), end)
							var start_to_start_control: Vector2 = start_point.lerp(start_control, bezier_t)
							var start_control_to_end_control: Vector2 = start_control.lerp(end_control, bezier_t)
							var end_control_to_end: Vector2 = end_control.lerp(end_point, bezier_t)
							var left_split_control: Vector2 = start_to_start_control.lerp(start_control_to_end_control, bezier_t)
							var right_split_control: Vector2 = start_control_to_end_control.lerp(end_control_to_end, bezier_t)
							var split_point: Vector2 = left_split_control.lerp(right_split_control, bezier_t)
							var right_duration: float = float(next_frame - split_pos)
							typed_handles[0] = Vector4(
									0.33,
									0.0,
									clampf((right_split_control.x - split_point.x) / right_duration, 0.0, 1.0),
									right_split_control.y - split_point.y)
							var right_next_frame: int = next_frame - split_pos
							var next_handle: Vector4 = typed_handles.get(right_next_frame, Vector4(0.33, 0.0, 0.33, 0.0)) as Vector4
							next_handle.x = clampf((end_point.x - end_control_to_end.x) / right_duration, 0.0, 1.0)
							next_handle.y = end_control_to_end.y - end_point.y
							typed_handles[right_next_frame] = next_handle
						elif not typed_handles.has(0):
							typed_handles[0] = Vector4(0.33, 0.0, 0.33, 0.0)
					target_param_handles[component_key] = typed_handles
		new_effects.append(new_effect)
	return new_effects


func apply_replace_audio(clip: ClipData, audio_file: int, offset: float) -> void:
	var effects: ClipEffects = clip.effects
	var active: bool = audio_file != -1

	UndoManager.create_action("Set clip replace audio")
	UndoManager.add_do(_apply_replace_audio.bind(
			clip, active, audio_file, offset))
	UndoManager.add_undo(_apply_replace_audio.bind(
			clip, effects.ato_active, effects.ato_file, effects.ato_offset))
	UndoManager.commit_action()


func _apply_replace_audio(clip: ClipData, active: bool, audio_file_id: int, offset: float) -> void:
	var effects: ClipEffects = clip.effects

	effects.ato_active = active
	effects.ato_file = audio_file_id
	effects.ato_offset = offset
	Project.unsaved_changes = true
	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


func auto_cut_silence(target_clip: ClipData, local_ranges: Array[Vector2i], apply_to_group: bool, ripple: bool) -> void:
	if local_ranges.is_empty(): return

	var targets: Array[ClipData] = [target_clip]
	if apply_to_group and not target_clip.groups.is_empty():
		for clip_data: ClipData in get_group_clips(target_clip):
			if not clip_data in targets:
				targets.append(clip_data)

	var project_silences: Array[Vector2i] = []
	for local_range: Vector2i in local_ranges:
		project_silences.append(Vector2i(target_clip.start + local_range.x, target_clip.start + local_range.y))

	var clips_to_delete: Array[ClipData] = []
	var new_clips_to_add: Array[ClipData] = []
	var existing_group_ids: Array[int] = _get_all_group_ids()
	var group_id_map: Dictionary = {}
	var ranges_by_track: Dictionary[int, Vector2i] = {}

	for clip: ClipData in targets:
		var kept_ranges: Array[Vector2i] = []
		var current_start: int = clip.start
		var current_end: int = clip.end

		for silence: Vector2i in project_silences:
			if silence.y <= current_start or silence.x >= current_end: continue
			elif silence.x > current_start:
				kept_ranges.append(Vector2i(current_start, silence.x))
			current_start = max(current_start, silence.y)

		if current_start < current_end:
			kept_ranges.append(Vector2i(current_start, current_end))

		if kept_ranges.size() == 1 and kept_ranges[0] == Vector2i(clip.start, clip.end):
			continue

		clips_to_delete.append(clip)
		if not ranges_by_track.has(clip.track):
			ranges_by_track[clip.track] = Vector2i(clip.start, clip.end)
		else:
			ranges_by_track[clip.track].x = mini(ranges_by_track[clip.track].x, clip.start)
			ranges_by_track[clip.track].y = maxi(ranges_by_track[clip.track].y, clip.end)

		for i: int in range(kept_ranges.size()):
			var kept_range: Vector2i = kept_ranges[i]
			var snapshot: ClipData = clip.duplicate(true)

			var potential_ids: Array[int] = clips.keys()
			for clip_data: ClipData in new_clips_to_add: potential_ids.append(clip_data.id)
			snapshot.id = get_new_id(potential_ids)

			var mapped_groups: Array[int] = []
			for group: int in snapshot.groups:
				var key: String = str(group) + "_" + str(i)
				if not group_id_map.has(key):
					var new_group: int = get_new_id(existing_group_ids)
					existing_group_ids.append(new_group)
					group_id_map[key] = new_group
				mapped_groups.append(group_id_map[key])
			snapshot.groups = mapped_groups

			var offset: int = kept_range.x - clip.start
			snapshot.start = kept_range.x
			snapshot.begin += int(offset * clip.speed)
			snapshot.duration = kept_range.y - kept_range.x

			snapshot.effects = ClipEffects.new()
			var v_fade_in: int = clip.effects.fade_visual.x if i == 0 else 0
			var v_fade_out: int = clip.effects.fade_visual.y if i == kept_ranges.size() - 1 else 0
			var a_fade_in: int = clip.effects.fade_audio.x if i == 0 else 0
			var a_fade_out: int = clip.effects.fade_audio.y if i == kept_ranges.size() - 1 else 0
			snapshot.effects.fade_visual = Vector2i(v_fade_in, v_fade_out)
			snapshot.effects.fade_audio = Vector2i(a_fade_in, a_fade_out)

			snapshot.effects.ato_active = clip.effects.ato_active
			snapshot.effects.ato_offset = clip.effects.ato_offset
			snapshot.effects.ato_file = clip.effects.ato_file
			snapshot.effects.is_muted = clip.effects.is_muted
			snapshot.effects.audio_stream_index = clip.effects.audio_stream_index
			snapshot.effects.video.assign(_copy_effects(clip.effects.video, offset))
			snapshot.effects.audio.assign(_copy_effects(clip.effects.audio, offset))
			snapshot.effects.transition_left = clip.effects.transition_left.deep_copy() if v_fade_in > 0 and clip.effects.transition_left else _create_default_transition()
			snapshot.effects.transition_right = clip.effects.transition_right.deep_copy() if v_fade_out > 0 and clip.effects.transition_right else _create_default_transition()

			if ripple:
				var shift: int = 0
				for silence: Vector2i in project_silences:
					if silence.y <= kept_range.x:
						shift += silence.y - silence.x
					elif silence.x < kept_range.x:
						shift += kept_range.x - silence.x
				snapshot.start -= shift
			new_clips_to_add.append(snapshot)

	UndoManager.create_action("Auto-Cut Silence")

	for clip: ClipData in clips_to_delete:
		UndoManager.add_do(_delete.bind(clip))
		UndoManager.add_undo(_restore_clip.bind(clip))

	for new_clip: ClipData in new_clips_to_add:
		UndoManager.add_do(_restore_clip.bind(new_clip))
		UndoManager.add_undo(_delete.bind(new_clip))

	if ripple and not clips_to_delete.is_empty():
		var total_silence: int = 0
		for silence: Vector2i in project_silences:
			total_silence += silence.y - silence.x

		for track: int in ranges_by_track:
			var track_range: Vector2i = ranges_by_track[track]
			for move_clip: ClipData in TrackLogic.get_clips_after(track, track_range.y):
				if move_clip in clips_to_delete: continue
				UndoManager.add_do(_move.bind(
						move_clip, track, move_clip.start - total_silence))
				UndoManager.add_undo(_move.bind(
						move_clip, track, move_clip.start))

	UndoManager.commit_action()
	updated.emit.call_deferred()


func change_speed(requests: Array[RequestClipResize]) -> void:
	UndoManager.create_action("Change speed clip(s)")

	var default_preserve_pitch: bool = Settings.get_module_setting(
			"core_timeline_panel", "default_preserve_pitch", false) as bool

	for request: RequestClipResize in requests:
		var clip: ClipData = request.clip
		var amount: int = request.resize_amount
		var from_end: bool = request.from_end
		var new_duration: int = maxi(clip.duration + (amount if from_end else -amount), 1)
		var new_speed: float = (clip.duration * clip.speed) / float(new_duration)
		var new_preserve_pitch: bool = clip.preserve_pitch

		if is_equal_approx(new_speed, 1.0) and not request.override_preserve_pitch:
			new_preserve_pitch = false
		elif request.override_preserve_pitch:
			new_preserve_pitch = request.preserve_pitch
		elif is_equal_approx(clip.speed, 1.0):
			new_preserve_pitch = default_preserve_pitch

		var old_v_fade: Vector2i = clip.effects.fade_visual
		var old_a_fade: Vector2i = clip.effects.fade_audio

		UndoManager.add_do(_change_speed.bind(
				clip, amount, from_end, new_speed, new_preserve_pitch))
		UndoManager.add_undo(_change_speed_restore.bind(
				clip, clip.start, clip.duration, clip.speed, clip.preserve_pitch, old_v_fade, old_a_fade))
	UndoManager.commit_action()


func _change_speed(clip: ClipData, amount: int, from_end: bool, new_speed: float, preserve_pitch: bool) -> void:
	clip.speed = new_speed
	clip.preserve_pitch = preserve_pitch
	if from_end:
		clip.duration += amount
	else:
		clip.start += amount
		clip.duration -= amount

	_clamp_fades(clip)

	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


func _change_speed_restore(clip: ClipData, start: int, duration: int, speed: float, preserve_pitch: bool, old_v_fade: Vector2i, old_a_fade: Vector2i) -> void:
	clip.start = start
	clip.speed = speed
	clip.preserve_pitch = preserve_pitch
	clip.duration = duration
	clip.effects.fade_visual = old_v_fade
	clip.effects.fade_audio = old_a_fade
	Project.update_timeline_end.call_deferred()
	updated.emit.call_deferred()


#--- Setters ---

func switch_ato_active(clip: ClipData) -> void:
	set_ato_active(clip, !clip.effects.ato_active)


func set_ato_active(clip: ClipData, value: bool) -> void:
	if value:
		UndoManager.create_action("Enable clip 'replace audio'")
	else:
		UndoManager.create_action("Disable clip 'replace audio'")
	UndoManager.add_do(_set_ato_active.bind(clip.effects, value))
	UndoManager.add_undo(_set_ato_active.bind(clip.effects, !value))
	UndoManager.commit_action()


func _set_ato_active(effects: ClipEffects, value: bool) -> void:
	effects.ato_active = value
	Project.unsaved_changes = true
	updated.emit()


func toggle_clip_visible(clip: ClipData, is_visible: bool) -> void:
	UndoManager.create_action("Show clip" if is_visible else "Hide clip")
	UndoManager.add_do(_set_clip_visible.bind(clip.effects, is_visible))
	UndoManager.add_undo(_set_clip_visible.bind(clip.effects, !is_visible))
	UndoManager.commit_action()


func toggle_clips_visible(clips_to_toggle: Array[ClipData], is_visible: bool) -> void:
	var target_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_toggle:
		if clip and (clip.type & Type.GROUP_VISUAL) and clip.effects.is_showing != is_visible:
			target_clips.append(clip)
	if target_clips.is_empty():
		return

	UndoManager.create_action("Show clips" if is_visible else "Hide clips")
	for clip: ClipData in target_clips:
		UndoManager.add_do(_set_clip_visible.bind(clip.effects, is_visible))
		UndoManager.add_undo(_set_clip_visible.bind(clip.effects, clip.effects.is_showing))
	UndoManager.commit_action()


func _set_clip_visible(effects: ClipEffects, is_visible: bool) -> void:
	effects.is_showing = is_visible
	Project.unsaved_changes = true
	updated.emit.call_deferred()


func toggle_clip_mute(clip: ClipData, is_muted: bool) -> void:
	UndoManager.create_action("Mute clip" if is_muted else "Unmute clip")
	UndoManager.add_do(_set_clip_mute.bind(clip.effects, is_muted))
	UndoManager.add_undo(_set_clip_mute.bind(clip.effects, !is_muted))
	UndoManager.commit_action()


func toggle_clips_mute(clips_to_toggle: Array[ClipData], is_muted: bool) -> void:
	var target_clips: Array[ClipData] = []
	for clip: ClipData in clips_to_toggle:
		if clip and (clip.type & Type.GROUP_AUDIO) and clip.effects.is_muted != is_muted:
			target_clips.append(clip)
	if target_clips.is_empty():
		return

	UndoManager.create_action("Mute clips" if is_muted else "Unmute clips")
	for clip: ClipData in target_clips:
		UndoManager.add_do(_set_clip_mute.bind(clip.effects, is_muted))
		UndoManager.add_undo(_set_clip_mute.bind(clip.effects, clip.effects.is_muted))
	UndoManager.commit_action()


func _set_clip_mute(effects: ClipEffects, is_muted: bool) -> void:
	effects.is_muted = is_muted
	Project.unsaved_changes = true
	updated.emit.call_deferred()


func unlink_audio_from_visuals(video_clip: ClipData) -> bool:
	if not video_clip or video_clip.type != Type.VIDEO:
		return false
	if TrackLogic.tracks[video_clip.track].is_locked:
		NotificationManager.warning(tr("Cannot unlink audio: the current track is locked."))
		return false

	var source_file: FileData = FileLogic.get_data(video_clip.file)
	var has_audio_streams: bool = not source_file.audio_streams.is_empty()
	var has_audio_source: bool = has_audio_streams or source_file.ato_active or video_clip.effects.ato_active
	if not has_audio_source:
		NotificationManager.warning(tr("This video clip has no audio to unlink."))
		# Should NOT happen, if this pops up there's a mistake somewhere.
		return false

	var target_track: int = video_clip.track + 1
	if target_track < TrackLogic.tracks.size():
		if TrackLogic.tracks[target_track].is_locked:
			NotificationManager.warning(tr("No space available underneath: the track below is locked."))
			return false
		var free_region: Vector2i = TrackLogic.get_free_region(target_track, video_clip.start)
		if free_region.x == -1 or free_region.y < video_clip.end:
			NotificationManager.warning(tr("No space available on the track underneath to unlink audio!"))
			return false

	var audio_clip: ClipData = ClipData.new()
	audio_clip.id = get_new_id()
	audio_clip.track = target_track
	audio_clip.type = Type.AUDIO
	audio_clip.file = video_clip.file
	audio_clip.start = video_clip.start
	audio_clip.begin = video_clip.begin
	audio_clip.duration = video_clip.duration
	audio_clip.speed = video_clip.speed
	audio_clip.preserve_pitch = video_clip.preserve_pitch

	audio_clip.effects = ClipEffects.new()
	audio_clip.effects.fade_audio = video_clip.effects.fade_audio
	audio_clip.effects.ato_active = video_clip.effects.ato_active
	audio_clip.effects.ato_offset = video_clip.effects.ato_offset
	audio_clip.effects.ato_file = video_clip.effects.ato_file
	audio_clip.effects.is_muted = video_clip.effects.is_muted
	audio_clip.effects.audio_stream_index = video_clip.effects.audio_stream_index
	audio_clip.effects.audio.assign(_copy_effects(video_clip.effects.audio, 0))
	if audio_clip.effects.audio.is_empty():
		var volume_effect: Effect = (load(Library.EFFECT_AUDIO_VOLUME) as Effect).deep_copy()
		volume_effect.set_default_keyframe()
		if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and volume_effect.has_curve_params():
			volume_effect.enable_curve_keyframes()
		audio_clip.effects.audio.append(volume_effect)
	audio_clip.effects.transition_left = _create_default_transition()
	audio_clip.effects.transition_right = _create_default_transition()

	var previous_is_muted: bool = video_clip.effects.is_muted
	var previous_fade_audio: Vector2i = video_clip.effects.fade_audio
	var previous_ato_active: bool = video_clip.effects.ato_active
	var previous_ato_file: int = video_clip.effects.ato_file
	var previous_ato_offset: float = video_clip.effects.ato_offset
	var current_track_count: int = TrackLogic.tracks.size()

	UndoManager.create_action("Unlink audio from visuals")
	for track_index: int in range(current_track_count, target_track + 1):
		UndoManager.add_do(TrackLogic._add_track.bind(track_index))

	UndoManager.add_do(_set_clip_mute.bind(video_clip.effects, true))
	UndoManager.add_do(EffectsHandler._set_fade.bind(video_clip, false, Vector2i.ZERO))
	UndoManager.add_do(_apply_replace_audio.bind(video_clip, false, -1, 0.0))
	UndoManager.add_do(_restore_clip.bind(audio_clip))

	UndoManager.add_undo(_delete.bind(audio_clip))
	UndoManager.add_undo(_apply_replace_audio.bind(video_clip, previous_ato_active, previous_ato_file, previous_ato_offset))
	UndoManager.add_undo(EffectsHandler._set_fade.bind(video_clip, false, previous_fade_audio))
	UndoManager.add_undo(_set_clip_mute.bind(video_clip.effects, previous_is_muted))
	for track_index: int in range(target_track, current_track_count - 1, -1):
		UndoManager.add_undo(TrackLogic._remove_track.bind(track_index))
	UndoManager.commit_action()
	return true


func _set_audio_stream(effects: ClipEffects, stream_index: int) -> void:
	effects.audio_stream_index = stream_index
	Project.unsaved_changes = true
	updated.emit.call_deferred()
	EditorCore.set_frame_nr(EditorCore.frame_nr)


func _set_fade(clip: ClipData, is_visual: bool, fade: Vector2i) -> void:
	if is_visual:
		clip.effects.fade_visual = fade
	else:
		clip.effects.fade_audio = fade
	Project.unsaved_changes = true
	updated.emit.call_deferred()


func _set_transitions(clip: ClipData, transition_left: Effect, transition_right: Effect) -> void:
	clip.effects.transition_left = transition_left
	clip.effects.transition_right = transition_right
	Project.unsaved_changes = true
	EffectsHandler.effects_updated.emit()


#--- Helpers ---

func _create_default_transition() -> Effect:
	if EffectsHandler.transition_instances.has("fade"):
		var default_transition: Effect = EffectsHandler.transition_instances["fade"].deep_copy()
		default_transition.set_default_keyframe()
		return default_transition
	return null


func _create_default_effects(file_type: int, file_id: int = -1, file_data: FileData = null) -> ClipEffects:
	var effects: ClipEffects = ClipEffects.new()
	if file_type == Type.COLOR:
		effects.color_effect = _create_default_color_effect(file_id, file_data)
	if file_type & Type.GROUP_VISUAL:
		var resolution: Vector2i = Project.get_resolution()
		var transform_effect: Effect = (load(Library.EFFECT_VISUAL_TRANSFORM) as Effect).deep_copy()
		for param: EffectParam in transform_effect.params:
			if param.id == "pivot":
				param.default_value = Vector2i(resolution / 2.0)

		transform_effect.set_default_keyframe()
		if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and transform_effect.has_curve_params():
			transform_effect.enable_curve_keyframes()
		effects.video.append(transform_effect)
		if file_type == Type.SCENE and file_id != -1:
			var raw_scene_data: Variant = FileLogic.data.get(file_id)
			var scene_module_data: GoZenModuleScene = raw_scene_data as GoZenModuleScene if raw_scene_data is GoZenModuleScene else null
			if not scene_module_data and file_data and file_data.path.begins_with("temp://scene#"):
				scene_module_data = FileLogic.get_module_scene_from_path(file_data.path)
			var scene_effect: Effect = Effect.new()
			scene_effect.id = "scene_effect_params"
			scene_effect.nickname = tr("Scene Parameters")
			if scene_module_data:
				scene_effect.custom_ui = scene_module_data.custom_ui.duplicate(false)
				for param: EffectParam in scene_module_data.params:
					scene_effect.params.append(param.duplicate(true))
			scene_effect.set_default_keyframe()
			if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and scene_effect.has_curve_params():
				scene_effect.enable_curve_keyframes()
			effects.video.append(scene_effect)
	if file_type & Type.GROUP_AUDIO:
		var volume_effect: Effect = (load(Library.EFFECT_AUDIO_VOLUME) as Effect).deep_copy()
		volume_effect.set_default_keyframe()
		if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and volume_effect.has_curve_params():
			volume_effect.enable_curve_keyframes()
		effects.audio.append(volume_effect)
	effects.transition_left = _create_default_transition()
	effects.transition_right = _create_default_transition()
	return effects


func _create_default_color_effect(file_id: int = -1, file_data: FileData = null) -> Effect:
	var color_effect: Effect = (load(Library.EFFECT_COLOR) as Effect).deep_copy()
	var initial_color: Color = Color.WHITE
	if file_id != -1:
		var raw_color: Variant = FileLogic.data.get(file_id)
		if raw_color is Color:
			initial_color = raw_color as Color
		else:
			var target_file: FileData = file_data if file_data else FileLogic.get_data(file_id)
			if target_file and target_file.path.contains("#"):
				initial_color = Color.from_string(target_file.path.get_slice("#", 1), Color.WHITE)
	color_effect.change_default_param("color_1", initial_color)
	EffectsHandler._apply_param_exceptions(color_effect)
	color_effect.set_default_keyframe()
	if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and color_effect.has_curve_params():
		color_effect.enable_curve_keyframes()
	return color_effect


func clear_selection() -> void:
	active_clips.clear()
	selected.emit(null)



#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
