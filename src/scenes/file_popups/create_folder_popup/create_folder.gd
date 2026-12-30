extends PopupBase


signal confirmed(folder_name: String)


@export var line_edit: LineEdit



## This is basically our _ready() for the popup.
func set_data() -> void:
	line_edit.grab_focus()


func _on_line_edit_text_submitted(_new_text: String) -> void:
	_on_create_button_pressed()


func _on_create_button_pressed() -> void:
	confirmed.emit(line_edit.text)
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
