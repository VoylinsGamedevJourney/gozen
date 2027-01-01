extends Node


signal effect_added(clip: ClipData, index: int, is_visual: bool)
signal effect_removed(clip: ClipData, index: int, is_visual: bool)
signal effect_moved(clip: ClipData, old_index: int, new_index: int, is_visual: bool)
signal effects_updated

signal effect_selected(effect: Effect)


var visual_effects: Dictionary[String, String] = {} ## { effect_name: effect_id }
var visual_effect_instances: Dictionary[String, Effect] = {} ## { effect_id: effect_class }
var shader_cache: Dictionary[String, RDShaderFile] = {}

var audio_effects: Dictionary[String, String] = {} ## { effect_name: effect_id }
var audio_effect_instances: Dictionary[String, Effect] = {} ## { effect_id: effect_class }

var transitions: Dictionary[String, String] = {} ## { effect_name: effect_id }
var transition_instances: Dictionary[String, Effect] = {} ## { effect_id: effect_class }

var copied_effect: Effect = null
var copied_effect_is_visual: bool = true

## Exceptions can be a string or callable.
## TODO: We should add a way for modules to add data here on install/launch/...
var param_exceptions: Dictionary[String, Dictionary] = {
	"transform": { "pivot": func() -> Vector2i: return Project.get_resolution_center() },
	"transform_advanced": { "pivot": func() -> Vector2i: return Project.get_resolution_center() },
	"rounded_corners": {
		"size": func() -> Vector2: return Project.get_resolution(),
		"center": func() -> Vector2: return Project.get_resolution_center(),
	},
	"vignette": {
		"center": func() -> Vector2i: return Project.get_resolution_center(),
	},
	"color": {
		"pos_1": func() -> Vector2i:
			var resolution: Vector2i = Project.get_resolution()
			return Vector2i(roundi(resolution.x * 0.25), roundi(resolution.y * 0.5)),
		"pos_2": func() -> Vector2i:
			var resolution: Vector2i = Project.get_resolution()
			return Vector2i(roundi(resolution.x * 0.75), roundi(resolution.y * 0.5)),
	},
}



func _ready() -> void:
	effect_selected.emit(null) # It's here to remove the unused signal warning.
	ModuleManager.register_effects()

	# Loading of the color shaders.
	for shader_path: String in VisualCompositor.COLOR_SHADERS:
		var loaded_shader: Resource = load(shader_path)
		if loaded_shader is RDShaderFile:
			shader_cache[shader_path] = loaded_shader as RDShaderFile
		else:
			_error("Failed to load color shader '%s'!" % shader_path)


func _get_effect(clip: ClipData, index: int, is_visual: bool) -> Effect:
	if is_visual and index == -2: # -1 is taken already :p
		return clip.effects.color_effect
	elif index < 0:
		return null

	var effects: Array = clip.effects.video if is_visual else clip.effects.audio

	if index >= effects.size():
		_error("Trying to access invalid effect! ", index)
		return null
	return effects[index]


#---- Transition handling ----

func set_transition(clip: ClipData, is_left: bool, transition_id: String) -> void:
	var new_transition: Effect = transition_instances[transition_id].deep_copy()
	var old_transition: Effect = clip.effects.transition_left if is_left else clip.effects.transition_right
	new_transition.set_default_keyframe()

	UndoManager.create_action(tr("Set transition"))
	UndoManager.add_do(_set_transition.bind(clip, is_left, new_transition))
	UndoManager.add_undo(_set_transition.bind(clip, is_left, old_transition))
	UndoManager.commit_action()


func _set_transition(clip: ClipData, is_left: bool, transition: Effect) -> void:
	if is_left:
		clip.effects.transition_left = transition
	else:
		clip.effects.transition_right = transition
	effects_updated.emit()


func set_transition_smoothing(clip: ClipData, is_left: bool, smooth: bool) -> void:
	var transition: Effect = clip.effects.transition_left if is_left else clip.effects.transition_right
	if transition:
		var old_value: int = (transition.keyframe_transitions.get("fade", {}) as Dictionary).get(0, 0)
		var new_value: int = 1 if smooth else 0

		UndoManager.create_action(tr("Toggle transition smoothing"))
		UndoManager.add_do(_set_transition_smoothing.bind(transition, new_value))
		UndoManager.add_undo(_set_transition_smoothing.bind(transition, old_value))
		UndoManager.commit_action()


