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
	_scan_dir("res://", files, EXTENSIONS_TO_SCAN)
	_debug("Found ", files.size(), " files.")
	ProjectSettings.set_setting("internationalization/locale/translations_pot_files", files)
	ProjectSettings.save()
	_debug("Project Settings saved!")

	# Generate the POT file.
	var pot_dialog: EditorFileDialog
	var pot_path: String = TRANSLATIONS_DIR.path_join(POT_FILENAME)
	var localization_node: Node = EditorInterface.get_base_control().find_child(
			"*Localization*", true, false)
	if not localization_node:
		return _error("Could not find LocalizationEditor node in editor tree!")
	for child: Node in localization_node.find_children("*", "EditorFileDialog", true, false):
		var dialog: EditorFileDialog = child as EditorFileDialog
		if dialog.file_mode == EditorFileDialog.FILE_MODE_SAVE_FILE:
			for filter_entry: String in dialog.filters:
				if filter_entry.contains("pot"):
					pot_dialog = dialog
	if not pot_dialog:
		return _error("Could not find POT save EditorFileDialog inside LocalizationEditor!")
	_debug("Generating POT file at: ", pot_path)
	pot_dialog.file_selected.emit(pot_path)
	_append_extra_translations(pot_path)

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


func _scan_dir(path: String, result_array: PackedStringArray, extensions: PackedStringArray = EXTENSIONS_TO_SCAN) -> void:
	var dir: DirAccess = DirAccess.open(path)
	if not dir:
		_debug("An error occurred when trying to access the path: " + path)
		return
	dir.list_dir_begin()
	var file_name: String = dir.get_next()
	while file_name != "":
		if dir.current_is_dir():
			if file_name not in IGNORE_FOLDERS and not file_name.begins_with("."):
				_scan_dir(path.path_join(file_name), result_array, extensions)
		else:
			if file_name.get_extension() in extensions:
				result_array.append(path.path_join(file_name))
		file_name = dir.get_next()


func _append_extra_translations(pot_path: String) -> void:
	if not FileAccess.file_exists(pot_path):
		return _error("Generated POT file not found at: ", pot_path)

	var pot_read_file: FileAccess = FileAccess.open(pot_path, FileAccess.READ)
	if not pot_read_file:
		return _error("Could not read POT file at: ", pot_path)
	var pot_content: String = pot_read_file.get_as_text()
	pot_read_file.close()

	var existing_msgids: Dictionary[String, bool] = _parse_existing_pot_msgids(pot_content)
	var extra_entries: Dictionary[String, PackedStringArray] = {}
	_collect_resource_strings(extra_entries)
	_collect_shortcut_strings(extra_entries)

	var appended_blocks: PackedStringArray = PackedStringArray()
	var added_count: int = 0
	for msgid_text: String in extra_entries:
		if msgid_text.is_empty() or existing_msgids.has(msgid_text):
			continue
		existing_msgids[msgid_text] = true

		var block_lines: PackedStringArray = PackedStringArray()
		for reference_path: String in extra_entries[msgid_text]:
			block_lines.append("#: %s" % reference_path.trim_prefix("res://"))
		block_lines.append(_format_pot_msgid(msgid_text))
		block_lines.append("msgstr \"\"")
		appended_blocks.append("\n".join(block_lines))
		added_count += 1
	if appended_blocks.is_empty():
		_debug("No new extra translation strings to append.")
		return

	var separator: String = "\n\n"
	if pot_content.ends_with("\n\n"):
		separator = ""
	elif pot_content.ends_with("\n"):
		separator = "\n"

	var pot_write_file: FileAccess = FileAccess.open(pot_path, FileAccess.WRITE)
	if not pot_write_file:
		return _error("Could not write POT file at: ", pot_path)
	pot_write_file.store_string(pot_content + separator + "\n\n".join(appended_blocks) + "\n")
	pot_write_file.close()
	_debug("Appended ", added_count, " extra translation strings to POT.")


func _collect_resource_strings(extra_entries: Dictionary[String, PackedStringArray]) -> void:
	var tres_files: PackedStringArray = []
	_scan_dir("res://", tres_files, PackedStringArray(["tres"]))
	for resource_path: String in tres_files:
		var loaded_resource: Resource = ResourceLoader.load(resource_path)
		if loaded_resource is Effect:
			var is_transition: bool = resource_path.contains("/transitions/")
			_collect_effect_strings(loaded_resource as Effect, resource_path, is_transition, extra_entries)
		elif loaded_resource is GoZenModule:
			_collect_module_strings(loaded_resource as GoZenModule, resource_path, extra_entries)


func _is_resource_tres(resource_path: String) -> bool:
	var file: FileAccess = FileAccess.open(resource_path, FileAccess.READ)
	if file:
		var header_line: String = file.get_line()
		file.close()
		return header_line.contains("type=\"Resource\"")
	return false


func _collect_effect_strings(effect_resource: Effect, source_ref: String, is_transition: bool, extra_entries: Dictionary[String, PackedStringArray]) -> void:
	_add_extra_entry(extra_entries, effect_resource.nickname, source_ref)
	_add_extra_entry(extra_entries, effect_resource.tooltip, source_ref)
	for effect_param: EffectParam in effect_resource.params:
		if effect_param:
			var param_label: String = (
					effect_param.nickname
					if is_transition
					else Format.capitalize_first(effect_param.nickname.trim_prefix("param_")))
			_add_extra_entry(extra_entries, param_label, source_ref)
			_add_extra_entry(extra_entries, effect_param.tooltip, source_ref)


