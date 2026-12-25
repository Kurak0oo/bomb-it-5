extends SceneTree
## The dev playground's transport, click tools and panels (tools/playground/playground.gd and its
## plugins): the timeline's capture frames, going back by deterministic replay (the frame and
## round state match the forward run), the J/K/L/Home shortcuts, the click tools' overlay and
## board actions, Resume AI (also for a seat the case stopped), the reference Difference mode,
## the diff panel's node diff, the journal of changes made by hand (redone when going back and
## forward again, dropped past a new change), and the runner that keeps the case running: a
## trace tick reached by going back, and the capture after the trace reached by stepping on,
## both match their goldens.
##
## WALK_FRAME is tests/playground_check.gd's (godot_capture's walk dump, frame 707).
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const BoardGeometry := preload("res://tools/playground/board_geometry.gd")
const WALK_FRAME := 707

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var playground = PLAYGROUND.instantiate()
	root.add_child(playground)
	await process_frame
	await process_frame
	playground.case_name = "gameplay-cinema-bomb"
	playground.capture_name = "walk"
	await playground.load_case()
	var running = playground.game()
	if playground.runner == null or running == null:
		_expect(false, "the cinema bomb case loads to a round")
		_finish()
		return

	# The timeline reads the case's own steps.
	_expect(int(playground.capture_frames.get("walk", -1)) == WALK_FRAME,
		"the timeline puts walk at frame %d (got %s)" % [WALK_FRAME, playground.capture_frames.get("walk")])
	_expect(playground.total_frames > WALK_FRAME and int(playground.timeline.total) == playground.total_frames,
		"the timeline spans the whole case (%d frames)" % playground.total_frames)

	# Forward to walk + 3, remember the round there, then go past it and back.
	await playground.step(3)
	var forward: Dictionary = playground.game().get_snapshot()
	await playground.step(4)
	await playground.step_back(4)
	_expect(int(playground.runner.frame) == WALK_FRAME + 3,
		"−4 from walk + 7 lands on walk + 3 (got %d)" % int(playground.runner.frame))
	var replayed: Dictionary = playground.game().get_snapshot()
	_expect(int(replayed.tick) == int(forward.tick), "the replayed frame has the forward run's tick")
	_expect(replayed.actors[&"human"].position == forward.actors[&"human"].position,
		"the replayed frame has the forward run's player position")
	_expect(playground.capture_name == "walk", "going back keeps walk as the capture ⏮ returns to")

	# Shortcuts: L steps one, Shift+L ten, Home back to the capture.
	await _key(playground, KEY_L, false)
	_expect(int(playground.runner.frame) == WALK_FRAME + 4, "L steps one frame")
	await _key(playground, KEY_L, true)
	_expect(int(playground.runner.frame) == WALK_FRAME + 14, "Shift+L steps ten frames")
	await _key(playground, KEY_HOME, false)
	_expect(int(playground.runner.frame) == WALK_FRAME, "Home goes back to walk")
	await _key(playground, KEY_K, false)
	_expect(playground._playing, "K starts playing")
	await _key(playground, KEY_K, false)
	_expect(not playground._playing, "K pauses again")

	# Zoom.
	playground.zoom = 1.0
	playground._layout_stage()
	_expect(playground.stage_frame.scale == Vector2.ONE, "1× draws the stage at its own size")

	# Click tools: anything but Game makes the overlay take the click.
	var inspector = playground.get_node("Inspector")
	playground.set_click_tool(1)
	_expect(playground.overlay.mouse_filter == Control.MOUSE_FILTER_STOP and inspector.check.button_pressed,
		"the Inspect tool makes the overlay take clicks and ticks the inspector")
	playground.set_click_tool(0)
	_expect(playground.overlay.mouse_filter == Control.MOUSE_FILTER_IGNORE and not inspector.check.button_pressed,
		"the Game tool gives clicks back to the game")

	running = playground.game()
	playground.runner.key("down", false)
	await playground.step(1)
	var board := BoardGeometry.board_layout()
	var snapshot: Dictionary = running.get_snapshot()
	var human_cell: Vector2i = snapshot.actors[&"human"].cell
	var target := _next_floor(snapshot, human_cell)
	_expect(target.x >= 0, "the snapshot has a floor cell next to the human")
	if target.x >= 0:
		playground.stage_clicked.emit(2, BoardGeometry.cell_centre(board, target))
		await playground.step(2)
		_expect(running.get_snapshot().actors[&"human"].cell == target, "Move player here moves the player to the clicked cell")
		var pickup_cell := _next_floor(running.get_snapshot(), target, human_cell)
		if pickup_cell.x >= 0:
			playground.stage_clicked.emit(3, BoardGeometry.cell_centre(board, pickup_cell))
			_expect(running.simulation.pickups().has(pickup_cell), "Place pickup here puts a pickup on the clicked cell")

	# Inspector pick on the human prefers the small actor over the board behind it.
	var picked: Dictionary = inspector.pick(BoardGeometry.cell_centre(board, running.get_snapshot().actors[&"human"].cell))
	_expect_art(not picked.is_empty(), "the inspector picks a node on the human's cell")
	if not picked.is_empty():
		_expect(NodeRectsArea.of(picked.node) < 300.0 * 300.0,
			"the pick is smaller than the board (%s)" % String(picked.path))

	# A seat the case itself stopped (`ai-stop`) offers Resume too.
	var spawn = playground.get_node("SpawnPanel")
	var case_stopped: Dictionary = running.stopped_ai
	_expect(not case_stopped.is_empty(), "the cinema bomb case stops AI seats (%s)" % str(case_stopped.keys()))
	for seat in case_stopped:
		_expect(spawn._stop_buttons[int(seat) - 1].text == "Resume AI %d" % int(seat),
			"seat %d, stopped by the case, offers Resume AI" % int(seat))

	# Resume AI undoes Stop AI.
	spawn.stop_ai(1)
	_expect(spawn._stop_buttons[0].text == "Resume AI 1", "Stop AI 1 turns into Resume AI 1")
	spawn.resume_ai(1)
	_expect(spawn._stop_buttons[0].text == "Stop AI 1", "Resume AI 1 turns back into Stop AI 1")
	await playground.step(2)

	# Reference Difference mode uses the shader over the stage; Ghost has none.
	var peek = playground.get_node("ReferencePeek")
	var image := Image.create(700, 510, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.2, 0.4, 0.6, 1.0))
	image.save_png("user://ref_features.png")
	_expect(peek.load_reference(ProjectSettings.globalize_path("user://ref_features.png")), "a test reference loads")
	peek.set_mode(2)
	var ghost: TextureRect = playground.overlay.get_node_or_null("ReferenceGhost")
	_expect(ghost != null and ghost.visible and ghost.material is ShaderMaterial, "Difference paints the shader over the stage")
	peek.set_mode(1)
	_expect(ghost != null and ghost.material == null and is_equal_approx(ghost.modulate.a, 0.5), "Ghost is a plain half-opacity overlay")
	peek.set_mode(0)

	# The diff panel's node diff of walk against its golden.
	await playground.seek(WALK_FRAME)
	var diff = playground.get_node("DiffPanel")
	var result: Dictionary = diff.diff_current()
	_expect(result.get("captures", {}).has("walk"), "the diff panel diffs walk against its golden (%s)" % diff.summary.text.left(200))
	if result.get("captures", {}).has("walk"):
		var node: Dictionary = result.captures.walk.node
		_expect(int(node.get("reference_nodes", 0)) > 0, "the walk diff counts the golden's nodes")

	# Changes made by hand are journalled and redone when going back and forward again.
	await playground.load_case("gameplay-cinema-bomb", "walk")
	running = playground.game()
	playground.runner.key("down", false)
	await playground.step(1)
	var start_frame := int(playground.runner.frame)
	var moved_to := _next_floor(running.get_snapshot(), running.get_snapshot().actors[&"human"].cell)
	spawn.move_player(moved_to)
	await playground.step(2)
	playground._stage_clicked = true
	await _game_key(playground, KEY_RIGHT, true)
	await playground.step(6)
	await _game_key(playground, KEY_RIGHT, false)
	await playground.step(3)
	var end_frame := int(playground.runner.frame)
	var by_hand: Dictionary = playground.game().get_snapshot()
	_expect(playground.journal.size() == 3, "the move and the key press and release are journalled (%d)" % playground.journal.size())
	await playground.seek(start_frame - 5)
	await playground.seek(end_frame)
	var redone: Dictionary = playground.game().get_snapshot()
	_expect(int(redone.tick) == int(by_hand.tick) and redone.actors[&"human"].position == by_hand.actors[&"human"].position,
		"back and forward again redoes the move and the keys (%s vs %s)" % [redone.actors[&"human"].position, by_hand.actors[&"human"].position])
	spawn.give(&"speed")
	_expect(playground.journal.size() == 4, "a new change is journalled")
	await playground.seek(start_frame + 1)
	spawn.give(&"power")
	# Kept: the move at start_frame; dropped: the key press and release and the speed pickup.
	_expect(playground.journal.size() == 2 and String(playground.journal[-1].kind) == "give",
		"a change after going back drops the later entries (%d)" % playground.journal.size())
	_expect(playground.case_data().get("name", "") == "gameplay-cinema-bomb", "case_data() returns the loaded case")

	# Keys sent while playing land on a frame boundary and are journalled at it, so going back
	# and forward again redoes the same round.
	await playground.load_case("gameplay-cinema-bomb", "walk")
	playground._stage_clicked = true
	# Released through the playground, so it is journalled and redone too.
	await _game_key(playground, KEY_DOWN, false)
	await playground.step(1)
	var play_start := int(playground.runner.frame)
	playground.set_playing(true)
	for i in 3:
		await process_frame
	# Each key arrives while a step is in flight, the case this hold is for.
	await _until_stepping(playground)
	await _game_key(playground, KEY_LEFT, true)
	for i in 7:
		await process_frame
	await _until_stepping(playground)
	await _game_key(playground, KEY_LEFT, false)
	for i in 4:
		await process_frame
	playground.set_playing(false)
	while playground._stepping:
		await process_frame
	var played_end := int(playground.runner.frame)
	var played: Dictionary = playground.game().get_snapshot()
	_expect(playground.journal.size() == 3, "the release and both keys sent while playing are journalled (%d)" % playground.journal.size())
	await playground.seek(play_start - 2)
	await playground.seek(played_end)
	var replayed_play: Dictionary = playground.game().get_snapshot()
	_expect(int(replayed_play.tick) == int(played.tick) and replayed_play.actors[&"human"].position == played.actors[&"human"].position,
		"keys sent while playing are redone at their frames (%s vs %s)" % [replayed_play.actors[&"human"].position, played.actors[&"human"].position])

	# A seek asked for while playing is not dropped by the step in flight.
	playground.set_playing(true)
	for i in 2:
		await process_frame
	var seek_to := int(playground.runner.frame) + 20
	await playground.seek(seek_to)
	_expect(int(playground.runner.frame) == seek_to, "a seek during play reaches its frame (%d of %d)" % [int(playground.runner.frame), seek_to])

	# The runner keeps the case running: frames past a capture and inside a trace are the
	# comparison's own, so a trace tick diffs against its golden tick.
	await playground.load_case("gameplay-cinema-walk-stop", "stop")
	var span: Dictionary = {}
	for entry in playground.trace_spans:
		if String(entry.name) == "release":
			span = entry
	_expect(not span.is_empty(), "the walk-stop case has the release trace")
	if not span.is_empty():
		_expect(diff.frame_of({"at": "release", "tick": 5}) == int(span.start) + 6, "tick 5 of release is frame start + 6")
		await playground.seek(int(span.start) + 6)
		_expect(int(playground.runner.frame) == int(span.start) + 6, "going back reaches a frame before the first capture")
		var tick_result: Dictionary = diff.diff_current()
		var tick_entry: Dictionary = tick_result.get("captures", {}).get("release.t0005", {})
		_expect(not tick_entry.is_empty() and bool(tick_entry.node.passed),
			"release tick 5, reached by going back, matches its golden tick (%s)" % diff.summary.text.left(300))
		await playground.seek(int(playground.capture_frames["stop"]))
		var stop_result: Dictionary = diff.diff_current()
		var stop_entry: Dictionary = stop_result.get("captures", {}).get("stop", {})
		_expect(not stop_entry.is_empty() and bool(stop_entry.node.passed),
			"stepping on through the trace replays the case's own actions: stop matches its golden (%s)" % diff.summary.text.left(300))
	_finish()


