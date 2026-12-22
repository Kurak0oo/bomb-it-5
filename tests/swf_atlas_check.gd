extends "res://tests/transition_timing_check.gd"
## Run via .scratch/P2-ATS2/gate.py. The neutral baker and the source pack
## stay unchanged. Both presenters consume the same tick before either draws.
const Screen = preload("res://scripts/ui/swf_screen.gd")
const Atlas = preload("res://scripts/ui/swf_atlas.gd")
const Board = preload("res://scripts/ui/game_board.gd")
const Actors = preload("res://scripts/ui/game_actors.gd")
const Hud = preload("res://scripts/ui/game_inter_face.gd")
const Session = preload("res://scripts/session.gd")
const DIR := "res://.scratch/"
const BAKE := DIR + "P2-ATD1/work/"
const SEED := 4242
var errors := []
var index_url := ""
var tier := "rgba"
var render := false
var metrics := {"trace": [], "captures": {}, "registration": 0.0, "parts": 0,
	"masks": 0, "uploads": [], "decode": 0, "resize": 0, "texture": 0, "gradient": 0, "fallback": {}, "formats": {},
	"features": {}, "seed": SEED}
var game: Game
var trace: FileAccess


func _initialize() -> void:
	_run.call_deferred()


func _check(condition: bool, detail: String) -> void:
	if not condition and errors.size() < 10:
		failures += 1
		errors.append(detail)
		printerr(detail)


## Test packager. The hash pins the complete binary index and hence each
## sheet. Local tests read these bytes outside the project's resource tree.
func _package() -> void:
	var index: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(BAKE + "index.json"))
	index.hashes = {}
	var base := OS.get_environment("ATLAS_BYTES")
	for t in index.tiers:
		for file in t.sheets:
			var bytes := FileAccess.get_file_as_bytes(BAKE + file)
			var key := Atlas.digest(bytes)
			index.hashes[file] = key
			FileAccess.open(base.path_join(key), FileAccess.WRITE).store_buffer(bytes)
	var binary := var_to_bytes(index).compress(FileAccess.COMPRESSION_DEFLATE)
	var url := base.path_join(Atlas.digest(binary))
	FileAccess.open(url, FileAccess.WRITE).store_buffer(binary)
	FileAccess.open(DIR + "url", FileAccess.WRITE).store_string(url)
	print("PASS package ", binary.size(), " bytes, sheets ", index.hashes.size())


