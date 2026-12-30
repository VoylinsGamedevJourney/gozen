extends PopupBase
# Non re-linked files should be made tagged as "missing" but not deleted just
# in case, people can relink files manually.


@export var vbox: VBoxContainer



## This is basically our _ready() for the popup.
func set_data(file_names: Array[String]) -> void:
	for file_name: String in file_names:
		var label: Label = Label.new()
		label.text = file_name
		vbox.add_child(label)


func _on_close_button_pressed() -> void:
	close_popup()
