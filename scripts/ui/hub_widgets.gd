extends RefCounted
## The Settings hub's setting rows and controls (checkpoint 6, C6-S2/S3, #95), in the owner's
## approved mockups' style (ProjectStar-Settings: 01-Controls, 02-Sound-and-Display): a row is a
## mint strip with an orange label, holding a segmented choice (cyan, the picked part orange), a
## slider (cyan fill, orange knob, a percent), or an ON/OFF toggle. New art, drawn here;
## placeholders until the owner accepts them. Every widget lays out in the hub's design units
## and takes a press or drag from a mouse or a finger (a Control gets both).

const HubDraw = preload("res://scripts/ui/hub_draw.gd")
const UiKit = preload("res://scripts/ui_kit.gd")
const Audio = preload("res://scripts/original_audio.gd")

const ROW_LINE := Color("ffffff")
const ROW_FILL := Color("bcffff")
const LABEL := Color("064674")
const TRACK := Color("4494ba")


## Input shared by the widgets: with the project's touch/mouse emulation on, one finger also
## arrives as an emulated mouse press (and one mouse press as an emulated touch). A widget takes
## the real event only, so a tap acts once (review of 881f49b..19cbe56, #95: VIBRATION flipped
## off and back on from one tap).
class HubWidgetsInput:
	static func emulated(event: InputEvent) -> bool:
		return event.device == InputEvent.DEVICE_ID_EMULATION


## A setting row's strip: label at the left, its control placed by the caller.
static func draw_row(ci: CanvasItem, rect: Rect2, label: String, size := HubDraw.ROW_FONT) -> void:
	HubDraw.fill(ci, rect.grow(3.0), rect.size.y * 0.5 + 3.0, ROW_LINE)
	HubDraw.fill(ci, rect, rect.size.y * 0.5, ROW_FILL, Color("8deff6"))
	HubDraw.text_left(ci, rect.position + Vector2(42, rect.size.y * 0.5), label, size, HubDraw.LABEL_ORANGE, Color.WHITE, 8)


## A choice among a few short options (S / M / L, LOW / MID / HIGH). `changed(value)` on a pick.
class Segmented extends Control:
	signal changed(value: StringName)
	## Largest caption on an option picker, in page units (the S/M/L size on the Controls tab).
	const OPTION_FONT := HubDraw.TAB_FONT
	var values: Array[StringName] = []
	var captions: Array[String] = []
	var value: StringName
	## White captions on every part (the Guide's sub-tabs), else dark on the unpicked parts.
	var light := false

	func _init(option_values: Array[StringName], option_captions: Array[String], picked: StringName) -> void:
		values = option_values
		captions = option_captions
		value = picked
		mouse_filter = Control.MOUSE_FILTER_STOP
		focus_mode = Control.FOCUS_NONE

	func set_value(picked: StringName) -> void:
		if picked == value: return
		value = picked
		queue_redraw()

	## The pick under a point in this control's own units, or &"" outside every part.
	func value_at(at: Vector2) -> StringName:
		if not Rect2(Vector2.ZERO, size).has_point(at) or values.is_empty(): return &""
		return values[clampi(int(at.x / (size.x / values.size())), 0, values.size() - 1)]

	func part_rect(index: int) -> Rect2:
		var w := size.x / values.size()
		return Rect2(Vector2(index * w, 0), Vector2(w, size.y))

	func _gui_input(event: InputEvent) -> void:
		if HubWidgetsInput.emulated(event): return
		var at = null
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed: at = event.position
		elif event is InputEventScreenTouch and event.pressed: at = event.position
		if at == null: return
		var picked := value_at(at)
		accept_event()
		if picked == &"" or picked == value: return
		if Audio.current != null: Audio.current.menu_press()
		value = picked
		queue_redraw()
		changed.emit(picked)

	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		HubDraw.pill(self, rect, size.y * 0.5, HubDraw.CYAN_TOP, HubDraw.CYAN_BOTTOM, HubDraw.CYAN_EDGE)
		for i in range(1, values.size()):
			var x := part_rect(i).position.x
			draw_line(Vector2(x, size.y * 0.18), Vector2(x, size.y * 0.82), Color.WHITE, 3, true)
		var picked := values.find(value)
		if picked >= 0:
			var part := part_rect(picked).grow(-4.0)
			HubDraw.orange_pill(self, part, part.size.y * 0.5)
		# Option pickers share one caption size (STICK SIZE's S/M/L and QUALITY's LOW/MID/HIGH);
		# the Guide's light tab strip keeps its larger tab captions.
		var font := mini(int(size.y * 0.66), OPTION_FONT)
		if light:
			font = HubDraw.ROW_FONT
			var available := size.x / values.size() - 28
			for caption in captions:
				var width := HubDraw.text_width(caption, font)
				if width > available: font = maxi(1, floori(font * available / width))
		for i in values.size():
			var white := light or i == picked
			HubDraw.text(self, part_rect(i).get_center(), captions[i], font, Color.WHITE if white else LABEL,
				HubDraw.TYPE_ORANGE if i == picked else HubDraw.MARINE, 4 if white else 0)


