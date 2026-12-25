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
## The menus and other screens (C6-M1, scripts/ui/swf_screen.gd `cover`; owner's option B): the
## stage shows whole, as large as fits, centred in the safe area; only the screen's background
## clips are enlarged evenly about the stage's centre to cover the whole window (the title's opaque sky, not the menu scene under
## it; never the unlock tip or settings' clear full-stage shape), their art resampled at the size
## they show, with no letterbox and no button among them. The pause and loading screens' copies
## of the gameplay screen's board and HUD stay hidden under theirs. The original shape: no cover.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/phone_fit_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const AppScript := preload("res://scripts/app.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const GameSurround := preload("res://scripts/ui/game_surround.gd")
const SwfScreen := preload("res://scripts/ui/swf_screen.gd")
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
		await _check_menus(index)
		var start: int = pg.runner.frame
		pg.start_round(1, String(StageSets.available_sets()[0]), "arcade")
		await pg.step(40)
		await process_frame
		_check_shape(index)
		if index in [1, 0]: await _check_input(index, start)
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
	_check_reach(label, controls, touch, board)


## The touch areas reach no board cell beyond the drawn control, at every saved size
## (review of 881f49b..19cbe56, #95: at L on 16:9 a finger on the board moved the robot).
func _check_reach(label: String, controls, touch, board: Rect2) -> void:
	var TouchControls = controls.get_script()
	for size_id: StringName in [&"s", &"m", &"l"]:
		TouchControls.apply_settings(size_id, size_id, 100)
		controls.layout()
		var stick := Rect2(controls.stick_center - Vector2.ONE * controls.stick_radius, Vector2.ONE * controls.stick_radius * 2.0)
		var button := Rect2(controls.bomb_center - Vector2.ONE * controls.bomb_radius, Vector2.ONE * controls.bomb_radius * 2.0)
		var stick_on_board: Rect2 = touch.stick_area.intersection(board)
		var bomb_on_board: Rect2 = touch.bomb_area.intersection(board)
		# Where a drawn control clears the board, its area reaches no cell; where it overlaps
		# the board (the 4:3 tablet, owner-accepted in C6-T2), not sideways past the control.
		var stick_ok: bool = not stick_on_board.has_area() if not stick.grow(-EPS).intersects(board) \
			else stick_on_board.end.x <= stick.end.x + EPS
		var bomb_ok: bool = not bomb_on_board.has_area() if not button.grow(-EPS).intersects(board) \
			else bomb_on_board.position.x >= button.position.x - EPS
		_expect(stick_ok and bomb_ok,
			"%s, size %s: the touch areas reach the board only as far as the drawn controls (%s, %s, %s)"
			% [label, size_id, touch.stick_area, touch.bomb_area, board])
		# A finger on the first cell column, level with the stick, starts nothing.
		var cell := Vector2(board.position.x + 2.0, controls.stick_center.y)
		if not stick.has_point(cell):
			_expect(not touch.stick_area.has_point(cell), "%s, size %s: a finger on the board's edge cell misses the stick (%s)"
				% [label, size_id, cell])
		var case := "%s, size %s" % [label, size_id]
		_check_disc(case + " stick", touch, board, stick, touch.stick_area, true)
		_check_disc(case + " bomb", touch, board, button, touch.bomb_area, false)
		if pg.viewport.size == Vector2i(960, 720) and size_id == &"l":
			# Exact review probes from #95, C6-R3.
			_check_miss(case + " review", touch, Vector2(209.33, 401.25))
			_check_miss(case + " review", touch, Vector2(770.07, 464.06))
	TouchControls.apply_settings(&"m", &"m", 100)
	controls.layout()


func _contact(touch, point: Vector2, pressed: bool) -> bool:
	var event := InputEventScreenTouch.new()
	event.position = point
	event.pressed = pressed
	return touch.handle(event)


func _check_miss(label: String, touch, point: Vector2) -> void:
	var used := _contact(touch, point, true)
	_expect(not used and not touch.stick_held() and not touch.bomb_held() and touch.direction() == Vector2.ZERO,
		"%s: board press %s must fall through (direction %s, bomb %s)" % [label, point, touch.direction(), touch.bomb_held()])
	_contact(touch, point, false)


