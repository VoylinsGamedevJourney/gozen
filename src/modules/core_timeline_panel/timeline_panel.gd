extends PanelContainer


enum PopupAction {
	# Clip options.
	CLIP_DELETE, CLIP_RIPPLE_DELETE, CLIP_RIPPLE_DELETE_ALL_TRACKS,
	CLIP_SPLIT, CLIP_SPLIT_AT_PLAYHEAD, CLIP_REPLACE_AUDIO, CLIP_UNLINK_AUDIO, CLIP_AUTO_CUT,
	CLIP_CHANGE_SPEED, CLIP_RESET_SPEED,
	CLIP_TOGGLE_VISIBLE, CLIP_TOGGLE_MUTE,
	CLIP_GROUP, CLIP_UNGROUP,
	# Clips options (multi-selection).
	CLIPS_MUTE_ALL, CLIPS_HIDE_ALL, CLIPS_DELETE_ALL,
	# Empty space / create clip options.
	CREATE_TEXT_CLIP, CREATE_COLOR_CLIP,
	# Track options.
	REMOVE_EMPTY_SPACE, REMOVE_EMPTY_SPACE_ALL_TRACKS, TRACK_ADD_UP, TRACK_ADD_DOWN, TRACK_REMOVE, TRACK_TOGGLE_VISIBLE,
	TRACK_TOGGLE_MUTE, TRACK_TOGGLE_LOCK }


const TRACK_HEIGHT_LIMIT: Vector2 = Vector2i(34, 100)

const RESIZE_HANDLE_WIDTH: int = 5
const RESIZE_CLIP_MIN_WIDTH: float = 14

const ZOOM_MIN: float = 0.001
const ZOOM_MAX: float = 200.0
const ZOOM_STEP: float = 1.1

const SAFE_ZONE: int = 200
const DRAG_START_THRESHOLD_PX: float = 10.0 ## How many px does the mouse need to move to treat it as a drag?

const EDGE_SCROLL_MARGIN: float = 40.0
const EDGE_SCROLL_MIN_SPEED: float = 80.0
const EDGE_SCROLL_MAX_SPEED: float = 350.0

# Trackpad stuff.
const PAN_TRACK_HEIGHT_THRESHOLD: float = 0.5
const PAN_ZOOM_DELTA_CLAMP: float = 3.0


@export var mode_panel: PanelContainer
@export var button_select: TextureButton
@export var button_split: TextureButton
@export var button_snap: TextureButton
@export var button_group: TextureButton

@export var scroll_timeline: ScrollContainer
@export var scroll_timestamp: ScrollContainer


@onready var draw_track_lines: Control = $TrackLinesDraw
@onready var draw_clips: Control = $ClipsDraw
@onready var draw_preview: Control = $PreviewDraw
@onready var draw_mode: Control = $ModeDraw
@onready var draw_playhead: Control = $PlayheadDraw
@onready var draw_box_selection: Control = $BoxSelectionDraw
@onready var draw_markers: Control = $MarkersDrawn


var right_click_track: int
var right_click_frame: int
var right_click_clip: ClipData = null

var pressed_clip: ClipData = null

var _last_press_pos: Vector2 = Vector2()

var _update_clips: bool = true
var _last_mouse_button: int = MOUSE_BUTTON_NONE

var _drop_track_idx: int = -1
var _drop_frame_nr: int = -1

var _pan_track_height_speed: float = 0.0
var _edge_scroll_speed: float = 0.0



func _ready() -> void:
	Project.project_ready.connect(_project_ready)
	Project.framerate_changed.connect(draw_all)

	Timeline.draw_requested.connect(draw_all)
	Timeline.state_changed.connect(_on_state_changed)
	Timeline.scroll_changed.connect(draw_all.unbind(1))
	Timeline.zoom_changed.connect(draw_all.unbind(1))

	Settings.on_module_setting_changed.connect(_on_module_setting_changed)

	EditorCore.visual_frame_changed.connect(draw_playhead.queue_redraw)

	FileLogic.files_dropped_and_loaded.connect(_on_files_dropped_and_loaded)
	FileLogic.request_drop_folder.connect(_on_request_drop_folder)

	MarkerLogic.added.connect(draw_markers.queue_redraw.unbind(1))
	MarkerLogic.removed.connect(draw_markers.queue_redraw.unbind(1))
	MarkerLogic.updated.connect(draw_markers.queue_redraw.unbind(1))
	MarkerLogic.moving.connect(draw_markers.queue_redraw)

	ClipLogic.added.connect(draw_clips.queue_redraw.unbind(1))
	ClipLogic.deleted.connect(_on_clip_deleted)
	ClipLogic.updated.connect(draw_clips.queue_redraw)
	TrackLogic.updated.connect(_on_tracks_updated)

	EffectsHandler.effects_updated.connect(draw_clips.queue_redraw)

	get_window().size_changed.connect(_redraw_on_change)

	set_drag_forwarding(_get_drag_data, _can_drop_data, _drop_data)
	_show_hide_mode_bar()
	_update_scroll_horizontal_by_default()
	_on_state_changed(Timeline.current_state)


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END and Timeline.current_state in [Timeline.State.MOVING, Timeline.State.DROPPING]:
		Timeline.current_state = Timeline.State.SELECT
		Timeline.draggable = null
		draw_clips.queue_redraw()
		draw_preview.queue_redraw()


func _process(delta: float) -> void:
	if not Project.is_loaded or not is_visible_in_tree():
		_edge_scroll_speed = 0.0
		return
	elif Timeline.current_state not in [Timeline.State.MOVING, Timeline.State.RESIZING, Timeline.State.SPEEDING]:
		if Timeline.current_state != Timeline.State.DROPPING:
			_edge_scroll_speed = 0.0
			return

	var viewport_mouse: Vector2 = scroll_timeline.get_local_mouse_position()
	var viewport_width: float = scroll_timeline.size.x
	var viewport_height: float = scroll_timeline.size.y
	if Timeline.current_state == Timeline.State.DROPPING:
		if not Rect2(Vector2.ZERO, scroll_timeline.size).has_point(viewport_mouse):
			_edge_scroll_speed = 0.0
			return
	elif viewport_mouse.y < -30.0 or viewport_mouse.y > viewport_height + 30.0:
		_edge_scroll_speed = 0.0
		return

	var scroll_velocity: float = 0.0
	if viewport_mouse.x < EDGE_SCROLL_MARGIN:
		scroll_velocity = -lerpf(
				EDGE_SCROLL_MIN_SPEED,
				EDGE_SCROLL_MAX_SPEED,
				clampf((EDGE_SCROLL_MARGIN - viewport_mouse.x) / EDGE_SCROLL_MARGIN, 0.0, 1.0))
	elif viewport_mouse.x > viewport_width - EDGE_SCROLL_MARGIN:
		scroll_velocity = lerpf(
				EDGE_SCROLL_MIN_SPEED,
				EDGE_SCROLL_MAX_SPEED,
				clampf((viewport_mouse.x - (viewport_width - EDGE_SCROLL_MARGIN)) / EDGE_SCROLL_MARGIN, 0.0, 1.0))

	if is_zero_approx(scroll_velocity):
		_edge_scroll_speed = 0.0
		return

	_edge_scroll_speed += scroll_velocity * delta
	var scroll_step: int = int(_edge_scroll_speed)
	if scroll_step == 0:
		return
	_edge_scroll_speed -= float(scroll_step)

	var max_scroll: int = maxi(0, int(size.x - viewport_width))
	var new_scroll_horizontal: int = clampi(scroll_timeline.scroll_horizontal + scroll_step, 0, max_scroll)
	if new_scroll_horizontal == scroll_timeline.scroll_horizontal:
		return

	scroll_timeline.scroll_horizontal = new_scroll_horizontal
	scroll_timestamp.scroll_horizontal = new_scroll_horizontal
	Timeline.scroll_x = new_scroll_horizontal
	if Timeline.current_state == Timeline.State.MOVING and Timeline.draggable != null:
		Timeline.drop_valid = Timeline.can_move_clips(get_track_from_mouse(), get_frame_from_mouse(), SAFE_ZONE)
		draw_clips.queue_redraw()
		draw_preview.queue_redraw()
	elif Timeline.current_state == Timeline.State.DROPPING and Timeline.draggable != null:
		var split_flags: Array[bool] = _get_drop_split_flags()
		Timeline.drop_valid = Timeline.can_drop_new_clips(
				get_track_from_mouse(), get_frame_from_mouse(), SAFE_ZONE, split_flags[0], split_flags[1])
		draw_clips.queue_redraw()
		draw_preview.queue_redraw()
	elif Timeline.current_state in [Timeline.State.RESIZING, Timeline.State.SPEEDING] and Timeline.resize_target != null:
		_handle_resize_motion(get_local_mouse_position())
		draw_preview.queue_redraw()


func _enter_tree() -> void:
	_sync_and_redraw.call_deferred()


func _sync_and_redraw() -> void:
	if Project.is_loaded:
		_update_track_height(Settings.get_module_setting("core_timeline_panel", "track_height", TRACK_HEIGHT_LIMIT.x) as float)
		draw_all()


#--- INPUT HANDLING ---

func _gui_input(event: InputEvent) -> void:
	if Project.is_loaded:

		if event is InputEventMouseButton:
			_on_gui_input_mouse_button(event as InputEventMouseButton)
		elif event is InputEventMouseMotion:
			_on_gui_input_mouse_motion(event as InputEventMouseMotion)
		elif event is InputEventMagnifyGesture:
			_on_gui_input_magnify_gesture(event as InputEventMagnifyGesture)
		elif event is InputEventPanGesture:
			_on_gui_input_pan_gesture(event as InputEventPanGesture)
		_unhandled_input(event)


