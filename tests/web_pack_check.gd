extends SceneTree
const Packs = preload("res://scripts/web_packs.gd")
const Actors = preload("res://scripts/ui/game_actors.gd")
const Safe = preload("res://scripts/ui/safe_area.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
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

class NoArt extends Node2D:
	func _atlas_id(_art: Dictionary) -> String:
		return ""
	func _image(_file: String) -> Image:
		return null

class FakeAtlas extends RefCounted:
	var loading := false
	var failure := "missing or corrupt sheet"

class FakeSwf extends Node2D:
	var atlas: Variant = FakeAtlas.new()
	var fallback_ready := false
	var retried := 0
	func retry_missing_art() -> void:
		retried += 1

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
	# Missing art is recorded and asks for the round's art packs (never left invisible).
	var missing_file := "res://original/screens/game/actors/p3-missing.png"
	var seen_missing := []
	var on_missing := func(file): seen_missing.append(file)
	Packs.active.art_missing.connect(on_missing)
	Packs.missing.erase(missing_file)
	Screen._make(missing_file, 10, 10, [Vector2.ZERO, Vector2.ZERO], "p3-missing-key", 0)
	check(seen_missing == [missing_file] and Packs.missing.has(missing_file), "missing art triggers a fetch")
	Packs.missing.erase(missing_file)
	# An unknown hit (no mask and no source image) is not a click; a placeholder still is.
	var no_art := NoArt.new()
	root.add_child(no_art)
	var hit := Screen.HitArea.new()
	hit.screen = no_art
	hit.size = Vector2(40, 40)
	hit.rec = {"entry": {}, "art": [{"file": "actors/p3-missing.png", "origin": Vector2.ZERO, "scale": 1.0}], "shown_art": 0}
	check(not hit._has_point(Vector2(10, 10)), "unknown hit is not a click")
	hit.rec = {"entry": {}, "art": [{}], "shown_art": 0}
	check(hit._has_point(Vector2(10, 10)), "placeholder hit keeps its bounds")
	hit.free()
	no_art.free()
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
	await review_tables()
	await coverage()
	check(Packs.missing.is_empty(), "missing " + str(Packs.missing.keys().slice(0, 5)))
	await review_fallback(app)
	view.queue_free()
	await process_frame
	await process_frame


## P3-DLS1 review: trailing newlines, the empty-names prepare and the art-only second
## prepare keeping the screen tables; then the fallback race.
func review_tables() -> void:
	check(FileAccess.get_file_as_string("res://scripts/web_packs.gd").ends_with("\n"), "web_packs.gd ends with a newline")
	check(FileAccess.get_file_as_string("res://tools/web/pack_inventory.py").ends_with("\n"), "pack_inventory.py ends with a newline")
	# (2) a screen prepare parses game/loading_map/pause; the art-only second prepare keeps them.
	check(await Packs.active.prepare(["game", "items", "modes", "cartoons", "loading_map", "pause", "actors", "actors_shared_art"], [], Actors.resolve_look_key), "round data prepare")
	check(Packs.layouts.has(&"game") and Packs.manifests.has(&"game") and Packs.layouts.has(&"loading_map") and Packs.layouts.has(&"pause"), "data prepare caches game, loading_map and pause tables")
	check(await Packs.active.prepare(["actors_r0_art"], [], Actors.resolve_look_key), "art prepare")
	check(Packs.layouts.has(&"game") and Packs.manifests.has(&"game") and Packs.layouts.has(&"loading_map") and Packs.layouts.has(&"pause"), "art-only second prepare keeps game, loading_map and pause tables")
	# (1) second round in one session: data and art mounted, all outfits covered, one look table new.
	var seat := {"robot": 7, "body": 1, "hat": 0}
	var new_looks: Array = Packs.looks_for([seat], Actors.resolve_look_key)
	check(not new_looks.is_empty() and new_looks.all(func(n): return manifest.has(n)), "new look tables exist: " + str(new_looks))
	for name in new_looks: Packs.mounted.erase(name)
	var ok_empty: Variant = await Packs.active.prepare([], [seat], Actors.resolve_look_key)
	var stuck: bool = paused or Packs.active.busy
	if stuck:
		paused = false
		Packs.active.busy = false
		Packs.active.hide()
	check(ok_empty == true and new_looks.all(func(n): return Packs.mounted.has(n)) and not stuck, "empty-names prepare mounts the new look tables and leaves the game running: ok=" + str(ok_empty) + " stuck=" + str(stuck))


func review_fallback(app) -> void:
	var old_swf = app._game_swf
	var old_current = app.current
	var fake := FakeSwf.new()
	root.add_child(fake)
	app._game_swf = fake
	app.current = &"playing"
	app._round_seats = [{"robot": 7, "body": 1, "hat": 0}]
	# (3a) a second caller waits for the fallback fetch already running.
	var pack1 := "look_r7_1_0_art"
	Packs.mounted.erase(pack1)
	app._fallback_art = [pack1]
	if app.get("_fallback_state") != null: app.set("_fallback_state", "idle")
	app._fetch_fallback_art()
	var got: Variant = await app._fetch_fallback_art()
	for frame in 10: await process_frame
	check(got == true and Packs.mounted.has(pack1), "fallback fetch waits for a fetch already running: got=" + str(got) + " mounted=" + str(Packs.mounted.has(pack1)))
	# (3b) a fetch started by a missing picture is awaited by the atlas watcher.
	Packs.mounted.erase("look_r7_-1_-1_art")
	app._fallback_art = ["look_r7_-1_-1_art"]
	if app.get("_fallback_state") != null: app.set("_fallback_state", "idle")
	app._on_art_missing("res://original/screens/game/actors/robot-00032.png")
	await process_frame
	var got2: Variant = await app._fetch_fallback_art()
	for frame in 10: await process_frame
	check(got2 == true and Packs.mounted.has("look_r7_-1_-1_art"), "fallback fetch joins the fetch a missing picture started: got=" + str(got2) + " mounted=" + str(Packs.mounted.has("look_r7_-1_-1_art")))
	# (3c) a failed fallback prepare must not open the loading screen.
	var fake2 := FakeSwf.new()
	fake2.fallback_ready = false
	root.add_child(fake2)
	app._game_swf = fake2
	app._round_seats = []
	app._fallback_art = ["p3_missing_art_pack"]
	if app.get("_fallback_state") != null: app.set("_fallback_state", "idle")
	app._watch_atlas_fallback()
	for frame in 40: await process_frame
	check(fake2.fallback_ready == false and app.get("_fallback_state") == "failed", "failed fallback leaves fallback_ready false: ready=" + str(fake2.fallback_ready) + " state=" + str(app.get("_fallback_state")))
	app._fallback_art = []
	if app.get("_fallback_state") != null: app.set("_fallback_state", "idle")
	app._game_swf = old_swf if is_instance_valid(old_swf) else null
	app.current = old_current
	fake.queue_free()
	fake2.queue_free()
	paused = false
	Packs.active.busy = false
	Packs.active.hide()


func coverage() -> void:
	var roster := {"human":{"robot":0},"a":{"robot":1},"b":{"robot":2},"c":{"robot":3}}
	var board := Board.new()
	# The round pack list comes from the seats and the mode (the same list App uses).
	var packs := Packs.round_packs(roster.values(), &"arcade", &"cinema")
	var roster_looks := Packs.looks_for(roster.values(), Actors.resolve_look_key)
	await Packs.active.prepare(packs + Packs.round_art(roster.values(), roster_looks, false), roster.values(), Actors.resolve_look_key)
	board.actor_art = Packs.actors
	var first := 0
	for name in packs + ["common", "title", "menu", "settings", "character", "birthday_party"] + roster_looks + Packs.round_art(roster.values(), roster_looks, true):
		first += int(manifest[name].bytes)
	print("Birthday Party default first play packs ", first)
	check(not files.has(GAME + "actors/actors.json"), "full actors table shipped")
	for name in ["controls", "powerups", "settings", "menu", "pause", "score", "game_over", "game_win", "cartoons",
			"loading_map", "character", "game", "items", "modes", "title", "modes_green_zone_art", "modes_pac_man_art",
			"game_art", "items_art", "cartoons_art", "actors_art", "actors_shared_art"]:
		check(manifest.has(name), name)
	# Data packs hold no pictures; art packs hold only pictures; every gameplay pack is split.
	for name in manifest:
		var data_pack: bool = name in ["game", "items", "cartoons", "actors", "modes"] or name.begins_with("look_") and not name.ends_with("_art")
		var art_pack: bool = name.ends_with("_art")
		if data_pack:
			for file in manifest[name]["files"]:
				check(not file.ends_with(".png") and not file.ends_with(".webp"), name + " data holds " + file)
		if art_pack:
			for file in manifest[name]["files"]:
				check(file.ends_with(".png") or file.ends_with(".webp"), name + " art holds " + file)
	check(manifest["actors"]["files"].size() == 1 and manifest["actors"]["files"][0].ends_with("index.json"), "actors data is the index")
	check(manifest["actors_art"]["files"].size() == 1789, "actors_art holds the effect art: " + str(manifest["actors_art"]["files"].size()))
	check(manifest["actors_shared_art"]["files"].size() == 14, "actors_shared_art holds the 14 shared robot frames")
	for cls in Packs.actors.robots:
		var clip: Dictionary = Packs.actors.robots[cls]
		for key in clip.looks:
			var name := "look_%s_%s" % [cls.get_slice("_", 1), key.replace("|", "_")]
			check(files.get(GAME + "actors/" + name + ".json") == name, cls + key)
	# Robot-only art: one pack per robot that has shared outfit frames, and only those.
	var robot_packs := []
	for name in manifest:
		if name.begins_with("actors_r"):
			robot_packs.append(int(name.substr(8).get_slice("_", 0)))
			for file in manifest[name]["files"]:
				check(file.ends_with(".png") and file.begins_with(GAME + "actors/robot-"), name + " " + file)
	robot_packs.sort()
	check(robot_packs == Packs.ROBOT_ART, "actors_r*_art packs match ROBOT_ART: " + str(robot_packs))
	# Mode art: the data manifest alone, Green Zone's flag and progress, Pac-Man's coins.
	check(manifest["modes"]["files"] == [GAME + "modes/manifest.json"], "modes holds only the manifest")
	check(manifest["modes_green_zone_art"]["files"].size() == 1086 and manifest["modes_pac_man_art"]["files"].size() == 22,
		"mode art partition 1086 + 22")
	for file in manifest["modes_green_zone_art"]["files"]:
		check(file.ends_with(".png") and files.get(file) == "modes_green_zone_art", file)
	for file in manifest["modes_pac_man_art"]["files"]:
		check(file.ends_with(".png") and files.get(file) == "modes_pac_man_art", file)
	check(Packs.round_packs([{"robot": 0}], &"arcade", &"cinema") == ["game", "items", "modes", "cartoons", "loading_map", "pause", "actors"], "arcade round packs")
	# Coverage from the sheet index: the baked table pins the atlas; recorded outfits fetch
	# no art pack, an uncovered outfit or robot fetches its own and the shared art.
	check(Packs.sheet_index() == "f1828cbc9be34efa25ec4815c95bd70517894120d9604c6832832db18b30eb8c", "sheet coverage pins the atlas index")
	check(Packs.coverage().get("actors_robots", []).map(func(x): return int(x)) == [2, 6, 7], "shared actors_art robots")
	check(Packs.coverage().get("looks", {}).size() == 8, "8 covered looks")
	var recorded := [{"robot": 0, "body": 0, "hat": 0}, {"robot": 1, "body": 0, "hat": 0}, {"robot": 6, "body": 0, "hat": 0}, {"robot": 3, "body": 0, "hat": 0}]
	check(Packs.round_art(recorded, Packs.looks_for(recorded, Actors.resolve_look_key), true) == [], "recorded outfits fetch no art")
	check(Packs.round_art(recorded, Packs.looks_for(recorded, Actors.resolve_look_key), false).size() == 16, "all art for 4 seats: 5 shared + 3 actors_r + 8 looks")
	var random := [{"robot": 0, "body": 2, "hat": 3}]
	var random_art := Packs.round_art(random, Packs.looks_for(random, Actors.resolve_look_key), true)
	check("look_r0_2_3_art" in random_art and "actors_r0_art" in random_art and "game_art" not in random_art and "actors_art" not in random_art and "actors_shared_art" not in random_art, "random robot 0 art: " + str(random_art))
	var shared := [{"robot": 6, "body": 1, "hat": 1}, {"robot": 2, "body": 0, "hat": 0}]
	var shared_art := Packs.round_art(shared, Packs.looks_for(shared, Actors.resolve_look_key), true)
	check("actors_shared_art" in shared_art and "look_r6_1_1_art" in shared_art and "look_r2_0_0_art" in shared_art and "actors_art" not in shared_art, "uncovered r6/r2 fetch the shared robot art, not the covered effects: " + str(shared_art))
	var r2_art := Packs.round_art([{"robot": 2, "body": 1, "hat": 1}], Packs.looks_for([{"robot": 2, "body": 1, "hat": 1}], Actors.resolve_look_key), true)
	check("actors_shared_art" in r2_art and "look_r2_1_1_art" in r2_art and "actors_r2_art" in r2_art and "game_art" not in r2_art and "actors_art" not in r2_art, "uncovered r2 fetches its look, shared robot art and not the covered effects: " + str(r2_art))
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
		if (name.begins_with("look_") and not name.ends_with("_art")) and not Packs.mounted.has(name):
			check(ProjectSettings.load_resource_pack(folder.path_join(manifest[name].name)), name)
		elif name.begins_with("look_") and name.ends_with("_art") and not Packs.mounted.has(name):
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
					var art := Packs.round_art([seat], looks, true)
					var chosen: Array = Packs.round_packs([seat], mode, &"cinema") + looks + art + ["common"]
					var held := {}
					var named := {}
					for pack in chosen:
						check(manifest.has(pack), "seat %s r%d %d|%d pack %s" % [mode, r, b, h, pack])
						for file in manifest[pack]["files"]:
							held[file] = true
							if tables.has(file):
								for ref in tables[file]: named[GAME + ref] = true
					# Pictures of art packs the sheets cover may stay on the server.
					var covered := {}
					for pack in Packs.round_art([seat], looks, false):
						if not art.has(pack):
							for file in manifest[pack]["files"]: covered[file] = true
					for ref in named:
						check(held.has(ref) or covered.has(ref), "seat %s r%d %d|%d names %s" % [mode, r, b, h, ref])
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
			check(owner in [look, look + "_art", "actors", "actors_art", "actors_shared_art", "common"] or owner.begins_with("actors_r"), look + " " + value)
