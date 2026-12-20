extends SceneTree
## Touch producer (scripts/touch_input.gd) and its wiring in the main scene (scripts/game.gd):
## the fixed stick's eight-direction quantisation, the bomb button's one down/up per press,
## and the same scheduler calls as the keyboard.

const TouchInput = preload("res://scripts/touch_input.gd")

const CENTER := Vector2(200, 500)
const RADIUS := 100.0
const STICK_AREA := Rect2(0, 100, 400, 800)
const BOMB_AREA := Rect2(1000, 420, 180, 180)
const BOMB_CENTER := Vector2(1090, 510)
const SAVE := "user://touch-input-check-save.json"
const SECTORS: Array[Vector2] = [Vector2.RIGHT, Vector2(1, 1), Vector2.DOWN, Vector2(-1, 1),
	Vector2.LEFT, Vector2(-1, -1), Vector2.UP, Vector2(1, -1)]

var failures := 0
var checks := 0
var touch: RefCounted
var app: Control
var emitted_directions: Array[Vector2] = []
var emitted_bombs: Array[StringName] = []


func _initialize() -> void:
	# Generated screens follow frames, not the clock, so waiting for them is quick.
	load("res://scripts/ui/swf_screen.gd").frame_locked = true
	_run.call_deferred()


func _run() -> void:
	_unit_checks()
	_stability_checks()
	_board_checks()
	await _scene_checks()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	if failures == 0:
		print("PASS: %d touch input checks" % checks)
	else:
		printerr("FAIL: %d of %d touch input checks" % [failures, checks])
	quit(0 if failures == 0 else 1)


func _sample(degrees: float) -> Vector2:
	return CENTER + Vector2.from_angle(deg_to_rad(degrees)) * (0.8 * RADIUS)


func _stability_checks() -> void:
	for i in SECTORS.size():
		var boundary := 45.0 * i + 22.5
		for sign_dir: int in [1, -1]:
			var start := SECTORS[i if sign_dir > 0 else (i + 1) % 8]
			var target := SECTORS[(i + 1) % 8 if sign_dir > 0 else i]
			var label := "%s to %s" % [start, target]
			for jitter: float in [0.5, 3.0]:
				_configure_valid()
				var first := _sample(boundary - sign_dir * jitter)
				var second := _sample(boundary + sign_dir * jitter)
				_press(0, first)
				for n in range(1, 60):
					_drag(0, second if n % 2 else first)
				_expect(emitted_directions == [start],
					"%s jitter ±%s° sent %d directions" % [label, jitter, emitted_directions.size()])
				_release(0, CENTER)

			_configure_valid()
			_press(0, _at(start))
			for step in range(-12, 11):
				_drag(0, _sample(boundary + sign_dir * step * 0.5))
			_expect(emitted_directions == [start], label + " holds through the 5° margin")
			_drag(0, _sample(boundary + sign_dir * 5.5))
			_expect(emitted_directions == [start, target], label + " switches immediately past 5°")
			_release(0, CENTER)

	_configure_valid()
	_press(0, _sample(0))
	_drag(0, _sample(179))
	_expect(emitted_directions == [Vector2.RIGHT, Vector2.LEFT], "first reversal sample turns LEFT")
	_drag(0, _sample(-179))
	_drag(0, _sample(-156))
	_expect(emitted_directions == [Vector2.RIGHT, Vector2.LEFT], "LEFT holds across the angle wrap")
	_release(0, CENTER)

	_configure_valid()
	_press(0, _sample(22))
	_drag(0, _sample(23))
	_expect(touch.knob_offset().is_equal_approx(_sample(23) - CENTER), "knob follows jitter")
	_drag(0, CENTER + Vector2.RIGHT * (0.22 * RADIUS))
	_expect(touch.direction() == Vector2.RIGHT, "0.22R keeps movement")
	_drag(0, CENTER + Vector2.RIGHT * (0.20 * RADIUS))
	_expect(touch.direction() == Vector2.RIGHT, "0.20R still keeps movement")
	_drag(0, CENTER + Vector2.RIGHT * (0.19 * RADIUS))
	_expect(touch.direction() == Vector2.ZERO, "0.19R stops movement")
	_drag(0, _sample(23))
	_expect(touch.direction() == Vector2(1, 1), "neutral clears angular memory")
	_release(0, CENTER)
	_press(0, _sample(22))
	_expect(touch.direction() == Vector2.RIGHT, "release clears angular memory")
	_drag(0, CENTER)
	_drag(0, CENTER + Vector2.LEFT * (0.24 * RADIUS))
	_expect(touch.direction() == Vector2.ZERO, "0.24R cannot restart movement")
	_drag(0, CENTER + Vector2.LEFT * (0.25 * RADIUS))
	_expect(touch.direction() == Vector2.LEFT, "first sample at 0.25R turns LEFT")
	_release(0, CENTER)


