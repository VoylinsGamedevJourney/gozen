extends Node


signal on_show_editor_workspace
signal on_show_render_workspace
signal on_switch_workspace

signal switch_timeline_mode_select
signal switch_timeline_mode_split



func _input(event: InputEvent) -> void:
	if event.is_action_pressed("help"):
		PopupManager.open(PopupManager.CREDITS)

	if !Project.is_loaded or !PopupManager._open_popups.is_empty():
		return # EVERYTHING which is only allowed to open after the start screen goes below!

	# Check if in line edit or not:
	if _strict_input_check(event):
		return get_viewport().set_input_as_handled()

	if event.is_action_pressed("save_project", false, true):
		Project.save.call_deferred()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("save_project_as", false, true):
		Project.save_as()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("open_project", false, true):
		Project.open_project()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("import_files", false, true):
		FileLogic.open_import_files_dialog()
		get_viewport().set_input_as_handled()

	if event.is_action_pressed("breakpoint", true):
		breakpoint
	elif event.is_action_pressed("ui_paste") and Project.is_loaded:
		var focus_owner: Control = get_viewport().gui_get_focus_owner()
		if focus_owner is LineEdit or focus_owner is TextEdit:
			return
		await clipboard_paste()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_undo", false, true) and UndoManager.has_undo():
		if !UndoManager.undo():
			_error("Couldn't undo!")
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_redo", false, true) and UndoManager.has_redo():
		if !UndoManager.redo():
			_error("Couldn't redo!")
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("switch_workspace"):
		if RenderManager.encoder == null or !RenderManager.encoder.is_open():
			switch_workspace()
		get_viewport().set_input_as_handled()


func _strict_input_check(event: InputEvent) -> bool:
	var focus_owner: Control = get_viewport().gui_get_focus_owner()
	if focus_owner is LineEdit:
		var line_edit: LineEdit = focus_owner
		if line_edit.is_editing():
			return false
	elif focus_owner is TextEdit:
		return false

	if event.is_action_pressed("open_marker_popup", false, true):
		PopupManager.open(PopupManager.MARKER)
		return true
	elif event.is_action_pressed("timeline_play_pause", false, true):
		EditorCore.on_play_pressed()
		return true
	elif event.is_action_pressed("timeline_mode_select", false, true):
		switch_timeline_mode_select.emit()
		return true
	elif event.is_action_pressed("timeline_mode_split", false, true):
		switch_timeline_mode_split.emit()
		return true
	elif event.is_action_pressed("focus_on_playhead", false, true):
		Timeline.focus_on_playhead()
		return true
	elif event.is_action_pressed("timeline_zoom_in", false, true):
		if event is InputEventMouseButton: return false
		Timeline.set_zoom(Timeline.zoom * 1.2)
		return true
	elif event.is_action_pressed("timeline_zoom_out", false, true):
		if event is InputEventMouseButton: return false
		Timeline.set_zoom(Timeline.zoom / 1.2)
		return true
	elif event.is_action_pressed("timeline_zoom_full", false, true):
		Timeline.zoom_to_fit()
		return true
	elif event.is_action_pressed("open_command_bar"):
		if not OS.has_feature("lite"):
			PopupManager.open(PopupManager.COMMAND_BAR)
		return true
	elif event.is_action_pressed("next_frame", true, true):
		EditorCore.frame_nr = clampi(EditorCore.frame_nr + 1, 0, Project.data.timeline_end)
		return true
	elif event.is_action_pressed("prev_frame", true, true):
		EditorCore.frame_nr = clampi(EditorCore.frame_nr - 1, 0, Project.data.timeline_end)
		return true
	elif event.is_action_pressed("render_region_in", false, true):
		Project.set_render_region_in(EditorCore.frame_nr)
		return true
	elif event.is_action_pressed("render_region_out", false, true):
		Project.set_render_region_out(EditorCore.frame_nr)
		return true
	elif event.is_action_pressed("slip_clip_left", true, true):
		ClipLogic.slip_selected_clips(-1)
		return true
	elif event.is_action_pressed("slip_clip_right", true, true):
		ClipLogic.slip_selected_clips(1)
		return true
	elif event.is_action_pressed("go_to_first_frame", true, true):
		EditorCore.frame_nr = 0
		Timeline.focus_on_playhead()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("go_to_last_frame", true, true):
		EditorCore.frame_nr = Project.data.timeline_end
		Timeline.focus_on_playhead()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("toggle_fullscreen", false, true):
		PopupManager.open(PopupManager.FULLSCREEN_PREVIEW)
		return true
	elif event.is_action_pressed("speed_up_playback", false, true):
		EditorCore.playback_speed_increase()
		return true
	elif event.is_action_pressed("speed_down_playback", false, true):
		EditorCore.playback_speed_decrease()
		return true
	return false


func show_editor_workspace() -> void:
	on_show_editor_workspace.emit()


func show_render_workspace() -> void:
	on_show_render_workspace.emit()


func switch_workspace() -> void:
	on_switch_workspace.emit()


func clipboard_paste() -> void:
	# Check for clip(s).
	if !ClipLogic.copied_clips.is_empty() and WorkspaceManager.is_panel_mouse_focused("Timeline"):
		ClipLogic.paste_copied_clips()
	elif WorkspaceManager.is_panel_mouse_focused("FilePanel") or WorkspaceManager.is_panel_mouse_focused("Timeline"):
		await clipboard_try_paste_file()


func clipboard_try_paste_file() -> void:
	# Check for image.
	if DisplayServer.clipboard_has_image():
		var image: Image = DisplayServer.clipboard_get_image()
		if image != null and not image.is_empty():
			var file: FileData = FileLogic.paste_image(image)
			if Timeline.is_mouse_over and file:
				var free_region: Vector2i = TrackLogic.get_free_region(Timeline.mouse_track, Timeline.mouse_frame)
				var available_duration: int = free_region.y - Timeline.mouse_frame
				if available_duration > 0:
					var request: RequestClipAdd = RequestClipAdd.new()
					request.file = file
					request.type = file.type
					request.track = Timeline.mouse_track
					request.frame = Timeline.mouse_frame
					request.duration = mini(file.duration, available_duration)
					ClipLogic.add([request])
			return

	# Check for file paths.
	var raw_paths: PackedStringArray = DisplayServer.clipboard_get().split('\n')
	var valid_paths: Array[String] = []
	for path: String in raw_paths:
		var clean_path: String = path.strip_edges().replace('"', '')

		if clean_path.begins_with("file://"):
			clean_path = clean_path.trim_prefix("file://").uri_decode()

		if FileAccess.file_exists(clean_path):
			valid_paths.append(clean_path)

	if !valid_paths.is_empty():
		await FileLogic.dropped(valid_paths)


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