## A 0-100 style level with its percent at the right. `changed(value)` while dragged,
## `released(value)` once the finger or button lets go.
class LevelSlider extends Control:
	signal changed(value: int)
	signal released(value: int)
	var low := 0
	var high := 100
	var value := 100
	var _dragging := -2  # -2: none; -1: the mouse; else the finger's index

	func _init(min_value: int, max_value: int, current: int) -> void:
		low = min_value
		high = max_value
		value = clampi(current, low, high)
		mouse_filter = Control.MOUSE_FILTER_STOP
		focus_mode = Control.FOCUS_NONE

	func set_value(level: int) -> void:
		level = clampi(level, low, high)
		if level == value: return
		value = level
		queue_redraw()

	## The track runs from the knob's centre at `low` to its centre at `high`, leaving room for
	## the percent at the right.
	func track() -> Rect2:
		var r := size.y * 0.5
		var label_w := size.y * 2.0
		return Rect2(Vector2(r, size.y * 0.32), Vector2(maxf(1.0, size.x - label_w - 2.0 * r), size.y * 0.36))

	func knob_at() -> Vector2:
		var t := track()
		var share := float(value - low) / maxf(1.0, float(high - low))
		return Vector2(t.position.x + t.size.x * share, size.y * 0.5)

	func value_at(x: float) -> int:
		var t := track()
		return clampi(low + roundi((x - t.position.x) / t.size.x * (high - low)), low, high)

	func _gui_input(event: InputEvent) -> void:
		if HubWidgetsInput.emulated(event): return
		var at = null
		var finger := -2
		var ended := false
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			finger = -1
			if event.pressed: at = event.position
			else: ended = true
		elif event is InputEventMouseMotion and _dragging == -1:
			finger = -1
			at = event.position
		elif event is InputEventScreenTouch:
			finger = event.index
			if event.pressed: at = event.position
			else: ended = true
		elif event is InputEventScreenDrag and _dragging == event.index:
			finger = event.index
			at = event.position
		if ended:
			if _dragging == finger:
				_dragging = -2
				released.emit(value)
				accept_event()
			return
		if at == null: return
		if _dragging == -2:
			if not Rect2(Vector2.ZERO, size).has_point(at): return
			_dragging = finger
			if Audio.current != null: Audio.current.menu_press()
		elif _dragging != finger:
			return
		accept_event()
		var level := value_at(at.x)
		if level != value:
			value = level
			queue_redraw()
			changed.emit(level)

	func _draw() -> void:
		var t := track()
		HubDraw.fill(self, t.grow(3.0), t.size.y * 0.5 + 3.0, HubDraw.MARINE)
		HubDraw.fill(self, t, t.size.y * 0.5, TRACK, Color("e5feff"))
		var k := knob_at()
		var filled := Rect2(t.position, Vector2(maxf(t.size.y, k.x - t.position.x), t.size.y))
		HubDraw.fill(self, filled, t.size.y * 0.5, HubDraw.CYAN_TOP, HubDraw.CYAN_BOTTOM)
		var r := size.y * 0.42
		draw_circle(k + Vector2(0, 3), r, Color(0, 0, 0, 0.2), true, -1.0, true)
		draw_circle(k, r, HubDraw.ORANGE_EDGE, true, -1.0, true)
		HubDraw.fill(self, Rect2(k - Vector2(r - 4, r - 4), Vector2(2 * r - 8, 2 * r - 8)), r - 4, HubDraw.ORANGE_TOP, HubDraw.ORANGE_BOTTOM)
		draw_circle(k + Vector2(-r * 0.3, -r * 0.35), r * 0.22, Color(1, 1, 1, 0.6), true, -1.0, true)
		HubDraw.text(self, Vector2(size.x - size.y * 0.95, size.y * 0.5), "%d%%" % value, int(size.y * 0.55), LABEL,
			Color(0, 0, 0, 0), 0)


