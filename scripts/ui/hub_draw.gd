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
	var colours := [Color("fdff53"), Color("15fcff"), Color("87ff00"), WHITE]
	var step := rect.size.y * 0.23
	var v := Vector2(step, 0)
	var diagonal := Vector2(-rect.size.y, rect.size.y)
	for i in ceili((rect.size.x + rect.size.y) / step):
		var a := rect.position + v * i
		var band := PackedVector2Array([a, a + v, a + v + diagonal, a + diagonal])
		for part in Geometry2D.intersect_polygons(shell, band):
			ci.draw_colored_polygon(part, colours[i % colours.size()])


static func shadow(ci: CanvasItem, rect: Rect2, radius: float, depth: float) -> void:
	var below := Rect2(rect.position + Vector2.DOWN * depth, rect.size)
	for i in [1.0, 0.6, 0.25]:
		fill(ci, below.grow(depth * i), radius + depth * i, Color(0.01, 0.12, 0.24, 0.22))


## White rim, coloured keyline, bright lower edge and the menu's narrow glass highlight.
static func pill(ci: CanvasItem, rect: Rect2, radius: float, top: Color, bottom: Color, edge: Color, glow := false) -> void:
	var rim := minf(5.0, rect.size.y * 0.045)
	if glow:
		shadow(ci, rect.grow(10), radius + 10, 8)
		fill(ci, rect.grow(12), radius + 12, WHITE)
		wrapper(ci, rect.grow(12), radius + 12)
	fill(ci, rect.grow(rim), radius + rim, edge)
	fill(ci, rect, radius, top, bottom)
	var h := rect.size.y
	var inset := minf(radius * 0.6, rect.size.x * 0.19)
	var gloss := Rect2(rect.position + Vector2(inset, h * 0.045), Vector2(rect.size.x - 2 * inset, h * 0.29))
	fill(ci, gloss, gloss.size.y * 0.5, Color(1, 1, 1, 0.87), Color(1, 1, 1, 0.0))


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
		ci.draw_string_outline(f, base + Vector2(0, 3), value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, ew, Color(edge, 0.6))
		ci.draw_string_outline(f, base, value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, ew, edge)
	ci.draw_string(f, base, value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, colour)


## Left-aligned text, its left edge at `at.x`, centred on `at.y`.
static func text_left(ci: CanvasItem, at: Vector2, value: String, size: int, colour := WHITE, edge := INK, edge_width := -1) -> void:
	var w := font().get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	text(ci, at + Vector2(w * 0.5, 0), value, size, colour, edge, edge_width)


static func text_width(value: String, size: int) -> float:
	return font().get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


# --- Icons, each in a box of `s` design units centred on `c`. -----------------------------

static func back_arrow(ci: CanvasItem, c: Vector2, s: float) -> void:
	var h := s * 0.5
	var shaft := PackedVector2Array([c + Vector2(-h * 0.15, -h * 0.28), c + Vector2(h * 0.7, -h * 0.28),
		c + Vector2(h * 0.7, h * 0.28), c + Vector2(-h * 0.15, h * 0.28)])
	var head := PackedVector2Array([c + Vector2(-h * 0.8, 0), c + Vector2(-h * 0.05, -h * 0.72), c + Vector2(-h * 0.05, h * 0.72)])
	for poly in [shaft, head]:
		var edge := PackedVector2Array(poly)
		edge.append(poly[0])
		ci.draw_polyline(edge, INK, s * 0.12, true)
	ci.draw_colored_polygon(shaft, WHITE)
	ci.draw_colored_polygon(head, WHITE)


