extends PopupBase


signal confirmed


@export var message_label: Label



func set_data(workspace_name: String) -> void:
	message_label.text = tr("Are you sure you want to delete the workspace '%s'?") % workspace_name


func _on_delete_workspace_button_pressed() -> void:
	confirmed.emit()
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
