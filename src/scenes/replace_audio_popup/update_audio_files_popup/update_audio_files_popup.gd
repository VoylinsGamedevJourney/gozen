extends PopupBase


signal confirm_clips
signal confirm_file


@export var label: Label



func set_data(clip_amount: int) -> void:
	label.text = label.text % clip_amount


func _on_apply_to_all_button_pressed() -> void:
	confirm_clips.emit()
	close_popup()


func _on_apply_to_file_button_pressed() -> void:
	confirm_file.emit()
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
