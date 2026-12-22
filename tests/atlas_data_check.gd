extends SceneTree
## Renderer parity oracle and test-only drawer. See tools/art_pipeline/README.md.
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
const Cartoon = preload("res://scripts/ui/game_end_cartoon.gd")
const Actors = preload("res://scripts/ui/game_actors.gd")
const WebPacks = preload("res://scripts/web_packs.gd")
const Game = preload("res://scripts/game.gd")
const SCRATCH := "res://.scratch/P2-ATD1/"
const PX := 3.0

class Board extends RefCounted:
	var actor_art: Dictionary

class LoopProbe extends Node2D:
	var moves := {}
	var images := {}
	func move_node(path, m):
		moves[path] = Actors._m(m)
	func set_node_art(path, piece):
		images[path] = piece
	func set_node_offset(_path, _color):
		pass

class EndingProbe extends Node2D:
	var frame := 0
	var image := {}
	func add_ui_child(_path):
		return 1
	func prefetch(_piece):
		pass
	func add_node(_entry):
		pass
	func set_node_art(_path, piece, number):
		frame = number
		image = piece
	func remove_node(_path):
		image = {}
	func remove_ui_child(_path):
		pass

var game: String
var folder: String
var temporary := false
var index: Dictionary
var source: Dictionary
var manifest: Dictionary
var store: Store
var screen := Screen.new()
var probe := LoopProbe.new()
var actors: Actors
var seen := {}
var reads := 0
var errors := []
var stats := {"actor_frames": 0, "robot_frames": 0, "look_checks": 0, "attachments": 0,
	"actor_sprites": 0, "max_error": 0.0, "masks": 0, "transparent_webp": 0, "dirty_webp": 0}


func _initialize():
	_run.call_deferred()


func _check(ok: bool, message: String):
	if not ok:
		errors.append(message)
		if errors.size() <= 5:
			printerr(message)


func _read(path: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(path))


func _prepare() -> bool:
	var pack := OS.get_environment("ATLAS_PACK")
	if pack == "":
		pack = ProjectSettings.globalize_path("res://original")
		if not DirAccess.dir_exists_absolute(pack):
			pack = "/Users/eiji/Github/projectstar/original"
	game = pack.path_join("screens/game/")
	if not FileAccess.file_exists(game + "actors/actors.json"):
		print("SKIPPED atlas_data_check: missing original pack at ", game)
		return false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(SCRATCH))
	folder = ProjectSettings.globalize_path(SCRATCH + "work/")
	if not FileAccess.file_exists(folder + "index.json"):
		folder = ProjectSettings.globalize_path(SCRATCH + "tmp-%s/" % OS.get_process_id())
		if DirAccess.dir_exists_absolute(folder):
			_check(false, "temporary path already exists " + folder)
			return false
		temporary = true
		var output := []
		var code := OS.execute("python3", ["-B", "tools/art_pipeline/atlas.py", "--pack", pack,
			"--godot", OS.get_executable_path(), "--out", folder, "--tier", "3:rgba"], output, true)
		_check(code == 0, str(output))
		if code != 0:
			return false
	index = _read(folder + "index.json")
	manifest = _read(game + "manifest.json")
	source = _read(game + "actors/actors.json")
	store = Store.new(index, _provide)
	var board := Board.new()
	board.actor_art = source
	actors = Actors.new(probe, board)
	screen.screen_name = &"game"
	screen._px = PX
	Screen.frame_locked = true
	return true


func _run():
	if _prepare():
		_check(index.version == 1, "atlas version")
		_dependencies()
		await _loading()
		_robots()
		_shared()
		_screen_data()
		_round_clips()
		_check(stats.robot_frames > 0 and stats.attachments > 0 and stats.look_checks > 0, "empty robot coverage")
		_check(seen.size() == index.sprites.size(), "sprite coverage %d/%d" % [seen.size(), index.sprites.size()])
		_check(store.data.missing.is_empty(), "missing " + str(store.data.missing))
		if errors.is_empty():
			_lossless()
		if errors.is_empty():
			for tier in index.tiers:
				if tier.format in ["astc", "rgba"]:
					await _independent(tier)
		stats.counterexamples = errors
		stats.sheets_read = reads
		print(JSON.stringify(stats).left(500))
		if errors.is_empty() and "--render" in OS.get_cmdline_user_args():
			_check(DisplayServer.get_name() != "headless", "render needs a display")
			if errors.is_empty():
				await _render()
		_release()
		if stats.actor_sprites > 0:
			FileAccess.open(SCRATCH + "registration.json", FileAccess.WRITE).store_string(JSON.stringify(stats, "  "))
		if errors.is_empty():
			print("PASS atlas_data_check")
	screen.free()
	probe.free()
	if temporary and DirAccess.dir_exists_absolute(folder):
		for file in DirAccess.get_files_at(folder):
			DirAccess.remove_absolute(folder + file)
		DirAccess.remove_absolute(folder)
	quit(0 if errors.is_empty() else 1)