func _board_checks() -> void:
	var board := Rect2(180, 350, 930, 300)
	var above := CENTER + Vector2.UP * (RADIUS + 1.0)
	var corner := BOMB_CENTER + Vector2(-55, -55)
	emitted_directions.clear()
	emitted_bombs.clear()
	touch.configure(CENTER, RADIUS, STICK_AREA, BOMB_AREA, board, BOMB_CENTER, 60.0)
	_expect(not _press(0, above) and not _drag(0, CENTER) and not _release(0, CENTER),
		"a board press above the stick never captures")
	_expect(not _press(1, corner) and not _release(1, BOMB_CENTER), "the bomb square corner falls through")
	_expect(emitted_directions.is_empty() and emitted_bombs.is_empty(), "board misses emit nothing")
	_expect(_press(0, CENTER + Vector2.RIGHT * RADIUS) and touch.direction() == Vector2.RIGHT,
		"the stick rim on the board steers")
	_expect(_press(1, BOMB_CENTER + Vector2.LEFT * 60.0) and emitted_bombs == [&"down"],
		"the bomb rim on the board fires")
	_expect(_drag(1, above) and _release(1, above) and emitted_bombs == [&"down", &"up"],
		"the captured bomb releases anywhere on the board")
	_expect(_release(0, corner) and touch.direction() == Vector2.ZERO, "the captured stick releases on the board")
	_configure_valid()
	_expect(_press(0, above) and _press(1, corner), "four-argument configure restores rectangular reach")
	_release(0, above)
	_release(1, corner)


