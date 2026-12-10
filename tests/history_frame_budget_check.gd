extends SceneTree
## HC1: the playground history's per-keyframe frame budget on the real game screen.
##
## Plays the same round as tests/history_memory_check.gd (free play from the title, Start
## round robot 0 / cinema / arcade, the human idles, the AIs play) at --fixed-fps 35, and
## for every keyframe frame prints the window frame's whole time and the history's added
## time, split into node property reads, signal lists, object/static freeze, relink and
## other. It also counts the nodes and properties read and how many of those values differ
## from the previous keyframe.
##
## "added" is history.last_frame_msec's quantity (capture + deferred assembly, timed inside
## tools/playground/history.gd); "window frame" is the whole window frame's wall time at
## 35 fps, measured start-to-start, so the budget is 28.6 ms. This check fails when a
## keyframe frame's window frame exceeds 28.6 ms, or when the round did not take 30
## keyframes.
##
## The split is measured by ProbeHistory/ProbeImage below: the real History with its capture
## calling StateImage with per-phase Time.get_ticks_usec wrappers. They subclass the
## production scripts, so the data, worker, assembly and restore are the production ones.
##
## Without the ignored local art pack the real game screen cannot be built: the check prints
## SKIP and exits 0.
##
## Run:
##   HOME=$PWD/.scratch/godot-home godot --headless --path . --fixed-fps 35 \
##     --script res://tests/history_frame_budget_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const PACK := "res://original/screens/game/manifest.json"
const SEED := 4242
const FRAMES := 1050
const INTERVAL := 35
const KEYFRAMES := 30
const WINDOW_BUDGET_MS := 28.6

var failures := 0
var checks := 0
var pg = null

