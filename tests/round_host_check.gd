extends SceneTree
## The live round's host (`Game`, not frame-locked): one phase says whether the round moves,
## leaving the app pauses it, its results are counted once, and the display gets each step
## without copying it.
## - Leaving a running round (or its end cartoon) pauses it once and drops held keys.
## - Leaving while the map loads does not pause it: away at the start it starts paused, back
##   before then it starts. Resuming always works, whatever the host reports.
## - The display is given one snapshot per step, shared with the round's state; the callers of
##   `get_snapshot` get their own.
## - The session settles a result once, by the mode's own rule.
## - A moving thing is drawn between its steps; its place and its children stay (`shift_node`).

const Game := preload("res://scripts/game.gd")
const Session := preload("res://scripts/session.gd")
const Modes := preload("res://scripts/simulation/modes/modes.gd")
const STEP := 1.0 / 35.0
const OUT := Node.NOTIFICATION_APPLICATION_FOCUS_OUT
const BACK := Node.NOTIFICATION_APPLICATION_FOCUS_IN

var Swf: GDScript
var checks := 0
var failures := 0
var pauses: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	Swf = load("res://scripts/ui/swf_screen.gd")
	Swf.frame_locked = false
	_leaving()
	_loading()
	_display()
	_results()
	await _between()
	Swf.finish_warming()
	print("%s: %d round host checks" % ["FAIL" if failures else "PASS", checks])
	quit(1 if failures else 0)


func expect(ok: bool, what: String) -> void:
	checks += 1
	if ok: return
	failures += 1
	print("FAIL: ", what)


## A round on its own; the check steps its frames.
func _game() -> Node2D:
	var game := Game.new()
	root.add_child(game)
	game.set_process(false)
	game.start_session(false, 42)
	pauses.clear()
	game.pause_changed.connect(func(on: bool) -> void: pauses.append(on))
	return game


func _frames(game: Node2D, count: int) -> void:
	for i in count: game.capture_step(STEP)


func _leaving() -> void:
	var game := _game()
	_frames(game, 5)
	expect(game.phase() == Game.Phase.RUNNING, "a started round runs")
	var key := InputEventKey.new()
	key.keycode = game.bindings.right
	key.pressed = true
	game._input(key)
	_frames(game, 2)
	var tick: int = game.state.tick
	expect(game.state.commands[0].direction == Vector2.RIGHT, "a held key drives the robot")
	game.propagate_notification(OUT)
	game.propagate_notification(OUT)
	expect(game.phase() == Game.Phase.PAUSED and pauses == [true], "leaving pauses it, once: %s" % [pauses])
	_frames(game, 5)
	game.propagate_notification(BACK)
	_frames(game, 5)
	expect(game.state.tick == tick and game.paused, "it stays paused on coming back")
	game.toggle_pause()
	_frames(game, 2)
	expect(game.phase() == Game.Phase.RUNNING and game.state.tick == tick + 2 and pauses == [true, false], "resuming goes on")
	expect(game.state.commands[0].direction == Vector2.ZERO, "the key held on leaving does not stay stuck")
	# A page that never says the player is back.
	game.propagate_notification(OUT)
	game.toggle_pause()
	_frames(game, 3)
	expect(not game.paused and game.state.tick == tick + 5, "resuming works without a word of coming back")
	game.state.round_stage = &"ending"
	expect(game.phase() == Game.Phase.ENDING and not game._can_control(), "the end cartoon takes no input")
	game.propagate_notification(OUT)
	expect(game.paused, "leaving pauses the end cartoon too")
	game.free()


func _loading() -> void:
	for away in [true, false]:
		var game := _game()
		game.map_loading = true
		game.start_delay = 4
		_frames(game, 3)
		expect(game.phase() == Game.Phase.LOADING and not game._can_control(), "a loading map takes no input")
		game.gamePause()
		game.propagate_notification(OUT)
		expect(not game.paused and pauses.is_empty(), "nor a pause")
		if not away: game.propagate_notification(BACK)
		game.map_loading = false
		expect(game.phase() == Game.Phase.READY and game._can_control(), "the controls are on before the clock starts")
		await_delay(game)
		_frames(game, 3)
		if away:
			expect(game.paused and pauses == [true] and int(game.state.tick) == 0, "away at the start: it starts paused, and says so")
			game.toggle_pause()
			_frames(game, 2)
			expect(game.state.tick == 2, "and resumes from its first tick")
		else:
			expect(not game.paused and game.state.tick == 3, "back before the start: it starts: tick %d" % game.state.tick)
		game.free()


## The countdown skips the frame it was set in; this check runs in one frame.
func await_delay(game: Node2D) -> void:
	game._delay_from = -1
	while game.start_delay > 0:
		game._host_step(STEP)
		game._delay_from = -1


