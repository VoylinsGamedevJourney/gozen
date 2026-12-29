class_name Effect
extends Resource

@export var id: String
@export var nickname: String
@export var tooltip: String

@export var custom_ui: Array[EffectUI]

@export var params: Array[EffectParam]
@export var is_enabled: bool = true

@export var display_default_keyframe_bar: bool = true ## For effects which have their own implementation.
@export var use_curve_keyframes: bool = false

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
var keyframe_handles: Dictionary = {} ## { param_id: { component: { frame_number: Vector4(in_x, in_y, out_x, out_y) }}}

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

	if use_curve_keyframes and is_curve_param(effect_param) and keyframe_handles.has(param_id):
		if typeof(value_a) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
			var out_x: Vector2 = _get_bezier_handle(param_id, "x", prev_frame, true)
			var in_x: Vector2 = _get_bezier_handle(param_id, "x", next_frame, false)
			var bezier_x: float = _solve_bezier_param(weight, out_x.x, in_x.x)
			var interp_x: float = _bezier_value(
					bezier_x, value_a.x as float, (value_a.x as float) + out_x.y, (value_b.x as float) + in_x.y, value_b.x as float)

			var out_y: Vector2 = _get_bezier_handle(param_id, "y", prev_frame, true)
			var in_y: Vector2 = _get_bezier_handle(param_id, "y", next_frame, false)
			var bezier_y: float = _solve_bezier_param(weight, out_y.x, in_y.x)
			var interp_y: float = _bezier_value(
					bezier_y, value_a.y as float, (value_a.y as float) + out_y.y, (value_b.y as float) + in_y.y, value_b.y as float)
			if typeof(value_a) == TYPE_VECTOR2I:
				return Vector2i(roundi(interp_x), roundi(interp_y))
			return Vector2(interp_x, interp_y)

		var out_scalar: Vector2 = _get_bezier_handle(param_id, "", prev_frame, true)
		var in_scalar: Vector2 = _get_bezier_handle(param_id, "", next_frame, false)
		var bezier_t: float = _solve_bezier_param(weight, out_scalar.x, in_scalar.x)
		var interp_scalar: float = _bezier_value(
				bezier_t, value_a as float, (value_a as float) + out_scalar.y, (value_b as float) + in_scalar.y, value_b as float)
		if typeof(value_a) == TYPE_INT:
			return roundi(interp_scalar)
		return interp_scalar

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
	copy.use_curve_keyframes = use_curve_keyframes
	copy.keyframes = duplicate_keyframes(keyframes)
	copy.keyframe_transitions = duplicate_keyframes(keyframe_transitions)
	copy.keyframe_handles = duplicate_keyframe_handles(keyframe_handles)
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


static func duplicate_keyframe_handles(source_handles: Dictionary) -> Dictionary:
	var duplicated_handles: Dictionary = {}
	for param_id: String in source_handles:
		var param_handles: Dictionary = source_handles[param_id] as Dictionary
		var new_param_handles: Dictionary = {}
		for component_key: String in param_handles:
			var component_frames: Dictionary = param_handles[component_key] as Dictionary
			var typed_frames: Dictionary[int, Vector4] = {}
			for frame_nr: int in component_frames:
				typed_frames[frame_nr] = component_frames[frame_nr] as Vector4
			new_param_handles[component_key] = typed_frames
		duplicated_handles[param_id] = new_param_handles
	return duplicated_handles


static func is_curve_param(effect_param: EffectParam) -> bool:
	if not effect_param or not effect_param.keyframeable:
		return false
	if effect_param.id in ["text_h_align", "text_v_align", "mode", "font_weight", "color_shape"]:
		return false
	return typeof(effect_param.default_value) in [TYPE_INT, TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR2I]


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
	if not is_enabled:
		data["is_enabled"] = false

	if not keyframe_transitions.is_empty():
		var transition_data: Dictionary = {}
		for param_id: String in keyframe_transitions:
			transition_data[param_id] = {}
			for frame: int in keyframe_transitions[param_id]:
				transition_data[param_id][frame] = keyframe_transitions[param_id][frame]
		data["keyframe_transitions"] = transition_data

	if use_curve_keyframes:
		data["use_curve_keyframes"] = true

	if not keyframe_handles.is_empty():
		var serialized_handles: Dictionary = {}
		for param_id: String in keyframe_handles:
			var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
			var serialized_param_handles: Dictionary = {}
			for component_key: String in param_handles:
				var component_frames: Dictionary = param_handles[component_key] as Dictionary
				var serialized_frames: Dictionary = {}
				for frame_nr: int in component_frames:
					serialized_frames[frame_nr] = component_frames[frame_nr]
				serialized_param_handles[component_key] = serialized_frames
			serialized_handles[param_id] = serialized_param_handles
		data["keyframe_handles"] = serialized_handles
	return data


