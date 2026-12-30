extends PopupBase


@export var label_count: Label
@export var label_zero: Label



## This is basically our _ready() for the popup.
func set_data(added_count: int) -> void:
	if added_count > 0:
		label_count.text = label_count.text % added_count
		label_zero.visible = false
	else:
		label_count.visible = false


func _on_close_button_pressed() -> void:
	close_popup()
