class_name EffectsPresets
extends RefCounted


const PRESETS_PATH: String = "user://presets/"
const SIZE_HEADER_ICON: Vector2 = Vector2(16, 16)


var host_control: Control
var active_clip: ClipData = null
var active_file: FileData = null

var _reload_effects_call: Callable
var _reset_effect_call: Callable



func _init(host: Control, reload_effects_call: Callable, reset_effect_call: Callable) -> void:
	host_control = host
	_reload_effects_call = reload_effects_call
	_reset_effect_call = reset_effect_call
	if DirAccess.make_dir_absolute(PRESETS_PATH) not in [ERR_ALREADY_EXISTS, OK]:
		push_error(Format.ERROR % ["EffectsPresets", "Couldn't create folder at '%s'!" % PRESETS_PATH])


func create_section_preset_button(is_visual: bool) -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: show_preset_popup(true, is_visual, null, button))


func create_text_preset_button() -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: show_text_preset_popup(button))


func create_transitions_section_preset_button() -> TextureButton:
	return _create_preset_header_button(
			tr("Presets"),
			func(button: Control) -> void: show_transition_preset_popup(true, true, button))


func create_transition_side_preset_button(is_left: bool) -> TextureButton:
	return _create_preset_header_button(
			tr("Presets & Options."),
			func(button: Control) -> void: show_transition_preset_popup(false, is_left, button))


func show_preset_popup(is_section: bool, is_visual: bool, effect: Effect, button: Control) -> void:
	var prefix: String = ("visual" if is_visual else "audio") if is_section else effect.id
	var reset_label: String = tr("Default") if is_section else tr("Reset effect")
	var reset_callback: Callable = (
			_apply_default_section_preset.bind(is_visual)
			if is_section
			else _reset_effect_call.bind(effect, is_visual))
	var save_callback: Callable = _build_effect_or_section_preset_data.bind(is_section, is_visual, effect)
	var apply_callback: Callable = func(preset_path: String) -> void:
			_apply_preset(preset_path, is_section, is_visual, effect)
	_open_preset_popup(
			prefix, button, reset_label, reset_callback,
			save_callback, apply_callback, not is_section)


func show_text_preset_popup(button: Control) -> void:
	_open_preset_popup(
			"text",
			button,
			tr("Default"),
			_apply_default_text_preset,
			_build_text_preset_data,
			_apply_text_preset_from_path,
			false)


func show_transition_preset_popup(is_section: bool, is_left: bool, button: Control) -> void:
	if is_section:
		_open_preset_popup(
				"transitions",
				button,
				tr("Default"),
				_apply_default_transitions_section_preset,
				_build_transitions_section_preset_data,
				_apply_transitions_section_preset_from_path,
				false)
		return
	_open_preset_popup(
			"transition",
			button,
			tr("Reset transition"),
			_reset_transition_side.bind(is_left),
			_build_transition_side_preset_data.bind(is_left),
			_apply_transition_side_preset_from_path.bind(is_left),
			true)


func _create_preset_header_button(tooltip: String, pressed_callback: Callable) -> TextureButton:
	var texture_button: TextureButton = TextureButton.new()
	texture_button.texture_normal = load(Library.ICON_EFFECT_SETTINGS) as Texture2D
	texture_button.tooltip_text = tooltip
	texture_button.ignore_texture_size = true
	texture_button.custom_minimum_size = SIZE_HEADER_ICON
	texture_button.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
	texture_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	texture_button.focus_mode = Control.FOCUS_NONE
	texture_button.pressed.connect(func() -> void: pressed_callback.call(texture_button))
	return texture_button