func _set_transition_smoothing(transition: Effect, val: int) -> void:
	if not transition.keyframe_transitions.has("fade"):
		transition.keyframe_transitions["fade"] = {}
	transition.keyframe_transitions["fade"][0] = val
	transition._cache_dirty = true
	effects_updated.emit()


func update_transition_param(clip: ClipData, is_left: bool, param_id: String, value: Variant) -> void:
	var transition: Effect = clip.effects.transition_left if is_left else clip.effects.transition_right
	var old_value: Variant = transition.keyframes[param_id][0]
	var new_value: Variant = value as int if typeof(old_value) == TYPE_INT else value

	UndoManager.create_action(tr("Update transition param"))
	UndoManager.add_do(_set_transition_param.bind(transition, param_id, new_value))
	UndoManager.add_undo(_set_transition_param.bind(transition, param_id, old_value))
	UndoManager.commit_action()


func _set_transition_param(transition: Effect, param_id: String, value: Variant) -> void:
	transition.keyframes[param_id][0] = value
	transition._cache_dirty = true
	effects_updated.emit()


func set_fade(clip: ClipData, is_visual: bool, fade: Vector2i) -> void:
	var old_fade: Vector2i = clip.effects.fade_visual if is_visual else clip.effects.fade_audio

	UndoManager.create_action(tr("Set Fade"))
	UndoManager.add_do(_set_fade.bind(clip, is_visual, fade))
	UndoManager.add_undo(_set_fade.bind(clip, is_visual, old_fade))
	UndoManager.commit_action()


func _set_fade(clip: ClipData, is_visual: bool, fade: Vector2i) -> void:
	if is_visual:
		clip.effects.fade_visual = fade
	else:
		clip.effects.fade_audio = fade
	Project.unsaved_changes = true
	effects_updated.emit.call_deferred()


#---- Syncing ----