static func joystick(ci: CanvasItem, c: Vector2, s: float) -> void:
	var base := Rect2(c + Vector2(-s * 0.46, s * 0.08), Vector2(s * 0.92, s * 0.34))
	fill(ci, base.grow(3.0), s * 0.1, INK)
	fill(ci, base, s * 0.08, Color("aec3d9"), Color("62809f"))
	fill(ci, Rect2(base.position, Vector2(base.size.x, base.size.y * 0.45)), s * 0.08, Color("d8e4ef"), Color("b6c8da"))
	ci.draw_line(c + Vector2(-s * 0.02, s * 0.14), c + Vector2(-s * 0.02, -s * 0.22), INK, s * 0.13, true)
	ci.draw_line(c + Vector2(-s * 0.02, s * 0.14), c + Vector2(-s * 0.02, -s * 0.22), Color("8a96a3"), s * 0.07, true)
	ci.draw_circle(c + Vector2(-s * 0.02, -s * 0.27), s * 0.17, INK, true, -1, true)
	ci.draw_circle(c + Vector2(-s * 0.02, -s * 0.27), s * 0.14, Color("e8283c"), true, -1, true)
	ci.draw_circle(c + Vector2(-s * 0.07, -s * 0.32), s * 0.045, Color(1, 1, 1, 0.8))
	ci.draw_circle(c + Vector2(s * 0.27, s * 0.12), s * 0.09, INK, true, -1, true)
	ci.draw_circle(c + Vector2(s * 0.27, s * 0.12), s * 0.065, Color("ffc21a"), true, -1, true)


static func speaker(ci: CanvasItem, c: Vector2, s: float, body := Color("ffd23a"), waves := INK) -> void:
	var cone := PackedVector2Array([c + Vector2(-s * 0.42, -s * 0.13), c + Vector2(-s * 0.22, -s * 0.13),
		c + Vector2(s * 0.04, -s * 0.36), c + Vector2(s * 0.04, s * 0.36), c + Vector2(-s * 0.22, s * 0.13),
		c + Vector2(-s * 0.42, s * 0.13)])
	var edge := PackedVector2Array(cone)
	edge.append(cone[0])
	ci.draw_polyline(edge, INK, s * 0.09, true)
	var colours := PackedColorArray()
	for p in cone: colours.append(body.lightened(0.25).lerp(body.darkened(0.15), clampf((p.y - c.y + s * 0.36) / (s * 0.72), 0.0, 1.0)))
	ci.draw_polygon(cone, colours)
	for i in 2:
		var r := s * (0.2 + 0.16 * i)
		ci.draw_arc(c + Vector2(s * 0.06, 0), r, -PI * 0.3, PI * 0.3, 16, waves, s * 0.07, true)


static func book(ci: CanvasItem, c: Vector2, s: float) -> void:
	for side in [-1.0, 1.0]:
		var cover := PackedVector2Array([c + Vector2(0, s * 0.3), c + Vector2(side * s * 0.5, s * 0.22),
			c + Vector2(side * s * 0.5, -s * 0.26), c + Vector2(0, -s * 0.2)])
		var edge := PackedVector2Array(cover)
		edge.append(cover[0])
		ci.draw_polyline(edge, INK, s * 0.08, true)
		ci.draw_colored_polygon(cover, Color("d81b5a"))
		var page := PackedVector2Array([c + Vector2(0, s * 0.22), c + Vector2(side * s * 0.43, s * 0.15),
			c + Vector2(side * s * 0.43, -s * 0.3), c + Vector2(0, -s * 0.24)])
		ci.draw_colored_polygon(page, Color("fff6e6"))
		var pedge := PackedVector2Array(page)
		pedge.append(page[0])
		ci.draw_polyline(pedge, INK, s * 0.04, true)
		for line in 4:
			var y := -s * 0.17 + line * s * 0.085
			ci.draw_line(c + Vector2(side * s * 0.07, y), c + Vector2(side * s * 0.36, y - s * 0.02), Color("c9a77f"), s * 0.025, true)
	ci.draw_line(c + Vector2(0, -s * 0.24), c + Vector2(0, s * 0.24), INK, s * 0.05, true)


