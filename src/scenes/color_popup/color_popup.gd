extends Control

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


#--- Buttons ---

func _on_create_color_pressed() -> void:
	if _is_clip_mode:
		confirmed.emit(color_picker.color)
	else:
		FileLogic.add_colors([color_picker.color.to_html()])
	PopupManager.close(PopupManager.COLOR_PICKER)


func _on_cancel_button_pressed() -> void:
	PopupManager.close(PopupManager.COLOR_PICKER)
