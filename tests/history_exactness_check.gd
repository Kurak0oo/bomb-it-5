extends SceneTree
## The playground's history rebuilds frames exactly (tools/playground/history.gd): a free
## session is played live from the title through the menus into a rolled round, with clicks
## and keys sent as the window sends them and Spawn actions given, and the state and display
## of every frame in a set of windows is recorded as it is first seen (a StateImage digest of
## the whole app: every node's properties, every script var and object, blinking included).
## Then the session goes back and forward (keyframe restore + journalled changes) and every
## frame passed again must have the digest it had live; a new choice in the past starts a new
## branch, and its frames are rebuilt exactly too. The memory the history holds for the
## session is printed (`MEMORY:` lines).
##
## The clicks are the recorded ones of tools/compare/cases/gameplay-cinema-item.json (title to
## START, the original's own clicks), so no coordinate is typed here.
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StateImage := preload("res://tools/history/state_image.gd")
const History := preload("res://tools/playground/history.gd")
const CASE := "res://tools/compare/cases/gameplay-cinema-item.json"
const SEED := 4242

var failures := 0
var checks := 0
var pg = null
## frame -> digest, as first seen live (current branch).
var live := {}
## Frames whose digest is recorded live / checked after a seek.
var watch := {}
var recording := true
var mismatches := 0
var compared := 0
var _first_mismatch := ""


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	# After the playground's own frame-start handler, before the runner's step.
	process_frame.connect(_on_frame_start)
	var mem_before := Performance.get_monitor(Performance.MEMORY_STATIC)

	# --- live: the menus by the original's clicks, then a round with keys and Spawn actions.
	var case: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(CASE))
	var start_click := -1
	for action in case.actions:
		if action.has("godot_command") and String(action.godot_command).begins_with("round"):
			start_click = 0
			continue
		var words := String(action.get("command", "")).split(" ", false)
		if words.is_empty():
			continue
		if words[0] == "step":
			await _live_step(int(words[1]))
		elif words[0] == "click":
			_click(Vector2(float(words[1]), float(words[2])))
			if start_click == 0:
				# A live click is applied at the end of the window frame (Playground.queue_change):
				# one game frame lets START reach the game.
				await _live_step(1)
				break
	var menus_end := int(pg.runner.frame)
	_expect(pg.game() != null, "START opens a round in free play (frame %d)" % menus_end)
	await _live_step(120)  # the map loads
	var round_from := int(pg.runner.frame)
	await _hold(KEY_DOWN, 20)
	await _tap(KEY_SPACE)
	await _hold(KEY_RIGHT, 14)
	var spawn = _plugin("spawn_panel")
	if spawn != null:
		spawn.give(&"speed")
	await _live_step(3)
	await _hold(KEY_UP, 25)
	await _tap(KEY_SPACE)
	if spawn != null:
		spawn.give(&"shield")
	await _hold(KEY_LEFT, 30)
	await _live_step(150)  # bombs go off, blinking
	var live_end := int(pg.runner.frame)
	var mem: Dictionary = pg.history.memory()
	print("MEMORY: free session to frame %d: %d keyframes, %.2f MB in images, %d kept nodes, static memory +%.1f MB, worst capture %.1f ms" % [
		live_end, mem.keyframes, mem.image_bytes / 1048576.0, mem.kept_nodes,
		(Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1048576.0, pg.history.worst_capture_msec])
	_expect(int(mem.keyframes) >= live_end / History.INTERVAL, "a keyframe every %d frames (%d)" % [History.INTERVAL, mem.keyframes])
	_expect(live.size() > 300, "frames recorded live (%d)" % live.size())

	# --- back and forward: every frame passed again has its live digest.
	recording = false
	# Each target is behind the last one (plus its 12 steps), so every seek restores a keyframe:
	# round, Spawn actions and blinking first, then the menus, then the first frame.
	var targets := [live_end - 10, live_end - 100, round_from + 70, round_from + 40, round_from + 22,
		round_from + 5, menus_end + 3, menus_end - 200, 37, 0]
	for target in targets:
		target = clampi(target, 0, live_end)
		await pg.seek(target)
		_expect(int(pg.runner.frame) == target, "seek lands on frame %d (got %d)" % [target, int(pg.runner.frame)])
		await _compare_now(target)
		await pg.step(12)
	_expect(compared > 100, "frames compared after seeks (%d)" % compared)
	_expect(mismatches == 0, "every rebuilt frame matches the live one (%d of %d differ; first: %s)" % [mismatches, compared, _first_mismatch])

	# --- a new choice in the past starts a new branch, rebuilt exactly as well.
	var branch_at := round_from + 30
	await pg.seek(branch_at)
	recording = true
	for f in live.keys():
		if int(f) > branch_at:
			live.erase(f)
	await _hold(KEY_DOWN, 12)
	await _tap(KEY_SPACE)
	await _live_step(60)
	var branch_end := int(pg.runner.frame)
	_expect(pg.history.nearest(branch_end) <= branch_end, "the branch has keyframes")
	recording = false
	mismatches = 0
	compared = 0
	for target in [branch_at + 2, branch_end - 5, branch_at + 40]:
		await pg.seek(target)
		await _compare_now(target)
		await pg.step(8)
	_expect(compared > 20, "branch frames compared (%d)" % compared)
	_expect(mismatches == 0, "the new branch's frames are rebuilt exactly (%d of %d differ; first: %s)" % [mismatches, compared, _first_mismatch])
	_finish()


func _on_frame_start() -> void:
	if pg == null or pg.runner == null or not bool(pg.runner.wants_frame):
		return
	var frame := int(pg.runner.frame)
	if frame % 200 == 0:
		printerr("progress: frame %d (%s), %d recorded, %d compared" % [frame, "live" if recording else "replay", live.size(), compared])
	if recording:
		live[frame] = _digest()
	elif live.has(frame):
		_compare(frame, _digest())


## After a seek: the frame it landed on runs in this window frame (or, landing on a keyframe,
## is the restored state), so its state is read at the frame's end.
func _compare_now(frame: int) -> void:
	await pg._frame_end()
	if live.has(frame):
		_compare(frame, _digest())


func _compare(frame: int, digest: int) -> void:
	compared += 1
	if digest != int(live[frame]):
		mismatches += 1
		if _first_mismatch.is_empty():
			_first_mismatch = "frame %d" % frame


func _digest() -> int:
	return StateImage.capture([pg.app], History.CONFIG).digest()


func _live_step(n: int) -> void:
	await pg.step(n)


func _click(at: Vector2) -> void:
	var move := InputEventMouseMotion.new()
	move.position = at
	move.global_position = at
	pg._send_to_game(move)
	for pressed in [true, false]:
		var button := InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTON_LEFT
		button.position = at
		button.global_position = at
		button.pressed = pressed
		pg._send_to_game(button)


func _key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	pg._send_to_game(event)


func _hold(code: Key, frames: int) -> void:
	_key(code, true)
	await _live_step(frames)
	_key(code, false)
	await _live_step(1)


func _tap(code: Key) -> void:
	_key(code, true)
	await _live_step(1)
	_key(code, false)
	await _live_step(1)


func _plugin(name: String):
	for child in pg.get_children():
		if child.get_script() != null and String(child.get_script().resource_path).get_file().get_basename() == name:
			return child
	return null


func _expect(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: " + what)


func _finish() -> void:
	if failures == 0:
		print("PASS: %d history exactness checks" % checks)
	quit(1 if failures > 0 else 0)
