extends SceneTree
## Run with -- index.json sha256.json recipe.json menu.pck. Files are read
## one response at a time by the test transport only.
const MenuWindow = preload("res://scripts/ui/menu_window.gd")
const Screen = preload("res://scripts/ui/swf_screen.gd")
const Packs = preload("res://scripts/web_packs.gd")
const Atlas = preload("res://scripts/ui/swf_atlas.gd")
const App = preload("res://scripts/app.gd")
const Menu := "res://original/screens/menu/manifest.json"
const COUNT := 1216
var args := OS.get_cmdline_user_args()
var motion
var hashes: Dictionary
var original: Dictionary
var phone: Dictionary
var tier: Dictionary
var peaks := {}
var trace := []
var results := {}
var faults := []
var control_uploads := []
var probes := []
var seen := {}
var textures := {}
var stats: Dictionary
var failed := false


func check(ok: bool, detail: Variant) -> bool:
	if not ok and not failed:
		failed = true
		printerr("FAIL menu window ", detail)
	return ok


func negative(ok: bool, label: String) -> void:
	if check(ok, label): faults.append(label)


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if args.size() != 4:
		printerr("need index.json sha256.json recipe.json menu.pck")
		quit(1)
		return
	var script = load("res://scripts/ui/menu_motion.gd")
	if script == null:
		quit(1)
		return
	motion = script.new()
	hashes = JSON.parse_string(FileAccess.get_file_as_string(args[1]))
	original = JSON.parse_string(FileAccess.get_file_as_string(Menu))
	phone = JSON.parse_string(FileAccess.get_file_as_string(App.PHONE_ART))
	Screen.image_probe = func(op, file): probes.append([op, file])
	for web in [false, true]:
		if web:
			Packs.test_root = args[3].get_base_dir()
			check(ProjectSettings.load_resource_pack(args[3]), "F")
		var atlas := FileAccess.get_file_as_bytes(args[0])
		var recipe := FileAccess.get_file_as_bytes(args[2])
		var scene := FileAccess.get_file_as_bytes("res://scenes/swf/menu.json")
		var pack := FileAccess.get_file_as_bytes(Menu)
		atlas[atlas.size() / 2] ^= 1
		negative(not motion.configure(recipe, atlas, scene, pack), "mutated index " + str(web))
		atlas[atlas.size() / 2] ^= 1
		if not check(motion.configure(recipe, atlas, scene, pack), "configure"): break
		Packs.layouts[&"menu"] = motion.layout
		Packs.manifests[&"menu"] = motion.manifest
		tier = motion.index.tiers[1]
		for entry in motion.layout.nodes:
			if entry.role != "sequence": continue
			# Independently identify constant-geometry leaves and peak keys.
			if entry.track.size() != entry.art_frames.size(): continue
			var peak: Array = entry.track[0]
			var constant := true
			for row in entry.track:
				if row[1].slice(0, 9) != peak[1].slice(0, 9): constant = false
				if row[1][9] > peak[1][9]: peak = row
			if constant: peaks[entry.path] = peak
		check(peaks.size() == 4, "peaks")
		if not web:
			await _controls()
			if not failed: await _play("ordinary", 60)
			if not failed: await _play("slow", 35)
		else:
			if not failed: await _play("phone", 60)
			if not failed: await _play("outage", 60)
			if not failed: await _play("loss", 60)
		motion.clear()
		if failed: break
	Packs.layouts.clear()
	Packs.manifests.clear()
	Packs.test_root = ""
	Screen.image_probe = Callable()
	check(probes.is_empty(), ["hidden source loads", probes.size()])
	if not failed:
		print("RESULT ", JSON.stringify({"runs": results, "controls": faults, "control_uploads": control_uploads, "source_loads": probes.size()}))
		print("PASS menu window ", results.size(), " x ", COUNT)
	quit(int(failed))


func _menu():
	var screen := Screen.create(&"menu")
	var app := App.new()
	app._relabel_settings(screen)
	app.free()
	# Exercise real cover placement without fit's deferred source refresh.
	screen.cover = true
	screen.view_rect = Rect2(Vector2.ZERO, Screen.STAGE)
	screen._fit_cover()
	screen._apply(0)
	for path in original.sequences: screen._sprite(screen._by_path_rec[path])
	check(motion.attach(screen), "attach")
	return screen