## An ON/OFF switch: an orange pill with its knob at the right when on, grey with the knob at
## the left when off. `toggled_to(on)` on a press.
class Toggle extends Control:
	signal toggled_to(on: bool)
	var on := true

	func _init(state: bool) -> void:
		on = state
		mouse_filter = Control.MOUSE_FILTER_STOP
		focus_mode = Control.FOCUS_NONE

	func set_on(state: bool) -> void:
		if state == on: return
		on = state
		queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if HubWidgetsInput.emulated(event): return
		var pressed: bool = (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed) \
			or (event is InputEventScreenTouch and event.pressed)
		if not pressed: return
		accept_event()
		if Audio.current != null: Audio.current.menu_press()
		on = not on
		queue_redraw()
		toggled_to.emit(on)

	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		# Green when on, as the mockup's VIBRATION switch.
		if on: HubDraw.pill(self, rect, size.y * 0.5, Color("8ff06a"), Color("2fb53a"), Color("1d7d25"))
		else: HubDraw.pill(self, rect, size.y * 0.5, Color("e6e1da"), Color("b9b2a8"), Color("8f877c"))
		var r := size.y * 0.5 - 7.0
		var c := Vector2(size.x - size.y * 0.5 if on else size.y * 0.5, size.y * 0.5)
		draw_circle(c + Vector2(0, 2), r, Color(0, 0, 0, 0.2), true, -1.0, true)
		draw_circle(c, r, Color.WHITE, true, -1.0, true)
		var label_x := (size.x - size.y) * 0.5 if on else size.x - (size.x - size.y) * 0.5
		HubDraw.text(self, Vector2(label_x, size.y * 0.5), "ON" if on else "OFF", int(size.y * 0.46),
			Color.WHITE if on else LABEL, HubDraw.INK if on else Color(0, 0, 0, 0), -1 if on else 0)


## The small orange pill under the rows (RESET CONTROLS / RESET DEFAULTS), its circular-arrow icon left.
class ResetPill extends BaseButton:
	var caption := ""

	func _init(text: String) -> void:
		caption = text
		focus_mode = Control.FOCUS_NONE
		mouse_filter = Control.MOUSE_FILTER_STOP
		button_down.connect(queue_redraw)
		button_up.connect(queue_redraw)
		UiKit.menu_sounds(self)

	func _draw() -> void:
		var down := get_draw_mode() in [DRAW_PRESSED, DRAW_HOVER_PRESSED]
		var rect := Rect2(Vector2(0, 3 if down else 0), size)
		HubDraw.shadow(self, rect, size.y * 0.5, 5)
		HubDraw.fill(self, rect.grow(5), size.y * 0.5 + 5, Color.WHITE)
		HubDraw.orange_pill(self, rect, size.y * 0.5)
		var c := rect.position + Vector2(size.y * 0.75, size.y * 0.5)
		var r := size.y * 0.24
		draw_arc(c, r, PI * 0.2, PI * 1.85, 20, Color.WHITE, size.y * 0.07, true)
		var tip := c + Vector2(cos(PI * 1.85), sin(PI * 1.85)) * r
		draw_colored_polygon(PackedVector2Array([tip + Vector2(-size.y * 0.12, -size.y * 0.02), tip + Vector2(size.y * 0.1, -size.y * 0.1),
			tip + Vector2(size.y * 0.06, size.y * 0.12)]), Color.WHITE)
		HubDraw.text(self, rect.position + Vector2(size.x * 0.5 + size.y * 0.35, size.y * 0.5), caption, int(size.y * 0.54), Color.WHITE, Color("ae3900"), 4)
