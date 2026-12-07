@tool
extends EditorScript


const EXTENSIONS_TO_SCAN: PackedStringArray = ["gd", "tscn"]
const IGNORE_FOLDERS: PackedStringArray = ["addons", ".godot", "translations", "theming"]

const TRANSLATIONS_DIR: String = "res://translations/"
const POT_FILENAME: String = "localization_template.pot"



func _run() -> void:
	# Updating all the files which might contain strings which need localizing.
	_debug("Scanning project for translatable files...")
	var files: PackedStringArray = []
	_scan_dir("res://", files)
	_debug("Found ", files.size(), " files.")
	ProjectSettings.set_setting("internationalization/locale/translations_pot_files", files)
	ProjectSettings.save()
	_debug("Project Settings saved!")

	# Generate the POT file.
	var pot_dialog: EditorFileDialog
	var pot_path: String = TRANSLATIONS_DIR.path_join(POT_FILENAME)
	var localization_node: Node = EditorInterface.get_base_control().find_child("*Localization*", true, false)
	if localization_node == null:
		return _error("Could not find LocalizationEditor node in editor tree!")
	for child: Node in localization_node.find_children("*", "EditorFileDialog", true, false):
		var dialog: EditorFileDialog = child as EditorFileDialog
		if dialog.file_mode == EditorFileDialog.FILE_MODE_SAVE_FILE:
			for filter_entry: String in dialog.filters:
				if filter_entry.contains("pot"):
					pot_dialog = dialog
	if pot_dialog == null:
		return _error("Could not find POT save EditorFileDialog inside LocalizationEditor!")
	_debug("Generating POT file at: ", pot_path)
	pot_dialog.file_selected.emit(pot_path)

	# Update PO files.
	var base_dir: String = ProjectSettings.globalize_path(TRANSLATIONS_DIR)
	var dir: DirAccess = DirAccess.open(base_dir)
	pot_path = ProjectSettings.globalize_path(pot_path)
	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.get_extension() == "po":
			var po_path: String = base_dir.path_join(file_name)
			var arguments: PackedStringArray = ["--update", "--backup=none", po_path, pot_path]
			var output: PackedStringArray = []
			_debug("Updating: ", po_path.get_file())
			if OS.execute("msgmerge", arguments, output, true) != 0:
				_error("Failed to update ", po_path.get_file())
				_error("Is 'msgmerge' in your system PATH?")
				_error("Output: ", output)
				return
		file_name = dir.get_next()
	EditorInterface.get_resource_filesystem().scan()
	_debug("Complete!")


func _scan_dir(path: String, result_array: PackedStringArray) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if !dir:
		_debug("An error occurred when trying to access the path: " + path)
		return
	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while file_name != "":
		if dir.current_is_dir():
			if file_name not in IGNORE_FOLDERS and not file_name.begins_with("."):
				_scan_dir(path.path_join(file_name), result_array)
		else:
			if file_name.get_extension() in EXTENSIONS_TO_SCAN:
				result_array.append(path.path_join(file_name))
		file_name = dir.get_next()


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % ["UpdateLocalizations", " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % ["UpdateLocalizations", " ".join(args)])
