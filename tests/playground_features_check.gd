extends SceneTree
## The dev playground's transport, click tools and panels (tools/playground/playground.gd and its
## plugins): the timeline's capture frames, going back by deterministic replay (the frame and
## round state match the forward run), the J/K/L/Home shortcuts, the click tools' overlay and
## board actions, Resume AI, the reference Difference mode and the diff panel's node diff.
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
	_expect(not picked.is_empty(), "the inspector picks a node on the human's cell")
	if not picked.is_empty():
		_expect(NodeRectsArea.of(picked.node) < 300.0 * 300.0,
			"the pick is smaller than the board (%s)" % String(picked.path))

	# Resume AI undoes Stop AI.
	var spawn = playground.get_node("SpawnPanel")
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
	_finish()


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
