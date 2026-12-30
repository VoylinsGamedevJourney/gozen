extends PopupBase


@export var label_info: Label



func set_data(clip_amount: int) -> void:
	label_info.text = label_info.text % clip_amount


func _on_close_button_pressed() -> void:
	close_popup()
