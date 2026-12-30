class_name EffectsPanel
extends PanelContainer


enum EffectOptionAction {
	ADVANCED_KEYFRAMING,
	COPY_EFFECT,
	PASTE_EFFECT,
	PASTE_SETTINGS,
	DUPLICATE_EFFECT,
	RESET_EFFECT,
}


const EffectParamUIScript: GDScript = preload("res://modules/core_effects_panel/effect_param_ui.gd")
const EffectsPresetsScript: GDScript = preload("res://modules/core_effects_panel/effects_presets.gd")
const EffectsTransitionsUIScript: GDScript = preload("res://modules/core_effects_panel/effects_transitions_ui.gd")

const SIZE_EFFECT_HEADER_ICON: Vector2 = Vector2(16, 16)


@export var vbox_sections: VBoxContainer
@export var section_text: FoldableContainer
@export var section_color: FoldableContainer
@export var section_module: FoldableContainer
@export var section_transitions: FoldableContainer
@export var section_visuals: FoldableContainer
@export var section_audio: FoldableContainer


@onready var scroll: ScrollContainer = $Margin/MainScroll


var active_clip: ClipData = null
var active_file: FileData = null

var drop_indicator_pos: int = -1
var drop_indicator_vbox: VBoxContainer = null
var _drag_overlays: Array[Control] = []

var clip_enable_visuals_button: CheckButton
var clip_enable_audio_button: CheckButton

var _vbox_visuals: VBoxContainer = null
var _vbox_audio: VBoxContainer = null
var _vbox_transitions: VBoxContainer = null

var _param_ui: EffectParamUI
var _presets: EffectsPresets
var _transitions_ui: EffectsTransitionsUI

var _shortcuts_enabled: bool = false



func _ready() -> void:
	_param_ui = EffectParamUIScript.new(_update_ui_values)
	_presets = EffectsPresetsScript.new(self, _load_effects, _on_reset_effect)
	_transitions_ui = EffectsTransitionsUIScript.new(_param_ui, _presets)

	clip_enable_audio_button = CheckButton.new()
	clip_enable_visuals_button = CheckButton.new()
	clip_enable_audio_button.flat = true
	clip_enable_visuals_button.flat = true
	clip_enable_audio_button.tooltip_text = tr("Enable clip audio.")
	clip_enable_visuals_button.tooltip_text = tr("Enable clip visuals.")
	clip_enable_audio_button.toggled.connect(_on_audio_enable_button_toggled)
	clip_enable_visuals_button.toggled.connect(_on_visuals_enable_button_toggled)

	Clips.deleted.connect(_on_clip_deleted)
	Clips.selected.connect(_on_clip_pressed)
	Clips.updated.connect(_update_ui_values)

	EditorCore.visual_frame_changed.connect(_update_ui_values)

	Effects.effect_added.connect(_on_effect_added)
	Effects.effect_removed.connect(_on_effect_removed)
	Effects.effect_moved.connect(_on_effect_moved)
	Effects.effects_updated.connect(_update_ui_values)

	Files.reloaded.connect(_on_file_updated)
	AudioHandler.audio_loaded.connect(_on_file_updated)
	VideoHandler.video_loaded.connect(_on_file_updated)

	for section: FoldableContainer in vbox_sections.get_children():
		section.visible = false
		section.folded = true

	section_text.add_title_bar_control(_presets.create_text_preset_button())
	section_transitions.add_title_bar_control(_presets.create_transitions_section_preset_button())

	section_visuals.add_title_bar_control(clip_enable_visuals_button)
	section_visuals.add_title_bar_control(_presets.create_section_preset_button(true))
	section_visuals.add_title_bar_control(_get_add_effects_button(1))

	section_audio.add_title_bar_control(clip_enable_audio_button)
	section_audio.add_title_bar_control(_presets.create_section_preset_button(false))
	section_audio.add_title_bar_control(_get_add_effects_button(2))

	_shortcuts_enabled = Settings.get_module_setting(
			"core_effects_panel", "enable_number_shortcuts", true) as bool
	Settings.on_module_setting_changed.connect(_on_module_settings_changed)


