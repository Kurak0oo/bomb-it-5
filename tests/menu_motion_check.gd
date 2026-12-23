extends SceneTree
## Supply the screen index, generated recipe and F menu pack after --.
const Screen = preload("res://scripts/ui/swf_screen.gd")
const Packs = preload("res://scripts/web_packs.gd")
const Helper := "res://scripts/ui/menu_motion.gd"
const Menu := "res://original/screens/menu/manifest.json"
var errors := 0
var negatives := 0
var aliases := {}
var trace := []
var peaks := {}
var paths: Array
var motion
var tier: Dictionary


func check(ok: bool, detail: Variant) -> bool:
	if not ok:
		if errors == 0: printerr("FAIL menu motion ", detail)
		errors += 1
	return ok


func reject(ok: bool, detail: String) -> void:
	if check(not ok, detail): negatives += 1


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 3:
		printerr("Need index.json recipe.json menu.pck")
		quit(1)
		return
	var atlas := FileAccess.get_file_as_bytes(args[0])
	var recipe := FileAccess.get_file_as_bytes(args[1])
	var scene := FileAccess.get_file_as_bytes("res://scenes/swf/menu.json")
	var pack := FileAccess.get_file_as_bytes(Menu)
	var base := Screen.create(&"menu")
	paths = JSON.parse_string(pack.get_string_from_utf8()).sequences.keys()
	var count := 0
	for path in paths: count += base._by_path_rec[path].art.size()
	for path in paths:
		var rec: Dictionary = base._by_path_rec[path]
		if "/bg/mc/" in path or "/bg/stars/" in path:
			var peak: Array = rec.entry.track[0]
			for change in rec.entry.track:
				if change[1][9] > peak[1][9]: peak = change
			peaks[path] = peak
	base.free()
	if not check(paths.size() == 8 and count == 4123, ["real frames", count]):
		quit(1)
		return
	if not FileAccess.file_exists(Helper):
		# Exercise the unmodified consumer. With the helper reverted, every
		# non-blank mc sample still demands its own indexed texture.
		var stock := Screen.create(&"menu")
		var ids := {}
		var index: Dictionary = JSON.parse_string(atlas.get_string_from_utf8())
		for i in range(int(stock.layout.timeline.period)):
			stock._apply(i)
			var rec: Dictionary = stock._by_path_rec[paths[0]]
			var file: String = rec.art[rec.want_art].file.get_file()
			var id: String = index.sources["menu/" + file][0]
			if index.sprites[id].tile != "": ids[id] = true
		stock.free()
		printerr("REVERT mc draws ", ids.size(), " distinct nonblank sprites, expected 1")
		quit(2 if ids.size() > 1 else 1)
		return
	motion = load(Helper).new()
	for input in [recipe, atlas, scene, pack]:
		input[1] ^= 1
		reject(motion.configure(recipe, atlas, scene, pack), "changed input")
		input[1] ^= 1
	reject(motion.configure(recipe + recipe, atlas, scene, pack), "oversized")
	if not check(motion.configure(recipe, atlas, scene, pack), "source config"):
		quit(1)
		return
	check(motion.layout == JSON.parse_string(scene.get_string_from_utf8()), "supplied layout")
	_play(false)
	var original := trace
	trace = []
	motion.clear()
	Packs.test_root = args[2].get_base_dir()
	check(ProjectSettings.load_resource_pack(args[2]), "F mount")
	if not check(motion.configure(recipe, atlas, scene, FileAccess.get_file_as_bytes(Menu)), "F config"):
		quit(1)
		return
	_play(true)
	check(trace == original and aliases.size() == 242, ["F trace", aliases.size()])
	Packs.test_root = ""
	Packs.layouts.clear()
	Packs.manifests.clear()
	if errors == 0:
		print("TRACE ", JSON.stringify(trace))
		print("PASS menu motion ", trace.size(), " updates per pack, ", negatives, " negatives")
	quit(int(errors > 0))


func _play(phone: bool) -> void:
	Packs.layouts[&"menu"] = motion.layout
	Packs.manifests[&"menu"] = motion.manifest
	tier = motion.index.tiers[1]
	var screen := Screen.create(&"menu")
	screen.cover = true
	screen.fit(Vector2(960, 540))
	for path in paths: screen._sprite(screen._by_path_rec[path])
	if not check(motion.attach(screen), "attach"):
		screen.free()
		return
	# Before the deferred refresh _switch_art records want_art without requesting
	# pixels. Drive the actual 35 Hz clock, including each catch-up signal.
	screen._created_frame = -1
	screen.advanced.connect(func(t): _step(screen, t, phone))
	_step(screen, 0, phone)
	var timeline: Dictionary = motion.layout.timeline
	var end := int(timeline.capture_index + 2 * timeline.period + 1)
	for t in range(1, end+1):
		if errors: break
		screen._process(1.0 / Screen.FPS)
	check(trace.size() == end+1, "full clock")
	screen.fit(Screen.STAGE * 3)
	screen._process(39.0 / Screen.FPS)
	check(trace.size() == end+40, "catch up")
	if not errors: _faults(screen)
	var next := Screen.create(&"menu")
	check(motion.attach(next), "reentry")
	reject(not motion.select(screen, paths[0], tier).is_empty(), "old owner")
	next._sprite(next._by_path_rec[paths[0]])
	check(motion.select(next, paths[0], tier).get("key") == 0, "opening")
	motion.clear()
	reject(not motion.select(next, paths[0], tier).is_empty(), "retired")
	next.free()
	screen.free()


