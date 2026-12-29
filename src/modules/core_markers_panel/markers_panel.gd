extends PanelContainer


@export var markers_text_edit: TextEdit
@export var markers_option_button: OptionButton


var markers_text: Array[String] = []



func _ready() -> void:
	markers_text.resize(5) # Default amount of markers.

	Project.project_ready.connect(_on_markers_updated)
	MarkerLogic.added.connect(_on_markers_updated.unbind(1))
	MarkerLogic.updated.connect(_on_markers_updated.unbind(1))
	MarkerLogic.removed.connect(_on_markers_updated.unbind(1))
	_on_markers_updated()


func _on_copy_markers_button_pressed() -> void:
	DisplayServer.clipboard_set(markers_text_edit.text)
	NotificationManager.info(tr("Markers copied to clipboard"))


func _on_markers_updated() -> void:
	# Resetting strings + options.
	markers_text.fill("")
	markers_option_button.clear()

	var total_time: float = Project.data.timeline_end / Project.data.framerate
	var has_hours: bool = total_time >= 3600

	# Updating the options button.
	var marker_names: Array[String] = Settings.get_marker_names()
	var marker_colors: Array[Color] = Settings.get_marker_colors()
	var icon_image: Image = Image.create(16, 16, false, Image.FORMAT_RGB8)
	var prefix: String = Settings.get_module_setting("core_markers_panel", "marker_prefix", "")
	var suffix: String = Settings.get_module_setting("core_markers_panel", "marker_suffix", "")
	for id: int in marker_names.size():
		var icon: Image = icon_image.duplicate()
		icon.fill(marker_colors[id])
		markers_option_button.add_icon_item(ImageTexture.create_from_image(icon), marker_names[id], id)

	# Updating the texts.
	var selected: int = markers_option_button.selected
	for marker: MarkerData in MarkerLogic.markers:
		var time: String = Format.time_str_from_frame(marker.frame_nr, Project.data.framerate, true)
		if not has_hours:
			time = time.trim_prefix("00:")

		markers_text[marker.type] += "%s%s%s%s\n" % [prefix, time, suffix, marker.text]
	markers_option_button.selected = max(0, selected)
	_on_markers_button_item_selected(markers_option_button.selected)


func _on_markers_button_item_selected(index: int) -> void:
	markers_text_edit.text = markers_text[index]