## Update the existing effects of a project on loading so it has up-to-date
## extra stuff of the effect such as a change of has_slider, ui, overlay, ...
func sync_project_effects(clips: Dictionary, files: Dictionary) -> void:
	var base_color_effect: Effect = load(Library.EFFECT_COLOR) as Effect
	for clip: ClipData in clips.values():
		if clip.type == Type.COLOR and base_color_effect:
			var file_color: Color = Color.WHITE
			var raw_file_color: Variant = Files.data.get(clip.file)
			if raw_file_color is Color:
				file_color = raw_file_color as Color
			elif files.has(clip.file):
				var color_file: FileData = files[clip.file] as FileData
				if color_file.path.contains("#"):
					file_color = Color.from_string(color_file.path.get_slice("#", 1), Color.WHITE)

			var synced_color_effect: Effect = base_color_effect.deep_copy()
			synced_color_effect.change_default_param("color_1", file_color)
			_apply_param_exceptions(synced_color_effect)
			if clip.effects.color_effect:
				synced_color_effect.use_curve_keyframes = clip.effects.color_effect.use_curve_keyframes
				synced_color_effect.keyframes = Effect.duplicate_keyframes(clip.effects.color_effect.keyframes)
				synced_color_effect.keyframe_transitions = Effect.duplicate_keyframes(clip.effects.color_effect.keyframe_transitions)
				synced_color_effect.keyframe_handles = Effect.duplicate_keyframe_handles(clip.effects.color_effect.keyframe_handles)
				synced_color_effect.is_enabled = clip.effects.color_effect.is_enabled
			synced_color_effect.set_default_keyframe()
			if synced_color_effect.use_curve_keyframes:
				for param: EffectParam in synced_color_effect.params:
					if Effect.is_curve_param(param):
						synced_color_effect.check_param_curve_handles(param)
			clip.effects.color_effect = synced_color_effect
			# End of color handling stuff.

		for i: int in clip.effects.video.size():
			var old_effect: Effect = clip.effects.video[i]
			if old_effect.id == "scene_effect_params":
				var module_data: GoZenModuleScene = Files.data.get(clip.file)
				var new_effect: Effect = Effect.new()

				new_effect.id = "scene_effect_params"
				new_effect.nickname = tr("Scene Parameters")
				if module_data:
					new_effect.custom_ui = module_data.custom_ui.duplicate(false)
					for param: EffectParam in module_data.params:
						new_effect.params.append(param.duplicate(true))

				new_effect.use_curve_keyframes = old_effect.use_curve_keyframes
				new_effect.keyframes = Effect.duplicate_keyframes(old_effect.keyframes)
				new_effect.keyframe_transitions = Effect.duplicate_keyframes(old_effect.keyframe_transitions)
				new_effect.keyframe_handles = Effect.duplicate_keyframe_handles(old_effect.keyframe_handles)
				new_effect.is_enabled = old_effect.is_enabled
				new_effect.set_default_keyframe()
				if new_effect.use_curve_keyframes:
					for param: EffectParam in new_effect.params:
						if Effect.is_curve_param(param):
							new_effect.check_param_curve_handles(param)
				clip.effects.video[i] = new_effect
			elif visual_effect_instances.has(old_effect.id):
				var new_effect: Effect = visual_effect_instances[old_effect.id].deep_copy()
				_apply_param_exceptions(new_effect)

				new_effect.use_curve_keyframes = old_effect.use_curve_keyframes
				new_effect.keyframes = Effect.duplicate_keyframes(old_effect.keyframes)
				new_effect.keyframe_transitions = Effect.duplicate_keyframes(old_effect.keyframe_transitions)
				new_effect.keyframe_handles = Effect.duplicate_keyframe_handles(old_effect.keyframe_handles)
				new_effect.is_enabled = old_effect.is_enabled
				new_effect.set_default_keyframe()
				if new_effect.use_curve_keyframes:
					for param: EffectParam in new_effect.params:
						if Effect.is_curve_param(param):
							new_effect.check_param_curve_handles(param)
				clip.effects.video[i] = new_effect

		for i: int in clip.effects.audio.size():
			var old_effect: Effect = clip.effects.audio[i]
			if audio_effect_instances.has(old_effect.id):
				var new_effect: Effect = audio_effect_instances[old_effect.id].deep_copy()
				_apply_param_exceptions(new_effect)

				new_effect.use_curve_keyframes = old_effect.use_curve_keyframes
				new_effect.keyframes = Effect.duplicate_keyframes(old_effect.keyframes)
				new_effect.keyframe_transitions = Effect.duplicate_keyframes(old_effect.keyframe_transitions)
				new_effect.keyframe_handles = Effect.duplicate_keyframe_handles(old_effect.keyframe_handles)
				new_effect.is_enabled = old_effect.is_enabled
				new_effect.set_default_keyframe()
				if new_effect.use_curve_keyframes:
					for param: EffectParam in new_effect.params:
						if Effect.is_curve_param(param):
							new_effect.check_param_curve_handles(param)
				clip.effects.audio[i] = new_effect

		if clip.effects.transition_left and transition_instances.has(clip.effects.transition_left.id):
			var old_left: Effect = clip.effects.transition_left
			var new_left: Effect = transition_instances[old_left.id].deep_copy()
			new_left.keyframes = Effect.duplicate_keyframes(old_left.keyframes)
			new_left.keyframe_transitions = Effect.duplicate_keyframes(old_left.keyframe_transitions)
			new_left.set_default_keyframe()
			clip.effects.transition_left = new_left

		if clip.effects.transition_right and transition_instances.has(clip.effects.transition_right.id):
			var old_right: Effect = clip.effects.transition_right
			var new_right: Effect = transition_instances[old_right.id].deep_copy()
			new_right.keyframes = Effect.duplicate_keyframes(old_right.keyframes)
			new_right.keyframe_transitions = Effect.duplicate_keyframes(old_right.keyframe_transitions)
			new_right.set_default_keyframe()
			clip.effects.transition_right = new_right

	var base_text_effect: Effect = load(Library.EFFECT_TEXT)
	for file: FileData in files.values():
		if file.type == Type.TEXT and file.text_effect:
			var old_effect: Effect = file.text_effect
			var new_effect: Effect = base_text_effect.deep_copy()
			_apply_param_exceptions(new_effect)

			new_effect.keyframes = Effect.duplicate_keyframes(old_effect.keyframes)
			new_effect.keyframe_transitions = Effect.duplicate_keyframes(old_effect.keyframe_transitions)
			new_effect.is_enabled = old_effect.is_enabled
			new_effect.set_default_keyframe()
			file.text_effect = new_effect
			if Files.data.has(file.id):
				Files.data[file.id] = new_effect


func _apply_param_exceptions(effect: Effect) -> void:
	if effect.id not in param_exceptions: return

	for exception: String in param_exceptions[effect.id]:
		var value: Variant = param_exceptions[effect.id][exception]
		if value is Callable:
			effect.change_default_param(exception, (value as Callable).call())
		else:
			effect.change_default_param(exception, value)