func _check_disc(label: String, touch, board: Rect2, square: Rect2, area: Rect2, stick: bool) -> void:
	var center := square.get_center()
	var radius := square.size.x * 0.5
	var inward := Vector2.RIGHT if stick else Vector2.LEFT
	# On wide screens probe the nearest board edge when the whole square clears it.
	var inside := board.grow(-1.0)
	var edge := center + inward * (radius - 1.0)
	for y in [-radius - 1.0, -radius + 1.0, radius - 1.0]:
		var point := Vector2(edge.x, center.y + y).clamp(inside.position, inside.end)
		_check_miss(label, touch, point)
	var points := [center]
	if board.has_point(edge):
		points.append(edge)
	# The outer side still grabs a thumb beyond the visible ring.
	var reach := center - inward * (radius + 2.0)
	_expect(area.has_point(reach) and not board.has_point(reach), label + ": off-board reach")
	points.append(reach)
	for point: Vector2 in points:
		var used := _contact(touch, point, true)
		var held: bool = touch.stick_held() if stick else touch.bomb_held()
		_expect(used and held, "%s: press at %s captures" % [label, point])
		if stick and point == edge:
			_expect(touch.direction() == inward, label + ": board overlap steers")
		if point == reach:
			var drag := InputEventScreenDrag.new()
			drag.position = Vector2(board.get_center().x, center.y)
			_expect(touch.handle(drag) and (touch.direction() == inward if stick else touch.bomb_held()),
				label + ": drag onto board stays captured")
			point = drag.position
		_expect(_contact(touch, point, false) and not touch.stick_held() and not touch.bomb_held()
			and touch.direction() == Vector2.ZERO, label + ": release clears capture")


## start_round queues START at _late, flushed by _later on that same window frame.
## CaseRunner.step counts from the next frame. Only pg.step advances the paused app.
## Game.firstMapLoadOver / reMapLoadOver install controllers with the robots, before
## gameStartHandler closes LoadingMapUI. Use the recording as in transition_timing_check.
func _check_input(index: int, start: int) -> void:
	var label := String(pg.SCREENS[index][0])
	var timeline: Dictionary = SwfScreen.layout_of(&"loading_map").timeline
	var install := int(timeline.opened_after_input + timeline.game_schedule.robots)
	var close := int(timeline.opened_after_input + timeline.closed_index)
	var game = pg.app.game
	_expect(pg.journal[-1].kind == "start_round" and pg.journal[-1].frame == start,
		label + ": START lands before the first step")
	await _check_blocked(label, index, start, 40)
	await pg.step(install - 1 - 40)
	await _check_blocked(label, index, start, install - 1)
	await pg.step(1)
	_check_phase(label, start, install, true, true)
	_check_idle(label + " at install")
	await _click_pause(label)
	if index == 1:
		_check_stick(label, true)
		await _touch_controls(start, close)
		await _check_pause_cover()
	else:
		await pg.step(close - install - 1)
		_check_phase(label, start, close - 1, true, true)
		await pg.step(1)
		_check_phase(label, start, close, true, false)
		await pg.step(1)
		_expect(game.state.tick == 1, label + ": first tick after close")
		_check_idle(label + " after close")


func _check_phase(label: String, start: int, step: int, live: bool, covered: bool) -> void:
	var game = pg.app.game
	var loading = null
	for child in pg.app.screen.get_children():
		if child is SwfScreen and child.screen_name == &"loading_map" and child.is_visible_in_tree():
			loading = child
	var sample := "%s step %d" % [label, step]
	_expect(pg.runner.frame == start + step and game.state.tick == 0, sample + ": before tick one")
	_expect(game._can_control() == live and game.map_loading == (not live), sample + ": listener state")
	_expect((loading != null) == covered and (not covered or (loading != null
		and loading._t == step - int(loading.layout.timeline.opened_after_input))), sample + ": map cover")