func _unhandled_input(event: InputEvent) -> void:
	if not PopupManager._open_popups.is_empty():
		return

	var focus: Control = get_window().gui_get_focus_owner()
	if not is_visible_in_tree() or not Project.is_loaded or focus is LineEdit or focus is TextEdit:
		return

	if event is InputEventKey and (event as InputEventKey).keycode in [KEY_CTRL, KEY_META]:
		if Timeline.current_state == Timeline.State.SPLIT:
			draw_mode.queue_redraw()

	if event.is_action_pressed("split_clips_at_playhead", false, true):
		Timeline.split_clips_at(EditorCore.frame_nr)
	elif event.is_action_pressed("ui_cancel"):
		if not PopupManager._open_popups.is_empty():
			return
		if Timeline.current_state in [Timeline.State.MOVING, Timeline.State.DROPPING]:
			return
		ClipLogic.clear_selection()
		if Timeline.current_state == Timeline.State.SCRUBBING:
			EditorCore.finish_scrub() # The release won't end it anymore after the state change.
		Timeline.current_state = Timeline.State.SELECT
		_on_ui_cancel()

	if event.is_action_pressed("timeline_zoom_in", false, true):
		if event is not InputEventMouseButton:
			Timeline.set_zoom(Timeline.zoom * 1.2)
			return
	elif event.is_action_pressed("timeline_zoom_out", false, true):
		if event is not InputEventMouseButton:
			Timeline.set_zoom(Timeline.zoom / 1.2)
			return

	if scroll_timeline.get_global_rect().has_point(get_global_mouse_position()):
		if event.is_action_pressed("ui_copy", false, true):
			ClipLogic.copy_selected_clips()
			accept_event()
		elif event.is_action_pressed("ui_cut", false, true):
			ClipLogic.cut_selected_clips()
			accept_event()
		elif event.is_action_pressed("ripple_delete_clips_all_tracks", false, true):
			ClipLogic.ripple_delete_all_tracks(ClipLogic.active_clips)
			accept_event()
		elif event.is_action_pressed("ripple_delete_clips", false, true):
			ClipLogic.ripple_delete(ClipLogic.active_clips)
		elif event.is_action_pressed("delete_clips", false, true):
			ClipLogic.delete(ClipLogic.active_clips)
		elif event.is_action_pressed("duplicate_selected_clips", false, false):
			var duplicate_files: bool = not (event is InputEventKey and (event as InputEventKey).shift_pressed)
			var failed_dupes: int = ClipLogic.duplicate_clips(ClipLogic.active_clips, duplicate_files)
			if failed_dupes > 0:
				var popup: Control = PopupManager.get_popup(PopupManager.DUPLICATION_ERROR)
				popup.call("set_data", failed_dupes)
			draw_clips.queue_redraw()
			accept_event()
		elif event.is_action_pressed("split_clips_at_mouse", false, true):
			Timeline.split_clips_at(get_frame_from_mouse())
		elif event.is_action_pressed("ripple_trim_to_clip_start", false, true):
			Timeline.ripple_trim_clips_to_start()
			accept_event()
		elif event.is_action_pressed("ripple_trim_to_clip_end", false, true):
			Timeline.ripple_trim_clips_to_end()
			accept_event()
		elif event.is_action_pressed("trim_to_clip_start", false, true):
			Timeline.trim_clips_to_start()
			accept_event()
		elif event.is_action_pressed("trim_to_clip_end", false, true):
			Timeline.trim_clips_to_end()
			accept_event()
		elif event.is_action_pressed("remove_empty_space_all_tracks", false, true):
			var track_index: int = get_track_from_mouse()
			var frame_nr: int = get_frame_from_mouse()
			if not TrackLogic.get_clip_at_overlap(track_index, frame_nr):
				remove_empty_space_all_tracks_at(track_index, frame_nr)
				accept_event()
		elif event.is_action_pressed("remove_empty_space", false, true):
			var track_index: int = get_track_from_mouse()
			var frame_nr: int = get_frame_from_mouse()
			if not TrackLogic.get_clip_at_overlap(track_index, frame_nr):
				remove_empty_space_at(track_index, frame_nr)
				accept_event()
		elif event.is_action_pressed("group_clips", false, true):
			ClipLogic.group_clips(ClipLogic.active_clips)
			accept_event()
		elif event.is_action_pressed("ungroup_clips", false, true):
			ClipLogic.ungroup_clips(ClipLogic.active_clips)
			accept_event()


func _on_gui_input_mouse_button(event: InputEventMouseButton) -> void:
	_last_mouse_button = event.button_index
	if event.is_command_or_control_pressed() and event.shift_pressed and event.pressed:
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_LEFT]:
			var new_height: float = Settings.get_module_setting("core_timeline_panel", "track_height", TRACK_HEIGHT_LIMIT.x) + 2.0
			Settings.set_module_setting(
					"core_timeline_panel",
					"track_height",
					clampf(new_height, TRACK_HEIGHT_LIMIT.x, TRACK_HEIGHT_LIMIT.y))
			return accept_event()
		elif event.button_index in [MOUSE_BUTTON_WHEEL_DOWN, MOUSE_BUTTON_WHEEL_RIGHT]:
			var new_height: float = Settings.get_module_setting("core_timeline_panel", "track_height", TRACK_HEIGHT_LIMIT.x) - 2.0
			Settings.set_module_setting(
					"core_timeline_panel",
					"track_height",
					clampf(new_height, TRACK_HEIGHT_LIMIT.x, TRACK_HEIGHT_LIMIT.y))
			return accept_event()

	if not event.is_command_or_control_pressed() and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT]:
		var scroll_factor: float = event.factor if event.factor > 0.0 else 1.0
		var scroll_direction: float = -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_LEFT else 1.0
		if scroll_timeline.scroll_horizontal_by_default:
			if OS.get_name() == "macOS" and event.shift_pressed:
				var vertical_scroll_step: float = scroll_timeline.scroll_vertical_custom_step
				if vertical_scroll_step <= 0.0:
					vertical_scroll_step = scroll_timeline.get_v_scroll_bar().page / 8.0
				scroll_timeline.scroll_vertical = maxi(0, scroll_timeline.scroll_vertical + roundi(scroll_direction * vertical_scroll_step * scroll_factor))
				return accept_event()
			elif not event.shift_pressed:
				var horizontal_scroll_step: float = scroll_timeline.scroll_horizontal_custom_step
				if horizontal_scroll_step <= 0.0:
					horizontal_scroll_step = scroll_timeline.get_h_scroll_bar().page / 8.0
				scroll_timeline.scroll_horizontal = maxi(0, scroll_timeline.scroll_horizontal + roundi(scroll_direction * horizontal_scroll_step * scroll_factor))
				return accept_event()
		elif OS.get_name() == "macOS" and event.shift_pressed:
			var horizontal_scroll_step: float = scroll_timeline.scroll_horizontal_custom_step
			if horizontal_scroll_step <= 0.0:
				horizontal_scroll_step = scroll_timeline.get_h_scroll_bar().page / 8.0
			scroll_timeline.scroll_horizontal = maxi(0, scroll_timeline.scroll_horizontal + roundi(scroll_direction * horizontal_scroll_step * scroll_factor))
			return accept_event()

	if event.is_action_pressed("timeline_zoom_in", false, true):
		return zoom_at_mouse(ZOOM_STEP)
	elif event.is_action_pressed("timeline_zoom_out", false, true):
		return zoom_at_mouse(1.0 / ZOOM_STEP)

	if Timeline.current_state == Timeline.State.SPLIT:
		if event.is_pressed() and event.button_index == MOUSE_BUTTON_LEFT:
			var mouse_pos: Vector2 = event.position
			var frame: int = get_frame_from_mouse(mouse_pos)
			if event.is_command_or_control_pressed():
				var was_snap: bool = Timeline.snap_enabled
				Timeline.snap_enabled = true
				var snap_delta: int = Timeline.find_snap_offset([frame], maxi(1, int(15.0 / Timeline.zoom)))
				Timeline.snap_enabled = was_snap
				frame += snap_delta
				mouse_pos.x = frame * Timeline.zoom

			var target: ClipData = _get_clip_on_mouse(mouse_pos)
			if target:
				Timeline.split_clip_at(target, frame)
			accept_event()
		return
	elif event.is_released() and event.button_index == MOUSE_BUTTON_LEFT:
		if Timeline.current_state == Timeline.State.SELECT: _commit_select(event.shift_pressed)
		elif Timeline.current_state == Timeline.State.FADING: _commit_current_fade()
		elif Timeline.current_state == Timeline.State.RESIZING: _commit_current_resize()
		elif Timeline.current_state == Timeline.State.SPEEDING: _commit_current_resize()
		elif Timeline.current_state == Timeline.State.SCRUBBING: EditorCore.finish_scrub()
		elif Timeline.current_state == Timeline.State.BOX_SELECTING: _commit_box_selection(event.is_command_or_control_pressed())
		_on_ui_cancel()
		accept_event()

	if event.is_pressed() and event.button_index == MOUSE_BUTTON_LEFT:
		pressed_clip = _get_clip_on_mouse(event.position)
		_last_press_pos = event.position

		Timeline.current_state = Timeline.State.SELECT
		Timeline.fade_target =   _get_fade_target(event.position)
		Timeline.resize_target = _get_resize_target(event.position)

		if Timeline.fade_target:
			Timeline.current_state = Timeline.State.FADING
			draw_clips.queue_redraw()
		elif Timeline.resize_target:
			if Timeline.group_enabled:
				var main_clip: ClipData = Timeline.resize_target.clip
				for grouped_clip: ClipData in ClipLogic.get_group_clips(main_clip):
					if TrackLogic.tracks[grouped_clip.track].is_locked:
						continue
					var matches_edge: bool = (
							grouped_clip.end == main_clip.end if Timeline.resize_target.is_end
							else grouped_clip.start == main_clip.start)
					if matches_edge:
						Timeline.resize_target.linked_clips.append(grouped_clip)
			Timeline.current_state = Timeline.State.SPEEDING if event.is_command_or_control_pressed() else Timeline.State.RESIZING
			draw_clips.queue_redraw()
		elif _last_mouse_button == MOUSE_BUTTON_LEFT and event.double_click and not pressed_clip and Settings.get_module_setting("core_timeline_panel", "double_click_remove_empty_space"):
			var mod: int = Settings.get_module_setting("core_timeline_panel", "delete_empty_modifier", KEY_NONE)
			if mod == KEY_NONE or (mod == KEY_CTRL and event.ctrl_pressed) or (mod == KEY_SHIFT and event.shift_pressed):
				remove_empty_space_at(get_track_from_mouse(event.position), get_frame_from_mouse(event.position))
				return
		elif not pressed_clip:
			if event.shift_pressed:
				var mouse_pos: Vector2 = event.position
				_start_box_select(mouse_pos, mouse_pos)
			else:
				var action: int = Settings.get_module_setting("core_timeline_panel", "empty_space_click_action", 0)
				if action == 0: # SEEK.
					Timeline.current_state = Timeline.State.SCRUBBING
					if EditorCore.is_playing: # Setting is_playing triggers a setter.
						EditorCore.is_playing = false
					EditorCore.scrub_to_frame(get_frame_from_mouse(event.position))
				if action == 1: # CLEAR_SELECTION.
					ClipLogic.active_clips.clear()
					ClipLogic.selected.emit(null)
		elif pressed_clip not in ClipLogic.active_clips:
			var clips_to_select: Array[ClipData] = ClipLogic.get_clips_to_select(pressed_clip)

			if not event.shift_pressed:
				ClipLogic.active_clips = clips_to_select
			else:
				for clip: ClipData in clips_to_select:
					if clip in ClipLogic.active_clips: continue
					ClipLogic.active_clips.append(clip)
			draw_clips.queue_redraw()
			ClipLogic.selected.emit(pressed_clip)
	elif event.is_pressed() and event.button_index == MOUSE_BUTTON_RIGHT:
		var popup: PopupMenu = PopupManager.create_menu()
		right_click_clip = _get_clip_on_mouse(event.position)
		right_click_track = get_track_from_mouse(event.position)
		right_click_frame = get_frame_from_mouse(event.position)

		var target_menu: PopupMenu = popup
		if right_click_clip:
			_add_popup_menu_items_clip(popup)
			popup.add_separator()
			if ClipLogic.active_clips.size() > 1:
				_add_clips_options_submenu(popup)
			var track_submenu: PopupMenu = PopupMenu.new()
			track_submenu.name = "TrackSubMenu"
			track_submenu.add_theme_constant_override("icon_max_width", 20)
			popup.add_child(track_submenu)
			popup.add_submenu_node_item(tr("Track options"), track_submenu)
			target_menu = track_submenu
			track_submenu.id_pressed.connect(_on_popup_menu_id_pressed)
		else:
			if ClipLogic.active_clips.size() > 1:
				_add_clips_options_submenu(popup)
				popup.add_separator()
			var free_region: Vector2i = TrackLogic.get_free_region(right_click_track, right_click_frame)
			var can_create_clip: bool = (
					not TrackLogic.tracks[right_click_track].is_locked
					and free_region.x != -1
					and (free_region.y - right_click_frame) > 0)
			popup.add_icon_item(load(Library.ICON_FILE_TEXT) as Icon, tr("Create text clip"), PopupAction.CREATE_TEXT_CLIP)
			popup.add_icon_item(load(Library.ICON_FILE_COLOR) as Icon, tr("Create color clip"), PopupAction.CREATE_COLOR_CLIP)
			if not can_create_clip:
				popup.set_item_disabled(popup.get_item_index(PopupAction.CREATE_TEXT_CLIP), true)
				popup.set_item_disabled(popup.get_item_index(PopupAction.CREATE_COLOR_CLIP), true)
			popup.add_separator()
			popup.add_item(tr("Remove empty space"), PopupAction.REMOVE_EMPTY_SPACE)
			Utils.set_menu_action_shortcut(popup, PopupAction.REMOVE_EMPTY_SPACE, "remove_empty_space")
			popup.add_item(tr("Remove empty space (all tracks)"), PopupAction.REMOVE_EMPTY_SPACE_ALL_TRACKS)
			Utils.set_menu_action_shortcut(popup, PopupAction.REMOVE_EMPTY_SPACE_ALL_TRACKS, "remove_empty_space_all_tracks")
			if _get_global_free_region(right_click_frame) == Vector2i(-1, -1) or TrackLogic.tracks[right_click_track].is_locked:
				popup.set_item_disabled(popup.get_item_index(PopupAction.REMOVE_EMPTY_SPACE_ALL_TRACKS), true)
			popup.add_separator(tr("Track options"))

		var track_data: TrackData = TrackLogic.tracks[right_click_track]

		target_menu.add_icon_item(load(Library.ICON_ADD) as Icon, tr("Add track above"), PopupAction.TRACK_ADD_UP)
		target_menu.add_icon_item(load(Library.ICON_ADD) as Icon, tr("Add track below"), PopupAction.TRACK_ADD_DOWN)
		if TrackLogic.tracks.size() != 1:
			target_menu.add_icon_item(load(Library.ICON_DELETE) as Icon, tr("Remove track"), PopupAction.TRACK_REMOVE)

		target_menu.add_separator()

		target_menu.add_check_item(tr("Hide track"), PopupAction.TRACK_TOGGLE_VISIBLE)
		target_menu.set_item_checked(target_menu.get_item_index(PopupAction.TRACK_TOGGLE_VISIBLE), !track_data.is_visible)

		target_menu.add_check_item(tr("Mute track"), PopupAction.TRACK_TOGGLE_MUTE)
		target_menu.set_item_checked(target_menu.get_item_index(PopupAction.TRACK_TOGGLE_MUTE), track_data.is_muted)

		if not OS.has_feature("lite"):
			target_menu.add_check_item(tr("Lock track"), PopupAction.TRACK_TOGGLE_LOCK)
			target_menu.set_item_checked(target_menu.get_item_index(PopupAction.TRACK_TOGGLE_LOCK), track_data.is_locked)

		popup.id_pressed.connect(_on_popup_menu_id_pressed)
		PopupManager.show_menu(popup)

	if event.is_pressed() and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		accept_event()
	get_window().gui_release_focus()