#---- Adding effects ----

func add_effect(clips: Array[ClipData], effect: Effect, is_visual: bool) -> void:
	UndoManager.create_action(tr("Add effect: %s") % tr(effect.nickname))
	for clip: ClipData in clips:
		if is_visual and not (clip.type & Type.GROUP_VISUAL): continue
		if not is_visual and not (clip.type & Type.GROUP_AUDIO): continue

		var effect_copy: Effect = effect.deep_copy()
		var index: int = clip.effects.video.size() if is_visual else clip.effects.audio.size()
		_apply_param_exceptions(effect_copy)
		effect_copy.set_default_keyframe()
		if not OS.has_feature("lite") and Settings.get_default_advanced_keyframing() and effect_copy.has_curve_params():
			effect_copy.enable_curve_keyframes()

		UndoManager.add_do(_add_effect.bind(clip, index, effect_copy, is_visual))
		UndoManager.add_undo(_remove_effect.bind(clip, index, is_visual))
	UndoManager.commit_action()


func _add_effect(clip: ClipData, index: int, effect: Effect, is_visual: bool) -> void:
	if is_visual:
		clip.effects.video.insert(index, effect as Effect)
	else:
		clip.effects.audio.insert(index, effect as Effect)

	Project.unsaved_changes = true
	effect_added.emit(clip, index, is_visual)
	effects_updated.emit()


#---- Copy/paste/duplicate stuff ----

func copy_effect(effect: Effect, is_visual: bool) -> void:
	if effect:
		copied_effect = effect.deep_copy()
		copied_effect_is_visual = is_visual


func paste_effect(clip: ClipData, insert_index: int, is_visual: bool) -> void:
	if not copied_effect or copied_effect_is_visual != is_visual:
		return
	elif not clip or not Clips.has(clip.id):
		return
	elif is_visual and not (clip.type & Type.GROUP_VISUAL):
		return
	elif not is_visual and not (clip.type & Type.GROUP_AUDIO):
		return

	var effects_list: Array[Effect] = clip.effects.video if is_visual else clip.effects.audio
	var target_index: int = clampi(insert_index, 0, effects_list.size())
	var effect_copy: Effect = copied_effect.deep_copy()
	effect_copy.set_default_keyframe()

	UndoManager.create_action("Paste effect: %s" % effect_copy.nickname)
	UndoManager.add_do(_add_effect.bind(clip, target_index, effect_copy, is_visual))
	UndoManager.add_undo(_remove_effect.bind(clip, target_index, is_visual))
	UndoManager.commit_action()


func paste_effect_settings(clip: ClipData, index: int, is_visual: bool) -> void:
	var target_effect: Effect = _get_effect(clip, index, is_visual)
	if not target_effect or not copied_effect:
		return
	elif copied_effect_is_visual != is_visual or copied_effect.id != target_effect.id:
		return

	var old_state: Dictionary = _get_effect_settings_state(target_effect)
	var new_state: Dictionary = _get_effect_settings_state(copied_effect)

	UndoManager.create_action("Paste effect settings: %s" % target_effect.nickname)
	UndoManager.add_do(_apply_effect_settings_state.bind(clip, index, is_visual, new_state))
	UndoManager.add_undo(_apply_effect_settings_state.bind(clip, index, is_visual, old_state))
	UndoManager.commit_action()


func duplicate_effect(clip: ClipData, index: int, is_visual: bool) -> void:
	var source_effect: Effect = _get_effect(clip, index, is_visual)
	if source_effect:
		var target_index: int = index + 1
		var duplicated_effect: Effect = source_effect.deep_copy()
		duplicated_effect.set_default_keyframe()

		UndoManager.create_action("Duplicate effect: %s" % source_effect.nickname)
		UndoManager.add_do(_add_effect.bind(clip, target_index, duplicated_effect, is_visual))
		UndoManager.add_undo(_remove_effect.bind(clip, target_index, is_visual))
		UndoManager.commit_action()


func _get_effect_settings_state(effect: Effect) -> Dictionary:
	var linked_params: Dictionary[String, bool] = {}
	for param: EffectParam in effect.params:
		if param.is_linkable:
			linked_params[param.id] = param.is_linked
	return {
			"is_enabled": effect.is_enabled,
			"use_curve_keyframes": effect.use_curve_keyframes,
			"keyframes": Effect.duplicate_keyframes(effect.keyframes),
			"keyframe_transitions": Effect.duplicate_keyframes(effect.keyframe_transitions),
			"keyframe_handles": Effect.duplicate_keyframe_handles(effect.keyframe_handles),
			"linked_params": linked_params}


