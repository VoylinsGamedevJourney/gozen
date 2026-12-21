extends Node


signal modules_updated


const PATH_MODULES_LOCAL: String = "res://modules/"


var loaded_modules: Dictionary = {}
var loaded_gozen_modules: Array[GoZenModule] = []

var _trusted_scene_sums: Dictionary = {}
var _declined_update_sums: Dictionary[String, bool] = {}

var _startup_security_queue: Array[Dictionary] = []
var _security_prompt_queue: Array[Dictionary] = []
var _is_security_popup_active: bool = false



func get_config_file() -> String:
	return Utils.get_config_dir().path_join("modules_config.json")


func get_trusted_scenes_file() -> String:
	return Utils.get_config_dir().path_join("trusted_scenes.json")


func get_modules_global_path() -> String:
	return Utils.get_config_dir().path_join("modules")


func _enter_tree() -> void:
	if !DirAccess.dir_exists_absolute(get_modules_global_path()):
		if DirAccess.make_dir_absolute(get_modules_global_path()) not in [ERR_ALREADY_EXISTS, OK]:
			_error("'%s' could not be created!" % get_modules_global_path())
	_load_config()
	_load_trusted_scenes()
	_apply_modules()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_check_module_updates.call_deferred()


func _load_config() -> void:
	if FileAccess.file_exists(get_config_file()):
		var file: FileAccess = FileAccess.open(get_config_file(), FileAccess.READ)
		if file == null:
			_error("Couldn't open config file at '%s'!" % get_config_file())
			return
		var data: Variant = JSON.parse_string(file.get_as_text())
		file.close()
		if typeof(data) == TYPE_DICTIONARY:
			loaded_modules = data


func _save_config() -> void:
	var file: FileAccess = FileAccess.open(get_config_file(), FileAccess.WRITE)
	if file == null:
		return _error("Couldn't open config file for writing at '%s'!" % get_config_file())
	if !file.store_string(JSON.stringify(loaded_modules, "\t")) or file.get_error():
		_error("Couldn't store string to config file!")
	file.close()


func _load_trusted_scenes() -> void:
	if FileAccess.file_exists(get_trusted_scenes_file()):
		var file: FileAccess = FileAccess.open(get_trusted_scenes_file(), FileAccess.READ)
		if file == null:
			return
		var data: Variant = JSON.parse_string(file.get_as_text())
		file.close()
		if typeof(data) == TYPE_DICTIONARY:
			_trusted_scene_sums = data


func _save_trusted_scenes() -> void:
	var file: FileAccess = FileAccess.open(get_trusted_scenes_file(), FileAccess.WRITE)
	if file == null:
		return _error("Couldn't open trusted scenes file for writing at '%s'!" % get_trusted_scenes_file())
	file.store_string(JSON.stringify(_trusted_scene_sums, "\t"))
	file.close()


func _apply_modules() -> void:
	var is_safe_mode: bool = OS.get_cmdline_args().has("--safe-mode")
	var pending_filenames: Dictionary[String, bool] = {}
	if !OS.has_feature("lite") and !is_safe_mode:
		var startup_config_changed: bool = false
		for filename: String in loaded_modules.keys():
			var dict: Dictionary = loaded_modules[filename]
			if dict.get("enabled", false):
				var path: String = get_modules_global_path().path_join(filename)
				if !FileAccess.file_exists(path):
					continue

				var current_md5: String = FileAccess.get_md5(path)
				var saved_md5: String = str(dict.get("md5", ""))
				var is_security_accepted: bool = dict.get("security_accepted", false) as bool

				if !is_security_accepted or (!current_md5.is_empty() and saved_md5 != current_md5):
					var security_issues: PackedStringArray = PCKChecker.submit(path)
					if !security_issues.is_empty():
						pending_filenames[filename] = true
						_startup_security_queue.append({
								"filename": filename,
								"path": path,
								"issues": security_issues })
						continue
					dict["security_accepted"] = true
					if !current_md5.is_empty():
						dict["md5"] = current_md5
					startup_config_changed = true
				if !ProjectSettings.load_resource_pack(path):
					_error("Couldn't load resource at '%s'!" % path)
		if startup_config_changed:
			_save_config()
	if !DirAccess.dir_exists_absolute(PATH_MODULES_LOCAL):
		return
	for module_dir: String in DirAccess.get_directories_at(PATH_MODULES_LOCAL):
		if module_dir.begins_with("."):
			continue
		elif OS.has_feature("lite") and module_dir.begins_with("extra_"):
			continue

		var module_dir_path: String = PATH_MODULES_LOCAL.path_join(module_dir)
		register_module_uids(module_dir_path)

		var module_tres: String = module_dir_path.path_join("module.tres")
		if ResourceLoader.exists(module_tres):
			var module_resource: Resource = load(module_tres)
			if module_resource is GoZenModule:
				loaded_gozen_modules.append(module_resource)
	if !OS.has_feature("lite") and !is_safe_mode:
		var config_changed: bool = false
		for filename: String in loaded_modules.keys():
			if pending_filenames.has(filename):
				continue

			var module_config: Dictionary = loaded_modules[filename]
			if !module_config.get("enabled", false):
				continue

			for module: GoZenModule in loaded_gozen_modules:
				if module.resource_path.get_base_dir().get_file() == filename.get_basename() or module.name.to_lower().replace(" ", "_") == filename.get_basename():
					var module_version: String = module.get_version()
					if module_config.get("name") == filename or str(module_config.get("version", "")) != module_version or str(module_config.get("description", "")) != module.description:
						module_config["name"] = module.name
						module_config["description"] = module.description
						module_config["version"] = module_version
						config_changed = true
					break
		if config_changed:
			_save_config()


