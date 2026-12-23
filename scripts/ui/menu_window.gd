extends RefCounted
## Optional, main-thread menu residency. The caller owns the clock, verified
## manifest, transport, ASTC capability decision and visible sprite references.
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const Data = preload("res://scripts/art/atlas/atlas_data.gd")
const Atlas = preload("res://scripts/ui/swf_atlas.gd")
const Packs = preload("res://scripts/web_packs.gd")
const LIMIT := 64
const BYTES := 1 << 20
const LOOKAHEAD := 45

var reason := ""
var displayed := -1
var _motion
var _owner: WeakRef
var _index := {}
var _layout := {}
var _manifest := {}
var _tracks := {}
var _tier := {}
var _limit := LIMIT
var _store: Store
var _slots := {}
var _weak := {}
var _parts := {}
var _probe := {}
var _static := {}
var _demand := []
var _held := []
var _target := -1
var _queue := {}
var _ticket := {}
var _serial := 0
var _body := PackedByteArray()
var _attempt := -1


func release() -> void:
	for file in _slots: _store.release(file)
	_slots.clear()
	_store = null
	_motion = null
	_owner = null
	_index = {}
	_layout = {}
	_manifest = {}
	_tracks = {}
	_tier = {}
	_parts.clear()
	_probe.clear()
	_static.clear()
	_demand.clear()
	_held = []
	_queue.clear()
	_ticket = {}
	displayed = -1
	_target = -1
	reason = "released"
	live_count()


## Count even evicted sheets still owned by an external draw or old sample.
func live_count() -> int:
	for id in _weak.keys():
		if _weak[id].get_ref() == null: _weak.erase(id)
	return _weak.size()


func _reject(why: String) -> bool:
	release()
	reason = why
	return false


func _valid() -> bool:
	if _owner == null: return false
	var screen = _owner.get_ref()
	if screen == null or screen.is_queued_for_deletion() or not is_same(_owner, _motion._owner) \
			or not is_same(_motion.index, _index) or not is_same(_motion.layout, _layout) \
			or not is_same(_motion.manifest, _manifest) or not is_same(_motion._tracks, _tracks) \
			or not is_same(screen.layout, _layout) or screen.live_game or screen.screen_name != &"menu":
		return _reject("owner")
	return true


## Call after MenuMotion.configure and attach, once phone labels are installed.
## Use the frozen tier itself. A failed bind retires the previous generation.
func bind_menu(motion: RefCounted, screen: Node2D, tier: Dictionary, hashes: Dictionary,
		limit := LIMIT) -> bool:
	release()
	if limit <= 0 or limit > LIMIT: return _reject("capacity")
	if motion == null or motion.get_script() == null \
			or motion.get_script().resource_path != "res://scripts/ui/menu_motion.gd" \
			or motion._owner == null or not is_instance_valid(screen) or motion._owner.get_ref() != screen:
		return _reject("owner")
	for table in [motion.index, motion.layout, motion.manifest, motion._tracks]:
		if not table.is_read_only() or table.is_empty(): return _reject("authentication")
	if not is_same(tier, motion.index.tiers[1]) or tier.format != "astc" \
			or tier.scale != 2.25 or tier.side != 1024: return _reject("tier")
	_motion = motion
	_owner = motion._owner
	_index = motion.index
	_layout = motion.layout
	_manifest = motion.manifest
	_tracks = motion._tracks
	_tier = tier
	_limit = limit
	if not _valid(): return false
	var opening := {}
	for group in ["menu", "menu:phone"]:
		for file in tier.groups[group]: opening[file] = true
	var draws := {}
	for entry in _layout.nodes:
		var rec: Dictionary = screen._by_path_rec.get(entry.path, {})
		if not is_same(rec.get("entry"), entry): return _reject("entry")
		if _tracks.has(entry.path): continue
		if _manifest.pieces.has(entry.path) and rec.art.is_empty(): return _reject("missing piece")
		var ids := []
		for art in rec.art:
			var id := _static_id(entry, art)
			if id == "": return _reject("static registration")
			ids.append(id)
			draws[id] = true
			for part in _tile_parts(id):
				if not opening.has(part.sheet): return _reject("opening")
		if not ids.is_empty(): _static[entry.path] = ids

	# MainMenuUI.initView starts the independent clips. Forecast only sheets.
	# SwfScreen._show_art and MenuMotion.select remain authoritative at display.
	var timeline: Dictionary = _layout.timeline
	for i in int(timeline.capture_index + timeline.period):
		var files := opening.duplicate()
		for path in _tracks:
			var entry: Dictionary = screen._by_path_rec[path].entry
			var key := int(entry.art_frames[entry.art_frames.bsearch(i, false) - 1])
			var spec: Dictionary = _tracks[path]
			var frames: Dictionary = _index.clips[spec.clip].frames
			var logical: String = frames[str(key)].sprite
			if _index.sprites[logical].tile == "": continue
			var draw: String = frames[str(int(spec.get("peak", key)))].sprite
			draws[draw] = true
			for part in _tile_parts(draw): files[part.sheet] = true
		if files.size() > limit: return _reject("capacity")
		var row := files.keys()
		row.sort()
		_demand.append(row)
	if not _project(draws, hashes): return _reject("sheet identity")
	reason = ""
	return true


