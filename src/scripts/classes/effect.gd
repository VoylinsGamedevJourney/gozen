class_name Effect
extends Resource

@export var id: String
@export var nickname: String
@export var tooltip: String

@export var custom_ui: Array[EffectUI]

@export var params: Array[EffectParam]
@export var is_enabled: bool = true

@export var display_default_keyframe_bar: bool = true ## For effects which have their own implementation.

@export_category("Visual Effects")
@export var shader_path: String
@export var shader_passes: int = 1
@export var matrix_map: Dictionary[String, Matrix.M_Type]
@export var custom_overlay_path: String ## UID which leads to the EffectOverlay.

@export_category("Audio Effects")
@export var audio_effect: AudioEffect
## A module can provide this processor instead of a native AudioEffect resource.
@export var audio_processor: AudioEffectProcessor ## Optional custom PCM processor for playback and export.
@export var audio_processor_script: Script: set = _set_audio_processor_script ## If you have audio_processor set, you don't need to set this.


var keyframes: Dictionary = {} ## { param_id: { frame_number: value }}
var keyframe_transitions: Dictionary = {} ## { param_id: { frame_number: transition_type }}

var _key_cache: Dictionary = {}
var _cache_dirty: bool = true



func get_value(effect_param: EffectParam, frame_nr: int) -> Variant:
	var param_id: String = effect_param.id
	var sorted_keys: PackedInt64Array = _validate_cache(param_id)

	if sorted_keys.is_empty():
		return effect_param.default_value
	elif frame_nr <= sorted_keys[0]:
		return keyframes[param_id][sorted_keys[0]]
	elif frame_nr >= sorted_keys[-1]:
		return keyframes[param_id][sorted_keys[-1]]

	var prev_frame: int = sorted_keys[0]
	var next_frame: int = sorted_keys[-1]
	for key: int in sorted_keys:
		if key <= frame_nr:
			prev_frame = key
		if key > frame_nr:
			next_frame = key
			break

	var difference: float = float(next_frame - prev_frame)
	if difference == 0:
		return keyframes[param_id][prev_frame]

	var weight: float = float(frame_nr - prev_frame) / difference
	var value_a: Variant = keyframes[param_id][prev_frame]
	var value_b: Variant = keyframes[param_id][next_frame]
	var transition_type: int = 0
	if keyframe_transitions.has(param_id) and (keyframe_transitions[param_id] as Dictionary).has(prev_frame):
		transition_type = keyframe_transitions[param_id][prev_frame]

	if transition_type == 1:
		return Math.smooth_interpolate(value_a, value_b, weight)
	return Math.simple_interpolate(value_a, value_b, weight)


func deep_copy() -> Effect:
	var copy: Effect = duplicate(false)
	copy.custom_ui = custom_ui.duplicate(false)
	copy.matrix_map = matrix_map.duplicate(false)
	copy.keyframes = duplicate_keyframes(keyframes)
	copy.keyframe_transitions = duplicate_keyframes(keyframe_transitions)
	copy._cache_dirty = true

	var new_params: Array[EffectParam] = []
	for param: EffectParam in params:
		new_params.append(param.duplicate(true))
	copy.params = new_params

	if copy.audio_effect:
		copy.audio_effect = copy.audio_effect.duplicate(true)
	# Keep processor resources independent when copying effects and worker snapshots.
	if copy.audio_processor:
		copy.audio_processor = copy.audio_processor.duplicate(true) as AudioEffectProcessor
	return copy


static func duplicate_keyframes(source_keyframes: Dictionary) -> Dictionary:
	var duplicated_keyframes: Dictionary = {}
	for param_id: String in source_keyframes:
		var param_keyframes: Dictionary = source_keyframes[param_id]
		var new_param_keyframes: Dictionary = {}
		for frame: int in param_keyframes:
			var value: Variant = param_keyframes[frame]
			if value is Resource:
				new_param_keyframes[frame] = (value as Resource).duplicate(true)
			elif typeof(value) == TYPE_ARRAY:
				new_param_keyframes[frame] = (value as Array).duplicate(true)
			elif typeof(value) == TYPE_DICTIONARY:
				new_param_keyframes[frame] = (value as Dictionary).duplicate(true)
			else:
				new_param_keyframes[frame] = value

		duplicated_keyframes[param_id] = new_param_keyframes
	return duplicated_keyframes


