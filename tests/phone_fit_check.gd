extends SceneTree
## Phone fit of the gameplay screen (checkpoint 6, C6-V1, #95; scripts/app.gd `_phone_fit`,
## scripts/ui/swf_screen.gd `focus`): in every playground phone shape the board's cells, as the
## live board container places them, show whole inside the safe area at one uniform scale that
## fills the safe height (or width), centred on the window where the safe area allows; the
## window around them shows the screen's background, not the letterbox, and the HUD's frame
## bitmap is hidden. The original shape keeps the original fit, letterbox and frame.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/phone_fit_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const AppScript := preload("res://scripts/app.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const SEED := 4242
const EPS := 1.01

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
