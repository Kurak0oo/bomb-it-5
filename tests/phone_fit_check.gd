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
## The HUD's top bar (C6-H1, scripts/ui/phone_hud.gd; owner's option A): a bar along the top of
## the safe area that the board stays below; the robots' panels, LEVEL / TIME and PAUSE drawn
## inside it at one scale, seats 1-2 left of the centred LEVEL / TIME, seats 3-4 right, PAUSE at
## the right end, none overlapping another or the board; PAUSE's hit area goes with its art.
## The stick and bomb button (C6-T2, scripts/ui/touch_controls.gd; owner's option A): drawn in
## the safe area's bottom-left and bottom-right corners below the bar, the touch input's areas
## around them (`configure`), clear of the board where the window is 16:9 or wider; a finger on
## the button holds it, a drag on the stick moves the knob and gives a direction, and the
## areas clear while the pause screen shows. The original shape has no controls and no areas.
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
## The owner's option A (2026-12-16): the mockup's bar is 88 px of a 720 px safe height.
const MOCKUP_BAR := 88.0 / 720.0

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
		if index == 1 or index == 0: await _click_pause(String(pg.SCREENS[index][0]))
		if index == 1: await _touch_controls()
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
		_expect(not swf.has_meta("touch_controls") and float(pg.app.game.touch.stick_radius) == 0.0
			and not pg.app.game.touch.bomb_area.has_area(), "Original: no touch controls or areas")
		_expect(not swf.has_meta("phone_hud") and swf._records.all(func(r): return not r.has("phone")),
			"Original: the HUD stays in its column")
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
	var bar: Rect2 = swf.top_bar
	_expect(absf(bar.position.y - safe.position.y) <= EPS and absf(bar.size.x - safe.size.x) <= EPS
		and absf(bar.size.y / safe.size.y - MOCKUP_BAR) <= 0.01,
		"%s: the HUD bar runs along the safe area's top at the mockup's height (%s in %s)" % [label, bar, safe])
	var below := Rect2(safe.position.x, bar.end.y, safe.size.x, safe.end.y - bar.end.y)
	_expect(absf(shown.size.y - below.size.y) <= EPS or absf(shown.size.x - below.size.x) <= EPS,
		"%s: the board fills the safe height below the bar, or the width (%s in %s)" % [label, shown.size, below.size])
	_expect(shown.position.y >= bar.end.y - EPS, "%s: the board stays below the bar" % label)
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
	_check_hud(label, swf, shown)
	_check_controls(label, swf, shown, size)


## The HUD's elements where their nodes now draw, in window pixels, from each node's own
## transform and its recorded bounds (moved with the clip by its controller).
func _check_hud(label: String, swf: Node2D, board: Rect2) -> void:
	var bar: Rect2 = swf.top_bar
	var hud_ctl = swf.get_meta("controller")
	var panels: Array = hud_ctl._uiArr
	_expect(swf.has_meta("phone_hud") and panels.size() == 4, "%s: a phone HUD over four seats" % label)
	var seats: Array[Rect2] = []
	for panel in panels:
		seats.append(_drawn(swf, swf._by_name.get(panel, {})))
	var hud_path := AppScript._hud_path(swf)
	var block := Rect2()
	var pause := Rect2()
	var pause_rec := {}
	for entry: Dictionary in swf.layout.nodes:
		if entry.get("parent", "") != hud_path or not entry.get("render_bounds") is Array: continue
		var name := String(entry.path).get_file()
		if name.begins_with("robotUI") or entry.get("kind", "") == "bitmap": continue
		var rec := _rec_named(swf, entry)
		var r := _drawn(swf, rec)
		if name == "pause":
			pause = r
			pause_rec = rec
		else:
			block = r if not block.has_area() else block.merge(r)
	var all: Array[Rect2] = seats.duplicate()
	all.append_array([block, pause])
	for i in all.size():
		_expect(all[i].has_area() and bar.grow(EPS).encloses(all[i]),
			"%s: HUD element %d draws inside the bar (%s in %s)" % [label, i, all[i], bar])
		_expect(not all[i].grow(-EPS).intersects(board), "%s: HUD element %d keeps off the board" % [label, i])
		for j in range(i + 1, all.size()):
			_expect(not all[i].grow(-EPS).intersects(all[j].grow(-EPS)),
				"%s: HUD elements %d and %d do not overlap (%s, %s)" % [label, i, j, all[i], all[j]])
	_expect(seats[0].end.x <= seats[1].position.x + EPS and seats[1].end.x <= block.position.x + EPS
		and block.end.x <= seats[2].position.x + EPS and seats[2].end.x <= seats[3].position.x + EPS
		and seats[3].end.x <= pause.position.x + EPS,
		"%s: seats 1-2, LEVEL / TIME, seats 3-4, PAUSE from left to right" % label)
	_expect(absf(block.get_center().x - bar.get_center().x) <= 2.0 * EPS,
		"%s: LEVEL / TIME is centred on the bar (%s, %s)" % [label, block.get_center().x, bar.get_center().x])
	_expect(bar.end.x - pause.end.x < bar.size.y * 0.25, "%s: PAUSE sits at the bar's right end" % label)
	var heights := seats.map(func(r: Rect2): return snappedf(r.size.y, 0.5))
	_expect(heights.all(func(h): return absf(h - heights[0]) <= 1.0) and seats[0].size.y >= bar.size.y * 0.7,
		"%s: every panel draws at one height that fills the bar (%s)" % [label, heights])
	var hit: Control = pause_rec.get("hit")
	var to_window: Transform2D = swf.transform * swf.get_global_transform().affine_inverse()
	var hit_rect: Rect2 = to_window * hit.get_global_rect() if hit != null else Rect2()
	_expect(hit != null and hit_rect.has_point(pause.get_center()) and pause.grow(EPS * 2.0).encloses(hit_rect.grow(-EPS * 4.0)),
		"%s: PAUSE's hit area is over its art (%s, %s)" % [label, hit_rect, pause])


