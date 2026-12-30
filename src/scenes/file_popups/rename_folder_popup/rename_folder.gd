extends PopupBase


@export var rename_line_edit: LineEdit


var folder: String
var folder_path: String
var confirm_callback: Callable = Callable()



func set_data(folder_name: String, path: String, callback: Callable = Callable()) -> void:
	folder = folder_name
	folder_path = path
	confirm_callback = callback
	rename_line_edit.text = folder
	rename_line_edit.grab_focus()
	rename_line_edit.select_all()


func _on_save_button_pressed() -> void:
	_on_rename_folder_line_edit_text_submitted(rename_line_edit.text)


func _on_rename_folder_line_edit_text_submitted(new_nickname: String) -> void:
	var new_folder_name: String = new_nickname.strip_edges()
	if new_folder_name not in ["", "/"] and new_folder_name != folder:
		var parent_path: String = folder_path.trim_suffix("/").get_base_dir()
		var new_path: String = ""
		if parent_path == "/":
			new_path = "/" + new_folder_name + "/"
		else:
			new_path = parent_path + "/" + new_folder_name + "/"
		if confirm_callback.is_valid():
			confirm_callback.call(folder_path, new_path)
		else:
			FolderLogic.rename(folder_path, new_path)
	close_popup()


func _on_cancel_button_pressed() -> void:
	close_popup()