func _input(event: InputEvent) -> void:
	if PopupManager._open_popups.is_empty() and Project.is_loaded:
		var focus_owner: Control = get_viewport().gui_get_focus_owner()
		var is_ui_cancel: bool = event.is_action_pressed("ui_cancel", false, true)
		if focus_owner is LineEdit or focus_owner is TextEdit:
			if is_ui_cancel:
				focus_owner.release_focus()
				get_viewport().set_input_as_handled()
			return
		elif event.is_action_pressed("add_effect", false, true):
			_open_add_effects_popup(0, false)
		elif is_ui_cancel:
			_on_clip_pressed(null)

		var has_point: bool = get_global_rect().has_point(get_global_mouse_position())
		if has_point and _shortcuts_enabled:
			if event is InputEventKey and (event as InputEventKey).pressed:
				var key_code: Key = (event as InputEventKey).keycode
				var keys: Dictionary[Key, Callable] = {
						KEY_1: _on_special_pressed,
						KEY_2: _on_transitions_pressed,
						KEY_3: _on_visuals_pressed,
						KEY_4: _on_audio_pressed,
						KEY_5: _on_fold_all_pressed }
				if key_code in keys:
					keys[key_code].call()
					get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END:
		for overlay: Control in _drag_overlays:
			overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		drop_indicator_pos = -1
		if drop_indicator_vbox:
			drop_indicator_vbox.queue_redraw()
			drop_indicator_vbox = null


func _on_module_settings_changed(module: String, id: String, value: Variant) -> void:
	if module == "core_effects_panel" and id == "enable_number_shortcuts":
		_shortcuts_enabled = Settings.get_module_setting(module, id, value)


func _get_drag_data_effect(pos: Vector2, data: DragDataEffect) -> Variant:
	if data.container:
		var title_height: float = 30.0
		if data.container.folded:
			title_height = data.container.size.y
		elif data.content and data.content.position.y > 0:
			title_height = data.content.position.y

		if pos.y < 0 or pos.y > title_height:
			return null
	for overlay: Control in _drag_overlays:
		overlay.mouse_filter = Control.MOUSE_FILTER_PASS

	var index: int = EffectParamUI.get_effect_index(active_clip, data.effect, data.is_visual)
	if index == -1:
		return null

	var drag_data: RequestEffectDrag = RequestEffectDrag.new()
	var preview: Label = Label.new()
	drag_data.is_visual = data.is_visual
	drag_data.effect_index = index
	drag_data.effect = data.effect
	preview.text = tr("Moving: %s") % tr(data.effect.nickname)
	set_drag_preview(preview)
	return drag_data


func _can_drop_effect(at_pos: Vector2, data: Variant, is_visual: bool, vbox: VBoxContainer) -> bool:
	var effect_drag: RequestEffectDrag = data as RequestEffectDrag
	if effect_drag == null or effect_drag.is_visual != is_visual:
		drop_indicator_vbox = null
		drop_indicator_pos = -1
		vbox.queue_redraw()
		return false

	var child_offset: int = 0 if is_visual else _get_audio_child_offset()
	var drop_index: int = child_offset
	for index: int in range(child_offset, vbox.get_child_count()):
		var child: Control = vbox.get_child(index) as Control
		if at_pos.y > child.position.y + (child.size.y / 2.0):
			drop_index = index + 1
	drop_indicator_pos = drop_index
	drop_indicator_vbox = vbox
	vbox.queue_redraw()
	return true


func _drop_effect(at_pos: Vector2, data: Variant, is_visual: bool, vbox: VBoxContainer) -> void:
	drop_indicator_pos = -1
	drop_indicator_vbox = null
	vbox.queue_redraw()

	var effect_drag: RequestEffectDrag = data as RequestEffectDrag
	if effect_drag and effect_drag.is_visual == is_visual:
		var child_offset: int = 0 if is_visual else _get_audio_child_offset()
		var old_index: int = effect_drag.effect_index
		var new_index: int = 0
		for index: int in range(child_offset, vbox.get_child_count()):
			var child: Control = vbox.get_child(index) as Control
			if at_pos.y > child.position.y + (child.size.y / 2.0):
				new_index = index - child_offset + 1
		if is_visual:
			var visual_indices: Array[int] = []
			for i: int in active_clip.effects.video.size():
				if active_clip.effects.video[i].id != "scene_effect_params":
					visual_indices.append(i)
			var old_slot: int = visual_indices.find(old_index)
			if old_slot == -1:
				return
			if new_index > old_slot:
				new_index -= 1
			new_index = visual_indices[clampi(new_index, 0, visual_indices.size() - 1)]
		elif new_index > old_index:
			new_index -= 1

		if old_index != new_index:
			Effects.move_effect(active_clip, old_index, new_index, is_visual)


func _draw_drop_indicator(vbox: VBoxContainer) -> void:
	if drop_indicator_vbox == vbox and drop_indicator_pos != -1:
		var pos: Vector2 = Vector2.ZERO
		if drop_indicator_pos < vbox.get_child_count():
			pos.y = (vbox.get_child(drop_indicator_pos) as Control).position.y
		elif vbox.get_child_count() > 0:
			var last_child: Control = vbox.get_child(vbox.get_child_count() - 1)
			pos.y = last_child.position.y + last_child.size.y

		var length: Vector2 = Vector2(vbox.size.x, pos.y)
		var color: Color = vbox.get_theme_color("drop_line_color", "EffectsPanel")
		vbox.draw_line(pos, length, color, 3.0)