func _tile_parts(id: String) -> Array:
	var tile: String = _index.sprites[id].tile
	return [] if tile == "" else _tier.tiles[tile].parts


## A private view splits a multi-sheet tile into ordered one-part records.
## Keep the original trim, FULL tile size, offset and registration on each.
## Public Store.sprite therefore computes exactly the same per-part matrix.
func _project(draws: Dictionary, hashes: Dictionary) -> bool:
	var tier := _tier.duplicate()
	tier.groups = {}
	tier.tiles = {}
	var sprites := {}
	for id in draws:
		var src: Dictionary = _index.sprites[id]
		var keys := []
		for part in _tile_parts(id):
			var file: String = part.sheet
			if file not in _tier.groups[src.group] or _tier.sheets.get(file) != BYTES \
					or hashes.get(file) != file.get_basename() or file.get_extension() != "astc":
				return false
			var key: String = id + "/" + str(keys.size())
			var rec := src.duplicate()
			rec.group = file
			rec.tile = key
			tier.groups[file] = [file]
			tier.tiles[key] = {"size": _tier.tiles[src.tile].size, "parts": [part]}
			sprites[key] = rec
			_probe[file] = key
			keys.append(key)
		_parts[id] = keys
	_store = Store.new({"sprites": sprites, "tiers": [tier]}, _provide)
	return true


func _static_id(entry: Dictionary, art: Dictionary) -> String:
	if not art.has_all(["file", "scale", "size", "index", "origin", "pixel_origin", "at"]): return ""
	var path: String = entry.path
	var state := str(int(art.get("state", -1)))
	var piece: Dictionary = _manifest.pieces.get(path, {}) if state == "-1" \
			else _manifest.states.get(path, {}).get(state, {})
	if piece.is_empty(): return ""
	var file: String = "menu/" + piece.file
	var id: String = _index.sources[file][0]
	if _index.sprites[id].group == "menu:original":
		# App._relabel_settings / SwfScreen.add_art_frames install local art.
		var clip := JSON.stringify(["menu", "phone", path]).sha256_text().left(24)
		id = _index.clips[clip].frames.get(state, {}).get("sprite", "")
		if id == "" or art.index != 0: return ""
	elif art.index != piece.get("index", _layout.timeline.capture_index):
		return ""
	return id if _matches(art, id, entry) else ""


func _matches(art: Dictionary, id: String, entry: Dictionary) -> bool:
	var src: Dictionary = _index.sprites[id]
	var origin := Vector2(src.origin[0], src.origin[1])
	var offset: Array = entry.get("moved_by", [0, 0])
	var file: String = Packs.path("res://original/screens/" + src.file)
	var rec: Dictionary = _owner.get_ref()._by_path_rec[entry.path]
	var at: Transform2D = Data.matrix(src.at) if src.at != null else _owner.get_ref()._global_at(rec, art.index)
	return art.file == file and art.scale == src.scale and art.pixel_origin == origin \
		and art.size == Vector2(src.size[0], src.size[1]) and art.at == at \
		and art.origin == origin / src.scale + Vector2(offset[0], offset[1])


func _row(tick: int) -> Array:
	return _demand[_owner.get_ref()._timeline_index(tick)]


## Earliest use first, with a hard reservation for the entire last display.
## Preserve a response across updates only while its exact demand survives.
func _plan(tick: int) -> bool:
	if not _valid(): return false
	if tick < 0 or tick < _target or tick > 0x7fffffff:
		reason = "tick"
		return false
	if tick == _target: return true
	var keep := {}
	for file in _held: keep[file] = true
	var pending := {}
	for t in range(tick, tick + LOOKAHEAD):
		for file in _row(t):
			if keep.has(file): continue
			if keep.size() == _limit:
				if t == tick:
					_ticket = {}
					reason = "capacity"
					return false
				break
			keep[file] = true
			if _slots.has(file): continue
			if _queue.has(file) and _queue[file].deadline == t:
				pending[file] = _queue[file]
			else:
				_serial += 1
				var request := {"window": get_instance_id(), "serial": _serial, "file": file,
					"deadline": t, "bytes": BYTES, "sha256": file.get_basename()}
				request.make_read_only()
				pending[file] = request
		if keep.size() == _limit: break
	for file in _slots.keys():
		if not keep.has(file):
			_store.release(file)
			_slots.erase(file)
	_target = tick
	_queue = pending
	if not _ticket.is_empty() and (_queue.is_empty() or _queue.values()[0] != _ticket):
		_ticket = {}
	return true


