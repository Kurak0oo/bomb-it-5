extends SceneTree
## Run on a disposable imported project. Arguments are format (or source),
## both bake roots, both hash manifests, F packs root, output directory, run.
## The same scene driver runs against the dispatch reference without Direct.
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const Swf = preload("res://scripts/ui/swf_screen.gd")
const Packs = preload("res://scripts/web_packs.gd")
const Safe = preload("res://scripts/ui/safe_area.gd")
const Touch = preload("res://scripts/ui/touch_controls.gd")
const Preview = preload("res://scripts/ui/controls_preview.gd")
const Game = preload("res://scripts/game.gd")
const Main = preload("res://scenes/main.tscn")
const SCREEN_GROUPS := ["settings:preview", "powerups", "settings", "game_win:snow"]
const ACTOR_GROUPS := ["shared", "r0"]
const SEED := 4242
var direct
var screens: Store
var cinema: Store
var tier: String
var target: String
var view: SubViewport
var app
var leases := []
var reads := {}
var errors := []
var result := {"states": {}, "trace": [], "hits": 0, "misses": [], "checks": 0, "geometry": 0.0}
var fallback := false
var generation := 0
var regions := {}
var grid := ""


## App.show_settings_hub keeps the controls SWF and the live preview on separate
## clocks. Each owner runs once in its normal order before the viewport draws.
class FrameCapture extends Node:
	var saved_age: int
	var was_processing: bool
	var observed_age := -1

	static func attach(target: Node) -> FrameCapture:
		if not target.is_inside_tree() or target.has_node("FrameCapture"): return null
		var capture := FrameCapture.new()
		capture.name = "FrameCapture"
		capture.saved_age = capture.age(target)
		capture.was_processing = target.is_processing()
		capture.process_priority = target.process_priority + 1
		target.add_child(capture)
		return capture

	func age(target: Node) -> int:
		if target is Swf: return target.frames_since_created
		return (target as Preview).loop_age

	func _process(_delta: float) -> void:
		var target := get_parent()
		observed_age = age(target)
		target.set_process(false)
		set_process(false)

	func at_rendered_step() -> bool:
		if not is_inside_tree(): return false
		var target := get_parent()
		return was_processing and observed_age == saved_age + 1 and age(target) == observed_age and not target.is_processing()

	func _exit_tree() -> void:
		if observed_age >= 0:
			get_parent().set_process(was_processing)
		set_process(false)


## A playback may outlive its player on the mixer thread. Borrow only integer
## IDs from this fixture. Sampling a stopped player would create a spurious error.
class FixtureAudio extends RefCounted:
	var owner_id: int
	var streams := {}
	var players := {}
	var playbacks := {}

	func sample() -> void:
		if not is_instance_id_valid(owner_id): return
		var owner := instance_from_id(owner_id) as Node
		for player in owner.get_children():
			if player is AudioStreamPlayer:
				var pid := player.get_instance_id()
				players[pid] = str(player.name)
				if player.stream != null and player.playing and player.has_stream_playback():
					var playback: AudioStreamPlayback = player.get_stream_playback()
					playbacks[playback.get_instance_id()] = [player.stream.get_instance_id(), pid]

	func sample_streams(owner: Node) -> void:
		for key in owner._streams:
			var stream: AudioStream = owner._streams[key]
			if stream != null: streams[stream.get_instance_id()] = key

	func covers(track: String, player_name: String) -> bool:
		for link: Array in playbacks.values():
			if streams.get(link[0]) == track and players.get(link[1]) == player_name: return true
		return false

	func survivors() -> Array:
		var ids := []
		for id: int in streams:
			if is_instance_id_valid(id): ids.append(id)
		for id: int in playbacks:
			if is_instance_id_valid(id): ids.append(id)
		return ids


var audio := FixtureAudio.new()
const DISPOSAL_USEC := 2_000_000
const DISPOSAL_POLL_LIMIT := 65_536