func _open_preset_popup(
		prefix: String,
		anchor_button: Control,
		reset_label: String,
		reset_callback: Callable,
		build_save_data: Callable,
		apply_path_callback: Callable,
		reset_before_save: bool) -> void:
	var popup: PopupPanel = PopupPanel.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	popup.content_scale_factor = Settings.data.display_scale
	popup.add_child(vbox)
	vbox.add_theme_constant_override("separation", 5)

	if reset_before_save:
		var button_reset: Button = Button.new()
		button_reset.text = reset_label
		button_reset.icon = load(Library.ICON_REFRESH) as Texture2D
		button_reset.expand_icon = true
		button_reset.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button_reset.flat = true
		button_reset.pressed.connect(func() -> void:
				reset_callback.call()
				popup.queue_free())
		vbox.add_child(button_reset)
		vbox.add_child(HSeparator.new())

	var button_save: Button = Button.new()
	button_save.text = tr("Save as preset...")
	button_save.icon = load(Library.ICON_ADD) as Texture2D
	button_save.expand_icon = true
	button_save.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button_save.flat = true
	button_save.pressed.connect(func() -> void:
			_prompt_save_custom_preset(prefix, build_save_data)
			popup.queue_free())
	vbox.add_child(button_save)
	vbox.add_child(HSeparator.new())

	if not reset_before_save:
		var default_hbox: HBoxContainer = HBoxContainer.new()
		var button_default: Button = Button.new()
		button_default.text = reset_label
		button_default.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button_default.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button_default.flat = true
		button_default.pressed.connect(func() -> void:
				reset_callback.call()
				popup.queue_free())
		default_hbox.add_child(button_default)
		vbox.add_child(default_hbox)

	var dir: DirAccess = DirAccess.open(PRESETS_PATH)
	if dir == null or dir.list_dir_begin() != OK:
		push_error(Format.ERROR % ["EffectsPresets", "Couldn't open '%s' directory!" % PRESETS_PATH])
	else:
		var file_name: String = dir.get_next()
		while file_name != "":
			if !dir.current_is_dir() and file_name.begins_with(prefix + "_") and file_name.ends_with(".preset"):
				var preset_name: String = file_name.trim_prefix(prefix + "_").trim_suffix(".preset")
				var full_preset_path: String = PRESETS_PATH + file_name
				var hbox: HBoxContainer = HBoxContainer.new()
				var button_apply: Button = Button.new()
				button_apply.text = preset_name
				button_apply.alignment = HORIZONTAL_ALIGNMENT_LEFT
				button_apply.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				button_apply.flat = true
				button_apply.pressed.connect(func() -> void:
						apply_path_callback.call(full_preset_path)
						popup.queue_free())

				var button_delete: TextureButton = TextureButton.new()
				button_delete.texture_normal = load(Library.ICON_DELETE) as Texture2D
				button_delete.custom_minimum_size = SIZE_HEADER_ICON
				button_delete.ignore_texture_size = true
				button_delete.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_CENTERED
				button_delete.pressed.connect(func() -> void:
						DirAccess.remove_absolute(full_preset_path)
						hbox.queue_free())
				hbox.add_child(button_apply)
				hbox.add_child(button_delete)
				vbox.add_child(hbox)
			file_name = dir.get_next()

	popup.popup_hide.connect(popup.queue_free)
	host_control.add_child(popup)
	popup.reset_size()
	var popup_position: Vector2i
	if !popup.is_embedded():
		var button_screen_rect: Rect2 = anchor_button.get_screen_transform() * Rect2(Vector2.ZERO, anchor_button.size)
		popup_position = Vector2i(int(button_screen_rect.position.x), int(button_screen_rect.end.y))
	else:
		popup_position = Vector2i(anchor_button.global_position) + Vector2i(0, int(anchor_button.size.y))
	popup.position = popup_position
	popup.popup()


func _prompt_save_custom_preset(prefix: String, build_save_data: Callable) -> void:
	var dialog: ConfirmationDialog = ConfirmationDialog.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	var line_edit: LineEdit = LineEdit.new()
	dialog.title = tr("Save preset")
	line_edit.placeholder_text = tr("Preset name")
	vbox.add_child(line_edit)
	dialog.add_child(vbox)

	var confirm_lambda: Callable = func() -> void:
			var preset_name: String = line_edit.text.strip_edges()
			if preset_name.is_empty():
				preset_name = tr("Custom")
			var path: String = PRESETS_PATH.path_join(prefix + "_" + preset_name.validate_filename() + ".preset")
			var save_data: Variant = build_save_data.call()
			if save_data != null:
				var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
				if file:
					file.store_var(save_data)
					file.close()
				else:
					push_error(Format.ERROR % ["EffectsPresets", "Could not save preset to '%s'!" % path])
			dialog.queue_free.call_deferred()
	dialog.confirmed.connect(confirm_lambda)
	dialog.canceled.connect(func() -> void: dialog.queue_free.call_deferred())
	line_edit.text_submitted.connect(func(_text: String) -> void: confirm_lambda.call())

	dialog.content_scale_factor = Settings.data.display_scale
	host_control.add_child(dialog)
	dialog.popup_centered(Vector2i(Vector2(300, 100) * Settings.data.display_scale))
	line_edit.grab_focus()