func _on_gui_input_mouse_motion(event: InputEventMouseMotion) -> void:
	Timeline.mouse_track = get_track_from_mouse(event.position)
	Timeline.mouse_frame = get_frame_from_mouse(event.position)

	if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
		scroll_timeline.scroll_horizontal = max(scroll_timeline.scroll_horizontal - event.relative.x, 0.0)

	var clip_on_mouse: ClipData = _get_clip_on_mouse(event.position)
	if clip_on_mouse:
		var nickname: String = FileLogic.get_data(clip_on_mouse.file).nickname
		if tooltip_text != nickname:
			tooltip_text = nickname
		if Timeline.hovered_clip != clip_on_mouse:
			Timeline.hovered_clip = clip_on_mouse
			draw_clips.queue_redraw()
	else:
		if tooltip_text != "" or Timeline.current_state != Timeline.State.SELECT:
			tooltip_text = ""
		if Timeline.hovered_clip != null:
			Timeline.hovered_clip = null
			draw_clips.queue_redraw()

	if Timeline.current_state == Timeline.State.SELECT:
		if Input.is_key_pressed(KEY_SHIFT) \
			and event.button_mask & MOUSE_BUTTON_MASK_LEFT \
			and event.position.distance_to(_last_press_pos) > DRAG_START_THRESHOLD_PX:
				_start_box_select(_last_press_pos, event.position)
		elif _get_fade_target(event.position) != null:
			mouse_default_cursor_shape = Control.CURSOR_CROSS
		elif _get_resize_target(event.position) != null:
			mouse_default_cursor_shape = Control.CURSOR_HSIZE
		elif clip_on_mouse:
			mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		else:
			mouse_default_cursor_shape = Control.CURSOR_ARROW
	elif Timeline.current_state == Timeline.State.SPLIT:
		mouse_default_cursor_shape = Control.CURSOR_IBEAM
		draw_mode.queue_redraw()
	elif Timeline.current_state == Timeline.State.FADING:
		_handle_fade_motion(event.position)
	elif Timeline.current_state == Timeline.State.SCRUBBING:
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			EditorCore.scrub_to_frame(get_frame_from_mouse(event.position))
		else:
			Timeline.current_state = Timeline.State.SELECT
			EditorCore.finish_scrub()
	elif Timeline.current_state == Timeline.State.BOX_SELECTING:
		Timeline.box_select_end = event.position
		mouse_default_cursor_shape = Control.CURSOR_CROSS
		draw_box_selection.queue_redraw()
	elif Timeline.current_state in [Timeline.State.RESIZING, Timeline.State.SPEEDING]:
		mouse_default_cursor_shape = Control.CURSOR_HSIZE
		_handle_resize_motion(event.position)
		draw_preview.queue_redraw()


func _on_gui_input_magnify_gesture(event: InputEventMagnifyGesture) -> void:
	if not is_equal_approx(event.factor, 1.0):
		zoom_at_mouse(event.factor)
	else:
		accept_event()


func _on_gui_input_pan_gesture(event: InputEventPanGesture) -> void:
	if not event.is_command_or_control_pressed():
		return

	var pan_delta: float = event.delta.y if absf(event.delta.y) >= absf(event.delta.x) else event.delta.x
	if event.shift_pressed:
		_pan_track_height_speed -= pan_delta
		var height_steps: int = int(_pan_track_height_speed / PAN_TRACK_HEIGHT_THRESHOLD)
		if height_steps != 0:
			_pan_track_height_speed -= float(height_steps) * PAN_TRACK_HEIGHT_THRESHOLD
			var current_height: float = Settings.get_module_setting("core_timeline_panel", "track_height", TRACK_HEIGHT_LIMIT.x)
			var new_height: float = clampf(current_height + (float(height_steps) * 2.0), TRACK_HEIGHT_LIMIT.x, TRACK_HEIGHT_LIMIT.y)
			Settings.set_module_setting("core_timeline_panel", "track_height", new_height)
		accept_event()
	elif not is_zero_approx(pan_delta):
		zoom_at_mouse(pow(ZOOM_STEP, clampf(-pan_delta, -PAN_ZOOM_DELTA_CLAMP, PAN_ZOOM_DELTA_CLAMP)))
	else:
		accept_event()


func _on_ui_cancel() -> void:
	pressed_clip = null
	Timeline.hovered_clip = null
	if Timeline.current_state not in [Timeline.State.SELECT, Timeline.State.SPLIT]:
		Timeline.current_state = Timeline.State.SELECT
	Timeline.draggable = null
	Timeline.fade_target = null
	Timeline.resize_target = null
	if Timeline.current_state == Timeline.State.SPLIT:
		mouse_default_cursor_shape = Control.CURSOR_IBEAM
	else:
		mouse_default_cursor_shape = Control.CURSOR_ARROW
	draw_all()


func _get_clip_on_mouse(mouse_pos: Vector2 = get_local_mouse_position()) -> ClipData:
	if mouse_pos.y >= TrackLogic.tracks.size() * Timeline.track_total_size:
		return null
	var frame: int = maxi(floori(mouse_pos.x / Timeline.zoom), 0)
	return TrackLogic.get_clip_at_overlap(get_track_from_mouse(mouse_pos), frame)


func _get_resize_target(mouse_pos: Vector2 = get_local_mouse_position()) -> Timeline.ResizeTarget:
	if mouse_pos.y >= TrackLogic.tracks.size() * Timeline.track_total_size:
		return null

	var track: int = get_track_from_mouse(mouse_pos)
	if TrackLogic.tracks[track].is_locked:
		return null

	var zoom: float = Timeline.zoom
	var mouse_x: float = mouse_pos.x
	var handle_width: float = RESIZE_HANDLE_WIDTH
	var best_target: Timeline.ResizeTarget = null
	var best_distance: float = handle_width + 1.0

	for clip: ClipData in TrackLogic.track_clips[track].clips:
		if (clip.duration * zoom) < 20.0:
			continue

		var start_x: float = clip.start * zoom
		var end_x: float = clip.end * zoom
		var start_distance: float = abs(mouse_x - start_x)
		var end_distance: float = abs(mouse_x - end_x)

		if start_distance <= handle_width and start_distance < end_distance:
			if start_distance < best_distance or (start_distance == best_distance and mouse_x >= start_x):
				best_distance = start_distance
				best_target = Timeline.ResizeTarget.new(clip, false, clip.start, clip.duration)

		if end_distance <= handle_width and end_distance <= start_distance:
			if end_distance < best_distance or (end_distance == best_distance and mouse_x <= end_x):
				best_distance = end_distance
				best_target = Timeline.ResizeTarget.new(clip, true, clip.start, clip.duration)

	return best_target


