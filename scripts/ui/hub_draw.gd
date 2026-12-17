extends RefCounted
## Drawing for the phone Settings hub (checkpoint 6, C6-S1, #95): the owner's approved mockups
## (ProjectStar-Settings: 01-Controls, 02-Sound-and-Display, 03-Guide) in the menus' candy
## style. These shapes and icons are new vector art (owner's decision 2026-12-16): the SWF has
## no joystick, book, phone or picture icon. Placeholders until the owner
## accepts them. Everything is drawn in the hub's design units on a CanvasItem.

const FONT_PATH := "res://original/fonts/359_Impact.ttf"

const INK := Color("4a1f08")
const MARINE := Color("004b81")
const ORANGE_TOP := Color("f85613")
const ORANGE_BOTTOM := Color("ffdf16")
const ORANGE_EDGE := Color("b84a00")
const CYAN_TOP := Color("6affff")
const CYAN_BOTTOM := Color("00bce7")
const CYAN_EDGE := Color("00699e")
const LABEL_ORANGE := Color("e95800")
const WHITE := Color.WHITE
const TYPE_ORANGE := Color("b14508")
const SYMBOL := Color("732300")
const ROW_FONT := 36
const TAB_FONT := 33

static var _font: Font


## The game's own Impact (the full face the SWF embeds); the default font without the pack.
static func font() -> Font:
	if _font == null:
		if FileAccess.file_exists(FONT_PATH):
			var file := FontFile.new()
			if file.load_dynamic_font(FONT_PATH) == OK: _font = file
		if _font == null: _font = ThemeDB.fallback_font
	return _font


## A rounded rectangle's outline as points, clockwise from the top-left corner's start.
static func rounded(rect: Rect2, radius: float, segments := 10) -> PackedVector2Array:
	var r := minf(radius, minf(rect.size.x, rect.size.y) * 0.5)
	var points := PackedVector2Array()
	var corners := [[rect.position + Vector2(r, r), PI], [Vector2(rect.end.x - r, rect.position.y + r), PI * 1.5],
		[rect.end - Vector2(r, r), 0.0], [Vector2(rect.position.x + r, rect.end.y - r), PI * 0.5]]
	for corner: Array in corners:
		for i in segments + 1:
			var a: float = corner[1] + PI * 0.5 * i / segments
			var p: Vector2 = corner[0] + Vector2(cos(a), sin(a)) * r
			# A full pill's corner arcs meet: skip the repeated point (the triangulator refuses it).
			if points.is_empty() or points[points.size() - 1].distance_to(p) > 0.01:
				points.append(p)
	if points.size() > 1 and points[0].distance_to(points[points.size() - 1]) <= 0.01:
		points.remove_at(points.size() - 1)
	return points


## A rounded rectangle filled top to bottom from `top` to `bottom`.
static func fill(ci: CanvasItem, rect: Rect2, radius: float, top: Color, bottom := Color(0, 0, 0, -1)) -> void:
	var points := rounded(rect, radius)
	var colours := PackedColorArray()
	var low := top if bottom.a < 0.0 else bottom
	for p in points:
		colours.append(top.lerp(low, clampf((p.y - rect.position.y) / maxf(1.0, rect.size.y), 0.0, 1.0)))
	ci.draw_polygon(points, colours)
	# Smooth silhouette at fractional tablet and phone scales.
	if minf(top.a, low.a) > 0.0:
		points.append(points[0])
		ci.draw_polyline(points, Color(top.lerp(low, 0.5), minf(top.a, low.a) * 0.65), 1.0, true)


## The menus' diagonal candy trim, clipped once when the button redraws.
static func wrapper(ci: CanvasItem, rect: Rect2, radius: float) -> void:
	var shell := rounded(rect, radius)
	var colours := [Color("fff668"), Color("16efed"), Color("7fff00"), WHITE]
	var step := rect.size.y * 0.37
	var v := Vector2(step, 0)
	var diagonal := Vector2(-rect.size.y, rect.size.y)
	for i in ceili((rect.size.x + rect.size.y) / step):
		var a := rect.position + v * i
		var band := PackedVector2Array([a, a + v, a + v + diagonal, a + diagonal])
		for part in Geometry2D.intersect_polygons(shell, band):
			ci.draw_colored_polygon(part, colours[i % colours.size()])


