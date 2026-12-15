extends RefCounted
## The scenery around the board in the phone layout (checkpoint 6, C6-V2, #95; owner's pick
## 2026-12-15: option A of .scratch/c6/design/C6-V2-options.png). Nothing here is in the
## original: the original stage ends at the board. Only the stage set's own art is used, as
## the board draws it:
## - its floor (`AbstractMapSet.init`'s BackGround_<Set> bitmap, the board container's first
##   child), copied outward at whole-board offsets; its pattern repeats every cell, so the
##   copies join without a seam;
## - its fixed props (the unbreakable `_brick5` frames `beginNum` to `beginNum + fixedPropNum
##   - 1`, `exist` false: StageSets begin_num / fixed_prop_num), one per chosen cell of the
##   board's grid extended outward, anchored on their cell exactly as a board box.
## No breakable box, item, feature or centrepiece goes outside, so nothing there looks
## playable; a one-cell lane of bare floor runs around the board's own wall ring, and the
## whole surround is dimmed so the board reads as the lit arena. Which cells hold a prop, and
## which prop, is fixed per set and cell (a hash), so the scenery never changes between frames,
## rounds or replays.
##
## The surround is the screen's own run-time nodes (SwfScreen.add_node) under one group just
## above the screen's background, so its art is resampled like the board's; they are `still`
## (placed once, then skipped by the screen's per-frame pass). It covers the
## window's visible area (`SwfScreen.view_rect`) and is rebuilt when that grows.

const StageSets = preload("res://scripts/simulation/stage_sets.gd")
const ROOT := "/surround"
const FLOOR := ROOT + "/floor"
const PROPS := ROOT + "/props"
## Brightness of the surround's art (owner's option A).
const DIM := 0.62
## Share of cells beyond the lane that hold a prop.
const FILL := 0.55
## Cells of bare floor between the board's wall ring and the first prop.
const LANE := 1

var _screen: Node2D
var _board: Dictionary
var _floor_art: Dictionary = {}
var _props: Array[Dictionary] = []
var _salt := 0
## Cell range built so far, [col_from, row_from, col_to, row_to] inclusive; empty when none.
var _built: Array = []
## The props' cells in drawing order (row, then column).
var _order: Array[Vector2i] = []


## `art` is the set's art (GameBoard.art_of); `set_id` names its StageSets entry.
func _init(screen: Node2D, board: Dictionary, art: Dictionary, set_id: StringName) -> void:
	_screen = screen
	_board = board
	_floor_art = art.get("pieces", {}).get(String(board.container) + "/@0#0", {})
	if not _floor_art.is_empty() and not _floor_art.get("at") is Array:
		# The screen's own pack (Cinema) renders the floor where its node is: the container's
		# first child, at the container's matrix.
		_floor_art = _floor_art.duplicate()
		_floor_art["at"] = board.container_matrix
	var entry: Dictionary = StageSets.SETS.get(set_id, {})
	var tiles: Dictionary = art.get("tiles", {})
	for k in int(entry.get("fixed_prop_num", 0)):
		var tile: Dictionary = tiles.get("%d|0" % (int(entry.begin_num) + k), {})
		if not tile.is_empty(): _props.append(tile)
	_salt = StageSets.ORDER.find(set_id) + 1


## Whether there is anything to draw (a set whose art is not in the pack has none).
func has_art() -> bool:
	return not _floor_art.is_empty()


## Cover `view` (stage units): add the cells it shows that are not built yet. Nothing is
## taken away (a view that shrinks keeps its cells), so a resize never retires nodes.
func update(view: Rect2) -> void:
	if not has_art() or not view.has_area(): return
	var cell := _cell_size()
	var origin := _cell_origin()
	var want := [floori((view.position.x - origin.x) / cell.x) - 1, floori((view.position.y - origin.y) / cell.y) - 1,
		ceili((view.end.x - origin.x) / cell.x) + 1, ceili((view.end.y - origin.y) / cell.y) + 1]
	if not _built.is_empty() and want[0] >= _built[0] and want[1] >= _built[1] \
			and want[2] <= _built[2] and want[3] <= _built[3]:
		return
	if not _built.is_empty():
		want = [mini(want[0], _built[0]), mini(want[1], _built[1]), maxi(want[2], _built[2]), maxi(want[3], _built[3])]
	_build(want)


## The board's cells: columns 0..w-1, rows 0..h-1.
func size() -> Vector2i:
	return Vector2i(int(_board.size[0]), int(_board.size[1]))


## Whether cell (col, row) holds a prop: outside the board and its lane, at the fill rate.
func prop_at(col: int, row: int) -> int:
	var s := size()
	var dist := maxi(maxi(-col, col - (s.x - 1)), maxi(-row, row - (s.y - 1)))
	if dist <= LANE or _props.is_empty(): return -1
	var h := hash([_salt, col, row]) & 0xFFFFFF
	if float(h & 0xFFFF) / 65535.0 >= FILL: return -1
	return (h >> 16) % _props.size()


