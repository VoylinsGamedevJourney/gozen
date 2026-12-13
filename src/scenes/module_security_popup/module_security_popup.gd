extends Control


signal confirmed
signal canceled


@export var module_name: Label
@export var summary: RichTextLabel
@export var check_box: CheckBox
@export var cancel_button: Button
@export var install_button: Button



## This is basically our _ready() for the popup.
func set_data(module: String, data: PackedStringArray, is_already_used: bool) -> void:
	module_name.text = module
	install_button.text = tr("Use anyway") if is_already_used else tr("Install anyway")
	cancel_button.grab_focus()

	# If the second value of the `data` is empty, we should hide the checkbox.
	if data[1].is_empty():
		check_box.visible = false
		summary.push_color(Color.RED)
		summary.add_text(data[0])
		return

	# Each entry has as even lines the warning or explanation of why it is dangerous.
	# Un-even lines are the actually lines of the file to show where the warning occured.
	# Explanations should be in red.
	# Other parts should have be grey.
	for i: int in data.size() / 2.0:
		var index: int = i * 2
		var context: String = data[index + 1]
		summary.push_color(Color.RED)
		summary.add_text(data[index])
		summary.pop()
		summary.add_text("\n")
		summary.push_color(Color.GRAY)
		summary.add_text(context)
		summary.pop()
		summary.add_text("\n\n")
	summary.scroll_to_line(0)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel", false, true):
		_on_cancel_button_pressed()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_on_cancel_button_pressed()


func _on_check_box_toggled(toggled_on: bool) -> void:
	install_button.disabled = !toggled_on


func _on_install_anyway_button_pressed() -> void:
	confirmed.emit()
	PopupManager.close(PopupManager.MODULE_SECURITY)


func _on_cancel_button_pressed() -> void:
	canceled.emit()
	PopupManager.close(PopupManager.MODULE_SECURITY)