func _get_fade_target(mouse_pos: Vector2 = get_local_mouse_position()) -> Timeline.FadeTarget:
	if mouse_pos.y >= TrackLogic.tracks.size() * Timeline.track_total_size:
		return null

	var track: int = get_track_from_mouse(mouse_pos)
	if TrackLogic.tracks[track].is_locked:
		return null

	var zoom: float = Timeline.zoom
	var handle_size: float = 3.5 # FADE_HANDLE_SIZE
	for clip: ClipData in TrackLogic.track_clips[track].clips:
		if (clip.duration * zoom) < 20.0:
			continue

		var start_x: float = clip.start * zoom
		var end_x: float = clip.end * zoom
		var y_pos: float = clip.track * Timeline.track_total_size
		if clip.type & Type.GROUP_VISUAL:
			var corner_y: float = y_pos + Timeline.track_height
			var fade: Vector2 = clip.effects.fade_visual
			var in_x: float = clampf(start_x + fade.x * zoom - handle_size * 2.0, start_x, end_x - handle_size * 2.0)
			var out_x: float = clampf(end_x - fade.y * zoom, start_x, end_x - handle_size * 2.0)
			var in_rect: Rect2 = Rect2(in_x, corner_y - handle_size * 2, handle_size * 2, handle_size * 2)
			var out_rect: Rect2 = Rect2(out_x, corner_y - handle_size * 2, handle_size * 2, handle_size * 2)

			var has_in: bool = in_rect.grow(handle_size).has_point(mouse_pos)
			var has_out: bool = out_rect.grow(handle_size).has_point(mouse_pos)
			if has_in and has_out:
				if fade.x == 0 and fade.y > 0:
					return Timeline.FadeTarget.new(clip, true, true)
				elif fade.y == 0 and fade.x > 0:
					return Timeline.FadeTarget.new(clip, false, true)

				var in_dist: float = abs(mouse_pos.x - in_rect.get_center().x)
				var out_dist: float = abs(mouse_pos.x - out_rect.get_center().x)
				if out_dist < in_dist:
					return Timeline.FadeTarget.new(clip, true, true)
				else:
					return Timeline.FadeTarget.new(clip, false, true)
			elif has_in:
				return Timeline.FadeTarget.new(clip, false, true)
			elif has_out:
				return Timeline.FadeTarget.new(clip, true, true)

		if clip.type & Type.GROUP_AUDIO:
			var fade: Vector2 = clip.effects.fade_audio
			var corner_y: float = y_pos
			var in_x: float = clampf(start_x + fade.x * zoom - handle_size * 2.0, start_x, end_x - handle_size * 2.0)
			var out_x: float = clampf(end_x - fade.y * zoom, start_x, end_x - handle_size * 2.0)
			var in_rect: Rect2 = Rect2(in_x, corner_y, handle_size * 2, handle_size * 2)
			var out_rect: Rect2 = Rect2(out_x, corner_y, handle_size * 2, handle_size * 2)

			var has_in: bool = in_rect.grow(handle_size).has_point(mouse_pos)
			var has_out: bool = out_rect.grow(handle_size).has_point(mouse_pos)
			if has_in and has_out:
				if fade.x == 0 and fade.y > 0:
					return Timeline.FadeTarget.new(clip, true, false)
				elif fade.y == 0 and fade.x > 0:
					return Timeline.FadeTarget.new(clip, false, false)

				var in_dist: float = abs(mouse_pos.x - in_rect.get_center().x)
				var out_dist: float = abs(mouse_pos.x - out_rect.get_center().x)
				if out_dist < in_dist:
					return Timeline.FadeTarget.new(clip, true, false)
				else:
					return Timeline.FadeTarget.new(clip, false, false)
			elif has_in:
				return Timeline.FadeTarget.new(clip, false, false)
			elif has_out:
				return Timeline.FadeTarget.new(clip, true, false)
	return null


func _project_ready() -> void:
	_update_track_height(Settings.get_module_setting("core_timeline_panel", "track_height", TRACK_HEIGHT_LIMIT.x) as float)
	draw_all()


func _get_drag_data(_p: Vector2) -> Variant:
	if Timeline.current_state != Timeline.State.SELECT or not pressed_clip or TrackLogic.tracks[pressed_clip.track].is_locked or Input.is_key_pressed(KEY_SHIFT):
		return null
	if pressed_clip not in ClipLogic.active_clips:
		ClipLogic.active_clips = ClipLogic.get_clips_to_select(pressed_clip)
		draw_clips.queue_redraw()

	var data: Draggable = Draggable.new()
	var clips: Array[ClipData] = ClipLogic.active_clips.duplicate()
	var anchor_index: int = clips.find(pressed_clip)
	if anchor_index != -1:
		clips.remove_at(anchor_index)
		if clips.insert(0, pressed_clip):
			_error("Couldn't insert '%s' into clips!" % pressed_clip.id)
	for clip: ClipData in clips:
		data.ids.append(clip.id)
	data.mouse_offset = get_frame_from_mouse() - pressed_clip.start
	Timeline.current_state = Timeline.State.MOVING
	return data


func _can_drop_data(_pos: Vector2, data: Variant) -> bool:
	if data is RequestEffectDrag:
		var drag_data: RequestEffectDrag = data
		var clip_on_mouse: ClipData = _get_clip_on_mouse()
		if not clip_on_mouse:
			return false

		if drag_data.is_visual:
			if not (clip_on_mouse.type & Type.GROUP_VISUAL):
				return false
		elif not (clip_on_mouse.type & Type.GROUP_AUDIO):
			return false
		return true

	if data is not Draggable:
		draw_preview.queue_redraw()
		return false

	var result: bool
	Timeline.draggable = data
	if Timeline.draggable.is_file:
		Timeline.current_state = Timeline.State.DROPPING
		var split_flags: Array[bool] = _get_drop_split_flags()
		result = Timeline.can_drop_new_clips(
				get_track_from_mouse(), get_frame_from_mouse(), SAFE_ZONE, split_flags[0], split_flags[1])
	else:
		Timeline.current_state = Timeline.State.MOVING
		result = Timeline.can_move_clips(get_track_from_mouse(), get_frame_from_mouse(), SAFE_ZONE)
		draw_clips.queue_redraw()

	if _update_clips:
		draw_clips.queue_redraw()
		_update_clips = false
	elif not result:
		draw_clips.queue_redraw()
		_update_clips = true
	Timeline.drop_valid = result
	draw_preview.queue_redraw()
	return result


func _drop_data(_p: Vector2, data: Variant) -> void:
	if data is RequestEffectDrag:
		var drag_data: RequestEffectDrag = data
		var clip: ClipData = _get_clip_on_mouse()
		if clip:
			var new_effect: Effect = drag_data.effect.deep_copy()
			EffectsHandler.add_effect([clip], new_effect, drag_data.is_visual)
		return
	elif data is not Draggable or Timeline.current_state not in [Timeline.State.DROPPING, Timeline.State.MOVING]:
		return
	elif Timeline.draggable.is_file: # Creating new clips (ids are file ids!)
		var files_to_insert: Array[FileData] = []
		var file_ids: Array[int] = Timeline.draggable.ids
		var extra_files: Dictionary[int, FileData] = {}
		if Timeline.draggable.is_library:
			var resolved: Dictionary = FileLogic.resolve_library_drag(Timeline.draggable)
			file_ids = resolved["file_ids"] as Array[int]
			files_to_insert = resolved["new_files"] as Array[FileData]
			for new_file: FileData in files_to_insert:
				extra_files[new_file.id] = new_file
		if file_ids.is_empty():
			Timeline.draggable = null
			_update_clips = true
			draw_clips.queue_redraw()
			draw_preview.queue_redraw()
			return
		var requests: Array[RequestClipAdd] = _build_file_drop_requests(
				file_ids, Timeline.draggable.track_offset, Timeline.draggable.frame_offset, extra_files)
		ClipLogic.add(requests, files_to_insert)
	else: # Moving clips.
		var move_requests: Array[RequestClipMove] = []
		for clip_id: int in Timeline.draggable.ids:
			var clip: ClipData = ClipLogic.get_data(clip_id)
			var request: RequestClipMove = RequestClipMove.new()
			request.clip = clip
			request.offset_frame = Timeline.draggable.frame_offset
			request.offset_track = Timeline.draggable.track_offset
			move_requests.append(request)
		ClipLogic.move(move_requests)
	Timeline.draggable = null
	_update_clips = true
	draw_clips.queue_redraw()
	draw_preview.queue_redraw()


func _on_mouse_entered() -> void:
	Timeline.is_mouse_over = true
	if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_on_ui_cancel()
	draw_all()


func _on_mouse_exited() -> void:
	Timeline.is_mouse_over = false
	Timeline.hovered_clip = null
	await RenderingServer.frame_pre_draw
	draw_all()


func _on_snap_button_toggled(toggled: bool) -> void:
	button_snap.texture_normal = load(Library.ICON_SNAP_ON if toggled else Library.ICON_SNAP_OFF)
	Timeline.snap_enabled = toggled


func _on_group_button_toggled(toggled: bool) -> void:
	button_group.texture_normal = load(Library.ICON_LINK_ON if toggled else Library.ICON_LINK_OFF)
	Timeline.group_enabled = toggled


## This function is also used to handle speeding.
func _commit_current_resize() -> void:
	if Timeline.resize_target.delta != 0:
		var requests: Array[RequestClipResize] = []
		var target_clips: Array[ClipData] = [Timeline.resize_target.clip]
		target_clips.append_array(Timeline.resize_target.linked_clips)

		for target_clip: ClipData in target_clips:
			var request: RequestClipResize = RequestClipResize.new()
			request.clip = target_clip
			request.resize_amount = Timeline.resize_target.delta
			request.from_end = Timeline.resize_target.is_end
			requests.append(request)

		if Timeline.current_state == Timeline.State.SPEEDING:
			ClipLogic.change_speed(requests)
		else:
			ClipLogic.resize(requests)
	Timeline.resize_target = null
	draw_clips.queue_redraw()


func _commit_select(shift_pressed: bool) -> void:
	if pressed_clip and pressed_clip == _get_clip_on_mouse() and not shift_pressed:
		var group_clips: Array[ClipData] = ClipLogic.get_clips_to_select(pressed_clip)
		var different: bool = false
		if ClipLogic.active_clips.size() != group_clips.size():
			different = true
		else:
			for clip: ClipData in group_clips:
				if clip in ClipLogic.active_clips: continue
				different = true
				break

		if different:
			ClipLogic.active_clips = group_clips
			draw_clips.queue_redraw()
		ClipLogic.selected.emit(pressed_clip)


