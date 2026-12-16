extends Control
## The Settings hub's CONTROLS tab (checkpoint 6, C6-S2, #95; the owner's mockup 01-Controls):
## the TRY IT HERE preview over STICK SIZE and BOMB SIZE (S / M / L), OPACITY (20-100%), and
## RESET CONTROLS. Each change is saved at once (SaveStore `stick_size`, `bomb_size`,
## `control_opacity`) and applied to the gameplay screen's controls (TouchControls) and the
## preview; the opacity is saved when the slider is let go. Laid out in the hub's design units.

const HubWidgets = preload("res://scripts/ui/hub_widgets.gd")
const TouchControls = preload("res://scripts/ui/touch_controls.gd")
const ControlsPreview = preload("res://scripts/ui/controls_preview.gd")

const SIZES: Array[StringName] = [&"s", &"m", &"l"]
const SIZE_CAPTIONS: Array[String] = ["S", "M", "L"]
const OPACITY_MIN := 20
const PREVIEW_ASPECT := 2.7
const ROW_H := 66.0
const ROW_GAP := 16.0

var store: RefCounted
var preview: ControlsPreview
var stick_size: HubWidgets.Segmented
var bomb_size: HubWidgets.Segmented
var opacity: HubWidgets.LevelSlider
var reset_button: BaseButton
var _rows: Array[Rect2] = []


func _init(save_store: RefCounted, session: RefCounted) -> void:
	store = save_store
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview = ControlsPreview.new(int(session.robot), int(session.body), int(session.hat))
	add_child(preview)
	stick_size = HubWidgets.Segmented.new(SIZES, SIZE_CAPTIONS, store.stick_size)
	stick_size.name = "StickSize"
	stick_size.changed.connect(func(value: StringName) -> void:
		store.stick_size = value
		_apply(true))
	add_child(stick_size)
	bomb_size = HubWidgets.Segmented.new(SIZES, SIZE_CAPTIONS, store.bomb_size)
	bomb_size.name = "BombSize"
	bomb_size.changed.connect(func(value: StringName) -> void:
		store.bomb_size = value
		_apply(true))
	add_child(bomb_size)
	opacity = HubWidgets.LevelSlider.new(OPACITY_MIN, 100, int(store.control_opacity))
	opacity.name = "Opacity"
	opacity.changed.connect(func(value: int) -> void:
		store.control_opacity = value
		_apply(false))
	opacity.released.connect(func(_value: int) -> void: store.save_file())
	add_child(opacity)
	reset_button = HubWidgets.ResetPill.new("RESET CONTROLS")
	reset_button.name = "ResetControls"
	reset_button.pressed.connect(reset_controls)
	add_child(reset_button)


## Back to S/M/L = M, 100%: the gameplay screen's controls as the owner picked them.
func reset_controls() -> void:
	store.reset_controls()
	stick_size.set_value(store.stick_size)
	bomb_size.set_value(store.bomb_size)
	opacity.set_value(int(store.control_opacity))
	_apply(true)


func _apply(save: bool) -> void:
	TouchControls.apply_settings(store.stick_size, store.bomb_size, int(store.control_opacity))
	preview.refresh()
	if save: store.save_file()


func layout(area: Vector2) -> void:
	size = area
	var h := minf(area.x / PREVIEW_ASPECT, area.y - 3.0 * (ROW_H + ROW_GAP) - 90.0)
	preview.position = Vector2.ZERO
	preview.size = Vector2(area.x, h)
	_rows.clear()
	var y := h + ROW_GAP * 1.5
	for i in 3:
		_rows.append(Rect2(Vector2(6, y), Vector2(area.x - 12, ROW_H)))
		y += ROW_H + ROW_GAP
	var control_w := minf(480.0, area.x * 0.52)
	for i in 2:
		var row := _rows[i]
		var part: Control = [stick_size, bomb_size][i]
		part.size = Vector2(control_w, ROW_H - 16)
		part.position = Vector2(row.end.x - control_w - 40, row.position.y + 8)
	var slider_w := minf(620.0, area.x * 0.66)
	opacity.size = Vector2(slider_w, ROW_H - 12)
	opacity.position = Vector2(_rows[2].end.x - slider_w - 24, _rows[2].position.y + 6)
	reset_button.size = Vector2(380, 56)
	reset_button.position = Vector2((area.x - reset_button.size.x) * 0.5, minf(y + 4, area.y - reset_button.size.y))
	queue_redraw()


func _draw() -> void:
	var labels := ["STICK SIZE", "BOMB SIZE", "OPACITY"]
	for i in _rows.size():
		HubWidgets.draw_row(self, _rows[i], labels[i])