func _build(want: Array) -> void:
	_built = want
	if not _screen.by_path.has(ROOT):
		_add_group(ROOT, "")
		# Just above the screen's background (its first child), beneath everything it records.
		_screen.move_child(_screen.by_path[ROOT], 1)
		_add_group(FLOOR, ROOT)
		_add_group(PROPS, ROOT)
	var m: Array = _board.container_matrix
	var grid := float(_board.grid)
	# Floor copies at whole-cell steps no larger than the floor itself (the board's own floor
	# is copy 0, 0), so neighbouring copies overlap on the same pattern and leave no gap.
	var step := _floor_step()
	for by in range(floori(float(want[1]) / step.y) - 1, floori(float(want[3]) / step.y) + 1):
		for bx in range(floori(float(want[0]) / step.x) - 1, floori(float(want[2]) / step.x) + 1):
			var path := "%s/@0#%d_%d" % [FLOOR, bx, by]
			if (bx == 0 and by == 0) or _screen.by_path.has(path): continue
			var local := Vector2(bx * step.x, by * step.y) * grid
			var at := [m[0], m[1], m[2], m[3], m[4] + m[0] * local.x + m[2] * local.y, m[5] + m[1] * local.x + m[3] * local.y]
			_add_piece(path, FLOOR, at, _floor_art)
	# Props in row order, top row first, so a lower row's tall art overlaps the one above (as
	# the board's rows do): a prop added later goes to its place in that order.
	var group: Node = _screen.by_path[PROPS]
	for row in range(want[1], want[3] + 1):
		for col in range(want[0], want[2] + 1):
			var path := "%s/@0#%d_%d" % [PROPS, col, row]
			if _screen.by_path.has(path): continue
			var k := prop_at(col, row)
			if k < 0: continue
			_add_piece(path, PROPS, cell_matrix(Vector2(col, row)), _props[k])
			_screen.by_path[path].set_meta("surround_cell", "%d,%d" % [col, row])
			_order.append(Vector2i(col, row))
	_order.sort_custom(func(a: Vector2i, b: Vector2i): return a.y < b.y or (a.y == b.y and a.x < b.x))
	for i in _order.size():
		var node: Node = _screen.by_path["%s/@0#%d_%d" % [PROPS, _order[i].x, _order[i].y]]
		if node.get_index() != i: group.move_child(node, i)


## Where cell (col, row) lies on the stage (GameBoard.cell_matrix on the extended grid).
func cell_matrix(cell: Vector2) -> Array:
	var m: Array = _board.container_matrix
	var local := Vector2(float(_board.excursion[0]), float(_board.excursion[1])) + cell * float(_board.grid)
	return [m[0], m[1], m[2], m[3], m[4] + m[0] * local.x + m[2] * local.y, m[5] + m[1] * local.x + m[3] * local.y]


## Whole cells the floor bitmap covers from the grid's origin (its image starts there). Its
## rendered image, not its render bounds: the render was clipped at the stage's bottom edge
## (510), so the image is 15.5 cells tall while the bounds say 16.9.
func _floor_step() -> Vector2i:
	var pixels: Array = _floor_art.get("pixel_size", [])
	var cell := _cell_size()
	if pixels.size() < 2: return size()
	var extent := Vector2(float(pixels[0]), float(pixels[1])) / float(_floor_art.get("scale", 1.0))
	return Vector2i(maxi(1, floori(extent.x / cell.x + 0.01)), maxi(1, floori(extent.y / cell.y + 0.01)))


func _cell_origin() -> Vector2:
	var at := cell_matrix(Vector2.ZERO)
	return Vector2(at[4], at[5])


func _cell_size() -> Vector2:
	var m: Array = _board.container_matrix
	return Vector2(float(m[0]), float(m[3])) * float(_board.grid)


func _add_group(path: String, parent: String) -> void:
	_screen.add_node({"path": path, "parent": parent, "stage_matrix": [1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
		"role": "group", "kind": "movie_clip", "effective_visible": true, "still": true})
	_unreported(path)


func _add_piece(path: String, parent: String, at: Array, art: Dictionary) -> void:
	var rec: Dictionary = _screen.add_node({"path": path, "parent": parent, "stage_matrix": at,
		"role": "piece", "kind": "movie_clip", "effective_visible": true, "still": true}, art)
	for shown: Dictionary in rec.get("art", []):
		shown["modulate"] = Color(DIM, DIM, DIM)
	_unreported(path)


## Not part of the original's display list: comparison dumps and the inspector skip it.
func _unreported(path: String) -> void:
	var node: Node2D = _screen.by_path.get(path)
	if node != null:
		node.remove_meta("swf_path")
		node.set_meta("swf_art", true)
