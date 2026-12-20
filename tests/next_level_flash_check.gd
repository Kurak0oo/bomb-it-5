extends SceneTree
## UIManager.gamePlay opens LoadingMapUI over the board. Exercise the actual button
## handlers and sample the press itself as well as every frame up to that handoff.

const SwfScreen = preload("res://scripts/ui/swf_screen.gd")
const SafeArea = preload("res://scripts/ui/safe_area.gd")
var app: Control
var failures := 0


func _initialize() -> void:
	SwfScreen.frame_locked = true
	SafeArea.override = [0, 0, 0, 0]
	_run.call_deferred()


func _run() -> void:
	root.size = Vector2i(1280, 720)
	app = load("res://scenes/main.tscn").instantiate()
	app.save_path = "user://next-level-flash-check.json"
	root.add_child(app)
	app.session.stage = &"cinema"
	app.show_character_select()
	await app.screen_opened()
	await _press("level select->START", "start")
	for won in [true, false]:
		app._on_level_settled({"outcome": &"won" if won else &"lost", "result_score": 0,
			"actors": {&"human": {"lives": 3 if won else 2}},
			"result_breakdown": {"kills": 0, "time": 0, "difficulty": 0}})
		await process_frame
		await _press("win->NEXT" if won else "lose->RETRY", "nextLevel" if won else "restartBtn")
	app.queue_free()
	await process_frame
	if failures == 0: print("PASS: next_level_flash_check")
	quit(int(failures != 0))


func _press(label: String, button: String) -> void:
	var outgoing = app.screen.get_child(0)
	var controller = outgoing.get_meta("controller")
	if button == "start":
		controller.startHandle("")
	else:
		if not outgoing.is_shown(button):
			_fail(label + " missing score button")
			return
		controller.nextLevelHandle(button)
	var board = app._game_swf
	var loading: Node2D
	for child in app.screen.get_children():
		if child is SwfScreen and child.screen_name == &"loading_map": loading = child
	if loading == null:
		_fail(label + " missing loading screen")
		return
	for frame in 600:
		var previous: bool = is_instance_valid(outgoing) and outgoing.is_visible_in_tree()
		var shown: bool = board.is_visible_in_tree()
		var covered: bool = loading.is_visible_in_tree() and loading.get_index() > board.get_index()
		print("%s frame %d outgoing=%s board=%s loading_above=%s" % [
			label, frame, previous, shown, covered])
		if covered:
			for tick in 600:
				await process_frame
				if not is_instance_valid(loading) or not loading.is_visible_in_tree():
					if not board.is_visible_in_tree(): _fail(label + " board still hidden")
					return
			_fail(label + " loading never closed")
			return
		if shown or not previous: _fail(label + " uncovered transition")
		await process_frame
	_fail(label + " loading never opened")


func _fail(message: String) -> void:
	print("FAIL: ", message)
	failures += 1
