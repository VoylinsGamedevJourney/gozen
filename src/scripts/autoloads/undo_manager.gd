extends Node


var _data: UndoRedo = UndoRedo.new()



func _ready() -> void:
	_data.max_steps = 200
	tree_exiting.connect(_on_closing_editor)


func _on_closing_editor() -> void:
	_data.clear_history()
	_data.free()


#--- Handling ---

func has_undo() -> bool: return _data.has_undo()
func undo() -> bool:	 return _data.undo()

func has_redo() -> bool: return _data.has_redo()
func redo() -> bool:	 return _data.redo()

func create_action(title: String, merge_mode: int = 0) -> void: _data.create_action(title, merge_mode)

func add_do(method: Callable) -> void:	 _data.add_do_method(method)
func add_undo(method: Callable) -> void: _data.add_undo_method(method)

func commit_action(execute: bool = true) -> void: _data.commit_action(execute)

func clear_history() -> void: _data.clear_history()

func get_history_count() -> int: return _data.get_history_count()
func get_current_action() -> int: return _data.get_current_action()
func get_action_name(action_index: int) -> String: return _data.get_action_name(action_index)


func jump_to_action(target_index: int) -> void:
	var history_count: int = _data.get_history_count()
	var clamped_target: int = clampi(target_index, -1, history_count - 1)
	while _data.get_current_action() > clamped_target:
		if not _data.undo():
			break
	while _data.get_current_action() < clamped_target:
		if not _data.redo():
			break


#--- History popup ---

func open_history() -> void:
	var popup: Control = PopupManager.get_popup(PopupManager.UNDO_REDO_HISTORY)
	popup.call("set_data")