func _read(key: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(index_url.get_base_dir().path_join(key))


func _negative() -> void:
	var s := Screen.new()
	s.screen_name = &"game"
	root.add_child(s)
	s.set_process(false)
	Screen.atlas_url = index_url
	_check(s.prepare_atlas(&"cinema") and s.atlas == null, "recorded opt-out")
	s.live_game = true
	_check(s.prepare_atlas(&"cinema") and s.atlas == null, "locked opt-out")
	Screen.frame_locked = false
	_check(s.prepare_atlas(&"zoo") and s.atlas == null, "other board")
	_check(s.prepare_atlas(&"cinema") and s.atlas == null, "unsupported hardware")
	Screen.atlas_url = ""
	Screen.frame_locked = true
	for fault in ["missing index", "corrupt index", "missing sheet", "corrupt sheet"]:
		var provider := func(key: String):
			var bytes := _read(key)
			if fault.ends_with("index") == (key == index_url.get_file()):
				if fault.begins_with("missing"): return PackedByteArray()
				bytes[0] ^= 1
			return bytes
		s.test_atlas(index_url, provider, "rgba")
		var old := s.atlas
		await process_frame
		_check(s.prepare_atlas(&"cinema") and s.atlas == null and old.failure != "", fault)
		_check(old.store == null and old._bytes.is_empty(), "release " + fault)
		old._accept(_read(index_url.get_file()), old._serial - 1)
		_check(old.store == null, "late result")
	_malformed(s)
	s.free()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if "package" in args:
		_package()
		quit()
		return
	index_url = FileAccess.get_file_as_string(DIR + "url")
	if index_url == "" or not FileAccess.file_exists(index_url):
		printerr("Missing packaged index. Run gate.py")
		quit(1)
		return
	if "http" in args:
		await _transport()
		return
	if "live" in args:
		await super._run()
		return
	render = "render" in args
	if "astc" in args: tier = "astc"
	metrics.tier = tier
	Screen.frame_locked = true
	if not render: await _negative()
	Game.seconds_source = func(): return 0
	game = Game.new()
	game.auto_start = false
	game.session = Session.new(SEED)
	game.session.stage = &"cinema"
	game.session.difficulty = &"normal"
	game.session.begin()
	game.session.ai_robots.assign(Game.DEFAULT_ROBOTS.slice(1))
	game.session.ai_looks = [[0,0], [0,0], [0,0]]
	root.add_child(game)
	game.set_process(false)
	game.stage_set = &"cinema"
	trace = FileAccess.open(DIR + "trace.jsonl", FileAccess.WRITE)
	for action in ["START", "RETRY"]:
		if not errors.is_empty(): break
		await _paired_round(action)
	trace.close()
	if errors.is_empty() and not render:
		await _ending_trials()
		if tier == "astc": await _failed_ending()
	game.free()
	Game.seconds_source = Callable()
	Screen.finish_warming()
	for feature in ["blink", "loop", "weapon", "laser", "blast", "pickup", "death", "glow", "blend", "flip", "rotation"]:
		_check(metrics.features.has(feature), "no visible " + feature)
	_check(metrics.masks > 0 and metrics.parts > 0, "vacuous parity")
	_check(metrics.decode == 0 and metrics.resize == 0 and metrics.fallback.is_empty(), "source work " + str(metrics.fallback))
	metrics.errors = errors
	FileAccess.open(DIR + "result.json", FileAccess.WRITE).store_string(JSON.stringify(metrics, "  "))
	print("atlas ", tier, " ticks ", metrics.trace.size(), " features ", metrics.features.keys(),
		" formats ", metrics.formats, " max error ", metrics.registration, " decodes ", metrics.decode)
	if errors.is_empty(): print("PASS swf_atlas_check")
	quit(int(not errors.is_empty()))


func _image_work(kind: String, _file: String) -> void:
	if _file == "gradient":
		metrics.gradient += 1
		return
	if not "/screens/game/" in _file:
		var other: Dictionary = metrics.get_or_add("other_screens", {})
		other[kind] = other.get(kind, 0) + 1
		return
	metrics[kind] += 1
	if kind == "decode": metrics.get_or_add("files", []).append(_file.split("/game/")[-1])


func _arm(candidate: bool) -> Dictionary:
	var view := SubViewport.new()
	view.size = Vector2i(Screen.STAGE * (3.0 if tier == "rgba" else 2.25))
	view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(view)
	var s := Screen.new()
	if candidate: s.test_atlas(index_url, _read, tier)
	s.scale = Vector2.ONE * (3.0 if tier == "rgba" else 2.25)
	s.build(&"game")
	view.add_child(s)
	s.set_process(false)
	s.fit(view.size)
	s._refresh_art()
	var board := Board.new(s, s.layout.board, &"cinema")
	var actors := Actors.new(s, board)
	var hud := Hud.new(s, game, game)
	return {"view": view, "screen": s, "board": board, "actors": actors, "hud": hud}


func _paired_round(action: String) -> void:
	game._start_round(false, SEED)
	for i in range(1,4): game.stop_ai(i)
	var snap := game.get_snapshot()
	Screen._sources.clear()
	Screen._resized.clear()
	Screen._resized_order.clear()
	Screen._resized_bytes = 0
	Screen.image_probe = _image_work
	var candidate := _arm(true)
	var s: Screen = candidate.screen
	var loader := s.atlas
	var attempts := 0
	while not candidate.actors.prepare_round(snap):
		attempts += 1
		var before := loader.uploads
		loader.pump()
		_check(loader.uploads == before and loader._bytes.is_empty(), "multiple uploads or retained bytes")
		if attempts > 300:
			_check(false, "loading stalled")
			break
		await process_frame
	Screen.image_probe = Callable()
	var source := _arm(false)
	if not loader.ready:
		_check(false, "load " + loader.failure)
		source.view.free()
		candidate.view.free()
		return
	_check(loader.uploads == (128 if tier == "rgba" else 204), "paired sheets")
	var prepared := _work(loader)
	metrics.uploads.append(loader.uploads)
	_check(loader.uploads == loader.store._textures.size(), "duplicate upload")
	_formats(loader)
	for arm in [candidate, source]:
		if arm == candidate: Screen.image_probe = _image_work
		arm.screen._show_ready()
		arm.board.build(snap, false)
		arm.board.map_load_over(snap)
		arm.actors.update(snap)
		arm.hud.present(snap)
		arm.screen._flush_apply()
		Screen.image_probe = Callable()
	var victim: Vector2i = snap.actors.gold.cell
	var pickup: Vector2i = snap.actors.mint.cell
	pickup += Vector2i.RIGHT if pickup.x < snap.board_meta.center.x else Vector2i.LEFT
	game.simulation.pickups()[pickup] = &"power"
	game.simulation.add_bomb({"actor_id": &"", "cell": victim, "power": 2, "fuse": 14})
	for tick in (43 if action == "START" else 7):
		if tick > 0:
			if tick == 1: game.give_pickup(&"laser")
			if tick == 2: game.scheduler.set_direction(&"human", Vector2.RIGHT)
			if tick == 3: game.give_pickup(&"invincible")
			if tick == 5: game.scheduler.enqueue_bomb_event(&"human", &"down")
			if tick == 6: game.scheduler.enqueue_bomb_event(&"human", &"up")
			if tick == 28: game.scheduler.set_direction(&"human", Vector2.DOWN)
			game.advance_time(1.0 / Screen.FPS)
			snap = game.get_snapshot()
		var state := Atlas.digest(var_to_bytes(snap))
		_check(snap.tick == tick, "simulation tick " + str(tick))
		var rows := []
		for arm in [candidate, source]:
			if arm == candidate: Screen.image_probe = _image_work
			if tick > 0:
				arm.board.update(snap)
				arm.actors.update(snap)
				arm.hud.present(snap)
				if tick == 4: _effects(arm)
				arm.screen._process(1.0 / Screen.FPS)
			_check(Atlas.digest(var_to_bytes(snap)) == state, "snapshot mutation")
			rows.append(_records(arm))
			Screen.image_probe = Callable()
		_compare(rows[0], rows[1], action, tick, state)
		if not errors.is_empty(): break
		if tick in [0, 4, 16, 36]:
			_regions(source)
		if render and tick in [0, 4, 16, 36]:
			await _capture(source, candidate, action + "-" + str(tick))
		await process_frame
	for file in loader.misses: metrics.fallback[file] = metrics.fallback.get(file,0) + loader.misses[file]
	_check(s._prefetch_queue.is_empty() and s._waiting.is_empty(), "pending source jobs")
	var store := loader.store
	_check(_work(loader) == prepared, "post-ready source work")
	_check(loader.gradient_misses == 0 and (action == "RETRY" or loader.gradient_hits > 0), "gradient cache")
	metrics.get_or_add("gradients", {})[action] = [loader.gradient_hits, loader.gradient_misses]
	if action == "RETRY": _control(candidate)
	source.hud.destroy()
	candidate.hud.destroy()
	source.view.free()
	candidate.view.free()
	_check(store._textures.is_empty() and store._groups.is_empty() and loader.store == null and store.data._masks.is_empty() and loader.gradients.is_empty(), "ownership on exit")
	await process_frame


func _formats(loader: Atlas) -> void:
	if not render: return
	var rd := RenderingServer.get_rendering_device()
	_check(rd != null, "no sampled texture format query")
	if rd == null: return
	for texture in loader.store._textures.values():
		var rid := RenderingServer.texture_get_rd_texture(texture.get_rid())
		var format := rd.texture_get_format(rid).format
		var label := str(format)
		for constant in ClassDB.class_get_enum_constants("RenderingDevice", "DataFormat"):
			if ClassDB.class_get_integer_constant("RenderingDevice", constant) == format: label = constant
		if format == RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM: label = "RGBA8"
		metrics.formats[label] = metrics.formats.get(label, 0) + 1


## Explicit material and transform controls, located on the SWF board grid.
func _effects(arm: Dictionary) -> void:
	var piece: Dictionary = arm.actors._robot_art(arm.actors._robots.human)
	var centre: Vector2i = game.state.board_meta.center
	for i in 2:
		var at := Screen._matrix(arm.board.cell_matrix(Vector2(centre + Vector2i.RIGHT*i)))
		at = at.rotated_local(PI / 6) if i else at.scaled_local(Vector2(-1,1))
		arm.screen.add_node({"path": "probe" + str(i), "parent": "", "role": "piece",
			"blend_mode": "Add" if i else "Multiply", "stage_matrix": Screen._matrix_array(at)}, piece)


func _control(arm: Dictionary) -> void:
	var s: Screen = arm.screen
	# Reuse the very same lookup object across registration changes, a
	# missing mask and two source IDs sharing one file.
	var store := s.atlas.store
	var checked := false
	for file in store.data.index.sources:
		var ids: Array = store.data.index.sources[file]
		if ids.size() < 2: continue
		var art := {"source_piece": {"file": file}}
		for id in ids:
			var info: Dictionary = store.data.index.sprites[id]
			art.source_piece.merge({"pixel_origin": info.origin, "pixel_size": info.size, "scale": info.scale, "at": info.at}, true)
			_check(s._atlas_id(art) == id, "aliased registration")
			art.source_piece.scale = -1
			_check(s._atlas_id(art) == "", "revoked registration")
			art.source_piece.scale = info.scale
			_check(s._atlas_id(art) == id, "fresh registration")
		checked = true
	_check(checked, "no shared file registrations")
	checked = false
	for row in s._records:
		if row.hit == null or row.get("shown_art", -1) < 0: continue
		var art: Dictionary = row.art[row.shown_art]
		if not art.has("source_piece") or not store.data.index.masks.has(art.source_piece.file): continue
		var point: Vector2 = row.hit.size * 0.5
		var expected: bool = row.hit._has_point(point)
		var masks: Dictionary = store.data.index.masks.duplicate()
		masks.erase(art.source_piece.file)
		store.data.index.masks = masks
		Screen._sources.clear()
		var calls := []
		Screen.image_probe = func(kind, path): calls.append([kind, path])
		_check(row.hit._has_point(point) == expected and ["decode", art.file] in calls, "missing mask source")
		Screen.image_probe = Callable()
		checked = true
		break
	_check(checked, "mask control")
	var view: Dictionary = arm.actors._robots.human.duplicate()
	view.cloth = 1
	var piece: Dictionary = arm.actors._robot_art(view)
	var rec: Dictionary = s._by_path_rec["probe0"]
	s.set_node_art(rec.path, piece)
	s._flush_apply()
	_check(s.atlas.misses.has(piece.file) and rec.sprite.texture != null and not rec.sprite.region_enabled, "outfit fallback")
	metrics.outfit = piece.file
	s.set_node_art(rec.path, {})
	s._flush_apply()
	_check(not rec.sprite.visible and rec.sprite.texture == null, "empty replacement")
	# Register the same file at a different origin while hidden. No stale
	# region may survive a hidden replacement, row move or tier release.
	var other: Dictionary = s._by_path_rec["probe1"]
	var changed: Dictionary = other.art[0].source_piece.duplicate(true)
	changed.pixel_origin[0] += 1
	s.set_path_shown(other.path, false)
	s._flush_apply()
	s.set_node_art(other.path, changed)
	_check(other.sprite.texture == null and not other.sprite.region_enabled, "hidden replacement")
	s.set_path_shown(other.path, true)
	s._flush_apply()
	_check(s.atlas.misses.has(changed.file) and not other.sprite.region_enabled, "registration fallback")
	s.set_node_art(other.path, arm.actors._robot_art(arm.actors._robots.human))
	s._flush_apply()
	_check(other.sprite.region_enabled, "return to atlas")
	var layer: String = arm.board.layer_of(0, 3)
	s.change_row(other.path, layer, layer + "/probe")
	s._flush_apply()
	_check(other.sprite.region_enabled and other.sprite.get_parent() == other.node, "row reset")
	s.test_atlas(index_url, _read, "astc" if tier == "rgba" else "rgba")
	_check(other.sprite.texture == null and not other.sprite.region_enabled, "tier reset")
	s._flush_apply()
	_check(s._waiting.has(other.path), "pending tier")
	s.set_node_art(other.path, {})
	s._flush_apply()
	_check(not s._waiting.has(other.path) and other.sprite.texture == null, "cancel pending art")


func _records(arm: Dictionary) -> Array:
	var s: Screen = arm.screen
	var rows := []
	var visible := {}
	for rec in s._records:
		var node: Node2D = rec.node
		var row := [rec.path, rec.parent, node.get_meta("swf_frame", 0), node.visible,
			node.is_visible_in_tree(), node.global_transform, node.modulate, rec.get("color_offset", Color.WHITE),
			rec.get("filter_key", ""), rec.get("live_text", "")]
		if rec.hit != null:
			var bits := PackedByteArray()
			for y in ceili(rec.hit.size.y):
				for x in ceili(rec.hit.size.x):
					bits.append(int(rec.hit._has_point(Vector2(x,y))))
			metrics.masks += bits.size()
			row.append([rec.hit.visible, rec.hit.position, rec.hit.size, Atlas.digest(bits)])
		var pick := int(rec.get("shown_art", -1))
		if pick >= 0 and rec.sprite.is_visible_in_tree():
			var art: Dictionary = rec.art[pick]
			row.append([art.file.get_file(), art.file.get_base_dir().get_file(), art.pixel_origin, art.at,
				art.scale, art.origin, art.size, rec.sprite.self_modulate, rec.entry.get("blend_mode", "Normal")])
			visible[rec.sprite] = rec.path
			if s.atlas != null and art.has("source_piece"):
				_check(rec.has("atlas_id") and rec.atlas_id == s._atlas_id(art), "uncovered " + rec.path)
			if s.atlas != null and rec.has("atlas_id"): _registration(s, rec, art)
			elif rec.sprite.texture == null: _check(false, "blank " + rec.path)
		rows.append(row)
	var order := []
	_draw_order(s, visible, order)
	_check(order.size() == visible.size(), "missing sprites")
	rows.append(order)
	return rows


func _draw_order(node: Node, visible: Dictionary, order: Array) -> void:
	if visible.has(node): order.append(visible[node])
	for child in node.get_children(): _draw_order(child, visible, order)


func _registration(s: Screen, rec: Dictionary, art: Dictionary) -> void:
	var store := s.atlas.store
	var info: Dictionary = store.data.index.sprites[rec.atlas_id]
	if info.tile == "": return
	var t: Dictionary = store._groups[info.group].tier.tiles[info.tile]
	var expected: Transform2D = Screen._fit_of(art, art.scale).transform
	var scale := Vector2(info.trim[2], info.trim[3]) / Vector2(t.size[0],t.size[1])
	var trim := Vector2(info.trim[0], info.trim[1])
	var stage: Transform2D = s.global_transform.affine_inverse() * rec.node.global_transform
	var nodes: Array = [rec.sprite] + rec.atlas_parts
	_check(nodes.size() == t.parts.size(), "split count")
	for i in nodes.size():
		var sprite: Sprite2D = nodes[i]
		var part: Dictionary = t.parts[i]
		var offset := Vector2(part.offset[0], part.offset[1])
		var r := sprite.region_rect
		_check(sprite.texture == store._textures[part.sheet] and sprite.region_enabled and
			r == Rect2(part.region[0],part.region[1],part.region[2],part.region[3]) and sprite.is_visible_in_tree()
			and sprite.material == rec.sprite.material and sprite.get_index() == rec.sprite.get_index()+i, "part " + info.file)
		if sprite.material is CanvasItemMaterial:
			_check(sprite.material == s._premultiplied, "unshared material")
		for p in [Vector2.ZERO, r.size, Vector2(r.size.x,0), Vector2(0,r.size.y)]:
			var ref: Vector2 = stage * (expected * (trim + (offset + p)*scale))
			var actual: Vector2 = stage * (sprite.transform * p)
			metrics.registration = maxf(metrics.registration, actual.distance_to(ref))
			_check(actual.distance_to(ref) <= 0.01, "registration " + info.file)
		metrics.parts += 1


func _compare(a: Array, b: Array, action: String, tick: int, state: String) -> void:
	_check(a.size() == b.size(), "record count")
	for i in mini(a.size(), b.size()):
		if a[i] != b[i]:
			_check(false, "first divergence %s %d: %s <> %s" % [action, tick, a[i], b[i]])
			return
	var frame := {"action": action, "tick": tick, "state": state, "draw": Atlas.digest(var_to_bytes(a)),
		"visible": a.back().size(), "records": a.size()-1}
	metrics.trace.append(frame)
	trace.store_line(JSON.stringify([frame, a]))


func _regions(arm: Dictionary) -> Dictionary:
	var crops := {"scene": Rect2i(Vector2i.ZERO, arm.view.size)}
	var categories := {}
	for v in arm.actors._robots.values():
		if v.removed: continue
		for child in v.children:
			if not child.has("rel"): continue
			var path: String = arm.actors._path(v,child)
			match child.kind:
				"mc":
					categories[path] = "death" if v.dead else "robot%d" % v.robot
				"weapon", "laser": categories[path] = child.kind
	for item in arm.actors._items.values(): categories[item.item.path] = "pickup"
	for bomb in arm.actors._bombs:
		categories[bomb.item.path] = "blast" if bomb.blasted else "bomb"
	for rec in arm.screen._records:
		if rec.get("shown_art",-1) < 0 or not rec.sprite.is_visible_in_tree(): continue
		var area: Rect2 = rec.sprite.global_transform * rec.sprite.get_rect()
		var rect := Rect2i(area.grow(2)).intersection(crops.scene)
		if not rect.has_area(): continue
		var kinds := []
		for key in categories:
			if rec.path == key or rec.path.begins_with(key + "/"): kinds.append(categories[key])
		if "~loop" in rec.path: kinds.append("loop")
		if rec.has("filter_group"): kinds.append("glow")
		if rec.get("color_offset",Color.TRANSPARENT).r > 0: kinds.append("blink")
		if rec.path in ["probe0", "probe1"]:
			kinds.append("blend")
			kinds.append("flip" if rec.path == "probe0" else "rotation")
		for kind in kinds:
			metrics.features[kind] = true
			if not crops.has(kind): crops[kind] = rect
			else: crops[kind] = crops[kind].merge(rect)
	return crops


func _capture(a: Dictionary, b: Dictionary, key: String) -> void:
	var regions := _regions(a)
	var pairs := {}
	for name in regions:
		var rect: Rect2i = regions[name]
		pairs[name] = [rect.position.x, rect.position.y, rect.size.x, rect.size.y]
	var entry := {"regions": pairs, "calls": []}
	metrics.captures[key] = entry
	for arm in [a,b]:
		arm.view.render_target_update_mode = SubViewport.UPDATE_ONCE
	await process_frame
	await RenderingServer.frame_post_draw
	for arm in [a,b]:
		var view: SubViewport = arm.view
		entry.calls.append(view.get_render_info(Viewport.RENDER_INFO_TYPE_CANVAS, Viewport.RENDER_INFO_DRAW_CALLS_IN_FRAME))
		var image := view.get_texture().get_image()
		_check(image != null and image.get_used_rect().has_area(), "empty capture")
		if image != null:
			var file := key + ("-source" if arm == a else "-atlas") + ".png"
			_check(image.save_png(DIR + file) == OK, file)
	if tier == "rgba": await _unpack_control(b, key)


## Isolate sampling from content. Reassemble the *candidate sheet texels*
## onto the untrimmed grid with the original UV range and quad, keeping
## the candidate's material, display tree and playback. Never used for play.
func _unpack_control(arm: Dictionary, key: String) -> void:
	var s: Screen = arm.screen
	var store := s.atlas.store
	var restored := {}
	var undo := []
	for rec in s._records:
		if not rec.has("atlas_id") or not rec.sprite.is_visible_in_tree(): continue
		var id: String = rec.atlas_id
		var art: Dictionary = rec.art[rec.shown_art]
		var info: Dictionary = store.data.index.sprites[id]
		var sprite: Sprite2D = rec.sprite
		if not restored.has(id):
			var image := Image.create_empty(int(art.size.x), int(art.size.y), false, Image.FORMAT_RGBA8)
			if info.tile != "":
				var tile: Dictionary = store._groups[info.group].tier.tiles[info.tile]
				for part in tile.parts:
					var region: Array = part.region
					var offset := Vector2i(info.trim[0]+part.offset[0],info.trim[1]+part.offset[1])
					var rect := Rect2i(region[0],region[1],region[2],region[3])
					image.blit_rect(store._textures[part.sheet].get_image(), rect, offset)
			restored[id] = ImageTexture.create_from_image(image)
		undo.append([rec, art, id])
		for extra in rec.atlas_parts: extra.hide()
		sprite.region_enabled = false
		sprite.texture = restored[id]
		sprite.transform = Screen._fit_of(art, 3.0).transform
	arm.view.render_target_update_mode = SubViewport.UPDATE_ONCE
	await process_frame
	await RenderingServer.frame_post_draw
	var image: Image = arm.view.get_texture().get_image()
	_check(image.save_png(DIR + key + "-control.png") == OK, "sampling control")
	for entry in undo:
		s.atlas.place(entry[0],entry[1],entry[2])
		for extra in entry[0].atlas_parts: extra.show()


## The live input run uses F packs with the same four default looks. Keep
## the paired captures separate from the variable host frame loading gate.
class DefaultSession extends Session:
	func begin() -> void:
		super()
		math_random = null
		ai_robots.assign(Game.DEFAULT_ROBOTS.slice(1))
		ai_looks = [[0,0],[0,0],[0,0]]


func _route(_args: PackedStringArray) -> void:
	view.size = Vector2i(844,280)*3
	await _steps(301)
	app.session = DefaultSession.new(SEED)
	app.session.stage = &"cinema"
	app.session.difficulty = &"normal"
	await app.show_character_select()
	await _steps(45)
	Game.seconds_source = func(): return 0
	for action in ["startBtn", "restartBtn"]:
		app.seed_math_random(SEED)
		Screen.image_probe = _image_work
		Screen.atlas_url = index_url
		_pointer(_point(action), 0, false)
		var s: Screen = app._game_swf
		if not is_instance_valid(s):
			_check(false, "live input " + action)
			break
		_check(s.live_game and not Screen.frame_locked, "live opt-in")
		Screen.atlas_url = ""
		s.test_atlas(index_url, _read, "astc")
		var loader := s.atlas
		var opened := -1
		var steps := 0
		var active := {}
		var initial: int = metrics.decode
		var admitted := {}
		var prepared := {}
		var last := 0
		var ending := []
		var peak := 0
		var jobs := {}
		var last_tick := -1
		var refs := []
		var uploads := {}
		var icons := {}
		var sheet_frames := {}
		var sheet_order := loader._queue.duplicate()
		var store := loader.store
		for j in 900:
			if not is_instance_valid(s) or app._game_swf != s or _visible("score"): break
			if s.has_meta("touch_controls"):
				var icon: Texture2D = s.get_meta("touch_controls")._icon.texture
				if icon != null and not icons.has(icon.get_instance_id()):
					icons[icon.get_instance_id()] = j
					_check(prepared.is_empty(), "late touch icon")
			var total := loader.uploads + loader.gradients.size()
			_check(total - last in [0, 1], "live frame upload budget")
			if total > last:
				uploads[str(j)] = total
				if total <= sheet_order.size(): sheet_frames[sheet_order[total - 1]] = j
				last = total
			peak = maxi(peak, store._textures.size())
			if prepared.is_empty() and s.get_meta("actors")._prefetched:
				prepared = {"frame": j, "work": _work(loader), "jobs": _jobs(s, loader)}
				_check(loader.ready and loader.uploads == 204 and loader.gradients.size() == 26, "early preparation")
				for texture in store._textures.values(): refs.append(weakref(texture))
			if admitted.is_empty() and (app.game._can_control() or app.game.state.tick > 0):
				admitted = {"frame": j, "tick": app.game.state.tick, "work": _work(loader),
					"jobs": _idle(s, loader, "admission")}
				_check(not prepared.is_empty() and loader.ready, "early play")
			if not prepared.is_empty(): _check(_work(loader) == prepared.work, "work after preparation")
			if not _visible("loading_map") and s.is_visible_in_tree() and opened < 0 and loader.ready:
				opened = j
			if opened >= 0:
				steps = j - opened
				var snap: Dictionary = app.game.get_snapshot()
				var cartoon = s.get_meta("end_cartoon")
				var frame := 0
				if cartoon.path() != "":
					var rec: Dictionary = s._by_path_rec[cartoon.path()]
					frame = rec.frame
					_check(rec.has("atlas_id") and rec.sprite.is_visible_in_tree(), "live ending art")
					if rec.has("atlas_id"): _registration(s, rec, rec.art[rec.shown_art])
					ending.append([cartoon.cartoon_name(), frame])
				metrics.trace.append([action, steps, snap.tick, Atlas.digest(var_to_bytes(snap)), frame])
				_check(last_tick < 0 or snap.tick - last_tick in [0, 1], "tick skipped")
				last_tick = snap.tick
				jobs = _idle(s, loader, "play")
				for row in s._records:
					if row.get("shown_art", -1) >= 0 and row.sprite.is_visible_in_tree():
						var art: Dictionary = row.art[row.shown_art]
						if art.has("source_piece"):
							_check(row.has("atlas_id") and store.data.index.sprites[row.atlas_id].file == art.source_piece.file,
								"missing visible art " + row.path)
				if steps in [0,1,100,101,200,201]: _touch(1, steps % 100 == 0)
				if steps == 100:
					active = loader.misses.duplicate()
					for rec in s._records:
						if rec.get("shown_art",-1) >= 0 and rec.has("atlas_id") and rec.sprite.is_visible_in_tree():
							_registration(s, rec, rec.art[rec.shown_art])
				if action == "restartBtn" and steps >= 110: break
			await _steps(1)
		Screen.image_probe = Callable()
		_check(opened >= 0 and steps >= 100 and loader.failure == "", "live route " + action)
		_check(not admitted.is_empty() and loader.uploads == 204 and peak == 204, "admission/residency")
		_check((not ending.is_empty()) == (action == "startBtn"), "live ending")
		_check(_work(loader) == prepared.work, "post-ready work")
		metrics[action] = {"prepared": prepared, "admitted": admitted, "last_jobs": jobs,
			"release_jobs": _jobs(s, loader) if is_instance_valid(s) else {}, "ending": ending, "peak": peak,
			"gradients": [loader.gradient_hits, loader.gradient_misses],
			"touch_icon_frames": icons.values(), "sheet_frames": sheet_frames,
			"upload_frames": uploads, "index_bytes": loader.index_bytes, "raw_bytes": loader.raw_bytes, "opened": opened, "steps": steps, "active_misses": active,
			"misses": loader.misses, "uploads": loader.uploads, "decodes": metrics.decode-initial}
		print(action, " opened=", opened, " steps=", steps, " misses=", loader.misses.size())
		if action == "startBtn":
			await _steps(25)
			if _hit("okBt") != null: await _tap("okBt", 20)
			_check(loader.store == null, "release on retry")
			if _hit("restartBtn") == null:
				_check(false, "missing RETRY")
				break
		else:
			app.show_main_menu()
			await _steps(10)
			_check(loader.store == null, "release on exit")
		metrics[action].released = {"textures": store._textures.size(), "groups": store._groups.size(),
			"masks": store.data._masks.size(), "gradients": loader.gradients.size()}
		_check(store._textures.is_empty() and store._groups.is_empty() and store.data._masks.is_empty()
			and loader.gradients.is_empty() and refs.all(func(r): return r.get_ref() == null), "live resources retained")
	Game.seconds_source = Callable()
	metrics.errors = errors
	FileAccess.open(DIR + "live.json", FileAccess.WRITE).store_string(JSON.stringify(metrics, "  "))


func _work(loader: Atlas) -> Array:
	return [metrics.decode, metrics.resize, metrics.texture, metrics.gradient, loader.uploads]


func _jobs(s: Screen, loader: Atlas) -> Dictionary:
	var game_keys := Screen._queued.keys().filter(func(k): return "/screens/game/" in k)
	return {"prefetch": s._prefetch_queue.size(), "waiting": s._waiting.size(), "queued": game_keys.size(),
		"sheets": loader._queue.size(), "http": int(loader._pending != ""), "buffer": loader._bytes.size()}


func _idle(s: Screen, loader: Atlas, label: String) -> Dictionary:
	var jobs := _jobs(s, loader)
	_check(jobs.values().all(func(n): return n == 0), label + str(jobs))
	return jobs


func _ending_trials() -> void:
	var results := {}
	for outcome in ["won", "lost", "timeout"]:
		var snapshot := {"round_stage": &"ending", "pending_outcome": StringName(outcome),
			"ending_timed_out": outcome == "timeout"}
		var name := Atlas.Cartoon._cartoon_for(snapshot)
		var group := "cartoons:" + name
		var arm := _arm(true)
		var s: Screen = arm.screen
		var loader := s.atlas
		var store := loader.store
		var cartoon := Atlas.Cartoon.new(s, preload("res://scripts/app.gd")._hud_path(s))
		var frames: Dictionary = cartoon._art[name].frames
		var first := {"source_piece": frames["1"]}
		_check(s._atlas_id(first) == "", "premature lookup")
		var requested := tier == "astc"
		for attempt in 300:
			await process_frame
			if not s.prepare_atlas(&"cinema"): continue
			if not requested:
				_check(loader.uploads == 128 and loader._request(group), "lossless group")
				_check(s._atlas_id(first) == "" and loader.misses.has(first.source_piece.file), "pending alias")
				loader.misses.clear() # The deliberate early miss is outside the scored sequence.
				requested = true
			elif not loader.loading and Actors._prepare_gradients(s):
				break
		_check(loader.ready and not loader.loading and loader.gradients.size() == 26, "ending preparation bound")
		_check(s._atlas_id(first) != "", "late readiness")
		_check(store.data.index.clips[group].frames.size() == 100, "clip keys")
		var warm := group if tier == "rgba" else "warm:" + group
		var sheets: Array = loader._tier.groups[warm]
		var files := {}
		var sequence := []
		var used := {}
		var lead := {}
		var before := _work(loader)
		Screen.image_probe = _image_work
		s._show_ready()
		s._flush_apply()
		for elapsed in range(int(Atlas.Cartoon.ENDING_TICKS) + 1):
			snapshot.ending_progress = elapsed / Atlas.Cartoon.ENDING_TICKS
			cartoon.update(snapshot)
			s._flush_apply()
			var n := Atlas.Cartoon.frame_at(elapsed, frames.size())
			var rec: Dictionary = s._by_path_rec[cartoon.path()]
			var id: String = store.data.index.clips[group].frames[str(n)].sprite
			_check(rec.frame == n and rec.get("atlas_id") == id and rec.get("shown_art", -1) == 0,
				"ending frame %s %s" % [name, n])
			if not errors.is_empty(): break
			var art: Dictionary = rec.art[0]
			_check(art.source_piece == frames[str(n)] and rec.sprite.is_visible_in_tree(), "ending display")
			_registration(s, rec, art)
			sequence.append(n)
			files[art.file] = true
			for part in loader._tier.tiles[store.data.index.sprites[id].tile].parts:
				used[part.sheet] = true
				if not lead.has(part.sheet): lead[part.sheet] = elapsed
			await process_frame
		cartoon.update({})
		s._flush_apply()
		Screen.image_probe = Callable()
		_check(cartoon.path() == "" and before == _work(loader) and loader.misses.is_empty(), "ending cleanup/work")
		_check(files.size() == (12 if outcome == "timeout" else 21), "ending coverage")
		_check(lead.values().count(0) == 4 or tier == "rgba", "first frame sheets")
		if tier == "astc":
			_check(used.size() == sheets.size() and sheets.size() == (30 if outcome == "timeout" else 52), "subset")
			var excluded := 0
			for row in store.data.index.clips[group].frames.values():
				var info: Dictionary = store.data.index.sprites[row.sprite]
				if info.group != group: continue
				excluded += 1
				_check(store.sprite(row.sprite).is_empty(), "unselected ID accepted")
			_check(excluded > 0 and not store.ready(group), "full group alias")
		results[name] = {"sequence": sequence, "files": files.size(), "uploads": loader.uploads,
			"first_use_tick": lead, "sheets": sheets.size(), "jobs": _idle(s, loader, "ending")}
		arm.hud.destroy()
		arm.view.free()
		_check(store._textures.is_empty() and store._groups.is_empty(), "ending retirement")
		if not errors.is_empty(): break
	metrics.endings = results


func _malformed(s: Screen) -> void:
	var raw := _read(index_url.get_file()).decompress_dynamic(32 << 20, FileAccess.COMPRESSION_DEFLATE)
	var index: Dictionary = bytes_to_var(raw)
	for fault in ["short", "wrong name", "endpoint", "tier", "version", "groups", "record", "sheet", "clip", "mask", "source", "tile", "part", "region"]:
		var bad := index.duplicate(true)
		var t: Dictionary = bad.tiers.filter(func(v): return v.format == "astc")[0]
		var group: String = t.groups.keys().filter(func(g): return g.begins_with("cartoons:"))[0]
		var id: String = bad.clips[group].frames["1"].sprite
		var tile: Dictionary = t.tiles[bad.sprites[id].tile]
		match fault:
			"short":
				bad.clips[group].frames.erase("100")
				bad.clips[group].total -= 1
			"wrong name":
				bad.clips["cartoons:unknown"] = bad.clips[group]
				bad.clips.erase(group)
			"endpoint": bad.clips[group].frames["100"].sprite = id
			"tier": bad.tiers = [null]
			"version": bad.erase("version")
			"groups": t.groups.erase("shared")
			"record": bad.sprites[id].erase("at")
			"sheet": t.groups[group].erase(tile.parts[0].sheet)
			"clip": bad.clips[group].frames.erase("2")
			"mask": bad.masks[bad.masks.keys()[0]] = "AAAA"
			"source": bad.sources[bad.sprites[id].file] = ["absent"]
			"tile": t.tiles.erase(bad.sprites[id].tile)
			"part": tile.parts.pop_back()
			"region": tile.parts[0].region[0] = t.side
		var body := var_to_bytes(bad).compress(FileAccess.COMPRESSION_DEFLATE)
		s.test_atlas(Atlas.digest(body), func(_key): return body, "astc")
		var loader := s.atlas
		_check(s.prepare_atlas(&"cinema") and loader.failure != "" and loader.store == null, "partial " + fault)
	var invalid := Atlas.new()
	invalid.start(s, index_url, _read, "webp")
	_check(not invalid.loading and invalid.failure != "", "unsupported tier")
	s.test_atlas(index_url, _read, "rgba")
	var old := s.atlas
	_check(not old._request("invalid") and not old.store.ready("invalid"), "invalid request")
	old.pump()
	s.release_atlas()
	_check(old.store == null and old._queue.is_empty() and not old.loading, "cancel partial")


## Exercise HTTPRequest itself on native loopback. Enter below the browser
## capability check only in this test, never via a production dispatch flag.
func _transport() -> void:
	var url := OS.get_environment("ATLAS_HTTP")
	var results := {}
	for mode_name in ["cancel", "status", "oversize", "corrupt", "timeout", "ok"]:
		var s := Screen.new()
		s.screen_name = &"game"
		root.add_child(s)
		s.set_process(false)
		var loader := Atlas.new()
		s.atlas = loader
		loader._format = "astc"
		loader._owner = s
		loader._base = url + "/" + mode_name
		loader._index_hash = index_url.get_file()
		loader._fetch(loader._index_hash)
		var serial := loader._serial
		var request := loader._http
		_check(request.download_file == "" and request.body_size_limit == Atlas.INDEX_LIMIT and request.timeout == 15, "index bounds")
		if mode_name == "cancel":
			s.free()
			loader._received(HTTPRequest.RESULT_SUCCESS, 200, [], _read(index_url.get_file()), serial)
			_check(loader.store == null and loader._owner == null and not loader.loading, "stale HTTP")
			continue
		var start := Time.get_ticks_msec()
		var last := -1
		var count := 0
		while loader.loading and Time.get_ticks_msec() - start < 60000:
			await process_frame
			loader.pump()
			loader.pump()
			if loader._http != null and loader._pending != loader._index_hash:
				_check(loader._http.download_file == "" and loader._http.body_size_limit == 1 << 20, "HTTP sheet bounds")
			if loader.uploads != count:
				_check(loader.uploads == count + 1 and Engine.get_process_frames() > last and loader._bytes.is_empty(), "HTTP budget")
				last = Engine.get_process_frames()
				count = loader.uploads
		_check(not loader.loading, "HTTP stalled " + mode_name)
		if mode_name == "ok":
			_check(loader.ready and count == 204 and loader.store._textures.size() == count, "HTTP ready")
		else:
			_check(s.prepare_atlas(&"cinema") and s.atlas == null and loader.failure != "", "HTTP fallback " + mode_name)
		results[mode_name] = {"uploads": count, "failure": loader.failure}
		s.free()
		_check(loader._bytes.is_empty() and loader._http == null and loader.store == null, "HTTP teardown")
	FileAccess.open(DIR + "http.json", FileAccess.WRITE).store_string(JSON.stringify(results))
	if errors.is_empty(): print("PASS transport")
	quit(int(not errors.is_empty()))


func _failed_ending() -> void:
	var arm := _arm(true)
	var s: Screen = arm.screen
	var loader := s.atlas
	var store := loader.store
	var target: String = loader._hashes[loader._queue.back()]
	var calls := []
	loader._provider = func(key):
		var body := _read(key)
		if key == target: body[-1] ^= 1
		return body
	Screen.image_probe = func(kind, path): calls.append([kind, path])
	for attempt in 300:
		await process_frame
		if s.prepare_atlas(&"cinema"): break
	_check(loader.failure != "" and loader.uploads == 203 and s.atlas == null, "ending sheet failure")
	s._show_ready()
	s._flush_apply()
	_check(not calls.is_empty() and s._waiting.is_empty(), "failed preparation did not resume source")
	Screen.image_probe = Callable()
	_check(store._textures.is_empty() and store._groups.is_empty(), "partial release")
	for rec in s._records:
		_check(not rec.has("atlas_id") and not rec.has("atlas_parts"), "failed group retained")
	s.test_atlas(index_url, _read, "astc")
	var fresh := s.atlas
	await process_frame
	_check(not s.prepare_atlas(&"cinema") and fresh.uploads == 1, "new request")
	arm.hud.destroy()
	arm.view.free()
	_check(fresh.store == null and fresh._owner == null and fresh._queue.is_empty(), "scene replacement")
	metrics.failed_ending = {"released": loader.uploads, "fallback_events": calls.size()}