func _on_file_updated(file: FileData) -> void:
	if active_file and file.id == active_file.id:
		_load_effects()


func _on_clip_deleted(clip_id: int) -> void:
	if active_clip and clip_id == active_clip.id:
		_on_clip_pressed(null)


func _set_active_clip(clip: ClipData, file: FileData) -> void:
	active_clip = clip
	active_file = file
	_param_ui.active_clip = clip
	_param_ui.active_file = file
	_transitions_ui.active_clip = clip
	_presets.active_clip = clip
	_presets.active_file = file


func _get_audio_child_offset() -> int:
	return 2 if active_file and active_file.audio_streams.size() > 1 else 0


func _on_clip_pressed(clip: ClipData) -> void:
	if not clip or not Clips.has(clip.id):
		for section: FoldableContainer in vbox_sections.get_children():
			section.visible = false
		_set_active_clip(null, null)
		_load_effects()
		return

	var temp_clip: ClipData = Clips.get_data(clip.id)
	if active_clip and temp_clip.id == active_clip.id:
		_update_ui_values()
		return

	_set_active_clip(temp_clip, Files.get_data(temp_clip.file))

	section_text.visible = active_clip.type == Type.TEXT
	section_color.visible = active_clip.type == Type.COLOR
	section_module.visible = active_clip.type == Type.SCENE
	section_visuals.visible = (active_clip.type & Type.GROUP_VISUAL) != 0
	section_audio.visible = (active_clip.type & Type.GROUP_AUDIO) != 0

	_load_effects()
	section_visuals.folded = not active_clip.effects.is_showing
	section_audio.folded = active_clip.effects.is_muted


func _on_effect_added(clip: ClipData, index: int, is_visual: bool) -> void:
	if not active_clip or not clip or clip.id != active_clip.id:
		return

	var effect_container: FoldableContainer
	var target_parent: Control
	var target_index: int = index

	if is_visual:
		var target_effect: Effect = clip.effects.video[index]
		if target_effect.id == "scene_effect_params":
			effect_container = _create_effect_ui(target_effect, true, true)
			target_parent = section_module
		else:
			effect_container = _create_effect_ui(target_effect, true, false)
			target_parent = _vbox_visuals

		target_index = 0
		for i: int in range(0, index):
			if (clip.effects.video[i].id == "scene_effect_params") == (target_effect.id == "scene_effect_params"):
				target_index += 1
	else:
		effect_container = _create_effect_ui(clip.effects.audio[index], false, false)
		target_parent = _vbox_audio
		target_index += _get_audio_child_offset()

	if not target_parent:
		effect_container.queue_free()
		return

	target_parent.add_child(effect_container)
	target_parent.move_child(effect_container, mini(target_index, target_parent.get_child_count() - 1))

	await get_tree().process_frame
	scroll.ensure_control_visible(effect_container)


func _on_effect_removed(clip: ClipData, index: int, is_visual: bool) -> void:
	if active_clip and clip and clip.id == active_clip.id:
		if is_visual:
			_load_effects()
			return

		var child_index: int = index + _get_audio_child_offset()
		if _vbox_audio and _vbox_audio.get_child_count() > child_index:
			var removed_effect: Node = _vbox_audio.get_child(child_index)
			_vbox_audio.remove_child(removed_effect)
			removed_effect.queue_free()


func _on_effect_moved(clip: ClipData, old_index: int, new_index: int, is_visual: bool) -> void:
	if active_clip and clip and clip.id == active_clip.id:
		if is_visual:
			_load_effects()
			return

		var offset: int = _get_audio_child_offset()
		var from_index: int = old_index + offset
		var to_index: int = new_index + offset
		if _vbox_audio and _vbox_audio.get_child_count() > from_index:
			_vbox_audio.move_child(_vbox_audio.get_child(from_index), mini(to_index, _vbox_audio.get_child_count() - 1))


func _load_effects() -> void:
	_drag_overlays.clear()
	for section: FoldableContainer in vbox_sections.get_children():
		for child: Node in section.get_children():
			section.remove_child(child)
			child.queue_free()

	_vbox_visuals = _create_effect_list_section(section_visuals, true)
	_vbox_audio = _create_effect_list_section(section_audio, false)

	if active_clip and active_file and active_file.audio_streams.size() > 1:
		_add_audio_stream_selector(_vbox_audio)

	_vbox_transitions = VBoxContainer.new()
	section_transitions.add_child(_vbox_transitions)

	if not active_clip or not Clips.has(active_clip.id):
		_update_ui_values()
		return

	var clip_effects: ClipEffects = active_clip.effects
	if section_text.visible and active_clip.type == Type.TEXT:
		section_text.add_child(_create_effect_ui(active_file.text_effect, true, true))

	if section_color.visible and active_clip.type == Type.COLOR and active_clip.effects.color_effect:
		section_color.add_child(_create_effect_ui(active_clip.effects.color_effect, true, true))

	for effect: Effect in clip_effects.video:
		if effect.id == "scene_effect_params":
			section_module.add_child(_create_effect_ui(effect, true, true))
		else:
			_vbox_visuals.add_child(_create_effect_ui(effect, true, false))

	for effect: Effect in clip_effects.audio:
		_vbox_audio.add_child(_create_effect_ui(effect, false, false))

	_transitions_ui.create_ui(_vbox_transitions)
	section_transitions.visible = (active_clip.type & (Type.GROUP_VISUAL | Type.GROUP_AUDIO)) != 0
	_update_ui_values()