func _dependencies():
	var base := "res://scripts/art/atlas/"
	for file in DirAccess.get_files_at(base):
		if not file.ends_with(".gd"):
			continue
		var text := FileAccess.get_file_as_string(base + file).to_lower()
		for forbidden in ["swf", "game_actors", "game_board", "by_path", "add_child", "node", "instance", "scripts/ui"]:
			_check(not text.contains(forbidden), "atlas dependency " + forbidden)


func _provide(file: String) -> PackedByteArray:
	reads += 1
	return FileAccess.get_file_as_bytes(folder + file)


func _loading():
	var tier := store.select_tier(PX, ["rgba"])
	_check(tier.scale == PX, "lossless tier")
	var formats := ["astc", "webp", "rgba"]
	_check(store.select_tier(100, formats).scale == PX, "largest tier")
	for t in index.tiers:
		if t.format == "astc":
			_check(store.select_tier(t.scale, formats).format == "astc", "preferred tier")
			var file: String = t.sheets.keys()[0]
			var budget := Store.budget(t, file)
			_check(budget.vfs == budget.gpu and budget.gpu == int(t.side*t.side), "ASTC payload")
			_check(Store.decode(t, FileAccess.get_file_as_bytes(folder + file)).get_format() == Image.FORMAT_ASTC_4x4, file)
		if t.format == "webp":
			_check(store.select_tier(1.0, ["webp","rgba"]).format == "webp", "capability fallback")
			for file in t.sheets:
				_webp(t, file)
			_check(stats.transparent_webp > 0, "no transparent WebP samples")
	for group in tier.groups:
		_check(store.request(group, PX, ["rgba"]), group)
		_check(not store.ready(group), "premature " + group)
	_check(store.fallbacks.size() == tier.groups.size(), "fallback record")
	if index.tiers.size() > 1:
		_check(not store.request("shared", 1.0, formats), "mixed retained tiers")
	_check(store.retain("shared"), "retain")
	store.release("shared")
	for i in tier.sheets.size() + 1:
		await process_frame
		var before := reads
		store.pump()
		_check(not store.pump() and reads - before <= 1, "upload budget")
	for group in tier.groups:
		_check(store.ready(group), "unavailable " + group)
	_check(reads == tier.sheets.size(), "duplicate or missing upload")
	var bad := Store.new(index, func(_file): return PackedByteArray())
	_check(bad.request("r0", PX, ["rgba"]), "request")
	_check(not bad.pump() and not bad.ready("r0") and bad.data.missing.size() == 1, "failed provider")
	bad.release("r0")
	_check(not bad.ready("r0"), "released")


func _release():
	# The arena and actors can reference the same pixels on a shared sheet.
	var tier := store.select_tier(PX, ["rgba"])
	store.release("shared")
	_check(not store.ready("shared") and store.ready("game"), "shared release")
	for id in index.sprites:
		if index.sprites[id].group == "game":
			for part in store.sprite(id).parts:
				_check(part.texture != null, "lost retained sheet " + id)
	for group in tier.groups:
		store.release(group)
	_check(store._textures.is_empty(), "unreleased textures")


func _webp(tier: Dictionary, file: String):
	var bytes := FileAccess.get_file_as_bytes(folder + file)
	var raw := Image.new()
	_check(raw.load_webp_from_buffer(bytes) == OK, file)
	raw.convert(Image.FORMAT_RGBA8)
	var before := raw.get_data().to_int32_array()
	var after := Store.decode(tier, bytes).get_data().to_int32_array()
	var dirty := 0
	var transparent := 0
	for i in before.size():
		if (before[i] & 0xff000000) == 0:
			transparent += 1
			if before[i] != 0:
				dirty += 1
			if after[i] != 0:
				_check(false, "WebP RGB at alpha zero " + file)
				return
		elif before[i] != after[i]:
			_check(false, "WebP changed visible pixel " + file)
			return
	stats.transparent_webp += transparent
	stats.dirty_webp += dirty