func _game_key(playground, keycode: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = pressed
	root.push_input(event)
	await process_frame


func _until_stepping(playground) -> void:
	for i in 60:
		if playground._stepping:
			return
		await process_frame
	_expect(false, "playback had a step in flight")


func _key(playground, keycode: Key, shift: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.shift_pressed = shift
	event.pressed = true
	root.push_input(event)
	# Steps and replays run as coroutines started by the shortcut; wait for them to settle.
	for i in 3:
		await process_frame
	# While playing, a step is always in flight: wait only for loads then.
	while playground._loading or (playground._stepping and not playground._playing):
		await process_frame
	var release := event.duplicate() as InputEventKey
	release.pressed = false
	root.push_input(release)
	await process_frame


func _next_floor(snapshot: Dictionary, from: Vector2i, avoid := Vector2i(-1, -1)) -> Vector2i:
	var board: Dictionary = snapshot.get("board", {})
	for offset in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
			Vector2i(1, 1), Vector2i(-1, 1), Vector2i(1, -1), Vector2i(-1, -1)]:
		var cell: Vector2i = from + offset
		if cell == avoid or cell.x < 0 or cell.y < 0 or cell.x > 16 or cell.y > 14:
			continue
		if board.get(cell) == &"floor" and not Array(snapshot.get("bombs", [])).any(
				func(bomb): return bomb is Dictionary and bomb.get("cell") == cell):
			return cell
	return Vector2i(-1, -1)


## An expectation about the original's own images: it holds when any local art is present,
## and is noted as skipped when there is none.
func _expect_art(ok: bool, message: String) -> void:
	if DirAccess.dir_exists_absolute("res://original"): _expect(ok, message)
	else: print("SKIP (no local art): " + message)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if OS.get_environment("PLAYGROUND_VERBOSE") != "":
		print("%s %s" % ["ok  " if condition else "FAIL", label])
	if not condition:
		failures += 1
		printerr("FAIL: " + label)


func _finish() -> void:
	print("%s: %d playground feature checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)


class NodeRectsArea:
	static func of(item: CanvasItem) -> float:
		return preload("res://tools/playground/node_rects.gd").rect_of(item).get_area()
