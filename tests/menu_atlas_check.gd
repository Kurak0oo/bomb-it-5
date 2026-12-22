extends SceneTree
## Exercise live web playback against the external SWF export, including the loop seam.
const Packs = preload("res://scripts/web_packs.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
const PATHS := [
	"/root1/__mainMc/GameMc/@0/@0/bg/mc/@1",
	"/root1/__mainMc/GameMc/@0/@0/bg/mc/@3",
	"/root1/__mainMc/GameMc/@0/@0/mm",
]
const SIZE := Vector2i(960, 540)
var failures := 0


func _initialize() -> void:
	run.call_deferred()


func check(ok: bool, what: String) -> void:
	if ok: return
	if failures < 8: print("FAIL ", what)
	failures += 1


func run() -> void:
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	root.size = SIZE
	Packs.test_root = OS.get_environment("WEB_PACK_ROOT")
	if Packs.test_root.is_empty():
		Packs.test_root = ProjectSettings.globalize_path("res://.scratch/P1-MEN2/variants/standalone")
	var packs := Packs.new()
	root.add_child(packs)
	if not await packs.prepare(["menu"]):
		print("FAIL build phone_variants.py first ", Packs.missing)
		quit(1)
		return
	var source := OS.get_environment("MENU_ORIGINAL")
	if source.is_empty(): source = "/Users/eiji/Github/projectstar/original"
	var base := source.path_join("screens/menu")
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(base.path_join("manifest.json")))
	var menu = Screen.create(&"menu")
	menu.cover = true
	root.add_child(menu)
	menu.set_process(false)
	menu.fit(Vector2(SIZE))
	await process_frame
	var expected := {}
	var at := {}
	var unique := {}
	var timeline: Dictionary = menu.layout.timeline
	var start := int(timeline.capture_index)
	var period := int(timeline.period)
	for tick in range(start + period + 2):
		if tick > 0:
			await process_frame
			menu._process(1.0 / Screen.FPS)
		var index := tick if tick < start else start + (tick - start) % period
		check(menu.index == index, "clock %d" % tick)
		for path in PATHS:
			var frames: Dictionary = manifest.sequences[path]
			if frames.has(str(index)):
				expected[path] = frames[str(index)]
				at[path] = index
			var piece: Dictionary = expected[path]
			var rec: Dictionary = menu._by_path_rec[path]
			check(rec.node.is_visible_in_tree(), "hidden %s tick %d" % [path, tick])
			var pick := int(rec.get("shown_art", -1))
			if pick < 0 or not rec.sprite.is_visible_in_tree() or rec.sprite.texture == null:
				check(false, "missing %s tick %d" % [path, tick])
				continue
			var art: Dictionary = rec.art[pick]
			check(art.index == at[path] and art.file.get_file().get_basename() == piece.file.get_basename(),
				"order %s tick %d" % [path, tick])
			var origin := Vector2(piece.pixel_origin[0], piece.pixel_origin[1])
			var size := Vector2(piece.pixel_size[0], piece.pixel_size[1])
			var fit := Screen._fit(piece.file, origin, size, piece.scale, menu._px_of(rec))
			var offset: Vector2 = (origin - fit.pads[0]) / piece.scale + rec.offset
			var xf: Transform2D = menu._global_at(rec, at[path]).affine_inverse() * Transform2D(0, fit.unit, 0, offset)
			check(rec.sprite.transform.is_equal_approx(xf), "registration %s tick %d" % [path, tick])
			check(rec.sprite.texture.get_size() == Vector2(fit.w, fit.h), "extent %s" % piece.file)
			if unique.has(piece.file): continue
			unique[piece.file] = true
			check(rec.has("phone_px") and art.file.ends_with(".webp"), "runtime resize route %s" % path)
			var file := base.path_join(piece.file)
			# Independent B sample, including transparent registration pads.
			var image := Image.load_from_file(file)
			image.premultiply_alpha()
			var padded := Vector2i(size + fit.pads[0] + fit.pads[1])
			var reference := Image.create_empty(padded.x, padded.y, false, image.get_format())
			reference.blit_rect(image, Rect2i(Vector2i.ZERO, image.get_size()), Vector2i(fit.pads[0]))
			reference.resize(fit.w, fit.h, Image.INTERPOLATE_LANCZOS)
			check(rec.sprite.texture.get_image().get_data() == reference.get_data(), "edge or pixels %s" % piece.file)
	check(unique.size() == 242, "unique images %d" % unique.size())
	check(Packs.missing.is_empty(), "missing web resources")
	for jobs in [Screen._background_jobs.values(), Screen._visible_jobs]:
		for job in jobs:
			check(not unique.has(job.file.get_file().get_basename() + ".png"), "queued resize %s" % job.file)
	for key in Screen._resized:
		check(not unique.has(key.get_slice("|", 0).get_file().get_basename() + ".png"), "cached resize %s" % key)
	var outgoing := []
	for path in PATHS:
		outgoing.append(weakref(menu._by_path_rec[path].sprite.texture))
	if not await packs.prepare(["settings"]):
		print("FAIL missing settings")
		quit(1)
		return
	var delay := int(Packs.layouts[&"settings"].timeline.opened_after_input)
	var settings = Screen.create(&"settings", delay)
	settings.cover = true
	root.add_child(settings)
	settings.set_process(false)
	settings.fit(Vector2(SIZE))
	await process_frame
	for tick in delay:
		await process_frame
		settings._process(1.0 / Screen.FPS)
	check(settings.is_open, "settings handoff")
	var overlap := texture_bytes(menu) + texture_bytes(settings)
	check(overlap <= 64 * 1024 * 1024, "texture budget %d" % overlap)
	print("handoff texture bytes ", overlap, " CPU cache ", Screen._resized_bytes)
	menu.free()
	for texture in outgoing:
		check(texture.get_ref() == null, "retained outgoing texture")
	settings.free()
	packs.free()
	print("PASS" if failures == 0 else "FAIL", " menu atlas ", unique.size(), " images, ", failures, " failures")
	quit(int(failures > 0))


func texture_bytes(screen: Node) -> int:
	var total := 0
	for sprite: Sprite2D in screen.find_children("*", "Sprite2D", true, false):
		if sprite.texture != null:
			total += sprite.texture.get_width() * sprite.texture.get_height() * 4
	return total