## A bounded prefetch snapshot, in first-use order. Fetch independently,
## hand off only the head. Discard responses absent from the new snapshot.
func upcoming(tick: int) -> Array:
	if not _plan(tick): return []
	var requests := _queue.values()
	requests.make_read_only()
	reason = ""
	return requests


## Empty with reason "full" means no work in the current horizon.
func next_request(tick: int) -> Dictionary:
	if not _plan(tick): return {}
	if _queue.is_empty():
		reason = "full"
		return {}
	if live_count() >= _limit:
		reason = "held externally"
		return {}
	if _ticket.is_empty():
		_ticket = _queue.values()[0]
	reason = ""
	return _ticket.duplicate()


func _provide(file: String) -> PackedByteArray:
	return _body if _ticket.file == file else PackedByteArray()


## Synchronous single-response handoff. No bytes survive this call. A missing
## response, refusal or lost upload slot leaves the request available to retry.
func pump(ticket: Dictionary, bytes: PackedByteArray) -> bool:
	if not _valid(): return false
	if _ticket.is_empty() or ticket != _ticket:
		reason = "stale"
		return false
	if bytes.is_empty():
		reason = "unavailable"
		return false
	var frame := Engine.get_process_frames()
	if _attempt == frame:
		reason = "attempted"
		return false
	_attempt = frame
	if bytes.size() != BYTES:
		reason = "length"
		return false
	if Atlas.digest(bytes) != _ticket.sha256:
		reason = "digest"
		return false
	if not Atlas.claim_upload():
		reason = "busy"
		return false
	var file: String = _ticket.file
	if not _store.request(file, _tier.scale, [_tier.format]):
		reason = "request"
		return false
	_body = bytes
	var ok := _store.pump()
	_body = PackedByteArray()
	if not ok or not _store.ready(file):
		_store.release(file)
		reason = "upload"
		return false
	var texture: Texture2D = _store.sprite(_probe[file]).parts[0].texture
	_weak[texture.get_instance_id()] = weakref(texture)
	_slots[file] = true
	_queue.erase(file)
	_ticket = {}
	reason = ""
	return true


## Call after _apply. Return an atomic ordered sample, or {} without replacing
## the held frame. Discard old external references before the next request.
func present(tick: int) -> Dictionary:
	if not _plan(tick): return {}
	var screen = _owner.get_ref()
	if screen.index != screen._timeline_index(tick):
		reason = "index"
		return {}
	var files := _row(tick)
	for file in files:
		if not _slots.has(file):
			reason = "pending"
			return {}
	var picks := []
	for entry in _layout.nodes:
		var path: String = entry.path
		if not _tracks.has(path) and not _static.has(path): continue
		var rec: Dictionary = screen._by_path_rec.get(path, {})
		var k := int(rec.get("want_art", -1))
		reason = "pick " + path
		if not is_same(rec.get("entry"), entry) or rec.path != path or not is_instance_valid(rec.node) \
				or rec.node != screen.by_path.get(path) or k >= rec.art.size(): return {}
		var pick: Dictionary
		if _tracks.has(path):
			pick = _motion.select(screen, path, _tier)
			if pick.is_empty(): return {}
		else:
			if k == -1: continue
			if k < 0 or k >= _static[path].size(): return {}
			var id: String = _static[path][k]
			if _static_id(entry, rec.art[k]) != id: return {}
			var blank: bool = _index.sprites[id].tile == ""
			pick = {"logical": id, "draw": "" if blank else id, "blank": blank,
				"file": rec.art[k].file, "key": rec.art[k].index, "factor": 1.0}
		pick.path = path
		pick.slot = k
		pick.parts = []
		if not pick.blank and not _resolve(pick, rec.art[k], files): return {}
		picks.append(pick)
	_held = files
	displayed = tick
	reason = ""
	return {"tick": tick, "index": screen.index, "picks": picks, "files": files.duplicate()}


func _resolve(pick: Dictionary, art: Dictionary, files: Array) -> bool:
	var draw: String = pick.draw
	if not _parts.has(draw): return false
	# Same unpadded registration as SwfAtlas.place, including the offset of
	# a moved stage piece. Local phone sprites already have their inverse.
	var inverse := (art.at as Transform2D).affine_inverse()
	var shift := inverse.basis_xform(art.origin - art.pixel_origin / art.scale)
	var parts := _tile_parts(draw)
	for i in parts.size():
		var file: String = parts[i].sheet
		if file not in files or not _store.ready(file): return false
		var sample := _store.sprite(_parts[draw][i])
		if sample.is_empty() or sample.parts.size() != 1: return false
		var part: Dictionary = sample.parts[0]
		part.sheet = file
		var basis := inverse if sample.space == "stage" else Transform2D.IDENTITY
		part.transform = (basis * part.transform).translated(shift)
		pick.parts.append(part)
	return true