func _apply_effect_settings_state(clip: ClipData, index: int, is_visual: bool, state: Dictionary) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect:
		return

	effect.is_enabled = state.get("is_enabled", true) as bool
	var should_use_curves: bool = state.get("use_curve_keyframes", false) as bool
	if OS.has_feature("lite") or not effect.has_curve_params():
		should_use_curves = false
	effect.use_curve_keyframes = should_use_curves
	effect.keyframes = Effect.duplicate_keyframes(state.get("keyframes", {}) as Dictionary)
	effect.keyframe_transitions = Effect.duplicate_keyframes(state.get("keyframe_transitions", {}) as Dictionary)
	effect.keyframe_handles = Effect.duplicate_keyframe_handles(state.get("keyframe_handles", {}) as Dictionary)

	var linked_params: Dictionary = state.get("linked_params", {}) as Dictionary
	for param: EffectParam in effect.params:
		if param.is_linkable and linked_params.has(param.id):
			param.is_linked = linked_params[param.id] as bool

	effect.set_default_keyframe()
	if effect.use_curve_keyframes:
		for param: EffectParam in effect.params:
			if Effect.is_curve_param(param):
				effect.check_param_curve_handles(param)
	effect._cache_dirty = true
	Project.unsaved_changes = true
	effects_updated.emit()


#---- Curve keyframing ----

func toggle_curve_keyframes(clip: ClipData, index: int, is_visual: bool) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect or not effect.has_curve_params():
		return

	var old_use_curve: bool = effect.use_curve_keyframes
	var old_handles: Dictionary = Effect.duplicate_keyframe_handles(effect.keyframe_handles)
	if old_use_curve:
		UndoManager.create_action("Disable advanced keyframing: %s" % effect.nickname)
		UndoManager.add_do(_set_curve_keyframe_state.bind(clip, index, is_visual, false, {}))
		UndoManager.add_undo(_set_curve_keyframe_state.bind(clip, index, is_visual, true, old_handles))
	else:
		UndoManager.create_action("Enable advanced keyframing: %s" % effect.nickname)
		UndoManager.add_do(_enable_curve_keyframes.bind(clip, index, is_visual))
		UndoManager.add_undo(_set_curve_keyframe_state.bind(clip, index, is_visual, false, old_handles))
	UndoManager.commit_action()


func _enable_curve_keyframes(clip: ClipData, index: int, is_visual: bool) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect:
		return
	effect.enable_curve_keyframes()
	Project.unsaved_changes = true
	effects_updated.emit()


func _set_curve_keyframe_state(clip: ClipData, index: int, is_visual: bool, use_curve: bool, handles: Dictionary) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect:
		return
	effect.use_curve_keyframes = use_curve
	effect.keyframe_handles = Effect.duplicate_keyframe_handles(handles)
	effect._cache_dirty = true
	Project.unsaved_changes = true
	effects_updated.emit()


#---- Resetting effects ----

func reset_effect(clip: ClipData, index: int, is_visual: bool) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect: return

	var old_keyframes: Dictionary = Effect.duplicate_keyframes(effect.keyframes)
	var old_transitions: Dictionary = Effect.duplicate_keyframes(effect.keyframe_transitions)
	var old_handles: Dictionary = Effect.duplicate_keyframe_handles(effect.keyframe_handles)

	UndoManager.create_action(tr("Reset effect: %s") % tr(effect.nickname))
	UndoManager.add_do(_reset_effect.bind(clip, index, is_visual))
	UndoManager.add_undo(_restore_effect_keyframes.bind(clip, index, is_visual, old_keyframes, old_transitions, old_handles))
	UndoManager.commit_action()


func _reset_effect(clip: ClipData, index: int, is_visual: bool) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect: return

	effect.keyframes.clear()
	effect.keyframe_transitions.clear()
	effect.keyframe_handles.clear()
	_apply_param_exceptions(effect)

	effect.set_default_keyframe()
	if effect.use_curve_keyframes:
		effect.enable_curve_keyframes()
	effects_updated.emit()


func _restore_effect_keyframes(clip: ClipData, index: int, is_visual: bool, old_keyframes: Dictionary, old_transitions: Dictionary, old_handles: Dictionary) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect: return

	effect.keyframes = Effect.duplicate_keyframes(old_keyframes)
	effect.keyframe_transitions = Effect.duplicate_keyframes(old_transitions)
	effect.keyframe_handles = Effect.duplicate_keyframe_handles(old_handles)
	effect._cache_dirty = true
	effects_updated.emit()