func _create_effect_list_section(section: FoldableContainer, is_visual: bool) -> VBoxContainer:
	var margin: MarginContainer = MarginContainer.new()
	var vbox: VBoxContainer = VBoxContainer.new()
	var overlay: Control = Control.new()
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	overlay.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_drag_overlays.append(overlay)

	margin.add_child(vbox)
	margin.add_child(overlay)
	section.add_child(margin)

	overlay.set_drag_forwarding(
			Callable(),
			_can_drop_effect.bind(is_visual, vbox),
			_drop_effect.bind(is_visual, vbox))
	vbox.draw.connect(_draw_drop_indicator.bind(vbox))
	return vbox


func _add_audio_stream_selector(parent_vbox: VBoxContainer) -> void:
	var hbox: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = tr("Audio Track")
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var option_button: OptionButton = OptionButton.new()
	var current_index: int = active_clip.effects.audio_stream_index
	if current_index == -1:
		current_index = active_file.audio_streams[0]

	for i: int in active_file.audio_streams.size():
		option_button.add_item(tr("Track %d") % (i + 1), active_file.audio_streams[i])
		if active_file.audio_streams[i] == current_index:
			option_button.selected = i

	option_button.item_selected.connect(func(index: int) -> void:
			UndoManager.create_action(tr("Change audio track"))
			UndoManager.add_do(
					Clips._set_audio_stream.bind(
							active_clip.effects,
							option_button.get_item_id(index)))
			UndoManager.add_undo(
					Clips._set_audio_stream.bind(
							active_clip.effects,
							active_clip.effects.audio_stream_index))
			UndoManager.commit_action())

	hbox.add_child(label)
	hbox.add_child(option_button)
	parent_vbox.add_child(hbox)
	parent_vbox.add_child(HSeparator.new())


