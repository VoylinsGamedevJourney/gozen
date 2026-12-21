@tool
extends EditorPlugin


const WORKSHOP_PANEL_SCENE: PackedScene = preload("uid://y6ivy5amrtb4")


var _workshop_panel: Control = null



func _enter_tree() -> void:
	_workshop_panel = WORKSHOP_PANEL_SCENE.instantiate() as Control
	EditorInterface.get_editor_main_screen().add_child(_workshop_panel)
	_make_visible(false)


func _exit_tree() -> void:
	if is_instance_valid(_workshop_panel):
		_workshop_panel.queue_free()
	_workshop_panel = null


func _make_visible(visible: bool) -> void:
	if is_instance_valid(_workshop_panel):
		_workshop_panel.visible = visible
		if visible and _workshop_panel.has_method("on_panel_shown"):
			_workshop_panel.call("on_panel_shown")


func _has_main_screen() -> bool: return true
func _get_plugin_name() -> String: return "Workshop"


func _get_plugin_icon() -> Texture2D:
	var editor_theme: Theme = EditorInterface.get_editor_theme()
	if editor_theme and editor_theme.has_icon(&"AssetLib", &"EditorIcons"):
		return editor_theme.get_icon(&"AssetLib", &"EditorIcons")
	return load("uid://dfxltgi71luah") as Texture2D
