extends Node
## Dev playground plugin: the original's captured frame next to, over or against the stage.
##
## Local reference captures (original art, never committed) live at
## `<repo>/.scratch/compare/<case>/reference/<capture>.png`, 700x510, and exist only on the
## machine that recorded them. A capture matches the stage only at the frame the runner
## reached when the case was loaded to it, so the status compares both frames.
##
## Modes (the slider's meaning follows the mode):
##   Off; Ghost: the reference over the stage at the slider's opacity;
##   Difference: |reference − stage| × gain; a channel off by more than 0.25 is magenta. With
##   "Allow 1 px shift" (on by default) each reference pixel is compared with the closest of the
##   stage's 3×3 neighbours, so antialiasing and sub-pixel offsets drop out and what stays
##   is a real difference (a missing, moved or recoloured shape);
##   Flicker: the reference and the stage alternate every FLICKER_SECONDS;
##   Split: the reference left of the slider's line, the stage right of it;
##   Side by side: the reference in a separate 700x510 window titled with the case and capture.

const STAGE_SIZE := Vector2i(700, 510)
const MODES := ["Off", "Ghost", "Difference", "Flicker", "Split", "Side by side"]
enum { OFF, GHOST, DIFFERENCE, FLICKER, SPLIT, SIDE }
const DEFAULT_OPACITY := 0.5
const FLICKER_SECONDS := 0.35
## Slider label, range and starting value per mode (Off and Side by side hide it).
const SLIDERS := {GHOST: ["Opacity", 0.0, 1.0, DEFAULT_OPACITY], DIFFERENCE: ["Gain", 1.0, 8.0, 3.0],
	FLICKER: ["Interval", 0.1, 1.0, FLICKER_SECONDS], SPLIT: ["Split", 0.0, 1.0, 0.5]}

const SHADER := """
shader_type canvas_item;
uniform sampler2D stage_tex : filter_nearest;
uniform int mode = 0;
uniform float gain = 3.0;
uniform float threshold = 0.25;
uniform float split = 0.5;
uniform bool allow_shift = true;
void fragment() {
	vec4 reference = texture(TEXTURE, UV);
	vec4 stage = texture(stage_tex, UV);
	if (mode == 0) {
		vec3 delta = abs(reference.rgb - stage.rgb);
		if (allow_shift) {
			float best = max(delta.r, max(delta.g, delta.b));
			for (int dx = -1; dx <= 1; dx++) {
				for (int dy = -1; dy <= 1; dy++) {
					vec3 near = abs(reference.rgb - texture(stage_tex, UV + vec2(float(dx), float(dy)) * TEXTURE_PIXEL_SIZE).rgb);
					float strongest = max(near.r, max(near.g, near.b));
					if (strongest < best) {
						best = strongest;
						delta = near;
					}
				}
			}
		}
		float strongest = max(delta.r, max(delta.g, delta.b));
		COLOR = strongest > threshold ? vec4(1.0, 0.0, 1.0, 1.0) * clamp(strongest * gain, 0.35, 1.0)
			: vec4(delta * gain, 1.0);
		COLOR.a = 1.0;
	} else {
		float line = abs(UV.x - split) * 700.0;
		if (line < 1.0) {
			COLOR = vec4(1.0, 0.85, 0.1, 1.0);
		} else {
			COLOR = UV.x < split ? reference : vec4(0.0);
		}
	}
}
"""

var _playground = null
var _mode_option: OptionButton
var _slider_label: Label
## Difference only: compare each pixel with the closest of the stage's 3×3 neighbours.
var shift_box: CheckBox
var _opacity: HSlider
var _status: Label
var _ghost: TextureRect = null
var _material: ShaderMaterial = null
var _window: Window = null
var _window_texture: TextureRect = null
var _texture: ImageTexture = null
var _values: Dictionary = {}
var _flicker_clock := 0.0
## The runner frame the loaded capture was taken at; -1 without a capture.
var reference_frame := -1
var _reference_label := ""