func deserialize(data: Dictionary) -> void:
	is_enabled = data.get("is_enabled", true)
	use_curve_keyframes = data.get("use_curve_keyframes", false) as bool
	keyframe_handles.clear()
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

	if data.has("keyframe_handles"):
		var handles_data: Dictionary = data["keyframe_handles"] as Dictionary
		for param_id: Variant in handles_data:
			var param_handles: Dictionary = handles_data[param_id] as Dictionary
			var typed_param_handles: Dictionary = {}
			for component_key: Variant in param_handles:
				var component_frames: Dictionary = param_handles[component_key] as Dictionary
				var typed_frames: Dictionary[int, Vector4] = {}
				for frame_key: Variant in component_frames:
					var handle_value: Variant = component_frames[frame_key]
					if handle_value is Vector4:
						typed_frames[frame_key as int] = handle_value as Vector4
				typed_param_handles[str(component_key)] = typed_frames
			keyframe_handles[str(param_id)] = typed_param_handles
	_cache_dirty = true


func get_custom_overlay() -> EffectOverlay:
	if not custom_overlay_path.is_empty() and ResourceLoader.exists(custom_overlay_path):
		return (load(custom_overlay_path) as GDScript).new()
	return null


func _set_audio_processor_script(script_resource: Script) -> void:
	audio_processor_script = script_resource
	if Engine.is_editor_hint() or not script_resource or audio_processor:
		return
	if script_resource is GDScript and script_resource.can_instantiate():
		var processor_instance: Variant = (script_resource as GDScript).new()
		if processor_instance is AudioEffectProcessor:
			audio_processor = processor_instance as AudioEffectProcessor
		else:
			push_error("Audio processor script '%s' must extend AudioEffectProcessor!" % script_resource.resource_path)


#--- Bezier keyframe handling ---

func has_curve_params() -> bool:
	for effect_param: EffectParam in params:
		if is_curve_param(effect_param):
			return true
	return false


func has_keyframeable_params() -> bool:
	for effect_param: EffectParam in params:
		if effect_param.keyframeable:
			return true
	return false


func enable_curve_keyframes() -> void:
	use_curve_keyframes = true
	set_default_keyframe()
	keyframe_handles.clear()
	for effect_param: EffectParam in params:
		if is_curve_param(effect_param):
			check_param_curve_handles(effect_param)
	_cache_dirty = true


func disable_curve_keyframes() -> void:
	use_curve_keyframes = false
	keyframe_handles.clear()
	_cache_dirty = true