func _check_idle(label: String) -> void:
	var game = pg.app.game
	var touch = game.touch
	_expect(not game.paused and game.pause_after == -1, label + ": no pending pause")
	_expect(not touch.bomb_held() and game.scheduler._bomb_queues[&"human"]._pending.is_empty()
		and game.state.bombs.is_empty(), label + ": no held, queued or placed bomb")
	_expect(not touch.stick_held() and touch.direction() == Vector2.ZERO and touch.knob_offset() == Vector2.ZERO
		and game.scheduler._directions[&"human"] == Vector2.ZERO, label + ": no stick capture or movement")


func _check_blocked(label: String, index: int, start: int, step: int) -> void:
	_check_phase(label, start, step, false, true)
	var sample := "%s step %d" % [label, step]
	await _click_pause(sample, false)
	if index == 1:
		var controls = pg.app._game_swf.get_meta("touch_controls")
		_push_finger(0, controls.bomb_center, true)
		_check_idle(sample + " bomb down")
		_push_finger(0, controls.bomb_center, false)
		_check_idle(sample + " bomb up")
		_check_stick(sample, false)


## The original drawn-knob check follows the bomb gesture. Also test stick dispatch
## on the exact install step, before any more game frames have elapsed.
func _check_stick(label: String, live: bool) -> void:
	var game = pg.app.game
	var controls = pg.app._game_swf.get_meta("touch_controls")
	var right: Vector2 = controls.stick_center + Vector2(controls.stick_radius * 0.8, 0.0)
	_push_finger(1, controls.stick_center, true)
	_expect(game.touch.stick_held() == live, label + ": stick down at listener boundary")
	_push_drag(right)
	if live:
		_expect(game.touch.direction() == Vector2.RIGHT and game.scheduler._directions[&"human"] == Vector2.RIGHT,
			label + ": stick reaches scheduler at install")
	else:
		_check_idle(label + " drag")
	_push_finger(1, right, false)
	_check_idle(label + " stick up")


## On 16:9: a finger on the button holds it (the button lights up), a drag on the stick moves
## the knob toward the finger and gives that direction; the pause screen clears the areas.
func _touch_controls(start: int, close: int) -> void:
	var swf: Node2D = pg.app._game_swf
	var controls = swf.get_meta("touch_controls")
	var touch = pg.app.game.touch
	var game = pg.app.game
	var queue = game.scheduler._bomb_queues[&"human"]
	await _finger(0, controls.bomb_center, true)
	_expect(queue._pending == [&"down"], "16:9: only the live bomb down is queued")
	_expect(touch.bomb_held() and controls._drawn.size() == 3 and controls._drawn[2] == true,
		"16:9: a finger on the button holds it and the button draws held")
	await _finger(0, controls.bomb_center, false)
	_expect(queue._pending == [&"down", &"up"], "16:9: live release follows down")
	_expect(not touch.bomb_held(), "16:9: lifting the finger lets the button go")
	var right: Vector2 = controls.stick_center + Vector2(controls.stick_radius * 0.8, 0.0)
	await _finger(1, controls.stick_center, true)
	_check_phase("16:9", start, close - 1, true, true)
	_push_drag(right)
	await pg.step(1)
	await process_frame
	_check_phase("16:9", start, close, true, false)
	_expect(touch.direction() == Vector2.RIGHT and (controls._drawn[0] as Vector2).x > controls.stick_radius * 0.5,
		"16:9: a drag right on the stick goes right and moves the knob (%s, %s)" % [touch.direction(), controls._drawn[0]])
	await _finger(1, right, false)
	_expect(game.state.tick == 1 and game.state.bombs.size() == 1 and queue._pending.is_empty()
		and game.scheduler._directions[&"human"] == Vector2.ZERO and not game.paused and game.pause_after == -1,
		"16:9: first tick admits one bomb with no deferred movement or pause")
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
	_expect_art(controls._icon.texture != null, "16:9: the button shows the board's bomb")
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


func _push_drag(right: Vector2) -> void:
	var drag := InputEventScreenDrag.new()
	drag.index = 1
	drag.position = right
	pg._push_to_app(drag)


