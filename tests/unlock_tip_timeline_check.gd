extends SceneTree
## The dress-up tip opens like the original for every robot 0-7 (`DU2`): the picked
## robot's preview, its outfit panel and the P1 head button are not at their final size
## before the pane's pop-up reaches the frame where the original shows them, and the
## preview and the button play while the tip is open.
##
## The pop-up timeline and its final frame come from the tip's own recorded clip
## (`scenes/swf/score.json`, capture `unlock-tip`): `Art_clothPanel0` / `robotMc/robot0`
## scale from ~0 to their capture size from frame 0 to frame 6, then bounce. The check
## steps the tip frame by frame and compares each sample with that recorded track, so it
## fails if a robot's own clip (robots 1-7, from `results-robot<N>/unlock-tip`) is drawn at
## full size on frame 1. It also checks the recorded data itself: every robot's tip robot
## clip comes from its own capture with every body/hat frame, not the character-select copy.
##
## Art leaves are only compared where the tip's own recorded clip has them; the test does
## not read pixels (the owner confirms UI, `docs/agents/worker.md`).

const SAVE := "user://unlock-tip-timeline-check-save.json"
const SESSION = preload("res://scripts/session.gd")
const SWF_SCREEN := preload("res://scripts/ui/swf_screen.gd")

var failures := 0
var checks := 0
var app: Control


func _initialize() -> void:
	# Generated screens follow frames, not the clock (`tools/compare/godot_capture.gd`).
	SWF_SCREEN.frame_locked = true
	_run.call_deferred()