func process_startup_security_prompts() -> void:
	if OS.has_feature("lite") or OS.get_cmdline_args().has("--safe-mode"):
		_startup_security_queue.clear()
		return
	if _startup_security_queue.is_empty():
		return

	var pending_entry: Dictionary = _startup_security_queue.pop_front()
	var filename: String = str(pending_entry.get("filename", ""))
	var module_path: String = str(pending_entry.get("path", ""))
	var issues: PackedStringArray = pending_entry.get("issues", PackedStringArray()) as PackedStringArray
	show_security_popup(
			filename,
			issues,
			func() -> void:
				_activate_accepted_startup_module(filename, module_path)
				process_startup_security_prompts.call_deferred(),
			func() -> void:
				set_module_enabled(filename, false)
				process_startup_security_prompts.call_deferred(),
			true)


func _activate_accepted_startup_module(filename: String, module_path: String) -> void:
	if !_is_uncompressed_pck(module_path):
		return

	var load_result: Dictionary = _load_and_register_module(module_path, filename.get_basename())
	if !(load_result.get("loaded", false) as bool):
		return

	if loaded_modules.has(filename):
		var module_config: Dictionary = loaded_modules[filename]
		module_config["enabled"] = true
		module_config["security_accepted"] = true
		module_config["md5"] = FileAccess.get_md5(module_path)
		module_config["name"] = load_result.get("name", filename)
		module_config["description"] = load_result.get("description", "Custom module")
		module_config["version"] = load_result.get("version", "1.0")
		_save_config()
	modules_updated.emit()


func show_security_popup(module_display_name: String, issues: PackedStringArray, on_confirmed: Callable, on_canceled: Callable = Callable(), is_already_used: bool = false) -> void:
	_security_prompt_queue.append({
			"module_name": module_display_name,
			"issues": issues,
			"on_confirmed": on_confirmed,
			"on_canceled": on_canceled,
			"is_already_used": is_already_used })
	if !PopupManager._open_popups.has(PopupManager.MODULE_SECURITY):
		_is_security_popup_active = false
	if !_is_security_popup_active:
		_open_next_security_popup()


func _open_next_security_popup() -> void:
	if _security_prompt_queue.is_empty():
		_is_security_popup_active = false
		return

	_is_security_popup_active = true
	var prompt_request: Dictionary = _security_prompt_queue.pop_front()
	var module_display_name: String = str(prompt_request.get("module_name", ""))
	var issues: PackedStringArray = prompt_request["issues"] as PackedStringArray
	var on_confirmed: Callable = prompt_request["on_confirmed"] as Callable
	var on_canceled: Callable = prompt_request["on_canceled"] as Callable
	var is_already_used: bool = prompt_request.get("is_already_used", false) as bool
	var security_popup: Control = PopupManager.get_popup(PopupManager.MODULE_SECURITY)
	(security_popup.get("confirmed") as Signal).connect(func() -> void:
			_is_security_popup_active = false
			if on_confirmed.is_valid():
				on_confirmed.call()
			_open_next_security_popup.call_deferred(), CONNECT_ONE_SHOT)
	(security_popup.get("canceled") as Signal).connect(func() -> void:
			_is_security_popup_active = false
			if on_canceled.is_valid():
				on_canceled.call()
			_open_next_security_popup.call_deferred(), CONNECT_ONE_SHOT)
	security_popup.call("set_data", module_display_name, issues, is_already_used)


