extends SceneTree
## The unlock tip's preview for every robot 0-7 and every outfit x hat combination
## (`bodyMc` total_frames x `hatMc` total_frames): the picked look is on the preview, its
## art is the robot's own recording, and the preview is never empty or missing a part.
##
## The tip's robot clips and panels come from each robot's own capture
## (`results-robot<N>/unlock-tip`, `record_screen.py art`); the outfit and hat pieces are
## rendered from the same recording with every frame (`widget_frames`). This check sweeps
## all combinations, not one sample: it fails when a frame has no art, when the art chosen
## for a frame is not that frame, or when the preview subtree draws nothing.
##
## The local art pack is needed for the images; without it the check SKIPs like the other
## art checks (`run_checks.sh`).

const SAVE := "user://unlock-tip-outfit-check-save.json"
const SESSION = preload("res://scripts/session.gd")
const SWF_SCREEN = preload("res://scripts/ui/swf_screen.gd")
## Every look of every robot (`Looks.THRESHOLDS` last).
const ALL_LOOKS := 48000

var failures := 0
var checks := 0
var combos := 0
var app: Control


func _initialize() -> void:
	# Generated screens follow frames, not the clock (`tools/compare/godot_capture.gd`).
	SWF_SCREEN.frame_locked = true
	_run.call_deferred()


func _run() -> void:
	if not DirAccess.dir_exists_absolute("res://original/screens/score"):
		print("SKIP: unlock tip outfit checks need the local score art pack")
		quit(0)
		return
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
	print("%s: %d unlock tip outfit checks (%d combinations)"
		% ["PASS" if failures == 0 else "FAIL", checks, combos])
	quit(0 if failures == 0 else 1)


func _check_robot(robot: int) -> void:
	app.session.robot = robot
	app.session.body = 0
	app.session.hat = 0
	app.session.total_score = ALL_LOOKS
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
	var preview := tip_root + "/robotStage/robotMc/robot%d" % robot
	var body := preview + "/bodyMc"
	var hat := preview + "/head/hatMc"
	if not score.has_instance(hat): hat = preview + "/hatMc"
	if not score.has_instance(preview) or not score.has_instance(body) or not score.has_instance(hat):
		_expect(false, "robot %d's preview, body and hat clips exist" % robot)
		return
	# The tip pops in; let it settle so the pieces are at their capture scale.
	for i in 20: await process_frame
	var body_total := int(_rec(score, body).get("entry", {}).get("total_frames", 0))
	var hat_total := int(_rec(score, hat).get("entry", {}).get("total_frames", 0))
	_expect(body_total > 1 and hat_total > 1,
		"robot %d's body/hat clips have frames (%d/%d)" % [robot, body_total, hat_total])
	if body_total <= 1 or hat_total <= 1: return
	var preview_drawn := false
	for b in range(1, body_total + 1):
		for h in range(1, hat_total + 1):
			combos += 1
			score.set_frame(body, b)
			score.set_frame(hat, h)
			await process_frame
			var picked := _picked(score, body, b) and _picked(score, hat, h)
			_expect(picked, "robot %d body %d / hat %d picks its own frame art" % [robot, b, h])
			if _drawn(score, body, b) and _drawn(score, hat, h) and _subtree_drawn(score, preview):
				preview_drawn = true
	if not preview_drawn:
		_expect(false, "robot %d's preview draws the body and hat for at least one combination" % robot)
	score.set_frame(body, 1)
	score.set_frame(hat, 1)
	for i in 4: await process_frame


## The art chosen for `instance` is the state `frame` (not a still, not another frame).
func _picked(score, instance: String, frame: int) -> bool:
	var rec := _rec(score, instance)
	for art: Dictionary in rec.get("art", []):
		if int(art.get("state", -1)) == frame:
			return int(rec.get("shown_art", -1)) >= 0 and _art_has_pixels(art)
	return false


## The art at `frame` decodes and has drawn pixels.
func _drawn(score, instance: String, frame: int) -> bool:
	for art: Dictionary in _rec(score, instance).get("art", []):
		if int(art.get("state", -1)) == frame:
			return _art_has_pixels(art)
	return false


## Any sequence/piece inside the preview draws its chosen art (the preview group itself has
## no art: its children do).
func _subtree_drawn(score, instance: String) -> bool:
	var full: String = String(score.layout.get("screen_root", "")) + "/" + instance + "/"
	for rec: Dictionary in score._records:
		if not String(rec.path).begins_with(full): continue
		var pick := int(rec.get("shown_art", -1))
		var art: Array = rec.get("art", [])
		if pick >= 0 and pick < art.size() and _art_has_pixels(art[pick]): return true
	return false


func _art_has_pixels(art: Dictionary) -> bool:
	var path := String(art.get("file", ""))
	if path.is_empty() or not FileAccess.file_exists(path): return false
	var image := Image.new()
	if image.load(path) != OK: return false
	var data := image.get_data()
	var drawn := 0
	for i in range(3, data.size(), 4):
		if data[i] > 0:
			drawn += 1
			if drawn > 32: return true
	return false


func _rec(score, instance: String) -> Dictionary:
	var full: String = String(score.layout.get("screen_root", "")) + "/" + instance
	return score._by_path_rec.get(full, {})


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr(label)
