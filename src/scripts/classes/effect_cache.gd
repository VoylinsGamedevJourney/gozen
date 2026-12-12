class_name EffectCache
extends RefCounted


var nickname: String

var shader: RID
var pipeline: RID

var _effect: Effect
var _frame_nr: int = -1
var _resolution: Vector2i



func initialize(device: RenderingDevice, spirv: RDShaderSPIRV, effect: Effect) -> void:
	nickname = effect.nickname
	shader = device.shader_create_from_spirv(spirv)
	pipeline = device.compute_pipeline_create(shader)


func get_buffer_data(effect: Effect, frame_nr: int, resolution: Vector2i, pass_index: int = 0) -> PackedByteArray:
	var stream: StreamPeerBuffer = StreamPeerBuffer.new()
	var processed_matrices: Array[Matrix.M_Type] = []

	_effect = effect
	_frame_nr = frame_nr
	_resolution = resolution
	for effect_param: EffectParam in effect.params:
		# First do matrix handling.
		if effect_param.id in effect.matrix_map:
			var matrix_type: Matrix.M_Type = effect.matrix_map[effect_param.id]

			if matrix_type not in processed_matrices:
				_pad_stream(stream, 16)
				for value: float in _handle_matrix(matrix_type):
					stream.put_float(value)

				processed_matrices.append(matrix_type)
			continue

		# Next up individual variable handling.
		var value: Variant = effect.get_value(effect_param, _frame_nr)
		var type: int = typeof(value)
		if type == TYPE_BOOL:
			_pad_stream(stream, 4)
			stream.put_32(1 if value else 0)
		elif type == TYPE_INT:
			_pad_stream(stream, 4)
			stream.put_32(value as int)
		elif type == TYPE_FLOAT:
			_pad_stream(stream, 4)
			stream.put_float(value as float)
		elif type in [TYPE_VECTOR2, TYPE_VECTOR2I]:
			_pad_stream(stream, 8)
			stream.put_float(value.x as float)
			stream.put_float(value.y as float)
		elif type in [TYPE_VECTOR3, TYPE_VECTOR3I]:
			_pad_stream(stream, 16)
			stream.put_float(value.x as float)
			stream.put_float(value.y as float)
			stream.put_float(value.z as float)
		elif type in [TYPE_VECTOR4, TYPE_VECTOR4I]:
			_pad_stream(stream, 16)
			stream.put_float(value.x as float)
			stream.put_float(value.y as float)
			stream.put_float(value.z as float)
			stream.put_float(value.w as float)
		elif type == TYPE_COLOR:
			_pad_stream(stream, 16)
			stream.put_float(value.r as float)
			stream.put_float(value.g as float)
			stream.put_float(value.b as float)
			stream.put_float(value.a as float)
		elif type == TYPE_PACKED_VECTOR2_ARRAY: # Mainly used for roto-scoping effect right now.
			_pad_stream(stream, 16)
			var array_size: int = (value as PackedVector2Array).size()
			stream.put_32(array_size) # point_count parameter.
			_pad_stream(stream, 16) # Pad to next 16 for the array layout.
			for i: int in 64: # Max 64 points.
				if i < array_size:
					stream.put_float(value[i].x as float)
					stream.put_float(value[i].y as float)
				else:
					stream.put_float(0.0)
					stream.put_float(0.0)
				stream.put_float(0.0) # Padding for vec4.
				stream.put_float(0.0) # Padding for vec4.
		else: _error("Unsupported type! %s-%s" % [value, typeof(value)])

	_pad_stream(stream, 4)
	stream.put_32(pass_index)
	stream.put_32(_frame_nr)
	var buffer_data: PackedByteArray = stream.data_array
	var remainder: int = buffer_data.size() % 16

	# Add final padding.
	if remainder != 0:
		var padding: int = 16 - remainder
		if buffer_data.resize(buffer_data.size() + padding):
			_error("Couldn't resize buffer_data!")
	return buffer_data


func _handle_matrix(type: Matrix.M_Type) -> PackedFloat32Array:
	var data: Dictionary[String, Variant] = {}
	var param_map: Dictionary[String, EffectParam] = {}
	for effect_param: EffectParam in _effect.params:
		param_map[effect_param.id] = effect_param

	# Proxy adjustments.
	var project_resolution: Vector2 = Vector2(Project.get_resolution())
	var current_resolution: Vector2 = Vector2(_resolution)
	var ratio: Vector2 = current_resolution / project_resolution
	if type == Matrix.M_Type.TRANSFORM:
		for key: String in Matrix.get_transform_matrix_variables():
			data[key] = _effect.get_value(param_map[key], _frame_nr)
			if key == "position" or key == "pivot":
				data[key] = Vector2(data[key] as Vector2i) * ratio
		return Matrix.calculate_transform_matrix(data)
	else:
		_error("Invalid matrix data type! %s" % type)
		return []


func free_rids(device: RenderingDevice) -> void:
	Utils.cleanup_rid(device, pipeline)
	Utils.cleanup_rid(device, shader)
	pipeline = RID()
	shader = RID()


func _pad_stream(stream_buffer: StreamPeerBuffer, alignment: int) -> void:
	var current_offset: int = stream_buffer.get_position()
	var remainder: int = current_offset % alignment
	if remainder != 0:
		for i: int in alignment - remainder:
			stream_buffer.put_8(0)


func _to_string() -> String:
	return "<EffectCache:%s-%s>" % [nickname, get_instance_id()]


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