func install_module(path: String, from_update: bool = false, bypass_security: bool = false) -> bool:
	_debug("Installing from", path)
	var source_path: String = ProjectSettings.globalize_path(path)
	if !_is_uncompressed_pck(source_path):
		_error("File '%s' is compressed or not a valid PCK package!" % source_path)
		return false

	if !bypass_security:
		var security_issues: PackedStringArray = PCKChecker.submit(source_path)
		if !security_issues.is_empty():
			show_security_popup(
					source_path.get_file(),
					security_issues,
					func() -> void:
						install_module(path, from_update, true))
			return false
	var filename: String = source_path.get_file()
	var target_path: String = get_modules_global_path().path_join(filename)
	var err: int = DirAccess.copy_absolute(source_path, target_path)
	if err != OK:
		_error("Failed to copy module to: ", target_path)
		return false

	var module_md5: String = FileAccess.get_md5(target_path)
	var load_result: Dictionary = _load_and_register_module(target_path, filename.get_basename())
	if !(load_result.get("loaded", false) as bool):
		_error("Module '%s' could not be loaded cleanly. Ensure it was packed with imported assets." % filename)
		if FileAccess.file_exists(target_path):
			DirAccess.remove_absolute(target_path)
		return false

	loaded_modules[filename] = {
			"enabled": true,
			"security_accepted": true,
			"name": load_result.get("name", filename),
			"description": load_result.get("description", "Custom module"),
			"version": load_result.get("version", "1.0"),
			"source_path": source_path,
			"md5": module_md5 }
	_save_config()
	modules_updated.emit()
	if !from_update:
		NotificationManager.info("Module installed. A restart might be required to apply all extensions.")
	return true


func _load_and_register_module(pack_path: String, expected_dir: String) -> Dictionary:
	var result: Dictionary = {
			"loaded": false,
			"name": pack_path.get_file(),
			"description": "Custom module",
			"version": "1.0" }
	var existing_dirs: Array[String] = []
	if DirAccess.dir_exists_absolute(PATH_MODULES_LOCAL):
		existing_dirs.assign(DirAccess.get_directories_at(PATH_MODULES_LOCAL))

	if !ProjectSettings.load_resource_pack(pack_path):
		_error("Failed to load resource pack at '%s'!" % pack_path)
		return result

	var dirs_to_check: Array[String] = []
	for module_dir: String in DirAccess.get_directories_at(PATH_MODULES_LOCAL):
		if !module_dir.begins_with("."):
			if module_dir not in existing_dirs or module_dir == expected_dir:
				dirs_to_check.append(module_dir)

	for module_dir: String in dirs_to_check:
		var module_dir_path: String = PATH_MODULES_LOCAL.path_join(module_dir)
		register_module_uids(module_dir_path)

		var module_tres: String = module_dir_path.path_join("module.tres")
		var already_loaded_mod: GoZenModule = null
		var already_loaded_idx: int = -1
		for i: int in loaded_gozen_modules.size():
			if loaded_gozen_modules[i].resource_path == module_tres:
				already_loaded_mod = loaded_gozen_modules[i]
				already_loaded_idx = i
				break

		@warning_ignore_start("unsafe_property_access")
		if ResourceLoader.exists(module_tres):
			var module: Resource = ResourceLoader.load(module_tres, "", ResourceLoader.CACHE_MODE_REPLACE)
			if module is GoZenModule:
				var gozen_module: GoZenModule = module as GoZenModule
				result["loaded"] = true
				result["name"] = gozen_module.name
				result["description"] = gozen_module.description
				result["version"] = gozen_module.get_version()
				if already_loaded_mod != null:
					loaded_gozen_modules[already_loaded_idx] = module
				else:
					loaded_gozen_modules.append(module)

				for module_theme: GoZenModuleTheme in module.custom_themes:
					if module_theme and module_theme.theme:
						_register_theme(module_theme)
				for module_effect: GoZenModuleEffect in module.custom_effects:
					if module_effect and module_effect.effect:
						_register_effect(module_effect)
				for module_transition: GoZenModuleTransition in module.custom_transitions:
					if module_transition and module_transition.transition:
						_register_transition(module_transition)

				for module_panel: GoZenModulePanel in module.custom_panels:
					if !module_panel or !module_panel.scene: continue
					var panel: Node = module_panel.scene.instantiate()
					if panel is Control:
						WorkspaceManager.register_panel(panel.name, panel as Control)
		@warning_ignore_restore("unsafe_property_access")
	return result


