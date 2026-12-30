extends PopupBase


signal confirmed(new_frame: float)


@export var spinbox: SpinBox



func _ready() -> void:
	spinbox.get_line_edit().text_submitted.connect(_on_enter_pressed.unbind(1))
	set_data()


## This is basically our _ready() for the popup.
func set_data(frame: int = EditorCore.frame_nr, max_frame: int = Project.data.timeline_end) -> void:
	spinbox.max_value = max_frame
	spinbox.value = frame
	spinbox.get_line_edit().grab_focus()


func _on_enter_pressed() -> void:
	_on_apply_button_pressed.call_deferred()


func _on_apply_button_pressed() -> void:
	EditorCore.set_frame(spinbox.value as int)
	Timeline.focus_on_playhead()
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
