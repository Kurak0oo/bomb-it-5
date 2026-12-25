extends RefCounted
## Recorded rounds and results for the comparison loop (tools/compare/case_runner.gd) and the
## `--screen` development launches: they put the app where a recorded capture of the original
## stood. The game itself never loads this file.

const SwfScreen = preload("res://scripts/ui/swf_screen.gd")
const Layouts = preload("res://scripts/simulation/layouts.gd")
const AvmRandom = preload("res://scripts/simulation/avm_random.gd")

var app: Control


func _init(app_node: Control) -> void:
	app = app_node


## `--screen ID [--capture NAME]`: one generated original screen on its own, for review.
func launch(args: PackedStringArray) -> void:
	var id := StringName(args[args.find("--screen") + 1])
	if id == &"score":
		# With the points, title and settings of a recorded capture (`--capture`).
		var at := args.find("--capture")
		_review_score(args[at + 1] if at >= 0 and at + 1 < args.size() else "win-score")
	elif id in [&"game_over", &"game_win"]:
		_review_end(id)
	else:
		var timeline = SwfScreen.layout_of(id).get("timeline")
		app._swf_page(id, int(timeline.opened_frame) if timeline is Dictionary else 0)


## The comparison loop only (tools/compare/godot_capture.gd `round CAPTURE`): Godot does
## not reproduce the original's `Math.random` draws before the map, so the next level starts
## on the round the gameplay screen's capture CAPTURE recorded (its board, its robots),
## from that screen's layout (scenes/swf/game.json `board`, tools/convert/layout.py): the
## screen's own capture, or another recorded round (`board.rounds["<set>/<mode>"]`, its
## fields over `board`).
func start_round(capture: String) -> void:
	var screen_layout := SwfScreen.layout_of(&"game")
	var golden := String(screen_layout.source.golden)
	var record: Dictionary = screen_layout.board.duplicate()
	record.erase("rounds")
	if not golden.ends_with("/%s.json" % capture):
		var entry := {}
		for key in screen_layout.board.get("rounds", {}):
			var candidate: Dictionary = screen_layout.board.rounds[key]
			if String(candidate.golden).ends_with("/%s.json" % capture):
				entry = candidate
				break
		if entry.is_empty():
			push_error("the gameplay screen has no board from capture %s" % capture)
			return
		record.merge(entry, true)
		record.set = entry.set
		record.mode = entry.mode
		golden = entry.golden
	# Where the original's Math.random stood then (tools/compare/round_draws.py).
	var draws := golden.get_base_dir().path_join("math_random.json")
	if FileAccess.file_exists("res://" + draws):
		record.math_random = JSON.parse_string(FileAccess.get_file_as_string("res://" + draws))
	record.board_source = _board_of.bind(record)
	app.recorded_round = record


## The recorded round's board (`Game.board_source`), and where the original's Math.random
## stood when it was recorded.
static func _board_of(mode: RefCounted, record: Dictionary) -> Dictionary:
	var given := {"board": Layouts.recorded(record.template, record.boxes), "draws": [], "random": null}
	if not record.has("math_random"): return given
	var board: Dictionary = given.board
	var place := _recorded_draws(record.math_random, board.skin, mode.name == &"pac_man", mode.soft_chance())
	given.draws = place.pool
	given.random = place.random
	# The map rolled from the original's draws (Layouts.roll_set); it must be the recorded one.
	if not place.board.is_empty():
		if place.board.layout == board.layout and place.board.cells == board.cells and place.board.variants == board.variants:
			given.board = place.board
		else:
			push_error("the map rolled from the recorded draws is not the recorded round's")
	return given


