extends PopupBase

signal confirmed(selected_color: Color)


@export var title_label: Label
@export var color_picker: ColorPicker
@export var create_button: Button


var _is_clip_mode: bool = false



func set_clip_mode() -> void:
	_is_clip_mode = true
	if title_label:
		title_label.text = tr("Add color clip")
	if create_button:
		create_button.text = tr("Create new color clip")


#--- Buttons ---

func _on_create_color_pressed() -> void:
	if _is_clip_mode:
		confirmed.emit(color_picker.color)
	else:
		FileLogic.add_colors([color_picker.color.to_html()])
	close_popup()


func _on_cancel_button_pressed() -> void:
	close_popup()