func _commit_current_fade() -> void:
	if Timeline.fade_target == null:
		return

	var clip: ClipData = Timeline.fade_target.clip
	var is_visual: bool = Timeline.fade_target.is_visual
	var has_both_fades: bool = clip.type == Type.VIDEO
	var new_fade: Vector2i = clip.effects.fade_visual if is_visual else clip.effects.fade_audio
	var old_fade: Vector2i = Timeline.fade_target.original_fade
	var new_other_fade: Vector2i = (clip.effects.fade_audio if is_visual else clip.effects.fade_visual) if has_both_fades else Vector2i.ZERO
	var old_other_fade: Vector2i = Timeline.fade_target.original_other_fade
	var sync_both_fades: bool = has_both_fades and Utils.is_command_or_control_key_pressed() and Input.is_key_pressed(KEY_SHIFT)

	if new_fade == old_fade and (not has_both_fades or new_other_fade == old_other_fade) and not Timeline.fade_target.has_dragged:
		var closest_dist: int = Utils.INT_32_MAX
		var target_frames: int = 0

		for track_data: TrackLogic.TrackClips in TrackLogic.track_clips:
			for other_clip: ClipData in track_data.clips:
				if other_clip == clip:
					continue

				if not Timeline.fade_target.is_end: # Fade In.
					if other_clip.start > clip.start and other_clip.start <= clip.end:
						var dist: int = other_clip.start - clip.start
						if dist < closest_dist:
							closest_dist = dist
							target_frames = dist
					if other_clip.end > clip.start and other_clip.end <= clip.end:
						var dist: int = other_clip.end - clip.start
						if dist < closest_dist:
							closest_dist = dist
							target_frames = dist
				else: # Fade Out.
					if other_clip.start >= clip.start and other_clip.start < clip.end:
						var dist: int = clip.end - other_clip.start
						if dist < closest_dist:
							closest_dist = dist
							target_frames = dist
					if other_clip.end >= clip.start and other_clip.end < clip.end:
						var dist: int = clip.end - other_clip.end
						if dist < closest_dist:
							closest_dist = dist
							target_frames = dist

		var max_frames: int = clip.duration - (old_fade.y if not Timeline.fade_target.is_end else old_fade.x)
		if target_frames > max_frames:
			target_frames = max_frames

		if not Timeline.fade_target.is_end:
			new_fade.x = target_frames if target_frames > 0 and old_fade.x != target_frames else 0
			if sync_both_fades:
				var max_other_frames: int = maxi(0, clip.duration - old_other_fade.y)
				var other_target_frames: int = mini(target_frames, max_other_frames)
				new_other_fade.x = other_target_frames if other_target_frames > 0 and new_fade.x > 0 else 0
		else:
			new_fade.y = target_frames if target_frames > 0 and old_fade.y != target_frames else 0
			if sync_both_fades:
				var max_other_frames: int = maxi(0, clip.duration - old_other_fade.x)
				var other_target_frames: int = mini(target_frames, max_other_frames)
				new_other_fade.y = other_target_frames if other_target_frames > 0 and new_fade.y > 0 else 0

	var primary_changed: bool = new_fade != old_fade
	var other_changed: bool = has_both_fades and new_other_fade != old_other_fade
	if primary_changed or other_changed:
		if is_visual:
			clip.effects.fade_visual = old_fade
			if has_both_fades:
				clip.effects.fade_audio = old_other_fade
		else:
			clip.effects.fade_audio = old_fade
			if has_both_fades:
				clip.effects.fade_visual = old_other_fade

		UndoManager.create_action(tr("Change fade"))
		if primary_changed:
			UndoManager.add_do(EffectsHandler._set_fade.bind(clip, is_visual, new_fade))
			UndoManager.add_undo(EffectsHandler._set_fade.bind(clip, is_visual, old_fade))
		if other_changed:
			UndoManager.add_do(EffectsHandler._set_fade.bind(clip, not is_visual, new_other_fade))
			UndoManager.add_undo(EffectsHandler._set_fade.bind(clip, not is_visual, old_other_fade))
		UndoManager.commit_action()
	Timeline.fade_target = null
	draw_clips.queue_redraw()


func _commit_box_selection(is_ctrl_pressed: bool) -> void:
	var zoom: float = Timeline.zoom
	var max_track: int = TrackLogic.tracks.size()
	var track_start: int = clampi(floori(Timeline.box_select_start.y / Timeline.track_total_size), 0, max_track)
	var track_end: int = clampi(floori(Timeline.box_select_end.y / Timeline.track_total_size), 0, max_track)
	var frame_start: int = floori(Timeline.box_select_start.x / zoom)
	var frame_end: int = floori(Timeline.box_select_end.x / zoom)
	var temp: int
	if not is_ctrl_pressed:
		ClipLogic.active_clips.clear()

	if track_start > track_end:
		temp = track_start
		track_start = track_end
		track_end = temp
	if frame_start > frame_end:
		temp = frame_start
		frame_start = frame_end
		frame_end = temp

	for track: int in range(track_start, clamp(track_end + 1, 0, max_track)):
		for clip: ClipData in TrackLogic.track_clips[track].clips:
			if clip.start > frame_end:
				break

			if not (clip.start > frame_start or clip.end > frame_start):
				continue

			if clip in ClipLogic.active_clips:
				continue

			var clips_to_select: Array[ClipData] = ClipLogic.get_clips_to_select(clip)
			for group_clip: ClipData in clips_to_select:
				if group_clip in ClipLogic.active_clips:
					continue
				ClipLogic.active_clips.append(group_clip)

	if ClipLogic.active_clips.is_empty():
		ClipLogic.selected.emit(null)
	else:
		ClipLogic.selected.emit(ClipLogic.active_clips[-1])

	draw_box_selection.queue_redraw()
	draw_clips.queue_redraw()


func _start_box_select(start_pos: Vector2, end_pos: Vector2) -> void:
	Timeline.current_state = Timeline.State.BOX_SELECTING
	Timeline.box_select_start = start_pos
	Timeline.box_select_end = end_pos
	mouse_default_cursor_shape = Control.CURSOR_CROSS
	draw_box_selection.queue_redraw()


## This function is also used to handle speeding.
func _handle_resize_motion(mouse_pos: Vector2) -> void:
	var clip: ClipData = Timeline.resize_target.clip
	var target_clips: Array[ClipData] = [clip]
	target_clips.append_array(Timeline.resize_target.linked_clips)

	var ignore_ids: Array[int] = []
	for target_clip: ClipData in target_clips:
		ignore_ids.append(target_clip.id)

	var current_frame: int = get_frame_from_mouse(mouse_pos)
	var snap_delta: int = Timeline.find_snap_offset([current_frame], maxi(1, int(10.0 / Timeline.zoom)), ignore_ids)
	current_frame += snap_delta

	var is_speeding: bool = Timeline.current_state == Timeline.State.SPEEDING
	var desired_delta: int = (
			current_frame - (Timeline.resize_target.original_start + Timeline.resize_target.original_duration)
			if Timeline.resize_target.is_end
			else current_frame - Timeline.resize_target.original_start)

	var min_delta: int = -Utils.INT_32_MAX
	var max_delta: int = Utils.INT_32_MAX

	for target_clip: ClipData in target_clips:
		var target_file: FileData = FileLogic.get_data(target_clip.file)
		var is_fixed_duration: bool = (target_file.type & (Type.AUDIO | Type.VIDEO)) != 0
		if target_file.path.to_lower().get_extension() == "gif":
			is_fixed_duration = false

		var min_duration: int = 1
		if target_clip.type & Type.GROUP_VISUAL:
			min_duration = maxi(min_duration, target_clip.effects.fade_visual.x + target_clip.effects.fade_visual.y)
		if target_clip.type & Type.GROUP_AUDIO:
			min_duration = maxi(min_duration, target_clip.effects.fade_audio.x + target_clip.effects.fade_audio.y)

		if Timeline.resize_target.is_end: # Resizing end.
			min_delta = maxi(min_delta, min_duration - target_clip.duration)

			if not is_speeding and is_fixed_duration:
				var max_allowed_duration: int = floori(float(target_file.duration - target_clip.begin) / target_clip.speed)
				max_delta = mini(max_delta, max_allowed_duration - target_clip.duration)

			# Collision detection.
			var free_region: Vector2i = TrackLogic.get_free_region(
					target_clip.track, target_clip.start, ignore_ids)
			max_delta = mini(max_delta, free_region.y - target_clip.end)
		else: # Resizing beginning.
			max_delta = mini(max_delta, target_clip.duration - min_duration)

			if not is_speeding and is_fixed_duration:
				var min_allowed_delta: int = -floori(float(target_clip.begin) / target_clip.speed)
				min_delta = maxi(min_delta, min_allowed_delta)

			# Collision detection.
			var free_region: Vector2i = TrackLogic.get_free_region(
					target_clip.track, target_clip.end - 1, ignore_ids)
			min_delta = maxi(min_delta, free_region.x - target_clip.start)

	if min_delta <= max_delta:
		Timeline.resize_target.delta = clampi(desired_delta, min_delta, max_delta)
	else:
		Timeline.resize_target.delta = 0
	draw_clips.queue_redraw()


func _handle_fade_motion(mouse_pos: Vector2) -> void:
	var zoom: float = Timeline.zoom
	var clip: ClipData = Timeline.fade_target.clip
	var is_visual: bool = Timeline.fade_target.is_visual
	var has_both_fades: bool = (clip.type & Type.GROUP_VISUAL) != 0 and (clip.type & Type.GROUP_AUDIO) != 0
	var sync_both_fades: bool = has_both_fades and Utils.is_command_or_control_key_pressed() and Input.is_key_pressed(KEY_SHIFT)
	var mouse_x: float = mouse_pos.x
	var start_x: float = clip.start * zoom
	var end_x: float = clip.end * zoom
	var snap_threshold: int = maxi(1, int(10.0 / zoom))
	var drag_frames: int = 0 ## Convert pixel drag to frame amount.

	if not Timeline.fade_target.is_end: # Fade In.
		var max_frames: int = clip.duration
		if is_visual:
			max_frames -= clip.effects.fade_visual.y
		else:
			max_frames -= clip.effects.fade_audio.y

		var unclamped_frames: int = floori((mouse_x - start_x) / zoom)
		if unclamped_frames > 0:
			var raw_frames: int = mini(unclamped_frames, max_frames)
			var target_frame: int = clip.start + raw_frames
			target_frame += Timeline.find_fade_snap_offset(
					target_frame, snap_threshold, clip, is_visual, sync_both_fades)
			drag_frames = clampi(target_frame - clip.start, 0, max_frames)
		if is_visual:
			clip.effects.fade_visual.x = drag_frames
			if has_both_fades:
				if sync_both_fades:
					var max_audio_frames: int = maxi(0, clip.duration - clip.effects.fade_audio.y)
					clip.effects.fade_audio.x = clampi(drag_frames, 0, max_audio_frames)
				else:
					clip.effects.fade_audio = Timeline.fade_target.original_other_fade
		else:
			clip.effects.fade_audio.x = drag_frames
			if has_both_fades:
				if sync_both_fades:
					var max_visual_frames: int = maxi(0, clip.duration - clip.effects.fade_visual.y)
					clip.effects.fade_visual.x = clampi(drag_frames, 0, max_visual_frames)
				else:
					clip.effects.fade_visual = Timeline.fade_target.original_other_fade
	else: # Fade Out.
		var max_frames: int = clip.duration
		if is_visual:
			max_frames -= clip.effects.fade_visual.x
		else:
			max_frames -= clip.effects.fade_audio.x

		var unclamped_frames: int = floori((end_x - mouse_x) / zoom)
		if unclamped_frames > 0:
			var raw_frames: int = mini(unclamped_frames, max_frames)
			var target_frame: int = clip.end - raw_frames
			target_frame += Timeline.find_fade_snap_offset(
					target_frame, snap_threshold, clip, is_visual, sync_both_fades)
			drag_frames = clampi(clip.end - target_frame, 0, max_frames)
		if is_visual:
			clip.effects.fade_visual.y = drag_frames
			if has_both_fades:
				if sync_both_fades:
					var max_audio_frames: int = maxi(0, clip.duration - clip.effects.fade_audio.x)
					clip.effects.fade_audio.y = clampi(drag_frames, 0, max_audio_frames)
				else:
					clip.effects.fade_audio = Timeline.fade_target.original_other_fade
		else:
			clip.effects.fade_audio.y = drag_frames
			if has_both_fades:
				if sync_both_fades:
					var max_visual_frames: int = maxi(0, clip.duration - clip.effects.fade_visual.x)
					clip.effects.fade_visual.y = clampi(drag_frames, 0, max_visual_frames)
				else:
					clip.effects.fade_visual = Timeline.fade_target.original_other_fade

	var current_fade: Vector2i = clip.effects.fade_visual if is_visual else clip.effects.fade_audio
	var current_other_fade: Vector2i = (clip.effects.fade_audio if is_visual else clip.effects.fade_visual) if has_both_fades else Vector2i.ZERO
	if current_fade != Timeline.fade_target.original_fade \
			or (has_both_fades and current_other_fade != Timeline.fade_target.original_other_fade) \
			or mouse_pos.distance_to(_last_press_pos) > 3.0:
		Timeline.fade_target.has_dragged = true
	draw_clips.queue_redraw()
	EffectsHandler.effects_updated.emit()
	EditorCore.set_frame(EditorCore.frame_nr)