## Where the original's `Math.random` stands at a recorded round (tests/goldens/<case>/
## math_random.json, tools/compare/round_draws.py): the drop pool's Vehicle entries were drawn
## at `pool_draws` (`AbstractGameMode.initMap`), the map right after them (`MapMaster`,
## `<Set>MapData`: rolled here with Layouts.roll_set), and the round's own draws continue after
## `draws_before_round` (the menus' and the AI players' draws, which Godot takes from the
## recording instead). The same seed's generator replays them (checked against the recorded
## raw draws).
static func _recorded_draws(record: Dictionary, set_id: StringName, pac_man: bool, soft_chance: float) -> Dictionary:
	var random: RefCounted = AvmRandom.new(int(record.seed))
	var pool := []
	var pool_draws: Array = record.pool_draws.map(func(n): return int(n))
	var raw: Array = record.get("raw", [])
	var board := {}
	var map_from := -1
	for group: Dictionary in record.get("callers", []):
		if map_from < 0 and String(group.method).ends_with("MapMaster/init()"): map_from = int(group.first)
	# The mode's own `mapLoadOver` draws come after the AI players' (`createAIPlayer`):
	# GreenZoneMode's flag (`AbstractMoveObject.containerMove`) and pickups
	# (`Map.createRamdonProp`), PacManMode's `itemPosSetting` and items. The round's mode
	# makes them itself (`begin`), so the generator stops before them.
	var stop := int(record.draws_before_round)
	for caller: Dictionary in record.get("callers", []):
		if String(caller.get("method", "")).contains("AbstractGameMode/createAIPlayer"): stop = int(caller["last"])
	var ordinal := 0
	while ordinal < stop:
		if board.is_empty() and ordinal + 1 == map_from:
			var counted := CountedRandom.new(random)
			board = Layouts.roll_set(set_id, pac_man, soft_chance, counted)
			ordinal += counted.count
			continue
		var value: int = random.next_raw()
		ordinal += 1
		if ordinal <= raw.size() and int(raw[ordinal - 1]) != value:
			push_error("the original's draw %d does not match the Math.random port" % ordinal)
		if ordinal in pool_draws: pool.append(float(value) / 2147483648.0)
	return {"pool": pool, "random": random, "board": board}


## A `Math.random` that counts its draws (how many the map took).
class CountedRandom extends RefCounted:
	var source: RefCounted
	var count := 0

	func _init(from: RefCounted) -> void:
		source = from

	func random() -> float:
		count += 1
		return source.random()


## The comparison loop (tools/compare/godot_capture.gd `settle`) and `--screen score` only.
## Godot cannot replay the original's round, so the round ends with the points the
## original's score screen showed at a recorded capture (its golden: the TextFields `kill`,
## `time`, `difficulity` and `levelScore`, and levelTitle's frame, 1 complete or 2 failed),
## through the app's own round-end path. Hearts are not on the screen: a failed level with
## RESTART showing keeps the session's. With `frames_to_capture`, the screen opens so that
## when the capture is taken it is as far into its timeline as the original's was
## (`capture_index_of`, matched by tools/convert/layout.py).
func settle(golden: Dictionary, capture: String, frames_to_capture := -1,
		phases_override: Dictionary = {}) -> void:
	var end := _end_screen_of(golden)
	if end != &"":
		_settle_end_as_recorded(golden, capture, end, frames_to_capture, phases_override)
		return
	var screen_layout := SwfScreen.layout_of(&"score")
	var root: String = screen_layout.screen_root
	var shown := {}
	for node: Dictionary in golden.nodes:
		if String(node.path).begins_with(root + "/"): shown[String(node.path).substr(root.length() + 1)] = node
	var points := func(field: String) -> int: return String(shown.get(field, {}).get("text", "0")).to_int()
	var won: bool = int(shown.get("title", {}).get("frame", 1)) == 1
	var lives: int = app.session.lives if won or bool(shown.get("restartBtn", {}).get("effective_visible", false)) else 0
	var delay := 0
	if frames_to_capture >= 0:
		var phases: Dictionary = phases_override if not phases_override.is_empty() \
			else screen_layout.get("timeline", {}).get("capture_index_of", {})
		delay = frames_to_capture - int(phases.get(capture, 0))
	app._end_game()
	app.settle_level({"outcome": &"won" if won else &"lost", "result_score": points.call("levelScore"),
		"actors": {&"human": {"lives": lives}},
		"result_breakdown": {"kills": points.call("kill"), "time": points.call("time"),
			"difficulty": points.call("difficulity")}}, delay)