func _create_effect_ui(effect: Effect, is_visual: bool, is_file_effect: bool = false) -> FoldableContainer:
	var relative_frame_nr: int = clampi(
			EditorCore.frame_nr - active_clip.start, 0,
			maxi(0, active_clip.duration - 1))

	var container: FoldableContainer = FoldableContainer.new()
	if is_file_effect and effect.id == "text":
		container.title = tr("Text Properties")
	elif is_file_effect and effect.id == "color":
		container.title = tr("Color Properties")
	else:
		container.title = tr(effect.nickname)
	container.tooltip_text = tr(effect.tooltip) if not effect.tooltip.is_empty() else ""
	container.theme_type_variation = "EffectContainer"

	var default_transition: int = Settings.get_default_keyframe_type()
	var empty_keyframe_icon: String = Library.ICON_EFFECTS_KEYFRAME_EMPTY_SMOOTH if default_transition == 1 else Library.ICON_EFFECTS_KEYFRAME_EMPTY
	var button_keyframe_all: TextureButton = EffectParamUI.create_icon_button(
			empty_keyframe_icon, tr("Keyframe all parameters."), SIZE_EFFECT_HEADER_ICON)
	button_keyframe_all.name = "KeyframeAllButton"
	button_keyframe_all.pressed.connect(_param_ui.on_keyframe_all_pressed.bind(effect, is_visual))
	container.add_title_bar_control(button_keyframe_all)

	if not is_file_effect:
		var button_preset: TextureButton = EffectParamUI.create_icon_button(
				Library.ICON_EFFECT_SETTINGS, tr("Presets"), SIZE_EFFECT_HEADER_ICON)
		button_preset.pressed.connect(func() -> void:
				_presets.show_preset_popup(false, is_visual, effect, button_preset))
		container.add_title_bar_control(button_preset)

		if not OS.has_feature("lite"):
			var button_options: TextureButton = EffectParamUI.create_icon_button(
					Library.ICON_EDITOR_SETTINGS, tr("Effect options"), SIZE_EFFECT_HEADER_ICON)
			button_options.name = "EffectOptionsButton"
			button_options.pressed.connect(_open_effect_options_popup.bind(effect, is_visual, false, button_options))
			container.add_title_bar_control(button_options)

		var button_visible: TextureButton = EffectParamUI.create_icon_button(
				Library.ICON_VISIBLE if effect.is_enabled else Library.ICON_INVISIBLE, "", SIZE_EFFECT_HEADER_ICON)
		button_visible.name = "VisibleButton"
		button_visible.pressed.connect(_on_switch_enabled.bind(effect, is_visual))

		var button_delete: TextureButton = EffectParamUI.create_icon_button(
				Library.ICON_DELETE, tr("Delete effect"), SIZE_EFFECT_HEADER_ICON)
		button_delete.pressed.connect(_on_remove_effect.bind(effect, is_visual))

		container.add_title_bar_control(button_visible)
		container.add_title_bar_control(button_delete)
	else:
		if not OS.has_feature("lite") and effect.has_curve_params() and effect.display_default_keyframe_bar:
			var button_options: TextureButton = EffectParamUI.create_icon_button(
					Library.ICON_EDITOR_SETTINGS, tr("Effect options"), SIZE_EFFECT_HEADER_ICON)
			button_options.name = "EffectOptionsButton"
			button_options.pressed.connect(_open_effect_options_popup.bind(effect, is_visual, true, button_options))
			container.add_title_bar_control(button_options)

		var button_reset: TextureButton = EffectParamUI.create_icon_button(
				Library.ICON_REFRESH, tr("Reset to default."), SIZE_EFFECT_HEADER_ICON)
		if effect.id == "text":
			button_reset.pressed.connect(_on_reset_text_effect)
		elif effect.id == "color":
			button_reset.pressed.connect(_on_reset_color_effect)
		elif effect.id == "scene_effect_params":
			button_reset.pressed.connect(_on_reset_scene_effect)
		container.add_title_bar_control(button_reset)

	var content_vbox: VBoxContainer = VBoxContainer.new()
	container.add_child(content_vbox)
	container.mouse_filter = Control.MOUSE_FILTER_PASS

	if not is_file_effect:
		var data: DragDataEffect = DragDataEffect.new()
		data.effect = effect
		data.is_visual = is_visual
		data.container = container
		data.content = content_vbox
		container.set_drag_forwarding(
				_get_drag_data_effect.bind(data), Callable(), Callable())

	container.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton:
				var event_mouse: InputEventMouseButton = event as InputEventMouseButton
				var container_mouse_pos: Vector2 = container.get_local_mouse_position()
				if event_mouse.button_index == MOUSE_BUTTON_LEFT:
					if container_mouse_pos.y < 30: # Title bar.
						if event_mouse.pressed:
							Effects.effect_selected.emit(effect)
							container.folded = not container.folded
						else:
							container.folded = not container.folded
					elif event_mouse.is_pressed():
						Effects.effect_selected.emit(effect))

	var keyframes_found: bool = false
	if effect.custom_ui.is_empty():
		for param: EffectParam in effect.params:
			var param_hbox: HBoxContainer = create_effect_param_hbox(param, effect, is_visual)
			if param.keyframeable:
				keyframes_found = true
			content_vbox.add_child(param_hbox)
	else:
		for effect_ui: EffectUI in effect.custom_ui:
			if effect_ui == null:
				continue
			if effect_ui.param_id != "":
				var param: EffectParam = EffectParamUI.get_param_by_id(effect, effect_ui.param_id)
				if param == null:
					_error(tr("Effect param not found: %s") % effect_ui.param_id)
					continue
				var param_hbox: HBoxContainer = create_effect_param_hbox(
						param, effect, is_visual, effect_ui)
				if param.keyframeable:
					keyframes_found = true
				content_vbox.add_child(param_hbox)
			elif effect_ui.custom_ui:
				var custom_scene: Node = effect_ui.custom_ui.instantiate()
				if custom_scene.has_method("setup"):
					custom_scene.call("setup", effect, active_clip, is_visual)
				content_vbox.add_child(custom_scene)

	if keyframes_found and effect.display_default_keyframe_bar:
		var sep: HSeparator = HSeparator.new()
		sep.name = "KeyframeSeparator"
		content_vbox.add_child(sep)
		var should_use_curve: bool = _should_use_curve_editor(effect)
		content_vbox.set_meta("using_curve_editor", should_use_curve)
		if should_use_curve:
			content_vbox.add_child(_param_ui.create_keyframe_curve_editor(effect, is_visual))
		else:
			content_vbox.add_child(_param_ui.create_keyframe_track_row(effect, is_visual, relative_frame_nr))
	return container


func create_effect_param_hbox(param: EffectParam, effect: Effect, is_visual: bool, effect_ui: EffectUI = null) -> HBoxContainer:
	return _param_ui.create_effect_param_hbox(param, effect, is_visual, effect_ui)