func _add_popup_menu_items_clip(popup: PopupMenu) -> void:
	if not right_click_clip:
		return
	if right_click_clip not in ClipLogic.active_clips:
		ClipLogic.active_clips = [right_click_clip]
		ClipLogic.selected.emit(right_click_clip)

	popup.add_theme_constant_override("icon_max_width", 20)
	popup.add_icon_item(load(Library.ICON_DELETE) as Icon, tr("Delete clip"), PopupAction.CLIP_DELETE)
	Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_DELETE, "delete_clips")

	popup.add_icon_item(load(Library.ICON_DELETE) as Icon, tr("Ripple delete clip"), PopupAction.CLIP_RIPPLE_DELETE)
	Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_RIPPLE_DELETE, "ripple_delete_clips")

	popup.add_icon_item(load(Library.ICON_DELETE) as Icon, tr("Ripple delete clip (all tracks)"), PopupAction.CLIP_RIPPLE_DELETE_ALL_TRACKS)
	Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_RIPPLE_DELETE_ALL_TRACKS, "ripple_delete_clips_all_tracks")

	popup.add_icon_item(load(Library.ICON_TIMELINE_MODE_SPLIT) as Icon, tr("Split clip on mouse"), PopupAction.CLIP_SPLIT)
	Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_SPLIT, "split_clips_at_mouse")

	popup.add_icon_item(load(Library.ICON_TIMELINE_MODE_SPLIT) as Icon, tr("Split clip on playhead"), PopupAction.CLIP_SPLIT_AT_PLAYHEAD)
	Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_SPLIT_AT_PLAYHEAD, "split_clips_at_playhead")

	var can_group: bool = false
	var can_ungroup: bool = false
	if ClipLogic.active_clips.size() > 1:
		var first_group: int = -1 if ClipLogic.active_clips[0].groups.is_empty() else ClipLogic.active_clips[0].groups[-1]
		if first_group == -1:
			can_group = true
		else:
			for selected_clip: ClipData in ClipLogic.active_clips:
				if selected_clip.groups.is_empty() or selected_clip.groups[-1] != first_group:
					can_group = true
					break
	for selected_clip: ClipData in ClipLogic.active_clips:
		if not selected_clip.groups.is_empty():
			can_ungroup = true
			break

	if can_group or can_ungroup:
		popup.add_separator()
		if can_group:
			popup.add_icon_item(load(Library.ICON_LINK_ON) as Icon, tr("Group clips"), PopupAction.CLIP_GROUP)
			Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_GROUP, "group_clips")
		if can_ungroup:
			popup.add_icon_item(load(Library.ICON_LINK_OFF) as Icon, tr("Ungroup clips"), PopupAction.CLIP_UNGROUP)
			Utils.set_menu_action_shortcut(popup, PopupAction.CLIP_UNGROUP, "ungroup_clips")

	popup.add_separator()
	if right_click_clip.type & Type.GROUP_VISUAL:
		popup.add_check_item(tr("Hide clip"), PopupAction.CLIP_TOGGLE_VISIBLE)
		popup.set_item_checked(popup.get_item_index(PopupAction.CLIP_TOGGLE_VISIBLE), !right_click_clip.effects.is_showing)
	if right_click_clip.type & Type.GROUP_AUDIO:
		popup.add_check_item(tr("Mute clip"), PopupAction.CLIP_TOGGLE_MUTE)
		popup.set_item_checked(popup.get_item_index(PopupAction.CLIP_TOGGLE_MUTE), right_click_clip.effects.is_muted)

	if right_click_clip.type & Type.GROUP_AUDIO:
		popup.add_icon_item(load(Library.ICON_SPEED) as Icon, tr("Change speed"), PopupAction.CLIP_CHANGE_SPEED)
		if right_click_clip.speed != 1.0:
			popup.add_icon_item(load(Library.ICON_SPEED_RESET) as Icon, tr("Reset speed"), PopupAction.CLIP_RESET_SPEED)
		if not OS.has_feature("lite"):
			popup.add_icon_item(load(Library.ICON_TIMELINE_MODE_SPLIT) as Texture2D,
					tr("Auto-cut silence"), PopupAction.CLIP_AUTO_CUT)

	if right_click_clip.type == Type.VIDEO:
		var file: FileData = FileLogic.get_data(right_click_clip.file)
		var is_lite: bool = OS.has_feature("lite")
		var audio_streams_size: int = file.audio_streams.size() if file else 0
		var has_audio_source: bool = audio_streams_size > 0 or right_click_clip.effects.ato_active or (file != null and file.ato_active)
		if not is_lite or has_audio_source:
			popup.add_separator(tr("Video options"))

		if has_audio_source:
			popup.add_item(tr("Split audio from visuals"), PopupAction.CLIP_UNLINK_AUDIO)
			if TrackLogic.tracks[right_click_clip.track].is_locked:
				popup.set_item_disabled(popup.get_item_index(PopupAction.CLIP_UNLINK_AUDIO), true)

		if not is_lite:
			popup.add_item(tr("Clip replace audio"), PopupAction.CLIP_REPLACE_AUDIO)

		if audio_streams_size > 1:
			var audio_submenu: PopupMenu = PopupMenu.new()
			audio_submenu.name = "AudioStreamsSubMenu"
			for i: int in audio_streams_size:
				var stream_index: int = file.audio_streams[i]
				audio_submenu.add_radio_check_item(tr("Audio Track %d") % (i + 1), stream_index)
				var current_index: int = right_click_clip.effects.audio_stream_index
				if current_index == -1: current_index = file.audio_streams[0]
				audio_submenu.set_item_checked(i, stream_index == current_index)
			popup.add_child(audio_submenu)
			popup.add_submenu_node_item(tr("Select Audio Track"), audio_submenu)
			audio_submenu.id_pressed.connect(func(id: int) -> void:
					UndoManager.create_action(tr("Change audio track"))
					UndoManager.add_do(ClipLogic._set_audio_stream.bind(right_click_clip.effects, id))
					UndoManager.add_undo(ClipLogic._set_audio_stream.bind(right_click_clip.effects, right_click_clip.effects.audio_stream_index))
					UndoManager.commit_action())


func _on_popup_menu_id_pressed(id: PopupAction) -> void:
	match id:
		PopupAction.CLIP_DELETE: _on_popup_action_clip_delete()
		PopupAction.CLIP_RIPPLE_DELETE: _on_popup_action_clip_ripple_delete()
		PopupAction.CLIP_RIPPLE_DELETE_ALL_TRACKS: _on_popup_action_clip_ripple_delete_all_tracks()
		PopupAction.CLIP_SPLIT: _on_popup_action_clip_split()
		PopupAction.CLIP_SPLIT_AT_PLAYHEAD: _on_popup_action_clip_split_at_playhead()
		PopupAction.CLIP_REPLACE_AUDIO: _on_popup_action_clip_ato()
		PopupAction.CLIP_UNLINK_AUDIO: ClipLogic.unlink_audio_from_visuals(right_click_clip)
		PopupAction.CLIP_AUTO_CUT: _on_popup_action_clip_auto_cut()
		PopupAction.CLIP_CHANGE_SPEED: _on_popup_action_clip_change_speed()
		PopupAction.CLIP_RESET_SPEED: _on_popup_action_clip_reset_speed()
		PopupAction.CLIP_TOGGLE_VISIBLE:
			ClipLogic.toggle_clip_visible(right_click_clip, not right_click_clip.effects.is_showing)
		PopupAction.CLIP_TOGGLE_MUTE:
			ClipLogic.toggle_clip_mute(right_click_clip, not right_click_clip.effects.is_muted)
		PopupAction.CLIP_GROUP: ClipLogic.group_clips(ClipLogic.active_clips)
		PopupAction.CLIP_UNGROUP: ClipLogic.ungroup_clips(ClipLogic.active_clips)
		PopupAction.CLIPS_MUTE_ALL:
			ClipLogic.toggle_clips_mute(ClipLogic.active_clips, not _are_all_selected_clips_muted())
		PopupAction.CLIPS_HIDE_ALL:
			ClipLogic.toggle_clips_visible(ClipLogic.active_clips, _are_all_selected_clips_hidden())
		PopupAction.CLIPS_DELETE_ALL:
			ClipLogic.delete(ClipLogic.active_clips)
		PopupAction.CREATE_TEXT_CLIP: _on_popup_action_create_text_clip()
		PopupAction.CREATE_COLOR_CLIP: _on_popup_action_create_color_clip()
		PopupAction.REMOVE_EMPTY_SPACE: _on_popup_action_remove_empty_space()
		PopupAction.REMOVE_EMPTY_SPACE_ALL_TRACKS: _on_popup_action_remove_empty_space_all_tracks()
		PopupAction.TRACK_ADD_UP: _on_popup_action_track_add_up()
		PopupAction.TRACK_ADD_DOWN: _on_popup_action_track_add_down()
		PopupAction.TRACK_REMOVE: _on_popup_action_track_remove()
		PopupAction.TRACK_TOGGLE_VISIBLE: _on_popup_action_track_toggle("is_visible")
		PopupAction.TRACK_TOGGLE_MUTE: _on_popup_action_track_toggle("is_muted")
		PopupAction.TRACK_TOGGLE_LOCK: _on_popup_action_track_toggle("is_locked")
	draw_all()


func _on_popup_action_clip_delete() -> void:
	ClipLogic.delete(ClipLogic.active_clips)


