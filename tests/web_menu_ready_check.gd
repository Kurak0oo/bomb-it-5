extends SceneTree

const Packs = preload("res://scripts/web_packs.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
const ROBOT := "/root1/__mainMc/GameMc/@0/@0/mm"

var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		print("FAIL ", message)


func run() -> void:
	Packs.test_root = OS.get_environment("WEB_PACK_ROOT")
	if Packs.test_root.is_empty():
		Packs.test_root = "/Users/eiji/Github/projectstar/.artifacts/web/packs"
	var packs := Packs.new()
	root.add_child(packs)
	if not await packs.prepare(["menu"]):
		print("FAIL missing packs ", Packs.missing)
		quit(1)
		return
	var menu = Screen.create(&"menu")
	menu.cover = true
	root.add_child(menu)
	menu.set_process(false)
	menu.fit(Vector2(960, 540))
	await process_frame
	var robot: Dictionary = menu._by_path_rec[ROBOT]
	var missing := 0
	for rec in menu._records:
		if rec.node.is_visible_in_tree() and rec.get("want_art", -1) >= 0:
			if rec.get("shown_art", -1) != rec.want_art: missing += 1
	check(missing == 0, "opening missing %d visible textures" % missing)
	check(robot.has("sprite") and robot.sprite.is_visible_in_tree() and robot.sprite.texture != null,
		"opening robot")
	var first: int = robot.get("shown_art", -1)
	# Simulate a shared web budget already spent by another screen, then let it drain.
	Screen._pump_frame = Engine.get_process_frames()
	for tick in 15: menu._process(1.0 / Screen.FPS)
	var backlog := Screen._visible_jobs.size()
	check(backlog <= menu._waiting.size(), "stale visible jobs %d vs %d" % [backlog, menu._waiting.size()])
	var old_px: float = robot.get("placed_px", -1.0)
	menu.fit(Vector2(854, 390))
	var changes := 0
	var previous := first
	for tick in 90:
		await process_frame
		menu._process(1.0 / Screen.FPS)
		var shown: int = robot.get("shown_art", -1)
		if shown >= 0 and shown != previous:
			changes += 1
			previous = shown
	check(changes >= 2 and menu.frames_since_created > 15, "animation stalled")
	check(not is_equal_approx(old_px, menu._px_of(robot))
		and is_equal_approx(robot.get("placed_px", -1.0), menu._px_of(robot)), "robot refit")
	print("robot first=", first, " backlog=", backlog, " changes=", changes)
	menu.free()
	check(Screen._visible_jobs.is_empty() and Screen._background_jobs.is_empty()
		and Screen._queued.is_empty(), "jobs after exit")
	packs.free()
	if failures == 0: print("PASS web menu ready")
	quit(0 if failures == 0 else 1)
