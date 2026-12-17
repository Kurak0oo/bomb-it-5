extends Control
## The phone Settings hub (checkpoint 6, C6-S1, #95): on phones the main menu's HOW TO PLAY
## opens this instead of the original controls page. The owner's approved mockups
## (ProjectStar-Settings: 01-Controls, 02-Sound-and-Display, 03-Guide) set its look: an aqua
## panel under a SETTINGS banner, a back button, three tabs down the left and the tab's
## content on the right. It lays out in design units (the mockups' 1672×941 canvas) scaled
## into the safe area: the height sets the scale, and a wider window widens the content; a
## narrow one (4:3) scales down to keep the panel whole. The background is the controls
## page's own, covering the window (C6-M1). Tab content: the three settings_*_page scripts.

const HubDraw = preload("res://scripts/ui/hub_draw.gd")
const SafeArea = preload("res://scripts/ui/safe_area.gd")
const UiKit = preload("res://scripts/ui_kit.gd")

## The mockups' canvas.
const DESIGN_H := 941.0
## The narrowest design width that keeps every row readable (below it the scale shrinks).
const MIN_W := 1500.0
const TABS: Array[StringName] = [&"controls", &"sound", &"guide"]
const TAB_TITLES := {&"controls": "CONTROLS", &"sound": "SOUND & DISPLAY", &"guide": "GUIDE"}

signal tab_changed(tab: StringName)
signal back_pressed

# Match the menu button's proportions at rest and its original hover enlargement.
# Use its small phone manifest instead of reparsing the entire menu layout.
var _button_aspect := 3.1
var _hover_scale := 1.0
var tab: StringName = &"controls"
## Design units → window pixels, and the design width at that scale.
var design_scale := 1.0
var design_width := 1672.0
var canvas: Control
var back_button: BaseButton
var tab_buttons := {}
## The content area, in design units on `canvas`; tab pages are children of `content`.
var content: Control
var pages := {}


func _init(first_tab: StringName = &"controls") -> void:
	name = "SettingsHub"
	_load_button_metrics()
	tab = first_tab if first_tab in TABS else &"controls"
	mouse_filter = Control.MOUSE_FILTER_STOP
	canvas = Canvas.new(self)
	canvas.name = "Canvas"
	canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(canvas)
	back_button = HubButton.new(func(ci: CanvasItem, rect: Rect2, down: bool): _draw_back(ci, rect, down))
	back_button.name = "Back"
	back_button.pressed.connect(func(): back_pressed.emit())
	canvas.add_child(back_button)
	for id in TABS:
		var button := HubButton.new(func(ci: BaseButton, rect: Rect2, down: bool): _draw_tab(ci, rect, down, id))
		button.name = "Tab_" + String(id)
		button.pressed.connect(func(): select(id))
		canvas.add_child(button)
		tab_buttons[id] = button
	content = Control.new()
	content.name = "Content"
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.add_child(content)


func _load_button_metrics() -> void:
	const PHONE := "res://original/screens/menu/phone/phone.json"
	if not FileAccess.file_exists(PHONE): return
	var art = JSON.parse_string(FileAccess.get_file_as_string(PHONE))
	if not art is Dictionary or not art.get("frames") is Dictionary: return
	var states = art.frames.get("/root1/__mainMc/GameMc/@0/@0/howToPlay")
	if not states is Dictionary or not states.get("1") is Dictionary: return
	var rest = states["1"].get("pixel_size")
	if not rest is Array or rest.size() != 2 or minf(rest[0], rest[1]) <= 0: return
	_button_aspect = float(rest[0]) / rest[1]
	if states.get("2") is Dictionary:
		var over = states["2"].get("pixel_size")
		if over is Array and over.size() == 2: _hover_scale = float(over[0]) / rest[0]


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	resized.connect(layout)
	layout()
	select(tab)


## Add a tab's page (a Control laid out by its own `layout(size)` in design units).
func add_page(id: StringName, page: Control) -> void:
	page.name = "Page_" + String(id)
	pages[id] = page
	content.add_child(page)
	page.visible = id == tab
	if page.has_method("layout"): page.layout(content.size)


func select(id: StringName) -> void:
	if not id in TABS: return
	tab = id
	for key in pages: pages[key].visible = key == id
	for key in tab_buttons: tab_buttons[key].queue_redraw()
	tab_changed.emit(id)


## The safe area this hub fills, in its own (window) pixels.
func safe_rect() -> Rect2:
	var m := SafeArea.margins(get_viewport() if is_inside_tree() else null)
	return Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))


