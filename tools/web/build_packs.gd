extends SceneTree


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args[0] == "--phone":
		quit(_bake_menu(args[1], args[2], args[3]))
		return
	var plan: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	for name in plan:
		var pack := PCKPacker.new()
		if pack.pck_start(args[1].path_join(name + ".pck")) != OK:
			quit(1)
			return
		for path in plan[name]:
			if pack.add_file(path, plan[name][path]) != OK:
				push_error("Cannot pack " + path)
				quit(1)
				return
		if pack.flush() != OK:
			quit(1)
			return
	quit()


## Match SwfScreen.fit and _fit_cover on the phone test viewport, without
## mounting the original inside the worktree or populating the runtime cache.
func _bake_menu(request: String, source: String, out: String) -> int:
	var screen = load("res://scripts/ui/swf_screen.gd")
	var viewport := Vector2(960, 540)
	var stage: Vector2 = screen.STAGE
	var px := minf(viewport.x / stage.x, viewport.y / stage.y)
	var position := ((viewport - stage * px) * 0.5).round()
	var cover: float = px * screen._cover_factor(Rect2(-position / px, viewport / px))
	var frames: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(request))
	for file: String in frames:
		var frame: Dictionary = frames[file]
		var origin := Vector2(frame.pixel_origin[0], frame.pixel_origin[1])
		var image: Image = screen._decode(source.path_join(file))
		if image == null or image.get_size() != Vector2i(frame.pixel_size[0], frame.pixel_size[1]):
			push_error("Missing or mismatched source " + file)
			return 1
		var fit: Dictionary = screen._fit(file, origin, Vector2(image.get_size()), frame.scale,
			cover if frame.background else px)
		var sampled: Image = screen._resample(image, fit.w, fit.h, fit.pads)
		var encoded := sampled.save_webp_to_buffer(false)
		var decoded := Image.new()
		if decoded.load_webp_from_buffer(encoded) != OK or decoded.get_data() != sampled.get_data():
			push_error("Non-lossless phone frame " + file)
			return 1
		var dest := FileAccess.open(out.path_join(file.get_basename() + ".webp"), FileAccess.WRITE)
		if dest == null or not dest.store_buffer(encoded): return 1
	var scales := FileAccess.open(out.path_join("scales.json"), FileAccess.WRITE)
	if scales == null: return 1
	scales.store_string(JSON.stringify({"stage": px, "cover": cover}, "", true, true))
	return 0