func _on_popup_action_clip_ripple_delete() -> void:
	ClipLogic.ripple_delete(ClipLogic.active_clips)


func _on_popup_action_clip_ripple_delete_all_tracks() -> void:
	ClipLogic.ripple_delete_all_tracks(ClipLogic.active_clips)


func _on_popup_action_clip_split() -> void:
	Timeline.split_clips_at(right_click_frame)


func _on_popup_action_clip_split_at_playhead() -> void:
	Timeline.split_clips_at(EditorCore.frame_nr)


func _on_popup_action_create_text_clip() -> void:
	_create_temp_clip_at("temp://text", right_click_track, right_click_frame, tr("Create text clip"))


func _on_popup_action_create_color_clip() -> void:
	var target_track: int = right_click_track
	var target_frame: int = right_click_frame
	var color_popup: Control = PopupManager.get_popup(PopupManager.COLOR_PICKER)
	color_popup.call("set_clip_mode")
	(color_popup.get("confirmed") as Signal).connect(func(selected_color: Color) -> void:
			_create_temp_clip_at(
					"temp://color#" + selected_color.to_html(),
					target_track,
					target_frame,
					tr("Create color clip")), CONNECT_ONE_SHOT)


func _on_popup_action_remove_empty_space() -> void:
	remove_empty_space_at(right_click_track, right_click_frame)


func _on_popup_action_remove_empty_space_all_tracks() -> void:
	remove_empty_space_all_tracks_at(right_click_track, right_click_frame)


func _on_popup_action_clip_ato() -> void:
	PopupManager.get_popup(PopupManager.REPLACE_AUDIO).call("load_data", right_click_clip.id, false)


func _on_popup_action_clip_auto_cut() -> void:
	PopupManager.get_popup(PopupManager.AUTO_CUT).call("load_data", right_click_clip.id)


func _on_popup_action_clip_change_speed() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.CHANGE_CLIP_SPEED)
	var default_preserve_pitch: bool = Settings.get_module_setting(
			"core_timeline_panel", "default_preserve_pitch", false) as bool
	var init_preserve_pitch: bool = false
	if is_equal_approx(right_click_clip.speed, 1.0):
		init_preserve_pitch = default_preserve_pitch
	else:
		init_preserve_pitch = right_click_clip.preserve_pitch
	(popup.get("confirmed") as Signal).connect(func(new_speed: float, preserve_pitch: bool) -> void:
			_apply_clip_speed_change(right_click_clip, new_speed, true, preserve_pitch), CONNECT_ONE_SHOT)
	popup.call("set_data", right_click_clip.speed, init_preserve_pitch)


func _on_popup_action_clip_reset_speed() -> void:
	_apply_clip_speed_change(right_click_clip, 1.0, true, false)


func _apply_clip_speed_change(anchor_clip: ClipData, new_speed: float, override_preserve_pitch: bool = false, preserve_pitch: bool = false) -> void:
	var target_clips: Array[ClipData] = [anchor_clip]
	if Timeline.group_enabled:
		for grouped_clip: ClipData in ClipLogic.get_group_clips(anchor_clip):
			if TrackLogic.tracks[grouped_clip.track].is_locked:
				continue
			if grouped_clip.start == anchor_clip.start and grouped_clip.end == anchor_clip.end:
				target_clips.append(grouped_clip)

	var ignore_ids: Array[int] = []
	for target_clip: ClipData in target_clips:
		ignore_ids.append(target_clip.id)

	var new_duration: int = maxi(1, int((anchor_clip.duration * anchor_clip.speed) / new_speed))
	for target_clip: ClipData in target_clips:
		var free_region: Vector2i = TrackLogic.get_free_region(
				target_clip.track, target_clip.start, ignore_ids)
		if target_clip.start + new_duration > free_region.y:
			new_duration = maxi(1, free_region.y - target_clip.start)

	var requests: Array[RequestClipResize] = []
	for target_clip: ClipData in target_clips:
		var request: RequestClipResize = RequestClipResize.new()
		request.clip = target_clip
		request.resize_amount = new_duration - target_clip.duration
		request.from_end = true
		request.override_preserve_pitch = override_preserve_pitch
		request.preserve_pitch = preserve_pitch
		requests.append(request)
	ClipLogic.change_speed(requests)


func _on_popup_action_track_add_up() -> void: TrackLogic.add_track(right_click_track)
func _on_popup_action_track_add_down() -> void:	TrackLogic.add_track(right_click_track + 1)
func _on_popup_action_track_remove() -> void: TrackLogic.remove_track(right_click_track)


func _on_popup_action_track_toggle(property: String) -> void:
	var track_data: TrackData = TrackLogic.tracks[right_click_track]
	track_data.set(property, !track_data.get(property))
	if property in ["is_visible", "is_muted"]:
		EditorCore.set_frame_nr(EditorCore.frame_nr)
	Project.unsaved_changes = true
	TrackLogic.updated.emit()


func _show_hide_mode_bar(value: bool = Settings.get_module_setting("core_timeline_panel", "show_time_mode_bar", true)) -> void:
	mode_panel.visible = value


func _update_scroll_horizontal_by_default(value: bool = Settings.get_module_setting("core_timeline_panel", "scroll_horizontal_by_default", true) as bool) -> void:
	scroll_timeline.scroll_horizontal_by_default = value
	scroll_timestamp.scroll_horizontal_by_default = value


func _on_select_mode_button_pressed() -> void:
	button_select.modulate.a = 1.0
	button_select.set_pressed_no_signal(true)

	# For loop as it'll be easier for when we have more modes.
	for button: TextureButton in [button_split]:
		button.modulate.a = 0.5
		button.set_pressed_no_signal(false)

	Timeline.current_state = Timeline.State.SELECT


func _on_split_mode_button_pressed() -> void:
	button_split.modulate.a = 1.0
	button_split.set_pressed_no_signal(true)

	# For loop as it'll be easier for when we have more modes.
	# should probably turn into a function later on.
	for button: TextureButton in [button_select]:
		button.modulate.a = 0.5
		button.set_pressed_no_signal(false)

	Timeline.current_state = Timeline.State.SPLIT
	draw_mode.queue_redraw()


func _on_module_setting_changed(module_folder: String, setting_id: String, value: Variant) -> void:
	if module_folder == "core_timeline_panel":
		if setting_id == "show_time_mode_bar":
			_show_hide_mode_bar(value as bool)
		elif setting_id == "track_height":
			_update_track_height(value as float)
		elif setting_id == "scroll_horizontal_by_default":
			_update_scroll_horizontal_by_default(value as bool)


func _on_state_changed(new_state: Timeline.State) -> void:
	if new_state == Timeline.State.SELECT:
		_on_select_mode_button_pressed()
	elif new_state == Timeline.State.SPLIT:
		_on_split_mode_button_pressed()

	draw_mode.queue_redraw()
	draw_playhead.queue_redraw()


func _update_track_height(new_height: float) -> void:
	Timeline.track_height = clampf(new_height, TRACK_HEIGHT_LIMIT.x, TRACK_HEIGHT_LIMIT.y)
	Timeline.track_total_size = Timeline.track_height + 1.0
	custom_minimum_size.y = Timeline.track_total_size * TrackLogic.tracks.size()
	draw_all()


func _on_clip_deleted(clip_id: int) -> void:
	if Timeline.hovered_clip and Timeline.hovered_clip.id == clip_id:
		Timeline.hovered_clip = null

	if pressed_clip and pressed_clip.id == clip_id:
		pressed_clip = null

	if right_click_clip and right_click_clip.id == clip_id:
		right_click_clip = null
	draw_clips.queue_redraw()


func _on_tracks_updated() -> void:
	custom_minimum_size.y = Timeline.track_total_size * TrackLogic.tracks.size()
	draw_all()


func zoom_at_mouse(factor: float) -> void:
	var old_zoom: float = Timeline.zoom
	var new_zoom: float = clamp(Timeline.zoom * factor, ZOOM_MIN, ZOOM_MAX)
	if old_zoom == new_zoom:
		accept_event()
		return

	var mouse_viewport_offset: float = get_global_mouse_position().x - scroll_timeline.global_position.x
	var absolute_x: float = Timeline.scroll_x + mouse_viewport_offset
	var zoom_ratio: float = new_zoom / old_zoom
	var new_absolute_x: float = absolute_x * zoom_ratio
	var target_scroll: int = maxi(0, int(new_absolute_x - mouse_viewport_offset))
	Timeline.zoom = new_zoom
	var max_scroll: int = maxi(0, int(size.x - scroll_timeline.size.x))
	var clamped_target: int = clampi(target_scroll, 0, max_scroll)

	scroll_timeline.scroll_horizontal = clamped_target
	scroll_timestamp.scroll_horizontal = clamped_target

	Timeline.scroll_x = clamped_target
	Timeline.scroll_y = scroll_timeline.scroll_vertical

	draw_all()
	accept_event()

	_update_scroll.call_deferred(clamped_target)


func _update_scroll(target_scroll: int) -> void:
	scroll_timestamp.scroll_horizontal = target_scroll
	scroll_timeline.scroll_horizontal = target_scroll


func get_frame_from_mouse(mouse_pos: Vector2 = get_local_mouse_position()) -> int:
	return maxi(roundi(mouse_pos.x / Timeline.zoom), 0)


func get_track_from_mouse(mouse_pos: Vector2 = get_local_mouse_position()) -> int:
	return clampi(floori(mouse_pos.y / Timeline.track_total_size), 0, TrackLogic.tracks.size() - 1)


func move_playhead(frame_nr: int) -> void:
	EditorCore.set_frame(maxi(0, frame_nr))


func remove_empty_space_at(track: int, frame_nr: int) -> void:
	if TrackLogic.tracks[track].is_locked:
		return

	var clips_after_cursor: Array[ClipData] = TrackLogic.get_clips_after(track, frame_nr)
	if clips_after_cursor.is_empty():
		return

	var free_region: Vector2i = TrackLogic.get_free_region(track, frame_nr)
	if free_region.x == -1 or free_region.y == Utils.INT_32_MAX:
		return

	var empty_space_size: int = free_region.y - free_region.x
	if empty_space_size <= 0:
		return

	var clips_to_move: Array[ClipData] = []
	for clip: ClipData in clips_after_cursor:
		if clip in clips_to_move:
			continue
		clips_to_move.append(clip)

		if Timeline.group_enabled:
			for grouped_clip: ClipData in ClipLogic.get_group_clips(clip):
				if not grouped_clip in clips_to_move:
					clips_to_move.append(grouped_clip)

	for clip: ClipData in clips_to_move:
		if TrackLogic.tracks[clip.track].is_locked or clip.start < frame_nr:
			return

		var target_start: int = clip.start - empty_space_size
		var target_end: int = clip.end - empty_space_size
		if target_start < 0:
			return

		for existing_clip: ClipData in TrackLogic.track_clips[clip.track].clips:
			if existing_clip in clips_to_move:
				continue
			if target_start < existing_clip.end and target_end > existing_clip.start:
				return

	var move_requests: Array[RequestClipMove] = []
	for clip: ClipData in clips_to_move:
		var move_request: RequestClipMove = RequestClipMove.new()
		move_request.clip = clip
		move_request.offset_frame = -empty_space_size
		move_requests.append(move_request)
	ClipLogic.move(move_requests)