func change_default_param(param_id: String, new_default: Variant) -> void:
	for effect_param: EffectParam in params:
		if effect_param.id == param_id:
			effect_param.default_value = new_default
			return


func set_default_keyframe() -> void:
	for effect_param: EffectParam in params:
		var param_id: String = effect_param.id
		if not keyframes.has(param_id):
			var typed_dict: Dictionary[int, Variant] = {}
			keyframes[param_id] = typed_dict
		var param_keyframe: Dictionary = keyframes[param_id]
		if not param_keyframe.has(0):
			keyframes[param_id][0] = effect_param.default_value
			if effect_param.keyframeable:
				if not keyframe_transitions.has(param_id):
					var typed_transitions: Dictionary[int, int] = {}
					keyframe_transitions[param_id] = typed_transitions
				var param_transitions: Dictionary = keyframe_transitions[param_id]
				if not param_transitions.has(0):
					param_transitions[0] = Settings.get_default_keyframe_type()
	_cache_dirty = true


func _validate_cache(param_id: String) -> PackedInt64Array:
	if _cache_dirty:
		_key_cache.clear()
		_cache_dirty = false

	if not _key_cache.has(param_id):
		if not keyframes.has(param_id):
			_key_cache[param_id] = PackedInt64Array()
		else:
			var param_keyframes: Dictionary = keyframes[param_id]
			var keys: Array = param_keyframes.keys()
			keys.sort()
			_key_cache[param_id] = PackedInt64Array(keys)
	return _key_cache[param_id]


#--- Data handling ---

func serialize() -> Dictionary:
	var keyframe_data: Dictionary = {}
	for param_id: String in keyframes:
		keyframe_data[param_id] = {}
		for frame: int in keyframes[param_id]:
			keyframe_data[param_id][frame] = keyframes[param_id][frame]

	var data: Dictionary = { "id": id, "keyframes": keyframe_data }
	if !is_enabled:
		data["is_enabled"] = false

	if not keyframe_transitions.is_empty():
		var transition_data: Dictionary = {}
		for param_id: String in keyframe_transitions:
			transition_data[param_id] = {}
			for frame: int in keyframe_transitions[param_id]:
				transition_data[param_id][frame] = keyframe_transitions[param_id][frame]
		data["keyframe_transitions"] = transition_data
	return data


func deserialize(data: Dictionary) -> void:
	is_enabled = data.get("is_enabled", true)
	if data.has("keyframes"):
		var keyframe_dict: Dictionary = data["keyframes"]
		keyframes.clear()
		for param_id: String in keyframe_dict:
			var frames: Dictionary = keyframe_dict[param_id]
			var typed_frames: Dictionary[int, Variant] = {}
			for frame_key: int in frames:
				typed_frames[frame_key] = frames[frame_key]
			keyframes[param_id] = typed_frames

	if data.has("keyframe_transitions"):
		var transition_data: Dictionary = data["keyframe_transitions"]
		keyframe_transitions.clear()
		for param_id: String in transition_data:
			var frames: Dictionary = transition_data[param_id]
			var typed_frames: Dictionary[int, int] = {}
			for frame_key: int in frames:
				typed_frames[frame_key] = frames[frame_key]
			keyframe_transitions[param_id] = typed_frames
	_cache_dirty = true


func get_custom_overlay() -> EffectOverlay:
	if not custom_overlay_path.is_empty() and ResourceLoader.exists(custom_overlay_path):
		return (load(custom_overlay_path) as GDScript).new()
	return null


func _set_audio_processor_script(script_resource: Script) -> void:
	audio_processor_script = script_resource
	if Engine.is_editor_hint() or script_resource == null or audio_processor != null:
		return
	if script_resource is GDScript and script_resource.can_instantiate():
		var processor_instance: Variant = (script_resource as GDScript).new()
		if processor_instance is AudioEffectProcessor:
			audio_processor = processor_instance as AudioEffectProcessor
		else:
			push_error("Audio processor script '%s' must extend AudioEffectProcessor!" % script_resource.resource_path)
