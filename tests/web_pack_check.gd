extends SceneTree
const Packs = preload("res://scripts/web_packs.gd")
const Actors = preload("res://scripts/ui/game_actors.gd")
const Safe = preload("res://scripts/ui/safe_area.gd")
const SOURCE := "/Users/eiji/Github/projectstar/original"
const GAME := "res://original/screens/game/"
# C6-WEB0 native GameActors.prepare_round, LF joined sorted unique paths.
const HASHES := ["467f478a21584928", "a6f2a5039eb45df5", "a6f2a5039eb45df5",
	"304739db0a3f4ad7", "3c5adc8976640197", "467f478a21584928"]

class Board:
	var actor_art: Dictionary
	var set_id: StringName

class Sink extends Node2D:
	var files := {}
	func prefetch_arts(arts, _pin, _last):
		for art in arts: files[art.file] = true

var failures := 0
var files := {}
var manifest: Dictionary
var folder: String


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		if failures < 8: print("FAIL ", message)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var source := SOURCE if DirAccess.dir_exists_absolute(SOURCE) else ProjectSettings.globalize_path("res://original")
	var temp := OS.get_environment("TMPDIR")
	if temp.is_empty(): temp = ProjectSettings.globalize_path("user://")
	folder = temp.path_join("web-check-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	var log_path := folder.path_join("build.log")
	var args := OS.get_cmdline_args()
	var log_flag := args.find("--log-file")
	if log_flag >= 0: log_path = args[log_flag + 1]
	var output := []
	var result := OS.execute("python3", ["tools/web/pack_inventory.py", source, folder,
		"--godot", OS.get_executable_path(), "--log", log_path], output, true)
	check(result == 0 and not "ERROR:" in "".join(output), str(output))
	if result == 0:
		manifest = JSON.parse_string(FileAccess.get_file_as_string(folder.path_join("manifest.json")))
		var total := 0
		for name in manifest:
			var entry: Dictionary = manifest[name]
			var path := folder.path_join(entry.name)
			check(FileAccess.open(path, FileAccess.READ).get_length() == entry.bytes, name + " size")
			check(FileAccess.get_sha256(path) == entry.sha256, name)
			check("\n".join(entry.files).sha256_text() == entry.contents, name)
			total += int(entry.bytes)
			for file in entry.files:
				check(not files.has(file), file)
				files[file] = name
		print("Packs ", manifest.size(), " files ", files.size(), " bytes ", total)
		if "--table" in OS.get_cmdline_user_args(): print("\n".join(output))
		await flow()
	if DirAccess.dir_exists_absolute(folder):
		for name in DirAccess.get_files_at(folder):
			check(DirAccess.remove_absolute(folder.path_join(name)) == OK, "cleanup " + name)
		check(DirAccess.remove_absolute(folder) == OK, "cleanup folder")
	if failures == 0: print("PASS: web pack checks")
	quit(0 if failures == 0 else 1)


func flow() -> void:
	Safe.override = [0, 0, 0, 0]
	if "--disabled" not in OS.get_cmdline_user_args(): Packs.test_root = folder
	var app := preload("res://scenes/main.tscn").instantiate()
	app.save_path = folder.path_join("test.cfg")
	var view := SubViewport.new()
	view.size = Vector2i(854, 390)
	root.add_child(view)
	view.add_child(app)
	for frame in 60:
		await process_frame
		if app.current == &"title": break
	check(FileAccess.file_exists("res://original/screens/title/manifest.json"), "missing title manifest")
	if failures:
		view.free()
		return
	# A failed local fetch cannot poison the next transition.
	Packs.test_root = folder.path_join("unavailable")
	check(not await Packs.active.prepare(["menu"]), "missing pack")
	check(Packs.missing.erase("menu") and not Packs.mounted.has("menu"), "pending menu")
	Packs.test_root = folder
	await app.show_main_menu(true)
	check(app.current == &"menu", "menu")
	await app.show_settings_hub(&"guide")
	check(app.current == &"settings_hub" and app.screen.get_child(0).has_meta("settings_hub"), "hub")
	var hub = app.screen.get_child(0).get_meta("settings_hub")
	var guide = hub.pages[&"guide"]
	check(guide.power_ups.texture != null, "power-ups")
	for card in guide.mode_cards: check(card.texture != null, "mode card")
	hub.select(&"controls")
	await process_frame
	print("Mounted phone Settings and guide ", app.size)
	await app.show_settings()
	await app.show_character_select()
	check(app.current == &"character", "character")
	await app.screen.get_child(0)._hit_event("robotIcon2", &"click")
	check(Packs.mounted.has("robotIcon2"), "selected panel")
	for stage in [&"birthday_party", &"magic_library"]:
		app.session.stage = stage
		app.session.robot = 2
		app.session.body = 1 if stage == &"birthday_party" else 3
		app.start_session()
		for frame in 1600:
			await process_frame
			if app.current == &"playing" and app.game.stage_set == stage and not Packs.active.busy and not app.game.map_loading and app.game.state.tick > 3: break
		check(app.game.stage_set == stage and app.game.state.tick > 0 and not app.game.map_loading, "round " + stage)
		check(app._game_swf.get_meta("board").has_art(), "board")
		print("Mounted round ", stage, " tick ", app.game.state.tick)
		app._pause_screen(true)
		check(app._game_swf.has_meta("pause"), "pause")
		app._pause_screen(false)
		var won: bool = stage == &"magic_library"
		var cartoon = app._game_swf.get_meta("end_cartoon")
		var clip := "winCartoon" if won else "loseCartoon"
		check(not cartoon._art[clip].frames.is_empty(), clip)
		cartoon.setCartoon(clip)
		cartoon.animationComplete()
		await app.show_score(app.game.get_snapshot())
		check(app.current == &"score", "score")
		await app.show_end(won)
		check(app.current == (&"game_win" if won else &"game_over"), "ending")
		await app.show_main_menu()
	await coverage()
	check(Packs.missing.is_empty(), "missing " + str(Packs.missing.keys().slice(0, 5)))
	view.queue_free()
	await process_frame
	await process_frame


func coverage() -> void:
	var roster := {"human":{"robot":0},"a":{"robot":1},"b":{"robot":2},"c":{"robot":3}}
	var board := Board.new()
	# The round pack list comes from the seats and the mode (the same list App uses).
	var packs := Packs.round_packs(roster.values(), &"arcade", &"cinema")
	await Packs.active.prepare(packs, roster.values(), Actors.resolve_look_key)
	board.actor_art = Packs.actors
	var first := 0
	for name in packs + ["common", "title", "menu", "settings", "character", "birthday_party"] + Packs.looks_for(roster.values(), Actors.resolve_look_key):
		first += int(manifest[name].bytes)
	print("Birthday Party default first play packs ", first)
	check(not files.has(GAME + "actors/actors.json"), "full actors table shipped")
	for name in ["controls", "powerups", "settings", "menu", "pause", "score", "game_over", "game_win", "cartoons",
			"loading_map", "character", "game", "items", "modes", "title", "modes_green_zone_art", "modes_pac_man_art"]:
		check(manifest.has(name), name)
	for cls in Packs.actors.robots:
		var clip: Dictionary = Packs.actors.robots[cls]
		for key in clip.looks:
			var name := "look_%s_%s" % [cls.get_slice("_", 1), key.replace("|", "_")]
			check(files.get(GAME + "actors/" + name + ".json") == name, cls + key)
	# Robot-only art: one pack per robot that has shared outfit frames, and only those.
	var robot_packs := []
	for name in manifest:
		if name.begins_with("actors_r"):
			robot_packs.append(int(name.substr(8)))
			for file in manifest[name]["files"]:
				check(file.ends_with(".png") and file.begins_with(GAME + "actors/robot-"), name + " " + file)
	robot_packs.sort()
	check(robot_packs == Packs.ROBOT_ART, "actors_r packs match ROBOT_ART: " + str(robot_packs))
	# Mode art: the data manifest alone, Green Zone's flag and progress, Pac-Man's coins.
	check(manifest["modes"]["files"] == [GAME + "modes/manifest.json"], "modes holds only the manifest")
	check(manifest["modes_green_zone_art"]["files"].size() == 1086 and manifest["modes_pac_man_art"]["files"].size() == 22,
		"mode art partition 1086 + 22")
	for file in manifest["modes_green_zone_art"]["files"]:
		check(file.ends_with(".png") and files.get(file) == "modes_green_zone_art", file)
	for file in manifest["modes_pac_man_art"]["files"]:
		check(file.ends_with(".png") and files.get(file) == "modes_pac_man_art", file)
	check(Packs.round_packs([{"robot": 0}], &"arcade", &"cinema") == ["game", "items", "modes", "cartoons", "loading_map", "pause", "actors", "actors_r0"], "arcade round packs")
	check("modes_green_zone_art" in Packs.round_packs([{"robot": 2}], &"green_zone", &"cinema") and "modes_pac_man_art" not in Packs.round_packs([{"robot": 2}], &"green_zone", &"cinema"), "green zone art")
	check("modes_pac_man_art" in Packs.round_packs([{"robot": 2}], &"pac_man", &"cinema") and "modes_green_zone_art" not in Packs.round_packs([{"robot": 2}], &"pac_man", &"cinema"), "pac-man art")
	check("modes_green_zone_art" not in Packs.round_packs([{"robot": 2}], &"kill", &"cinema") and "modes_pac_man_art" not in Packs.round_packs([{"robot": 2}], &"kill", &"cinema"), "kill round art")
	check(Packs.round_packs([{"robot": 6}, {"robot": 7}], &"arcade", &"zoo") [-1] == "zoo" and Packs.round_packs([{"robot": 6}, {"robot": 7}], &"arcade", &"zoo").count("actors_r6") == 0, "arena pack, no actors_r6/7")
	for i in Actors.StageSets.ORDER.size():
		var stage: StringName = Actors.StageSets.ORDER[i]
		if stage != &"cinema": await Packs.active._mount(stage)
		board.set_id = stage
		var sink := Sink.new()
		var actors := Actors.new(sink, board)
		check(actors.prepare_round({"actors":roster}), "prepare")
		var names := sink.files.keys()
		names.sort()
		var digest := "
".join(names).sha256_text().left(16)
		check(digest == HASHES[i], digest)
		for path in names:
			check(files.has(GAME + path) and FileAccess.file_exists(GAME + path), path)
		print(stage, " coverage ", names.size(), " ", digest)
		sink.free()
	for name in manifest:
		# Inspect unused look packs one table at a time without retaining a full
		# actors dictionary. The live flow above must pass before this broad mount.
		if name.begins_with("look_") and not Packs.mounted.has(name):
			check(ProjectSettings.load_resource_pack(folder.path_join(manifest[name].name)), name)
		else:
			check(await Packs.active._mount(name), name)
		for file in manifest[name].files:
			check(FileAccess.file_exists(file), file)
			if file.ends_with(".json"):
				var base: String = GAME if file.begins_with(GAME) else file.get_base_dir() + "/"
				if file.ends_with("phone.json"): base = file.get_base_dir().get_base_dir() + "/"
				var data = JSON.parse_string(FileAccess.get_file_as_string(file))
				check(data != null, file)
				check_pngs(data, base, name if name.begins_with("look_") else "")
	check_pngs(JSON.parse_string(FileAccess.get_file_as_string("res://scenes/swf/score_tip_art.json")),
		"res://original/screens/score/")
	# Every robot and every outfit draw: the packs chosen for its seat hold every
	# picture the round names. Round packs' tables name game-relative files.
	var tables := {}
	var png_re := RegEx.new(); png_re.compile("[A-Za-z0-9_./-]+[.]png")
	for name in manifest:
		for file in manifest[name]["files"]:
			# The modes manifest names each mode's own art; checked per mode below.
			if file.ends_with(".json") and file.begins_with(GAME) and file != GAME + "modes/manifest.json" and files.get(file) == name:
				tables[file] = png_re.search_all(FileAccess.get_file_as_string(file)).map(func(m): return m.get_string())
	var modes_manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(GAME + "modes/manifest.json"))
	var mode_refs := {}
	var green := {}
	refs_of(modes_manifest, "flag", green)
	refs_of(modes_manifest, "progress", green)
	mode_refs["green_zone"] = green.keys()
	var coins := {}
	refs_of(modes_manifest, "items", coins)
	mode_refs["pac_man"] = coins.keys()
	var checked := 0
	for mode: StringName in [&"arcade", &"green_zone", &"pac_man"]:
		for r in 8:
			for b in 7:
				for h in 7:
					var seat := {"robot": r, "body": b, "hat": h}
					var looks := Packs.looks_for([seat], Actors.resolve_look_key)
					var chosen: Array = Packs.round_packs([seat], mode, &"cinema") + looks + ["common"]
					var held := {}
					var named := {}
					for pack in chosen:
						check(manifest.has(pack), "seat %s r%d %d|%d pack %s" % [mode, r, b, h, pack])
						for file in manifest[pack]["files"]:
							held[file] = true
							if tables.has(file):
								for ref in tables[file]: named[GAME + ref] = true
					for ref in named:
						check(held.has(ref), "seat %s r%d %d|%d names %s" % [mode, r, b, h, ref])
					for pack in looks:
						check(held.has(GAME + "actors/" + pack + ".json"), "seat r%d %d|%d table %s" % [r, b, h, pack])
					if mode_refs.has(String(mode)):
						for ref in mode_refs[String(mode)]:
							check(held.has(GAME + ref), "seat %s r%d %d|%d mode art %s" % [mode, r, b, h, ref])
					checked += 1
	# A non-Cinema round's arena pack names its own art under its own screen folder.
	for stage: String in ["birthday_party", "candy_factory", "luxury_stores", "magic_library", "zoo"]:
		var arena: String = "res://original/screens/" + stage + "/"
		var held := {}
		for pack in Packs.round_packs([{"robot": 0}], &"arcade", StringName(stage)):
			for file in manifest[pack]["files"]: held[file] = true
		for ref in png_re.search_all(FileAccess.get_file_as_string(arena + "manifest.json")).map(func(m): return m.get_string()):
			check(held.has(arena + ref), "arena %s names %s" % [stage, ref])
	print("Robot/outfit seats checked ", checked)
	check(checked == 3 * 8 * 7 * 7, "3 modes x 8 robots x 49 outfits")


## PNG names under a modes manifest section ("flag"/"progress" for Green Zone, "items"
## for Pac-Man), relative to the gameplay screen folder.
func refs_of(value, section: String, out: Dictionary) -> void:
	if section != "":
		value = (value as Dictionary).get(section, {})
	if value is Dictionary:
		for key in value: refs_of(value[key], "", out)
	elif value is Array:
		for child in value: refs_of(child, "", out)
	elif value is String and value.ends_with(".png"):
		out[value] = true


func check_pngs(value, base: String, look := "") -> void:
	if value is Dictionary:
		for key in value: check_pngs(value[key], base, look)
	elif value is Array:
		for child in value: check_pngs(child, base, look)
	elif value is String and value.ends_with(".png"):
		check(files.has(base + value), base + value)
		if look != "":
			var owner: String = files.get(base + value, "")
			check(owner in [look, "actors", "common"] or owner.begins_with("actors_r"), look + " " + value)