func _check_controls(label: String, swf: Node2D, board: Rect2, size: Vector2) -> void:
	var controls = swf.get_meta("touch_controls") if swf.has_meta("touch_controls") else null
	if not _expect(is_instance_valid(controls) and controls.is_inside_tree(), "%s: touch controls show" % label):
		return
	var touch = pg.app.game.touch
	var safe := SafeArea.rect(pg.viewport)
	var bar: Rect2 = swf.top_bar
	var below := Rect2(safe.position.x, bar.end.y, safe.size.x, safe.end.y - bar.end.y)
	var stick := Rect2(controls.stick_center - Vector2.ONE * controls.stick_radius, Vector2.ONE * controls.stick_radius * 2.0)
	var button := Rect2(controls.bomb_center - Vector2.ONE * controls.bomb_radius, Vector2.ONE * controls.bomb_radius * 2.0)
	_expect(touch.stick_center == controls.stick_center and is_equal_approx(touch.stick_radius, controls.stick_radius),
		"%s: the touch input's stick is the drawn one" % label)
	_expect(below.grow(EPS).encloses(stick) and below.grow(EPS).encloses(button),
		"%s: both controls draw inside the safe area below the bar (%s, %s in %s)" % [label, stick, button, below])
	_expect(stick.end.x < safe.get_center().x and button.position.x > safe.get_center().x
		and stick.end.y >= safe.end.y - safe.size.y * 0.1 and button.end.y >= safe.end.y - safe.size.y * 0.12,
		"%s: the stick sits bottom-left, the button bottom-right" % label)
	var stick_area: Rect2 = touch.stick_area
	var bomb_area: Rect2 = touch.bomb_area
	_expect(stick_area.grow(EPS).encloses(stick.intersection(below)) and bomb_area.grow(EPS).encloses(button),
		"%s: each touch area covers its control (%s, %s)" % [label, stick_area, bomb_area])
	_expect(below.grow(EPS).encloses(stick_area) and below.grow(EPS).encloses(bomb_area)
		and not stick_area.intersects(bomb_area), "%s: the touch areas stay below the bar, apart" % label)
	if size.x / size.y >= 16.0 / 9.0 - 0.01:
		_expect(not stick.grow(-EPS).intersects(board) and not button.grow(-EPS).intersects(board),
			"%s: the controls stay clear of the board (%s, %s, %s)" % [label, stick, button, board])


