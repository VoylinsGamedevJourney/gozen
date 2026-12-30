extends PopupBase


signal confirmed(workspace_name: String)


@export var line_edit_workspace_name: LineEdit



func set_data() -> void:
	line_edit_workspace_name.grab_focus()


func _on_workspace_name_line_edit_text_submitted(_new_text: String) -> void:
	_on_save_workspace_button_pressed()


func _on_save_workspace_button_pressed() -> void:
	confirmed.emit(line_edit_workspace_name.text)
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
