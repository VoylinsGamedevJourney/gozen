extends PopupBase


signal confirmed(new_speed: float, preserve_pitch: bool)


@export var spinbox_speed: SpinBox
@export var button_preserve_pitch: CheckButton



## This is basically our _ready() for the popup.
func set_data(speed: float, preserve_pitch: bool = false) -> void:
	spinbox_speed.value = speed
	spinbox_speed.get_line_edit().grab_focus()
	spinbox_speed.get_line_edit().text_submitted.connect(_on_enter_pressed.unbind(1))
	button_preserve_pitch.button_pressed = preserve_pitch


func _on_enter_pressed() -> void:
	# Call deferred, so the spinbox has time to read the value of the just submitted text.
	_on_apply_button_pressed.call_deferred()


func _on_apply_button_pressed() -> void:
	confirmed.emit(spinbox_speed.value, button_preserve_pitch.button_pressed)
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
