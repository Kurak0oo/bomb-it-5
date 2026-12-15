extends SceneTree
## Phone fit of the gameplay screen (checkpoint 6, C6-V1, #95; scripts/app.gd `_phone_fit`,
## scripts/ui/swf_screen.gd `focus`): in every playground phone shape the board's cells, as the
## live board container places them, show whole inside the safe area at one uniform scale that
## fills the safe height (or width), centred on the window where the safe area allows; the
## window around them shows the screen's background, not the letterbox, and the HUD's frame
## bitmap is hidden. The original shape keeps the original fit, letterbox and frame.
## The surround (C6-V2, scripts/ui/game_surround.gd): the set's floor covers the whole window,
## and only the set's fixed props stand beyond the one-cell lane round the board, dimmed, the
## same cells every time, none reported as original nodes.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/phone_fit_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const AppScript := preload("res://scripts/app.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const GameSurround := preload("res://scripts/ui/game_surround.gd")
const SEED := 4242
const EPS := 1.01
## The owner's option A (2026-12-15): one cell of bare floor round the board's wall ring.
const OWNER_LANE := 1

var pg = null
var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	for index in [1, 2, 3, 4, 0]:
		await pg.set_screen(index, true)
		pg.set_playing(false)
		pg.start_round(1, String(StageSets.available_sets()[0]), "arcade")
		await pg.step(40)
		await process_frame
		_check_shape(index)
	print("%s: %d phone fit checks" % ["PASS" if failures == 0 else "FAIL", checks if failures == 0 else failures])
	pg.queue_free()
	for wait in 10:
		await process_frame
	quit(0 if failures == 0 else 1)


func _check_shape(index: int) -> void:
	var label := String(pg.SCREENS[index][0])
	var size := Vector2(pg.viewport.size)
	var swf: Node2D = pg.app._game_swf if is_instance_valid(pg.app) else null
	if not _expect(is_instance_valid(swf) and swf.is_inside_tree(), "%s: a round is on the gameplay screen" % label):
		return
	var layout: Dictionary = swf.layout
	var frame := _frame_bitmap(swf)
	_expect(not frame.is_empty(), "%s: the HUD has a frame bitmap" % label)
	var letterbox: Node2D = swf.get_node("Letterbox")
	_expect(is_equal_approx(swf.scale.x, swf.scale.y), "%s: one uniform scale (%s)" % [label, swf.scale])
	if index == 0:
		_expect(swf.focus == Rect2() and SafeArea.override == null, "Original: no phone fit")
		_expect(swf.scale.is_equal_approx(Vector2.ONE) and swf.position == Vector2.ZERO,
			"Original: the stage at 1:1 from the origin (%s, %s)" % [swf.scale, swf.position])
		_expect(letterbox.visible, "Original: the letterbox stays")
		_expect(bool(frame.get("shown", false)), "Original: the HUD frame bitmap shows")
		_expect(not swf.has_meta("surround") and not swf.by_path.has(GameSurround.ROOT), "Original: no surround")
		return
	var k: float = swf.scale.x
	# The cells where the live board container draws them, in window pixels.
	var board: Dictionary = layout.board
	var container: Node2D = swf.node_for(board.container)
	# The screen fills the app, which fills the view: the screen's own transform is the window's.
	var to_window := swf.transform * swf.get_global_transform().affine_inverse() * container.get_global_transform()
	var grid := float(board.grid)
	var first: Vector2 = to_window * Vector2(float(board.excursion[0]), float(board.excursion[1]))
	var last: Vector2 = to_window * (Vector2(float(board.excursion[0]), float(board.excursion[1]))
		+ Vector2(float(board.size[0]), float(board.size[1])) * grid)
	var cells := Rect2(first, last - first)
	var safe := SafeArea.rect(pg.viewport)
	_expect(cells.position.x >= safe.position.x - EPS and cells.end.x <= safe.end.x + EPS
		and cells.position.y >= safe.position.y - EPS and cells.end.y <= safe.end.y + EPS,
		"%s: every cell shows inside the safe area (%s in %s)" % [label, cells, safe])
	var focus: Rect2 = swf.focus
	_expect(focus.has_area() and focus == AppScript.board_focus(layout),
		"%s: the focus is the board's (%s)" % [label, focus])
	var shown := Rect2(swf.position + focus.position * k, focus.size * k)
	_expect(absf(shown.size.y - safe.size.y) <= EPS or absf(shown.size.x - safe.size.x) <= EPS,
		"%s: the board fills the safe height or width (%s in %s)" % [label, shown.size, safe.size])
	_expect(shown.position.y >= safe.position.y - EPS and shown.end.y <= safe.end.y + EPS,
		"%s: the board's drawn top and bottom stay inside the safe area" % label)
	var centred := absf(shown.get_center().x - size.x * 0.5) <= EPS
	var clamped := absf(shown.position.x - safe.position.x) <= EPS or absf(shown.end.x - safe.end.x) <= EPS
	_expect(centred or clamped, "%s: the board is centred, or pushed in from the notch (%s)" % [label, shown])
	_expect(cells.size.x > 0.0 and is_equal_approx(cells.size.x / cells.size.y,
		float(board.size[0]) / float(board.size[1])), "%s: cells stay square" % label)
	_expect(not letterbox.visible, "%s: no letterbox" % label)
	var view: Rect2 = swf.view_rect
	_expect(Rect2(swf.position + view.position * k, view.size * k).is_equal_approx(Rect2(Vector2.ZERO, size)),
		"%s: the background covers the whole window" % label)
	_expect(not bool(frame.get("shown", true)), "%s: the HUD frame bitmap is hidden" % label)
	_check_surround(label, swf)