#---- Removing effects ----

func remove_effect(clip: ClipData, index: int, is_visual: bool) -> void:
	if not Clips.has(clip.id) or index < 0:
		return

	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect: return

	UndoManager.create_action(tr("Remove effect: %s") % tr(effect.nickname))
	UndoManager.add_do(_remove_effect.bind(clip, index, is_visual))
	UndoManager.add_undo(_add_effect.bind(clip, index, effect, is_visual))
	UndoManager.commit_action()


func _remove_effect(clip: ClipData, effect_index: int, is_visual: bool) -> void:
	if is_visual:
		clip.effects.video.remove_at(effect_index)
	else:
		clip.effects.audio.remove_at(effect_index)

	Project.unsaved_changes = true
	effect_removed.emit(clip, effect_index, is_visual)
	effects_updated.emit()


#---- Moving effects ----

func move_effect(clip: ClipData, effect_index: int, new_index: int, is_visual: bool) -> void:
	if effect_index < 0 or new_index < 0: return

	var effect: Effect = _get_effect(clip, effect_index, is_visual)
	if not effect: return

	UndoManager.create_action(tr("Move effect: %s") % tr(effect.nickname))
	UndoManager.add_do(_move_effect.bind(clip, effect_index, new_index, is_visual))
	UndoManager.add_undo(_move_effect.bind(clip, new_index, effect_index, is_visual))
	UndoManager.commit_action()


func _move_effect(clip: ClipData, effect_index: int, new_index: int, is_visual: bool) -> void:
	if is_visual:
		clip.effects.video.insert(new_index, clip.effects.video.pop_at(effect_index))
	else:
		clip.effects.audio.insert(new_index, clip.effects.audio.pop_at(effect_index))

	effect_moved.emit(clip, effect_index, new_index, is_visual)
	effects_updated.emit()


#---- Updating effect params ----

func update_param(clip: ClipData, effect_index: int, is_visual: bool, param_id: String, new_value: Variant, new_keyframe: bool, transition_type: int = -1) -> void:
	var effect: Effect = _get_effect(clip, effect_index, is_visual)
	if not effect:
		return

	var effect_param: EffectParam = null
	for param: EffectParam in effect.params:
		if param.id == param_id:
			effect_param = param
			break
	effect.set_default_keyframe()

	var param_keyframes: Dictionary = effect.keyframes[param_id]
	var is_keyframeable: bool = effect_param.keyframeable if effect_param else true
	var target_frame: int = 0

	# No keyframes (except 0) made, so we change main value, unless new keyframe requested.
	if (!new_keyframe and param_keyframes.size() == 1) or not is_keyframeable:
		target_frame = 0
	else:
		target_frame = clampi(EditorCore.frame_nr - clip.start, 0, maxi(0, clip.duration - 1))

	var action_name: String = "Update %s_%s_c%d_f%d" % [effect.nickname, param_id, clip.id, target_frame]
	UndoManager.create_action(action_name, UndoRedo.MERGE_ENDS)

	if target_frame == 0 and ((!new_keyframe and param_keyframes.size() == 1) or not is_keyframeable):
		var old_value: Variant = effect.keyframes[param_id][0]
		var old_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(0, 0)
		UndoManager.add_do(_set_keyframe.bind(
				clip, effect_index, is_visual, param_id, 0, new_value, transition_type))
		UndoManager.add_undo(_set_keyframe.bind(
				clip, effect_index, is_visual, param_id, 0, old_value, old_transition))
	else:
		var old_value: Variant = null
		var old_transition: int = 0
		var keyframe_exists: bool = false

		if param_keyframes.has(target_frame):
			old_value = effect.keyframes[param_id][target_frame]
			old_transition = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(target_frame, 0)
			keyframe_exists = true
		elif effect_param: # New keyframe.
			old_value = effect.get_value(effect_param, target_frame)

		if not keyframe_exists and transition_type == -1:
			transition_type = Settings.get_default_keyframe_type()

		UndoManager.add_do(_set_keyframe.bind(
				clip, effect_index, is_visual, param_id, target_frame, new_value, transition_type))

		if keyframe_exists: # If keyframe already existed, we just adjust the keyframe.
			UndoManager.add_undo(_set_keyframe.bind(
					clip, effect_index, is_visual, param_id, target_frame, old_value, old_transition))
		else: # If the keyframe didn't exist yet, we remove the newly created one on undo.
			UndoManager.add_undo(_remove_keyframe.bind(
					clip, effect_index, is_visual, param_id, target_frame))
	UndoManager.commit_action()