## Compare every lossless region before interpreting any filtered differences.
## Only keep one full CPU sheet at a time.
func _lossless():
	var tier := store.select_tier(PX, ["rgba"])
	var by_sheet := {}
	for rec in index.sprites.values():
		if rec.tile == "":
			continue
		for part in tier.tiles[rec.tile].parts:
			by_sheet.get_or_add(part.sheet, []).append([rec, part])
	stats.regions = 0
	for file in by_sheet:
		var image := Store.decode(tier, FileAccess.get_file_as_bytes(folder + file))
		for pair in by_sheet[file]:
			var rec: Dictionary = pair[0]
			var part: Dictionary = pair[1]
			var r: Array = part.region
			var src := Screen._decode(game + rec.file)
			src.convert(Image.FORMAT_RGBA8)
			var offset := Vector2i(rec.trim[0] + part.offset[0], rec.trim[1] + part.offset[1])
			var expected := src.get_region(Rect2i(offset, Vector2i(r[2], r[3])))
			var actual := image.get_region(Rect2i(r[0], r[1], r[2], r[3]))
			_check(expected.get_data() == actual.get_data(), "lossless texels " + rec.file)
			stats.regions += 1


func _record(piece: Dictionary, node: Node2D = null) -> Dictionary:
	var rec := {"entry": {}, "art": [], "offset": Vector2.ZERO, "static": Transform2D.IDENTITY,
		"track_index": PackedInt32Array(), "node": node}
	# Use the existing external-pack seam to bypass the res:// existence
	# check, then route the very same record to its absolute PNG on disk.
	WebPacks.test_root = game
	var art := screen._add_art(rec, piece, 0, 0)
	WebPacks.test_root = ""
	art.file = game + piece.file
	return rec


func _id(piece: Dictionary) -> String:
	for id in store.data.source(piece.file):
		var rec: Dictionary = index.sprites[id]
		if rec.origin == piece.pixel_origin and rec.at == piece.get("at") and rec.scale == piece.scale:
			return id
	_check(false, "no registration " + piece.file)
	return ""


func _registration(piece: Dictionary, id: String):
	if seen.has(id):
		return
	seen[id] = true
	var record: Dictionary = index.sprites[id]
	var actor: bool = piece.file.begins_with("actors/")
	if actor:
		stats.actor_sprites += 1
	var art: Dictionary = _record(piece).art[0]
	var fit := Screen._fit_of(art, piece.scale)
	_check(fit.pads == [Vector2.ZERO, Vector2.ZERO], "unexpected padding")
	var sprite := store.sprite(id)
	_check(sprite.space == ("local" if piece.has("at") else "stage"), piece.file)
	var trim := Vector2(record.trim[0], record.trim[1])
	var error := 0.0
	for point in [Vector2.ZERO, Vector2(art.size.x, 0), Vector2(0, art.size.y), art.size]:
		var expected: Vector2 = fit.transform * point
		error = maxf(error, expected.distance_to(sprite.transform * (point - trim)))
	if not sprite.parts.is_empty():
		var tile: Dictionary = store.select_tier(PX, ["rgba"]).tiles[record.tile]
		for i in sprite.parts.size():
			var part: Dictionary = sprite.parts[i]
			var offset: Array = tile.parts[i].offset
			var at := trim + Vector2(offset[0], offset[1])
			for p in [Vector2.ZERO, part.region.size]:
				var expected: Vector2 = fit.transform * (at + p)
				error = maxf(error, expected.distance_to(part.transform * p))
			_check(part.texture != null and Rect2(Vector2.ZERO, part.texture.get_size()).encloses(part.region), id)
	else:
		_check(not Screen._image(art.file).get_used_rect().has_area(), "missing visible " + id)
	if actor and error > stats.max_error:
		stats.max_error = error
		stats.worst = piece.file
	_check(error <= 0.01, "%s error %.8f" % [piece.file, error])