func _step(screen, t: int, phone: bool) -> void:
	if errors: return
	var tl: Dictionary = screen.layout.timeline
	var i := t if t < tl.capture_index else int(tl.capture_index + (t-int(tl.capture_index)) % int(tl.period))
	if not check(screen.index == i, ["timeline", t]): return
	var row := [i]
	for path in paths:
		var rec: Dictionary = screen._by_path_rec[path]
		var plan: Dictionary = motion.select(screen, path, tier)
		if not check(not plan.is_empty(), ["declined", path, t, rec.get("want_art")]): return
		var at: int = rec.entry.art_frames.bsearch(i, false)-1
		var key: int = rec.entry.art_frames[at]
		var state: Array = rec.entry.track[rec.track_index.bsearch(i, false)-1][1]
		var src: Dictionary = motion.index.sprites[plan.logical]
		var piece: Dictionary = motion.manifest.sequences[path][str(key)]
		var name: String = "menu/" + piece.file
		if phone and rec.has("phone_px"):
			var alias: Dictionary = motion.index.aliases[name]
			check(alias.sprite == plan.logical and alias.fit == ("cover" if rec.has("px_scale") else "stage"), path)
			if not aliases.has(name):
				var image := Image.new()
				var fit := Screen._fit_of(rec.art[at], rec.phone_px)
				check(image.load_webp_from_buffer(FileAccess.get_file_as_bytes(plan.file)) == OK \
						and image.get_size() == Vector2i(fit.w, fit.h), name)
				aliases[name] = true
		else:
			check(src.file == name, name)
		check(key == plan.key and plan.file == rec.art[at].file and plan.alpha == state[9] \
				and rec.node.get_meta("swf_frame") == state[7] and rec.node.modulate == Color.WHITE \
				and rec.node.visible and plan.blank == (src.tile == ""), [t, path, "state"])
		if "/bg/mc/" in path or "/bg/stars/" in path:
			var peak: Array = peaks[path]
			var file: String = "menu/" + motion.manifest.sequences[path][str(int(peak[0]))].file
			var id: String = motion.index.aliases[file].sprite if file.ends_with(".webp") else motion.index.sources[file][0]
			check(plan.ratio == state[9] / peak[1][9] and plan.draw == ("" if plan.blank else id), [path,t,"peak"])
		else:
			check(plan.ratio == 1.0 and (plan.blank or plan.draw == plan.logical), [path,t,"changed"])
		var factor: float = plan.ratio * plan.ratio if rec.entry.blend_mode == "HardLight" else plan.ratio
		check(plan.factor == factor, [path, t, "material response"])
		row.append([key, plan.logical, plan.draw, plan.alpha, plan.ratio, plan.factor])
	trace.append(row)


func _faults(screen) -> void:
	var path: String = paths[0]
	var r: Dictionary = screen._by_path_rec[path]
	var pick: int = r.want_art
	var art: Dictionary = r.art[pick]
	reject(not motion.select(screen, path, motion.index.tiers[0]).is_empty(), "lossless")
	reject(not motion.select(screen, path, tier.duplicate()).is_empty(), "foreign tier")
	reject(not motion.select(screen, path+"?", tier).is_empty(), "unknown")
	for pair in [[r,"want_art",0], [r,"offset",Vector2.ONE], [r,"hit",true], [r,"override",1],
			[art,"file",r.art[0].file], [art,"size",Vector2.ONE], [art,"pixel_origin",Vector2.ONE],
			[art,"scale",1.0], [art,"at",Transform2D.IDENTITY], [art,"origin",Vector2.ZERO],
			[screen._by_path_rec[r.parent],"offset",Vector2.ONE]]:
		var old = pair[0][pair[1]]
		pair[0][pair[1]] = pair[2]
		reject(not motion.select(screen, path, tier).is_empty(), pair[1])
		pair[0][pair[1]] = old
	if r.has("phone_px"):
		var px = r.phone_px
		r.phone_px = px + 1
		reject(not motion.select(screen, path, tier).is_empty(), "F grid")
		r.phone_px = px
	var alpha = r.node.get_meta("swf_alpha")
	r.node.set_meta("swf_alpha", -1.0)
	reject(not motion.select(screen, path, tier).is_empty(), "alpha")
	r.node.set_meta("swf_alpha", alpha)
	var mat = r.sprite.material
	r.sprite.material = CanvasItemMaterial.new()
	reject(not motion.select(screen, path, tier).is_empty(), "normal blend")
	r.sprite.material = mat
	var stars: Dictionary = screen._by_path_rec[paths[2]]
	stars.sprite.material.set_shader_parameter("mode", 1)
	reject(not motion.select(screen, paths[2], tier).is_empty(), "HardLight")
	stars.sprite.material.set_shader_parameter("mode", 9)
	var shader = stars.sprite.material.shader
	stars.sprite.material.shader = shader.duplicate()
	reject(not motion.select(screen, paths[2], tier).is_empty(), "foreign shader")
	stars.sprite.material.shader = shader
	stars.sprite.material.set_shader_parameter("mode", 9)
	var last = r.art.pop_back()
	reject(motion.attach(screen), "missing row")
	r.art.append(last)
	check(motion.attach(screen) and not motion.select(screen, path, tier).is_empty(), "repair")
