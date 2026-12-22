extends SceneTree
## Run after screen_atlas.py --out .scratch/screens, or pass the output directory after --.
## This oracle reads genuine SwfScreen records before fitting or starting the warm queue.
const Preview = preload("res://scripts/ui/controls_preview.gd")
const Guide = preload("res://scripts/ui/settings_guide_page.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const Data = preload("res://scripts/art/atlas/atlas_data.gd")
const App = preload("res://scripts/app.gd")
const Tip = preload("res://scripts/ui/unlock_tip_screen.gd")
const Unlock = preload("res://scripts/ui/unlock_cloth_data.gd")
const Events = preload("res://scripts/ui/swf_events.gd")
const Save = preload("res://scripts/save_store.gd")
const SCREENS := ["title", "menu", "settings", "character", "loading_map", "pause",
	"score", "controls", "powerups", "game_over", "game_win"]

var folder := "res://.scratch/screens"
var data: Data
var failures := 0
var stats := {"max_error": 0.0, "uses": {}, "buttons": 0, "solid": 0, "gaps": 0,
	"heads": 0, "phone": 0, "tips": 0, "uploads": 0, "parts": 0}
var last_frame := -1
var tested_masks := {}


func _settings():
	var preview := Preview._load()
	var tiles: Dictionary = preview.tiles.duplicate()
	tiles["floor"] = preview.floor
	stats.preview = 0
	for key in tiles:
		var piece: Dictionary = tiles[key]
		var file: String = "game/" + piece.file
		var ids := data.source(file).filter(func(id):
			var r: Dictionary = data.index.sprites[id]
			return r.at == piece.at and r.scale == piece.scale and r.origin == piece.pixel_origin and r.size == piece.pixel_size)
		_check(ids.size() == 1 and data.index.sprites[ids[0]].group == "settings:preview", file)
		stats.preview += 1
	_check(stats.preview == 49, "settings preview")
	var settings := Screen._manifest_of(&"settings")
	for mode in Guide.MODES:
		var card: Dictionary = settings.frames[Guide.MODE_ROOT + mode[0]]["1"]
		_check(not data.source("settings/" + card.file).is_empty(), "missing card")
	var list_art: Dictionary = Screen._manifest_of(&"powerups").pieces[Guide.POWER_UPS_LIST]
	_check(not data.source("powerups/" + list_art.file).is_empty(), "missing power-ups")


func _production(pck: String):
	var path := Screen.PACK % "menu"
	var png: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not ProjectSettings.load_resource_pack(pck, true):
		_check(false, "missing F menu")
		return
	var f: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var seen := {}
	var rows := 0
	var scales := {}
	for track in f.phone_sequences:
		for key in f.sequences[track]:
			var piece: Dictionary = f.sequences[track][key]
			var original: Dictionary = png.sequences[track][key]
			var file: String = "menu/" + piece.file
			var alias: Dictionary = data.index.aliases.get(file, {})
			_check(not alias.is_empty(), file)
			if alias.is_empty(): continue
			var rec: Dictionary = data.index.sprites[alias.sprite]
			_check(rec.file == "menu/" + original.file and rec.origin == piece.pixel_origin and rec.scale == piece.scale and rec.size == piece.pixel_size and rec.at == null, "F grid " + file)
			_check(FileAccess.file_exists(path.get_base_dir().path_join(piece.file)), "missing F member")
			var px: float = f.phone_sequences[track]
			_check(scales.get_or_add(alias.fit, px) == px, "mixed fit " + file)
			if not seen.has(file):
				var fit := Screen._fit(file, Vector2(rec.origin[0], rec.origin[1]),
					Vector2(rec.size[0], rec.size[1]), rec.scale, px)
				# Check the production grid only. F is never an encoder input.
				var image := Image.new()
				var bytes := FileAccess.get_file_as_bytes(path.get_base_dir().path_join(piece.file))
				_check(image.load_webp_from_buffer(bytes) == OK and image.get_size() == Vector2i(fit.w, fit.h), "phone fit " + file)
			seen[file] = true
			rows += 1
	_check(seen.size() == 242 and seen.size() == data.index.aliases.size(), "F aliases")
	_check(scales.cover > scales.stage and rows == 1826, "F grids")
	stats.production = {"rows": rows, "files": seen.size(), "scales": scales}


func _imported(screen: Node2D):
	var source: Dictionary = Screen.layout_of(&"character")
	var path: String = source.screen_root + "/Art_clothPanel1"
	var target: String = screen.layout.screen_root + "/UI_UNLOCK_TIP/containerMc/Art_clothPanel1"
	var at: Array = Screen._source_at(source, path, 0)
	var map: Transform2D = screen._by_path_rec[target].static * Data.matrix(at).affine_inverse()
	var start: int = screen._records.size()
	screen.import_subtree(&"character", path, screen.layout.screen_root + "/imported", map)
	stats.imported = 0
	for rec in screen._records.slice(start):
		for art in rec.art:
			var src: String = path + rec.path.trim_prefix(screen.layout.screen_root + "/imported")
			_check(art.at == Data.matrix(Screen._source_at(source, src, art.index)), "source_at")
			_check(art.hit_origin == map * art.origin, "mapped origin")
			_art(rec, art)
			stats.imported += 1
	_check(stats.imported > 0, "imported panel")


func _initialize():
	_run.call_deferred()


func _check(ok: bool, detail: String):
	if ok: return
	failures += 1
	if failures <= 5: printerr(detail)


func _id(art: Dictionary) -> String:
	var file: String = ProjectSettings.localize_path(art.file.simplify_path()).trim_prefix("res://original/screens/")
	var found := ""
	for id in data.source(file):
		var r: Dictionary = data.index.sprites[id]
		if r.scale != art.scale or Vector2(r.size[0], r.size[1]) != art.size: continue
		if Vector2(r.origin[0], r.origin[1]) != art.pixel_origin: continue
		if r.at != null and Data.matrix(r.at) != art.at: continue
		_check(found.is_empty(), "ambiguous registration " + file)
		found = id
	_check(not found.is_empty(), "unresolved " + file + " at " + str(art.at))
	return found


func _art(rec: Dictionary, art: Dictionary):
	var id := _id(art)
	if id == "": return
	var r: Dictionary = data.index.sprites[id]
	var t := Data.matrix(r.transform)
	var inverse: Transform2D = art.at.affine_inverse()
	if r.space == "stage": t = inverse * t
	t.origin += inverse.basis_xform(rec.offset)
	var expected: Transform2D = Screen._fit_of(art, art.scale).transform
	var trim := Vector2(r.trim[0], r.trim[1])
	for p in [Vector2.ZERO, Vector2(r.trim[2], 0), Vector2(0, r.trim[3]), Vector2(r.trim[2], r.trim[3])]:
		var error := (t * Vector2(p)).distance_to(expected * (trim + p))
		stats.max_error = maxf(error, stats.max_error)
		_check(error <= 0.01, "live registration %s %.8f" % [r.file, error])


## Exercise HitArea itself. On a widget it uses the captured state even when another
## image is shown. The exhaustive source-bit comparison runs independently in gate.py.
func _button(rec: Dictionary):
	if rec.hit == null or rec.entry.kind == "text" or rec.art.is_empty(): return
	stats.buttons += 1
	var picks := range(rec.art.size())
	if rec.entry.has("widget_frames"):
		for i in picks:
			if rec.art[i].get("state", -1) == rec.entry.get("frame", 1): picks = [i]
	var old: int = rec.get("shown_art", -1)
	for i in picks:
		var art: Dictionary = rec.art[i]
		var id := _id(art)
		if id.is_empty(): continue
		var file: String = data.index.sprites[id].file
		_check(data.index.masks.has(file), "missing mask " + file)
		if not data.index.masks.has(file) or tested_masks.has(file): continue
		tested_masks[file] = true
		rec.shown_art = i
		var image := Screen._image(art.file)
		var samples := {}
		if not stats.has("alpha128"):
			var bytes := image.get_data()
			for k in range(3, bytes.size(), 4):
				if bytes[k] != 128: continue
				var pixel := Vector2i((k / 4) % image.get_width(), (k / 4) / image.get_width())
				_check(data.hit(id, pixel), "alpha 128")
				stats.alpha128 = file
				break
		var size := image.get_size()
		for y in range(0, size.y, maxi(1, size.y / 64)):
			for x in range(0, size.x, maxi(1, size.x / 64)):
				var alpha := image.get_pixel(x, y).a8
				if alpha > 0 and alpha < 128: continue
				var key := "solid" if alpha >= 128 else "gaps"
				if samples.has(key): continue
				var point: Vector2 = art.get("hit_origin", art.origin) - rec.hit.position + (Vector2(x, y) + Vector2.ONE * 0.5) / art.scale
				if not Rect2(Vector2.ZERO, rec.hit.size).has_point(point): continue
				var hit := data.hit(id, Vector2i(x, y))
				_check(hit == (alpha >= 128) and rec.hit._has_point(point) == hit, "button " + file)
				stats[key] += 1
				samples[key] = true
				if samples.size() == 2: break
			if samples.size() == 2: break
		_check(not data.hit(id, size) and not data.hit(id, Vector2i(-1, 0)), "mask bounds")
	rec.shown_art = old


func _consumer(name: String, app: Node):
	var screen := Screen.new()
	screen.build(name)
	var count := 0
	for rec in screen._records:
		for art in rec.art:
			_art(rec, art)
			count += 1
		_button(rec)
	stats.uses[name] = count
	if name == "menu":
		app._relabel_settings(screen)
		var button: Dictionary = screen._by_name.howToPlay
		for art in button.art:
			_check("/phone/" in art.file, "phone registration")
			_art(button, art)
			stats.phone += 1
		_button(button)
	if name in ["score", "game_over", "game_win"]:
		for robot in range(1, 8):
			screen.add_robot_head("p1head", robot)
			var head: Dictionary = screen._by_name.p1head
			for art in head.art:
				_check("/score/score-head-" in art.file, "head pack")
				_art(head, art)
				stats.heads += 1
	if name == "score":
		var events := Events.new(screen)
		for robot in 8:
			app.session.robot = robot
			app.session.body = 1
			app.session.hat = 1
			var unlock := Unlock.new()
			unlock.robot1Id = robot
			unlock.isUsed1 = true
			var tip := Tip.new(screen, events, [{"totalPoint": 0}], unlock, true, true, app)
			var rec: Dictionary = screen._by_name[tip._robotBtn1 + "/robotHeadMc"]
			for art in rec.art:
				_check(art.file.ends_with("tip-head-%d.png" % robot), "tip head")
				_art(rec, art)
				stats.tips += 1
			tip.destory()
			events.clear()
		_imported(screen)
	print("consumer ", name, " rows=", count)
	screen.free()


func _provide(file: String) -> PackedByteArray:
	var now := Engine.get_process_frames()
	_check(now != last_frame, "two provider reads in one frame")
	last_frame = now
	stats.uploads += 1
	return FileAccess.get_file_as_bytes(folder.path_join(file))


func _load_group(store: Store, group: String, tier: Dictionary):
	_check(store.request(group, tier.scale, [tier.format]), group)
	for i in tier.groups[group].size() + 1:
		if store.ready(group): break
		await process_frame
		store.pump()
		_check(not store.pump(), "second upload")
	_check(store.ready(group), "not ready " + group)


## Share the common sheets while changing from robot 0 to a non-default look.
func _choice(store: Store):
	var tier := store.select_tier(2.25, ["astc"])
	var reads: int = stats.uploads
	var required := {}
	for use in ["character", "character:r0", "character:unselected", "character:r6"]:
		for group in data.index.loads[use]:
			for file in tier.groups[group]: required[file] = true
			await _load_group(store, group, tier)
	_check(stats.uploads - reads == required.size(), "shared sheet uploaded twice")
	var refs := []
	for file in store._textures: refs.append(weakref(store._textures[file]))
	for group in data.index.loads["character:r0"]: store.release(group)
	for use in ["character", "character:unselected", "character:r6"]:
		for group in data.index.loads[use]:
			_check(store.ready(group), "lost " + group)
			for file in tier.groups[group]: _check(store._textures.has(file), file)
	for use in ["character", "character:unselected", "character:r6"]:
		for group in data.index.loads[use]: store.release(group)
	_check(store._textures.is_empty() and refs.all(func(r): return r.get_ref() == null), "retained choice textures")
	stats.choice_uploads = required.size()


func _store():
	var index := data.index
	var store := Store.new(index, _provide)
	_check(store.select_tier(2.25, ["astc", "rgba"]).format == "astc", "ASTC tier")
	_check(store.select_tier(2.5, ["astc", "rgba"]).format == "rgba", "lossless tier")
	await _choice(store)
	var members := {}
	for id in index.sprites:
		members.get_or_add(index.sprites[id].group, []).append(id)
	for tier in index.tiers:
		print("provider ", tier.format, " groups=", members.size())
		for group in members:
			await _load_group(store, group, tier)
			_check(store.retain(group), "retain")
			_check(not store.request(group, 3.0, ["astc" if tier.format == "rgba" else "rgba"]), "mixed tier")
			store.release(group)
			_check(store.ready(group), "premature eviction")
			for id in members[group]:
				var sprite := store.sprite(id)
				var rec: Dictionary = index.sprites[id]
				if rec.tile == "":
					_check(sprite.parts.is_empty(), "empty sprite")
					continue
				var tile: Dictionary = tier.tiles[rec.tile]
				_check(sprite.parts.size() == tile.parts.size(), "split coverage")
				for k in tile.parts.size():
					var part: Dictionary = sprite.parts[k]
					var raw: Dictionary = tile.parts[k]
					_check(part.texture == store._textures[raw.sheet], "wrong texture")
					var src := Vector2(rec.trim[2], rec.trim[3]) / Vector2(tile.size[0], tile.size[1])
					var shift := Vector2(raw.offset[0], raw.offset[1])
					var extent: Vector2 = part.region.size
					for p in [Vector2.ZERO, extent, Vector2(extent.x, 0), Vector2(0, extent.y)]:
						var point: Vector2 = part.transform * p
						if rec.at != null: point = Data.matrix(rec.at) * point
						var want: Vector2 = (Vector2(rec.origin[0], rec.origin[1]) + Vector2(rec.trim[0], rec.trim[1]) + (shift + p) * src) / rec.scale
						var error := point.distance_to(want)
						stats.max_error = maxf(error, stats.max_error)
						_check(error <= 0.01, "part %s %.8f" % [rec.file, error])
					stats.parts += 1
			store.release(group)
			_check(store._textures.is_empty() and store._groups.is_empty(), "release " + group)
	_check(store.data.missing.is_empty() and not store.fallbacks.is_empty(), "provider accounting")
	var absent := Store.new(index, func(_file): return PackedByteArray())
	_check(not absent.request("missing", 3, ["rgba"]) and absent.sprite("?").is_empty(), "missing")
	_check(absent.request("title", 3, ["rgba"]), "request title")
	await process_frame
	_check(not absent.pump() and not absent.ready("title") and absent.data.missing.size() == 3, "missing bytes")
	absent.release("title")


func _run():
	var args := OS.get_cmdline_user_args()
	if not args.is_empty(): folder = args[0]
	var path := folder.path_join("index.json")
	if not FileAccess.file_exists(path):
		printerr("Missing screen atlas ", path)
		quit(1)
		return
	data = Data.new(JSON.parse_string(FileAccess.get_file_as_string(path)))
	_settings()
	var app := App.new()
	app.store = Save.new()
	for name in SCREENS: _consumer(name, app)
	app.free()
	if args.size() > 1: _production(args[1])
	_check(stats.tips == 8 and stats.heads == 28 and stats.phone == 2, "dynamic coverage")
	_check(stats.solid > 0 and stats.gaps > 0 and stats.has("alpha128") and data.missing.is_empty(), "button coverage")
	if failures == 0: await _store()
	print("screen proof ", JSON.stringify(stats, "", true, true))
	if failures == 0: print("PASS screen_atlas_check")
	quit(0 if failures == 0 else 1)