func _robots():
	for robot in Game.DEFAULT_ROBOTS:
		for name: String in source.robots:
			if not name.begins_with("_r%d_" % robot):
				continue
			var clip: Dictionary = source.robots[name]
			for cloth in range(-1, int(clip.body_frames) + 3):
				for hat in range(-1, int(clip.hat_frames) + 3):
					var key := Actors.resolve_look_key(clip, cloth, hat)
					_check(key == store.data.resolve_look_key(name, cloth, hat), name + " look " + key)
					stats.look_checks += 1
			_check(index.robots[name].body_frames == clip.body_frames and index.robots[name].hat_frames == clip.hat_frames, name)
			_check(clip.frames == index.clips[name].total and clip.next == index.clips[name].next, name)
			for f in range(1, int(clip.frames)+1):
				var view := {"class": name, "frame": f, "cloth": 0, "hat": 0, "loop_age": f}
				var piece := actors._robot_art(view)
				var row := store.data.robot_frame(name, f)
				_check(row.hand.distance_to(actors._hand(view)) <= 0.01, name + " hand")
				_match(piece, row, name)
				stats.robot_frames += 1
				view.loop_count = piece.get("loops", []).size()
				_check(view.loop_count == row.attachments.size(), name + " loops")
				probe.moves.clear()
				probe.images.clear()
				actors._show_loops(view, "", Transform2D.IDENTITY, piece, Color.WHITE)
				for i in view.loop_count:
					var path := "/~loop%d" % i
					var attachment: Dictionary = row.attachments[i]
					_check(attachment.clip == "loop_art:" + piece.loops[i].art, name)
					_check(attachment.transform.is_equal_approx(probe.moves[path]), name + " attachment")
					var frame := (f - 1) % int(index.clips[attachment.clip].total) + 1
					var loop := store.data.frame(attachment.clip, frame)
					_check(loop.sprite == _id(probe.images[path]), name + " loop frame")
					stats.attachments += 1


func _match(piece: Dictionary, row: Dictionary, name: String):
	stats.actor_frames += 1
	if piece.is_empty():
		_check(not row.has("sprite"), name + " empty")
		return
	var id := _id(piece)
	_check(row.sprite == id, name + " " + piece.file)
	_registration(piece, id)
	if piece.has("times_at"):
		var at := Actors._m(piece.times_at).affine_inverse() * Actors._m(piece.at)
		_check(at.is_equal_approx(row.counter), "counter")
	if piece.has("frames"):
		_check(row.tracks.size() == piece.frames.size(), name + " tracks")
		for path: String in piece.frames:
			var key := path.trim_prefix("/").replace("fire_Play", "flame").replace("@", "").replace("/", ".")
			_check(row.tracks.get("root" if key == "" else key) == piece.frames[path], name + " " + key)


func _table(name: String, frames: Dictionary):
	var clip: Dictionary = index.clips[name]
	_check(frames.size() == clip.frames.size() and frames.size() == int(clip.total), name + " total")
	for key in frames:
		_match(frames[key], store.data.frame(name, key), name + " " + key)


func _shared():
	for bucket in ["played", "still", "loop_art"]:
		for name in source[bucket]:
			_table(bucket + ":" + name, source[bucket][name])
	for name in source.loops:
		_check(index.clips["loops:" + name].periods == source.loops[name].periods, name)
		_table("loops:" + name, source.loops[name].frames)
	for name in source.nested:
		for key in source.nested[name]:
			_table("nested:" + name + ":" + key, source.nested[name][key])
	var weapons: Dictionary = source.weapons
	for bucket in ["held", "play"]:
		for name in weapons[bucket]:
			_table("weapons:" + bucket + ":" + name, weapons[bucket][name].images)
	for name in weapons.played:
		_table("weapons:played:" + name, weapons.played[name])
	for name in weapons.aged:
		for key in weapons.aged[name]:
			_table("weapons:aged:" + name + ":" + key, weapons.aged[name][key])
	for bucket in ["digits", "times"]:
		_table("weapons:" + bucket, weapons[bucket])
	for name in source.effects.clips:
		_table("effects:" + name, source.effects.clips[name].images)
	_check(index.bounds == weapons.bounds and index.hand2 == source.effects.hand2, "bounds or hand2")