func _run() -> void:
	_check_tip_data()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	root.size = Vector2i(1280, 720)
	app = load("res://scenes/main.tscn").instantiate()
	app.save_path = SAVE
	root.add_child(app)
	await process_frame
	await app.screen_opened()
	for robot in 8:
		await _check_robot(robot)
	app.queue_free()
	await process_frame
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	print("%s: %d unlock tip timeline checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)


## The committed score layout holds every robot's tip robot clip and panel from that robot's
## own capture, with the tip symbol and every outfit/hat frame: the character-select copy of
## the same class is the robot turned around and cannot stand in.
func _check_tip_data() -> void:
	var path := "res://scenes/swf/score.json"
	_expect(FileAccess.file_exists(path), "the score layout exists")
	if not FileAccess.file_exists(path): return
	var layout = JSON.parse_string(FileAccess.get_file_as_string(path))
	_expect(layout is Dictionary, "the score layout parses")
	if not layout is Dictionary: return
	var tip := "UI_UNLOCK_TIP/containerMc"
	var expected := {1: "robot2_special", 2: "robot3_special", 3: "robot4_special", 4: "robot5_special",
		5: "robot6_special", 6: "robot7__special", 7: "robot8__special"}
	var nodes: Array = layout.get("nodes", [])

	var find := func(suffix: String) -> Dictionary:
		for node: Dictionary in nodes:
			if String(node.path).ends_with("/" + suffix): return node
		return {}

	for robot in range(1, 8):
		var root: String = tip + "/robotStage/robotMc/robot%d" % robot
		var entry: Dictionary = find.call(root)
		_expect(not entry.is_empty(), "the tip has robot %d's robot clip" % robot)
		if entry.is_empty(): continue
		_expect(String(entry.get("from_capture", "")) == "results-robot%d/unlock-tip" % robot,
			"robot %d's tip clip comes from its own capture (from %s)"
			% [robot, entry.get("from_capture", "")])
		_expect(String(entry.get("class", "")).find(expected[robot]) >= 0,
			"robot %d's tip clip is the tip symbol %s (got %s)" % [robot, expected[robot], entry.get("class", "")])
		var hat_key := root + ("/head/hatMc" if not find.call(root + "/head/hatMc").is_empty() else "/hatMc")
		for piece: String in [root + "/bodyMc", hat_key]:
			var rec: Dictionary = find.call(piece)
			var total := int(rec.get("total_frames", 0))
			var frames: Array = rec.get("widget_frames", [])
			var every := total > 0 and frames.size() == total
			for i in total:
				if not every: break
				every = int(frames[i]) == i + 1
			_expect(every, "robot %d's %s has every frame (%d, got %s)"
				% [robot, piece.get_file(), total, str(frames)])
		var panel: Dictionary = find.call(tip + "/Art_clothPanel%d" % robot)
		_expect(String(panel.get("from_capture", "")) == "results-robot%d/unlock-tip" % robot,
			"robot %d's tip panel comes from its own capture (from %s)"
			% [robot, panel.get("from_capture", "")])
	# No part takes its first art from a degenerate render (TIP1: robot 5's tip body was
	# rendered at the pane's first pop-in frame, scale 0.0004, and stretched over the screen).
	var degenerate := []
	for node: Dictionary in nodes:
		if not String(node.path).contains("/UI_UNLOCK_TIP/"): continue
		var frames: Array = node.get("art_frames", [])
		var track: Array = node.get("track", [])
		if frames.is_empty() or track.is_empty(): continue
		var cap := String(node.get("timeline_of", ""))
		var timeline: Dictionary = layout.get("extra_timelines", {}).get(cap, {}) if cap != "" \
			else layout.get("timeline", {})
		var full := _track_area(track, int(timeline.get("capture_index", 0)))
		if full > 0.0 and _track_area(track, int(frames[0])) < 0.0025 * full:
			degenerate.append(String(node.path).get_slice("/UI_UNLOCK_TIP/", 1))
	_expect(degenerate.is_empty(), "no tip part's first art is a degenerate render (%d: %s)"
		% [degenerate.size(), str(degenerate.slice(0, 4))])
	var button: Dictionary = find.call(tip + "/robotBtn1")
	var hidden: Array = button.get("art_hide", [])
	var head_hidden := false
	for p: String in hidden:
		if p.ends_with("/robotHeadMc"): head_hidden = true
	_expect(head_hidden, "the tip button art is rendered without its head (art_hide %s)" % str(hidden))
	var tip_art = JSON.parse_string(FileAccess.get_file_as_string("res://scenes/swf/score_tip_art.json")) \
		if FileAccess.file_exists("res://scenes/swf/score_tip_art.json") else null
	for robot in 8:
		_expect(tip_art is Dictionary and tip_art.get(str(robot), {}).get("head") is Dictionary,
			"the tip art file has robot %d's P1 head" % robot)


## A recorded track's drawn area (|det| of its stage matrix) at index `i`: the latest state
## at or before it.
static func _track_area(track: Array, i: int) -> float:
	var state = null
	for change: Array in track:
		if int(change[0]) > i: break
		state = change[1]
	if not state is Array or state.size() < 4: return 0.0
	return absf(float(state[0]) * float(state[3]) - float(state[1]) * float(state[2]))


## One robot: open the score screen with no unlocks (DRESS UP only, no automatic tip) and
## step the tip it opens.
func _check_robot(robot: int) -> void:
	app.session.robot = robot
	app.session.body = 0
	app.session.hat = 0
	app.session.total_score = 0
	app.session.last_result = SESSION.Result.LEVEL_WIN
	app.show_score({"outcome": &"won", "result_score": 0,
		"actors": {&"human": {"lives": 3}}, "result_breakdown": {}})
	await process_frame
	await app.screen_opened()
	var score = app.screen.get_child(0) if app.current == &"score" else null
	if score == null:
		_expect(false, "robot %d's score screen opens" % robot)
		return
	var tip_root := "UI_UNLOCK_TIP/containerMc"
	if score.is_shown("UI_UNLOCK_TIP"):
		_expect(false, "robot %d's tip stays closed with no unlocks (DRESS UP opens it)" % robot)
		return
	await _click(_find("dressUpBtn"))
	_expect(score.is_shown("UI_UNLOCK_TIP"), "DRESS UP opens robot %d's tip" % robot)
	if not score.is_shown("UI_UNLOCK_TIP"):
		return
	var tip_rec: Dictionary = _rec(score, "UI_UNLOCK_TIP")
	var panel0: Dictionary = _rec(score, tip_root + "/Art_clothPanel0")
	var panel: String = tip_root + "/Art_clothPanel%d" % robot
	var preview: String = tip_root + "/robotStage/robotMc/robot%d" % robot
	var body: String = preview + "/bodyMc"
	var button := tip_root + "/robotBtn1"
	# The frame of the original's pop-up at which the panel first reaches its capture size
	# (6 here: the panel scales 0.0009, 0.0262, 0.2696, 0.5131, 0.7565, 1.0 over 0-6).
	var final_i := _final_index(panel0)
	var panel_final: float = score.stage_matrix_of(panel).get_scale().x
	var preview_final: float = score.stage_matrix_of(preview).get_scale().x
	var samples: Array = []
	# The tip's own local clock starts on the frame it is shown; record until it has settled
	# one frame past the recorded pop-up.
	for step in 24:
		var local: int = score._state_index(tip_rec, score.index)
		var sample := {"local": local,
			"panel": _scale(score, panel), "preview": _scale(score, preview),
			"button": _scale(score, button), "button_art": _art(score, button),
			"robot_frame": score.get_frame(preview), "body_shown": score.is_shown(body)}
		samples.append(sample)
		if local >= final_i + 1: break
		await process_frame
	_expect(samples.size() > 2, "robot %d's tip advances frame by frame" % robot)
	if samples.size() <= 2: return
	# 1. While the pane is still popping (before the recorded final frame), the imported
	# preview and panel are not already at their final size.
	var first: Dictionary = samples[0]
	_expect(int(first.local) < final_i,
		"robot %d's tip starts before the pop-up's final frame %d (got %d)"
		% [robot, final_i, int(first.local)])
	_expect(float(first.panel) < panel_final * 0.75,
		"robot %d's outfit panel is not full size on the tip's first frames (%.3f of %.3f)"
		% [robot, float(first.panel), panel_final])
	_expect(float(first.preview) < preview_final * 0.75,
		"robot %d's preview is not full size on the tip's first frames (%.3f of %.3f)"
		% [robot, float(first.preview), preview_final])
	# 2. By the recorded final frame both are at their capture size.
	var settled: Dictionary = {}
	for sample: Dictionary in samples:
		if int(sample.local) >= final_i:
			settled = sample
			break
	_expect(not settled.is_empty(), "robot %d's tip reaches the pop-up's final frame" % robot)
	if not settled.is_empty():
		_expect(absf(float(settled.panel) - panel_final) <= maxf(0.005, panel_final * 0.02),
			"robot %d's outfit panel settles at its capture size (%.3f of %.3f)"
			% [robot, float(settled.panel), panel_final])
		_expect(absf(float(settled.preview) - preview_final) <= maxf(0.005, preview_final * 0.02),
			"robot %d's preview settles at its capture size (%.3f of %.3f)"
			% [robot, float(settled.preview), preview_final])
	# 3. The preview's clip advances while the tip is open, and for robots 1-7 the imported
	# clip's own layers (the live artwork) are on the display list, not hidden behind the
	# capture still.
	var last: Dictionary = samples[-1]
	_expect(int(last.robot_frame) != int(first.robot_frame),
		"robot %d's preview clip advances while the tip is open (%d -> %d)"
		% [robot, int(first.robot_frame), int(last.robot_frame)])
	_expect(bool(last.body_shown), "robot %d's preview draws its imported clip layers" % robot)
	# 4. The P1 button's recorded frames keep playing: its art changes while the tip is open
	# (the picked robot's head is drawn over the button's recorded head).
	var arts := []
	for sample: Dictionary in samples:
		if not arts.has(int(sample.button_art)): arts.append(int(sample.button_art))
	_expect_art(arts.size() > 1,
		"robot %d's P1 button plays its recorded frames (art indices %s)" % [robot, arts])
	# 5. The button also pops up with the pane, like the tip's recorded button.
	_expect(float(first.button) < 0.75,
		"robot %d's P1 button pops up with the pane (starts at %.3f)" % [robot, float(first.button)])
	if robot > 0:
		var preview_rec: Dictionary = _rec(score, preview)
		var from := String(preview_rec.get("entry", {}).get("from_capture", ""))
		_expect(from.begins_with("results-robot%d/" % robot),
			"robot %d's preview is the tip's own clip from its own capture (from %s)" % [robot, from])
		_expect_art(_subtree_drawn(score, preview),
			"robot %d's preview draws its own clip art at the pane's opening" % robot)


## Whether any laid-out part inside `instance` has art chosen for the current frame (the
## preview itself is a group: its sequence/piece children draw, not the group).
static func _subtree_drawn(score, instance: String) -> bool:
	var full: String = String(score.layout.get("screen_root", "")) + "/" + instance + "/"
	for rec: Dictionary in score._records:
		if String(rec.path).begins_with(full) and int(rec.get("shown_art", -1)) >= 0:
			return true
	return false


## The first recorded key of `rec`'s track where its scale reaches the node's capture size:
## the frame the original's pop-up settles (the tip's `Art_clothPanel0`, keys 0-12).
static func _final_index(rec: Dictionary) -> int:
	var final := (rec.get("static", Transform2D.IDENTITY) as Transform2D).get_scale().x
	var track: Array = rec.get("track", [])
	for k in track.size():
		var state = track[k]
		if not state is Array or state.size() < 6: continue
		if absf(sqrt(absf(float(state[0]) * float(state[3]) - float(state[1]) * float(state[2]))) - final) <= 0.001:
			return int(rec["track_index"][k])
	return int((rec["track_index"] as PackedInt32Array)[track.size() - 1]) if not track.is_empty() else 1


func _rec(score, instance: String) -> Dictionary:
	var full: String = String(score.layout.get("screen_root", "")) + "/" + instance
	return score._by_path_rec.get(full, {})


func _scale(score, instance: String) -> float:
	var r: Dictionary = _rec(score, instance)
	if r.is_empty(): return -1.0
	var g: Transform2D = r.node.global_transform
	return g.get_scale().x / score.global_transform.get_scale().x


func _art(score, instance: String) -> int:
	var r: Dictionary = _rec(score, instance)
	return int(r.get("shown_art", -99))


func _click(control: Control) -> void:
	if control == null:
		_expect(false, "control to click exists")
		return
	for wait in 900:
		if control.is_visible_in_tree(): break
		await process_frame
	var at := control.get_global_rect().get_center()
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		event.position = at
		event.global_position = at
		root.push_input(event)
	await process_frame
	await process_frame


func _find(node_name: String) -> Node:
	return app.find_child(node_name, true, false)


## An expectation about the original's own images: it holds when any local art is present,
## and is noted as skipped when there is none.
func _expect_art(ok: bool, message: String) -> void:
	if DirAccess.dir_exists_absolute("res://original"): _expect(ok, message)
	else: print("SKIP (no local art): " + message)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr(label)