func _build_effect_or_section_preset_data(is_section: bool, is_visual: bool, effect: Effect) -> Variant:
	if is_section:
		if not active_clip:
			return null
		var serialized_effects: Array = []
		var effects: Array = active_clip.effects.video if is_visual else active_clip.effects.audio
		for clip_effect: Effect in effects:
			serialized_effects.append(clip_effect.serialize())
		return serialized_effects
	if not effect:
		return null
	return effect.serialize()


func _load_preset_file(path: String) -> Variant:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if not file:
		push_error(Format.ERROR % ["EffectsPresets", "Could not read preset from '%s'!" % path])
		return null
	var data: Variant = file.get_var()
	file.close()
	return data


func _build_text_preset_data() -> Variant:
	if not active_file or not active_file.text_effect:
		return null
	var serialized_data: Dictionary = active_file.text_effect.serialize()
	if serialized_data.has("keyframes"):
		(serialized_data["keyframes"] as Dictionary).erase("text_data")
	return serialized_data


func _apply_text_preset_from_path(path: String) -> void:
	var preset_data: Variant = _load_preset_file(path)
	if not active_file or not active_file.text_effect or typeof(preset_data) != TYPE_DICTIONARY:
		return

	var base_text_effect: Effect = load(Library.EFFECT_TEXT) as Effect
	if not base_text_effect:
		return
	var new_effect: Effect = base_text_effect.deep_copy()
	new_effect.deserialize(preset_data as Dictionary)
	EffectsHandler._apply_param_exceptions(new_effect)
	new_effect.set_default_keyframe()

	var preserved_text_keyframes: Dictionary = (active_file.text_effect.keyframes.get("text_data", {}) as Dictionary).duplicate(true)
	if not preserved_text_keyframes.is_empty():
		new_effect.keyframes["text_data"] = preserved_text_keyframes

	var old_keyframes: Dictionary = Effect.duplicate_keyframes(active_file.text_effect.keyframes)
	var new_keyframes: Dictionary = Effect.duplicate_keyframes(new_effect.keyframes)
	UndoManager.create_action(tr("Apply text preset"))
	UndoManager.add_do(_set_text_effect_keyframes.bind(active_file, new_keyframes))
	UndoManager.add_undo(_set_text_effect_keyframes.bind(active_file, old_keyframes))
	UndoManager.commit_action()


func _apply_default_text_preset() -> void:
	if not active_file or not active_file.text_effect:
		return
	var base_text_effect: Effect = load(Library.EFFECT_TEXT) as Effect
	if not base_text_effect:
		return
	var new_effect: Effect = base_text_effect.deep_copy()
	new_effect.set_default_keyframe()

	var preserved_text_keyframes: Dictionary = (active_file.text_effect.keyframes.get("text_data", {}) as Dictionary).duplicate(true)
	if not preserved_text_keyframes.is_empty():
		new_effect.keyframes["text_data"] = preserved_text_keyframes

	var old_keyframes: Dictionary = Effect.duplicate_keyframes(active_file.text_effect.keyframes)
	var new_keyframes: Dictionary = Effect.duplicate_keyframes(new_effect.keyframes)
	UndoManager.create_action(tr("Apply default text preset"))
	UndoManager.add_do(_set_text_effect_keyframes.bind(active_file, new_keyframes))
	UndoManager.add_undo(_set_text_effect_keyframes.bind(active_file, old_keyframes))
	UndoManager.commit_action()


func _set_text_effect_keyframes(file: FileData, new_keyframes: Dictionary) -> void:
	if not file or not file.text_effect:
		return
	file.text_effect.keyframes = Effect.duplicate_keyframes(new_keyframes)
	file.text_effect._cache_dirty = true
	Project.unsaved_changes = true
	ClipLogic.updated.emit()
	EffectsHandler.effects_updated.emit()


