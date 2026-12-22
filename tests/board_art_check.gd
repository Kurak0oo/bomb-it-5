extends "res://tests/transition_timing_check.gd"
## Live WebPacks, HAR2 viewport and seeds. Reuse the FX1 real-input helpers
## and fixed host cadence, including Game.firstMapLoadOver and gameStartHandler.
const SPENT := 15
# DM1's 32 gameplay waiters. The cover also has urgent animation jobs
# through +61. Measure the shared queue and check both ceilings.
const GAME_FIFO := 32
var game_peak := 0
var spent := 0
var history := {}
var peak := 0
var max_jobs := 0
var lag := 0
var blanks := {}
var changes := {}
var delayed := 0
var withheld_waits := 0


func _route(_args: PackedStringArray) -> void:
	view.size = Vector2i(844, 280) * 3
	await _steps(301)
	for withheld in [0, SPENT]:
		spent = withheld
		app.session = app.Session.new(4242)
		app.session.stage = &"cinema"
		app.session.difficulty = &"normal"
		await app.show_character_select()
		await _steps(45)
		await _play("startBtn")
		if _hit("okBt") != null: await _tap("okBt", 20)
		if _hit("restartBtn") == null:
			_check(false, "loss offers RETRY")
			return
		await _play("restartBtn")
		app.show_main_menu()
		await _steps(30)
		Swf._resized.clear()
		Swf._resized_order.clear()
		Swf._resized_bytes = 0
	if failures == 0: print("PASS board art")


func _play(action: String) -> void:
	history.clear()
	blanks.clear()
	changes.clear()
	game_peak = 0
	peak = 0
	max_jobs = 0
	lag = 0
	delayed = 0
	withheld_waits = 0
	app.seed_math_random(4242)
	app.session.math_random = app.math_random
	_pointer(_point(action), 0, false)
	var s = app._game_swf
	var first := -1
	var opened := -1
	var samples := 0
	for j in 550:
		if not is_instance_valid(s) or app._game_swf != s or not s.is_visible_in_tree(): break
		if first < 0 and app.game._can_control(): first = j
		if opened < 0 and not _visible("loading_map"): opened = j
		if first >= 0:
			_sample(s, samples)
			samples += 1
			if samples >= 8 and samples < 8 + spent: Swf._pump_frame = Engine.get_process_frames()
		if opened >= 0:
			var t := j - opened
			if t == 0: _touch(0, true, Vector2.RIGHT)
			if t == 35: _touch(0, false)
			if action == "startBtn" and t in [45, 46, 145, 146]: _touch(1, t % 100 == 45)
			if action == "restartBtn" and t >= 240: break
		await _steps(1)
	# A 5 ms slice can finish only one job. With successful decodes and
	# at least one job per unspent pump, allow one FIFO turn to place a
	# sample and one to replace it. Simulation advances at most once per call.
	var bound := 2 * peak + spent
	print(action, " spent=", spent, " unlock/open=", first, "/", opened, " samples=", samples,
		" blanks=", blanks, " peak(shared/game)=", peak, "/", game_peak, " jobs/path=", max_jobs, " delayed=", delayed,
		" changes=", changes, " lag=", lag, "/", bound)
	_check(first == listen and opened == close, "loading schedule")
	_check(samples > bound and changes.get("board", 0) > 0 and changes.get("body", 0) > 0
		and changes.get("loop", 0) > 0, "visible motion through round")
	_check(blanks.is_empty(), "blank gameplay art")
	_check(max_jobs <= 1 and game_peak <= GAME_FIFO and peak <= GAME_FIFO + close, "obsolete urgent jobs")
	_check(lag <= bound, "art stalled")
	if spent: _check(withheld_waits > 0, "contention exercised")
	if action == "startBtn": await _steps(25)


func _sample(s, n: int) -> void:
	var bodies := {}
	var actors = s.get_meta("actors")
	for robot in actors._robots.values():
		var mc: Dictionary = actors._child(robot, "mc")
		if not robot.removed and mc.has("rel"): bodies[actors._path(robot, mc)] = true
	var board = s.get_meta("board")
	var pieces := {}
	for row in board._rows:
		for box in row:
			if box.has("path"):
				pieces[box.path] = true
				if box.get("breaking", false): pieces[box.path + "/@0"] = true
	for feature in board._features: pieces[board.art_path(feature)] = true
	var urgent := {}
	var game_jobs := 0
	for job in Swf._visible_jobs:
		urgent[job.key] = true
		if job.owner == s.get_instance_id(): game_jobs += 1
	game_peak = maxi(game_peak, game_jobs)
	peak = maxi(peak, Swf._visible_jobs.size())
	var counts := {}
	for rec in s._records:
		if not rec.node.is_visible_in_tree(): continue
		var kind := ""
		if pieces.has(rec.path): kind = "board"
		elif bodies.has(rec.path): kind = "body"
		elif "~loop" in rec.path: kind = "loop"
		elif rec.entry.has("text"): kind = "hud"
		else: continue
		if rec.has("live_text"):
			_check(rec.label.is_visible_in_tree() and rec.label.text == rec.live_text, "live HUD")
			continue
		if rec.art.is_empty(): continue
		counts[kind] = counts.get(kind, 0) + 1
		var state: Dictionary = history.get_or_add(rec.node.get_instance_id(),
			{"keys": {}, "texture": null, "file": "", "since": n, "wanted": "", "requests": {}})
		var want: int = rec.get("want_art", -1)
		var shown: int = rec.get("shown_art", -1)
		var texture = rec.sprite.texture if rec.has("sprite") and rec.sprite.is_visible_in_tree() else null
		if texture == null or shown < 0 or want < 0:
			if not blanks.has(kind): print("first blank ", n, " ", kind, " ", rec.path,
				" ", shown, "/", want, " texture=", texture != null)
			blanks[kind] = blanks.get(kind, 0) + 1
		if want >= 0:
			var key: String = Swf._fit_of(rec.art[want], s._px_of(rec)).key
			state.keys[key] = n
			if state.wanted != key:
				state.wanted = key
				state.requests[key] = n
		var jobs := 0
		for key in state.keys.keys():
			if urgent.has(key): jobs += 1
			else: state.keys.erase(key)
		max_jobs = maxi(max_jobs, jobs)
		# Check the actual fitted sample, including the old slot while
		# waiting. Reusing index zero or advancing only the logical frame
		# must not reset the age of a stationary texture.
		if shown < 0 or texture == null: continue
		var fit := Swf._fit_of(rec.art[shown], s._px_of(rec))
		_check(rec.sprite.transform.is_equal_approx(fit.transform), "shown transform")
		if texture == state.texture:
			_check(state.file == fit.key, "texture relabelled")
		elif state.file != fit.key:
			if state.texture != null: changes[kind] = changes.get(kind, 0) + 1
			state.file = fit.key
			state.since = state.requests.get(fit.key, n)
		state.texture = texture
		if shown == want:
			_check(fit.key == state.wanted, "wanted file")
			state.since = n
		else:
			delayed += 1
			if n >= 8 and n < 8 + spent: withheld_waits += 1
		lag = maxi(lag, n - state.since)
	_check(counts.get("board", 0) >= 5 and counts.get("hud", 0) > 0, "visible board and HUD")
	if n == 0:
		print("opening ", counts)
		_check(counts.get("board", 0) >= 5 and counts.get("body", 0) == 4
			and counts.get("loop", 0) > 0 and counts.get("hud", 0) >= 15, "opening records")