#--- Delete logic ---

func delete_module(filename: String) -> void:
	if !loaded_modules.has(filename):
		return

	var target_path: String = get_modules_global_path().path_join(filename)
	loaded_modules.erase(filename)

	if FileAccess.file_exists(target_path) and DirAccess.remove_absolute(target_path) != OK:
		_error("Can't remove dir '%s'!" % target_path)
	_save_config()

	var base_filename: String = filename.get_basename()
	for i: int in range(loaded_gozen_modules.size() - 1, -1, -1):
		var module: GoZenModule = loaded_gozen_modules[i]
		var module_dir: String = module.resource_path.get_base_dir().get_file()
		var module_name: String = module.name.to_lower().replace(" ", "_")
		if module_dir != base_filename and module_name != base_filename:
			continue

		for module_theme: GoZenModuleTheme in module.custom_themes:
			_delete_custom_theme(module_theme)

		for module_effect: GoZenModuleEffect in module.custom_effects:
			if module_effect and module_effect.effect:
				_delete_effect(module_effect)

		for module_transition: GoZenModuleTransition in module.custom_transitions:
			if module_transition and module_transition.transition:
				_delete_transition(module_transition)
		loaded_gozen_modules.remove_at(i)
		NotificationManager.info("Module '%s' deleted. A restart might be required." % module_name)
		break


func _delete_custom_theme(module_theme: GoZenModuleTheme) -> void:
	if module_theme and module_theme.theme:
		var theme: Theme = module_theme.theme
		var theme_name: String = theme.resource_name
		if theme_name.is_empty():
			theme_name = theme.resource_path.get_file().get_basename().capitalize()
		Settings.custom_themes.erase(theme_name)
		if Settings.data.theme == theme.resource_path:
			Settings.set_theme_path(Library.THEME_DEFAULT)


func _delete_effect(module_effect: GoZenModuleEffect) -> void:
	var effect: Effect = module_effect.effect
	if !effect.shader_path.is_empty():
		EffectsHandler.visual_effects.erase(effect.nickname)
		EffectsHandler.visual_effect_instances.erase(effect.id)
		EffectsHandler.shader_cache.erase(effect.shader_path)
	elif effect.audio_effect or effect.audio_processor:
		EffectsHandler.audio_effects.erase(effect.nickname)
		EffectsHandler.audio_effect_instances.erase(effect.id)


func _delete_transition(module_transition: GoZenModuleTransition) -> void:
	var transition: Effect = module_transition.transition
	EffectsHandler.transitions.erase(transition.nickname)
	EffectsHandler.transition_instances.erase(transition.id)
	EffectsHandler.shader_cache.erase(transition.shader_path)


func set_module_enabled(filename: String, enabled: bool) -> void:
	if loaded_modules.has(filename):
		var dict: Dictionary = loaded_modules[filename]
		dict["enabled"] = enabled
		_save_config()
		NotificationManager.info("Module state changed. A restart might be required.")


#--- Auto-module updating ---

func _check_module_updates() -> void:
	if OS.has_feature("lite") or OS.get_cmdline_args().has("--safe-mode") or !is_node_ready() or !Settings.get_auto_update_modules():
		return
	if PopupManager._open_popups.has(PopupManager.MODULE_SECURITY):
		return

	for filename: String in loaded_modules.keys():
		var module_config: Dictionary = loaded_modules[filename]
		if !module_config.get("enabled", false):
			continue

		var source_path: String = str(module_config.get("source_path", ""))
		if source_path.is_empty() or !_is_uncompressed_pck(source_path):
			continue

		var new_md5: String = FileAccess.get_md5(source_path)
		var old_md5: String = str(module_config.get("md5", ""))
		if new_md5.is_empty() or new_md5 == old_md5 or _declined_update_sums.has(new_md5):
			continue

		var security_issues: PackedStringArray = PCKChecker.submit(source_path)
		if security_issues.is_empty():
			_apply_module_update(filename, module_config, source_path, new_md5)
			continue
		show_security_popup(
				str(module_config.get("name", filename)),
				security_issues,
				func() -> void:
					_apply_module_update(filename, module_config, source_path, new_md5),
				func() -> void:
					_declined_update_sums[new_md5] = true,
				true)


