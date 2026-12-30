extends PopupBase
# Non re-linked files should be made tagged as "missing" but not deleted just
# in case, people can relink files manually.

signal confirmed


@export var vbox: VBoxContainer



## This is basically our _ready() for the popup.
func set_data(files: Array[FileData]) -> void:
	for file: FileData in files:
		var label: Label = Label.new()
		label.text = file.nickname + " (" + file.path + ")"
		label.tooltip_text = file.nickname + "\n(" + file.path + ")"
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.size_flags_horizontal = Control.SIZE_FILL
		label.custom_minimum_size.x = 200
		vbox.add_child(label)


func _on_shorten_button_pressed() -> void:
	confirmed.emit()
	close_popup()


func _on_close_button_pressed() -> void:
	close_popup()
