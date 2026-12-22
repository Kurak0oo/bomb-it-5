extends SceneTree
## P1-DM1 live character replay. CharacterSelectUI.initData selects robot 0.
const Packs = preload("res://scripts/web_packs.gd")
const Swf = preload("res://scripts/ui/swf_screen.gd")
const Safe = preload("res://scripts/ui/safe_area.gd")
const ICON := "/root1/__mainMc/GameMc/@0/@0/robotIcon0"
const PHONE := Vector2i(844, 280) * 3
const SPENT := 15
# DM1 observed 15 waiting paths plus one opening job. Even if a single decode
# consumes the whole 5 ms slice, FIFO services 16 jobs in 16 unspent pumps.
const FIFO := 16
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		print("FAIL ", message)


func _run() -> void:
	Packs.test_root = OS.get_environment("PROJECTSTAR_PACKS")
	if not FileAccess.file_exists(Packs.test_root.path_join("character.pck")):
		print("FAIL set PROJECTSTAR_PACKS to the web packs directory")
		quit(1)
		return
	Safe.override = [0, 0, 0, 0]
	var view := SubViewport.new()
	view.size = PHONE
	root.add_child(view)
	var app = preload("res://scenes/main.tscn").instantiate()
	app.save_path = "/dev/null"
	app.seed_math_random(4242)
	app.session._rng.seed = 4242
	view.add_child(app)
	while Packs.active.busy: await process_frame
	for spent in [0, SPENT]:
		await app.show_character_select()
		var s = app.screen.get_child(0)
		s.set_process(false)
		var r: Dictionary = s._by_path_rec[ICON]
		check(r.get("shown_art", -1) == 0 and r.sprite.texture != null, "opening texture")
		await process_frame
		await _replay(s, r, spent)
		if spent: await _changes(s, r)
		s.free()
		check(Swf._visible_jobs.is_empty() and Swf._background_jobs.is_empty()
			and Swf._queued.is_empty(), "jobs after exit")
		# Reopen already mounted, with cold image keys for the contended replay.
		Swf._resized.clear()
		Swf._resized_order.clear()
		Swf._resized_bytes = 0
	check(Packs.missing.is_empty(), "missing art")
	view.free()
	await process_frame
	if failures == 0: print("PASS character sequence")
	quit(int(failures != 0))


func _replay(s, r: Dictionary, spent: int) -> void:
	var delta := 0.070 if spent else 1.0 / Swf.FPS
	var calls := 115 if spent else 290
	# Jobs are keyed by fitted image, not path. Count a shared file against
	# every path that uses it, even if a path has since become hidden.
	var paths := {}
	for rec in s._records:
		for art in rec.art: paths.get_or_add(art.file, {})[rec.path] = true
	var changes := 0
	var previous := 0
	var lag := 0
	var peak := 0
	var jobs := 0
	var opening: int = s.frames_since_created
	for j in calls:
		await process_frame
		if j < spent: Swf._pump_frame = Engine.get_process_frames()
		s._process(delta)
		var outstanding := {}
		for job in Swf._visible_jobs:
			for path in paths.get(job.file, {}):
				outstanding[path] = outstanding.get(path, 0) + 1
				jobs = maxi(jobs, outstanding[path])
		peak = maxi(peak, Swf._visible_jobs.size())
		var shown: int = r.get("shown_art", -1)
		var latest := Swf._latest(r.art_table.plain, s.index)
		lag = maxi(lag, latest - shown)
		check(shown >= previous and shown <= latest and r.sprite.texture != null, "moving texture")
		if shown != previous: changes += 1
		previous = shown
		if j == spent - 1: check(shown == 0, "decoded during spent budget")
	# A shown sample may be one FIFO turn old when committed and wait one
	# further turn for replacement. Include the initial blackout and round up.
	var bound := ceili((spent + 2 * FIFO) * delta * Swf.FPS)
	print("calls=", calls, " spent=", spent, " index/want/shown=", s.index, "/", r.want_art,
		"/", previous, " changes=", changes, " peak=", peak, " max_jobs_per_path=", jobs, " lag=", lag, "/", bound)
	check(s.frames_since_created - opening == floori(calls * delta * Swf.FPS + 1e-6), "timeline rate")
	check(changes >= (calls - spent) / FIFO, "shown pick stalled")
	check(lag <= bound, "lag exceeded FIFO bound")
	check(jobs <= 1 and peak <= FIFO, "obsolete urgent samples")


func _changes(s, r: Dictionary) -> void:
	Swf._pump_frame = Engine.get_process_frames()
	s._process(0.070)
	check(s._waiting.has(ICON), "expected pending icon")
	s.set_shown("robotIcon0", false)
	await process_frame
	check(not s._waiting.has(ICON) and not r.has("want_art"), "hidden request")
	s.set_shown("robotIcon0", true)
	await process_frame
	var px: float = s._px_of(r)
	s.fit(Vector2(PHONE) / 2)
	await process_frame
	for frame in [1, 2, 3]: # selectRobotIcon, onRollOverIcon, reselect
		s.set_frame("robotIcon0", frame)
		await process_frame
		var expected: int = Swf._latest(r.art_table.plain, s.index) if frame == 3 \
			else r.art_table.by_state[frame]
		check(r.want_art == expected, "state %d supersedes pending sample" % frame)
	for j in 200:
		await process_frame
		s._process(0.0)
		if not s._waiting.has(ICON): break
	check(r.shown_art == r.want_art and r.sprite.is_visible_in_tree()
		and not is_equal_approx(px, r.placed_px) and is_equal_approx(r.placed_px, s._px_of(r)), "refit recovery")

	# Preload a short stretch through the real queue. With the keys resident,
	# each SWF tick must show its own sample, even without another pump.
	var start: int = s.index
	for i in range(1, 7):
		s._ensure_state(r.art[Swf._latest(r.art_table.plain, start + i)])
	for j in 200:
		await process_frame
		s._process(0.0)
		if Swf._visible_jobs.is_empty(): break
	for i in range(1, 7):
		s._process(1.0 / Swf.FPS)
		check(s.index == start + i and r.shown_art == Swf._latest(r.art_table.plain, start + i),
			"resident sequence slowed down")
