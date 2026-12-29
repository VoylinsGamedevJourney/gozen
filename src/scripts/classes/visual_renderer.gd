class_name VisualRenderer
extends RefCounted
## The track rendering logic (previously in EditorCore but became too much
## of a mess. All contained here now.


var _main_viewport: SubViewport
var _track_viewports: Array[SubViewport]
var _view_textures: Array[TextureRect]
var _compositors: Array[VisualCompositor]
var _host_node: Node



func _init(main_viewport: SubViewport, track_viewports: Array[SubViewport], view_textures: Array[TextureRect], compositors: Array[VisualCompositor], host_node: Node) -> void:
	_main_viewport = main_viewport
	_track_viewports = track_viewports
	_view_textures = view_textures
	_compositors = compositors
	_host_node = host_node


func on_resolution_changed(target_resolution: Vector2i) -> void:
	for texture_rect: TextureRect in _view_textures:
		if texture_rect:
			texture_rect.size = target_resolution
	for track_viewport: SubViewport in _track_viewports:
		if track_viewport:
			track_viewport.size = target_resolution
			(track_viewport.get_child(0) as Control).size = target_resolution


func rebuild(track_count: int, target_resolution: Vector2i) -> void:
	cleanup()

	_compositors.resize(track_count)
	_view_textures.resize(track_count)
	_track_viewports.resize(track_count)
	for track_index: int in track_count:
		_compositors[track_index] = VisualCompositor.new()
		RenderingServer.call_on_render_thread(_compositors[track_index].initialize_texture.bind(target_resolution))

		var texture_rect: TextureRect = TextureRect.new()
		texture_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		texture_rect.size = target_resolution
		_main_viewport.add_child(texture_rect)
		_main_viewport.move_child(texture_rect, 1)
		_view_textures[track_index] = texture_rect

		var track_viewport: SubViewport = SubViewport.new()
		var text_label: Label = Label.new()
		text_label.label_settings = LabelSettings.new()
		track_viewport.size = target_resolution
		track_viewport.transparent_bg = true
		track_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		text_label.size = target_resolution
		track_viewport.add_child(text_label)

		_host_node.add_child(track_viewport)
		_track_viewports[track_index] = track_viewport


func update_track_data(track_index: int, clip_data: ClipData, current_frame_nr: int) -> void:
	var raw_media_data: Variant = FileLogic.data.get(clip_data.file)
	if raw_media_data != null:
		var clip_frame: int = current_frame_nr - clip_data.start
		if clip_data.type == Type.TEXT:
			_update_text_track_data(track_index, raw_media_data as Effect, clip_frame)
		elif clip_data.type == Type.SCENE:
			_update_scene_track_data(track_index, clip_data, raw_media_data as GoZenModuleScene, clip_frame)


