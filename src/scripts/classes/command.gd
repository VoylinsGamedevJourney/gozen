class_name Command


var command: StringName
var callable: Callable
var action: StringName



func _init(command_text: StringName, cmd_callable: Callable, action_text: StringName) -> void:
	command = command_text
	callable = cmd_callable
	action = action_text