func _build_transitions_section_preset_data() -> Variant:
	if not active_clip:
		return null
	var clip_effects: ClipEffects = active_clip.effects
	return {
		"fade_visual": clip_effects.fade_visual,
		"fade_audio": clip_effects.fade_audio,
		"transition_left": clip_effects.transition_left.serialize() if clip_effects.transition_left else {},
		"transition_right": clip_effects.transition_right.serialize() if clip_effects.transition_right else {},
	}


func _build_transition_side_preset_data(is_left: bool) -> Variant:
	if not active_clip:
		return null
	var clip_effects: ClipEffects = active_clip.effects
	var side_transition: Effect = clip_effects.transition_left if is_left else clip_effects.transition_right
	return {
		"fade_visual": clip_effects.fade_visual.x if is_left else clip_effects.fade_visual.y,
		"fade_audio": clip_effects.fade_audio.x if is_left else clip_effects.fade_audio.y,
		"transition": side_transition.serialize() if side_transition else {},
	}


func _deserialize_transition_preset(transition_dict: Dictionary) -> Effect:
	var transition_id: String = str(transition_dict.get("id", "fade"))
	if not EffectsHandler.transition_instances.has(transition_id):
		transition_id = "fade"
	if not EffectsHandler.transition_instances.has(transition_id):
		return null
	var loaded_transition: Effect = EffectsHandler.transition_instances[transition_id].deep_copy()
	if not transition_dict.is_empty():
		loaded_transition.deserialize(transition_dict)
	EffectsHandler._apply_param_exceptions(loaded_transition)
	loaded_transition.set_default_keyframe()
	return loaded_transition