## On 16:9: a finger on the button holds it (the button lights up), a drag on the stick moves
## the knob toward the finger and gives that direction; the pause screen clears the areas.
func _touch_controls() -> void:
	var swf: Node2D = pg.app._game_swf
	var controls = swf.get_meta("touch_controls")
	var touch = pg.app.game.touch
	await _finger(0, controls.bomb_center, true)
	_expect(touch.bomb_held() and controls._drawn.size() == 3 and controls._drawn[2] == true,
		"16:9: a finger on the button holds it and the button draws held")
	await _finger(0, controls.bomb_center, false)
	_expect(not touch.bomb_held(), "16:9: lifting the finger lets the button go")
	var right: Vector2 = controls.stick_center + Vector2(controls.stick_radius * 0.8, 0.0)
	await _finger(1, controls.stick_center, true)
	var drag := InputEventScreenDrag.new()
	drag.index = 1
	drag.position = right
	pg._push_to_app(drag)
	await pg.step(1)
	await process_frame
	_expect(touch.direction() == Vector2.RIGHT and (controls._drawn[0] as Vector2).x > controls.stick_radius * 0.5,
		"16:9: a drag right on the stick goes right and moves the knob (%s, %s)" % [touch.direction(), controls._drawn[0]])
	await _finger(1, right, false)
	_expect(touch.direction() == Vector2.ZERO and controls._drawn[0] == Vector2.ZERO,
		"16:9: releasing the stick stops and centres the knob")
	# (The controls' own handler: the game's signal would also open the pause screen.)
	_expect(pg.app.game.pause_changed.is_connected(controls._paused), "16:9: the controls follow the pause")
	controls._paused(true)
	_expect(not touch.bomb_area.has_area() and not touch.stick_area.has_area(), "16:9: the pause screen clears the touch areas")
	controls._paused(false)
	_expect(touch.bomb_area.has_area() and touch.stick_area.has_area(), "16:9: resuming restores them")
	# A gameplay screen replacing this one (a retry) sets its own areas before this one goes:
	# this one leaving must not clear them; the new one leaving does.
	_expect(controls._icon.texture != null, "16:9: the button shows the board's bomb")
	var Controls: GDScript = controls.get_script()
	var made := Time.get_ticks_usec()
	var next: Node2D = Controls.new(swf, pg.app.game)
	controls.get_parent().add_child(next)
	made = Time.get_ticks_usec() - made
	_expect(made < 50000, "16:9: making the controls takes no pack parse (%d us)" % made)
	var parent: Node = controls.get_parent()
	parent.remove_child(controls)
	_expect(touch.bomb_area.has_area() and touch.stick_center == next.stick_center,
		"16:9: the old controls leaving keep the new controls' areas")
	parent.remove_child(next)
	_expect(not touch.bomb_area.has_area(), "16:9: the last controls leaving clear the areas")
	next.free()
	parent.add_child(controls)
	parent.move_child(controls, swf.get_index() + 1)
	_expect(touch.bomb_area.has_area(), "16:9: the controls coming back set their areas again")


func _finger(index: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	pg._push_to_app(event)
	# The app (and so the controls' drawing) runs on game frames only in the playground.
	await pg.step(1)
	await process_frame


## A press and release on the middle of PAUSE where it now draws starts the round's pause
## (`gamePause` waits 100 ms: Game `pause_after`); the pause is then called off for the next shape.
func _click_pause(label: String) -> void:
	var swf: Node2D = pg.app._game_swf
	var at := Vector2.ZERO
	for rec: Dictionary in swf._records:
		if String(rec.path).get_file() == "pause" and rec.hit != null:
			at = (swf.transform * swf.get_global_transform().affine_inverse() * rec.hit.get_global_rect()).get_center()
	var game = pg.app.game
	for pressed in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = pressed
		click.position = at
		click.global_position = at
		pg._push_to_app(click)
		await process_frame
	_expect(at != Vector2.ZERO and (game.paused or int(game.pause_after) >= 0),
		"%s: a click on PAUSE where it draws pauses the round (at %s)" % [label, at])
	game.pause_after = -1
	await process_frame


## The record of a HUD child, found by its entry (the loading screen renames the HUD's path).
func _rec_named(swf: Node2D, entry: Dictionary) -> Dictionary:
	var hud := AppScript._hud_path(swf)
	var parents := [hud, hud.get_base_dir().path_join("@0#0")]
	var name := String(entry.path).get_file()
	for rec: Dictionary in swf._records:
		if String(rec.path).get_file() == name and String(rec.path).get_base_dir() in parents: return rec
	return {}


func _drawn(swf: Node2D, rec: Dictionary) -> Rect2:
	if rec.is_empty(): return Rect2()
	var entry: Dictionary = rec.entry
	var m: Array = entry.stage_matrix
	var b: Array = entry.render_bounds
	var moved: Vector2 = (rec.static as Transform2D).origin - Vector2(m[4], m[5])
	var bounds := Rect2(Vector2(b[0], b[1]) + moved, Vector2(b[2] - b[0], b[3] - b[1]))
	var node: Node2D = rec.node
	var to_window: Transform2D = swf.transform * swf.get_global_transform().affine_inverse() * node.get_global_transform()
	return to_window * ((rec.static as Transform2D).affine_inverse() * bounds)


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
