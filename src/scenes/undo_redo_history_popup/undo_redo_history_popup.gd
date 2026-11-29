extends Control


@export var scroll_container: ScrollContainer
@export var history_vbox: VBoxContainer


## This is basically our _ready() for the popup.
func set_data() -> void:
	_refresh_history()


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel", false, true):
		_on_close_button_pressed()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_close_button_pressed()


func _refresh_history() -> void:
	for child: Node in history_vbox.get_children():
		history_vbox.remove_child(child)
		child.queue_free()

	var history_count: int = UndoManager.get_history_count()
	var current_action_index: int = UndoManager.get_current_action()
	if history_count <= 0:
		return # Nothing to show.

	var active_button: Button = null
	for index: int in range(history_count - 1, -1, -1):
		var action: String = UndoManager.get_action_name(index)
		var button: Button = _create_history_button(
				action,
				index == current_action_index,
				index > current_action_index)
		button.pressed.connect(_on_history_action_pressed.bind(index, action))
		history_vbox.add_child(button)
		if index == current_action_index:
			active_button = button

	var initial_button: Button = _create_history_button(
			tr("--- beginning ---"),
			current_action_index == -1,
			false)
	initial_button.pressed.connect(_on_history_action_pressed.bind(-1))
	history_vbox.add_child(initial_button)
	if current_action_index == -1:
		active_button = initial_button

	if active_button != null:
		_ensure_button_visible.call_deferred(active_button)


func _create_history_button(label_text: String, is_current: bool, is_undone: bool) -> Button:
	var button: Button = Button.new()
	button.text = label_text
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	if is_current:
		button.theme_type_variation = &"main_button" # Highlighting current action.
	elif is_undone:
		button.modulate.a = 0.5 # Grey out un-done actions.
	return button


func _ensure_button_visible(target_button: Button) -> void:
	if is_instance_valid(target_button) and is_instance_valid(scroll_container):
		scroll_container.ensure_control_visible(target_button)


#--- Buttons ---

func _on_history_action_pressed(index: int, action: String = "") -> void:
	if index == UndoManager.get_current_action():
		return
	UndoManager.jump_to_action(index)
	_refresh_history()
	if action == "":
		NotificationManager.info(tr("All changes reset."))
	else:
		NotificationManager.info(tr("Switched to history event: %s") % action)


func _on_clear_history_pressed() -> void:
	if UndoManager.get_history_count() > 0:
		UndoManager.clear_history()
		_refresh_history()
		NotificationManager.info(tr("Undo/redo history cleared."))


func _on_close_button_pressed() -> void:
	PopupManager.close(PopupManager.UNDO_REDO_HISTORY)