func _round_clips():
	var items: Dictionary = _read(game + "items/items.json").items
	actors._item_art = items
	stats.item_rows = 0
	stats.cartoon_rows = 0
	for kind in items:
		var name: String = "items:" + kind
		var data: Dictionary = items[kind]
		var frames := {}
		for i in data.bitmaps.size():
			frames[str(i)] = data.bitmaps[i]
		_round_table(name, "shared", frames, frames.size())
		stats.item_rows += frames.size()
		_check(index.clips.get(name, {}).get("cycle") == data.cycle, name + " cycle")
		# PixelClip.playArr holds the first bitmap for four callbacks. Check
		# the initial blank, every change, and wrap with the live selector.
		var view := {"kind": kind, "shown": -1, "item": {"path": name}}
		for age in range(0, int(data.cycle) * 4 + 2):
			view.age = age
			actors._play_arr(view)
			if age == 0:
				_check(not probe.images.has(name), name + " early bitmap")
				continue
			var key := floori((age - 1) / 4.0) % int(data.cycle)
			_check(view.shown == key and probe.images.get(name) == data.bitmaps[key], name + " age " + str(age))

	var cartoons: Dictionary = _read(game + "cartoons/cartoons.json").cartoons
	for kind in cartoons:
		var name: String = "cartoons:" + kind
		var data: Dictionary = cartoons[kind]
		_round_table(name, name, data.frames, int(data.total_frames))
		stats.cartoon_rows += data.frames.size()
	var display := EndingProbe.new()
	var ending := Cartoon.new(display, "host/hud")
	ending._art = cartoons
	for outcome in [&"won", &"lost"]:
		for timed_out in [false, true]:
			var kind := "timeUpCartoon" if timed_out else ("winCartoon" if outcome == &"won" else "loseCartoon")
			var state := {"round_stage": &"ending", "pending_outcome": outcome, "ending_timed_out": timed_out}
			for tick in int(Cartoon.ENDING_TICKS) + 1:
				state.ending_progress = tick / Cartoon.ENDING_TICKS
				ending.update(state)
				var f := Cartoon.frame_at(tick, int(cartoons[kind].total_frames))
				_check(ending.cartoon_name() == kind and display.frame == f and
					display.image == cartoons[kind].frames[str(f)], kind + " tick " + str(tick))
			ending.update({})
			_check(ending.path().is_empty() and display.image.is_empty(), kind + " teardown")
	display.free()


func _round_table(name: String, group: String, frames: Dictionary, total: int):
	var clip: Dictionary = index.clips.get(name, {})
	_check(clip.get("total") == total and clip.get("frames", {}).size() == frames.size(), name + " total")
	for key in frames:
		var piece: Dictionary = frames[key]
		var row := store.data.frame(name, key)
		if piece.is_empty():
			_check(not row.has("sprite"), name + " empty " + key)
			continue
		var id := _id(piece)
		_check(row.get("sprite") == id, name + " frame " + key)
		if id.is_empty():
			continue
		var rec: Dictionary = index.sprites[id]
		_check(rec.group == group and rec.size == piece.pixel_size, piece.file)
		_registration(piece, id)


## Pin the active groups and load one ending at a time. Check all sheet
## references, including split tiles, through the real byte provider.
func _independent(tier: Dictionary):
	var lazy := Store.new(index, _provide)
	var endings := []
	var active := {}
	for group: String in tier.groups:
		if group.begins_with("cartoons:"):
			endings.append(group)
			continue
		_check(lazy.request(group, tier.scale, [tier.format]), group)
		for file in tier.groups[group]:
			active[file] = true
	var start := reads
	for i in active.size() + 1:
		await process_frame
		lazy.pump()
	_check(reads - start == active.size() and lazy._textures.size() == active.size(), "active reads")
	_check(endings.size() == 3 and lazy.ready("shared"), "ending groups")
	_check_tier(lazy, tier, "shared")
	for group in endings:
		_check(not lazy.ready(group) and lazy.request(group, tier.scale, [tier.format]), group)
		_check(not lazy.ready(group), group + " premature")
		for i in tier.groups[group].size() + 1:
			await process_frame
			lazy.pump()
		_check(lazy.ready(group), group + " unavailable")
		for other in endings:
			_check(lazy.ready(other) == (other == group), other + " isolation")
		_check_tier(lazy, tier, group)
		lazy.release(group)
		_check(not lazy.ready(group) and lazy._textures.size() == active.size(), group + " release")
		for file in active:
			_check(lazy._textures.has(file), "lost " + file)
	for group in tier.groups:
		if group not in endings:
			_check(lazy.ready(group), "lost " + group)
			lazy.release(group)
	_check(lazy.data.missing.is_empty() and lazy._textures.is_empty(), "lazy load or release")


