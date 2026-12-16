extends RefCounted
## The gameplay HUD as a top bar in the phone layout (checkpoint 6, C6-H1, #95; owner's pick
## 2026-12-16: option A of .scratch/c6/design/C6-H1-options.png). Not in the original, whose
## HUD is a column left of the board (UI_interface, painted over its frame bitmap).
##
## The HUD's own clips move, each scaled evenly, into a bar along the top of the safe area
## (SwfScreen `top_share`, kept free above the board by the phone fit):
## - the robots' panels in seat order: seats 1 and 2 left of centre, seats 3 and 4 right;
## - LEVEL / TIME (the clips and fields under the panels in the original column) centred;
## - PAUSE at the bar's right end.
## Nothing else changes: GameInterFace still puts each panel at its seat's slot and writes its
## fields; this places the result (SwfScreen `set_phone_transform`) after every fit. Sizes come
## from the clips' recorded bounds; the bar's share and spacing are this layout's own design.

## Share of the safe area's height the bar takes (88 px of a 720 px phone in the mockup).
const BAR_SHARE := 0.12
## Space around and between the bar's elements, as a share of the bar's height.
const GAP_SHARE := 0.06

var _screen: Node2D
## [{records, bounds}] for the panels in seat order, the LEVEL / TIME block, then PAUSE;
## bounds in stage units where the controller left the clip.
var _seats: Array[Dictionary] = []
var _block := {}
var _pause := {}
## A panel's box relative to its own origin: the union over every robot's panel.
var _panel_box := Rect2()


## `panels`: the robots' panel instances in seat order (GameInterFace `_uiArr`), `hud`: the
## path of UI_interface. The screen's phone fit must have `top_share` set.
func _init(screen: Node2D, hud: String, panels: Array) -> void:
	_screen = screen
	var block_paths: Array[String] = []
	for entry: Dictionary in screen.layout.nodes:
		if entry.get("parent", "") != hud or not entry.get("render_bounds") is Array: continue
		var name := String(entry.path).get_file()
		var bounds := _rect(entry.render_bounds)
		if name.begins_with("robotUI"):
			var m: Array = entry.stage_matrix
			var box := Rect2(bounds.position - Vector2(m[4], m[5]), bounds.size)
			_panel_box = box if not _panel_box.has_area() else _panel_box.merge(box)
		elif name == "pause":
			_pause = {"records": screen.subtree_records(entry.path), "bounds": bounds}
		elif entry.get("kind", "") != "bitmap":
			block_paths.append(entry.path)
			_block.bounds = bounds if not _block.has("bounds") else (_block.bounds as Rect2).merge(bounds)
	var block_records: Array[Dictionary] = []
	for path in block_paths: block_records.append_array(screen.subtree_records(path))
	_block.records = block_records
	for panel in panels:
		var path: String = screen.path_of(panel)
		_seats.append({"records": screen.subtree_records(path), "origin": screen.instance_position(panel)})
	screen.fitted.connect(layout)
	layout()


## Place every element in the screen's `top_bar`, from the screen's current scale.
func layout() -> void:
	var bar: Rect2 = _screen.top_bar
	var k: float = _screen.scale.x
	if bar.size.y <= 0.0 or k <= 0.0 or not _panel_box.has_area(): return
	var gap := roundf(bar.size.y * GAP_SHARE)
	var bounds_pause: Rect2 = _pause.get("bounds", Rect2())
	var bounds_block: Rect2 = _block.get("bounds", Rect2())
	# One scale (window pixels per stage unit) for every element: a panel fills the bar's
	# height inside its gaps, unless the half bar right of centre (half the block, two
	# panels, PAUSE and their gaps) would not fit across.
	var q := (bar.size.y - 2.0 * gap) / _panel_box.size.y
	var across := bounds_block.size.x * 0.5 + 2.0 * _panel_box.size.x + bounds_pause.size.x
	q = minf(q, (bar.size.x * 0.5 - 4.0 * gap) / across)
	var mid := Vector2(bar.get_center().x, bar.get_center().y)
	# LEVEL / TIME centred.
	var block_at := mid - bounds_block.size * q * 0.5
	_place(_block.get("records", []), bounds_block.position, block_at, q, k)
	# PAUSE at the right end.
	var pause_at := Vector2(bar.end.x - gap - bounds_pause.size.x * q, mid.y - bounds_pause.size.y * q * 0.5)
	_place(_pause.get("records", []), bounds_pause.position, pause_at, q, k)
	# Panels: seats 0 and 1 end at the block's left, seats 2 and 3 start at its right.
	var pw := _panel_box.size.x * q
	var lefts := [block_at.x - gap - 2.0 * pw - gap, block_at.x - gap - pw,
		block_at.x + bounds_block.size.x * q + gap, block_at.x + bounds_block.size.x * q + gap + pw + gap]
	var top := mid.y - _panel_box.size.y * q * 0.5
	for i in mini(_seats.size(), lefts.size()):
		var seat: Dictionary = _seats[i]
		_place(seat.records, seat.origin + _panel_box.position, Vector2(lefts[i], top), q, k)


## Move `records` so the stage point `from` lands on window point `to`, scaled to `q` window
## pixels per stage unit (the screen draws `k`).
func _place(records: Array, from: Vector2, to: Vector2, q: float, k: float) -> void:
	if records.is_empty(): return
	var s := q / k
	var target: Vector2 = (to.round() - _screen.position) / k
	var typed: Array[Dictionary] = []
	typed.assign(records)
	_screen.set_phone_transform(typed, Transform2D(0.0, Vector2(s, s), 0.0, target - from * s))


static func _rect(b: Array) -> Rect2:
	return Rect2(float(b[0]), float(b[1]), float(b[2]) - float(b[0]), float(b[3]) - float(b[1]))
