extends PanelContainer

@export var rename_line_edit: LineEdit


var file: FileData = null
var confirm_callback: Callable = Callable()



func set_data(file_data: FileData, custom_name: String = "", callback: Callable = Callable()) -> void:
	file = file_data
	confirm_callback = callback
	rename_line_edit.text = file.nickname if file else custom_name
	rename_line_edit.grab_focus()
	rename_line_edit.select_all()


func _input(event: InputEvent) -> void:
	# Needed as focus could be in line edit.
	if event.is_action_pressed("ui_cancel"):
		_on_cancel_button_pressed()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_cancel_button_pressed()


func _on_save_button_pressed() -> void:
	_on_rename_file_line_edit_text_submitted(rename_line_edit.text)


func _on_rename_file_line_edit_text_submitted(new_nickname: String) -> void:
	# Only save if an actual new nickname got given.
	var trimmed_nickname: String = new_nickname.strip_edges()
	if not trimmed_nickname.is_empty():
		if confirm_callback.is_valid():
			confirm_callback.call(trimmed_nickname)
		elif file and file.nickname != trimmed_nickname:
			FileLogic.set_nickname(file, trimmed_nickname)
	_on_cancel_button_pressed()


func _on_cancel_button_pressed() -> void:
	PopupManager.close(PopupManager.FILE_RENAME)