func _unit_checks() -> void:
	touch = TouchInput.new()
	touch.direction_sink = func(direction: Vector2) -> void: emitted_directions.append(direction)
	touch.bomb_sink = func(event: StringName) -> void: emitted_bombs.append(event)
	_expect(not _press(0, CENTER) and emitted_directions.is_empty() and emitted_bombs.is_empty(),
		"an unconfigured producer ignores touches")
	_expect(not _drag(0, CENTER + Vector2(RADIUS, 0)), "an unconfigured producer ignores drags")
	touch.configure(CENTER, RADIUS, Rect2(), BOMB_AREA)
	_expect(not _press(0, CENTER) and not _press(0, BOMB_CENTER),
		"an empty stick area leaves the producer unconfigured")
	touch.configure(CENTER, RADIUS, STICK_AREA, Rect2())
	_expect(not _press(0, CENTER) and not _press(0, BOMB_CENTER),
		"an empty bomb area leaves the producer unconfigured")
	_configure_valid()

	# Counterexample: 30 degrees above +x is the (1, -1) diagonal, not the dominant axis.
	_expect(_press(0, CENTER + Vector2(0.866, -0.5) * RADIUS), "a stick press is used")
	_expect(touch.direction() == Vector2(1, -1),
		"counterexample: 30 degrees above +x maps to the (1, -1) diagonal")
	_expect(touch.knob_offset().is_equal_approx(Vector2(0.866, -0.5) * RADIUS),
		"the knob follows the finger offset")
	_release(0, CENTER + Vector2(0.866, -0.5) * RADIUS)
	_expect(touch.direction() == Vector2.ZERO and touch.knob_offset() == Vector2.ZERO,
		"a release sends ZERO and idles the knob")

	emitted_directions.clear()
	_expect(_press(0, CENTER + Vector2(0.1, 0) * RADIUS) and touch.direction() == Vector2.ZERO,
		"counterexample: a finger inside the dead zone gives ZERO")
	_expect(emitted_directions.is_empty(), "a dead-zone press emits nothing")
	_release(0, CENTER + Vector2(0.1, 0) * RADIUS)
	_expect(emitted_directions.is_empty(), "a dead-zone release emits nothing")
	_press(0, CENTER + Vector2(0.24, 0) * RADIUS)
	_expect(touch.direction() == Vector2.ZERO, "a finger at 0.24 of the radius stays in the dead zone")
	_drag(0, CENTER + Vector2(0.26, 0) * RADIUS)
	_expect(touch.direction() == Vector2.RIGHT, "a drag just outside DEAD_ZONE starts the direction")
	_release(0, CENTER + Vector2(0.26, 0) * RADIUS)

	for candidate in SECTORS:
		emitted_directions.clear()
		_expect(_press(0, _at(candidate)), "a press at each direction is used")
		_expect(touch.direction() == candidate,
			"the stick quantizes %s to the nearest direction" % candidate)
		_expect(emitted_directions.size() == 1 and emitted_directions[0] == candidate,
			"the press emits the new direction once")
		_release(0, _at(candidate))

	emitted_directions.clear()
	_press(0, CENTER + Vector2(cos(deg_to_rad(22.0)), -sin(deg_to_rad(22.0))) * RADIUS)
	_expect(touch.direction() == Vector2.RIGHT, "22 degrees above +x is still RIGHT")
	_release(0, CENTER)
	_press(0, CENTER + Vector2(cos(deg_to_rad(23.0)), -sin(deg_to_rad(23.0))) * RADIUS)
	_expect(touch.direction() == Vector2(1, -1), "23 degrees above +x crosses into the (1, -1) sector")
	_release(0, CENTER)
	_press(0, CENTER + Vector2(0, -0.5) * RADIUS)
	_expect(touch.direction() == Vector2.UP, "a finger above the centre is UP on a y-down screen")
	_release(0, CENTER)
	_press(0, CENTER + Vector2(0, 0.5) * RADIUS)
	_expect(touch.direction() == Vector2.DOWN, "a finger below the centre is DOWN")
	_release(0, CENTER)

	_press(0, CENTER + Vector2(0, -3.0) * RADIUS)
	_expect(touch.knob_offset().is_equal_approx(Vector2(0, -RADIUS)),
		"knob_offset clamps the finger offset to stick_radius")
	_expect(touch.direction() == Vector2.UP, "a finger past the radius keeps the direction")
	_release(0, CENTER)

	emitted_directions.clear()
	_press(0, CENTER + Vector2(0.5, 0) * RADIUS)
	_expect(emitted_directions.size() == 1 and emitted_directions[0] == Vector2.RIGHT,
		"the press emits RIGHT once")
	_drag(0, CENTER + Vector2(0.9, 0) * RADIUS)
	_expect(emitted_directions.size() == 1, "a drag within the same sector emits nothing")
	_drag(0, CENTER + Vector2(0.5, 0.5) * RADIUS)
	_expect(emitted_directions.size() == 2 and emitted_directions[1] == Vector2(1, 1),
		"a drag across a sector emits the new direction once")
	_drag(0, CENTER + Vector2(0.1, 0.0) * RADIUS)
	_expect(emitted_directions.size() == 3 and emitted_directions[2] == Vector2.ZERO,
		"a drag into the dead zone emits ZERO once")
	_expect(_release(0, CENTER + Vector2(0.1, 0.0) * RADIUS) and emitted_directions.size() == 3,
		"a release while already idle sends nothing")

	emitted_directions.clear()
	_expect(_press(0, CENTER + Vector2(0.6, 0) * RADIUS), "a press takes the stick")
	_expect(_press(1, CENTER + Vector2(-0.6, 0) * RADIUS),
		"a second press inside the held stick area is used")
	_expect(touch.direction() == Vector2.RIGHT and emitted_directions.size() == 1,
		"a second finger cannot steal the stick")
	_expect(not _drag(1, CENTER + Vector2(-0.6, 0) * RADIUS), "an untracked second finger's drag is ignored")
	_expect(not _drag(9, CENTER + Vector2(-0.6, 0) * RADIUS), "an untracked finger's drag is ignored")
	_expect(_drag(0, CENTER + Vector2(0, -0.6) * RADIUS) and touch.direction() == Vector2.UP,
		"the stick finger's drag re-quantizes")
	_expect(_release(0, CENTER + Vector2(0, -0.6) * RADIUS) and touch.direction() == Vector2.ZERO,
		"releasing the stick sends ZERO and frees it")
	_expect(not _drag(0, CENTER + Vector2(0, -0.6) * RADIUS) and not _release(0, CENTER),
		"drags and releases of the released finger are untracked")

	emitted_directions.clear()
	emitted_bombs.clear()
	_expect(_press(1, BOMB_CENTER), "a bomb press is used")
	_expect(emitted_bombs.size() == 1 and emitted_bombs[0] == &"down", "a bomb press sends one down event")
	_expect(_drag(1, CENTER + Vector2(0, -0.6) * RADIUS) and emitted_bombs.size() == 1,
		"dragging the held bomb finger sends no repeat")
	_expect(touch.direction() == Vector2.ZERO and emitted_directions.is_empty(),
		"a bomb finger dragged over the stick area stays the bomb")
	_expect(_press(2, BOMB_CENTER) and emitted_bombs.size() == 1,
		"a second finger on the held bomb button is ignored without sending down")
	_expect(not _release(2, BOMB_CENTER) and emitted_bombs.size() == 1,
		"releasing the ignored second finger sends nothing")
	_expect(_release(1, BOMB_CENTER) and emitted_bombs.size() == 2 and emitted_bombs[1] == &"up",
		"the bomb finger's release sends up")
	_expect(not _release(3, BOMB_CENTER) and emitted_bombs.size() == 2,
		"a release of an untracked finger sends nothing")
	_expect(_press(1, BOMB_CENTER) and emitted_bombs.size() == 3 and emitted_bombs[2] == &"down",
		"another press sends a fresh down event")
	_release(1, BOMB_CENTER)
	_expect(emitted_bombs.size() == 4 and emitted_bombs[3] == &"up", "the second press also sends one up event")

	emitted_directions.clear()
	emitted_bombs.clear()
	_expect(_press(0, CENTER + Vector2(0.6, -0.6) * RADIUS), "the stick takes the first finger")
	_expect(_press(1, BOMB_CENTER) and emitted_bombs.size() == 1, "the bomb takes a second finger")
	_expect(touch.direction() == Vector2(1, -1) and emitted_bombs[0] == &"down",
		"the stick finger and bomb finger work at the same time")
	emitted_directions.clear()
	_expect(_drag(0, BOMB_CENTER) and touch.direction() == Vector2.RIGHT,
		"a stick finger dragged over the bomb area stays the stick")
	_expect(emitted_bombs.size() == 1 and emitted_directions.size() == 1,
		"the stick drag emits only the stick direction")
	_expect(_drag(1, CENTER + Vector2(-0.6, 0) * RADIUS) and touch.direction() == Vector2.RIGHT,
		"a bomb finger dragged over the stick area stays the bomb")
	_expect(emitted_directions.size() == 1 and emitted_bombs.size() == 1,
		"the bomb drag sends nothing")
	_expect(_release(0, BOMB_CENTER) and touch.direction() == Vector2.ZERO and emitted_bombs.size() == 1,
		"releasing the stick leaves the bomb held")
	_expect(_release(1, CENTER) and emitted_bombs.size() == 2 and emitted_bombs[1] == &"up",
		"releasing the bomb finger sends up with the stick released")

	emitted_directions.clear()
	emitted_bombs.clear()
	_expect(not _press(4, Vector2(600, 100)), "a grid touch returns false")
	_expect(not _drag(4, Vector2(600, 100)) and not _release(4, Vector2(600, 100)),
		"grid drags and releases return false")
	_expect(emitted_directions.is_empty() and emitted_bombs.is_empty(), "grid touches send nothing")
	_press(0, CENTER + Vector2(0.6, 0) * RADIUS)
	emitted_directions.clear()
	_expect(not _press(5, Vector2(600, 100)) and emitted_directions.is_empty()
		and touch.direction() == Vector2.RIGHT,
		"a grid touch while the stick is held changes nothing")
	_release(0, CENTER)

	emitted_directions.clear()
	emitted_bombs.clear()
	_press(0, CENTER + Vector2(0.6, -0.6) * RADIUS)
	_press(1, BOMB_CENTER)
	emitted_directions.clear()
	emitted_bombs.clear()
	touch.reset()
	_expect(touch.direction() == Vector2.ZERO and touch.knob_offset() == Vector2.ZERO,
		"reset idles the stick without sending")
	_expect(emitted_directions.is_empty() and emitted_bombs.is_empty(), "reset emits nothing")
	_expect(not _drag(0, CENTER + Vector2(0.6, 0) * RADIUS), "a drag after reset is untracked")
	_expect(not _release(0, CENTER), "a release after reset is untracked")
	_expect(not _drag(1, BOMB_CENTER), "a bomb drag after reset is untracked")
	_expect(not _release(1, BOMB_CENTER), "a bomb release after reset is untracked")
	_expect(emitted_directions.is_empty() and emitted_bombs.is_empty(),
		"events after reset send nothing")
	_expect(_press(0, CENTER + Vector2(0, 0.6) * RADIUS) and touch.direction() == Vector2.DOWN,
		"a fresh press after reset works")
	_release(0, CENTER + Vector2(0, 0.6) * RADIUS)
	_expect(_press(2, BOMB_CENTER) and emitted_bombs.size() == 1 and emitted_bombs[0] == &"down",
		"a fresh bomb press after reset works")
	_release(2, BOMB_CENTER)


