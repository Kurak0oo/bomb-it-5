extends SceneTree
## Builds scripts/art/atlas/sheet_coverage.json from a baked atlas index and the original
## game tables: which art packs' pictures the sheets hold, and which robot outfits.
## Run: godot --headless --path . --script res://tools/web/sheet_coverage.gd -- <index> <original> <out>

var index: Dictionary
var checks := 0


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 3:
		printerr("usage: sheet_coverage.gd <atlas-index> <original-dir> <out.json>")
		quit(2)
		return
	var raw := FileAccess.get_file_as_bytes(args[0]).decompress_dynamic(32 << 20, FileAccess.COMPRESSION_DEFLATE)
	index = bytes_to_var(raw)
	if not index is Dictionary or not index.get("sprites") is Dictionary or not index.get("sources") is Dictionary:
		printerr("not an atlas index")
		quit(1)
		return
	var original := args[1].path_join("screens/game")
	var game: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(original.path_join("manifest.json")))
	var items: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(original.path_join("items/items.json")))
	var cartoons: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(original.path_join("cartoons/cartoons.json")))
	var actors: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(original.path_join("actors/actors.json")))
	var packs := {
		"game_art": covered_all(game),
		"items_art": covered_all(items),
		"cartoons_art": covered_all(cartoons),
	}
	var non_robot := actors.duplicate()
	non_robot.erase("robots")
	packs["actors_art"] = covered_all(non_robot)
	# Robots whose frames are shared between robots stay in actors_art.
	var owner_of := {}
	var robot_keys := {}
	var robot_pieces := {}
	for clip_name: String in actors.robots:
		var robot := int(clip_name.split("_")[1].lstrip("r"))
		var clip: Dictionary = actors.robots[clip_name]
		robot_keys[robot] = robot_keys.get(robot, {})
		for key: String in clip.looks:
			robot_keys[robot][key] = true
		for file: String in files_in(clip):
			owner_of[file] = owner_of.get_or_add(file, {})
			owner_of[file][robot] = true
	for clip_name: String in actors.robots:
		var robot := int(clip_name.split("_")[1].lstrip("r"))
		var clip: Dictionary = actors.robots[clip_name]
		for key: String in clip.looks:
			var name := "look_r%d_%s" % [robot, key.replace("|", "_")]
			robot_pieces[name] = robot_pieces.get_or_add(name, [])
			collect(clip.looks[key], robot_pieces[name])
	var actors_robots := {}
	for file: String in owner_of:
		if owner_of[file].size() > 1:
			for robot in owner_of[file]: actors_robots[int(robot)] = true
	var looks := {}
	var look_count := 0
	for name: String in robot_pieces:
		look_count += 1
		var ok := true
		for piece in robot_pieces[name]:
			if not piece_ok(piece):
				ok = false
				break
		if ok: looks[name] = true
	var robots_sorted := actors_robots.keys()
	robots_sorted.sort()
	var out := {"index": args[0].get_file(), "packs": packs, "actors_robots": robots_sorted, "looks": looks}
	var f := FileAccess.open(args[2], FileAccess.WRITE)
	f.store_string(JSON.stringify(out, " ", true) + "\n")
	f.close()
	print("coverage index ", out.index, " packs ", packs, " actors_robots ", robots_sorted)
	print("covered looks ", looks.size(), " of ", look_count, " pieces checked ", checks)
	quit(0 if packs.values().all(func(v): return v is bool) else 1)


## Every picture a JSON table names (a dictionary carrying a file and its registration).
func covered_all(value: Variant) -> bool:
	var pieces: Array = []
	collect(value, pieces)
	for piece in pieces:
		if not piece_ok(piece):
			var file: String = piece.get("file", "?")
			if checks < 40: printerr("not covered: ", JSON.stringify(piece).left(200))
			return false
	return true


func collect(value: Variant, out: Array) -> void:
	if value is Dictionary:
		if value.get("file") is String:
			if String(value.file).ends_with(".png"):
				out.append(value)
				checks += 1
			return
		for key in value: collect(value[key], out)
	elif value is Array:
		for child in value: collect(child, out)


func files_in(value: Variant) -> Array:
	var pieces: Array = []
	collect(value, pieces)
	var files := {}
	for piece in pieces: files[piece.file] = true
	return files.keys()


func piece_ok(piece: Dictionary) -> bool:
	var file: String = piece.get("file", "")
	if not index.sources.has(file): return false
	var origin = piece.get("pixel_origin")
	var scale = piece.get("scale")
	var at = piece.get("at")
	var size = piece.get("pixel_size")
	for id: String in index.sources[file]:
		var rec: Dictionary = index.sprites.get(id, {})
		if rec.get("origin") == origin and rec.get("scale") == scale and rec.get("at") == at and rec.get("size") == size:
			return true
	return false