static func shadow(ci: CanvasItem, rect: Rect2, radius: float, depth: float) -> void:
	var below := Rect2(rect.position + Vector2.DOWN * depth * 0.3, rect.size)
	for i in range(6, 0, -1):
		var spread := depth * i / 5.0
		fill(ci, below.grow(spread), radius + spread, Color(0, 0.07, 0.17, 0.12))


## White rim, coloured keyline, bright lower edge and the menu's narrow glass highlight.
static func pill(ci: CanvasItem, rect: Rect2, radius: float, top: Color, bottom: Color, edge: Color, glow := false) -> void:
	var rim := minf(5.0, rect.size.y * 0.055)
	if glow:
		var trim := rim * 2.45
		shadow(ci, rect.grow(trim), radius + trim, 8)
		fill(ci, rect.grow(trim), radius + trim, WHITE)
		wrapper(ci, rect.grow(trim), radius + trim)
	fill(ci, rect.grow(rim), radius + rim, edge)
	fill(ci, rect, radius, top, bottom)
	var h := rect.size.y
	var inset := minf(radius * 0.54, rect.size.x * 0.19)
	var gloss := Rect2(rect.position + Vector2(inset, h * 0.045), Vector2(rect.size.x - 2 * inset, h * 0.29))
	fill(ci, gloss, gloss.size.y * 0.5, Color(1, 1, 1, 0.91), Color(1, 1, 1, 0.0))


static func orange_pill(ci: CanvasItem, rect: Rect2, radius: float, glow := false) -> void:
	pill(ci, rect, radius, ORANGE_TOP, ORANGE_BOTTOM, ORANGE_EDGE, glow)


static func cyan_pill(ci: CanvasItem, rect: Rect2, radius: float) -> void:
	pill(ci, rect, radius, CYAN_TOP, CYAN_BOTTOM, CYAN_EDGE)


## Text in the game's style: white Impact with a dark outline, centred on `center`.
static func text(ci: CanvasItem, center: Vector2, value: String, size: int, colour := WHITE, edge := INK,
		edge_width := -1) -> void:
	var f := font()
	var w := f.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var base := center + Vector2(-w * 0.5, f.get_ascent(size) * 0.5 - f.get_descent(size) * 0.5)
	var ew := edge_width if edge_width >= 0 else maxi(2, int(size * 0.16))
	if ew > 0 and edge.a > 0.0:
		ci.draw_string_outline(f, base + Vector2(0, maxf(1.0, size * 0.035)), value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, ew, Color(edge, 0.6))
		ci.draw_string_outline(f, base, value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, ew, edge)
	ci.draw_string(f, base, value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, colour)


## Left-aligned text, its left edge at `at.x`, centred on `at.y`.
static func text_left(ci: CanvasItem, at: Vector2, value: String, size: int, colour := WHITE, edge := INK, edge_width := -1) -> void:
	var w := font().get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	text(ci, at + Vector2(w * 0.5, 0), value, size, colour, edge, edge_width)


static func text_width(value: String, size: int) -> float:
	return font().get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


# --- Icons, each in a box of `s` design units centred on `c`. -----------------------------

## Compact amber tiles carry flat brown glyphs, like the three switches on the main menu.
static func menu_tile(ci: CanvasItem, c: Vector2, s: float) -> void:
	var rect := Rect2(c - Vector2.ONE * s * 0.5, Vector2.ONE * s)
	var r := s * 0.36
	shadow(ci, rect, r, s * 0.09)
	fill(ci, rect.grow(s * 0.075), r + s * 0.075, WHITE)
	pill(ci, rect, r, Color("ff6c0a"), Color("ffea65"), SYMBOL)