func setup(playground) -> void:
	name = "ReferencePeek"
	_playground = playground
	for mode in SLIDERS:
		_values[mode] = float(SLIDERS[mode][3])
	var box: VBoxContainer = playground.add_section("Reference", true) if playground.has_method("add_section") \
		else playground.plugin_box

	_mode_option = OptionButton.new()
	for mode in MODES:
		_mode_option.add_item(mode)
	_mode_option.item_selected.connect(_on_mode_selected)
	box.add_child(_mode_option)

	var slider_row := HBoxContainer.new()
	box.add_child(slider_row)
	_slider_label = Label.new()
	_slider_label.custom_minimum_size = Vector2(64, 0)
	slider_row.add_child(_slider_label)
	_opacity = HSlider.new()
	_opacity.min_value = 0.0
	_opacity.max_value = 1.0
	_opacity.step = 0.01
	_opacity.value = DEFAULT_OPACITY
	_opacity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opacity.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_opacity.value_changed.connect(_on_opacity_changed)
	slider_row.add_child(_opacity)

	shift_box = CheckBox.new()
	shift_box.text = "Allow 1 px shift"
	shift_box.button_pressed = true
	shift_box.tooltip_text = "Ignore antialiasing and sub-pixel offsets: compare with the closest neighbour"
	shift_box.toggled.connect(func(on: bool) -> void:
		if _material != null:
			_material.set_shader_parameter("allow_shift", on))
	box.add_child(shift_box)

	_status = Label.new()
	_status.text = "no local reference (record on the SWF machine)"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.add_theme_color_override("font_color", Color(0.62, 0.65, 0.7))
	box.add_child(_status)

	playground.case_loaded.connect(_on_case_loaded)
	playground.stepped.connect(_on_stepped)
	_sync_slider()
	set_process(false)


func _process(delta: float) -> void:
	if _mode_option.selected != FLICKER or _ghost == null or not is_instance_valid(_ghost):
		set_process(false)
		return
	_flicker_clock -= delta
	if _flicker_clock <= 0.0:
		_flicker_clock = float(_values[FLICKER])
		_ghost.visible = not _ghost.visible


## Load a reference PNG into the plugin's texture. False when the file is missing, unreadable or
## not the 700x510 local capture size (a failed load keeps the current reference).
func load_reference(path: String) -> bool:
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	var image := Image.new()
	if image.load(path) != OK:
		return false
	if image.get_width() != STAGE_SIZE.x or image.get_height() != STAGE_SIZE.y:
		return false
	var texture := ImageTexture.create_from_image(image)
	if texture == null:
		return false
	_texture = texture
	_apply_mode()
	_refresh_status()
	return true


## Select a mode by index (MODES), as the OptionButton does.
func set_mode(index: int) -> void:
	_mode_option.select(clampi(index, 0, MODES.size() - 1))
	_sync_slider()
	_apply_mode()


func _on_case_loaded(case_name: String, capture_name: String) -> void:
	_clear_reference()
	# Free play has no original frame to show.
	_mode_option.disabled = case_name.is_empty()
	if case_name.is_empty() and _mode_option.selected != OFF:
		set_mode(OFF)
	if capture_name.is_empty():
		_refresh_status()
		return
	var path := ProjectSettings.globalize_path("res://").path_join(".scratch/compare") \
		.path_join(case_name).path_join("reference").path_join(capture_name + ".png")
	_reference_label = "%s/%s" % [case_name, capture_name]
	reference_frame = int(_playground.runner.frame) if _playground.runner != null else -1
	if not load_reference(path):
		_apply_mode()
	_refresh_status()


func _on_stepped(_frame: int) -> void:
	_refresh_status()


func _on_mode_selected(index: int) -> void:
	set_mode(index)


func _on_opacity_changed(value: float) -> void:
	var mode: int = _mode_option.selected
	if SLIDERS.has(mode):
		_values[mode] = value
	if _ghost == null or not is_instance_valid(_ghost):
		return
	if mode == GHOST:
		_ghost.modulate.a = value
	elif mode == DIFFERENCE and _material != null:
		_material.set_shader_parameter("gain", value)
	elif mode == SPLIT and _material != null:
		_material.set_shader_parameter("split", value)


