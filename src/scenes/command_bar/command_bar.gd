class_name CommandBar
extends Control


const MAX_COMMANDS: int = 5


@export var command_line: LineEdit
@export var command_buttons: VBoxContainer


var shown_buttons: Array[Button] = []
var selected_button: int = 0



func _ready() -> void:
	var button_group:ButtonGroup = ButtonGroup.new()
	command_line.grab_focus()

	for index: int in CommandManager.get_sorted_indexes():
		var button: Button = Button.new()

		button.text = CommandManager.get_text(index)
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.button_group = button_group
		button.toggle_mode = true
		if button.pressed.connect(_on_button_pressed.bind(index)):
			_error("Couldn't connect command button to '_on_button_pressed'!")

		if command_buttons.get_child_count() >= MAX_COMMANDS:
			button.visible = false
		else:
			shown_buttons.append(button)

		command_buttons.add_child(button)
	if not shown_buttons.is_empty():
		shown_buttons[0].button_pressed = true


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		PopupManager.close(PopupManager.COMMAND_BAR)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_up") and not shown_buttons.is_empty():
		selected_button = clampi(selected_button - 1, 0, shown_buttons.size() - 1)
		shown_buttons[selected_button].button_pressed = true
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_down") and not shown_buttons.is_empty():
		selected_button = clampi(selected_button + 1, 0, shown_buttons.size() - 1)
		shown_buttons[selected_button].button_pressed = true
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_event: InputEventMouseButton = event as InputEventMouseButton
		if mouse_event.pressed and mouse_event.button_index == MouseButton.MOUSE_BUTTON_LEFT:
			_close()


func _on_command_line_edit_text_changed(command_text: String) -> void:
	var buttons: Array[ButtonScore] = []
	shown_buttons.clear()
	selected_button = 0

	for button: Button in command_buttons.get_children():
		buttons.append(ButtonScore.new(button, command_text))
	buttons.sort_custom(ButtonScore.sort_scores)

	for i: int in buttons.size():
		var button: Button = buttons[i].button
		var is_shown: bool = i < MAX_COMMANDS and buttons[i].score != 0
		button.visible = is_shown
		if is_shown:
			command_buttons.move_child(button, shown_buttons.size())
			shown_buttons.append(button)

	if not shown_buttons.is_empty():
		shown_buttons[0].button_pressed = true


func _on_command_line_edit_text_submitted(_command_text: String) -> void:
	for button: Button in command_buttons.get_children():
		if button.visible:
			if selected_button != 0:
				selected_button -= 1
				continue
			button.pressed.emit()
			return
	_close()


func _on_button_pressed(index: int) -> void:
	CommandManager.get_call(index).call()
	_close()


func _close() -> void:
	PopupManager.close(PopupManager.COMMAND_BAR)



class ButtonScore:
	var button: Button
	var score: int


	func _init(button_node: Button, command_text: String) -> void:
		button = button_node
		score = Utils.get_fuzzy_score(command_text, button.text)

	static func sort_scores(a: ButtonScore, b: ButtonScore) -> bool:
		return a.score > b.score



#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])

