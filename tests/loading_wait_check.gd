extends SceneTree
## The map-loading screen stays up until the round's opening art is made (`LoadingMapUI.map_time`,
## `SwfScreen.opening_progress`).
## - Art ready in time: the map keeps its recorded clock, frame for frame.
## - Art late: the map stops on the frame before the robots, then goes on frame by frame, so
##   the robots, the controls and the round's start keep their recorded distances.
## - It never waits longer than MAX_WAIT.
## - The bar shows the smaller of the map and the art, and never goes back.
## - Only the round's own pinned opening art counts, and art that cannot be made does not hold it.

const LoadingMapUI := preload("res://scripts/ui/loading_map_ui.gd")
const Packs := preload("res://scripts/web_packs.gd")
const ROBOTS := 56
const CLOSED := 60

var checks := 0
var failures := 0


class Page extends Node2D:
	signal mouse_event(name, kind)
	signal hit_event(name, kind)
	func get_frame(_name: String) -> int: return 1


## The screen's controller without its clips; `asked` is what the bar was sent to.
class Loading extends LoadingMapUI:
	var asked := []
	func init() -> void: pass
	func initListener() -> void: pass
	func initData() -> void: pass
	func progress(share: float) -> void: asked.append(share)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_clock()
	_bar()
	await _art()
	print("%s: %d loading wait checks" % ["FAIL" if failures else "PASS", checks])
	quit(1 if failures else 0)


func expect(ok: bool, what: String) -> void:
	checks += 1
	if ok: return
	failures += 1
	print("FAIL: ", what)


func _loading() -> Loading:
	var page := Page.new()
	root.add_child(page)
	return Loading.new(page, root)


func _clock() -> void:
	var ready := _loading()
	expect(range(1, CLOSED + 1).all(func(f: int) -> bool: return ready.map_time(f, ROBOTS, 1.0) == f),
		"ready art leaves the recorded clock alone")
	var early := _loading()
	expect(range(1, CLOSED + 1).all(func(f: int) -> bool: return early.map_time(f, ROBOTS, 1.0 if f >= ROBOTS else 0.5) == f),
		"art made just in time does too")

	var late := _loading()
	var times := []
	for f in range(1, 140): times.append(late.map_time(f, ROBOTS, 1.0 if f > 100 else 0.5))
	expect(times.slice(0, ROBOTS - 1) == range(1, ROBOTS), "the rows before the robots do not wait")
	expect(times.slice(ROBOTS - 1, 100).all(func(t: int) -> bool: return t == ROBOTS - 1), "late art stops the map before the robots")
	expect(times.slice(100) == range(ROBOTS, ROBOTS + 39), "then it goes on frame by frame: %s" % [times.slice(98, 104)])

	var never := _loading()
	var closed := -1
	for f in range(1, 1000):
		if closed < 0 and never.map_time(f, ROBOTS, 0.5) >= CLOSED: closed = f
	expect(closed == CLOSED + LoadingMapUI.MAX_WAIT, "art that never comes holds it MAX_WAIT at most: %d" % closed)


func _bar() -> void:
	var loading := _loading()
	loading.map_time(1, ROBOTS, 0.2)
	for row in 5: loading.map_progress(row / 10.0)
	expect(loading.asked == [0.0, 0.1, 0.2], "the bar stops at the art made: %s" % [loading.asked])
	loading.map_time(2, ROBOTS, 0.3)
	loading.map_time(3, ROBOTS, 0.1)
	loading.map_time(4, ROBOTS, 1.0)
	expect(loading.asked == [0.0, 0.1, 0.2, 0.3, 0.4], "then follows it up to the map, never back: %s" % [loading.asked])


func _art() -> void:
	var Swf: GDScript = load("res://scripts/ui/swf_screen.gd")
	Swf.frame_locked = false
	Packs.test_root = "user://loading-wait"  # the packed builds' route: art is made on this thread
	var swf: Node2D = Swf.create(&"game")
	swf.advance_gate = func() -> bool: return true
	root.add_child(swf)
	swf.fit(Vector2(1280, 720))
	expect(swf.opening_progress() == 1.0, "a round that asked for nothing is ready")
	# (any picture in the project stands in for the round's art)
	var file := "res://docs/evidence/reference-2026-10-19/ai/ai-bomb-evade-v3-02/after-ai-window.png"
	var art := func(from: String, x: int) -> Dictionary:
		return {"file": "../../../" + from.trim_prefix("res://"), "pixel_origin": [x, 0], "pixel_size": [64, 64], "scale": 3.0}
	swf.prefetch_arts([art.call(file, 0)], true, true)
	expect(swf.opening_progress() == 1.0, "art asked for before the round owns the pins does not count")
	swf.take_pin_ownership()
	swf._pump_prefetch()
	expect(swf.opening_progress() == 1.0 and Swf._opening_unkeyed == 0, "nor once it does")
	swf.prefetch_arts([art.call(file, 1), art.call(file, 2), art.call("res://missing.png", 0)], true, true)
	swf.prefetch_arts([art.call(file, 3)], true, false)
	expect(swf.opening_progress() == 0.0, "nothing is made yet: %.2f" % swf.opening_progress())
	swf._pump_prefetch()
	expect(is_equal_approx(swf.opening_progress(), 1.0 / 3), "art that is not there does not hold the round: %.2f" % swf.opening_progress())
	swf.set_process(false)
	for made in 2:
		var job: Dictionary = Swf._take_job(false)
		while not Swf._opening.has(job.key): job = Swf._take_job(false)
		Swf._make(job.file, job.fit.w, job.fit.h, job.fit.pads, job.key, job.owner)
		expect(is_equal_approx(swf.opening_progress(), (made + 2) / 3.0), "%d made: %.2f" % [made + 1, swf.opening_progress()])
	expect(not Swf._background_jobs.is_empty(), "the rest of the round's art is still to come")
	swf.prefetch_arts([art.call(file, 5)], true, true)
	swf.take_pin_ownership()
	swf._pump_prefetch()
	expect(swf.opening_progress() == 1.0 and Swf._opening_unkeyed == 0, "art queued for the last round does not count in the next")
	swf.prefetch_arts([art.call(file, 4)], true, true)
	expect(swf.opening_progress() == 0.0, "the next round starts over")
	var other: Node2D = Swf.create(&"game")
	other.prefetch_arts([art.call(file, 6)], true, true)
	expect(Swf._opening_total == 1, "nor does another screen's")
	other.free()
	swf.free()
	expect(Swf._opening_total == 0 and Swf._opening.is_empty(), "a round that goes away takes its count")
	Packs.missing.clear()
	await process_frame