func update_track_view(track_index: int, clip_data: ClipData, should_reinitialize: bool, instance_index: int, current_frame_nr: int, decode_video: bool, video_scheduler: VideoDecodeScheduler) -> void:
	if not clip_data.effects.is_showing:
		clear_track_texture(track_index)
		return

	var file_data: FileData = FileLogic.get_data(clip_data.file)
	if not file_data:
		return

	var raw_media_data: Variant = FileLogic.data.get(file_data.id)
	var clip_frame: int = current_frame_nr - clip_data.start
	var relative_frame: int = int(clip_frame * clip_data.speed) + clip_data.begin

	var fade_in: float = Math.calculate_fade_in(clip_frame, clip_data)
	var fade_out: float = Math.calculate_fade_out(clip_frame, clip_data)
	var transition_left: Effect = clip_data.effects.transition_left
	var transition_right: Effect = clip_data.effects.transition_right
	var effects: Array[Effect] = clip_data.effects.video
	if decode_video:
		video_scheduler.load_video_frame(clip_data, relative_frame, instance_index)

	if clip_data.type in [Type.TEXT, Type.SCENE]:
		var viewport_texture_rid: RID = _track_viewports[track_index].get_texture().get_rid()
		_render_texture_track(
				track_index, viewport_texture_rid, should_reinitialize,
				effects, transition_left, fade_in, transition_right, fade_out, clip_frame)
	elif clip_data.type == Type.COLOR:
		var clip_color: Color = raw_media_data as Color
		if should_reinitialize or Project.data.resolution != _compositors[track_index].resolution:
			RenderingServer.call_on_render_thread(_compositors[track_index].initialize_texture.bind(Project.data.resolution))

		RenderingServer.call_on_render_thread(_compositors[track_index].process_color_frame.bind(
				clip_color, clip_data.effects.color_effect, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		_view_textures[track_index].texture = _compositors[track_index].display_texture
		_view_textures[track_index].queue_redraw()
	elif raw_media_data is Video and clip_data.type == Type.VIDEO:
		var video_reader: Video = FileLogic.get_video_reader(file_data, instance_index)
		if should_reinitialize or Project.data.resolution != _compositors[track_index].resolution:
			RenderingServer.call_on_render_thread(_compositors[track_index].initialize_video.bind(video_reader))

		RenderingServer.call_on_render_thread(_compositors[track_index].process_video_frame.bind(
				video_reader, effects, transition_left, fade_in, transition_right, fade_out, clip_frame))
		_view_textures[track_index].texture = _compositors[track_index].display_texture
		_view_textures[track_index].queue_redraw()
	elif raw_media_data is Texture2D:
		var image_texture: Texture2D = raw_media_data as Texture2D
		_render_texture_track(
				track_index, image_texture.get_rid(), should_reinitialize,
				effects, transition_left, fade_in, transition_right, fade_out, clip_frame)
	_apply_blend_mode(track_index, effects, clip_frame)


func clear_track_texture(track_index: int) -> void:
	if _view_textures[track_index].texture != null:
		_view_textures[track_index].texture = null


func clear_scene_instances(file_id: int = -1) -> void:
	for track_viewport: SubViewport in _track_viewports:
		var viewport_file_id: int = track_viewport.get_meta("file_id", -1) as int
		if file_id != -1 and viewport_file_id != file_id:
			continue
		while track_viewport.get_child_count() > 1:
			var scene_child: Node = track_viewport.get_child(1)
			if scene_child.has_method("cleanup"):
				scene_child.call("cleanup")
			track_viewport.remove_child(scene_child)
			scene_child.free()
		track_viewport.remove_meta("file_id")


func cleanup() -> void:
	for compositor: VisualCompositor in _compositors:
		if compositor: compositor.cleanup()
	for texture_rect: TextureRect in _view_textures:
		if texture_rect: texture_rect.queue_free()
	for track_viewport: SubViewport in _track_viewports:
		if track_viewport: track_viewport.queue_free()

	_compositors.clear()
	_view_textures.clear()
	_track_viewports.clear()


## Had to make the args short as the line got too long and I hate having the
## func line over multiple lines XD Best solution is this:
## - rid = texture_rid;
## - t_left = transition_left;
## - t_right = transition_right;
## - f_in = fade_in;
## - f_out = fade_out;
func _render_texture_track(index: int, rid: RID, reinit: bool, effects: Array[Effect], t_left: Effect, f_in: float, t_right: Effect, f_out: float, frame: int) -> void:
	if reinit or Project.data.resolution != _compositors[index].resolution:
		RenderingServer.call_on_render_thread(_compositors[index].initialize_texture.bind(Project.data.resolution))
	RenderingServer.call_on_render_thread(_compositors[index].process_texture_frame.bind(
			rid, effects, t_left, f_in, t_right, f_out, frame))
	_view_textures[index].texture = _compositors[index].display_texture
	_view_textures[index].queue_redraw()


func _apply_blend_mode(track_index: int, effects: Array[Effect], clip_frame: int) -> void:
	var target_blend_mode: int = 0
	for effect: Effect in effects:
		if effect.id == "blend_mode" and effect.is_enabled:
			target_blend_mode = effect.get_value(effect.params[0], clip_frame) as int
			break

	var current_material: CanvasItemMaterial = _view_textures[track_index].material as CanvasItemMaterial
	if not current_material or current_material.blend_mode != target_blend_mode:
		var new_material: CanvasItemMaterial = CanvasItemMaterial.new()
		new_material.blend_mode = target_blend_mode as CanvasItemMaterial.BlendMode
		_view_textures[track_index].material = new_material


func _update_text_track_data(track_index: int, text_effect: Effect, clip_frame: int) -> void:
	var text_viewport: SubViewport = _track_viewports[track_index]
	var label: Label = text_viewport.get_child(0) as Label
	var label_settings: LabelSettings = label.label_settings
	if text_viewport.get_child_count() > 1:
		(text_viewport.get_child(1) as Control).visible = false
	label.visible = true

	label.text = text_effect.get_value(text_effect.params[0], clip_frame)
	label.horizontal_alignment = text_effect.get_value(text_effect.params[2], clip_frame) as HorizontalAlignment
	label.vertical_alignment = text_effect.get_value(text_effect.params[3], clip_frame) as VerticalAlignment
	label_settings.font = Settings.get_system_font(
			text_effect.get_value(text_effect.params[1], clip_frame) as String,
			text_effect.get_value(text_effect.params[6], clip_frame) as int,
			text_effect.get_value(text_effect.params[7], clip_frame) as bool)
	label_settings.font_size = text_effect.get_value(text_effect.params[4], clip_frame)
	label_settings.font_color = text_effect.get_value(text_effect.params[5], clip_frame)

	if label.size != Vector2(Project.data.resolution):
		label.size = Project.data.resolution
	if text_viewport.size != Project.data.resolution:
		text_viewport.size = Project.data.resolution
	label.label_settings = label_settings
	text_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


func _update_scene_track_data(track_index: int, clip_data: ClipData, module_scene: GoZenModuleScene, clip_frame: int) -> void:
	var scene_viewport: SubViewport = _track_viewports[track_index]
	(scene_viewport.get_child(0) as Control).visible = false

	# Re-instantiate if clip has changed.
	if scene_viewport.has_meta("file_id") and (scene_viewport.get_meta("file_id") as int) != clip_data.file:
		while scene_viewport.get_child_count() > 1:
			var scene_child: Node = scene_viewport.get_child(1)
			if scene_child.has_method("cleanup"):
				scene_child.call("cleanup")
			scene_viewport.remove_child(scene_child)
			scene_child.queue_free()
		scene_viewport.remove_meta("file_id")

	if scene_viewport.get_child_count() > 1:
		(scene_viewport.get_child(1) as Control).visible = true

	# First time scene loading.
	if scene_viewport.get_child_count() == 1 and not scene_viewport.has_meta("file_id"):
		if module_scene.scene:
			var scene_instance: Node = module_scene.scene.instantiate()
			scene_viewport.add_child(scene_instance)
			if scene_instance.has_method("setup"):
				scene_instance.call("setup", Project.data.framerate, Project.data.resolution)
		scene_viewport.set_meta("file_id", clip_data.file)

	# Updating the frame/scene/instance.
	if scene_viewport.get_child_count() > 1:
		var scene_instance: Node = scene_viewport.get_child(1)
		var scene_effect_params: Dictionary = {}
		for effect: Effect in clip_data.effects.video:
			if effect.id == "scene_effect_params":
				for param: EffectParam in effect.params:
					scene_effect_params[param.id] = effect.get_value(param, clip_frame)
				break
		scene_instance.call("update_frame", clip_frame, clip_data.duration, scene_effect_params)
		scene_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
