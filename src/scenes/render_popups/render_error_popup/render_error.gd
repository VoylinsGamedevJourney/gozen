extends PopupBase


@export var label_info: Label



func set_data(message: String) -> void:
	label_info.text = message


func _on_close_button_pressed() -> void:
	close_popup()
