extends Control


signal confirmed


@onready var message_label: Label = $Panel/Margin/Panel/Margin/VBox/Label



func set_data(workspace_name: String) -> void:
	message_label.text = tr("Are you sure you want to delete the workspace '%s'?") % workspace_name



func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel", false, true):
		_on_close_button_pressed()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_close_button_pressed()


func _on_delete_workspace_button_pressed() -> void:
	confirmed.emit()
	_on_close_button_pressed()


func _on_close_button_pressed() -> void:
	PopupManager.close(PopupManager.DELETE_WORKSPACE)