func _bytes(ticket: Dictionary) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(args[0].get_base_dir().path_join(ticket.file))


func _control_upload(w: MenuWindow, request: Dictionary, data: PackedByteArray) -> bool:
	if not w.pump(request, data): return false
	control_uploads.append([Engine.get_process_frames(), request.file, data.size()])
	return true


func _controls() -> void:
	var screen = _menu()
	var w := MenuWindow.new()
	negative(not w.bind_menu(motion, screen, tier, hashes, 65) and w.reason == "capacity", "over cap")
	negative(not w.bind_menu(motion, screen, tier, hashes, 12) and w.reason == "capacity", "impossible")
	for wrong in [motion.index.tiers[0], tier.duplicate()]:
		negative(not w.bind_menu(motion, screen, wrong, hashes) and w.reason == "tier", "tier " + wrong.format)
	var changed := hashes.duplicate()
	changed[tier.groups.menu[0]] = "wrong"
	negative(not w.bind_menu(motion, screen, tier, changed) and w.reason == "sheet identity", "bad manifest")
	if not check(w.bind_menu(motion, screen, tier, hashes), ["bind", w.reason]): return
	var other := MenuWindow.new()
	check(other.bind_menu(motion, screen, tier, hashes), "competing window")
	var req := w.next_request(0)
	var pending := w.upcoming(0)
	check(pending.size() == 64 and pending.is_read_only() and pending[0].is_read_only() \
		and pending[0] == req and pending.back().deadline > 0, "parallel requests")
	negative(not w.pump(pending[1], _bytes(pending[1])) and w.reason == "stale", "out of order")
	var data := _bytes(req)
	var wrong := req.duplicate()
	wrong.file = "unregistered"
	negative(not w.pump(wrong, data) and w.reason == "stale", "wrong ticket")
	negative(not other.pump(req, data) and other.reason == "stale", "other window")
	negative(not w.pump(req, PackedByteArray()) and w.reason == "unavailable", "no provider")
	for fault in ["truncated", "oversize", "corrupt", "wrong file"]:
		await process_frame
		var bad := data
		match fault:
			"truncated": bad = data.slice(1)
			"oversize": bad = data + PackedByteArray([1])
			"corrupt":
				bad = data.duplicate()
				bad[0] ^= 1
			"wrong file":
				var file: String = tier.groups.menu[0] if tier.groups.menu[0] != req.file else tier.groups.menu[1]
				bad = _bytes({"file": file})
		var why := "length" if fault in ["oversize", "truncated"] else "digest"
		negative(not w.pump(req, bad) and w.reason == why and w.live_count() == 0, fault)
	await process_frame
	check(_control_upload(w, req, data), "repaired")
	negative(not w.pump(req, data) and w.reason == "stale", "replay")
	negative(not other.pump(other.next_request(0), data) and other.reason == "busy", "shared slot")
	negative(not Atlas.claim_upload(), "gradient conflict")
	await process_frame
	check(_control_upload(other, other.next_request(0), data), "second consumer")
	other.release()
	check(other.live_count() == 0, "other released")
	var stale := w.next_request(0)
	var old_screen: WeakRef = weakref(screen)
	var replacement = _menu()
	negative(not w.pump(stale, data) and w.reason == "owner" and w.live_count() == 0, "replaced")
	screen.free()
	check(old_screen.get_ref() == null, "weak owner")
	screen = replacement
	for i in 3:
		check(w.bind_menu(motion, screen, tier, hashes), "rapid bind")
		await process_frame
		check(_control_upload(w, w.next_request(0), data), "rapid upload")
		w.release()
		w.release()
		check(w.live_count() == 0, "rapid release")
	check(w.bind_menu(motion, screen, tier, hashes, 21), "tight budget")
	negative(not w.pump(req, data) and w.reason == "stale", "old generation")
	for i in 21:
		await process_frame
		req = w.next_request(0)
		if not check(not req.is_empty() and _control_upload(w, req, _bytes(req)), "tight preload"): break
	var held := w.present(0)
	if not check(not held.is_empty(), ["opening", w.reason]): return
	var path: String = original.sequences.keys()[0]
	var rec: Dictionary = screen._by_path_rec[path]
	var art: Dictionary = rec.art[rec.want_art]
	var old = art.pixel_origin
	art.pixel_origin = old + Vector2.ONE
	negative(w.present(0).is_empty() and w.reason == "pick " + path and w.displayed == 0, "registration")
	art.pixel_origin = old
	var button: Dictionary = screen._by_name.startGame
	var item: Dictionary = button.art[button.want_art]
	var file: String = item.file
	item.file = art.file
	negative(w.present(0).is_empty() and w.reason == "pick " + button.path, "static file")
	item.file = file
	screen._apply(1)
	negative(w.present(0).is_empty() and w.reason == "index", "stale apply")
	screen._apply(0)
	check(not w.present(0).is_empty(), "restored")
	for n in 21:
		req = w.next_request(13)
		if req.is_empty(): break
		await process_frame
		check(_control_upload(w, req, _bytes(req)), "tight refill")
	screen._apply(13)
	check(not w.present(13).is_empty(), "prior tight sample")
	negative(w.next_request(14).is_empty() and w.reason == "capacity" and w.displayed == 13,
		"impossible transition")
	screen._apply(0)
	w.release()
	check(w.live_count() == held.files.size(), "still held by caller")
	check(w.bind_menu(motion, screen, tier, hashes, 21), "rebind with old sample")
	for i in 8:
		await process_frame
		req = w.next_request(0)
		if not check(not req.is_empty() and _control_upload(w, req, _bytes(req)), "external preload"): break
	negative(w.next_request(0).is_empty() and w.reason == "held externally" and w.live_count() == 21, "held cap")
	held = {}
	check(w.live_count() == 8 and not w.next_request(0).is_empty(), "external release")
	w.release()
	check(w.bind_menu(motion, screen, tier, hashes), "catch up bind")
	for i in 64:
		await process_frame
		req = w.next_request(0)
		if not check(not req.is_empty() and _control_upload(w, req, _bytes(req)), "catch up preload"): break
	check(not w.present(0).is_empty(), "first")
	screen._created_frame = -1
	var ticks := []
	screen.advanced.connect(func(t): ticks.append(w.present(t).get("tick", -1)))
	screen._process(3.0 / Screen.FPS)
	check(ticks == [1, 2, 3], ["catch up", ticks])
	negative(w.next_request(2).is_empty() and w.reason == "tick", "backward")
	req = w.next_request(4)
	check(not req.is_empty() and req.deadline > 6, "early request")
	data = _bytes(req)
	for t in range(4, 7):
		await process_frame
		screen._process(1.0 / Screen.FPS)
		check(req in w.upcoming(t) and w.displayed == t, "continued demand")
	check(req == w.next_request(6) and _control_upload(w, req, data), "delayed response")
	var obsolete := w.next_request(7)
	check(not obsolete.is_empty(), "pending before jump")
	w.next_request(355)
	negative(not w.pump(obsolete, _bytes(obsolete)) and w.reason == "stale", "jump")
	check(w.displayed == 6, "jump keeps display")
	var cancelled := w.next_request(355)
	w.release()
	negative(not w.pump(cancelled, _bytes(cancelled)) and w.reason == "released", "cancel")
	check(w.bind_menu(motion, screen, tier, hashes), "final bind")
	negative(w.next_request(355) != cancelled and not w.pump(cancelled, _bytes(cancelled)) \
		and w.reason == "stale", "stale after rebind")
	var saved: Dictionary = motion.index
	motion.index = saved.duplicate()
	negative(w.upcoming(355).is_empty() and w.reason == "owner", "replaced index")
	motion.index = saved
	check(w.bind_menu(motion, screen, tier, hashes), "after restore")
	var owner: WeakRef = weakref(screen)
	screen.free()
	negative(w.next_request(4).is_empty() and w.reason == "owner" and w.live_count() == 0 \
		and owner.get_ref() == null, "owner freed")
	w.release()