func _apply_transitions_section_preset_from_path(path: String) -> void:
	var raw_data: Variant = _load_preset_file(path)
	if not active_clip or typeof(raw_data) != TYPE_DICTIONARY:
		return

	var preset_data: Dictionary = raw_data as Dictionary
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		var loaded_visual_variant: Variant = preset_data.get("fade_visual", Vector2i.ZERO)
		if loaded_visual_variant is Vector2i:
			var loaded_visual: Vector2i = loaded_visual_variant as Vector2i
			new_fade_visual = Vector2i(maxi(0, loaded_visual.x), maxi(0, loaded_visual.y))
		else:
			new_fade_visual = Vector2i.ZERO

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		var loaded_audio_variant: Variant = preset_data.get("fade_audio", Vector2i.ZERO)
		if loaded_audio_variant is Vector2i:
			var loaded_audio: Vector2i = loaded_audio_variant as Vector2i
			new_fade_audio = Vector2i(maxi(0, loaded_audio.x), maxi(0, loaded_audio.y))
		else:
			new_fade_audio = Vector2i.ZERO

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		new_left = _deserialize_transition_preset(preset_data.get("transition_left", {}) as Dictionary)
		new_right = _deserialize_transition_preset(preset_data.get("transition_right", {}) as Dictionary)

	UndoManager.create_action(tr("Apply transitions preset"))
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _apply_default_transitions_section_preset() -> void:
	if not active_clip:
		return
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = Vector2i.ZERO if has_visual else old_fade_visual
	var new_fade_audio: Vector2i = Vector2i.ZERO if has_audio else old_fade_audio
	var new_left: Effect = _deserialize_transition_preset({}) if has_visual else (old_left.deep_copy() if old_left else null)
	var new_right: Effect = _deserialize_transition_preset({}) if has_visual else (old_right.deep_copy() if old_right else null)

	UndoManager.create_action(tr("Apply default transitions preset"))
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _apply_transition_side_preset_from_path(path: String, is_left: bool) -> void:
	var raw_data: Variant = _load_preset_file(path)
	if not active_clip or typeof(raw_data) != TYPE_DICTIONARY:
		return

	var preset_data: Dictionary = raw_data as Dictionary
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		var side_visual: int = maxi(0, preset_data.get("fade_visual", 0) as int)
		if is_left:
			new_fade_visual.x = mini(side_visual, maxi(0, active_clip.duration - new_fade_visual.y))
		else:
			new_fade_visual.y = mini(side_visual, maxi(0, active_clip.duration - new_fade_visual.x))

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		var side_audio: int = maxi(0, preset_data.get("fade_audio", 0) as int)
		if is_left:
			new_fade_audio.x = mini(side_audio, maxi(0, active_clip.duration - new_fade_audio.y))
		else:
			new_fade_audio.y = mini(side_audio, maxi(0, active_clip.duration - new_fade_audio.x))

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		var loaded_transition: Effect = _deserialize_transition_preset(preset_data.get("transition", {}) as Dictionary)
		if is_left:
			new_left = loaded_transition
		else:
			new_right = loaded_transition

	UndoManager.create_action(tr("Apply transition preset"))
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _reset_transition_side(is_left: bool) -> void:
	if not active_clip:
		return
	var clip_effects: ClipEffects = active_clip.effects
	var has_visual: bool = (active_clip.type & Type.GROUP_VISUAL) != 0
	var has_audio: bool = (active_clip.type & Type.GROUP_AUDIO) != 0

	var old_fade_visual: Vector2i = clip_effects.fade_visual
	var old_fade_audio: Vector2i = clip_effects.fade_audio
	var old_left: Effect = clip_effects.transition_left.deep_copy() if clip_effects.transition_left else null
	var old_right: Effect = clip_effects.transition_right.deep_copy() if clip_effects.transition_right else null

	var new_fade_visual: Vector2i = old_fade_visual
	if has_visual:
		if is_left:
			new_fade_visual.x = 0
		else:
			new_fade_visual.y = 0

	var new_fade_audio: Vector2i = old_fade_audio
	if has_audio:
		if is_left:
			new_fade_audio.x = 0
		else:
			new_fade_audio.y = 0

	var new_left: Effect = old_left.deep_copy() if old_left else null
	var new_right: Effect = old_right.deep_copy() if old_right else null
	if has_visual:
		var default_transition: Effect = _deserialize_transition_preset({})
		if is_left:
			new_left = default_transition
		else:
			new_right = default_transition

	UndoManager.create_action(tr("Reset transition"))
	UndoManager.add_do(_set_clip_transitions_state.bind(
			active_clip, new_fade_visual, new_fade_audio, new_left, new_right))
	UndoManager.add_undo(_set_clip_transitions_state.bind(
			active_clip, old_fade_visual, old_fade_audio, old_left, old_right))
	UndoManager.commit_action()


func _set_clip_transitions_state(
		clip: ClipData,
		fade_visual: Vector2i,
		fade_audio: Vector2i,
		transition_left: Effect,
		transition_right: Effect) -> void:
	if not clip or not ClipLogic.has(clip.id):
		return
	clip.effects.fade_visual = fade_visual
	clip.effects.fade_audio = fade_audio
	ClipLogic._clamp_fades(clip)
	clip.effects.transition_left = transition_left.deep_copy() if transition_left else null
	clip.effects.transition_right = transition_right.deep_copy() if transition_right else null
	Project.unsaved_changes = true
	EffectsHandler.effects_updated.emit()