func create_param_control(param: EffectParam, update_call: Callable, effect_ui: EffectUI = null) -> Control:
	return _param_ui.create_param_control(param, update_call, effect_ui)


func _on_reset_text_effect() -> void:
	var text_effect: Effect = active_file.text_effect
	var old_keyframes: Dictionary = Effect.duplicate_keyframes(text_effect.keyframes)

	UndoManager.create_action(tr("Reset text effect"))
	UndoManager.add_do(_reset_text_effect.bind(text_effect))
	UndoManager.add_undo(_restore_text_effect_keyframes.bind(text_effect, old_keyframes))
	UndoManager.commit_action()


func _reset_text_effect(text_effect: Effect) -> void:
	text_effect.keyframes.clear()
	text_effect.set_default_keyframe()
	Project.unsaved_changes = true
	Clips.updated.emit()
	Effects.effects_updated.emit()


func _restore_text_effect_keyframes(text_effect: Effect, old_keyframes: Dictionary) -> void:
	text_effect.keyframes = Effect.duplicate_keyframes(old_keyframes)
	text_effect._cache_dirty = true
	Project.unsaved_changes = true
	Clips.updated.emit()
	Effects.effects_updated.emit()


func _on_reset_color_effect() -> void:
	if active_clip and active_clip.effects.color_effect:
		Effects.reset_effect(active_clip, -2, true)


func _on_reset_scene_effect() -> void:
	if active_clip:
		for effect: Effect in active_clip.effects.video:
			if effect.id == "scene_effect_params":
				_on_reset_effect(effect, true)
				return


func _on_remove_effect(effect: Effect, is_visual: bool) -> void:
	Effects.remove_effect(active_clip, EffectParamUI.get_effect_index(active_clip, effect, is_visual), is_visual)


func _on_reset_effect(effect: Effect, is_visual: bool) -> void:
	Effects.reset_effect(active_clip, EffectParamUI.get_effect_index(active_clip, effect, is_visual), is_visual)


func _should_use_curve_editor(effect: Effect) -> bool:
	return not OS.has_feature("lite") and effect.use_curve_keyframes and effect.has_curve_params()


func _sync_effect_keyframe_ui(effect: Effect, content_vbox: VBoxContainer, is_visual: bool, frame_nr: int) -> void:
	if not effect.display_default_keyframe_bar or not content_vbox.has_meta("using_curve_editor"):
		return

	var wants_curve: bool = _should_use_curve_editor(effect)
	var has_curve_meta: bool = content_vbox.get_meta("using_curve_editor", false) as bool
	if wants_curve == has_curve_meta:
		return

	var existing_track: Node = content_vbox.get_node_or_null("TrackHBox")
	if existing_track:
		content_vbox.remove_child(existing_track)
		existing_track.queue_free()

	var existing_curve: Node = content_vbox.get_node_or_null("KeyframeCurveEditor")
	if existing_curve:
		content_vbox.remove_child(existing_curve)
		existing_curve.queue_free()

	content_vbox.set_meta("using_curve_editor", wants_curve)
	if wants_curve:
		content_vbox.add_child(_param_ui.create_keyframe_curve_editor(effect, is_visual))
	else:
		content_vbox.add_child(_param_ui.create_keyframe_track_row(effect, is_visual, frame_nr))


