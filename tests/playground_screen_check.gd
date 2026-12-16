extends SceneTree
## The playground's screen shapes (checkpoint 6, #95; tools/playground/playground.gd `SCREENS`):
## each phone or tablet shape resizes the game view, the app fills it, `SafeArea` reports the
## shape's emulated margins, free play starts again in the new shape (same seed), and the mouse
## is finger 0 (a left press, drag and release over the view reach the game as touch events).
## The original shape has no safe area and sends no touch; loading a case goes back to it.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/playground_screen_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const SEED := 4242

var pg = null
var failures := 0
var checks := 0


class Recorder extends Node:
	var events: Array = []

	func _input(event: InputEvent) -> void:
		if event is InputEventScreenTouch or event is InputEventScreenDrag:
			events.append(event.duplicate())


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	_expect(pg.screen_index == 0 and Vector2(pg.viewport.size) == Vector2(700, 510),
		"the playground starts on the original 700×510 stage")
	_expect(SafeArea.margins(pg.viewport) == [0.0, 0.0, 0.0, 0.0], "the original stage has no safe area")
	_expect(pg.screen_option != null and pg.screen_option.item_count == pg.SCREENS.size(),
		"the transport bar offers every screen shape")
	for index in range(1, pg.SCREENS.size()):
		var shape := Vector2(pg.SCREENS[index][1])
		var margins: Array = pg.SCREENS[index][2]
		await pg.set_screen(index, true)
		await process_frame
		await process_frame
		var label := String(pg.SCREENS[index][0])
		_expect(Vector2(pg.viewport.size) == shape, "%s resizes the game view to %s" % [label, shape])
		_expect(is_instance_valid(pg.app) and pg.app.size.is_equal_approx(shape),
			"%s: the app fills the view (%s)" % [label, pg.app.size if is_instance_valid(pg.app) else null])
		_expect(SafeArea.margins(pg.viewport) == margins, "%s: SafeArea reports %s" % [label, margins])
		var safe := SafeArea.rect(pg.viewport)
		_expect(safe.position == Vector2(margins[0], margins[1])
			and safe.end.is_equal_approx(shape - Vector2(margins[2], margins[3])),
			"%s: the safe rect is the view less its margins" % label)
		_expect(pg.mode == "free" and pg.session_seed == SEED and int(pg.session_data().screen) == index,
			"%s: free play started again with the same seed, saved with the shape" % label)
		var drawn: Rect2 = pg.stage_rect_global()
		_expect(absf(drawn.size.x / drawn.size.y - shape.x / shape.y) < 0.001,
			"%s: the view is drawn at its own aspect, uniformly scaled" % label)
	await _check_touch()
	await pg.set_screen(0, true)
	await process_frame
	_expect(Vector2(pg.viewport.size) == Vector2(700, 510) and SafeArea.override == null,
		"the original shape restores 700×510 and drops the emulated safe area")
	await pg.set_screen(2, true)
	await pg.load_case("main-menu")
	_expect(pg.screen_index == 0 and Vector2(pg.viewport.size) == Vector2(700, 510),
		"loading a case goes back to the original stage it was recorded on")
	# A saved comparison opened from a phone shape goes back to the original stage too (review
	# of 2911fbd..881f49b, finding 3: it kept 1280×720).
	var path := OS.get_temp_dir().path_join("playground-screen-check-%d.session.json" % OS.get_process_id())
	_expect(pg.save_session(path) == OK, "the comparison session saves")
	await pg.set_screen(1, true)
	_expect(pg.screen_index == 1 and Vector2(pg.viewport.size) == Vector2(1280, 720), "16:9 before opening it")
	var opened: bool = await pg.open_session(path)
	_expect(opened and pg.mode == "compare" and pg.screen_index == 0 and Vector2(pg.viewport.size) == Vector2(700, 510)
		and SafeArea.override == null,
		"opening a saved comparison from 16:9 rebuilds it on the original stage (%s, %s)" % [pg.screen_index, pg.viewport.size])
	DirAccess.remove_absolute(path)
	_finish()


## In a phone shape the left button is finger 0: press, drag and release over the view.
func _check_touch() -> void:
	var recorder := Recorder.new()
	pg.viewport.add_child(recorder)
	var area: Rect2 = pg.stage_rect_global()
	var start := area.position + area.size * Vector2(0.15, 0.8)
	var moved := start + Vector2(30, -20)
	var expected: Vector2 = pg.to_stage(start)
	_mouse_button(start, true)
	_mouse_motion(moved, Vector2(30, -20))
	_mouse_button(moved, false)
	for wait in 4:
		await process_frame
	var kinds: Array = recorder.events.map(func(e): return "touch_%s" % e.pressed if e is InputEventScreenTouch else "drag")
	_expect(kinds == ["touch_true", "drag", "touch_false"],
		"a left press, drag and release reach the game as finger 0's touch, drag and release (%s)" % [kinds])
	if recorder.events.size() == 3:
		var first: InputEvent = recorder.events[0]
		_expect(first.index == 0 and first.position.is_equal_approx(expected),
			"the touch is at the press point in the view's own pixels (%s vs %s)" % [first.position, expected])
	var journalled: Array = pg.journal.filter(func(entry):
		return String(entry.kind) == "input" and (entry.args[0] is InputEventScreenTouch or entry.args[0] is InputEventScreenDrag))
	_expect(journalled.size() == 3, "the touch input is journalled like clicks (%d)" % journalled.size())
	recorder.events.clear()
	await pg.set_screen(0, true)
	area = pg.stage_rect_global()
	start = area.position + area.size * 0.5
	_mouse_button(start, true)
	_mouse_button(start, false)
	for wait in 4:
		await process_frame
	_expect(recorder.events.is_empty(), "on the original stage the mouse sends no touch")
	recorder.queue_free()


func _mouse_button(at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = at
	event.global_position = at
	pg._input(event)


func _mouse_motion(at: Vector2, relative: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = at
	event.global_position = at
	event.relative = relative
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	pg._input(event)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		print(label)


func _finish() -> void:
	print("%s: %d playground screen checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)