## `--screen score [--capture NAME]`: the score screen as the original showed it at a
## capture of the results case, with that capture's settings: "LEVEL n / m" from the title,
## the difficulty from `bonus_txt`'s frame, the robot from `p1head`'s (the inverse of
## `PlayerScoreUI.initData` and `OnePScoreUI.initData`) and the earlier levels' points
## (`total` less `levelScore`). Unlocks come from the player's own save.
func _review_score(capture: String) -> void:
	var golden: Dictionary = GoldenFile.load_json("res://tests/goldens/results/%s.json" % capture)
	var root: String = SwfScreen.layout_of(&"score").screen_root
	var title := RegEx.create_from_string("(\\d+) / (\\d+)")
	var level := 1
	var earlier := 0
	for node: Dictionary in golden.nodes:
		var relative := String(node.path).trim_prefix(root + "/")
		var found: RegExMatch = title.search(String(node.get("text", ""))) if relative.begins_with("title/") else null
		if found != null:
			level = found.get_string(1).to_int()
			app.session.levels = found.get_string(2).to_int()
		elif relative == "bonus_txt": app.session.difficulty = [&"easy", &"normal", &"hard"][int(node.frame) - 1]
		elif relative == "p1head": app.session.robot = int(node.frame) - 1
		elif relative == "total": earlier += String(node.text).to_int()
		elif relative == "levelScore": earlier -= String(node.text).to_int()
	app.session.begin()
	app.session.level = level
	app.session.total_score = earlier  # the levels before this one
	settle(golden, capture)


## The end screen (`game_over`, `game_win`) whose root clip a golden shows, or none.
func _end_screen_of(golden: Dictionary) -> StringName:
	var classes := {"UI_GAMEOVERONEP": &"game_over", "UI_CONGRATULATIONSONEP": &"game_win"}
	for node: Dictionary in golden.nodes:
		if classes.has(String(node.get("class", ""))): return classes[String(node.class)]
	return &""


## `settle` for a capture of an end screen. The original's screen shows only
## the final score (`score`, the score screen's `total`): the round ends as the last level
## won (`game_win`, as the session's last level) or with the last heart spent
## (`game_over`), with the points that make the session total that score. Game Over opens
## from the round's end, so it takes the capture's timeline index as the score screen
## does; the congratulations screen opens later, from NEXT on the score screen.
func _settle_end_as_recorded(golden: Dictionary, capture: String, end: StringName,
		frames_to_capture := -1, phases_override: Dictionary = {}) -> void:
	var screen_layout := SwfScreen.layout_of(end)
	var root: String = screen_layout.screen_root
	var final := 0
	for node: Dictionary in golden.nodes:
		if String(node.path) == root + "/score": final = String(node.get("text", "0")).to_int()
	var won := end == &"game_win"
	if won: app.session.level = app.session.levels
	var delay := 0
	if frames_to_capture >= 0 and not won:
		var phases: Dictionary = phases_override if not phases_override.is_empty() \
			else screen_layout.get("timeline", {}).get("capture_index_of", {})
		delay = frames_to_capture - int(phases.get(capture, 0))
	app._end_game()
	app.settle_level({"outcome": &"won" if won else &"lost", "result_score": final - app.session.total_score,
		"actors": {&"human": {"lives": app.session.lives if won else 0}}, "result_breakdown": {}}, delay)


## `--screen game_over` / `--screen game_win`: the end screen with its recorded capture's
## final score and robot (`p1head`'s frame, the inverse of `OnePGameOverUI.initData`).
func _review_end(id: StringName) -> void:
	var source: String = SwfScreen.layout_of(id).source.golden
	var golden: Dictionary = GoldenFile.load_json("res://" + source)
	var root: String = SwfScreen.layout_of(id).screen_root
	for node: Dictionary in golden.nodes:
		if String(node.path) == root + "/p1head": app.session.robot = int(node.frame) - 1
	app.session.begin()
	settle(golden, source.get_file().get_basename())
	if id == &"game_win": app.show_end(true)
