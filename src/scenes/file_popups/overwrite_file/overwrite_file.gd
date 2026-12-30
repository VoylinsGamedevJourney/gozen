extends PopupBase


signal confirmed


@export var confirm_button: Button



func _ready() -> void:
	confirm_button.grab_focus()


func _on_overwrite_button_pressed() -> void:
	confirmed.emit()
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