func _play(label: String, hz: int) -> void:
	var screen = _menu()
	var w := MenuWindow.new()
	if not check(w.bind_menu(motion, screen, tier, hashes), [label, w.reason]): return
	stats = {"uploads": [], "samples": 0, "peak": 0, "corners": 0, "max_error": 0.0,
		"late": 0, "first_late": -1, "absent": 0, "blanks": 0, "static": 0, "sequence": 0}
	seen = {}
	textures = {}
	trace = []
	for slot in range(-64, 0):
		await process_frame
		var req := w.next_request(0)
		if not check(not req.is_empty(), ["preload", slot, w.reason]): break
		_upload(w, req, slot)
		if failed: break
	var wall := 0
	var withheld := ""
	var previous := {}
	for t in COUNT:
		if failed: break
		var i := t if t < 14 else 14 + (t - 14) % 600
		var deadline := ceili(t * hz / 35.0) + int(stats.late)
		if label == "phone" and t in [5, 13]:
			for name in ["howToPlay", "quality", "sound", "music", "startGame"]:
				screen.set_frame(name, 2 if t == 5 else 1)
		screen._apply(screen._timeline_index(t))
		if label == "phone" and t == 5:
			var button: Dictionary = screen._by_name.howToPlay
			check(button.art[button.want_art].state == 2, "phone state")
		check(screen.index == i, ["index", t])
		var sample := {}
		while not failed:
			if wall < deadline:
				await process_frame
				wall += 1
				var req := w.next_request(t)
				if req.is_empty():
					check(w.reason == "full", [label, t, w.reason, w.live_count(), w._slots.size()])
				elif (label == "outage" and wall >= 392 and wall < 408) \
						or (label == "loss" and (withheld == "" or (req.file == withheld and t <= req.deadline and stats.late == 0))):
					if label == "loss": withheld = req.file
					stats.absent += 1
					check(not w.pump(req, PackedByteArray()) and w.reason == "unavailable", "transient")
				else:
					_upload(w, req, wall)
				if wall < deadline: continue
			if label == "ordinary" and t == 355:
				# A one-tick stale placement must fail before any replacement.
				screen._apply(i - 1)
				negative(w.present(t).is_empty() and w.reason == "index" and w.displayed == t - 1,
					"broken apply at 355")
				screen._apply(i)
			sample = w.present(t)
			if not sample.is_empty(): break
			if not check(w.reason == "pending" and t > 0 and stats.late < 128, ["stall", t, w.reason]): break
			if stats.first_late == -1: stats.first_late = t
			stats.late += 1
			check(w.displayed == t - 1 and previous.tick == t - 1, "retained display")
			_check_held(previous)
			deadline += 1
		if failed: break
		previous = sample
		_verify(screen, sample, t, i)
		stats.samples += 1
		trace.append(sample.files)
	previous = {}
	stats.host_slots = wall
	stats.unique = seen.size()
	w.release()
	screen.free()
	stats.after_release = w.live_count()
	check(stats.after_release == 0, ["leak", stats.after_release])
	for ref in textures.values(): check(ref.get_ref() == null, "texture survived")
	if failed: return
	print("TRACE ", label, " ", JSON.stringify(trace))
	results[label] = stats
	print("CHECKED ", label, " ", stats.samples, " ", stats.uploads.size(), " ", stats.late)