func _open_effect_options_popup(effect: Effect, is_visual: bool, is_file_effect: bool, anchor_button: Control) -> void:
	var popup: PopupMenu = PopupManager.create_menu()
	var can_use_curves: bool = effect.has_curve_params()
	if can_use_curves or not is_file_effect:
		popup.add_check_item(tr("Advanced keyframing"), EffectOptionAction.ADVANCED_KEYFRAMING)
		var advanced_index: int = popup.get_item_index(EffectOptionAction.ADVANCED_KEYFRAMING)
		popup.set_item_checked(advanced_index, effect.use_curve_keyframes and can_use_curves)
		popup.set_item_disabled(advanced_index, not can_use_curves)

	if not is_file_effect:
		var can_paste_effect: bool = Effects.copied_effect != null and Effects.copied_effect_is_visual == is_visual
		var can_paste_settings: bool = can_paste_effect and Effects.copied_effect.id == effect.id

		popup.add_separator()
		popup.add_item(tr("Copy effect"), EffectOptionAction.COPY_EFFECT)
		popup.add_item(tr("Paste effect"), EffectOptionAction.PASTE_EFFECT)
		popup.set_item_disabled(popup.get_item_index(EffectOptionAction.PASTE_EFFECT), not can_paste_effect)
		popup.add_item(tr("Paste settings"), EffectOptionAction.PASTE_SETTINGS)
		popup.set_item_disabled(popup.get_item_index(EffectOptionAction.PASTE_SETTINGS), not can_paste_settings)
		popup.add_item(tr("Duplicate effect"), EffectOptionAction.DUPLICATE_EFFECT)
		popup.add_separator()
		popup.add_icon_item(load(Library.ICON_REFRESH) as Texture2D, tr("Reset effect"), EffectOptionAction.RESET_EFFECT)

	popup.id_pressed.connect(func(option_id: int) -> void:
			if not active_clip or not Clips.has(active_clip.id):
				return
			var effect_index: int = EffectParamUI.get_effect_index(active_clip, effect, is_visual)
			if effect_index == -1:
				return
			match option_id:
				EffectOptionAction.ADVANCED_KEYFRAMING:
					Effects.toggle_curve_keyframes(active_clip, effect_index, is_visual)
				EffectOptionAction.COPY_EFFECT:
					Effects.copy_effect(effect, is_visual)
				EffectOptionAction.PASTE_EFFECT:
					Effects.paste_effect(active_clip, effect_index + 1, is_visual)
				EffectOptionAction.PASTE_SETTINGS:
					Effects.paste_effect_settings(active_clip, effect_index, is_visual)
				EffectOptionAction.DUPLICATE_EFFECT:
					Effects.duplicate_effect(active_clip, effect_index, is_visual)
				EffectOptionAction.RESET_EFFECT:
					_on_reset_effect(effect, is_visual)
			pass) # Godot complains too much -_-
	popup.content_scale_factor = Settings.data.display_scale
	get_tree().root.add_child(popup)
	popup.reset_size()
	if not popup.is_embedded():
		var button_screen_rect: Rect2 = anchor_button.get_screen_transform() * Rect2(Vector2.ZERO, anchor_button.size)
		popup.position = Vector2i(int(button_screen_rect.position.x), int(button_screen_rect.end.y))
	else:
		popup.position = Vector2i(anchor_button.global_position) + Vector2i(0, int(anchor_button.size.y))
	popup.popup()


func _update_ui_values() -> void:
	if not active_clip or not Clips.has(active_clip.id):
		_set_active_clip(null, active_file)
		return

	if clip_enable_visuals_button.button_pressed != active_clip.effects.is_showing:
		clip_enable_visuals_button.set_pressed_no_signal(active_clip.effects.is_showing)
		section_visuals.folded = not active_clip.effects.is_showing
	if clip_enable_audio_button.button_pressed != not active_clip.effects.is_muted:
		clip_enable_audio_button.set_pressed_no_signal(!active_clip.effects.is_muted)
		section_audio.folded = active_clip.effects.is_muted

	var frame_nr: int = clampi(EditorCore.frame_nr - active_clip.start, 0, maxi(0, active_clip.duration - 1))
	if section_text.visible and section_text.get_child_count() > 0:
		var ui_container: FoldableContainer = section_text.get_child(0) as FoldableContainer
		if ui_container and ui_container.get_child_count() > 0:
			_param_ui.update_ui_values_for_container(active_file.text_effect, ui_container.get_child(0) as VBoxContainer, frame_nr)

	if section_color.visible and section_color.get_child_count() > 0 and active_clip.effects.color_effect:
		var color_ui_container: FoldableContainer = section_color.get_child(0) as FoldableContainer
		if color_ui_container.get_child_count() > 0:
			var color_content_vbox: VBoxContainer = color_ui_container.get_child(0) as VBoxContainer
			_sync_effect_keyframe_ui(active_clip.effects.color_effect, color_content_vbox, true, frame_nr)
			_param_ui.update_ui_values_for_container(
					active_clip.effects.color_effect,
					color_content_vbox,
					frame_nr)

	for i: int in active_clip.effects.video.size():
		_update_ui_values_effect(active_clip.effects.video, i, frame_nr)
	for i: int in active_clip.effects.audio.size():
		_update_ui_values_effect(active_clip.effects.audio, i, frame_nr)

	if section_transitions.visible and _vbox_transitions:
		_transitions_ui.update_ui_values(_vbox_transitions)


func _update_ui_values_effect(effects: Array, index: int, frame_nr: int) -> void:
	var effect: Effect = effects[index] as Effect
	var container: Control = _vbox_audio
	var child_offset: int = _get_audio_child_offset()
	if effects == active_clip.effects.video:
		if effect.id == "scene_effect_params":
			container = section_module
			child_offset = -index
		else:
			container = _vbox_visuals
			child_offset = 0
			for i: int in range(0, index):
				if (effects[i] as Effect).id == "scene_effect_params":
					child_offset -= 1

	var child_index: int = index + child_offset
	if not container or child_index < 0 or container.get_child_count() <= child_index:
		return

	var effect_container: FoldableContainer = container.get_child(child_index) as FoldableContainer
	var content_vbox: VBoxContainer = effect_container.get_child(0) as VBoxContainer
	if not effect.is_enabled:
		effect_container.folded = true

	var visible_button: TextureButton = effect_container.find_child("VisibleButton", true, false) as TextureButton
	visible_button.texture_normal = load(Library.ICON_VISIBLE if effect.is_enabled else Library.ICON_INVISIBLE) as Texture2D

	_sync_effect_keyframe_ui(effect, content_vbox, effects == active_clip.effects.video, frame_nr)
	_param_ui.update_ui_values_for_container(effect, content_vbox, frame_nr)