static func back_arrow(ci: CanvasItem, c: Vector2, s: float) -> void:
	ci.draw_set_transform(c, 0, Vector2.ONE * s)
	ci.draw_colored_polygon(PackedVector2Array([Vector2(-0.45, 0), Vector2(0, -0.4),
		Vector2(0, -0.16), Vector2(0.4, -0.16), Vector2(0.4, 0.16), Vector2(0, 0.16), Vector2(0, 0.4)]), SYMBOL)
	ci.draw_set_transform(Vector2.ZERO)


## The tab illustrations have an outer white keyline following their silhouettes.
## Draw in local icon units so the border, shadow and coloured facets scale together.
static func tab_icon(ci: CanvasItem, id: StringName, c: Vector2, size: float) -> void:
	var tilt := -0.13 if id != &"guide" else 0.11
	for halo in [true, false]:
		ci.draw_set_transform(c, tilt, Vector2.ONE * (size / 100.0))
		match id:
			&"controls": _stick(ci, halo)
			&"sound": _horn(ci, halo)
			&"guide": _guide(ci, halo)
	ci.draw_set_transform(Vector2.ZERO)


static func _shape(ci: CanvasItem, points: PackedVector2Array, colour: Color, halo: bool) -> void:
	var edge := points.duplicate()
	edge.append(points[0])
	if halo:
		ci.draw_polyline(edge, Color(0, 0.1, 0.2, 0.34), 18, true)
	ci.draw_polyline(edge, WHITE if halo else INK, 14 if halo else 7, true)
	ci.draw_colored_polygon(points, WHITE if halo else colour)


static func _stick(ci: CanvasItem, halo: bool) -> void:
	var base := Rect2(-41, 6, 82, 31)
	var ball := Vector2(-13, -24)
	if halo:
		fill(ci, base.grow(7), 16, WHITE)
		ci.draw_line(ball, Vector2(-6, 12), WHITE, 25, true)
		ci.draw_circle(ball, 27, WHITE, true, -1, true)
		ci.draw_circle(Vector2(22, 5), 14, WHITE, true, -1, true)
		return
	fill(ci, base.grow(3), 12, INK)
	fill(ci, base, 9, Color("a8c4d1"), Color("57758b"))
	fill(ci, Rect2(-41, 6, 82, 19), 9, Color("ecfcff"), Color("a6c3ce"))
	fill(ci, Rect2(-21, 11, 30, 9), 5, Color("354955"))
	ci.draw_line(ball, Vector2(-6, 15), INK, 14, true)
	ci.draw_line(ball, Vector2(-6, 15), Color("bbd8e0"), 8, true)
	ci.draw_circle(ball, 23, INK, true, -1, true)
	ci.draw_circle(ball, 20, Color("b51237"), true, -1, true)
	ci.draw_circle(ball + Vector2(0, -4), 16, Color("ff4352"), true, -1, true)
	ci.draw_circle(ball + Vector2(-7, -9), 5, Color("ffe9e4"), true, -1, true)
	fill(ci, Rect2(10, -1, 24, 15), 7, INK)
	fill(ci, Rect2(13, 2, 18, 9), 5, Color("fff96c"), Color("ffa600"))


static func _horn(ci: CanvasItem, halo: bool) -> void:
	var bell := PackedVector2Array([Vector2(-38, -12), Vector2(-22, -12), Vector2(-10, -19),
		Vector2(1, -30), Vector2(7, -30), Vector2(7, 30), Vector2(1, 30), Vector2(-10, 19),
		Vector2(-22, 12), Vector2(-38, 12), Vector2(-42, 8), Vector2(-42, -8)])
	_shape(ci, bell, Color("ffc021"), halo)
	if halo: fill(ci, Rect2(-4, -41, 21, 82), 10, WHITE)
	for i in [-1, 0, 1]:
		var a := Vector2(22, i * 13)
		var b := Vector2(39, i * 21)
		for point in [a, b]:
			ci.draw_circle(point, 8 if halo else 4, WHITE if halo else INK, true, -1, true)
		ci.draw_line(a, b, WHITE if halo else INK, 16 if halo else 8, true)
	if halo: return
	ci.draw_colored_polygon(PackedVector2Array([Vector2(-23, -12), Vector2(3, -30),
		Vector2(3, -6), Vector2(-23, -2)]), Color("fff58e"))
	ci.draw_colored_polygon(PackedVector2Array([Vector2(-23, 12), Vector2(3, 30),
		Vector2(3, 14), Vector2(-23, 6)]), Color("ef7820"))
	ci.draw_line(Vector2(-23, -12), Vector2(-23, 12), INK, 4, true)
	fill(ci, Rect2(1, -37, 11, 74), 5, INK)
	fill(ci, Rect2(4, -34, 5, 68), 2, Color("fff0a1"), Color("ff9414"))


