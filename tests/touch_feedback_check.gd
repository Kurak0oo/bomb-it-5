extends SceneTree

const Game = preload("res://scripts/game.gd")
const Controls = preload("res://scripts/ui/touch_controls.gd")
const Preview = preload("res://scripts/ui/controls_preview.gd")
const Haptics = preload("res://scripts/haptics.gd")
const STEP := 1.0 / 35.0

class Screen extends Node2D:
	signal fitted
	var focus := Rect2()
	var top_bar := Rect2()

var failures := 0
var checks := 0
var game
var controls
var screen
var preview


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var cases := {"spent": [&"placed", &"spent"], "queued": [&"placed", &"occupied", &"occupied"],
		"keyboard_first": [&"occupied"], "touch_first": [&"placed"], "blocked": [&"blocked"], "ai": [], "hammer": [], "landmine": []}
	for scenario in cases:
		var baseline := _attempts(scenario, false)
		var actual := _attempts(scenario, true)
		_check(actual.history == baseline.history, scenario + " identical ticks, sounds and pulses")
		_check(actual.results == cases[scenario], scenario + " results " + str(actual.results))
	_setup()
	await _directions()
	_finish()
	Controls.SwfScreen.finish_warming()
	if failures == 0: print("PASS: %d touch feedback checks" % checks)
	quit(int(failures > 0))


func _setup(weapon := &"", capacity := 2) -> void:
	game = Game.new()
	var board := {}
	for y in 9:
		for x in 9:
			board[Vector2i(x, y)] = &"floor" if x == 3 or y == 3 else &"solid"
	var roster: Array[StringName] = [&"human", &"ai"]
	var actors := {&"human": {"cell": Vector2i(2, 3), "capacity": capacity, "weapon": weapon, "ammo": 2},
		&"ai": {"cell": Vector2i(6, 3)}}
	game.simulation = Game.Simulation.new(roster, actors, board, {"movement": true, "hit_move": true})
	game.scheduler = Game.Scheduler.new(roster, game.simulation)
	game.scheduler.frame_driven = true
	game.replica = true
	game.state = game.simulation.snapshot()
	screen = Screen.new()
	root.add_child(screen)
	controls = Controls.new(screen, game)
	screen.add_child(controls)
	Haptics.pulses.clear()


func _finish() -> void:
	screen.free()
	game.scheduler.free()
	game.free()


func _touch(at: Vector2, pressed := true, index := 0) -> InputEventScreenTouch:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	return event


func _attempts(scenario: String, feedback: bool) -> Dictionary:
	_setup(StringName(scenario) if scenario in ["hammer", "landmine"] else &"", 1 if scenario == "spent" else 2)
	# Replay the pre-feedback touch sink without subscribing to admission.
	if not feedback:
		game.touch.bomb_sink = func(event: StringName):
			game.scheduler.enqueue_bomb_event(&"human", event)
			if event == &"down": Haptics.pulse(Haptics.BOMB_MS)
	if scenario == "blocked":
		game.simulation._board[game.state.actors.human.cell] = &"solid"
	var key := InputEventKey.new()
	key.keycode = game.bindings.bomb
	key.pressed = true
	if scenario == "keyboard_first": game._input(key)
	if scenario == "ai":
		game.scheduler.set_controller(&"ai", func(): return {"direction": Vector2.ZERO, "bomb_events": [&"down"]})
	else:
		for i in (3 if scenario == "queued" else 1):
			_tap()
	if scenario == "touch_first": game._input(key)
	var history := []
	if scenario == "spent":
		game.touch.handle(_touch(controls.stick_center + Vector2.RIGHT * controls.stick_radius))
		for i in 10:
			game.advance_time(STEP)
			history.append(game.state)
		game.touch.handle(_touch(controls.stick_center, false))
		_check(game.state.actors.human.cell != game.state.bombs[0].cell, "retry on free cell")
		_tap()
	game.advance_time(STEP)
	history.append(game.state)
	history.append(Haptics.pulses.duplicate())
	if scenario == "ai": _check(game.state.bombs[0].actor_id == &"ai", "AI placed")
	var results := []
	if controls.get("_results") != null:
		while not controls._results.is_empty() and results.size() < 5:
			results.append(controls._results.front())
			controls._process(controls.RESULT_SECONDS + 0.01)
	_finish()
	return {"history": history, "results": results}


func _tap() -> void:
	game.touch.handle(_touch(controls.bomb_center, true, 1))
	game.touch.handle(_touch(controls.bomb_center, false, 1))


func _directions() -> void:
	preview = Preview.new()
	root.add_child(preview)
	preview.size = root.get_visible_rect().size
	await _stick(Vector2.ZERO, Vector2.ZERO, "press")
	for direction in [Vector2.RIGHT, Vector2(1, 1), Vector2.DOWN, Vector2(-1, 1),
			Vector2.LEFT, Vector2(-1, -1), Vector2.UP, Vector2(1, -1)]:
		await _stick(direction.normalized(), direction)
	await _stick(Vector2.ZERO, Vector2.ZERO)
	await _stick(Vector2.RIGHT, Vector2.RIGHT)
	for angle in [23, 22, 23]:
		await _stick(Vector2.from_angle(deg_to_rad(angle)), Vector2.RIGHT)
	await _stick(Vector2.LEFT, Vector2.LEFT)
	await _stick(Vector2.LEFT, Vector2.ZERO, "release")
	await _stick(Vector2.UP, Vector2.UP, "press")
	preview.hide()
	_check(preview.touch.direction() == Vector2.ZERO and preview.get("_drawn_direction") == Vector2.ZERO, "hidden preview clears direction")
	preview.free()


func _stick(offset: Vector2, expected: Vector2, action := "drag") -> void:
	for view in [controls, preview]:
		var at: Vector2 = view.stick_center + offset * view.stick_radius * 0.8
		var event: InputEvent = InputEventScreenDrag.new() if action == "drag" else _touch(at, action == "press")
		event.position = at
		if view == controls: game.touch.handle(event)
		else: preview._gui_input(event)
	await process_frame
	await process_frame
	for view in [controls, preview]:
		_check(view.get("_drawn_direction") == expected, "%s cue %s" % [view.name, expected])
	_check(game.scheduler._directions[&"human"] == expected, "dispatched " + str(expected))


func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: ", label)