func remove_empty_space_all_tracks_at(track_index: int, frame_nr: int) -> void:
	if TrackLogic.tracks[track_index].is_locked:
		return

	var global_free_region: Vector2i = _get_global_free_region(frame_nr)
	if global_free_region == Vector2i(-1, -1):
		return

	var empty_space_size: int = global_free_region.y - global_free_region.x
	if empty_space_size <= 0:
		return

	var clips_to_move: Array[ClipData] = []
	for current_track_index: int in TrackLogic.tracks.size():
		if TrackLogic.tracks[current_track_index].is_locked:
			continue
		clips_to_move.append_array(TrackLogic.get_clips_after(current_track_index, global_free_region.y))

	var markers_to_move: Array[MarkerData] = []
	for marker: MarkerData in MarkerLogic.markers:
		if marker.frame_nr >= global_free_region.y:
			markers_to_move.append(marker)

	if clips_to_move.is_empty() and markers_to_move.is_empty():
		return

	UndoManager.create_action(tr("Remove empty space (all tracks)"))
	for clip: ClipData in clips_to_move:
		UndoManager.add_do(ClipLogic._move.bind(clip, clip.track, clip.start - empty_space_size))
		UndoManager.add_undo(ClipLogic._move.bind(clip, clip.track, clip.start))

	for marker: MarkerData in markers_to_move:
		UndoManager.add_do(MarkerLogic._update.bind(
				marker.frame_nr - empty_space_size, marker.text, marker.type, marker))
		UndoManager.add_undo(MarkerLogic._update.bind(
				marker.frame_nr, marker.text, marker.type, marker))
	UndoManager.commit_action()


func _get_global_free_region(frame_nr: int) -> Vector2i:
	var global_region_start: int = 0
	var global_region_end: int = Utils.INT_32_MAX
	for current_track_index: int in TrackLogic.tracks.size():
		if not TrackLogic.tracks[current_track_index].is_locked:
			var track_free_region: Vector2i = TrackLogic.get_free_region(current_track_index, frame_nr)
			if track_free_region.x == -1:
				return Vector2i(-1, -1)
			global_region_start = maxi(global_region_start, track_free_region.x)
			global_region_end = mini(global_region_end, track_free_region.y)

	if global_region_end == Utils.INT_32_MAX or global_region_end <= global_region_start:
		return Vector2i(-1, -1)
	return Vector2i(global_region_start, global_region_end)


func _on_request_drop_folder(screen_pos: Vector2) -> void:
	if is_visible_in_tree() and scroll_timeline.get_global_rect().has_point(screen_pos):
		var local_mouse: Vector2 = get_global_transform().affine_inverse() * screen_pos
		_drop_track_idx = clampi(floori(local_mouse.y / Timeline.track_total_size), 0, TrackLogic.tracks.size() - 1)
		_drop_frame_nr = maxi(roundi(local_mouse.x / Timeline.zoom), 0)
	else:
		_drop_track_idx = -1
		_drop_frame_nr = -1


func _on_files_dropped_and_loaded(files: Array[FileData], screen_pos: Vector2) -> void:
	var track_idx: int = -1
	var frame_nr: int = -1

	if _drop_track_idx != -1 and _drop_frame_nr != -1:
		track_idx = _drop_track_idx
		frame_nr = _drop_frame_nr
		_drop_track_idx = -1
		_drop_frame_nr = -1
	elif is_visible_in_tree() and scroll_timeline.get_global_rect().has_point(screen_pos):
		var local_mouse: Vector2 = get_global_transform().affine_inverse() * screen_pos
		track_idx = clampi(floori(local_mouse.y / Timeline.track_total_size), 0, TrackLogic.tracks.size() - 1)
		frame_nr = maxi(roundi(local_mouse.x / Timeline.zoom), 0)

	if track_idx != -1 and frame_nr != -1:
		var drag_data: Draggable = Draggable.new()
		drag_data.is_file = true
		for file: FileData in files:
			drag_data.ids.append(file.id)
			drag_data.duration += file.duration
		drag_data.mouse_offset = 0

		Timeline.draggable = drag_data
		var split_flags: Array[bool] = _get_drop_split_flags()
		if Timeline.can_drop_new_clips(track_idx, frame_nr, SAFE_ZONE, split_flags[0], split_flags[1]):
			var file_ids: Array[int] = []
			for file: FileData in files:
				file_ids.append(file.id)
			var requests: Array[RequestClipAdd] = _build_file_drop_requests(
					file_ids, track_idx, Timeline.draggable.frame_offset)
			ClipLogic.add(requests)
		Timeline.draggable = null
		Timeline.current_state = Timeline.State.SELECT


func _add_clips_options_submenu(parent_popup: PopupMenu) -> void:
	var clips_submenu: PopupMenu = PopupMenu.new()
	clips_submenu.name = "ClipsSubMenu"
	clips_submenu.add_theme_constant_override("icon_max_width", 20)

	var has_visual_clip: bool = false
	var has_audio_clip: bool = false
	for clip: ClipData in ClipLogic.active_clips:
		if not clip:
			continue
		if clip.type & Type.GROUP_VISUAL:
			has_visual_clip = true
		if clip.type & Type.GROUP_AUDIO:
			has_audio_clip = true

	clips_submenu.add_check_item(tr("Mute all"), PopupAction.CLIPS_MUTE_ALL)
	var mute_all_index: int = clips_submenu.get_item_index(PopupAction.CLIPS_MUTE_ALL)
	clips_submenu.set_item_checked(mute_all_index, _are_all_selected_clips_muted())
	clips_submenu.set_item_disabled(mute_all_index, not has_audio_clip)

	clips_submenu.add_check_item(tr("Hide all"), PopupAction.CLIPS_HIDE_ALL)
	var hide_all_index: int = clips_submenu.get_item_index(PopupAction.CLIPS_HIDE_ALL)
	clips_submenu.set_item_checked(hide_all_index, _are_all_selected_clips_hidden())
	clips_submenu.set_item_disabled(hide_all_index, not has_visual_clip)

	clips_submenu.add_separator()
	clips_submenu.add_icon_item(load(Library.ICON_DELETE) as Icon, tr("Delete all"), PopupAction.CLIPS_DELETE_ALL)
	Utils.set_menu_action_shortcut(clips_submenu, PopupAction.CLIPS_DELETE_ALL, "delete_clips")

	clips_submenu.id_pressed.connect(_on_popup_menu_id_pressed)
	parent_popup.add_child(clips_submenu)
	parent_popup.add_submenu_node_item(tr("Clips options"), clips_submenu)


func _are_all_selected_clips_muted() -> bool:
	var has_audio_clip: bool = false
	for clip: ClipData in ClipLogic.active_clips:
		if clip and (clip.type & Type.GROUP_AUDIO):
			has_audio_clip = true
			if not clip.effects.is_muted:
				return false
	return has_audio_clip


func _are_all_selected_clips_hidden() -> bool:
	var has_visual_clip: bool = false
	for clip: ClipData in ClipLogic.active_clips:
		if clip and (clip.type & Type.GROUP_VISUAL):
			has_visual_clip = true
			if clip.effects.is_showing:
				return false
	return has_visual_clip


func _get_drop_split_flags() -> Array[bool]:
	var default_split: bool = Settings.get_module_setting("core_timeline_panel", "video_drag_default_split", false)
	var split_all_audio: bool = Input.is_key_pressed(KEY_SHIFT)
	if default_split:
		split_all_audio = not split_all_audio
	var split_extra_audio: bool = not split_all_audio and not Utils.is_command_or_control_key_pressed()
	return [split_all_audio, split_extra_audio]


func _build_file_drop_requests(file_ids: Array[int], base_track: int, base_frame: int, extra_files: Dictionary[int, FileData] = {}) -> Array[RequestClipAdd]:
	var split_flags: Array[bool] = _get_drop_split_flags()
	var split_all_audio: bool = split_flags[0]
	var split_extra_audio: bool = split_flags[1]

	var requests: Array[RequestClipAdd] = []
	var total_duration: int = 0
	var existing_group_ids: Array[int] = ClipLogic._get_all_group_ids()

	for file_id: int in file_ids:
		var file: FileData = extra_files.get(file_id, FileLogic.get_data(file_id))
		if not file:
			continue
		var target_frame: int = base_frame + total_duration
		var minimum_streams_to_split: int = 0 if split_all_audio else 1
		var should_split: bool = (
				(split_all_audio or split_extra_audio)
				and file.type == Type.VIDEO
				and file.audio_streams.size() > minimum_streams_to_split)

		var video_request: RequestClipAdd = RequestClipAdd.new()
		video_request.file = file
		video_request.frame = target_frame
		video_request.track = base_track
		video_request.type = file.type

		if should_split:
			var group_id: int = Utils.get_unique_id(existing_group_ids)
			existing_group_ids.append(group_id)

			video_request.type = Type.VIDEO
			video_request.group_id = group_id
			video_request.is_muted = split_all_audio
			if split_extra_audio:
				video_request.audio_index = file.audio_streams[0]
			requests.append(video_request)

			var start_stream_index: int = 0 if split_all_audio else 1
			for stream_list_index: int in range(start_stream_index, file.audio_streams.size()):
				var audio_track_index: int = base_track + 1 + (stream_list_index - start_stream_index)
				var audio_request: RequestClipAdd = RequestClipAdd.new()
				audio_request.file = file
				audio_request.group_id = group_id
				audio_request.track = audio_track_index
				audio_request.frame = target_frame
				audio_request.audio_index = file.audio_streams[stream_list_index]
				audio_request.type = Type.AUDIO
				requests.append(audio_request)
		else:
			requests.append(video_request)
		total_duration += file.duration
	return requests


func _create_temp_clip_at(file_path: String, track_index: int, start_frame: int, action_name: String) -> void:
	if track_index < 0 or track_index >= TrackLogic.tracks.size():
		return
	if TrackLogic.tracks[track_index].is_locked:
		return

	var free_region: Vector2i = TrackLogic.get_free_region(track_index, start_frame)
	var available_duration: int = free_region.y - start_frame
	if free_region.x == -1 or available_duration <= 0:
		return

	var file_data: FileData = FileLogic._create_file(file_path)
	if not file_data:
		return

	var clip_duration: int = mini(file_data.duration, available_duration)
	ClipLogic.create_clip_with_file(file_data, track_index, start_frame, clip_duration, action_name)


func draw_all() -> void:
	draw_track_lines.queue_redraw()
	draw_clips.queue_redraw()
	draw_preview.queue_redraw()
	draw_mode.queue_redraw()
	draw_playhead.queue_redraw()
	draw_box_selection.queue_redraw()
	draw_markers.queue_redraw()


func _redraw_on_change() -> void:
	if is_visible_in_tree():
		await get_tree().process_frame
		draw_all()


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