## Two purple quavers, beamed, as in the mockup's MUSIC row.
static func music_notes(ci: CanvasItem, c: Vector2, s: float) -> void:
	var purple := Color("a03bd6")
	var light := Color("d58bff")
	var heads := [c + Vector2(-s * 0.22, s * 0.22), c + Vector2(s * 0.2, s * 0.12)]
	var tops := [heads[0] + Vector2(s * 0.1, -s * 0.52), heads[1] + Vector2(s * 0.1, -s * 0.52)]
	var beam := PackedVector2Array([tops[0], tops[1], tops[1] + Vector2(0, s * 0.13), tops[0] + Vector2(0, s * 0.13)])
	var edge := PackedVector2Array(beam)
	edge.append(beam[0])
	ci.draw_polyline(edge, INK, s * 0.07, true)
	for i in 2:
		ci.draw_line(heads[i] + Vector2(s * 0.1, 0), tops[i], INK, s * 0.11, true)
	for i in 2:
		ci.draw_set_transform(heads[i], -0.4, Vector2(1.25, 1.0))
		ci.draw_circle(Vector2.ZERO, s * 0.13, INK, true, -1.0, true)
		ci.draw_circle(Vector2.ZERO, s * 0.1, purple, true, -1.0, true)
		ci.draw_circle(Vector2(-s * 0.03, -s * 0.03), s * 0.035, light, true, -1.0, true)
		ci.draw_set_transform(Vector2.ZERO)
		ci.draw_line(heads[i] + Vector2(s * 0.1, 0), tops[i], purple, s * 0.055, true)
	ci.draw_colored_polygon(beam, purple)


## A phone with buzz arcs either side, as in the mockup's VIBRATION row.
static func phone(ci: CanvasItem, c: Vector2, s: float) -> void:
	var body := Rect2(c - Vector2(s * 0.2, s * 0.36), Vector2(s * 0.4, s * 0.72))
	ci.draw_set_transform(c, 0.18, Vector2.ONE)
	var local := Rect2(body.position - c, body.size)
	fill(ci, local.grow(s * 0.04), s * 0.1, INK)
	fill(ci, local, s * 0.08, Color("b9a4ff"), Color("7a5fd6"))
	fill(ci, Rect2(local.position + Vector2(s * 0.05, s * 0.07), local.size - Vector2(s * 0.1, s * 0.16)), s * 0.03,
		Color("8fe6ff"), Color("2fa6e8"))
	ci.draw_set_transform(Vector2.ZERO)
	for side in [-1.0, 1.0]:
		for i in 2:
			var r := s * (0.3 + 0.1 * i)
			var mid := PI if side < 0.0 else 0.0
			ci.draw_arc(c, r, mid - 0.45, mid + 0.45, 12, Color("ff9d1c"), s * 0.05, true)


## A framed landscape picture, as in the mockup's QUALITY row.
static func picture(ci: CanvasItem, c: Vector2, s: float) -> void:
	var frame := Rect2(c - Vector2(s * 0.42, s * 0.36), Vector2(s * 0.84, s * 0.72))
	fill(ci, frame.grow(s * 0.03), s * 0.06, INK)
	fill(ci, frame, s * 0.05, Color("e9e4f3"), Color("b6aecb"))
	var view := frame.grow(-s * 0.08)
	fill(ci, view, s * 0.02, Color("5bc4ff"), Color("bff0ff"))
	ci.draw_circle(view.position + Vector2(view.size.x * 0.7, view.size.y * 0.32), s * 0.09, Color("ffd93a"), true, -1.0, true)
	var hills := PackedVector2Array([view.position + Vector2(0, view.size.y * 0.75), view.position + Vector2(view.size.x * 0.3, view.size.y * 0.45),
		view.position + Vector2(view.size.x * 0.55, view.size.y * 0.7), view.position + Vector2(view.size.x * 0.8, view.size.y * 0.55),
		view.position + Vector2(view.size.x, view.size.y * 0.68), view.end, Vector2(view.position.x, view.end.y)])
	ci.draw_colored_polygon(hills, Color("57c74a"))