func _display() -> void:
	var game := _game()
	var given := []
	var fractions := []
	var screen := Node2D.new()
	root.add_child(screen)
	game.attach_swf(screen, Transform2D(), func(snapshot: Dictionary, between: float) -> void:
		given.append(snapshot)
		fractions.append(between))
	given.clear()
	fractions.clear()
	for i in 6: game.capture_step(1.0 / 120.0)
	expect(given.size() == 6 and is_same(given[0], given[1]), "frames between steps show the same snapshot")
	expect(not is_same(given[0], given[5]) and is_same(given[5].actors, game.state.actors), "a step's is its own state's, not a copy")
	expect(fractions.min() < 1.0 and fractions.all(func(f: float) -> bool: return f >= 0.0 and f <= 1.0), "with how far drawing is: %s" % [fractions])
	var own: Dictionary = game.get_snapshot()
	own.actors[&"human"].lives = 99
	own.board.clear()
	expect(game.state.actors[&"human"].lives != 99 and not game.state.board.is_empty(), "get_snapshot's is the caller's to change")
	game.toggle_pause()
	_frames(game, Game.PAUSE_DELAY_STEPS)
	expect(given[-1].paused and fractions[-1] == 1.0, "a paused round shows whole steps")
	game.toggle_pause()
	fractions.clear()
	for i in 2: game.capture_step(1.0 / 120.0)
	expect(fractions.all(func(f: float) -> bool: return f == 1.0), "and a resumed one until its next step: %s" % [fractions])
	for i in 4: game.capture_step(1.0 / 120.0)
	expect(fractions[-1] < 1.0, "then it is drawn between steps again")
	game.toggle_pause()
	_frames(game, Game.PAUSE_DELAY_STEPS)
	Swf.frame_locked = true
	game.toggle_pause()
	_frames(game, 3)
	expect(fractions[-1] == 1.0, "so does the comparison")
	Swf.frame_locked = false
	var shown := given.size()
	screen.free()
	_frames(game, 3)
	expect(given.size() == shown, "a round whose screen is gone is not drawn")
	game.free()


func _results() -> void:
	expect(Modes.create(&"arcade", &"easy", &"cinema").completes(&"timeout"), "Arcade's time out completes the level")
	for mode: StringName in [&"kill", &"green_zone", &"pac_man"]:
		var rules: RefCounted = Modes.create(mode, &"easy", &"cinema")
		expect(rules.completes(&"won") and not rules.completes(&"timeout"), "%s's does not" % mode)
	for won in [true, false]:
		var game := _game()
		var session := Session.new(3)
		session.total_score = 1000
		game.session = session
		var settled := []
		game.level_settled.connect(func(snapshot: Dictionary) -> void: settled.append(snapshot))
		game.simulation._outcome = &"timeout" if won else &"lost"
		var last: Dictionary = game.simulation.snapshot()
		last.merge({"accepted": true, "commands": [], "result_score": 500}, true)
		last.actors[&"human"].lives = 3 if won else 2
		game.scheduler.free()
		game.scheduler = Ticks.new([last])
		game.advance_time(STEP)
		game.advance_time(STEP)
		expect(settled.size() == 1 and session.total_score == 1500 and session.lives == (3 if won else 2), "a result is counted once: %d" % session.total_score)
		expect(session.last_result == (Session.Result.LEVEL_WIN if won else Session.Result.LEVEL_RESTART), "by the mode's rule")
		expect(settled[0].session.total_score == 1500 and game.phase() == Game.Phase.OVER, "and the snapshot shows it")
		game.free()


class Ticks extends Node:
	var ticks: Array
	func _init(list: Array) -> void: ticks = list
	func advance_time(_seconds: float) -> Dictionary:
		var out := ticks
		ticks = []
		return {"paused": false, "ticks": out}


func _between() -> void:
	var swf: Node2D = Swf.create(&"game")
	root.add_child(swf)
	swf.fit(Vector2(1280, 720))
	var row: String = swf.layout.board.rows[0]
	var entry := func(path: String, parent: String) -> Dictionary:
		return {"path": path, "parent": parent, "stage_matrix": [1, 0, 0, 1, 200, 200], "role": "group", "kind": "movie_clip", "effective_visible": true, "frame": 1}
	swf.add_node(entry.call(row + "/mover", row))
	swf.add_node(entry.call(row + "/mover/child", row + "/mover"))
	await process_frame
	await process_frame
	var mover: Node2D = swf.node_for(row + "/mover")
	var child: Node2D = swf.node_for(row + "/mover/child")
	var home := mover.position
	var child_home := child.position
	swf.shift_node(row + "/mover", Vector2(-10, 0))
	expect(absf(mover.position.x - home.x + 10) < 1.0 and child.position == child_home, "a shifted node takes its children along")
	swf.move_node(row + "/mover", [1, 0, 0, 1, 200, 200])
	swf._apply(swf.index)
	expect(absf(mover.position.x - home.x + 10) < 1.0, "and stays shifted when the screen is laid out")
	swf.shift_node(row + "/mover", Vector2.ZERO)
	expect(mover.position.is_equal_approx(home), "until it is put back")
	swf.free()