func _check_tier(lazy: Store, tier: Dictionary, group: String):
	# Compare unpadded stage geometry, compensating for both rounded axes.
	for id in index.sprites:
		var rec: Dictionary = index.sprites[id]
		if rec.group != group:
			continue
		var sprite := lazy.sprite(id)
		_check(not sprite.is_empty(), "unavailable sprite " + id)
		if rec.tile == "" or sprite.is_empty():
			continue
		var tile: Dictionary = tier.tiles[rec.tile]
		var unit := Vector2(rec.trim[2], rec.trim[3]) / Vector2(tile.size[0], tile.size[1])
		var origin := Vector2(rec.origin[0] + rec.trim[0], rec.origin[1] + rec.trim[1])
		var inverse := Actors._m(rec.at).affine_inverse()
		for i in sprite.parts.size():
			var part: Dictionary = sprite.parts[i]
			var offset: Array = tile.parts[i].offset
			for point in [Vector2.ZERO, part.region.size]:
				var pixel: Vector2 = origin + (Vector2(offset[0], offset[1]) + point) * unit
				var error: float = (inverse * (pixel / float(rec.scale))).distance_to(part.transform * point)
				stats.tier_error = maxf(error, stats.get("tier_error", 0.0))
				_check(error <= 0.01, "%s %s error %.8f" % [tier.format, rec.file, error])


func _screen_data():
	for bucket in ["tiles", "features"]:
		for key in manifest[bucket]:
			var piece: Dictionary = manifest[bucket][key]
			var id := _id(piece)
			_check(store.data.frame("game:" + bucket, key).sprite == id, key)
			_registration(piece, id)
	for piece in manifest.pieces.values():
		_registration(piece, _id(piece))
	for frames in manifest.frames.values():
		for piece in frames.values():
			_registration(piece, _id(piece))
	var hits := {}
	for n in _read("res://scenes/swf/game.json").nodes:
		if n.has("action") and n.get("kind") != "text":
			for piece in manifest.frames[n.path].values():
				hits[piece.file] = _id(piece)
	_check(hits.size() == index.masks.size() and not hits.is_empty(), "hit coverage")
	for file in hits:
		var image := Screen._image(game + file)
		for y in image.get_height():
			for x in image.get_width():
				if store.data.hit(hits[file], Vector2i(x,y)) != (image.get_pixel(x,y).a >= 0.5):
					_check(false, "hit mask " + file)
					return
		stats.masks += 1


## A single 3x stage. Lay samples on the arena using their source extents.
## Only the test harness chooses the crop grid and the shared actor transforms.
func _render():
	var arena: Dictionary = manifest.pieces.values()[0]
	var size := Vector2i(arena.pixel_size[0], arena.pixel_size[1])
	var samples := [
		["down", "_r0_Down", 1], ["blink", "_r0_Down", 2], ["left", "_r1_Left", 2], ["ride", "_r6_Car_Right", 1],
		["death", "_r3_Dead", 1], ["weapon", "weapons:held:lasergun_Right", 1],
		["bomb", "played:bomb0", 0], ["blast", "nested:exp0:1", 1],
		["effect", "effects:invincibityPlay", 1],
		["left-base", "_r1_Left", 2], ["ride-base", "_r6_Car_Right", 1]]
	var crops := {"scene": Rect2i(Vector2i.ZERO, size)}
	var view := SubViewport.new()
	view.size = size
	view.transparent_bg = true
	root.add_child(view)
	var renders := []
	for use_atlas in [false, true]:
		var stage := Node2D.new()
		stage.scale = Vector2.ONE * PX
		view.add_child(stage)
		var base := Transform2D(0.0, -Vector2(arena.pixel_origin[0], arena.pixel_origin[1]) / PX)
		if use_atlas:
			_draw(stage, _id(arena), base)
		else:
			_reference(stage, arena, base)
		var cell := Vector2i.ZERO
		var height := 0
		for sample in samples:
			var name: String = sample[1]
			var f: int = sample[2]
			var piece: Dictionary
			var view_state := {"class": name, "cloth": 0, "hat": 0, "frame": f, "loop_age": f}
			if name.begins_with("_r"):
				piece = actors._robot_art(view_state)
			elif name.begins_with("weapons"):
				piece = source.weapons.held.lasergun_Right.images[str(f)]
			elif name.begins_with("played"):
				piece = source.played.bomb0[str(f)]
			elif name.begins_with("nested"):
				piece = actors._exp(1, f)
			else:
				piece = source.effects.clips.invincibityPlay.images[str(f)]
			var extent := Vector2i(piece.pixel_size[0], piece.pixel_size[1])
			if cell.x + extent.x > size.x:
				cell.x = 0
				cell.y += height
				height = 0
			height = maxi(height, extent.y)
			crops[sample[0]] = Rect2i(cell, extent)
			var shift := Vector2(cell) - Vector2(piece.pixel_origin[0], piece.pixel_origin[1])
			var at := Transform2D(0.0, shift / PX) * Actors._m(piece.at)
			var base_only: bool = sample[0].ends_with("-base")
			if use_atlas:
				_draw_frame(stage, name, f, at, base_only)
			else:
				_reference(stage, piece, at)
				if base_only:
					piece = piece.duplicate()
					piece.erase("loops")
				view_state.loop_count = piece.get("loops", []).size()
				actors._show_loops(view_state, "", at, piece, Color.WHITE)
				for i in view_state.loop_count:
					var path := "/~loop%d" % i
					_reference(stage, probe.images[path], probe.moves[path])
			cell.x += extent.x
		view.render_target_update_mode = SubViewport.UPDATE_ONCE
		await process_frame
		RenderingServer.force_draw(false)
		renders.append(view.get_texture().get_image())
		stage.free()
	view.free()
	_compare(renders, crops)