func check_param_curve_handles(effect_param: EffectParam) -> void:
	if not is_curve_param(effect_param):
		return

	var param_id: String = effect_param.id
	if not keyframes.has(param_id):
		return

	var sorted_keys: PackedInt64Array = _validate_cache(param_id)
	if sorted_keys.is_empty():
		return

	var components: Array[String] = [""]
	if typeof(effect_param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		components = ["x", "y"]

	if not keyframe_handles.has(param_id):
		keyframe_handles[param_id] = {}
	var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
	var param_keyframes: Dictionary = keyframes[param_id] as Dictionary
	var param_transitions: Dictionary = keyframe_transitions.get(param_id, {}) as Dictionary
	for component_key: String in components:
		if not param_handles.has(component_key):
			var typed_frames: Dictionary[int, Vector4] = {}
			param_handles[component_key] = typed_frames
		var component_handles: Dictionary = param_handles[component_key] as Dictionary

		for i: int in sorted_keys.size():
			var frame_nr: int = sorted_keys[i]
			if component_handles.has(frame_nr):
				continue

			var current_val: float = _get_component_float(param_keyframes[frame_nr], component_key)
			var in_x: float = 0.33
			var in_y: float = 0.0
			if i > 0:
				var prev_frame: int = sorted_keys[i - 1]
				var prev_transition: int = param_transitions.get(prev_frame, 0) as int
				if prev_transition == 0:
					var prev_val: float = _get_component_float(param_keyframes[prev_frame], component_key)
					in_y = (prev_val - current_val) * 0.33

			var out_x: float = 0.33
			var out_y: float = 0.0
			if i < sorted_keys.size() - 1:
				var next_frame: int = sorted_keys[i + 1]
				var current_transition: int = param_transitions.get(frame_nr, 0) as int
				if current_transition == 0:
					var next_val: float = _get_component_float(param_keyframes[next_frame], component_key)
					out_y = (next_val - current_val) * 0.33

			component_handles[frame_nr] = Vector4(in_x, in_y, out_x, out_y)


func check_frame_curve_handles(param_id: String, frame_nr: int, transition_type: int = -1) -> void:
	var target_param: EffectParam = null
	for effect_param: EffectParam in params:
		if effect_param.id == param_id:
			target_param = effect_param
			break
	if not is_curve_param(target_param):
		return

	var components: Array[String] = [""]
	if typeof(target_param.default_value) in [TYPE_VECTOR2, TYPE_VECTOR2I]:
		components = ["x", "y"]

	if not keyframe_handles.has(param_id):
		keyframe_handles[param_id] = {}
	var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
	var use_smooth: bool = transition_type == 1 or (transition_type == -1 and Settings.get_default_keyframe_type() == 1)
	var default_handle: Vector4 = Vector4(0.33, 0.0, 0.33, 0.0) if use_smooth else Vector4(0.33, 0.0, 0.33, 0.0)
	for component_key: String in components:
		if not param_handles.has(component_key):
			var typed_frames: Dictionary[int, Vector4] = {}
			param_handles[component_key] = typed_frames
		var component_handles: Dictionary = param_handles[component_key] as Dictionary
		if not component_handles.has(frame_nr):
			component_handles[frame_nr] = default_handle


func remove_frame_curve_handles(param_id: String, frame_nr: int) -> void:
	if not keyframe_handles.has(param_id):
		return
	var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
	for component_key: String in param_handles:
		(param_handles[component_key] as Dictionary).erase(frame_nr)


func split_curve_part(param_id: String, component_key: String, prev_frame: int, split_frame: int, next_frame: int) -> void:
	if not keyframes.has(param_id):
		return
	var param_keyframes: Dictionary = keyframes[param_id] as Dictionary
	if not param_keyframes.has(prev_frame) or not param_keyframes.has(next_frame):
		return
	var part_duration: float = float(next_frame - prev_frame)
	if part_duration <= 0.0:
		return

	var start: float = _get_component_float(param_keyframes[prev_frame], component_key)
	var end: float = _get_component_float(param_keyframes[next_frame], component_key)
	var start_out_handle: Vector2 = _get_bezier_handle(param_id, component_key, prev_frame, true)
	var end_in_handle: Vector2 = _get_bezier_handle(param_id, component_key, next_frame, false)

	var weight: float = float(split_frame - prev_frame) / part_duration
	var bezier_t: float = _solve_bezier_param(weight, start_out_handle.x, end_in_handle.x)

	var start_point: Vector2 = Vector2(float(prev_frame), start)
	var start_control: Vector2 = Vector2(float(prev_frame) + start_out_handle.x * part_duration, start + start_out_handle.y)
	var end_control: Vector2 = Vector2(float(prev_frame) + end_in_handle.x * part_duration, end + end_in_handle.y)
	var end_point: Vector2 = Vector2(float(next_frame), end)

	var start_to_start: Vector2 = start_point.lerp(start_control, bezier_t)
	var start_control_to_end: Vector2 = start_control.lerp(end_control, bezier_t)
	var end_control_to_end: Vector2 = end_control.lerp(end_point, bezier_t)
	var left_split_control: Vector2 = start_to_start.lerp(start_control_to_end, bezier_t)
	var right_split_control: Vector2 = start_control_to_end.lerp(end_control_to_end, bezier_t)
	var split_point: Vector2 = left_split_control.lerp(right_split_control, bezier_t)

	var left_span: float = float(split_frame - prev_frame)
	var right_span: float = float(next_frame - split_frame)
	if not keyframe_handles.has(param_id):
		keyframe_handles[param_id] = {}
	var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
	if not param_handles.has(component_key):
		var typed_frames: Dictionary[int, Vector4] = {}
		param_handles[component_key] = typed_frames
	var component_handles: Dictionary = param_handles[component_key] as Dictionary
	var prev_handle: Vector4 = component_handles.get(prev_frame, Vector4(0.33, 0.0, 0.33, 0.0)) as Vector4
	prev_handle.z = clampf((start_to_start.x - start_point.x) / left_span, 0.0, 1.0)
	prev_handle.w = start_to_start.y - start_point.y
	component_handles[prev_frame] = prev_handle

	var split_handle: Vector4 = Vector4(
			clampf((split_point.x - left_split_control.x) / left_span, 0.0, 1.0),
			left_split_control.y - split_point.y,
			clampf((right_split_control.x - split_point.x) / right_span, 0.0, 1.0),
			right_split_control.y - split_point.y)
	component_handles[split_frame] = split_handle

	var next_handle: Vector4 = component_handles.get(next_frame, Vector4(0.33, 0.0, 0.33, 0.0)) as Vector4
	next_handle.x = clampf((end_point.x - end_control_to_end.x) / right_span, 0.0, 1.0)
	next_handle.y = end_control_to_end.y - end_point.y
	component_handles[next_frame] = next_handle


func _get_bezier_handle(param_id: String, component: String, frame_nr: int, is_out: bool) -> Vector2:
	var handle_data: Vector4 = Vector4(0.33, 0.0, 0.33, 0.0)
	if keyframe_handles.has(param_id):
		var param_handles: Dictionary = keyframe_handles[param_id] as Dictionary
		if param_handles.has(component):
			var component_handles: Dictionary = param_handles[component] as Dictionary
			if component_handles.has(frame_nr):
				handle_data = component_handles[frame_nr] as Vector4
	if is_out:
		return Vector2(handle_data.z, handle_data.w)
	return Vector2(1.0 - handle_data.x, handle_data.y)


func _solve_bezier_param(target_progress: float, first_control: float, second_control: float) -> float:
	if target_progress <= 0.0 or target_progress >= 1.0:
		return clampf(target_progress, 0.0, 1.0)

	var low: float = 0.0
	var high: float = 1.0
	var current_bezier: float = target_progress
	for iteration: int in 10:
		var current_x: float = _bezier_value(current_bezier, 0.0, first_control, second_control, 1.0)
		var difference: float = current_x - target_progress
		if absf(difference) < 0.0005:
			return current_bezier
		if difference < 0.0:
			low = current_bezier
		else:
			high = current_bezier

		var inverse_bezier: float = 1.0 - current_bezier
		var start_slope: float = 3.0 * inverse_bezier * inverse_bezier * first_control
		var middle_slope: float = 6.0 * inverse_bezier * current_bezier * (second_control - first_control)
		var end_slope: float = 3.0 * current_bezier * current_bezier * (1.0 - second_control)
		var bezier_slope_x: float = start_slope + middle_slope + end_slope
		if absf(bezier_slope_x) > 1e-6:
			var next_bezier: float = current_bezier - (difference / bezier_slope_x)
			if next_bezier > low and next_bezier < high:
				current_bezier = next_bezier
				continue
		current_bezier = 0.5 * (low + high)
	return current_bezier


static func _get_component_float(value: Variant, component_key: String) -> float:
	if component_key == "x": return value.x as float
	if component_key == "y": return value.y as float
	return value as float


static func _bezier_value(bezier: float, start: float, first_control: float, second_control: float, end: float) -> float:
	var inversed_param: float = 1.0 - bezier
	var inversed_param_squared: float = inversed_param * inversed_param
	var param_squared: float = bezier * bezier

	var new_start: float = inversed_param_squared * inversed_param * start
	var new_first_control: float = 3.0 * inversed_param_squared * bezier * first_control
	var new_second_control: float = 3.0 * inversed_param * param_squared * second_control
	var new_end: float = param_squared * bezier * end
	return new_start + new_first_control + new_second_control + new_end
