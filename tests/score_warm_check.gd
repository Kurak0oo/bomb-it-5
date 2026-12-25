extends SceneTree
## A page is made ready while the one before it shows (`App._warm_next`; for the score, while
## the end cartoon holds its last image), so opening it on the web build does not freeze.
## - The cartoon says it is up once, and that it is still once, only when no later tick of
##   the ending changes its image.
## - What `SwfScreen.warm_opening` queues is what the page then shows: opened after it, the
##   page makes almost no image itself, on a desktop window and under the phone cover.
## - A gameplay screen that goes away takes its unmade images out of the queue.
## - Its nodes are built ahead too, exactly as opening builds them, and freed if unused.
## - What is ready stays ready while the live screen's own art fills the cache.
## - A screen makes its own later art in the order it shows, two seconds and half the cache
##   ahead, and never makes again a still it shows already.
## - A desktop build has no packs: nothing is staged or queued.

const Packs := preload("res://scripts/web_packs.gd")
const Safe := preload("res://scripts/ui/safe_area.gd")
const Cartoon := preload("res://scripts/ui/game_end_cartoon.gd")
const ART := "res://original/screens/score/manifest.json"
## Images only the controller asks for (the P1 head's look, a button's state).
const LEFT_TO_OPENING := 12

var Swf: GDScript
var checks := 0
var failures := 0
var made := 0


## The calls `GameEndCartoon` makes on the gameplay screen.
class Screen extends Node2D:
	func add_ui_child(_path: String) -> int: return 1
	func remove_ui_child(_path: String) -> void: pass
	func add_node(_entry: Dictionary) -> void: pass
	func remove_node(_path: String) -> void: pass
	func prefetch(_art: Dictionary) -> void: pass
	func set_node_art(_path: String, _art: Dictionary, _frame := 0) -> void: pass


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	Swf = load("res://scripts/ui/swf_screen.gd")
	_cartoon()
	var packs := Packs.new()
	root.add_child(packs)
	expect(not await packs.stage("score"), "no pack is staged without packs")
	if not FileAccess.file_exists(ART):
		print("SKIP: score warm checks need the local score pack")
		quit(0 if failures == 0 else 1)
		return
	var live := _live()
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	expect(Swf._background_jobs.is_empty(), "nothing is queued without packs")
	live.free()
	Packs.test_root = "res://original"
	Packs.mounted["score"] = true
	expect(await packs.stage("score"), "a mounted pack is ready")
	Swf.image_probe = func(kind: String, file: String) -> void:
		if kind == "decode" and file.contains("/score/"): made += 1
	await _opens_ready(Vector2(1280, 720), false)
	await _opens_ready(Vector2(844, 390), true)
	await _builds_ahead()
	await _stays_ready()
	_keeps_just_ahead()
	await _leaves_nothing()
	Swf.image_probe = Callable()
	Packs.mounted.erase("score")
	Packs.test_root = ""
	Safe.override = null
	packs.queue_free()
	await process_frame
	print("%s: %d score warm checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)


func _cartoon() -> void:
	var screen := Screen.new()
	var cartoon := Cartoon.new(screen, "/ui/@0")
	# A clip whose image last changes at clip frame 60.
	var frames := {}
	for frame in range(1, 101): frames[str(frame)] = {"file": "%d.png" % mini(frame, 60)}
	cartoon._art = {"loseCartoon": {"total_frames": 100, "frames": frames}}
	var ups := [0]
	var stills := []
	var tick := [0]
	cartoon.started.connect(func() -> void: ups[0] += 1)
	cartoon.still.connect(func() -> void: stills.append(tick[0]))
	var last := 0
	for elapsed in range(1, 105):
		if mini(Cartoon.frame_at(elapsed, 100), 60) != mini(Cartoon.frame_at(elapsed - 1, 100), 60): last = elapsed
	for elapsed in 105:
		tick[0] = elapsed
		cartoon.update({"round_stage": &"ending", "ending_progress": elapsed / 105.0})
	cartoon.update({"round_stage": &"settled"})
	expect(ups[0] == 1, "the cartoon is up once")
	expect(stills == [last], "the cartoon is still once, from its last image: %s, not %d" % [stills, last])
	screen.free()


func _opens_ready(size: Vector2, covered: bool) -> void:
	root.size = Vector2i(size)
	Safe.override = [40.0, 0.0, 40.0, 20.0] if covered else null
	Swf._resized.clear()
	Swf._resized_bytes = 0
	var live := _live()
	live.fit(size)
	await _idle()
	made = 0
	Swf.warm_opening(&"score", live, size, covered)
	await _idle()
	var warmed := made
	made = 0
	var page: Node2D = Swf.create(&"score")
	page.cover = covered
	root.add_child(page)
	page.fit(size)
	page.present_opening()
	print("score %s cover %s: %d images ready, %d made on opening" % [size, covered, warmed, made])
	expect(warmed > 50, "the first images are made ahead: %d" % warmed)
	expect(made <= LEFT_TO_OPENING, "the page opens on them: %d made" % made)
	page.free()
	live.free()


## A screen that shows now, with its clock held: only its image queue runs.
func _live() -> Node2D:
	var live: Node2D = Swf.create(&"menu")
	live.advance_gate = func() -> bool: return true
	root.add_child(live)
	return live


func _builds_ahead() -> void:
	Safe.override = null
	var plain: Node2D = Swf.create(&"score")
	var want := _records_of(plain)
	plain.free()
	var orphans := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	var live := _live()
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	for frame in 2000:
		await process_frame
		if Swf._ahead_screen == &"": break
	var ahead: Node2D = Swf._ahead
	expect(ahead != null and ahead._built == ahead.layout.nodes.size(), "the page is built ahead")
	var page: Node2D = Swf.create(&"score")
	expect(page == ahead and Swf._ahead == null, "opening takes the page built ahead")
	expect(_records_of(page) == want, "built ahead it is the page opening builds")
	page.free()
	# Half built, then another page opens.
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	while Swf._ahead == null or Swf._ahead._built < 100: Swf._build_ahead(Time.get_ticks_usec() + 500)
	ahead = Swf._ahead
	expect(ahead._built > 0 and ahead._built < ahead.layout.nodes.size(), "a page is built in parts")
	page = Swf.create(&"menu")
	expect(page.screen_name == &"menu" and not is_instance_valid(ahead), "another page drops it")
	page.free()
	# Half built, then opened: the rest is built at once.
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	while Swf._ahead == null or Swf._ahead._built < 100: Swf._build_ahead(Time.get_ticks_usec() + 500)
	page = Swf.create(&"score")
	expect(_records_of(page) == want, "a page opened half built is whole")
	page.free()
	live.free()
	await process_frame
	expect(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) <= orphans, "no node is left over")