func _audio_disposed() -> bool:
	if is_instance_id_valid(audio.owner_id) or audio.players.keys().any(is_instance_id_valid):
		printerr("FAIL fixture audio owner or player survived teardown")
		return false
	if not audio.covers("gameMusic_1@loop", "GameMusic") or not audio.covers("uiMusic@loop", "UiMusic"):
		printerr("FAIL fixture music playback coverage")
		return false
	var deadline := Time.get_ticks_usec() + DISPOSAL_USEC
	var polls := 0
	var alive := audio.survivors()
	while not alive.is_empty():
		if polls >= DISPOSAL_POLL_LIMIT or Time.get_ticks_usec() >= deadline:
			printerr("FAIL fixture audio disposal timeout ", alive)
			return false
		await process_frame
		polls += 1
		alive = audio.survivors()
		if Time.get_ticks_usec() > deadline:
			printerr("FAIL fixture audio disposal deadline ", alive)
			return false
	return true


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, detail: String) -> void:
	result.checks += 1
	if not ok and errors.size() < 12:
		errors.append(detail)
		printerr("FAIL ", detail)


func _read(file: String, path: String, hashes: Dictionary) -> PackedByteArray:
	var frame := Engine.get_process_frames()
	_check(not reads.has(frame), "combined provider budget")
	reads[frame] = file
	var bytes := FileAccess.get_file_as_bytes(path.path_join(file))
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	digest.update(bytes)
	if digest.finish().hex_encode() != hashes.get(file):
		_check(false, "unverified provider data " + file)
		return PackedByteArray()
	return bytes


func _json(path: String) -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(path))


func _prepare(args: PackedStringArray) -> void:
	direct = load("res://scripts/ui/direct_atlas.gd")
	screens = Store.new(_json(args[1].path_join("index.json")), _read.bind(args[1], _json(args[3]).sha256))
	cinema = Store.new(_json(args[2].path_join("index.json")), _read.bind(args[2], _json(args[4]).sha256))
	var owner := Control.new()
	for store in [screens, cinema]:
		var groups := SCREEN_GROUPS if store == screens else ACTOR_GROUPS
		for group in groups:
			_check(store.request(group, 2.25, [tier], tier), "request " + group)
		_check(not direct.new().bind(owner, 1, tier, screens, cinema, groups), "pending rejection")
		while not groups.all(func(g): return store.ready(g)):
			store.pump()
			_check(not store.pump(), "second pump")
			if not errors.is_empty() or not store.data.missing.is_empty() or reads.size() > 300:
				_check(false, "provider failure")
				owner.free()
				return
			await process_frame
	owner.free()
	result.uploads = reads.size()
	_check(reads.size() == screens._textures.size() + cinema._textures.size(), "one upload per sheet")
	print("Prepared ", tier, " ", reads.size())


func _page(node: Node) -> void:
	if direct == null or node != app.screen: return
	var groups := []
	match String(app.current):
		"controls": groups = ["settings:preview", "powerups", "settings", "shared", "r0"]
		"game": groups = ["shared"]
		"game_win": groups = ["game_win:snow"]
		_: return
	var lease = direct.new()
	generation += 1
	_check(lease.bind(node, generation, tier, screens, cinema, groups), "page " + String(node.name))
	leases.append(lease)


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 8:
		printerr("Expected format, two roots, two manifests, packs, output, run")
		quit(1)
		return
	tier = args[0]
	target = args[6]
	if tier != "source": await _prepare(args)
	if not errors.is_empty():
		quit(1)
		return
	Swf.frame_locked = true
	Game.seconds_source = func(): return 0
	Packs.test_root = args[5]
	Safe.override = [0, 0, 0, 0]
	seed(SEED)
	view = SubViewport.new()
	view.size = Vector2i(2100, 1530)
	view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(view)
	app = Main.instantiate()
	app.save_path = "user://direct.json"
	app.seed_math_random(SEED)
	app.session._rng.seed = SEED
	app.child_entered_tree.connect(_page)
	view.add_child(app)
	if args[7] != "revert":
		audio.owner_id = app.audio.get_instance_id()
		process_frame.connect(audio.sample)
	while Packs.active.busy: await process_frame
	await process_frame
	for dimensions in [Vector2i(2100, 1530), Vector2i(1560, 720)]:
		grid = str(dimensions.x) + "-"
		view.size = dimensions
		Safe.override = [0, 0, 0, 0] if dimensions.x == 2100 else [108, 0, 108, 38]
		await app.show_settings_hub(&"sound")
		await _steps(30)
		var hub = app.screen.get_node("SettingsHub")
		if args[7] == "revert":
			var reverted: bool = hub.pages.guide.power_ups.texture is ImageTexture and leases.back().hits == 0
			view.free()
			await _steps(3)
			for store in [screens, cinema]:
				for group in store._groups.keys(): store.release(group)
				_check(store._textures.is_empty() and store._groups.is_empty(), "reversion teardown")
			Swf.finish_warming()
			Game.seconds_source = Callable()
			await _steps(2)
			if reverted and errors.is_empty():
				print("REVERSION eager guide reads source with prepared groups")
				quit(1)
			else:
				quit(2)
			return
		await _hub(hub)
		if not errors.is_empty(): break
		await _game()
		await _win()
		if not errors.is_empty(): break
	if errors.is_empty():
		await _contrast()
		await _controls()
		if direct != null: await _negative()
	process_frame.disconnect(audio.sample)
	audio.sample()
	audio.sample_streams(app.audio)
	view.free()
	await _steps(3)
	if direct != null:
		_check(result.uploads == reads.size(), "no in-play uploads")
		for lease in leases:
			result.hits += lease.hits
			_check(lease._pins.is_empty(), "lease retired")
			if not lease.misses.is_empty(): result.misses.append(lease.misses)
		var refs := []
		for store in [screens, cinema]:
			for texture in store._textures.values(): refs.append(weakref(texture))
			for group in store._groups.keys(): store.release(group)
			_check(store._textures.is_empty() and store._groups.is_empty(), "no sheets")
		await _steps(2)
		result.alive = refs.filter(func(ref): return ref.get_ref() != null).size()
		_check(result.alive == 0, "live sheet references %d" % result.alive)
	_check(Packs.missing.is_empty(), "pack coverage")
	Swf.finish_warming()
	Game.seconds_source = Callable()
	FileAccess.open(target.path_join("state.json"), FileAccess.WRITE).store_string(JSON.stringify(result))
	if not await _audio_disposed(): errors.append("fixture audio disposal")
	print("PASS direct " if errors.is_empty() else "FAIL direct ", tier, " ", result.checks, " checks, ", result.states.size(), " scenes ", result.misses)
	quit(int(not errors.is_empty()))


