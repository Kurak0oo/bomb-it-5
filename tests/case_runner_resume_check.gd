extends SceneTree
## CaseRunner.position()/run_from(): a case stopped at a frame start can be started again
## from that position, and the events it goes on to produce are exactly those of one
## uninterrupted run (same frames, captures and trace tick numbers).
##
## Run:
##   godot --headless --path . --script res://tests/case_runner_resume_check.gd

const CaseRunnerScript := preload("res://tools/compare/case_runner.gd")

## seed, a step, a click, keys, a capture, a trace, a `godot_command` and a last step.
const CASE := {
	"name": "runner-resume-check",
	"actions": [
		{"command": "seed 7"},
		{"command": "step 3"},
		{"command": "click 40 50"},
		{"command": "kd left"},
		{"command": "ku left"},
		{"capture": "shot"},
		{"trace": "walk", "ticks": 3},
		{"godot_command": "ai-stop 1"},
		{"command": "step 2"},
	],
}

## The pre-change algorithm's event log for CASE, written out from the frame rules: seed at
## frame 0; three steps; the click, the held left key and the capture all at frame 3; the
## three trace frames with ticks 0..2; the AI stop; the last two steps.
const EXPECTED := [
	{"event": "seed", "value": 7, "frame": 0},
	{"event": "tick", "frame": 1},
	{"event": "tick", "frame": 2},
	{"event": "tick", "frame": 3},
	{"event": "mouse_move", "x": 40, "y": 50, "frame": 3},
	{"event": "mouse_button", "pressed": true, "x": 40, "y": 50, "frame": 3},
	{"event": "mouse_button", "pressed": false, "x": 40, "y": 50, "frame": 3},
	{"event": "key", "keycode": KEY_LEFT, "pressed": true, "frame": 3},
	{"event": "key", "keycode": KEY_LEFT, "pressed": false, "frame": 3},
	{"event": "capture", "name": "shot", "frame": 3},
	{"event": "tick", "frame": 4},
	{"event": "trace", "name": "walk", "tick": 0, "frame": 4},
	{"event": "tick", "frame": 5},
	{"event": "trace", "name": "walk", "tick": 1, "frame": 5},
	{"event": "tick", "frame": 6},
	{"event": "trace", "name": "walk", "tick": 2, "frame": 6},
	{"event": "stop_ai", "seat": 1, "frame": 6},
	{"event": "tick", "frame": 7},
	{"event": "tick", "frame": 8},
]


## A fake stage app: its `game` steps a fake round and logs input at the runner's frame, and
## its `seed_math_random` is the compare `seed` command's target.
class FakeApp:
	extends Node
	var game
	var rig

	func _input(event: InputEvent) -> void:
		var at: int = rig.runner.frame
		if event is InputEventKey:
			var key_event := event as InputEventKey
			rig.log.append({"event": "key", "keycode": key_event.keycode,
				"pressed": key_event.pressed, "frame": at})
		elif event is InputEventMouseMotion:
			var motion := event as InputEventMouseMotion
			rig.log.append({"event": "mouse_move", "x": int(motion.position.x),
				"y": int(motion.position.y), "frame": at})
		elif event is InputEventMouseButton:
			var button := event as InputEventMouseButton
			rig.log.append({"event": "mouse_button", "pressed": button.pressed,
				"x": int(button.position.x), "y": int(button.position.y), "frame": at})

	func seed_math_random(value: int) -> void:
		rig.log.append({"event": "seed", "value": value, "frame": rig.runner.frame})


class FakeGame:
	extends Node
	var state := {"ready": true}
	var rig

	func capture_step(_delta: float) -> void:
		rig.log.append({"event": "tick", "frame": rig.runner.frame})

	func stop_ai(seat: int) -> void:
		rig.log.append({"event": "stop_ai", "seat": seat, "frame": rig.runner.frame})


## The runner waits for RenderingServer.frame_pre_draw/post_draw; a bare headless stage
## draws only on demand, so ask for a frame every process.
class ForceDraw:
	extends Node

	func _process(_delta: float) -> void:
		RenderingServer.force_draw()


class Rig:
	var log: Array = []
	var viewport: SubViewport
	var app
	var game
	var runner


