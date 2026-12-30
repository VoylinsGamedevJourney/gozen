class_name PopupBase
extends PanelContainer


var popup_id: int = -1
var close_on_outside_click: bool = true


var _active_dialog: Window = null



func _input(event: InputEvent) -> void:
	if _can_handle_popup_input() and event.is_action_pressed("ui_cancel", false, true):
		close_popup()
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if close_on_outside_click and _can_handle_popup_input() and event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			close_popup()


func close_popup() -> void:
	if popup_id != -1:
		PopupManager.close(popup_id)


func _can_handle_popup_input() -> bool:
	return _active_dialog == null


func _clear_active_dialog(dialog: Window) -> void:
	if _active_dialog == dialog:
		_active_dialog = null


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
