extends Control

@export var color_picker: ColorPicker


func _on_create_color_pressed() -> void:
	FileLogic.add_colors([color_picker.color.to_html()])
	PopupManager.close(PopupManager.COLOR_PICKER)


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


func _on_cancel_button_pressed() -> void:
	PopupManager.close(PopupManager.COLOR_PICKER)