var failures := 0
var checks := 0
var _watch_runner
var _watch_log: Array
var _record_positions := false
var _count_starts := false
var _positions: Array = []
var _lengths: Array = []
var _frame_starts := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	process_frame.connect(_on_process_frame)
	root.add_child(ForceDraw.new())

	# (a) One uninterrupted run is the reference log and the positions it stopped at.
	var reference_rig := _rig()
	_watch_runner = reference_rig.runner
	_watch_log = reference_rig.log
	_record_positions = true
	reference_rig.runner.run(CASE)
	await _wait_finished(reference_rig.runner)
	_record_positions = false
	var reference: Array = reference_rig.log.duplicate(true)
	_watch_runner = null
	_watch_log = []
	_free_rig(reference_rig)
	_expect(not reference.is_empty(), "a full run logs the case's events")
	_expect(_positions.size() == 8, "a position is recorded at each frame start (%d)" % _positions.size())
	var phases := {}
	var step_done := false
	var trace_done := false
	for pos in _positions:
		phases[pos.phase] = true
		if pos.phase == "step" and int(pos.done) > 0:
			step_done = true
		if pos.phase == "trace" and int(pos.done) > 0:
			trace_done = true
	_expect(phases.has("step") and phases.has("trace"), "positions cover the step and the trace")
	_expect(step_done and trace_done, "positions resume inside both a step and a trace")

	# (c) The full run is byte-for-byte the pre-change algorithm's log.
	_expect(_same(reference, EXPECTED), "the full run's log is the expected sequence")

	# (b) Every recorded position replays to exactly the same log.
	for i in _positions.size():
		var rig := _rig()
		var prefix: Array = reference.slice(0, int(_lengths[i]))
		rig.log = prefix.duplicate(true)
		var pos: Dictionary = _positions[i]
		rig.runner.run_from(CASE, pos)
		await _wait_finished(rig.runner)
		var replayed: Array = rig.log.duplicate(true)
		_free_rig(rig)
		_expect(_same(replayed, reference), "run_from at %s replays the reference log" % _label(pos))

	# (d) `wants_frame` marks each frame start and is cleared while paused.
	var pause_rig := _rig()
	_watch_runner = pause_rig.runner
	_watch_log = pause_rig.log
	_frame_starts = 0
	_count_starts = true
	var paused := [false]
	pause_rig.runner.paused.connect(func() -> void: paused[0] = true)
	pause_rig.runner.pause_frame = 3
	pause_rig.runner.run(CASE)
	while not paused[0]:
		await process_frame
	_count_starts = false
	_expect(pause_rig.runner.is_paused, "run pauses at pause_frame")
	_expect(not pause_rig.runner.wants_frame, "wants_frame is cleared while paused")
	_expect(_frame_starts == 3, "wants_frame is set at each frame start before the pause (%d)" % _frame_starts)
	pause_rig.runner.cancel()
	await _wait_finished(pause_rig.runner)
	_free_rig(pause_rig)

	# (e) run_from pauses immediately when pause_frame is its own frame, taking no game frame.
	var resume_rig := _rig()
	var resume_pos: Dictionary = _positions[1]
	var resume_prefix: Array = reference.slice(0, int(_lengths[1]))
	resume_rig.log = resume_prefix.duplicate(true)
	resume_rig.runner.pause_frame = int(resume_pos.frame)
	resume_rig.runner.run_from(CASE, resume_pos)
	_expect(resume_rig.runner.is_paused, "run_from with pause_frame pauses immediately")
	_expect(resume_rig.runner.frame == int(resume_pos.frame), "the paused runner stands on the restored frame")
	_expect(resume_rig.log.size() == resume_prefix.size(), "run_from at its pause takes no game frame")
	resume_rig.runner.cancel()
	await _wait_finished(resume_rig.runner)
	_free_rig(resume_rig)

	_finish()


## A fresh fake stage and runner; `rig.log` is the shared event log.
func _rig() -> Rig:
	var rig := Rig.new()
	var viewport := SubViewport.new()
	viewport.size = Vector2i(700, 510)
	viewport.handle_input_locally = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(viewport)
	var app := FakeApp.new()
	app.rig = rig
	var game := FakeGame.new()
	game.rig = rig
	app.game = game
	app.add_child(game)
	viewport.add_child(app)
	rig.viewport = viewport
	rig.app = app
	rig.game = game
	var runner = CaseRunnerScript.new(self, viewport)
	rig.runner = runner
	runner.on_capture = func(name: String) -> void:
		rig.log.append({"event": "capture", "name": name, "frame": runner.frame})
	runner.on_trace_tick = func(name: String, tick: int) -> void:
		rig.log.append({"event": "trace", "name": name, "tick": tick, "frame": runner.frame})
	return rig


## Let go of a rig's stage and runner: the runner's capture callables reference the rig, so
## an unbroken cycle would leak it at exit.
func _free_rig(rig: Rig) -> void:
	rig.runner.on_capture = Callable()
	rig.runner.on_trace_tick = Callable()
	rig.viewport.free()
	rig.viewport = null
	rig.app = null
	rig.game = null
	rig.runner = null
	rig.log = []


## At a frame start (before the runner's own await resumes) record where it is and how much
## of the log had been written before the frame.
func _on_process_frame() -> void:
	if _watch_runner == null:
		return
	if _record_positions and _watch_runner.wants_frame:
		_positions.append(_watch_runner.position())
		_lengths.append(_watch_log.size())
	if _count_starts and _watch_runner.running and not _watch_runner.is_paused and _watch_runner.wants_frame:
		_frame_starts += 1


func _wait_finished(runner) -> void:
	if not runner.running:
		return
	var done := [false]
	var handler := func() -> void: done[0] = true
	runner.finished.connect(handler)
	while not done[0]:
		await process_frame
	runner.finished.disconnect(handler)


func _label(pos: Dictionary) -> String:
	return "action %d %s done %d frame %d" % [int(pos.action_index), pos.phase,
		int(pos.done), int(pos.frame)]


func _same(a: Array, b: Array) -> bool:
	return JSON.stringify(a) == JSON.stringify(b)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: " + label)


func _finish() -> void:
	print("%s: %d case runner resume checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)