func _check_surround(label: String, swf: Node2D) -> void:
	if not _expect(swf.has_meta("surround"), "%s: the board has a surround" % label): return
	var surround = swf.get_meta("surround")
	if not surround.has_art():
		print("SKIP: %s surround art (local pack missing)" % label)
		return
	var board: Dictionary = swf.layout.board
	var size := Vector2i(int(board.size[0]), int(board.size[1]))
	var floor_art: Dictionary = surround._floor_art
	var extent := Vector2(floor_art.pixel_size[0], floor_art.pixel_size[1]) / float(floor_art.scale)
	var offset := Vector2(floor_art.pixel_origin[0], floor_art.pixel_origin[1]) / float(floor_art.scale) \
		- Vector2(floor_art.at[4], floor_art.at[5])
	var floors: Array[Rect2] = [Rect2(Vector2(board.container_matrix[4], board.container_matrix[5]) + offset, extent)]
	var props := 0
	var lane_ok := true
	var fixed_ok := true
	var dim_ok := true
	var reported := 0
	var placed: Array = []
	var root: Node2D = swf.by_path.get(GameSurround.ROOT)
	_expect(root != null and root.get_index() == 1, "%s: the surround lies just above the background" % label)
	for rec: Dictionary in swf._records:
		var path := String(rec.path)
		if not path.begins_with(GameSurround.ROOT + "/"): continue
		if rec.node.has_meta("swf_path"): reported += 1
		for art: Dictionary in rec.art:
			if art.get("modulate", Color.WHITE) != Color(GameSurround.DIM, GameSurround.DIM, GameSurround.DIM): dim_ok = false
		if path.begins_with(GameSurround.FLOOR + "/"):
			floors.append(Rect2((rec.static as Transform2D).origin + offset, extent))
		elif path.begins_with(GameSurround.PROPS + "/"):
			props += 1
			var cell: PackedStringArray = path.get_file().trim_prefix("@0#").split("_")
			var col := int(cell[0])
			var row := int(cell[1])
			placed.append([rec.node.get_index(), row, col])
			var dist := maxi(maxi(-col, col - (size.x - 1)), maxi(-row, row - (size.y - 1)))
			if dist <= OWNER_LANE: lane_ok = false
			var at: Transform2D = rec.static
			var expected: Array = surround.cell_matrix(Vector2(col, row))
			if not at.origin.is_equal_approx(Vector2(expected[4], expected[5])): lane_ok = false
			var file := String(rec.art[0].file) if not rec.art.is_empty() else ""
			if not surround._props.any(func(t): return file.ends_with(String(t.file).get_file())): fixed_ok = false
	_expect(props > 0, "%s: props stand round the board (%d)" % [label, props])
	placed.sort()
	var ordered := true
	for i in range(1, placed.size()):
		if placed[i][1] < placed[i - 1][1] or (placed[i][1] == placed[i - 1][1] and placed[i][2] < placed[i - 1][2]): ordered = false
	_expect(ordered, "%s: props draw row by row, top first, so lower rows overlap upper ones" % label)
	_expect(lane_ok, "%s: every prop is on its own cell beyond the lane" % label)
	_expect(fixed_ok, "%s: every prop is one of the set's fixed props" % label)
	_expect(dim_ok, "%s: the surround's art is dimmed" % label)
	_expect(reported == 0, "%s: no surround node is reported as an original node (%d)" % [label, reported])
	var view: Rect2 = swf.view_rect
	var uncovered := 0
	for y in range(0, 41):
		for x in range(0, 41):
			var point := view.position + view.size * Vector2(x, y) / 40.0
			point = point.clamp(view.position + Vector2.ONE * 0.5, view.end - Vector2.ONE * 0.5)
			if not floors.any(func(r: Rect2): return r.has_point(point)): uncovered += 1
	_expect(uncovered == 0, "%s: the floor covers the whole window (%d of 1681 points bare)" % [label, uncovered])
	# The same cells every time: a fresh surround over the same view places the same props.
	var stand_in := Node2D.new()
	var again = GameSurround.new(stand_in, board, {"pieces": {}, "tiles": {}}, &"birthday_party")
	again._props = surround._props
	again._salt = surround._salt
	var same := true
	for row in range(-4, size.y + 4):
		for col in range(-8, size.x + 8):
			if again.prop_at(col, row) != surround.prop_at(col, row): same = false
	stand_in.free()
	_expect(same, "%s: the props' cells do not change between builds" % label)
	# A wider window (a resize) adds cells beside the ones built, in drawing order, and takes
	# none away.
	var before: int = swf.by_path.get(GameSurround.PROPS).get_child_count()
	var cell_w := float(board.grid) * float(board.container_matrix[0])
	surround.update(view.grow_individual(6.0 * cell_w, cell_w, 6.0 * cell_w, cell_w))
	var group: Node = swf.by_path.get(GameSurround.PROPS)
	var rows_cols: Array = []
	for child: Node in group.get_children():
		var parts: PackedStringArray = String(child.get_meta("surround_cell", "")).split(",")
		if parts.size() == 2: rows_cols.append([int(parts[1]), int(parts[0])])
	var sorted := rows_cols.duplicate()
	sorted.sort()
	_expect(group.get_child_count() > before and rows_cols.size() == group.get_child_count() and rows_cols == sorted,
		"%s: a wider window adds props in drawing order (%d -> %d)" % [label, before, group.get_child_count()])


## The HUD's frame bitmap, found by its instance name: the loading screen renames the HUD's
## path while it shows (`add_ui_child`), so its record no longer sits under the layout path.
func _frame_bitmap(swf: Node2D) -> Dictionary:
	var hud := AppScript._hud_path(swf)
	for entry: Dictionary in swf.layout.nodes:
		if entry.get("parent", "") == hud and entry.get("kind", "") == "bitmap":
			for rec: Dictionary in swf._records:
				if rec.entry.get("name", "") == entry.get("name", "") and rec.entry.get("kind", "") == "bitmap":
					return rec
	return {}


func _expect(ok: bool, message: String) -> bool:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL: " + message)
	return ok
