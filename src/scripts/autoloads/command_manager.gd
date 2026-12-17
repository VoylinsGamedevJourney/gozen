extends Node

var commands: Array[String] = [] ## Localized strings.
var base_commands: Array[String] = [] ## Non-localized strings.

var calls: Array[Callable] = []
var actions: Array[String] = []



func _ready() -> void:
	if OS.has_feature("lite"):
		return # No commands for lite :p

	set_message_translation(false)
	register(Command.new(tr("Open editor settings"), PopupManager.open.bind(PopupManager.EDITOR_SETTINGS), "open_settings"))
	register(Command.new(tr("Open project settings"), PopupManager.open.bind(PopupManager.PROJECT_SETTINGS), "open_project_settings"))
	register(Command.new(tr("Open module manager"), PopupManager.open.bind(PopupManager.MODULE_MANAGER), ""))

	register(Command.new(tr("Switch to Edit workspace"), InputManager.show_editor_workspace, ""))
	register(Command.new(tr("Switch to Render workspace"), InputManager.show_render_workspace, ""))
	register(Command.new(tr("Switch workspace"), InputManager.switch_workspace, "switch_workspace"))
	register(Command.new(tr("Toggle tab titles"), WorkspaceManager.toggle_tab_titles, ""))

	register(Command.new(tr("Save project"), Project.save, "save_project"))
	register(Command.new(tr("Save project as"), Project.save_as, "save_project_as"))
	register(Command.new(tr("Open project"), Project.open_project, "open_project"))
	register(Command.new(tr("Archive project"), Project.archive_as, ""))

	register(Command.new(tr("Import files"), FileLogic.open_import_files_dialog, "import_files"))

	register(Command.new(tr("Add text file"), FileLogic.add.bind(["temp://text"]), ""))
	register(Command.new(tr("Add color file"), PopupManager.open.bind(PopupManager.COLOR_PICKER), ""))

	register(Command.new(tr("Play/Pause timeline"), EditorCore.on_play_pressed, "timeline_play_pause"))
	register(Command.new(tr("Focus on playhead"), Timeline.focus_on_playhead, "focus_on_playhead"))
	register(Command.new(tr("Zoom to fit timeline"), Timeline.zoom_to_fit, "timeline_zoom_full"))
	register(Command.new(tr("Select mode"), Timeline.set_state.bind(Timeline.State.SELECT), "timeline_mode_select"))
	register(Command.new(tr("Split mode"), Timeline.set_state.bind(Timeline.State.SPLIT), "timeline_mode_split"))

	register(Command.new(tr("Next frame"), EditorCore.next_frame, "next_frame"))
	register(Command.new(tr("Previous frame"), EditorCore.previous_frame, "prev_frame"))
	register(Command.new(tr("Set render region in"), Project.set_render_region_in, "render_region_in"))
	register(Command.new(tr("Set render region out"), Project.set_render_region_out, "render_region_out"))

	register(Command.new(tr("Jump to frame"), PopupManager.open.bind(PopupManager.JUMP_TO_FRAME), ""))
	register(Command.new(tr("Jump to time"), PopupManager.open.bind(PopupManager.JUMP_TO_TIME), ""))

	register(Command.new(tr("Split clips at playhead"), Timeline.split_clips_at, "split_clips_at_playhead"))
	register(Command.new(tr("Copy selected clips"), ClipLogic.copy_selected_clips, "ui_copy"))
	register(Command.new(tr("Cut selected clips"), ClipLogic.cut_selected_clips, "ui_cut"))
	register(Command.new(tr("Paste clips"), InputManager.clipboard_paste, "ui_paste"))
	register(Command.new(tr("Delete selected clips"), ClipLogic.delete_selected_clips, "delete_clips"))
	register(Command.new(tr("Duplicate selected clips"), ClipLogic.duplicate_selected_clips, "duplicate_selected_clips"))

	register(Command.new(tr("Group selected clips"), ClipLogic.group_selected_clips, "group_clips"))
	register(Command.new(tr("Ungroup selected clips"), ClipLogic.ungroup_selected_clips, "ungroup_clips"))

	register(Command.new(tr("Trim clips to start"), Timeline.trim_clips_to_start, "trim_to_clip_start"))
	register(Command.new(tr("Trim clips to end"), Timeline.trim_clips_to_end, "trim_to_clip_end"))

	register(Command.new(tr("Slip clips left"), ClipLogic.slip_selected_clips.bind(-1), "slip_clip_left"))
	register(Command.new(tr("Slip clips right"), ClipLogic.slip_selected_clips.bind(1), "slip_clip_right"))

	register(Command.new(tr("Ripple delete selected clips"), ClipLogic.ripple_delete_selected_clips, "ripple_delete_clips"))
	register(Command.new(tr("Ripple delete selected clips (all tracks)"), ClipLogic.ripple_delete_selected_clips_all_tracks, "ripple_delete_clips_all_tracks"))
	register(Command.new(tr("Ripple trim clips to start"), Timeline.ripple_trim_clips_to_start, "ripple_trim_to_clip_start"))
	register(Command.new(tr("Ripple trim clips to end"), Timeline.ripple_trim_clips_to_end, "ripple_trim_to_clip_end"))

	register(Command.new(tr("Add track"), TrackLogic.add_track_to_end, ""))
	register(Command.new(tr("Clear selection"), ClipLogic.clear_selection, ""))

	register(Command.new(tr("Undo"), UndoManager.undo, "ui_undo"))
	register(Command.new(tr("Redo"), UndoManager.redo, "ui_redo"))
	register(Command.new(tr("Undo/redo history"), UndoManager.open_history, ""))

	register(Command.new(tr("Increase playback speed"), EditorCore.playback_speed_increase, "speed_up_playback"))
	register(Command.new(tr("Decrease playback speed"), EditorCore.playback_speed_decrease, "speed_down_playback"))

	register(Command.new(tr("Open marker popup"), PopupManager.open.bind(PopupManager.MARKER), "open_marker_popup"))
	register(Command.new(tr("About GoZen"), PopupManager.open.bind(PopupManager.CREDITS), "help"))

	register(Command.new(tr("Toggle fullscreen preview"), PopupManager.open.bind(PopupManager.FULLSCREEN_PREVIEW), "toggle_fullscreen"))
	set_message_translation(true)
	_localize_commands()

	Settings.on_localization_updated.connect(_localize_commands)


func _localize_commands() -> void:
	for i: int in commands.size(): commands[i] = tr(base_commands[i])


#--- Command registering ---

func register(cmd: Command) -> void:
	commands.append(tr(cmd.command))
	base_commands.append(cmd.command) # Has to be the original English translation.

	calls.append(cmd.callable)
	actions.append(cmd.action)


#--- Getters ---

func get_text(index: int) -> String:   return ("%s [%s]" % [commands[index], actions[index]]).replace(' []', '')
func get_call(index: int) -> Callable: return calls[index]
func get_action(index: int) -> String: return actions[index]


func get_sorted_indexes() -> Array[int]:
	var data: Array[int] = []
	for index: int in commands.size(): data.append(index)

	data.sort_custom(func(a: int, b: int) -> bool:
			return commands[a].naturalcasecmp_to(commands[b]) < 0)
	return data



class Command:
	var command: StringName
	var callable: Callable
	var action: StringName


	func _init(_command: StringName, _callable: Callable, _action: StringName) -> void:
		command = _command
		callable = _callable
		action = _action
