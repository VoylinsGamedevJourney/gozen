class_name DataManager
extends RefCounted



static func get_data(instance: RefCounted) -> Dictionary:
	if instance.has_method("serialize"):
		return instance.call("serialize")

	var data: Dictionary = {}
	for property: Dictionary in instance.get_property_list():
		if property.name[0] != '_' and property.usage in [4096, 4102, 69632]:
			data[property.name] = instance.get(str(property.name))
	return data


static func save_data(save_path: String, instance: RefCounted) -> int:
	var tmp_path: String = save_path + ".tmp"
	var file: FileAccess = FileAccess.open(tmp_path, FileAccess.WRITE)
	if FileAccess.get_open_error():
		_error("Something went wrong opening file '%s'!" % tmp_path)
		return ERR_FILE_CANT_OPEN

	var data: Dictionary = get_data(instance)
	if !file.store_string(var_to_str(data)) or file.get_error():
		_error("Something went wrong storing data to file '%s'!" % tmp_path)
		return file.get_error()

	file.close()

	# Verify that the tmp file is actually correct or not.
	if not FileAccess.file_exists(tmp_path):
		_error("Temporary save file '%s' was not found!" % tmp_path)
		return ERR_FILE_NOT_FOUND

	# Make certain that tmp file isn't empty.
	if FileAccess.get_size(tmp_path) == 0:
		_error("Temporary save file '%s' has size 0!" % tmp_path)
		return ERR_FILE_CORRUPT

	# Remove original data.
	if FileAccess.file_exists(save_path):
		if DirAccess.remove_absolute(save_path):
			_error("Problem happened on removing '%s'!" % save_path)

	# Rename to replace original data.
	var rename_err: Error = DirAccess.rename_absolute(tmp_path, save_path)
	if rename_err != OK:
		_error("Problem happened on renaming '%s' to '%s'!" % [tmp_path, save_path])
		return rename_err
	return OK


static func load_data(a_path: String, instance: RefCounted) -> int:
	var file: FileAccess
	if !FileAccess.file_exists(a_path):
		return ERR_FILE_NOT_FOUND

	file = FileAccess.open(a_path, FileAccess.READ)
	if FileAccess.get_open_error():
		return ERR_FILE_CANT_OPEN

	var parsed: Variant = str_to_var(file.get_as_text())
	if not parsed is Dictionary:
		_error("Corrupt or invalid data in '%s'!" % a_path)
		return ERR_FILE_CORRUPT
	var data: Dictionary = parsed as Dictionary
	if instance.has_method("deserialize"):
		instance.call("deserialize", data)
		return OK

	for key: String in data.keys():
		instance.set(key, data[key])
	return OK


#--- Print logic ---

static func _debug(...args: Array) -> void: print_rich(Format.DEBUG % ["DataManager", " ".join(args)])
static func _error(...args: Array) -> void: push_error(Format.ERROR % ["DataManager", " ".join(args)])