#---- Removing keyframes ----

func remove_keyframe(clip: ClipData, index: int, is_visual: bool, param_id: String, frame_nr: int) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect.keyframes.has(param_id):
		return

	var effect_keyframes: Dictionary = effect.keyframes[param_id]
	if effect_keyframes.has(frame_nr):
		var old_value: Variant = effect_keyframes[frame_nr]
		var old_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(frame_nr, 0)

		UndoManager.create_action(tr("Remove keyframe: %s") % tr(effect.nickname))
		UndoManager.add_do(_remove_keyframe.bind(
				clip, index, is_visual, param_id, frame_nr))
		UndoManager.add_undo(_set_keyframe.bind(
				clip, index, is_visual, param_id, frame_nr, old_value, old_transition))
		UndoManager.commit_action()


func _set_keyframe(clip: ClipData, index: int, is_visual: bool, param_id: String, frame_nr: int, value: Variant, transition_type: int = -1) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect.keyframes.has(param_id):
		var typed_dict: Dictionary[int, Variant] = {}
		effect.keyframes[param_id] = typed_dict
	effect.keyframes[param_id][frame_nr] = value


	if transition_type != -1:
		if not effect.keyframe_transitions.has(param_id):
			effect.keyframe_transitions[param_id] = {}
		effect.keyframe_transitions[param_id][frame_nr] = transition_type
	if effect.use_curve_keyframes:
		effect.check_frame_curve_handles(param_id, frame_nr, transition_type)
	effect._cache_dirty = true
	effects_updated.emit()


func _remove_keyframe(clip: ClipData, index: int, is_visual: bool, param_id: String, frame_nr: int) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if effect.keyframes.has(param_id):
		var effect_keyframes: Dictionary = effect.keyframes[param_id]
		effect_keyframes.erase(frame_nr)
		if effect_keyframes.is_empty():
			effect.keyframes.erase(param_id)
		if effect.keyframe_transitions.has(param_id):
			(effect.keyframe_transitions[param_id] as Dictionary).erase(frame_nr)
		if effect.use_curve_keyframes:
			effect.remove_frame_curve_handles(param_id, frame_nr)
	effect._cache_dirty = true
	effects_updated.emit()


#---- Adding effect keyframes ----

## Adds keyframes for keyframeable parameters (or a single target_param_id) at a specific frame for this effect.
func add_effect_keyframe_at_frame(clip: ClipData, effect_index: int, is_visual: bool, frame_nr: int, transition_type: int = -1, target_param_id: String = "") -> void:
	var effect: Effect = _get_effect(clip, effect_index, is_visual)
	if not effect:
		return
	frame_nr = clampi(frame_nr, 0, maxi(0, clip.duration - 1))

	var has_keyframeable: bool = false
	var has_missing_keyframe: bool = false
	for param: EffectParam in effect.params:
		if param.keyframeable and (target_param_id.is_empty() or param.id == target_param_id):
			has_keyframeable = true
			var keyframes: Dictionary = effect.keyframes.get(param.id, {})
			if not keyframes.has(frame_nr):
				has_missing_keyframe = true
	if not has_keyframeable or not has_missing_keyframe:
		return

	UndoManager.create_action(tr("Add Effect Keyframe(s)"))
	for param: EffectParam in effect.params:
		if param.keyframeable and (target_param_id.is_empty() or param.id == target_param_id):
			var param_id: String = param.id
			var keyframes: Dictionary = effect.keyframes.get(param_id, {})
			if not keyframes.has(frame_nr):
				var new_value: Variant = effect.get_value(param, frame_nr)
				UndoManager.add_do(_set_keyframe.bind(
						clip, effect_index, is_visual, param_id, frame_nr, new_value, transition_type))
				UndoManager.add_undo(_remove_keyframe.bind(
						clip, effect_index, is_visual, param_id, frame_nr))
	UndoManager.commit_action()
	Project.unsaved_changes = true
	effects_updated.emit()


#---- Moving effect keyframes ----