func _steps(n: int) -> void:
	for i in n: await process_frame


func _mouse(at: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.position = at
	event.global_position = at
	view.push_input(event, true)


func _click(at: Vector2) -> void:
	_mouse(at, true)
	await process_frame
	_mouse(at, false)
	await _steps(2)


func _part(control, index: int) -> void:
	await _click(control.get_global_transform() * control.part_rect(index).get_center())


func _snap(label: String, state: Array) -> void:
	var key := grid + label
	result.states[key] = str(state)
	result.get_or_add("regions", {})[key] = regions.duplicate()
	regions.clear()
	var captures: Array[FrameCapture] = []
	if app.current == &"settings_hub":
		var background := app.screen.get_node_or_null("Swf_controls") as Swf
		var hub = app.screen.get_node_or_null("SettingsHub")
		if background == null or hub == null or background.get_meta("settings_hub", null) != hub:
			_check(false, key + " missing settings capture owner")
			return
		captures.append(FrameCapture.attach(background))
		var preview: Preview = hub.pages.controls.preview
		if preview.is_visible_in_tree():
			captures.append(FrameCapture.attach(preview))
	view.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	_verify_capture(captures, key + " at draw")
	var image := view.get_texture().get_image()
	_check(image != null and image.get_size() == view.size, key + " rendered")
	_check(image.save_png(target.path_join(key + ".png")) == OK, key)
	await process_frame
	_verify_capture(captures, key + " during readback")
	for capture in captures:
		if is_instance_valid(capture): capture.free()


func _verify_capture(captures: Array[FrameCapture], detail: String) -> void:
	for capture in captures:
		if not is_instance_valid(capture) or not capture.at_rendered_step():
			_check(false, detail + " expected one automatic settings update")


func _icon(node: Sprite2D, radius: float, center: Vector2, source := false) -> Array:
	var h := maxi(1, roundi(radius * 1.25))
	var extent := Vector2(maxi(1, roundi(108.0 * h / 136.0)), h)
	_check(node.texture != null, "icon present")
	if node.texture == null: return []
	_check((node.texture is ImageTexture) == (direct == null or source), "icon provider")
	var actual := node.texture.get_size() * node.scale
	var error := actual.distance_to(extent)
	_check(error <= 0.01 and node.centered and node.position == (center - Vector2(0, radius * 0.05)).round(), "icon geometry")
	result.geometry = maxf(result.geometry, error)
	_check(node.material.blend_mode == CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA, "icon blend")
	_region("bomb", node.get_global_transform() * node.get_rect())
	return [extent, node.position, node.modulate, node.visible]


func _region(label: String, box: Rect2) -> void:
	regions[label] = [box.position.x, box.position.y, box.size.x, box.size.y]


func _hub(hub) -> void:
	var guide = hub.pages.guide
	var controls = hub.pages.controls
	var p = controls.preview
	_check(hub.visible and hub.tab == &"sound", "initial sound")
	for rect in [guide.power_ups] + guide.mode_cards:
		_check(rect.texture != null, "hidden image")
		if direct != null:
			_check(not rect.texture is ImageTexture and rect.material != null and rect.material.blend_mode == CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA and rect.texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR, "guide sampling")
		else:
			_check(rect.texture is ImageTexture and rect.material == null and rect.texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS, "guide source")
	await _snap("sound", _tabs(hub))
	await _click(hub.tab_buttons.controls.get_global_rect().get_center())
	_check(hub.tab == &"controls", "select controls")
	for index in [0, 1, 2]:
		await _part(controls.bomb_size, index)
		await _part(controls.stick_size, index)
		_check(controls.store.bomb_size == controls.SIZES[index], "size selection")
		var pos: Vector2 = p.get_global_transform() * p.bomb_center
		_mouse(pos, true)
		await _steps(2)
		_check(p.touch.bomb_held(), "preview press")
		await _snap("controls" + str(index), _tabs(hub) + _preview(p))
		_mouse(pos, false)
		await _steps(2)
	var stick: Vector2 = p.get_global_transform() * p.stick_center
	_mouse(stick, true)
	var drag := InputEventMouseMotion.new()
	drag.button_mask = MOUSE_BUTTON_MASK_LEFT
	drag.position = p.get_global_transform() * (p.stick_center + Vector2.RIGHT * p.stick_radius)
	drag.global_position = drag.position
	drag.relative = drag.position - stick
	view.push_input(drag, true)
	var before: Vector2 = p.actor.position
	for tick in 13:
		await process_frame
		result.trace.append(str(_preview(p)))
		if tick in [2, 9]: await _snap("walk" + str(tick), _preview(p))
	_mouse(drag.position, false)
	_check(p.actor.position.x > before.x and p.clip_class.ends_with("_Right"), "live walk")
	await _click(hub.tab_buttons.guide.get_global_rect().get_center())
	for i in 3:
		await _part(guide.tabs, i)
		_check(guide.part == guide.PARTS[i] and hub.tab == &"guide", "guide subpage")
		var state := _tabs(hub)
		for rect in [guide.power_ups] + guide.mode_cards:
			if rect.visible: _region(rect.name, rect.get_global_rect())
			state.append([rect.get_global_rect(), rect.visible, rect.texture.get_size(), rect.stretch_mode])
		if i == 0:
			var card = guide.cards[1]
			var size: Vector2 = card.map.size
			state.append(_icon(card.icon, minf(size.x, size.y) * 0.34, size * 0.5))
		await _snap(str(guide.part), state)
	await _part(guide.tabs, 0)
	await _click(guide.try_button.get_global_rect().get_center())
	_check(hub.tab == &"controls", "try controls")
	if direct != null:
		_check(leases.back().misses.is_empty(), "hub misses " + str(leases.back().misses))
		_check(p._textures.is_empty() and Touch._bomb_image == null, "no source preview")
		for card in guide.cards: _check(card.map._textures.is_empty(), "no source guide map")


func _tabs(hub) -> Array:
	var state := [hub.tab, hub.pages.guide.part, hub.design_scale]
	for tab in hub.TABS:
		var page = hub.pages[tab]
		_check(page.visible == (hub.tab == tab), "hidden tab")
		state.append([page.visible, page.get_global_rect(), hub.tab_buttons[tab].get_global_rect()])
	return state


func _preview(p) -> Array:
	_region("map", p.get_global_rect())
	return [p.actor.position, p.clip_class, p.frame, p.loop_age, p.touch.direction(), p.touch.stick_area,
			p.touch.bomb_area, p.board_origin(), p.board_scale(), p.clip_contents, p.get_global_rect(),
			_icon(p._icon, p.bomb_radius, p.bomb_center, fallback)]


func _game() -> void:
	app.session.stage = &"cinema"
	app.session.mode = &"arcade"
	app.session.robot = 0
	app.session.body = 0
	app.session.hat = 0
	app.start_session()
	for i in 200:
		if app.current == &"playing" and app.game._can_control(): break
		await process_frame
	_check(app.current == &"playing" and app.game._can_control(), "admission")
	var hud = app._game_swf.get_meta("touch_controls")
	await _steps(8)
	_check(app.game.state.tick > 0 and hud.is_visible_in_tree(), "live board")
	if direct != null:
		var saved := Packs.actors
		Packs.actors = {}
		hud._icon.texture = null
		hud.layout()
		_check(hud._icon.texture == null, "late actor wait")
		Packs.actors = saved
		hud._process(0.0)
		_check(hud._icon.texture != null and not hud._icon.texture is ImageTexture, "late actor recovered")
	for size in [&"s", &"m", &"l"]:
		Touch.apply_settings(size, size, 20 if size == &"s" else 100)
		hud.layout()
		await _steps(2)
		await _snap("game-" + size, _hud(hud))
	var event := InputEventScreenTouch.new()
	event.index = 1
	event.position = hud.bomb_center
	for down in [true, false]:
		event.pressed = down
		view.push_input(event, true)
		await _steps(2)
		_check(hud.touch.bomb_held() == down, "HUD press")
		if down: await _snap("pressed", _hud(hud))
	app.game.toggle_pause()
	await _steps(10)
	_check(app.game.paused and not hud.touch.bomb_area.has_area(), "paused")
	await _snap("pause", _hud(hud))
	app.game.toggle_pause()
	await _steps(3)
	_check(not app.game.paused and hud.touch.bomb_area.has_area(), "resumed")
	await _snap("resume", _hud(hud))
	if direct != null:
		_check(leases.back().misses.is_empty() and Touch._bomb_image == null, "no HUD PNG")


func _hud(hud) -> Array:
	return [app.game.paused, app.game.state.tick, app.game.state.outcome, app.game.state.bombs.size(),
			hud.board_rect(), hud.touch.stick_area, hud.touch.bomb_area, hud.touch.bomb_held(),
			hud._results, _icon(hud._icon, hud.bomb_radius, hud.bomb_center)]


func _win() -> void:
	await app.show_end(true, 0)
	var screen = app.screen.get_child(0)
	var snow = screen.get_node("FallSnow")
	_check(snow._totalFrame == 6, "six frames")
	if direct != null: _check(snow._snow.is_empty() and leases.back().misses.is_empty(), "no snow PNG")
	var used := {}
	for tick in 137:
		await process_frame
		var state := [screen.frames_since_created, snow._made, snow._myTimer.duplicate(), app.math_random._u_value]
		for bitmap in snow._snowMcArr:
			var index: int = snow._snowArr.find(bitmap.texture)
			used[index] = true
			_check(index >= 0 and bitmap.texture.get_size() == Vector2(25, 25) and not bitmap.centered and
					bitmap.material.shader == snow.COLOR_SHADER and bitmap.texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR, "snow draw")
			state.append([bitmap.name, bitmap.transform, index, snow._snowIndexArr[bitmap],
					bitmap.material.get_shader_parameter("offset"), bitmap.get_index()])
		result.trace.append(str(state))
		if tick >= 125 and tick < 131: await _snap("win" + str(tick), state)
	_check(used.size() == 6, "all randomized snow frames")


func _contrast() -> void:
	# Real TextureRects on two opaque backgrounds, including full-size native
	# drawing. The same hub above exercises the shipped fit, tabs and clip.
	await app.show_settings_hub(&"guide", &"power_ups")
	await _steps(30)
	var hub = app.screen.get_node("SettingsHub")
	var guide = hub.pages.guide
	var rect = guide.power_ups
	view.size = Vector2i(1600, 1200)
	await _steps(2)
	var bg := ColorRect.new()
	app.screen.add_child(bg)
	bg.size = Vector2(view.size)
	rect.reparent(bg, false)
	for size in [Vector2(1401, 1032), Vector2(351, 258)]:
		rect.size = size
		rect.position = ((bg.size - size) * 0.5).floor()
		for color in [Color.BLACK, Color.WHITE]:
			bg.color = color
			_region("PowerUps", rect.get_global_rect())
			await _snap("border-%d-%d" % [size.x, color.r], [rect.get_global_rect(), color])
	rect.reparent(guide, false)
	bg.free()
	view.size = Vector2i(1560, 720)
	await _steps(2)


func _controls() -> void:
	fallback = true
	app.session.body = 1
	await app.show_settings_hub(&"controls")
	await _steps(30)
	var preview = app.screen.get_node("SettingsHub").pages.controls.preview
	await _snap("outfit", _preview(preview))
	_check(preview.body == 1 and not preview._textures.is_empty(), "source outfit")
	if direct != null:
		_check(direct.of(preview) == leases.back() and not leases.back().misses.is_empty(), "counted outfit fallback")


func _negative() -> void:
	var old := Control.new()
	var page := Control.new()
	var a = direct.new()
	var b = direct.new()
	var shared := ["shared"]
	_check(not a.bind(old, 0, tier, screens, cinema, shared), "invalid generation")
	_check(not a.bind(old, 1, tier, cinema, screens, shared), "wrong source")
	_check(not a.bind(old, 1, "rgba" if tier == "astc" else "astc", screens, cinema, shared), "wrong format")
	_check(not a.bind(old, 1, tier, screens, cinema, ["shared", "absent"]), "transactional group failure")
	_check(a.bind(old, 1, tier, null, cinema, shared), "old outside tree")
	_check(not b.bind(old, 2, tier, null, cinema, shared), "duplicate binding")
	_check(b.bind(page, 2, tier, screens, cinema, shared + SCREEN_GROUPS), "new outside tree")
	var first: Dictionary = Packs.actors.played.bomb0["0"]
	_check(a.lookup(page, "shared", "", first) == null, "wrong owner")
	_check(a.lookup(old, "shared", "", first) != null, "concurrent old")
	a.release()
	_check(not direct.new().bind(old, 1, tier, null, cinema, shared), "stale generation")
	_check(a.lookup(old, "shared", "", first) == null, "dead lease")
	old.free()
	_check(b.lookup(page, "shared", "", first) != null, "new owner still usable")
	for key in ["file", "pixel_size", "pixel_origin", "scale", "at"]:
		var wrong := first.duplicate(true)
		if key == "file": wrong.file = "other/" + first.file
		elif key == "scale": wrong.scale += 0.1
		else: wrong[key][0] += 1
		_check(b.lookup(page, "shared", "", wrong) == null, "wrong " + key)
	_check(b.lookup(page, "shared", "", first, "played:bomb0", "999") == null, "wrong frame")
	var ids: Array = cinema.data.index.sources[first.file]
	ids.append(ids[0])
	_check(b.lookup(page, "shared", "", first) == null, "ambiguous registration")
	ids.pop_back()
	var state: Dictionary = cinema._groups.shared
	cinema._groups.shared = state.duplicate()
	_check(b.lookup(page, "shared", "", first) == null, "recreated group identity")
	cinema._groups.shared = state
	var data := Preview._load()
	var blank := 0
	var multiple := 0
	for art in data.tiles.values():
		var image = b.lookup(page, "settings:preview", "game/", art)
		_check(image != null, "tile registration")
		if image != null and image.parts.is_empty(): blank += 1
		if screens.data.index.sources["game/" + art.file].size() > 1: multiple += 1
	_check(data.tiles.size() == 48 and blank > 0 and multiple > 0, "all tile keys, blanks and aliases")
	var floor_id = screens.data.index.sources["game/" + data.floor.file][0]
	var tile = screens._groups["settings:preview"].tier.tiles[screens.data.index.sprites[floor_id].tile]
	var removed = tile.parts.pop_back()
	_check(b.lookup(page, "settings:preview", "game/", data.floor) == null, "missing split part")
	var preview := Preview.new(0, 0, 0, Rect2i(0, 0, 17, 6), false)
	preview.size = Vector2(700, 300)
	page.add_child(preview)
	view.add_child(page)
	await _steps(2)
	_check(not preview._textures.is_empty() and preview._art.texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS, "complete source draw")
	tile.parts.append(removed)
	var size = tile.size[0]
	tile.size[0] += 1
	_check(b.lookup(page, "settings:preview", "game/", data.floor) == null, "wrong grid")
	tile.size[0] = size
	preview._art.queue_redraw()
	await _steps(2)
	_check(preview._art.texture_filter == CanvasItem.TEXTURE_FILTER_LINEAR, "restored split draw")
	var guide = preload("res://scripts/ui/settings_guide_page.gd").new()
	page.add_child(guide)
	_check(not guide.power_ups.texture is ImageTexture, "second hub admitted")
	b.release()
	_check(guide.power_ups.texture is ImageTexture and guide.power_ups.material == null, "resident fallback on revoke")
	b.release()
	page.free()
	result.controls = {"wrong_owner": a.misses, "invalid_inputs": b.misses, "tiles": data.tiles.size(),
			"blank": blank, "multiple": multiple, "floor_parts": tile.parts.size()}
