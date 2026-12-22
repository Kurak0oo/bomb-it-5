extends SceneTree
## P1-TRA1. Real viewport events, sampled at down and before each process pass.
## Default probes the input boundary. With --fixed-fps 35 -- immediate|slow|double
## replay the unmodified route instead. Append "cards" for the selection branch.
const Packs = preload("res://scripts/web_packs.gd")
const Swf = preload("res://scripts/ui/swf_screen.gd")
const Safe = preload("res://scripts/ui/safe_area.gd")
const Game = preload("res://scripts/game.gd")
var view: SubViewport
var app
var mode := "probe"
var failures := 0
var listen: int
var close: int
var start_point := Vector2.ZERO
var accepted := -1
var tick := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	# A live screen uses delta. Keep frame_locked off, including in the default gate.
	if OS.get_cmdline_user_args().is_empty():
		var output := []
		var code := OS.execute(OS.get_executable_path(), ["--headless", "--path",
			ProjectSettings.globalize_path("res://"), "--fixed-fps", str(int(Swf.FPS)),
			"--script", get_script().resource_path, "--", "probe"], output, true)
		for line in output:
			print(line)
			if "SCRIPT ERROR" in line or "ERROR:" in line: code = 1
		quit(code)
		return
	var args := OS.get_cmdline_user_args()
	mode = args[0]
	Packs.test_root = OS.get_environment("PROJECTSTAR_PACKS")
	if Packs.test_root.is_empty():
		var git := []
		if OS.execute("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], git) == 0:
			Packs.test_root = git[0].strip_edges().get_base_dir().path_join(".artifacts/web/packs")
	if not FileAccess.file_exists(Packs.test_root.path_join("common.pck")):
		print("FAIL: set PROJECTSTAR_PACKS to the generated web packs directory")
		quit(1)
		return
	Safe.override = [0, 0, 0, 0]
	var pack := Packs.new()
	root.add_child(pack)
	for file in DirAccess.get_files_at(Packs.test_root):
		if file.ends_with(".pck"): _check(await pack._mount(file.get_basename()), file)
	pack.free()
	var timeline: Dictionary = Swf.layout_of(&"loading_map").timeline
	listen = int(timeline.opened_after_input + timeline.game_schedule.robots)
	close = int(timeline.opened_after_input + timeline.closed_index)
	view = SubViewport.new()
	view.size = Vector2i(854, 390)
	root.add_child(view)
	app = preload("res://scenes/main.tscn").instantiate()
	app.save_path = "/dev/null"
	app.seed_math_random(4242)
	app.session._rng.seed = 4242
	view.add_child(app)
	await _route(args)
	_check(Packs.missing.is_empty(), "missing art " + str(Packs.missing.keys().slice(0, 3)))
	view.free()
	await process_frame
	print("PASS: transition timing " + mode if failures == 0 else "FAIL: %d transition checks" % failures)
	quit(int(failures != 0))


func _route(args: PackedStringArray) -> void:
	await _steps(301)
	await _tap("play", 240, "start")
	await _tap("start", 40, "arcadeMode")
	await _tap("arcadeMode", 15)
	if "cards" in args:
		await _tap("killMode", 15)
		await _tap("arcadeMode", 25)
		return
	await _tap("enemiesThree", 10)
	await _tap("normal", 10)
	await _tap("mapMenu", 8)
	await _tap("cinemaStages", 10)
	_check(app.session.stage == &"cinema" and app.session.enemies == 3 and
		app.session.difficulty == &"normal", "Cinema configuration")
	await _tap("confirm", 45, "startBtn")
	# In Flash the same position at +2 hits CharacterSelectUI.startHandle.
	if mode == "double": _check(accepted == tick - 45 + 2, "second NEXT hits START")
	await _round("startBtn")
	if not is_instance_valid(app.game): return
	await _loss("paced" in args, 360 if "return" in args else 295)
	if _hit("okBt") != null: await _tap("okBt", 20)
	if _hit("restartBtn") == null:
		_check(false, "loss offers RETRY")
		return
	accepted = -1
	await _round("restartBtn")
	if mode != "probe":
		var duration := 70 if "return" in args else 2100
		var stopped := -1
		for j in duration:
			if stopped < 0 and not app.game._can_control(): stopped = j
			if j % 35 == 0: _touch(0, true, Vector2.RIGHT if j % 70 == 0 else Vector2.LEFT)
			if j % 35 == 34: _touch(0, false)
			if j in [duration - 34, duration - 33]: _touch(1, j == duration - 34)
			await _steps(1)
		print("movement ", duration, " first unavailable ", stopped, " before pause ",
			app.current, " ", app.game.state.outcome, " tick ", app.game.state.tick)
	else:
		_key(KEY_P, true)
		_key(KEY_P, false)
		await _steps(2)
		_key(KEY_P, true)
		_key(KEY_P, false)
		_check(app.game.pause_after < 0 and not app.game.paused, "P cancels pending pause")
	await _tap("pause", 25, "mainMenu")
	if mode == "double" and _hit("mainMenu") != null:
		# TRA1's recovery tap at the old HUD point, already behind PauseUI.
		_pointer(_point("pause"), 0, false)
		_check(_hit("mainMenu") != null, "recovery tap stays on PauseUI")
		await _steps(25)
	elif _hit("mainMenu") == null:
		await _tap("pause", 25, "mainMenu", true)
	if _hit("mainMenu") != null:
		await _tap("mainMenu", 85, "start")
		if mode == "probe":
			# No process frame between entering settings and pressing NEXT.
			_pointer(_point("start"), 0, false)
			var settings = app.screen
			var next := _point("confirm")
			_pointer(next, 0, false)
			_check(_hit("startBtn") != null and not settings.can_process(), "same-tick NEXT")
			await _steps(2)
			_pointer(next, 0, false)
			_check(app.current == &"playing" and _visible("loading_map"), "repeat lands on START")
			await _steps(2)


func _loss(paced: bool, duration: int) -> void:
	var origin := Time.get_ticks_usec()
	var cartoon = app._game_swf.get_meta("end_cartoon")
	var showing := false
	var score := -1
	var shown := -1
	var removed := -1
	_check(Packs.layouts.has("score") and Packs.manifests.has("score"), "score prepared before loss")
	for j in duration:
		# The boundary probe already planted its bomb under the cover.
		if mode != "probe" and j in [0, 1, 100, 101, 200, 201]: _touch(1, j % 100 == 0)
		if score < 0:
			if showing != (cartoon.path() != ""):
				showing = not showing
				if not showing: removed = j
				print("cartoon ", showing, " ", j, " ", (Time.get_ticks_usec() - origin) / 1000, "ms")
			if shown < 0 and _visible("score"): shown = j
			if _hit("restartBtn") != null:
				score = j
				print("score ", shown, "/", score)
				_art("score")
		if paced and score < 0:
			var wait := origin + roundi((j + 1) * 1e6 / Swf.FPS) - Time.get_ticks_usec()
			if wait > 0: OS.delay_usec(wait)
		await _steps(1)
	_check(removed >= 0 and shown == removed and score == removed, "onePScore on animationComplete")


func _round(action: String) -> void:
	var point := _point(action) if accepted < 0 else start_point
	var opened := -1
	var unlocked := -1
	for j in 100:
		_pointer(point, j, mode == "double")
		if j == 0 and accepted < 0: accepted = tick
		if is_instance_valid(app.game):
			var elapsed := tick - accepted
			var game = app.game
			if unlocked < 0 and not paused and game._can_control(): unlocked = elapsed
			if elapsed == 0:
				_check(_visible("loading_map"), action + " cover on down")
				_art("loading_map")
			if elapsed < close:
				_check(_visible("loading_map") and game.state.tick == 0, action + " covered until close")
			if opened < 0 and _visible("game") and not _visible("loading_map"):
				opened = elapsed
				_art("game")
			if mode == "probe":
				if elapsed in [0, 7, listen - 1, listen, listen + 1, close - 1, close, close + 1]:
					_probe(game, elapsed)
				if elapsed == close + 1:
					_check(game.state.tick == 1 and not game.state.bombs.is_empty(),
						"accepted pre-close bomb reaches the first simulation step")
		await _steps(1)
	print(action, " open/unlock ", opened, "/", unlocked)
	_check(opened == close and unlocked == listen, action + " cover/listeners")


func _probe(game, elapsed: int) -> void:
	var live := elapsed >= listen
	var queue = game.scheduler._bomb_queues[&"human"]
	var before: int = queue._pending.size()
	_key(KEY_SPACE, true)
	_key(KEY_RIGHT, true)
	var keyboard: bool = queue._pending.size() == before + 1 and game.held.has(KEY_RIGHT)
	_check(keyboard if live else queue._pending.size() == before and game.held.is_empty(),
		"Space and Right at %d" % elapsed)
	_key(KEY_SPACE, false)
	_key(KEY_RIGHT, false)
	before = queue._pending.size()
	_touch(0, true, Vector2.RIGHT)
	_touch(1, true)
	var touch: bool = queue._pending.size() == before + 1 and game.touch.bomb_held() and \
		game.scheduler._directions[&"human"] == Vector2.RIGHT
	_check(touch if live else queue._pending.size() == before and not game.touch.stick_held()
		and not game.touch.bomb_held(), "bomb and stick at %d" % elapsed)
	_touch(1, false)
	_touch(0, false)
	print("input ", elapsed, " keyboard=", keyboard, " touch=", touch)


func _tap(action: String, duration: int, target := "", single := false) -> void:
	var point := _point(action)
	var old = app.screen
	var opened := -1
	var unlocked := -1
	var repeat := mode == "double" and action not in ["enemiesThree", "normal", "mapMenu", "cinemaStages"]
	if mode == "probe" and action == "pause": repeat = true
	if action in ["start", "confirm", "mainMenu"]:
		var next: String = {"start":"settings", "confirm":"character", "mainMenu":"menu"}[action]
		_check(Packs.layouts.has(next) and Packs.manifests.has(next), next + " tables before down")
	for j in duration:
		_pointer(point, j, repeat and not single)
		if action == "confirm":
			if j == 0 and _hit("startBtn") != null: start_point = _point("startBtn")
			if is_instance_valid(app.game) and accepted < 0:
				accepted = tick
				_check(_visible("loading_map"), "double NEXT starts loading on second down")
				_art("loading_map")
		if target != "":
			if action != "pause" and is_instance_valid(old):
				_check(not old.can_process(), action + " outgoing disabled at " + str(j))
			var id: String = {"start":"menu", "arcadeMode":"settings",
				"startBtn":"character", "mainMenu":"pause"}[target]
			if opened < 0 and _visible(id):
				opened = j
				_art(id)
			if j == 2 and action in ["play", "start", "confirm"] and not is_instance_valid(app.game):
				_check(app.screen.get_child(0)._t > 0, id + " timeline advances")
			if unlocked < 0 and _hit(target) != null: unlocked = j
		elif opened < 0:
			var hit = _hit(action)
			if action in ["mapMenu", "cinemaStages"]:
				if (_hit("cinemaStages") != null) == (action == "mapMenu"): opened = j
			elif hit != null and hit.rec.node.get_meta("swf_frame", 0) == 3:
				opened = j
			unlocked = opened if action == "mapMenu" else 0
		await _steps(1)
	print(action, " open/unlock ", opened, "/", unlocked)
	if target != "":
		var expected := Game.PAUSE_DELAY_STEPS if action == "pause" else 0
		_check(opened == expected and unlocked == expected, action + " open/unlock")
	elif action != "okBt": _check(opened in [0, 1], action + " feedback")


func _pointer(point: Vector2, j: int, repeat: bool) -> void:
	var down := j == 0 or (repeat and j == 2)
	if not down and not (mode == "slow" and j == 6): return
	if down:
		var motion := InputEventMouseMotion.new()
		motion.position = point
		view.push_input(motion, true)
	for pressed in [true, false]:
		if mode == "slow" and pressed != down: continue
		var event := InputEventMouseButton.new()
		event.position = point
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		view.push_input(event, true)


func _art(id: String) -> void:
	for s in app.screen.get_children():
		if not s is Swf or s.screen_name != id: continue
		var requested := 0
		var absent := 0
		for rec in s._records:
			if rec.node.is_visible_in_tree() and rec.get("want_art", -1) >= 0:
				requested += 1
				if rec.get("shown_art", -1) < 0: absent += 1
		print(id, " opening absent ", absent, "/", requested)
		_check(requested > 0 and absent == 0, id + " populated on opening")


func _visible(id: String) -> bool:
	for child in app.screen.get_children():
		if child is Swf and child.screen_name == id and child.is_visible_in_tree(): return true
	return false


func _hit(action: String):
	for s in app.screen.get_children():
		if s is Swf and s.is_visible_in_tree():
			for b in s._hits.get_children():
				if b.rec.entry.action == action and b.is_visible_in_tree() and b.can_process() and not b.disabled:
					return b
	return null


func _point(action: String) -> Vector2:
	var b = _hit(action)
	if b == null:
		_check(false, "missing " + action)
		return Vector2.ZERO
	var r = b.rec.entry.stage_bounds
	var point := Vector2((r[0]+r[2])/2, (r[1]+r[3])/2)
	if b.rec.has("phone"): point = b.rec.phone * point
	return b.get_parent().get_parent().to_global(point)


func _touch(id: int, down: bool, direction := Vector2.ZERO) -> void:
	var touch = app.game.touch
	var event := InputEventScreenTouch.new()
	event.index = id
	event.pressed = down
	event.position = touch.bomb_area.get_center() if id else touch.stick_center + direction * touch.stick_radius * 0.8
	view.push_input(event, true)


func _key(code: Key, down: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = down
	view.push_input(event, true)


func _steps(n: int) -> void:
	for i in n:
		await process_frame
		tick += 1


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		print("FAIL: ", message)