# One record per keyframe frame: {frame, window_ms, added_ms, reads, signals, freeze,
# relink, other, nodes, read_values, changed}.
var records: Array = []
var _last_us := 0
var _key_count := 0
var _recording := false


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not FileAccess.file_exists(PACK):
		print("SKIP: history frame budget check needs the local art pack")
		quit(0)
		return
	pg = PLAYGROUND.instantiate()
	# Connect before the playground is added: it connects its own frame-start callback in
	# _ready, and this check must see the frame clock before that callback runs the capture.
	process_frame.connect(_on_frame)
	_last_us = Time.get_ticks_usec()
	root.add_child(pg)
	await process_frame
	await process_frame
	# Swap in the instrumented History before the session records anything. It is the base
	# History with capture() calling the phase-counting image; every other call is inherited.
	pg.history = ProbeHistory.new()
	await pg.start_free(SEED)
	pg.set_playing(false)
	await pg.step(30)
	# The round starts through the same queued change the side bar uses; the first played
	# frame applies it and begins the measured window.
	pg.start_round(0, "cinema", "arcade")
	var round_from := int(pg.runner.frame)
	var before_keys: int = pg.history.keyframes.size()

	_last_us = Time.get_ticks_usec()
	_key_count = before_keys
	_recording = true
	# Play at 1x: the playground advances one game frame per window frame.
	pg.set_playing(true)
	while int(pg.runner.frame) - round_from < FRAMES:
		await process_frame
	pg.set_playing(false)
	_recording = false
	process_frame.disconnect(_on_frame)
	pg.history.finish_pending()

	# The previous keyframe's fields, decoded by the image itself (same tokens digest/diff
	# use), give "changed since previous keyframe" without touching the timed work.
	var frames: Array = records.map(func(record): return int(record.frame))
	frames.sort()
	for i in range(1, frames.size()):
		var previous = pg.history.keyframes[frames[i - 1]].image
		var current = pg.history.keyframes[frames[i]].image
		var changed := _changed_fields(previous, current)
		for record in records:
			if int(record.frame) == int(frames[i]):
				record.changed = int(changed.get("fields", 0))
				record.changed_props = int(changed.get("props", 0))
				record.changed_vars = int(changed.get("vars", 0))
				record.signal_changes = int(changed.get("signals", 0))
				record.clean_records = int(changed.get("clean", 0))
				record.total_records = int(changed.get("records", 0))
				break

	# Worst window and worst added are reported separately. The split belongs to the frame
	# with the worst *added* time, so the five categories add up to that number.
	var worst_window := 0.0
	var worst_added := 0.0
	var worst_added_record := {}
	var total_reads := 0
	var total_changed := 0
	for record in records:
		worst_window = maxf(worst_window, float(record.window_ms))
		if float(record.added_ms) > worst_added:
			worst_added = float(record.added_ms)
			worst_added_record = record
		total_reads += int(record.read_values)
		total_changed += int(record.changed)

	for record in records:
		print("KEYFRAME %d: window %.1f ms, added +%.1f ms (reads %.1f, signals %.1f, freeze %.1f, relink %.1f, other %.1f), nodes %d, properties read %d, changed %d"
			% [int(record.frame), float(record.window_ms), float(record.added_ms),
				float(record.reads), float(record.signals), float(record.freeze),
				float(record.relink), float(record.other), int(record.nodes),
				int(record.read_values), int(record.changed)])

	if OS.get_environment("HC1_PROFILE") != "":
		for record in records:
			print("PHASE %d: join %.1f, worker %.1f, main_during_worker %.1f, freeze_total %.1f, freeze_fields %.1f, freeze_objects %.1f, freeze_statics %.1f, changed_props %d, changed_vars %d, signal_changes %d, clean_records %d of %d"
				% [int(record.frame), float(record.get("join", 0.0)), float(record.get("worker", 0.0)),
					float(record.get("main_during_worker", 0.0)), float(record.get("freeze_total", 0.0)),
					float(record.get("freeze_fields", 0.0)), float(record.get("freeze_objects", 0.0)),
					float(record.get("freeze_statics", 0.0)),
					int(record.get("changed_props", 0)), int(record.get("changed_vars", 0)),
					int(record.get("signal_changes", 0)), int(record.get("clean_records", 0)),
					int(record.get("total_records", 0))])

	var split: Dictionary = {"reads": 0.0, "signals": 0.0, "freeze": 0.0, "relink": 0.0, "other": 0.0}
	if not worst_added_record.is_empty():
		split = {
			"reads": float(worst_added_record.reads),
			"signals": float(worst_added_record.signals),
			"freeze": float(worst_added_record.freeze),
			"relink": float(worst_added_record.relink),
			"other": float(worst_added_record.other),
		}
	print("BUDGET: %d keyframes, window worst %.1f ms, added worst +%.1f ms (reads %.1f, signals %.1f, freeze %.1f, relink %.1f, other %.1f), properties read %d, changed since previous keyframe %d"
		% [records.size(), worst_window, worst_added, float(split.reads), float(split.signals),
			float(split.freeze), float(split.relink), float(split.other), total_reads, total_changed])

	_expect(records.size() == KEYFRAMES,
		"the round took %d keyframes (got %d)" % [KEYFRAMES, records.size()])
	for record in records:
		var window_ms := float(record.window_ms)
		_expect(window_ms <= WINDOW_BUDGET_MS,
			"keyframe %d window frame %.1f ms (budget %.1f ms, added +%.1f ms)"
				% [int(record.frame), window_ms, WINDOW_BUDGET_MS, float(record.added_ms)])

	if failures == 0:
		print("PASS: %d history frame budget checks" % checks)
	else:
		printerr("FAIL: %d of %d history frame budget checks" % [failures, checks])
	quit(0 if failures == 0 else 1)


## Runs before the playground's own _on_frame_start. At this point history.frame_msec still
## holds the previous frame's capture + advance, and the elapsed time is that same frame's
## whole time: the frame in which the capture ran. A keyframe that appeared since the last
## tick was captured in that frame, so it is recorded here with its own window total.
func _on_frame() -> void:
	var now := Time.get_ticks_usec()
	var window_ms := (now - _last_us) / 1000.0
	_last_us = now
	if not _recording or pg == null or not is_instance_valid(pg) or pg.history == null or pg.runner == null:
		return
	var added_ms := float(pg.history.frame_msec)
	var key_count: int = pg.history.keyframes.size()
	if key_count <= _key_count:
		return
	_key_count = key_count
	var keyframe := int(pg.history._last_frame)
	var image = pg.history.keyframes[keyframe].image
	var probe: Dictionary = image.probe()
	var reads := float(probe.get("reads", 0.0))
	var signals := float(probe.get("signals", 0.0))
	var freeze := float(probe.get("freeze", 0.0))
	var relink := float(probe.get("relink", 0.0))
	# freeze counts the main-thread freeze calls including relink; show it net so the five
	# printed categories add up to "added" (rounding aside).
	var freeze_net := maxf(0.0, freeze - relink)
	records.append({
		"frame": keyframe,
		"window_ms": window_ms,
		"added_ms": added_ms,
		"reads": reads,
		"signals": signals,
		"freeze": freeze_net,
		"relink": relink,
		"other": added_ms - reads - signals - freeze_net - relink,
		"nodes": int(probe.get("nodes", 0)),
		"read_values": int(probe.get("read_values", 0)),
		"join": float(probe.get("join", 0.0)),
		"freeze_total": float(probe.get("freeze", 0.0)),
		"freeze_fields": float(probe.get("freeze_fields", 0.0)),
		"freeze_statics": float(probe.get("freeze_statics", 0.0)),
		"freeze_objects": float(probe.get("freeze_objects", 0.0)),
		"worker": float(probe.get("worker", 0.0)),
		"main_during_worker": float(probe.get("main_during_worker", 0.0)),
		"changed": 0,
	})


