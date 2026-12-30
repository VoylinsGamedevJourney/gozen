extends PopupBase


@export var label_render_time: Label
@export var label_path: Label


var path: String



## This is basically our _ready() for the popup.
func set_data(encoding_time: int, export_path: String) -> void:
	path = export_path
	label_path.text = path
	label_path.tooltip_text = path
	label_render_time.text = Format.time_str(encoding_time / 1000.0)
	DisplayServer.window_request_attention()


func _on_open_video_button_pressed() -> void:
	OS.shell_open(path)


func _on_open_folder_button_pressed() -> void:
	OS.shell_open(ProjectSettings.globalize_path(path).get_base_dir())


func _on_close_button_pressed() -> void:
	close_popup()