func _apply_preset(path: String, is_section: bool, is_visual: bool, effect: Effect) -> void:
	var data: Variant = _load_preset_file(path)
	if data == null:
		return

	if is_section:
		if typeof(data) != TYPE_ARRAY:
			return

		var new_effects: Array = []
		if is_visual:
			for existing: Effect in active_clip.effects.video:
				if existing.id == "scene_effect_params":
					new_effects.append(existing.deep_copy())
		for effect_value: Variant in (data as Array):
			var effect_id: String = (effect_value as Dictionary).get("id", "")
			var new_effect: Effect
			if is_visual and EffectsHandler.visual_effect_instances.has(effect_id):
				new_effect = EffectsHandler.visual_effect_instances[effect_id].deep_copy()
			elif not is_visual and EffectsHandler.audio_effect_instances.has(effect_id):
				new_effect = EffectsHandler.audio_effect_instances[effect_id].deep_copy()
			else:
				continue
			new_effect.deserialize(effect_value as Dictionary)
			EffectsHandler._apply_param_exceptions(new_effect)
			new_effect.set_default_keyframe()
			new_effects.append(new_effect)

		var old_effects: Array = _copy_effect_array(
				active_clip.effects.video as Array if is_visual else active_clip.effects.audio as Array)

		UndoManager.create_action(tr("Apply section preset"))
		UndoManager.add_do(_set_section_effects.bind(active_clip, new_effects, is_visual))
		UndoManager.add_undo(_set_section_effects.bind(active_clip, old_effects, is_visual))
		UndoManager.commit_action()
	elif typeof(data) == TYPE_DICTIONARY:
		var effect_id: String = (data as Dictionary).get("id", "")
		var new_effect: Effect
		if is_visual and EffectsHandler.visual_effect_instances.has(effect_id):
			new_effect = EffectsHandler.visual_effect_instances[effect_id].deep_copy()
		elif not is_visual and EffectsHandler.audio_effect_instances.has(effect_id):
			new_effect = EffectsHandler.audio_effect_instances[effect_id].deep_copy()
		else:
			return
		new_effect.deserialize(data as Dictionary)
		EffectsHandler._apply_param_exceptions(new_effect)
		new_effect.set_default_keyframe()

		var index: int = active_clip.effects.video.find(effect) if is_visual else active_clip.effects.audio.find(effect)
		if index == -1:
			return
		var old_effect: Effect = effect.deep_copy()
		old_effect.keyframes = effect.keyframes.duplicate(true)
		UndoManager.create_action(tr("Apply effect preset"))
		UndoManager.add_do(_replace_effect.bind(active_clip, index, new_effect, is_visual))
		UndoManager.add_undo(_replace_effect.bind(active_clip, index, old_effect, is_visual))
		UndoManager.commit_action()


func _apply_default_section_preset(is_visual: bool) -> void:
	if not active_clip:
		return
	UndoManager.create_action(tr("Apply default preset"))
	var old_effects: Array = _copy_effect_array(
			active_clip.effects.video as Array if is_visual else active_clip.effects.audio as Array)

	var new_effects: Array = []
	if is_visual:
		for existing: Effect in active_clip.effects.video:
			if existing.id == "scene_effect_params":
				new_effects.append(existing.deep_copy())
		var transform_effect: Effect = (load(Library.EFFECT_VISUAL_TRANSFORM) as Effect).deep_copy()
		for param: EffectParam in transform_effect.params:
			if param.id == "pivot":
				param.default_value = Vector2i(Project.get_resolution() / 2.0)
		transform_effect.set_default_keyframe()
		new_effects.append(transform_effect)
	else:
		var volume_effect: Effect = (load(Library.EFFECT_AUDIO_VOLUME) as Effect).deep_copy()
		volume_effect.set_default_keyframe()
		new_effects.append(volume_effect)

	UndoManager.add_do(_set_section_effects.bind(active_clip, new_effects, is_visual))
	UndoManager.add_undo(_set_section_effects.bind(active_clip, old_effects, is_visual))
	UndoManager.commit_action()


func _set_section_effects(clip: ClipData, effects: Array, is_visual: bool) -> void:
	var cloned_effects: Array = _copy_effect_array(effects)
	if is_visual:
		clip.effects.video.assign(cloned_effects)
	else:
		clip.effects.audio.assign(cloned_effects)
	Project.unsaved_changes = true
	if active_clip and active_clip.id == clip.id:
		_reload_effects_call.call()
	EffectsHandler.effects_updated.emit()


func _replace_effect(clip: ClipData, index: int, new_effect: Effect, is_visual: bool) -> void:
	var cloned_effect: Effect = new_effect.deep_copy()
	cloned_effect.keyframes = new_effect.keyframes.duplicate(true)
	if is_visual:
		clip.effects.video[index] = cloned_effect
	else:
		clip.effects.audio[index] = cloned_effect
	Project.unsaved_changes = true
	if active_clip and active_clip.id == clip.id:
		_reload_effects_call.call()
	EffectsHandler.effects_updated.emit()


func _copy_effect_array(array: Array) -> Array:
	var data: Array = []
	for effect: Effect in array:
		var copy: Effect = effect.deep_copy()
		copy.keyframes = effect.keyframes.duplicate(true)
		data.append(copy)
	return data
