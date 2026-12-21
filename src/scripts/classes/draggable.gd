class_name Draggable
extends RefCounted


const BASE_NAME: String = "<Draggable:%s-%s>"


var ids: Array[int] = []
var folders: Array[String] = []

var duration: int = 0 ## Duration in frames.
var is_file: bool = false ## ID's are file ids.

var is_library: bool = false ## File(s) from library, not files panel.
var library_item_ids: Array[String] = []
var library_items: Array[Dictionary] = []
var library_preview_files: Array[FileData] = []

var ignores: Array[PackedInt32Array] = [] ## Tracks[clip_ids]
var track_offset: int = 0
var frame_offset: int = 0
var mouse_offset: int = 30



func get_preview_files() -> Array[FileData]:
	if is_library:
		return library_preview_files
	var result: Array[FileData] = []
	for file_id: int in ids:
		var file: FileData = FileLogic.get_data(file_id)
		if file:
			result.append(file)
	return result


func _to_string() -> String:
	return BASE_NAME % ["new_clips" if is_file else "moving", ids]
