extends PopupBase


@export var button_save_on_exit: Button


var callback: Callable



func set_data(function: Callable) -> void:
	callback = function
	button_save_on_exit.grab_focus()


func close_popup() -> void:
	if Settings.get_auto_save() and Project.auto_save_timer != null:
		Project.auto_save_timer.paused = false
	super()


#--- Button handling ---

func _on_save_project_button_pressed() -> void:
	if Project.get_project_path().is_empty():
		var dialog: FileDialog = PopupManager.create_file_dialog(
				tr("Save project as ..."),
				FileDialog.FILE_MODE_SAVE_FILE,
				["*%s;%s" % [Project.EXTENSION, tr("GoZen project file")]])
		dialog.current_dir = Project.get_picker_path(OS.SYSTEM_DIR_MOVIES)
		dialog.file_selected.connect(func(selected_path: String) -> void:
				Project._save_as(selected_path)
				_execute_callback_and_close.call_deferred(), CONNECT_ONE_SHOT)
		dialog.canceled.connect(func() -> void:
				visible = true, CONNECT_ONE_SHOT)
		add_child(dialog)
		dialog.popup_centered()
		return
	Project.save()
	_execute_callback_and_close()


func _on_dont_save_button_pressed() -> void:
	_execute_callback_and_close()


func _on_cancel_button_pressed() -> void:
	close_popup()


func _execute_callback_and_close() -> void:
	var pending_callback: Callable = callback
	close_popup()
	if pending_callback.is_valid():
		pending_callback.call()