func _scene_checks() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	root.size = Vector2i(1280, 720)
	app = load("res://scenes/main.tscn").instantiate()
	app.save_path = SAVE
	root.add_child(app)
	await process_frame
	await app.screen_opened()
	await _click(_find("btn_play"))
	await app.screen_opened()
	await _click(_find("startGame"))
	await app.screen_opened()
	await _click(_find("confirm"))
	await app.screen_opened()
	await _click(_find("startBtn"))
	await process_frame
	var game: Node2D = app.game
	_expect(is_instance_valid(game) and game.touch is TouchInput, "the main scene owns a TouchInput")
	if not is_instance_valid(game):
		return
	game.set_process(false)
	var center := Vector2(200, 500)
	var radius := 80.0
	var bomb_at := Vector2(1090, 510)
	game.touch.configure(center, radius, Rect2(40, 340, 320, 320), Rect2(1040, 440, 160, 160))
	var actor: Dictionary = game.simulation._actors[&"human"]
	actor.cell = Vector2i(4, 4)
	actor.position = Vector2(4, 4)
	actor.velocity = Vector2.ZERO
	actor.bomb_count = 0
	var board: Dictionary = game.simulation._board
	for y in range(2, 7):
		for x in range(2, 7):
			board[Vector2i(x, y)] = &"floor"
	game.state = game.simulation.snapshot()
	game.previous_state = {}
	_expect(game.get_snapshot().outcome == &"running", "the main scene starts a running round")
	var before: Vector2 = game.get_snapshot().actors[&"human"].position

	_touch_event(0, center + Vector2(0.866, -0.5) * radius, true)
	await process_frame
	_expect(game.touch.direction() == Vector2(1, -1), "the main scene feeds presses to TouchInput")
	for tick in 10:
		game.advance_time(1.0 / 35.0)
	var after: Vector2 = game.get_snapshot().actors[&"human"].position
	_expect(after.x > before.x and after.y < before.y,
		"the stick's diagonal moves the human on both axes")
	_touch_event(0, center + Vector2(0.866, -0.5) * radius, false)
	await process_frame

	_expect(_human_bombs(game) == 0, "no bomb is placed before the touch tap")
	_touch_event(1, bomb_at, true)
	_touch_event(1, bomb_at, false)
	game.advance_time(1.0 / 35.0)
	_expect(_human_bombs(game) == 1, "a touch bomb tap places exactly one bomb")

	game.paused = true
	_touch_event(0, center + Vector2(radius * 0.8, 0), true)
	await process_frame
	_expect(game.touch.direction() == Vector2.RIGHT and game.scheduler._directions[&"human"] == Vector2.ZERO,
		"touch input is dropped while the round cannot be controlled")
	_touch_event(0, center + Vector2(radius * 0.8, 0), false)
	game.paused = false
	await process_frame

	# A stick pressed while the human cannot be controlled (here the pause; likewise while dead
	# before respawn) drives the robot at the next host step once control returns, without the
	# finger having to cross into another direction (orchestrator review of C6-T1).
	game.paused = true
	_touch_event(0, center + Vector2(0, -radius * 0.8), true)
	await process_frame
	_expect(game.scheduler._directions[&"human"] != Vector2.UP, "a stick pressed in the pause is held back")
	game.paused = false
	game.capture_step(0.0)
	_expect(game.scheduler._directions[&"human"] == Vector2.UP,
		"the held stick drives the human as soon as control returns (%s)" % game.scheduler._directions[&"human"])
	_touch_event(0, center + Vector2(0, -radius * 0.8), false)
	await process_frame
	_expect(game.scheduler._directions[&"human"] == Vector2.ZERO, "releasing the stick then stops the human")

	_touch_event(0, center + Vector2(radius * 0.8, 0), true)
	await process_frame
	_expect(game.scheduler._directions[&"human"] == Vector2.RIGHT,
		"a touch press drives the scheduler when the round is running")
	# Every dead tick clears the held input and the scheduler's direction (Game's tick loop):
	# the stick's finger stays held, and its direction drives the robot again as soon as
	# control returns, without a new press (review of 2911fbd..881f49b, finding 1).
	for dead_tick in 3:
		game._clear_held()
		game.scheduler.set_direction(&"human", Vector2.ZERO)
	_expect(game.touch.direction() == Vector2.RIGHT and game.touch.stick_held(),
		"_clear_held keeps the stick's finger and direction")
	game.capture_step(0.0)
	_expect(game.scheduler._directions[&"human"] == Vector2.RIGHT,
		"after the dead ticks the held stick drives the human again (%s)" % game.scheduler._directions[&"human"])
	_touch_event(0, center + Vector2(radius * 0.8, 0), false)
	await process_frame
	_expect(game.scheduler._directions[&"human"] == Vector2.ZERO, "releasing the stick then stops the human")
	# The bomb button's finger is dropped: its later release sends no lone "up".
	_touch_event(1, bomb_at, true)
	_expect(game.touch.bomb_held(), "a finger holds the bomb button")
	game._clear_held()
	var events := []
	game.touch.bomb_sink = func(e): events.append(e)
	_touch_event(1, bomb_at, false)
	_expect(not game.touch.bomb_held() and events.is_empty(), "_clear_held drops the bomb finger without a release")

	app.queue_free()
	await process_frame
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))


func _configure_valid() -> void:
	touch.configure(CENTER, RADIUS, STICK_AREA, BOMB_AREA)
	emitted_directions.clear()
	emitted_bombs.clear()


func _at(direction: Vector2) -> Vector2:
	return CENTER + direction.normalized() * RADIUS * 0.8


func _press(index: int, at: Vector2) -> bool:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = true
	return touch.handle(event)


func _release(index: int, at: Vector2) -> bool:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = false
	return touch.handle(event)


func _drag(index: int, at: Vector2) -> bool:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = at
	return touch.handle(event)


func _touch_event(index: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	root.push_input(event)


func _human_bombs(game: Node) -> int:
	return game.get_snapshot().bombs.filter(func(bomb): return bomb.actor_id == &"human").size()


func _click(control: Control) -> void:
	if control == null:
		_expect(false, "control to click exists")
		return
	for wait in 900:
		if control.is_visible_in_tree(): break
		await process_frame
	var at := control.get_global_rect().get_center()
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = at
		event.global_position = at
		root.push_input(event)
	await process_frame
	await process_frame


func _find(node_name: String) -> Node:
	return app.find_child(node_name, true, false)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr(label)
