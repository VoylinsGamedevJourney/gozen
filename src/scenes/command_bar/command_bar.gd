class_name CommandBar
extends Control


const MAX_COMMANDS: int = 6


@export var command_line: LineEdit
@export var command_buttons: VBoxContainer


var all_buttons: Array[Button] = []
var command_texts: PackedStringArray = []
var shown_buttons: Array[Button] = []
var selected_button_index: int = 0
var fuzzy_search: FuzzySearch = FuzzySearch.new()



func _ready() -> void:
	var button_group: ButtonGroup = ButtonGroup.new()
	fuzzy_search.max_results = MAX_COMMANDS
	command_line.grab_focus()

	for command_index: int in CommandManager.get_sorted_indexes():
		var command_name: String = CommandManager.commands[command_index]
		var action_name: String = CommandManager.actions[command_index]
		var command_button: Button = Button.new()

		if action_name.is_empty():
			command_button.text = command_name
		else:
			command_button.text = "%s [%s]" % [command_name, action_name]
		command_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		command_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		command_button.button_group = button_group
		command_button.toggle_mode = true
		command_button.visible = false

		if command_button.pressed.connect(_on_button_pressed.bind(command_index)) != OK:
			_error("Couldn't connect command button to '_on_button_pressed'!")

		command_buttons.add_child(command_button)
		all_buttons.append(command_button)
		command_texts.append(command_button.text)

	_update_visible_commands("")


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		PopupManager.close(PopupManager.COMMAND_BAR)

		get_viewport().set_input_as_handled()
	elif not shown_buttons.is_empty() and (event.is_action_pressed("ui_up") or event.is_action_pressed("ui_down")):
		var selection_offset: int = -1 if event.is_action_pressed("ui_up") else 1
		_select_button(selected_button_index + selection_offset)
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			PopupManager.close(PopupManager.COMMAND_BAR)


func _on_command_line_edit_text_changed(command_text: String) -> void:
	_update_visible_commands(command_text)


func _on_command_line_edit_text_submitted(_command_text: String) -> void:
	if not shown_buttons.is_empty():
		shown_buttons[selected_button_index].pressed.emit()
	else:
		PopupManager.close(PopupManager.COMMAND_BAR)


func _on_button_pressed(command_index: int) -> void:
	CommandManager.calls[command_index].call()
	PopupManager.close(PopupManager.COMMAND_BAR)


func _update_visible_commands(query_text: String) -> void:
	for command_button: Button in shown_buttons:
		command_button.visible = false
	shown_buttons.clear()

	if query_text.is_empty():
		var visible_count: int = mini(MAX_COMMANDS, all_buttons.size())
		for button_index: int in visible_count:
			var command_button: Button = all_buttons[button_index]
			command_button.visible = true
			command_buttons.move_child(command_button, button_index)
			shown_buttons.append(command_button)
	elif not command_texts.is_empty():
		var search_matches: Array[FuzzySearchMatch] = fuzzy_search.search_all(query_text, command_texts)
		for match_index: int in search_matches.size():
			var command_button: Button = all_buttons[search_matches[match_index].original_index]
			command_button.visible = true
			command_buttons.move_child(command_button, match_index)
			shown_buttons.append(command_button)
	_select_button(0)


func _select_button(button_index: int) -> void:
	if shown_buttons.is_empty():
		selected_button_index = 0
		return
	selected_button_index = clampi(button_index, 0, shown_buttons.size() - 1)
	shown_buttons[selected_button_index].button_pressed = true


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