## Fields of `current` (props, vars, params) whose decoded value differs from `previous`; a
## record or field new in `current` counts every one of its fields. Signals are not
## properties and are left out.
func _changed_fields(previous, current) -> Dictionary:
	var before: Dictionary = previous._build_view()
	var after: Dictionary = current._build_view()
	var changed := 0
	var props := 0
	var vars := 0
	var signals := 0
	var clean := 0
	for key in after.order:
		var record: Dictionary = after.records[key]
		var old: Dictionary = before.records.get(key, {})
		var old_fields: Dictionary = old.get("fields", {})
		var record_changed := 0
		for field in record.fields:
			if String(field) == "signals":
				if old_fields.get("signals", "") != record.fields["signals"]:
					signals += 1
				continue
			if not old_fields.has(field) or old_fields[field] != record.fields[field]:
				changed += 1
				record_changed += 1
				if String(field).begins_with("prop:"):
					props += 1
				else:
					vars += 1
		if record_changed == 0:
			clean += 1
	return {"fields": changed, "props": props, "vars": vars, "signals": signals,
		"clean": clean, "records": after.order.size()}


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: " + label)


## StateImage with no behaviour change: the base class's capture, worker, assembly and
## restore, with per-phase wall-clock counters around the calls the deferred capture makes
## on the main thread. `t_relink_us` is a subset of `t_freeze_us`; the worker's own copy
## time is counted through the main thread's join wait in `t_freeze_us`, because that is
## what the window frame pays for it.
class ProbeImage extends "res://tools/history/state_image.gd":
	var t_reads_us := 0
	var t_signals_us := 0
	var t_freeze_us := 0
	var t_join_us := 0
	var t_freeze_fields_us := 0
	var t_freeze_statics_us := 0
	var t_freeze_objects_us := 0
	var t_relink_us := 0
	var worker_us := 0
	var main_during_worker_us := 0
	var _worker_started_us := 0
	var _after_join := false
	var reads := 0
	var _relink_depth := 0

	## Same body as StateImage.begin_deferred, but new() is this class, so every virtual
	## call lands here.
	static func begin_deferred(roots: Array[Node], config: Dictionary) -> StateImage:
		var image = new()
		image._begin_deferred_capture(config)
		for i in roots.size():
			var node := roots[i]
			if not is_instance_valid(node):
				continue
			image._snapshot_node(node, null, 0, not node.is_inside_tree(), i, "")
		image._freeze_deferred()
		return image

	func _snapshot_vars(object: Object, script_path: String) -> Array:
		var t0 := Time.get_ticks_usec()
		var result = super._snapshot_vars(object, script_path)
		t_reads_us += Time.get_ticks_usec() - t0
		reads += (result[1] as Array).size()
		return result

	func _snapshot_node_props(node: Node, script_path: String, is_root: bool) -> Array:
		var t0 := Time.get_ticks_usec()
		var result = super._snapshot_node_props(node, script_path, is_root)
		t_reads_us += Time.get_ticks_usec() - t0
		reads += (result[1] as Array).size()
		return result

	func _snapshot_object_props(object: Object, script_path: String) -> Array:
		var t0 := Time.get_ticks_usec()
		var result = super._snapshot_object_props(object, script_path)
		t_reads_us += Time.get_ticks_usec() - t0
		reads += (result[1] as Array).size()
		return result

	func _snapshot_shader(material: ShaderMaterial) -> Array:
		var t0 := Time.get_ticks_usec()
		var result = super._snapshot_shader(material)
		t_reads_us += Time.get_ticks_usec() - t0
		reads += (result[1] as Array).size()
		return result

	func _snapshot_signals(object: Object) -> Array:
		var t0 := Time.get_ticks_usec()
		var result = super._snapshot_signals(object)
		t_signals_us += Time.get_ticks_usec() - t0
		return result

	## The base starts a base-class worker; start this class instead so its run time can be
	## read after the join (a probe-only difference: the same fields, the same jobs).
	func _deferred_start_worker() -> void:
		if _freeze_jobs.is_empty():
			_freeze_thread = null
			return
		var worker = new()
		worker._config = _config
		worker._freeze_jobs = _freeze_jobs
		worker._freeze_results = []
		worker._new_refs = []
		worker._ref_base = 0
		worker._ref_id_index = {}
		worker._ref_step = LayerStore.new()
		worker._freeze_buckets = {}
		worker._freeze_objects = []
		_freeze_worker = worker
		_freeze_thread = Thread.new()
		_freeze_thread.start(Callable(worker, "_freeze_run_jobs"))
		_worker_started_us = Time.get_ticks_usec()

	func _freeze_run_jobs() -> void:
		var t0 := Time.get_ticks_usec()
		super._freeze_run_jobs()
		worker_us = Time.get_ticks_usec() - t0

	func _deferred_join_worker() -> void:
		var worker = _freeze_worker
		if _worker_started_us > 0:
			main_during_worker_us = Time.get_ticks_usec() - _worker_started_us
		var t0 := Time.get_ticks_usec()
		super._deferred_join_worker()
		var elapsed := Time.get_ticks_usec() - t0
		t_freeze_us += elapsed
		t_join_us += elapsed
		_after_join = true
		if worker != null:
			worker_us = int(worker.worker_us)

	func _deferred_freeze_fields(index: int, section: int, schema: Array, values: Array, keepable: bool) -> void:
		var t0 := Time.get_ticks_usec()
		super._deferred_freeze_fields(index, section, schema, values, keepable)
		var elapsed := Time.get_ticks_usec() - t0
		t_freeze_us += elapsed
		t_freeze_fields_us += elapsed
		if _after_join:
			t_freeze_objects_us += elapsed

	func _deferred_freeze_statics(first: int) -> void:
		var t0 := Time.get_ticks_usec()
		super._deferred_freeze_statics(first)
		var elapsed := Time.get_ticks_usec() - t0
		t_freeze_us += elapsed
		t_freeze_statics_us += elapsed

	func _freeze_relink(source: Variant, copy: Variant, keep, path: String) -> void:
		if _relink_depth > 0:
			super._freeze_relink(source, copy, keep, path)
			return
		var t0 := Time.get_ticks_usec()
		_relink_depth += 1
		super._freeze_relink(source, copy, keep, path)
		_relink_depth -= 1
		t_relink_us += Time.get_ticks_usec() - t0

	## The phase counters, all in milliseconds, plus the read count.
	func probe() -> Dictionary:
		return {
			"reads": t_reads_us / 1000.0,
			"signals": t_signals_us / 1000.0,
			"freeze": t_freeze_us / 1000.0,
			"join": t_join_us / 1000.0,
			"freeze_fields": t_freeze_fields_us / 1000.0,
			"freeze_statics": t_freeze_statics_us / 1000.0,
			"freeze_objects": t_freeze_objects_us / 1000.0,
			"worker": worker_us / 1000.0,
			"main_during_worker": main_during_worker_us / 1000.0,
			"relink": t_relink_us / 1000.0,
			"read_values": reads,
			"nodes": _stat_nodes,
		}


## The real History with only the capture swapped to the phase-counting image, so the
## playground records exactly as it does in production (same interval, config, pruning,
## restore path).
class ProbeHistory extends "res://tools/playground/history.gd":
	func capture(frame: int, pos: Dictionary) -> void:
		var t0 := Time.get_ticks_usec()
		var image = ProbeImage.begin_deferred(roots, _config())
		keyframes[frame] = {"image": image, "pos": pos.duplicate()}
		_last_image = image
		_last_frame = frame
		_prune()
		last_capture_msec = (Time.get_ticks_usec() - t0) / 1000.0
		frame_msec += last_capture_msec
		worst_capture_msec = maxf(worst_capture_msec, last_capture_msec)