static func _records_of(page: Node2D) -> String:
	var all := []
	for rec: Dictionary in page._records:
		all.append([rec.path, rec.static, rec.visible, rec.frame, rec.offset, rec.track_index, rec.track, rec.art,
			rec.shown, rec.node.transform, rec.node.visible, rec.node.modulate, rec.node.get_index(), rec.hit != null])
	return var_to_str(all)


func _stays_ready() -> void:
	Swf._resized.clear()
	Swf._resized_order.clear()
	Swf._resized_bytes = 0
	var live := _live()
	await _idle()
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	await _idle()
	var ready: Array = Swf._next_page.keys()
	expect(ready.size() > 50, "the page's images are held: %d" % ready.size())
	for i in 40: Swf._cache_put("fill-%d" % i, Image.create_empty(1024, 512, false, Image.FORMAT_RGBA8))
	expect(ready.all(func(key) -> bool: return Swf._resized.has(key)), "80 MB of other art leaves them")
	expect(Swf._resized.has("fill-39") and Swf._resized_bytes <= Swf.WEB_ART_BUDGET, "and still turns over")
	live.free()
	expect(Swf._next_page.is_empty(), "a screen that goes away lets them go")


func _keeps_just_ahead() -> void:
	Swf._resized.clear()
	Swf._resized_order.clear()
	Swf._resized_bytes = 0
	var page: Node2D = Swf.create(&"score")
	page.advance_gate = func() -> bool: return true
	root.add_child(page)
	page.fit(Vector2(1280, 720))
	page.present_opening()
	page._plan_fill()
	var fill: Dictionary = Swf._fills[-1]
	expect(fill.owner == page.get_instance_id() and Swf._fills.size() == 1, "one plan for the live page")
	var pieces: Dictionary = Swf._manifest_of(&"score").pieces
	var showing := pieces.keys().filter(func(path) -> bool: return page._by_path_rec[path].entry.effective_visible)
	expect(showing.size() > 50 and showing.all(func(path) -> bool: return fill.rows[0].has(pieces[path])),
		"stills that show are planned for the start, not for when they were rendered")
	var bytes := 0
	var largest := 0
	for step in 5000:
		var job: Dictionary = Swf._take_fill()
		if job.is_empty(): break
		var size := int(job.fit.w) * int(job.fit.h) * 4
		largest = maxi(largest, size)
		bytes += size
	expect(bytes > 0 and fill.bytes <= Swf.WEB_ART_BUDGET / 2 + largest, "it stops half a cache ahead: %d" % fill.bytes)
	expect(fill.at <= page.index + Swf.WEB_FILL_AHEAD + 1, "or two seconds ahead: %d" % fill.at)
	var reached: int = fill.at
	page.index = reached + 20
	expect(not Swf._take_fill().is_empty(), "and goes on as the animation does")
	# The cache drops everything: what shows is not made again.
	page.index = 0
	Swf._visible_jobs.clear()
	Swf._queued.clear()
	Swf._resized.clear()
	Swf._resized_order.clear()
	Swf._resized_bytes = 0
	page._apply(0)
	expect(Swf._visible_jobs.is_empty(), "stills on screen are not made again: %d" % Swf._visible_jobs.size())
	page.free()
	expect(Swf._fills.is_empty(), "a screen that goes away takes its plan")


func _leaves_nothing() -> void:
	Safe.override = null
	Swf._resized.clear()
	Swf._resized_bytes = 0
	var live := _live()
	await _idle()
	Swf.warm_opening(&"score", live, Vector2(1280, 720), false)
	expect(not Swf._background_jobs.is_empty(), "images are queued")
	live.free()
	expect(Swf._background_jobs.is_empty(), "a screen that goes away takes its queue")


func _idle() -> void:
	for frame in 2000:
		await process_frame
		if Swf._background_jobs.is_empty() and Swf._visible_jobs.is_empty(): return
	expect(false, "the image queue never emptied")


func expect(ok: bool, message: String) -> void:
	checks += 1
	if ok: return
	failures += 1
	printerr("FAIL: ", message)