func layout() -> void:
	var safe := safe_rect()
	if safe.size.x <= 0.0 or safe.size.y <= 0.0: return
	design_scale = safe.size.y / DESIGN_H
	design_width = safe.size.x / design_scale
	var top := safe.position
	if design_width < MIN_W:
		design_scale = safe.size.x / MIN_W
		design_width = MIN_W
		top.y += (safe.size.y - DESIGN_H * design_scale) * 0.5
	canvas.position = top.round()
	canvas.scale = Vector2(design_scale, design_scale)
	canvas.size = Vector2(design_width, DESIGN_H)
	var w := design_width
	back_button.position = Vector2(14, 18)
	back_button.size = Vector2(116, 116)
	for index in TABS.size():
		var button: Control = tab_buttons[TABS[index]]
		button.position = Vector2(135, 228 + index * 205)
		button.size = Vector2(410, 160)
	content.position = Vector2(592, 186)
	content.size = Vector2(w - 592 - 140, 690)
	for id in pages:
		if pages[id].has_method("layout"): pages[id].layout(content.size)
	canvas.queue_redraw()


## The panel (in design units) and the banner over its top edge.
func panel_rect() -> Rect2:
	return Rect2(100, 106, design_width - 207, 798)


func banner_rect() -> Rect2:
	return Rect2(design_width * 0.5 - 272, 34, 544, 120)


## The Controls screen's aqua metal case, striped rails and wrapped sweet title.
## Draw the trim relative to the existing hit layout so wider phones keep round corners.
func _draw_canvas(ci: CanvasItem) -> void:
	var panel := panel_rect()
	var rim := panel.grow(14)
	HubDraw.shadow(ci, rim, 68, 6)
	HubDraw.fill(ci, rim, 68, HubDraw.MARINE)
	HubDraw.fill(ci, panel.grow(9), 63, Color("008dbb"))
	HubDraw.fill(ci, panel, 54, Color("86faff"))
	for x in range(90, int(panel.size.x) - 65, 96):
		for y in [panel.position.y + 5, panel.end.y - 5]:
			var c := Vector2(panel.position.x + x, y)
			ci.draw_colored_polygon(PackedVector2Array([c + Vector2(-15, 5), c + Vector2(-3, -5),
				c + Vector2(15, -5), c + Vector2(3, 5)]), Color.WHITE)
	HubDraw.fill(ci, panel.grow(-10), 44, Color("12edff"), Color("00badf"))
	for sx in [-1, 1]:
		for sy in [-1, 1]:
			_bolt(ci, panel.get_center() + Vector2(sx, sy) * (panel.size * 0.5 - Vector2.ONE * 34), 15)
	# Quiet spirals in the exposed areas of the wrapper.
	for at in [Vector2(0.15, 0.08), Vector2(0.07, 0.92), Vector2(0.93, 0.05), Vector2(0.85, 0.93)]:
		var spiral := PackedVector2Array()
		for i in 64:
			spiral.append(panel.position + panel.size * at + Vector2.from_angle(i * 0.2) * (i * 0.6))
		ci.draw_polyline(spiral, Color(1, 1, 1, 0.24), 6, true)
	var banner := banner_rect()
	for side in [-1, 1]:
		var fold: Vector2 = banner.get_center() + Vector2.RIGHT * side * (banner.size.x * 0.5 - 24)
		ci.draw_set_transform(fold, 0, Vector2(side, 0.82))
		for angle in [-0.45, 0.45, 0.0]:
			var fan := PackedVector2Array([Vector2(0, -20)])
			for i in range(-6, 7):
				fan.append(Vector2(22, 0) + Vector2.from_angle(i * 0.09) * 91)
			fan.append(Vector2(0, 20))
			for i in fan.size(): fan[i] = fan[i].rotated(angle)
			ci.draw_colored_polygon(fan, Color("18ceef") if angle == 0 else Color("28b8e8"))
			fan.append(fan[0])
			ci.draw_polyline(fan, HubDraw.MARINE, 5, true)
			ci.draw_line(Vector2(44, 0).rotated(angle), Vector2(98, 0).rotated(angle), Color("60edff"), 13, true)
		ci.draw_set_transform(Vector2.ZERO)
	HubDraw.shadow(ci, banner, 60, 8)
	HubDraw.fill(ci, banner.grow(7), 67, Color("354965"))
	HubDraw.fill(ci, banner.grow(2), 62, Color("7595b4"), Color("bed8ef"))
	HubDraw.fill(ci, banner.grow(-7), 53, Color("82ffff"), Color("16d2ff"))
	var lens := HubDraw.rounded(banner.grow(-7), 53)
	for x in [0.23, 0.33, 0.84]:
		var a := banner.position + Vector2(banner.size.x * x, 0)
		var v := Vector2(47 if x != 0.33 else 16, 0)
		var d := Vector2(-banner.size.y, banner.size.y)
		for part in Geometry2D.intersect_polygons(lens, PackedVector2Array([a, a + v, a + v + d, a + d])):
			ci.draw_colored_polygon(part, Color(1, 1, 1, 0.36))
	for side in [-1, 1]:
		_bolt(ci, banner.get_center() + Vector2.RIGHT * side * (banner.size.x * 0.5 - 10), 20)
	HubDraw.text(ci, banner.get_center(), "SETTINGS", 68, Color.WHITE, Color.WHITE, 20)
	HubDraw.text(ci, banner.get_center(), "SETTINGS", 68, Color("ffcc00"), Color("620908"), 9)