func _apply_module_update(filename: String, module_config: Dictionary, source_path: String, new_md5: String) -> void:
	var base_filename: String = filename.get_basename()
	var module_tres_path: String = PATH_MODULES_LOCAL.path_join(base_filename).path_join("module.tres")
	for module: GoZenModule in loaded_gozen_modules:
		var module_dir: String = module.resource_path.get_base_dir().get_file()
		var module_name_normalized: String = module.name.to_lower().replace(" ", "_")
		if module_dir == base_filename or module_name_normalized == base_filename:
			module_tres_path = module.resource_path
			break
	if !ProjectSettings.load_resource_pack(source_path):
		return

	var loaded_resource: Resource = ResourceLoader.load(module_tres_path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var updated: bool = false
	if loaded_resource is GoZenModule:
		var candidate_module: GoZenModule = loaded_resource as GoZenModule
		var old_version: String = str(module_config.get("version", "1.0"))
		var new_version: String = candidate_module.get_version()
		if _is_version_higher(new_version, old_version) and install_module(source_path, true, true):
			var display_name: String = candidate_module.name if !candidate_module.name.is_empty() else base_filename
			NotificationManager.info(tr("Updated module '%s' to v%s.") % [display_name, new_version])
			updated = true

	if !updated:
		_declined_update_sums[new_md5] = true
		var installed_path: String = get_modules_global_path().path_join(filename)
		if FileAccess.file_exists(installed_path):
			ProjectSettings.load_resource_pack(installed_path)


func _is_version_higher(new_version: String, old_version: String) -> bool:
	var new_parts: PackedStringArray = new_version.strip_edges().trim_prefix("v").trim_prefix("V").split(".")
	var old_parts: PackedStringArray = old_version.strip_edges().trim_prefix("v").trim_prefix("V").split(".")
	var max_count: int = maxi(new_parts.size(), old_parts.size())
	for i: int in max_count:
		var new_num: int = new_parts[i].to_int() if i < new_parts.size() and new_parts[i].is_valid_int() else 0
		var old_num: int = old_parts[i].to_int() if i < old_parts.size() and old_parts[i].is_valid_int() else 0
		if new_num != old_num:
			return new_num > old_num
	return false


func _is_uncompressed_pck(file_path: String) -> bool:
	var file: FileAccess = FileAccess.open(file_path, FileAccess.READ)
	if file == null or file.get_length() < 4:
		return false
	var magic_bytes: PackedByteArray = file.get_buffer(4)
	file.close()
	return magic_bytes == PackedByteArray([0x47, 0x44, 0x50, 0x43]) # "GDPC"


#--- Registering logic ---

func register_panels() -> void:
	for module: GoZenModule in loaded_gozen_modules:
		for module_panel: GoZenModulePanel in module.custom_panels:
			if !module_panel or !module_panel.scene: continue
			var panel: Node = module_panel.scene.instantiate()
			if panel is Control:
				WorkspaceManager.register_panel(panel.name, panel as Control)


func register_effects() -> void:
	for module: GoZenModule in loaded_gozen_modules:
		for module_effect: GoZenModuleEffect in module.custom_effects:
			if module_effect and module_effect.effect:
				_register_effect(module_effect)
		for module_transition: GoZenModuleTransition in module.custom_transitions:
			if module_transition and module_transition.transition:
				_register_transition(module_transition)


func _register_effect(module_effect: GoZenModuleEffect) -> void:
	var effect: Effect = module_effect.effect
	# A custom PCM processor alone is enough to register an audio effect.
	if !effect.audio_effect and !effect.audio_processor: # Visual.
		if !EffectsHandler.visual_effect_instances.has(effect.id):
			EffectsHandler.visual_effects[effect.nickname] = effect.id
			EffectsHandler.visual_effect_instances[effect.id] = effect
			if effect.shader_path.is_empty():
				EffectsHandler.shader_cache[effect.shader_path] = null
			else:
				var loaded_shader: Resource = load(effect.shader_path)
				if loaded_shader is RDShaderFile:
					EffectsHandler.shader_cache[effect.shader_path] = loaded_shader as RDShaderFile
				else:
					_error("Failed to load shader '%s' for effect '%s'!" % [effect.shader_path, effect.id])
	elif !EffectsHandler.audio_effect_instances.has(effect.id): # Audio
		EffectsHandler.audio_effects[effect.nickname] = effect.id
		EffectsHandler.audio_effect_instances[effect.id] = effect


func _register_transition(module_transition: GoZenModuleTransition) -> void:
	var transition: Effect = module_transition.transition
	if !EffectsHandler.transition_instances.has(transition.id):
		EffectsHandler.transitions[transition.nickname] = transition.id
		EffectsHandler.transition_instances[transition.id] = transition
		if !transition.shader_path.is_empty():
			var loaded_shader: Resource = load(transition.shader_path)
			if loaded_shader is RDShaderFile:
				EffectsHandler.shader_cache[transition.shader_path] = loaded_shader as RDShaderFile
			else:
				_error("Failed to load shader '%s' for transition '%s'!" % [transition.shader_path, transition.id])


func register_themes() -> void:
	for module: GoZenModule in loaded_gozen_modules:
		for module_theme: GoZenModuleTheme in module.custom_themes:
			if module_theme and module_theme.theme:
				_register_theme(module_theme)


func _register_theme(module_theme: GoZenModuleTheme) -> void:
	var theme: Theme = module_theme.theme
	var theme_name: String = theme.resource_name
	if theme_name.is_empty():
		theme_name = theme.resource_path.get_file().get_basename().capitalize()
	Settings.custom_themes[theme_name] = theme.resource_path


#--- UID handling ---

func register_module_uids(dir_path: String) -> void:
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir:
		dir.list_dir_begin()
		var entry: String = dir.get_next()
		while entry != "":
			if entry not in [".", ".."]:
				var full_path: String = dir_path.path_join(entry)
				if dir.current_is_dir():
					register_module_uids(full_path)
				elif entry.ends_with(".uid"):
					_register_uid_file(full_path)
				elif entry.ends_with(".import"):
					_register_import_uid(full_path)
				elif entry.ends_with(".tres") or entry.ends_with(".tscn"):
					_register_text_resource_uid(full_path)
			entry = dir.get_next()
		dir.list_dir_end()


func _register_uid_file(uid_file_path: String) -> void:
	var file: FileAccess = FileAccess.open(uid_file_path, FileAccess.READ)
	if file:
		var uid_text: String = file.get_as_text().strip_edges()
		file.close()
		_register_uid(uid_text, uid_file_path.trim_suffix(".uid"))


func _register_import_uid(import_file_path: String) -> void:
	var config: ConfigFile = ConfigFile.new()
	if config.load(import_file_path) == OK:
		var uid_text: String = str(config.get_value("remap", "uid", ""))
		_register_uid(uid_text, import_file_path.trim_suffix(".import"))


func _register_text_resource_uid(resource_file_path: String) -> void:
	var file: FileAccess = FileAccess.open(resource_file_path, FileAccess.READ)
	if file:
		var header_line: String = file.get_line()
		file.close()
		var uid_marker_index: int = header_line.find("uid=\"uid://")
		if uid_marker_index != -1:
			var uid_start: int = uid_marker_index + 5
			var uid_end: int = header_line.find("\"", uid_start)
			if uid_end != -1:
				_register_uid(header_line.substr(uid_start, uid_end - uid_start), resource_file_path)


func _register_uid(uid_text: String, resource_path: String) -> void:
	if uid_text.begins_with("uid://"):
		var uid_id: int = ResourceUID.text_to_id(uid_text)
		if uid_id != ResourceUID.INVALID_ID:
			if !ResourceUID.has_id(uid_id):
				ResourceUID.add_id(uid_id, resource_path)
			elif ResourceUID.get_id_path(uid_id) != resource_path:
				ResourceUID.set_id(uid_id, resource_path)


#--- Extra ---

func get_module_scene(module_folder: String, scene_index: int) -> GoZenModuleScene:
	for module: GoZenModule in loaded_gozen_modules:
		if module.resource_path.get_base_dir().get_file() == module_folder:
			if scene_index >= 0 and scene_index < module.custom_scenes.size():
				return module.custom_scenes[scene_index]
	return null


#--- PCK checking ---

func is_scene_pck_trusted(scene_path: String, scene_md5: String) -> bool:
	if scene_md5.is_empty():
		return false
	return str(_trusted_scene_sums.get(scene_path, "")) == scene_md5


func trust_scene_pck(scene_path: String, scene_md5: String) -> void:
	if scene_md5.is_empty():
		return
	_trusted_scene_sums[scene_path] = scene_md5
	_save_trusted_scenes()

#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