func _reference(stage: Node2D, piece: Dictionary, at: Transform2D):
	var parent := Node2D.new()
	parent.transform = at
	stage.add_child(parent)
	var rec := _record(piece, parent)
	_check(screen._ensure_state(rec.art[0]) == &"ready" and screen._place(rec, 0), piece.file)


## Candidate drawer. No source records, timing engine or reference calls.
func _draw_frame(stage: Node2D, name: String, f: int, at: Transform2D, base_only: bool):
	var frame := store.data.frame(name, f)
	_draw(stage, frame.sprite, at)
	if base_only:
		return
	for attachment in frame.attachments:
		var loop := store.data.frame(attachment.clip, f)
		_draw(stage, loop.sprite, at * attachment.transform, true)


func _draw(stage: Node2D, id: String, at: Transform2D, allow_empty := false):
	var sprite := store.sprite(id)
	_check(allow_empty or not sprite.parts.is_empty(), "empty comparison crop " + id)
	for part in sprite.parts:
		var image := Sprite2D.new()
		image.centered = false
		image.texture = part.texture
		image.region_enabled = true
		image.region_rect = part.region
		image.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		var material := CanvasItemMaterial.new()
		material.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
		image.material = material
		image.transform = at * part.transform
		stage.add_child(image)


func _compare(renders: Array, crops: Dictionary):
	var archive := ZIPPacker.new()
	_check(archive.open(SCRATCH + "compare") == OK, "open comparison")
	var metrics := {}
	for name in crops:
		var rect: Rect2i = crops[name]
		var a: Image = renders[0].get_region(rect)
		var b: Image = renders[1].get_region(rect)
		_check(a.get_used_rect().has_area() and b.get_used_rect().has_area(), "blank " + name)
		_zip(archive, name + "-source.png", a.save_png_to_buffer())
		_zip(archive, name + "-atlas.png", b.save_png_to_buffer())
		var left := a.get_data()
		var right := b.get_data()
		var peak := 0
		var total := 0
		var changed := 0
		if left != right:
			for i in range(0, left.size(), 4):
				var pixel := 0
				for j in 4:
					var delta := absi(left[i+j] - right[i+j])
					total += delta
					pixel = maxi(pixel, delta)
				peak = maxi(peak, pixel)
				changed += int(pixel > 0)
		metrics[name] = {"width": rect.size.x, "height": rect.size.y,
			"changed": changed, "max": peak, "mae": float(total)/left.size()}
		print(name, " ", metrics[name])
	_zip(archive, "manifest.json", JSON.stringify(metrics, "  ").to_utf8_buffer())
	_check(archive.close() == OK, "close comparison")


func _zip(archive: ZIPPacker, file: String, bytes: PackedByteArray):
	_check(archive.start_file(file) == OK and archive.write_file(bytes) == OK and archive.close_file() == OK, file)