func _on_switch_enabled(effect: Effect, is_visual: bool) -> void:
	var index: int = EffectParamUI.get_effect_index(active_clip, effect, is_visual)
	Effects.switch_enabled(active_clip, index, is_visual)

	var container: Control = _vbox_audio
	var child_index: int = index + _get_audio_child_offset()
	if is_visual:
		if effect.id == "scene_effect_params":
			container = section_module
			child_index = 0
		else:
			container = _vbox_visuals
			child_index = index
			for i: int in range(0, index):
				if active_clip.effects.video[i].id == "scene_effect_params":
					child_index -= 1
	if not container or child_index < 0 or container.get_child_count() <= child_index:
		return

	var effect_container: FoldableContainer = container.get_child(child_index) as FoldableContainer
	var visible_button: TextureButton = effect_container.find_child("VisibleButton", true, false) as TextureButton
	var is_enabled: bool = active_clip.effects.video[index].is_enabled if is_visual else active_clip.effects.audio[index].is_enabled
	effect_container.folded = not is_enabled
	if visible_button:
		visible_button.texture_normal = load(Library.ICON_INVISIBLE if effect_container.folded else Library.ICON_VISIBLE) as Texture2D


## Type: 0 = All, 1 = Visuals, 2 = Audio
func _get_add_effects_button(type: int) -> TextureButton:
	var texture_button: TextureButton = EffectParamUI.create_icon_button(
			Library.ICON_ADD, tr("Add effects."), SIZE_EFFECT_HEADER_ICON)
	texture_button.pressed.connect(_open_add_effects_popup.bind(type, true))
	return texture_button


## Type: 0 = All, 1 = Visuals, 2 = Audio.
## From_add_button is to avoid adding effects to all clips when using Ctrl+A.
func _open_add_effects_popup(type: int, from_add_button: bool) -> void:
	if active_clip:
		var popup: Control = PopupManager.get_popup(PopupManager.ADD_EFFECTS)
		var pass_clips: Array[ClipData] = []
		if from_add_button:
			pass_clips.append(active_clip)
		else:
			pass_clips.assign(Clips.active_clips)
		popup.call("load_effects", type, pass_clips)


func _on_visuals_enable_button_toggled(toggled_on: bool) -> void:
	if active_clip and active_clip.effects.is_showing != toggled_on:
		Clips.toggle_clip_visible(active_clip, toggled_on)
	section_visuals.folded = not toggled_on


func _on_audio_enable_button_toggled(toggled_on: bool) -> void:
	if active_clip and active_clip.effects.is_muted == toggled_on:
		Clips.toggle_clip_mute(active_clip, !toggled_on)
	section_audio.folded = not toggled_on


func _toggle_section(target: FoldableContainer) -> void:
	if not Input.is_key_pressed(KEY_SHIFT):
		section_text.folded = target != null
		section_color.folded = target != null
		section_module.folded = target != null
		section_transitions.folded = section_transitions != target
		section_visuals.folded = section_visuals != target
		section_audio.folded = section_audio != target
	elif target:
		target.folded = not target.folded
	else:
		section_text.folded = not section_text.folded
		section_color.folded = not section_color.folded
		section_module.folded = not section_module.folded


func _on_special_pressed() -> void:
	_toggle_section(null)


func _on_transitions_pressed() -> void:
	_toggle_section(section_transitions)


func _on_visuals_pressed() -> void:
	_toggle_section(section_visuals)


func _on_audio_pressed() -> void:
	_toggle_section(section_audio)


func _on_fold_all_pressed() -> void:
	if not Input.is_key_pressed(KEY_SHIFT):
		return _fold_all(true)

	for section: FoldableContainer in vbox_sections.get_children():
		if not section.folded:
			return _fold_all(true)
	return _fold_all(false)


func _fold_all(value: bool) -> void:
	for section: FoldableContainer in vbox_sections.get_children():
		section.folded = value



class DragDataEffect:
	var effect: Effect
	var is_visual: bool
	var container: FoldableContainer = null
	var content: Control = null


#--- Print logic ---

func _debug(...args: Array) -> void: print_rich(Format.DEBUG % [self, " ".join(args)])
func _error(...args: Array) -> void: push_error(Format.ERROR % [self, " ".join(args)])