func _bolt(ci: CanvasItem, c: Vector2, r: float) -> void:
	ci.draw_circle(c, r, Color("344659"), true, -1, true)
	ci.draw_circle(c, r * 0.78, Color("89a4b9"), true, -1, true)
	ci.draw_circle(c - Vector2.ONE * r * 0.14, r * 0.53, Color("dbe8f2"), true, -1, true)
	ci.draw_circle(c, r * 0.22, Color("394555"), true, -1, true)
	ci.draw_circle(c + Vector2(0.25, -0.34) * r, r * 0.13, Color.WHITE, true, -1, true)
	ci.draw_line(c - Vector2.ONE * r * 0.43, c + Vector2.ONE * r * 0.43, Color("394555"), r * 0.25, true)


func _draw_back(ci: CanvasItem, rect: Rect2, down: bool) -> void:
	var c := rect.get_center() + (Vector2.DOWN * 3 if down else Vector2.ZERO)
	HubDraw.menu_tile(ci, c, rect.size.x * 0.72)
	HubDraw.back_arrow(ci, c, rect.size.x * 0.48)


func _draw_tab(ci: BaseButton, rect: Rect2, down: bool, id: StringName) -> void:
	# Keep the full touch target. The illustration floats over the left cap like the
	# gear on MainMenu_3, so all three labels share the same optical centre.
	var active := id == tab
	var scale_factor := _hover_scale if down or ci.get_draw_mode() == BaseButton.DRAW_HOVER else 1.0
	var w := rect.size.x * scale_factor
	var h := w / _button_aspect
	var centre := rect.get_center()
	var icon := centre + Vector2.LEFT * (w - h * 0.8) * 0.5
	var face := Rect2(icon.x, centre.y - h * 0.31, w - h * 0.49, h * 0.62)
	if active:
		HubDraw.orange_pill(ci, face, face.size.y * 0.5, true)
	else:
		HubDraw.shadow(ci, face.grow(6), face.size.y * 0.5 + 6, 8)
		HubDraw.fill(ci, face.grow(7), face.size.y * 0.5 + 7, Color.WHITE)
		HubDraw.cyan_pill(ci, face, face.size.y * 0.5)
	HubDraw.tab_icon(ci, id, icon, h * 0.83)
	var label := String(TAB_TITLES[id])
	var font := roundi(h * 0.25)
	var space := face.size.x - h * 0.83
	font = mini(font, floori(font * space / HubDraw.text_width(label, font)))
	HubDraw.text(ci, face.get_center() + Vector2.RIGHT * h * 0.16, label, font, Color.WHITE,
		HubDraw.TYPE_ORANGE if active else HubDraw.MARINE, 4)


## The hub's design-unit layer: draws the panel and banner under its children.
class Canvas extends Control:
	var hub: Control

	func _init(owner_hub: Control) -> void:
		hub = owner_hub

	func _draw() -> void:
		hub._draw_canvas(self)


## A pressable shape drawn by `painter(ci, rect, down)`, with the menus' touch and press sounds.
class HubButton extends BaseButton:
	var painter: Callable

	func _init(paint: Callable) -> void:
		painter = paint
		focus_mode = Control.FOCUS_NONE
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_entered.connect(queue_redraw)
		mouse_exited.connect(queue_redraw)
		button_down.connect(queue_redraw)
		button_up.connect(queue_redraw)
		UiKit.menu_sounds(self)

	func _draw() -> void:
		painter.call(self, Rect2(Vector2.ZERO, size), get_draw_mode() in [DRAW_PRESSED, DRAW_HOVER_PRESSED])
