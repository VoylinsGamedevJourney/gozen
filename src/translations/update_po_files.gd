@tool
extends EditorScript


const POT: String = "localization_template.pot"
const PATH: String = "res://translations/"



func _run() -> void:
	var base_dir: String = ProjectSettings.globalize_path(PATH)
	var pot_path: String = base_dir.path_join(POT)
	var dir: DirAccess = DirAccess.open(base_dir)
	dir.list_dir_begin()

	var file_name: String = dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.get_extension() == "po":
			var po_path: String = base_dir.path_join(file_name)
			if !_merge_po_file(po_path, pot_path):
				_debug("Failed!")
				return
		file_name = dir.get_next()

	EditorInterface.get_resource_filesystem().scan()
	_debug("Complete!")


func _merge_po_file(po_path: String, pot_path: String) -> bool:
	var arguments: PackedStringArray = ["--update", "--backup=none", po_path, pot_path]
	var output: PackedStringArray = []

	_debug("Updating: ", po_path.get_file())
	if OS.execute("msgmerge", arguments, output, true) != 0:
		_error("Failed to update ", po_path.get_file())
		_error("Is 'msgmerge' in your system PATH?")
		_error("Output: ", output)
		return false
	return true


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % ["UpdatePOFiles", " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % ["UpdatePOFiles", " ".join(args)])
