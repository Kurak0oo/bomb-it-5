extends SceneTree
## The dev playground's Capture plugin (tools/playground/capture_panel.gd): a screenshot is the
## 700×510 stage alone; a recording saves N consecutive frames; the rolling buffer is the last
## S seconds up to the furthest frame, and its frames, rebuilt by the history, are the pixels
## the live play showed. Needs a renderer: under --headless it prints SKIP (run it windowed).
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const SEED := 4242

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	var capture = pg.get_node_or_null("Capture")
	_expect(capture != null, "the Capture plugin is loaded")
	if capture == null:
		_finish()
		return
	await pg.start_free(SEED)
	pg.set_playing(false)
	pg.start_round(2, String(StageSets.available_sets()[0]), "kill")
	await pg.step(60)
	if await capture.grab_stage() == null:
		print("SKIP: playground capture checks need a renderer (run without --headless)")
		quit(0)
		return
	var dir := OS.get_temp_dir().path_join("bomb-it-capture-check-%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(dir)

	# Screenshot: a 700×510 PNG of the stage.
	var shot := dir.path_join("shot.png")
	_expect(await capture.screenshot(shot) == OK, "Screenshot saves")
	var image := Image.load_from_file(shot)
	_expect(image != null and image.get_size() == Vector2i(700, 510), "the screenshot is the 700×510 stage")

	# Live frames, kept to compare with the buffer's rebuilt ones.
	var live: Dictionary = {}
	var first := int(pg.runner.frame)
	for index in 40:
		if index > 0:
			await pg.step(1)
		live[int(pg.runner.frame)] = await capture.grab_stage()
	var last := int(pg.runner.frame)

	# Record: N frames from the frame shown, stepping between them.
	var record_dir := dir.path_join("record")
	var saved: int = await capture.record(record_dir, 5)
	_expect(saved == 5, "Record saves 5 frames (%d)" % saved)
	_expect(FileAccess.file_exists(record_dir.path_join("frame_00004.png")), "the frames are numbered")
	_expect(int(pg.runner.frame) == last + 4, "recording steps one frame between saves (%d)" % int(pg.runner.frame))
	var made: PackedStringArray = capture.encode(record_dir)
	print("encoded: %s" % ", ".join(made))

	# Rolling buffer: 1 s up to the furthest frame, rebuilt by the history, equals the live pixels.
	capture.seconds_spin.value = 1
	var span: Vector2i = capture.buffer_range()
	_expect(span.y == int(pg.head_frame) and span.x == span.y - 35, "the buffer is the last second (%s)" % span)
	var back := int(pg.runner.frame)
	var buffer_dir := dir.path_join("buffer")
	saved = await capture.save_buffer(buffer_dir)
	_expect(saved == 36, "Save buffer writes the buffer's 36 frames (%d)" % saved)
	_expect(int(pg.runner.frame) == back, "saving the buffer comes back to the frame shown")
	var compared := 0
	var different: Array = []
	for frame in live:
		if frame < span.x or frame > span.y:
			continue
		var rebuilt := Image.load_from_file(buffer_dir.path_join("frame_%05d.png" % (frame - span.x)))
		var expected: Image = live[frame]
		compared += 1
		if rebuilt == null or rebuilt.get_data() != expected.get_data():
			different.append(frame)
	_expect(compared > 10, "live frames fall inside the buffer (%d, live %d..%d)" % [compared, first, last])
	_expect(different.is_empty(), "the buffer's rebuilt frames equal the live pixels (different: %s)" % [different])
	_finish()


func _expect(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: " + what)


func _finish() -> void:
	if failures == 0:
		print("PASS: %d playground capture checks" % checks)
	quit(1 if failures > 0 else 0)