func _push_finger(index: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	pg._push_to_app(event)


func _finger(index: int, at: Vector2, pressed: bool) -> void:
	_push_finger(index, at, pressed)
	# The app (and so the controls' drawing) runs on game frames only in the playground.
	await pg.step(1)
	await process_frame


## A press and release on the middle of PAUSE where it now draws starts the round's pause
## (`gamePause` waits 100 ms: Game `pause_after`); the pause is then called off for the next shape.
func _click_pause(label: String, live := true) -> void:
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
		if not live: _check_idle(label + (" PAUSE down" if pressed else " PAUSE up"))
		await process_frame
	if not live:
		_expect(at != Vector2.ZERO, label + ": PAUSE has a hit position")
		_check_idle(label + " after click")
		return
	_expect(game.pause_after == game.PAUSE_DELAY_STEPS and not game.paused, label + ": full pause delay at install")
	_expect(at != Vector2.ZERO and (game.paused or int(game.pause_after) >= 0),
		"%s: a click on PAUSE where it draws pauses the round (at %s)" % [label, at])
	game.pause_after = -1
	await process_frame


## Each menu-like screen in this shape (C6-M1).
func _check_menus(index: int) -> void:
	var label := String(pg.SCREENS[index][0])
	var app = pg.app
	var opens := [[&"title", func(): app.show_title()], [&"menu", func(): app.show_main_menu()],
		[&"settings", func(): app.show_settings()], [&"character", func(): app.show_character_select()],
		[&"score", func(): app.show_score({"outcome": &"won", "result_score": 0,
			"actors": {&"human": {"lives": 3}}, "result_breakdown": {}})],
		[&"game_over", func(): app.show_end(false)]]
	for pair: Array in opens:
		(pair[1] as Callable).call()
		await pg.step(30)
		var swf: Node2D = null
		for child in app.screen.get_children():
			if child is Node2D and "screen_name" in child and child.screen_name == pair[0]: swf = child
		if not _expect(swf != null, "%s: the %s screen opens" % [label, pair[0]]): continue
		_check_cover("%s %s" % [label, pair[0]], swf, index != 0, Vector2(pg.viewport.size))
		var paths: PackedStringArray = swf.background_paths()
		match pair[0]:
			&"title": _expect_art(paths.size() > 2 and paths[-1].ends_with("/@1147"),
				"%s title: its background ends at the opaque sky @1147 (%s)" % [label, paths[-1] if paths.size() > 0 else ""])
			&"menu": _expect(paths.size() == 1 and paths[0].ends_with("/bg"), "%s menu: its background is bg (%s)" % [label, paths])
			&"settings": _expect(paths.size() == 1 and not paths[0].ends_with("/@711"),
				"%s settings: the clear full-stage @711 is not background (%s)" % [label, paths])
			&"score":
				var tip := false
				for path in paths: tip = tip or path.contains("UI_UNLOCK_TIP")
				_expect(paths.size() == 1 and not tip, "%s score: the unlock tip is not background (%s)" % [label, paths])


## The cover on one screen: on in a phone shape, off in the original.
func _check_cover(label: String, swf: Node2D, phone: bool, size: Vector2) -> void:
	var cover: Node2D = swf.get_node_or_null("Cover")
	var letterbox: Node2D = swf.get_node("Letterbox")
	if not phone:
		_expect(not swf.cover and cover == null and letterbox.visible and is_equal_approx(swf.cover_scale, 1.0),
			"%s: no cover, the letterbox stays" % label)
		return
	_expect(swf.cover and cover != null and not letterbox.visible, "%s: covered, no letterbox" % label)
	if cover == null: return
	var stage := swf.STAGE as Vector2
	var k: float = swf.scale.x
	var m: Array = SafeArea.margins(swf.get_viewport())
	var safe := Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))
	var shown := Rect2(swf.position, stage * k)
	_expect(shown.position.x >= safe.position.x - EPS and shown.position.y >= safe.position.y - EPS
		and shown.end.x <= safe.end.x + EPS and shown.end.y <= safe.end.y + EPS
		and (absf(shown.size.x - safe.size.x) <= EPS or absf(shown.size.y - safe.size.y) <= EPS)
		and absf(shown.get_center().x - safe.get_center().x) <= EPS and absf(shown.get_center().y - safe.get_center().y) <= EPS,
		"%s: the stage shows whole, as large as fits, centred in the safe area (%s in %s)" % [label, shown, safe])
	var view: Rect2 = swf.view_rect
	var half := stage * 0.5
	var want := maxf(1.0, maxf(maxf((half.x - view.position.x) / half.x, (view.end.x - half.x) / half.x),
		maxf((half.y - view.position.y) / half.y, (view.end.y - half.y) / half.y)))
	_expect(is_equal_approx(swf.cover_scale, want), "%s: the cover scale fills the window (%s, want %s)" % [label, swf.cover_scale, want])
	# The cover layer's placement of the stage (its parent is the screen root, at the origin here).
	var root: Node2D = swf.by_path.get(swf.layout.screen_root)
	var through := Transform2D.IDENTITY
	var node: Node = root
	while node != null and node != swf:
		through = (node as Node2D).transform * through
		node = node.get_parent()
	var placed: Rect2 = cover.transform * through.affine_inverse() * Rect2(Vector2.ZERO, stage)
	_expect(placed.position.x <= view.position.x + 0.01 and placed.position.y <= view.position.y + 0.01
		and placed.end.x >= view.end.x - 0.01 and placed.end.y >= view.end.y - 0.01,
		"%s: the enlarged background covers the whole window (%s over %s)" % [label, placed, view])
	_expect(absf(placed.size.x / placed.size.y - stage.x / stage.y) < 0.001, "%s: the background keeps its proportions" % label)
	_expect(placed.get_center().distance_to(half) < 0.01, "%s: the background stays centred behind the stage (%s)" % [label, placed.get_center()])
	var bg_paths: PackedStringArray = swf.background_paths()
	var order_ok := cover.get_child_count() == bg_paths.size()
	var hits := 0
	var scaled := true
	for i in bg_paths.size():
		order_ok = order_ok and cover.get_child(i) == swf.by_path.get(bg_paths[i])
		for rec: Dictionary in swf.subtree_records(bg_paths[i]):
			if rec.hit != null: hits += 1
			scaled = scaled and is_equal_approx(float(rec.get("px_scale", 1.0)), swf.cover_scale)
	_expect(order_ok and bg_paths.size() > 0, "%s: the background clips draw in the cover, in their order (%d)" % [label, bg_paths.size()])
	_expect(hits == 0, "%s: no button lies in the background (%d)" % [label, hits])
	_expect(scaled, "%s: the background's art is resampled at the size it shows" % label)
	var rest := 0
	for child in root.get_children():
		if child.get_parent() == root: rest += 1
	_expect(rest > 0, "%s: the rest of the screen stays under its root, clipped to the stage (%d)" % [label, rest])