## Moves keyframes from parameters (or a single target_param_id) at old_frame to new_frame.
## If preserve_existing is true (shift pressed), existing values at new_frame
## are kept. Otherwise, values from old_frame overwrite existing ones.
func move_effect_keyframe_at_frame(clip: ClipData, effect_index: int, is_visual: bool, old_frame: int, new_frame: int, preserve_existing: bool, is_copy: bool = false, target_param_id: String = "") -> void:
	new_frame = clampi(new_frame, 0, maxi(0, clip.duration - 1))
	if old_frame == new_frame:
		return

	var effect: Effect = _get_effect(clip, effect_index, is_visual)
	if not effect:
		return

	UndoManager.create_action(tr("Move/Copy Effect Keyframe(s)"))
	for param: EffectParam in effect.params:
		var param_id: String = param.id
		if not target_param_id.is_empty() and param_id != target_param_id:
			continue
		if not effect.keyframes.has(param_id):
			continue
		var keyframes: Dictionary = effect.keyframes[param_id]
		if not keyframes.has(old_frame):
			continue

		var value_to_move: Variant = effect.keyframes[param_id][old_frame]
		var trans_to_move: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(old_frame, 0)
		var value_at_target: Variant = null
		var trans_at_target: int = 0
		var has_target: bool = keyframes.has(new_frame)
		if has_target:
			value_at_target = effect.keyframes[param_id][new_frame]
			trans_at_target = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(new_frame, 0)

		var final_value: Variant = value_to_move
		var final_transition: int = trans_to_move
		if has_target and preserve_existing:
			final_value = value_at_target
			final_transition = trans_at_target
		if old_frame != 0 and not is_copy:
			UndoManager.add_do(
					_remove_keyframe.bind(clip, effect_index, is_visual, param_id, old_frame))
			UndoManager.add_undo(
					_set_keyframe.bind(clip, effect_index, is_visual, param_id, old_frame, value_to_move, trans_to_move))
		if not (has_target and preserve_existing):
			UndoManager.add_do(_set_keyframe.bind(
					clip, effect_index, is_visual, param_id, new_frame, final_value, final_transition))
			if has_target:
				UndoManager.add_undo(_set_keyframe.bind(
						clip, effect_index, is_visual, param_id, new_frame, value_at_target, trans_at_target))
			else:
				UndoManager.add_undo(_remove_keyframe.bind(
						clip, effect_index, is_visual, param_id, new_frame))
	UndoManager.commit_action()
	effects_updated.emit()


#---- Removing effect keyframes ----

## Deletes all parameter keyframes at a specific frame for this effect.
func remove_effect_keyframe_at_frame(clip: ClipData, effect_index: int, is_visual: bool, frame_nr: int, target_param_id: String = "") -> void:
	if frame_nr == 0:
		return

	var effect: Effect = _get_effect(clip, effect_index, is_visual)
	if not effect:
		return

	UndoManager.create_action(tr("Remove Effect Keyframe(s)"))
	for param: EffectParam in effect.params:
		var param_id: String = param.id
		if not target_param_id.is_empty() and param_id != target_param_id:
			continue
		if effect.keyframes.has(param_id):
			var keyframes: Dictionary = effect.keyframes[param_id]
			if keyframes.has(frame_nr):
				var old_value: Variant = effect.keyframes[param_id][frame_nr]
				var old_transition: int = (effect.keyframe_transitions.get(param_id, {}) as Dictionary).get(frame_nr, 0)
				UndoManager.add_do(_remove_keyframe.bind(
						clip, effect_index, is_visual, param_id, frame_nr))
				UndoManager.add_undo(_set_keyframe.bind(
						clip, effect_index, is_visual, param_id, frame_nr, old_value, old_transition))
	UndoManager.commit_action()
	effects_updated.emit()


#---- Switch enabled ----

func switch_enabled(clip: ClipData, index: int, is_visual: bool) -> void:
	var effect: Effect = _get_effect(clip, index, is_visual)
	if not effect: return

	UndoManager.create_action(tr("Toggle effect: %s") % tr(effect.nickname))
	UndoManager.add_do(_switch_enabled.bind(clip, index, is_visual, !effect.is_enabled))
	UndoManager.add_undo(_switch_enabled.bind(clip, index, is_visual, effect.is_enabled))
	UndoManager.commit_action()


func _switch_enabled(clip: ClipData, index: int, is_visual: bool, value: bool) -> void:
	if is_visual:
		clip.effects.video[index].is_enabled = value
	else:
		clip.effects.audio[index].is_enabled = value
	effects_updated.emit()


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