func _collect_module_strings(module_resource: GoZenModule, source_ref: String, extra_entries: Dictionary[String, PackedStringArray]) -> void:
	for module_effect: GoZenModuleEffect in module_resource.custom_effects:
		if module_effect and module_effect.effect:
			if not module_effect.effect.resource_path.is_empty():
				_collect_effect_strings(
						module_effect.effect, module_effect.effect.resource_path, false, extra_entries)
			else:
				_collect_effect_strings(module_effect.effect, source_ref, false, extra_entries)

	for module_transition: GoZenModuleTransition in module_resource.custom_transitions:
		if module_transition and module_transition.transition:
			if not module_transition.transition.resource_path.is_empty():
				_collect_effect_strings(
						module_transition.transition, module_transition.transition.resource_path, true, extra_entries)
			else:
				_collect_effect_strings(module_transition.transition, source_ref, true, extra_entries)
	if module_resource.settings.is_empty():
		return

	var folder_name: String = source_ref.get_base_dir().get_file()
	var display_name: String = module_resource.name if not module_resource.name.is_empty() else folder_name
	if display_name.begins_with("Core "):
		display_name = display_name.trim_prefix("Core ")
	elif display_name.ends_with(" Core"):
		display_name = display_name.trim_suffix(" Core")
	else:
		display_name = display_name.replace("Core", "").strip_edges()
	_add_extra_entry(extra_entries, display_name, source_ref)

	for module_setting: GoZenModuleSetting in module_resource.settings:
		if module_setting:
			_add_extra_entry(extra_entries, module_setting.name, source_ref)
			_add_extra_entry(extra_entries, module_setting.description, source_ref)
			for option_key: Variant in module_setting.options.keys():
				_add_extra_entry(extra_entries, str(option_key), source_ref)


func _collect_shortcut_strings(extra_entries: Dictionary[String, PackedStringArray]) -> void:
	for property_info: Dictionary in ProjectSettings.get_property_list():
		var property_name: String = str(property_info.get("name", ""))
		if not property_name.begins_with("input/"):
			continue
		var action_name: String = property_name.trim_prefix("input/")
		if action_name.begins_with("ui_") or action_name.begins_with("_"):
			continue
		_add_extra_entry(extra_entries, Format.capitalize_first(action_name), "project.godot")


func _add_extra_entry(extra_entries: Dictionary[String, PackedStringArray], text: String, source_ref: String) -> void:
	if not text.is_empty():
		if not extra_entries.has(text):
			extra_entries[text] = PackedStringArray([source_ref])
		elif not extra_entries[text].has(source_ref):
			extra_entries[text].append(source_ref)


func _parse_existing_pot_msgids(pot_content: String) -> Dictionary[String, bool]:
	var msgids: Dictionary[String, bool] = {}
	var lines: PackedStringArray = pot_content.split("\n")
	var is_reading_msgid: bool = false
	var current_msgid: String = ""
	for raw_line: String in lines:
		var line: String = raw_line.strip_edges()
		if is_reading_msgid:
			if line.begins_with("\"") and line.ends_with("\"") and line.length() >= 2:
				current_msgid += _unescape_po_string(line.substr(1, line.length() - 2))
				continue
			msgids[current_msgid] = true
			is_reading_msgid = false
			current_msgid = ""
		if line.begins_with("msgid \"") and line.ends_with("\"") and line.length() >= 8:
			is_reading_msgid = true
			current_msgid = _unescape_po_string(line.substr(7, line.length() - 8))
	if is_reading_msgid:
		msgids[current_msgid] = true
	return msgids


func _unescape_po_string(escaped_text: String) -> String:
	var result: String = ""
	var index: int = 0
	var text_length: int = escaped_text.length()
	while index < text_length:
		var current_char: String = escaped_text[index]
		if current_char == "\\" and index + 1 < text_length:
			var next_char: String = escaped_text[index + 1]
			# Match statements are slow in GDScript, so welcome ugly code! :D
			if   next_char == "n":  result += "\n"
			elif next_char == "t":  result += "\t"
			elif next_char == "r":  result += "\r"
			elif next_char == "\"": result += "\""
			elif next_char == "\\": result += "\\"
			else: result += next_char
			index += 2
			continue
		result += current_char
		index += 1
	return result


func _escape_po_string(plain_text: String) -> String:
	return (plain_text.replace("\\", "\\\\").replace("\"", "\\\"")\
				.replace("\r", "\\r").replace("\t", "\\t").replace("\n", "\\n"))


func _format_pot_msgid(msgid_text: String) -> String:
	if not msgid_text.contains("\n"):
		return "msgid \"%s\"" % _escape_po_string(msgid_text)

	var lines: PackedStringArray = msgid_text.split("\n")
	var formatted_lines: PackedStringArray = PackedStringArray(["msgid \"\""])
	for line_index: int in lines.size():
		var line_text: String = lines[line_index]
		if line_index == lines.size() - 1 and line_text.is_empty():
			break
		var suffix: String = "\\n" if line_index < lines.size() - 1 else ""
		formatted_lines.append("\"%s%s\"" % [_escape_po_string(line_text), suffix])
	return "\n".join(formatted_lines)


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % ["UpdateLocalizations", " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % ["UpdateLocalizations", " ".join(args)])