## The pause screen over the round (C6-M1): covered, and its copies of the gameplay screen's
## board and HUD (drawn under its background in the original) hidden.
func _check_pause_cover() -> void:
	var game = pg.app.game
	game.toggle_pause()
	for wait in 40:
		if game.paused: break
		await pg.step(5)
	await pg.step(5)
	var swf: Node2D = pg.app._game_swf.get_meta("pause") if pg.app._game_swf.has_meta("pause") else null
	if _expect(swf != null, "16:9 pause: the pause screen shows"):
		_check_cover("pause", swf, true, Vector2(pg.viewport.size))
		var root: String = swf.layout.screen_root
		var before := 0
		var hidden := 0
		for rec: Dictionary in swf._records:
			var path: String = rec.path
			if path == root or path.begins_with(root + "/") or root.begins_with(path + "/"): continue
			var parent_dir := path.get_base_dir()
			if not root.begins_with(parent_dir + "/"): continue
			var ancestor: Node = swf.by_path.get(parent_dir + "/" + root.substr(parent_dir.length() + 1).split("/")[0])
			if ancestor == null or rec.node.get_parent() != ancestor.get_parent() or rec.node.get_index() > ancestor.get_index(): continue
			before += 1
			if not rec.shown: hidden += 1
		_expect(before > 0 and hidden == before, "pause: what draws before its root outside it stays hidden (%d of %d)" % [hidden, before])
	if game.paused: game.toggle_pause()
	game.pause_after = -1
	await pg.step(10)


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


## An expectation about the original's own images: it holds when any local art is present,
## and is noted as skipped when there is none.
func _expect_art(ok: bool, message: String) -> void:
	if DirAccess.dir_exists_absolute("res://original"): _expect(ok, message)
	else: print("SKIP (no local art): " + message)