func _check_held(previous: Dictionary) -> void:
	# Do not keep any loop iterator over this sample in the coroutine.
	for pick in previous.picks:
		for part in pick.parts:
			check(is_instance_valid(part.texture) and textures[part.sheet].get_ref() == part.texture, "still valid")


func _upload(w: MenuWindow, req: Dictionary, slot: int) -> void:
	var data := _bytes(req)
	var frame := Engine.get_process_frames()
	if not check(w.pump(req, data), [slot, req, w.reason]): return
	check(not Atlas.claim_upload(), "shared claim")
	var again := w.next_request(maxi(0, w.displayed + 1))
	if not again.is_empty():
		check(not w.pump(again, data) and w.reason == "attempted", "double pump")
	var count := w.live_count()
	stats.peak = maxi(stats.peak, count)
	check(count <= 64, "cap")
	# Observe actual ImageTexture lifetimes independently of draw results.
	var ref: WeakRef = w._weak.values().back()
	var texture = ref.get_ref()
	check(texture is ImageTexture and texture.get_size() == Vector2(1024, 1024), "texture")
	seen[req.file] = true
	textures[req.file] = weakref(texture)
	stats.uploads.append([slot, frame, req.deadline, req.file, data.size()])


func _verify(screen, sample: Dictionary, t: int, i: int) -> void:
	var order := 0
	for rec in screen._records:
		var k := int(rec.get("want_art", -1))
		if k < 0: continue
		if not check(order < sample.picks.size(), ["short", t, rec.path]): return
		var pick: Dictionary = sample.picks[order]
		order += 1
		var path: String = rec.path
		var art: Dictionary = rec.art[k]
		if not check(pick.path == path and pick.slot == k and pick.file == art.file, [t, path, "order"]): return
		var row: Dictionary
		var draw: String
		var logical: String
		if original.sequences.has(path):
			stats.sequence += 1
			var key := int(rec.entry.art_frames[rec.entry.art_frames.bsearch(i, false) - 1])
			row = original.sequences[path][str(key)]
			logical = motion.index.sources["menu/" + row.file][0]
			draw = logical
			var state: Array = rec.entry.track[rec.track_index.bsearch(i, false) - 1][1]
			var ratio := 1.0
			if peaks.has(path):
				var peak: Array = peaks[path]
				ratio = state[9] / peak[1][9]
				row = original.sequences[path][str(int(peak[0]))]
				draw = motion.index.sources["menu/" + row.file][0]
			var factor := ratio * ratio if rec.entry.blend_mode == "HardLight" else ratio
			check(pick.key == key and art.index == key and pick.alpha == state[9] \
				and pick.ratio == ratio and pick.factor == factor, [t, path, "motion"])
		else:
			stats.static += 1
			if phone.frames.has(path): row = phone.frames[path][str(art.state)]
			elif art.has("state"): row = original.states[path][str(art.state)]
			else: row = original.pieces[path]
			logical = motion.index.sources["menu/" + row.file][0]
			draw = logical
		var blank: bool = motion.index.sprites[logical].tile == ""
		if not check(pick.logical == logical and pick.blank == blank and pick.draw == ("" if blank else draw),
				[t, path, "identity"]): return
		if blank:
			stats.blanks += 1
			check(pick.parts.is_empty(), "blank")
			continue
		var src: Dictionary = motion.index.sprites[draw]
		var tile: Dictionary = tier.tiles[src.tile]
		if not check(pick.parts.size() == tile.parts.size(), [t, path, "split"]): return
		for n in tile.parts.size():
			var spec: Dictionary = tile.parts[n]
			var part: Dictionary = pick.parts[n]
			var r: Array = spec.region
			if not check(part.sheet == spec.sheet and part.sheet in sample.files \
					and part.texture == textures[spec.sheet].get_ref() \
					and part.region == Rect2(r[0], r[1], r[2], r[3]), [t, path, n, "region"]): return
			var unit := Vector2(src.trim[2], src.trim[3]) / Vector2(tile.size[0], tile.size[1])
			var origin := Vector2(row.pixel_origin[0] + src.trim[0], row.pixel_origin[1] + src.trim[1])
			for corner in [Vector2.ZERO, Vector2(r[2], 0), Vector2(0, r[3]), Vector2(r[2], r[3])]:
				var pos: Vector2 = corner + Vector2(spec.offset[0], spec.offset[1])
				var expected: Vector2 = (origin + pos * unit) / row.scale + rec.offset
				var actual: Vector2 = art.at * (part.transform * corner)
				var error := actual.distance_to(expected)
				stats.max_error = maxf(stats.max_error, error)
				stats.corners += 1
				if not check(error <= 0.01, [t, path, n, error]): return
	check(order == sample.picks.size() and sample.tick == t and sample.index == i, ["sample", t])