func _sync_slider() -> void:
	var mode: int = _mode_option.selected
	var on := SLIDERS.has(mode)
	shift_box.visible = mode == DIFFERENCE
	_slider_label.get_parent().visible = on
	if not on:
		return
	var spec: Array = SLIDERS[mode]
	_slider_label.text = String(spec[0])
	_opacity.set_block_signals(true)
	_opacity.min_value = float(spec[1])
	_opacity.max_value = float(spec[2])
	_opacity.value = float(_values[mode])
	_opacity.set_block_signals(false)
	_opacity.tooltip_text = String(spec[0])


func _apply_mode() -> void:
	var mode: int = _mode_option.selected
	var overlaid := mode in [GHOST, DIFFERENCE, FLICKER, SPLIT]
	if overlaid and _texture != null:
		var ghost := _ensure_ghost()
		ghost.texture = _texture
		ghost.visible = true
		ghost.modulate.a = 1.0
		ghost.material = null
		match mode:
			GHOST:
				ghost.modulate.a = float(_values[GHOST])
			DIFFERENCE, SPLIT:
				var material := _ensure_material()
				material.set_shader_parameter("mode", 0 if mode == DIFFERENCE else 1)
				material.set_shader_parameter("gain", float(_values[DIFFERENCE]))
				material.set_shader_parameter("split", float(_values[SPLIT]))
				material.set_shader_parameter("allow_shift", shift_box.button_pressed)
				material.set_shader_parameter("stage_tex", _playground.viewport.get_texture())
				ghost.material = material
			FLICKER:
				_flicker_clock = float(_values[FLICKER])
				set_process(true)
	elif _ghost != null and is_instance_valid(_ghost):
		_ghost.visible = false
	if mode == SIDE and _texture != null:
		_show_window()
	else:
		_hide_window()


func _ensure_material() -> ShaderMaterial:
	if _material == null:
		var shader := Shader.new()
		shader.code = SHADER
		_material = ShaderMaterial.new()
		_material.shader = shader
	return _material


func _ensure_ghost() -> TextureRect:
	if _ghost == null or not is_instance_valid(_ghost):
		_ghost = TextureRect.new()
		_ghost.name = "ReferenceGhost"
		_ghost.position = Vector2.ZERO
		_ghost.size = Vector2(STAGE_SIZE)
		_ghost.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_ghost.visible = false
		_playground.overlay.add_child(_ghost)
		# Below the other overlays (grid, inspector marker, diff boxes).
		_playground.overlay.move_child(_ghost, 0)
	return _ghost


func _show_window() -> void:
	if _window == null or not is_instance_valid(_window):
		_window = Window.new()
		_window.size = STAGE_SIZE
		_window.visible = false
		_window.close_requested.connect(func() -> void: set_mode(OFF))
		add_child(_window)
		_window_texture = TextureRect.new()
		_window_texture.name = "ReferenceTexture"
		_window_texture.position = Vector2.ZERO
		_window_texture.size = Vector2(STAGE_SIZE)
		_window_texture.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_window.add_child(_window_texture)
	_window.title = "Reference %s" % _reference_label
	_window_texture.texture = _texture
	_window.show()


func _hide_window() -> void:
	if _window != null and is_instance_valid(_window):
		_window.hide()


func _clear_reference() -> void:
	_texture = null
	reference_frame = -1
	_reference_label = ""
	if _ghost != null and is_instance_valid(_ghost):
		_ghost.texture = null
		_ghost.visible = false
	if _window != null and is_instance_valid(_window):
		_window.hide()
		_window.queue_free()
		_window = null
		_window_texture = null


func _refresh_status() -> void:
	if _playground.get("mode") == "free":
		_status.text = "Nothing to compare in free play: the original's frame belongs to a case's load point. Load one in the Compare tab."
		return
	if _texture == null:
		_status.text = "no local reference (record on the SWF machine)"
		return
	var stage: int = int(_playground.runner.frame) if _playground.runner != null else -1
	var text := "reference = frame %d, stage = frame %d" % [reference_frame, stage]
	if reference_frame >= 0 and stage == reference_frame:
		text += " (matches)"
	_status.text = text