static func _guide(ci: CanvasItem, halo: bool) -> void:
	_shape(ci, PackedVector2Array([Vector2(-41, -29), Vector2(0, -21), Vector2(41, -29),
		Vector2(41, 27), Vector2(0, 36), Vector2(-41, 27)]), Color("d92958"), halo)
	if halo: return
	for side: float in [-1.0, 1.0]:
		var x := side * 36
		var pages := PackedVector2Array([Vector2(0, -20), Vector2(x, -28), Vector2(x, 20), Vector2(0, 29)])
		_shape(ci, pages, Color("ffefbf") if side > 0 else Color("fffdf1"), false)
		for i in 3:
			var y := i * 10.0 - 8
			ci.draw_line(Vector2(side * 7, y), Vector2(side * 29, y - 5), Color("bc976b"), 3, true)
	ci.draw_colored_polygon(PackedVector2Array([Vector2(12, -22), Vector2(22, -24),
		Vector2(22, 3), Vector2(17, -1), Vector2(12, 5)]), Color("ff4352"))


## Monochrome glyphs in the same finish as the menu's music, sound and quality switches.
static func preference_icon(ci: CanvasItem, c: Vector2, s: float, kind: StringName) -> void:
	menu_tile(ci, c, s)
	ci.draw_set_transform(c, 0, Vector2.ONE * (s / 100.0))
	match kind:
		&"music":
			for x in [-18, 20]:
				var y := 20 if x < 0 else 13
				ci.draw_circle(Vector2(x - 6, y), 10, SYMBOL, true, -1, true)
				ci.draw_line(Vector2(x, y), Vector2(x, -21 if x < 0 else -29), SYMBOL, 5, true)
			ci.draw_line(Vector2(-20, -21), Vector2(23, -29), SYMBOL, 10, true)
		&"sound":
			fill(ci, Rect2(-38, -11, 22, 22), 5, SYMBOL)
			ci.draw_colored_polygon(PackedVector2Array([Vector2(-18, -11), Vector2(5, -29),
				Vector2(5, 29), Vector2(-18, 11)]), SYMBOL)
			for i in [-1, 0, 1]:
				ci.draw_line(Vector2(15, i * 13), Vector2(34, i * 20), SYMBOL, 6, true)
		&"vibration":
			fill(ci, Rect2(-16, -30, 32, 60), 6, SYMBOL)
			fill(ci, Rect2(-12, -23, 24, 41), 2, Color("ffdd60"))
			ci.draw_circle(Vector2(0, 24), 3, WHITE, true, -1, true)
			for angle in [0.0, PI]:
				for r in [27, 35]:
					ci.draw_arc(Vector2.ZERO, r, angle - 0.48, angle + 0.48, 12, SYMBOL, 4, true)
		&"quality":
			fill(ci, Rect2(-30, -25, 60, 42), 4, SYMBOL)
			ci.draw_rect(Rect2(-22, -18, 44, 27), Color("ffa538"))
			ci.draw_rect(Rect2(-16, 16, 32, 6), SYMBOL)
			fill(ci, Rect2(-26, 22, 52, 6), 3, SYMBOL)
	ci.draw_set_transform(Vector2.ZERO)
