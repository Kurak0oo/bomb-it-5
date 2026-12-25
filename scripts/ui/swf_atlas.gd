extends RefCounted
## One Cinema screen owns one store. The URL pins a trusted, content-addressed
## index. Sheet names inside it stay private to AtlasStore.
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const Cartoon = preload("res://scripts/ui/game_end_cartoon.gd")
const SheetFetch = preload("res://scripts/art/atlas/sheet_fetch.gd")
const INDEX_LIMIT := 8 << 20
const GROUPS := ["game", "shared", "r0", "r1", "r6", "r3"]
static var _upload_frame := -1

var store: Store
var ready := false
var failure := ""
var misses := {}
var uploads := 0
var gradients := {}
var gradient_hits := 0
var gradient_misses := 0
var index_bytes := 0
var raw_bytes := 0
var _format: String
var _base: String
var _index_hash: String
var _hashes := {}
var _provider: Callable
var _http: HTTPRequest
var _pending := ""
var _bytes := PackedByteArray()
var _queue: Array = []
var _groups := []
var _sheets := {}
var _tier := {}
var loading := true
var _serial := 0
var _owner: Node2D
var _sheet_fetch: SheetFetch
var _kept := {}
var _uses := {}
var _kept_bytes := 0


static func supports_astc() -> bool:
	if not OS.has_feature("web"): return false
	# Query the running canvas, including the LDR profile. A format enum on
	# ImageTexture can survive driver-side expansion to RGBA.
	# In the 4.5 Web release, eval can return JS true as the integer 1.
	var supported: Variant = JavaScriptBridge.eval("""
		String((() => {
			for (const canvas of document.querySelectorAll("canvas#canvas")) {
				const gl = canvas.getContext("webgl2");
				if (!gl || gl.isContextLost()) continue;
				const ext = gl.getExtension("WEBGL_compressed_texture_astc");
				return !!ext && typeof ext.getSupportedProfiles === "function" &&
					ext.getSupportedProfiles().includes("ldr") &&
					gl.getParameter(gl.COMPRESSED_TEXTURE_FORMATS).includes(0x93b0);
			}
			return false;
		})())
	""")
	return supported is String and supported == "true"


static func digest(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(bytes)
	return context.finish().hex_encode()


func start(owner: Node2D, url: String, provider := Callable(), format := "astc") -> void:
	if _sheet_fetch != null: _sheet_fetch.cancel()
	_sheet_fetch = null
	_kept.clear()
	_uses.clear()
	_kept_bytes = 0
	_owner = owner
	_format = format
	_provider = provider
	_base = url.get_base_dir()
	_index_hash = url.get_file()
	if format not in ["astc", "rgba"] or (not provider.is_valid() and format != "astc"):
		_fail("unsupported format")
	elif not provider.is_valid() and not supports_astc():
		_fail("ASTC 4x4 LDR unavailable")
	elif _index_hash.length() != 64 or not _index_hash.is_valid_hex_number():
		_fail("invalid index address")
	else:
		_fetch(_index_hash)


func _fetch(key: String) -> void:
	_pending = key
	_serial += 1
	if _provider.is_valid():
		var serial := _serial
		var body = _provider.call(key)
		_accept(body if body is PackedByteArray else PackedByteArray(), serial)
		return
	_http = HTTPRequest.new()
	_http.timeout = 15.0
	_http.body_size_limit = _limit()
	_http.max_redirects = 2
	# One MiB per read lets the 796 KiB index arrive in a single frame instead of 13.
	_http.download_chunk_size = 1 << 20
	_owner.add_child(_http)
	_http.request_completed.connect(_received.bind(_serial), CONNECT_ONE_SHOT)
	if _http.request(_base.path_join(key)) != OK:
		_fail("request " + key)


func _limit() -> int:
	return INDEX_LIMIT if _pending == _index_hash else (4 if _format == "rgba" else 1) << 20


func _received(result: int, status: int, _headers: PackedStringArray, body: PackedByteArray, serial: int) -> void:
	if serial != _serial or _http == null: return
	_http.queue_free()
	_http = null
	_accept(body if result == HTTPRequest.RESULT_SUCCESS and status == 200 else PackedByteArray(), serial)


func _accept(body: PackedByteArray, serial: int) -> void:
	if serial != _serial or _pending.is_empty(): return
	var limit := _limit()
	var key := _pending
	_pending = ""
	if body.is_empty() or body.size() > limit or digest(body) != key:
		_fail("missing or corrupt " + key)
	elif key == _index_hash:
		# Compressed, object-free Godot Variant produced from the neutral bake.
		var raw := body.decompress_dynamic(32 << 20, FileAccess.COMPRESSION_DEFLATE)
		index_bytes = body.size()
		raw_bytes = raw.size()
		var index = bytes_to_var(raw) if raw.size() >= 8 else null
		if not index is Dictionary or not _load(index):
			_fail("invalid index or unavailable tier")
		elif OS.has_feature("web") and not _provider.is_valid():
			_start_fetch()
	else:
		_bytes = body


func _load(index: Dictionary) -> bool:
	if not _numbers([index.get("version")], 1) or index.version != 1: return false
	if not index.get("tiers") is Array: return false
	for key in ["sources", "sprites", "masks", "hashes", "clips"]:
		if not index.get(key) is Dictionary or index[key].is_empty(): return false
	_hashes = index.hashes
	var scale := 3.0 if _format == "rgba" else 2.25
	for tier in index.tiers:
		if not tier is Dictionary or not tier.get("format") is String: return false
		if not _numbers([tier.get("scale"), tier.get("side")], 2): return false
		if tier.get("format") == _format and tier.get("scale") == scale and tier.get("side") == 1024:
			_tier = tier.duplicate()
	if _tier.is_empty(): return false
	for key in ["groups", "sheets", "tiles"]:
		if not _tier.get(key) is Dictionary: return false
	if not _valid_records(index): return false

	# Keep the bake immutable. Only the private store sees the extra group
	# names. An omitted ID still belongs to its unrequested full group,
	# even if every sheet it uses happens to be resident.
	var projected := index.duplicate()
	projected.sprites = index.sprites.duplicate()
	projected.tiers = [_tier]
	_tier.groups = _tier.groups.duplicate()
	var requests := GROUPS.duplicate()
	# Compare all three branches against the same manifest playback uses.
	var cartoon: Cartoon = _owner.get_meta("end_cartoon") if _owner.has_meta("end_cartoon") else Cartoon.new(_owner, "")
	var expected := {}
	for state in [{"pending_outcome": &"won"}, {"pending_outcome": &"lost"}, {"ending_timed_out": true}]:
		var name := Cartoon._cartoon_for(state)
		if not cartoon._art.has(name): return false
		expected["cartoons:" + name] = cartoon._art[name]
	for group in index.clips:
		if not group is String: return false
		if not group.begins_with("cartoons:"): continue
		if not expected.has(group) or not _ending(projected, group, requests, expected[group]): return false
		expected.erase(group)
	if not expected.is_empty(): return false
	store = Store.new(projected, _provide)
	for group in requests:
		if not _request(group): return false
	return not _queue.is_empty()


## GameEndCartoon.setCartoon shows 1 immediately. Include update's
## rounded TweenMax samples through animationComplete, for every outcome.
func _ending(index: Dictionary, group: String, requests: Array, source: Dictionary) -> bool:
	var clip = index.clips[group]
	if not clip is Dictionary or not clip.get("frames") is Dictionary: return false
	var total: int = clip.frames.size()
	if total == 0 or total != source.total_frames or not _tier.groups.has(group): return false
	if not _numbers([clip.get("total")], 1) or clip.total != total: return false
	for n in range(1, total + 1):
		var row = clip.frames.get(str(n))
		if not row is Dictionary or not index.sprites.has(row.get("sprite")): return false
		var sprite: Dictionary = index.sprites[row.sprite]
		var piece: Dictionary = source.frames.get(str(n), {})
		if sprite.group != group or sprite.file != piece.get("file") or not _matches(sprite, piece): return false
	if _format == "rgba": return true
	var warm := "warm:" + group
	var sheets := {}
	for tick in range(int(Cartoon.ENDING_TICKS) + 1):
		var id: String = clip.frames[str(Cartoon.frame_at(tick, total))].sprite
		var rec: Dictionary = index.sprites[id]
		if rec.group == warm: continue
		rec = rec.duplicate()
		rec.group = warm
		index.sprites[id] = rec
		if rec.tile != "":
			for part in _tier.tiles[rec.tile].parts: sheets[part.sheet] = true
	_tier.groups[warm] = sheets.keys()
	requests.append(warm)
	return true


static func _numbers(value: Variant, count: int) -> bool:
	if not value is Array or value.size() != count: return false
	for n in value:
		if not (n is float or n is int) or not is_finite(n): return false
	return true


## Validate the adapter's complete read set before the first store request.
func _valid_records(index: Dictionary) -> bool:
	for group in _tier.groups:
		var files = _tier.groups[group]
		if not group is String or not files is Array or files.is_empty(): return false
		if group.begins_with("cartoons:") and not index.clips.has(group): return false
		if group not in GROUPS and not group.begins_with("cartoons:"): return false
		for file in files:
			if not file is String or not _hashes.get(file) is String or _hashes[file].length() != 64 \
					or not _hashes[file].is_valid_hex_number() or _hashes[file] == _index_hash \
					or not _numbers([_tier.sheets.get(file)], 1) or _tier.sheets[file] != 1024*1024*(4 if _format == "rgba" else 1):
				return false
	for file in index.sources:
		if not file is String or not index.sources[file] is Array or index.sources[file].is_empty(): return false
		for id in index.sources[file]:
			if not index.sprites.get(id) is Dictionary or not index.sprites[id].get("file") is String or index.sprites[id].file != file: return false
	for id in index.sprites:
		var rec = index.sprites[id]
		if not id is String or not rec is Dictionary or id not in index.sources.get(rec.get("file"), []): return false
		if not _tier.groups.has(rec.get("group")) or not _numbers(rec.get("transform"), 6) \
				or not _numbers(rec.get("trim"), 4) or not _numbers(rec.get("size"), 2) \
				or not _numbers(rec.get("origin"), 2) or not _numbers([rec.get("scale")], 1) \
				or rec.scale <= 0 or rec.get("space") not in ["local", "stage"] \
				or not rec.has("at") or (rec.at != null and not _numbers(rec.at, 6)): return false
		if rec.size[0] <= 0 or rec.size[1] <= 0: return false
		if not rec.get("tile") is String: return false
		if rec.tile != "" and not _valid_tile(_tier.tiles.get(rec.get("tile")), _tier.groups[rec.group]):
			return false
	for file in index.masks:
		if not index.sources.has(file) or not index.masks[file] is String: return false
		for c in index.masks[file]:
			if c not in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=": return false
		var size: Array = index.sprites[index.sources[file][0]].size
		if Marshalls.base64_to_raw(index.masks[file]).size() != ceili(size[0]*size[1]/8.0): return false
	return true


static func _valid_tile(tile: Variant, files: Array) -> bool:
	if not tile is Dictionary or not _numbers(tile.get("size"), 2) or not tile.get("parts") is Array: return false
	var bounds := Rect2(0, 0, tile.size[0], tile.size[1])
	if not bounds.has_area(): return false
	var covered := []
	var area := 0.0
	for part in tile.parts:
		if not part is Dictionary or part.get("sheet") not in files \
				or not _numbers(part.get("region"), 4) or not _numbers(part.get("offset"), 2): return false
		var r: Array = part.region
		var rect := Rect2(r[0], r[1], r[2], r[3])
		if not rect.has_area() or not Rect2(0, 0, 1024, 1024).encloses(rect): return false
		rect.position = Vector2(part.offset[0], part.offset[1])
		if not bounds.encloses(rect): return false
		for previous in covered:
			if rect.intersects(previous): return false
		area += rect.get_area()
		covered.append(rect)
	return area == bounds.get_area()


func _request(group: String) -> bool:
	if group in _groups: return true
	if store == null or not _tier.groups.has(group): return false
	if not store.request(group, _tier.scale, [_format], _format): return false
	_groups.append(group)
	for file in _tier.groups[group]:
		if _sheets.has(file): continue
		_sheets[file] = true
		_queue.append(file)
	loading = true
	return true


## Start the page's parallel fetcher for the distinct content hashes in first-use order.
## Repeated logical sheets share a hash; their bytes stay in _kept until the last use.
## `loader` is a test seam only: the page's window.gameSheets is used when it is null.
func _start_fetch(loader: Variant = null) -> void:
	var seen := {}
	var names: Array = []
	_uses.clear()
	for file in _queue:
		var key: String = String(_hashes.get(file, ""))
		if not seen.has(key):
			seen[key] = true
			names.append(key)
		_uses[key] = int(_uses.get(key, 0)) + 1
	if names.is_empty():
		_fail("no sheets")
		return
	_sheet_fetch = SheetFetch.new()
	_sheet_fetch.start(_base, names, 1 << 20, loader)
	if _sheet_fetch.failure != "":
		_fail_sheet(String(_sheet_fetch.failure), "")


func _fail_sheet(reason: String, key: String = "") -> void:
	var label := key if key != "" else "sheet"
	for prefix in ["status 404 ", "timeout ", "corrupt "]:
		if reason.begins_with(prefix):
			var named := reason.substr(prefix.length())
			if named.length() == 64: label = named
	_fail("missing or corrupt " + label + (": " + reason if reason != "" else ""))


func _provide(file: String) -> PackedByteArray:
	if _provider.is_valid():
		return _bytes if _queue.front() == file else PackedByteArray()
	return _kept.get(_hashes.get(file, ""), PackedByteArray())


## Gradient tables and sheets share the same process-frame allowance.
static func claim_upload() -> bool:
	if _upload_frame == Engine.get_process_frames(): return false
	_upload_frame = Engine.get_process_frames()
	return true


func pump() -> void:
	if not loading or failure != "" or _owner == null or _pending != "": return
	if _provider.is_valid() or not OS.has_feature("web"):
		_pump_provider()
	else:
		_pump_web()


## Provider path used by the native tests and baked checks; unchanged.
func _pump_provider() -> void:
	if _upload_frame == Engine.get_process_frames(): return
	if not _queue.is_empty():
		if _bytes.is_empty():
			_fetch(_hashes[_queue.front()])
			if _bytes.is_empty(): return
		if not claim_upload(): return
		var uploaded := store.pump()
		_bytes = PackedByteArray()
		if not uploaded:
			_fail("sheet " + str(_queue.front()))
			return
		uploads += 1
		_queue.pop_front()
		if not _queue.is_empty(): return
	# A final pump can be needed to discard duplicate shared sheets.
	else:
		store.pump()
		if not _groups.all(store.ready):
			_fail("incomplete group")
			return
	loading = not _groups.all(store.ready)
	if not loading: ready = true


## Web sheet path: the index still arrives through HTTPRequest; the distinct sheet
## hashes come through SheetFetch, and repeated logical sheets are served from _kept.
func _pump_web() -> void:
	if _sheet_fetch != null:
		var q = _sheet_fetch._queue
		if q != null and String(q.failed) != "":
			_fail_sheet(String(q.failed), String(_sheet_fetch.front()))
			return
		if _sheet_fetch.failure != "":
			_fail_sheet(String(_sheet_fetch.failure), String(_sheet_fetch.front()))
			return
		var key := String(_sheet_fetch.front())
		var front_key := String(_hashes.get(_queue[0], "")) if not _queue.is_empty() else ""
		# Take only when the next logical sheet needs new bytes; repeated sheets wait in _kept.
		if key != "" and not front_key.is_empty() and not _kept.has(front_key):
			var body: PackedByteArray = _sheet_fetch.take()
			if _sheet_fetch.failure != "":
				_fail_sheet(String(_sheet_fetch.failure), key)
				return
			if not body.is_empty():
				_kept[key] = body
				_kept_bytes += body.size()
	if _upload_frame == Engine.get_process_frames(): return
	if _queue.is_empty():
		# A final pump can be needed to discard duplicate shared sheets.
		store.pump()
		if not _groups.all(store.ready):
			_fail("incomplete group")
			return
		loading = not _groups.all(store.ready)
		if not loading: ready = true
		return
	var file: String = _queue[0]
	var hash: String = String(_hashes.get(file, ""))
	if not _kept.has(hash): return
	if not claim_upload(): return
	var uploaded := store.pump()
	if not uploaded:
		_fail("sheet " + file)
		return
	uploads += 1
	_queue.pop_front()
	var left := int(_uses.get(hash, 0)) - 1
	if left <= 0:
		_kept_bytes -= (_kept[hash] as PackedByteArray).size()
		_kept.erase(hash)
		_uses.erase(hash)
	else:
		_uses[hash] = left
	if _queue.is_empty():
		loading = not _groups.all(store.ready)
		if not loading: ready = true


func _fail(reason: String) -> void:
	failure = reason
	print("SwfAtlas fallback to source PNG: ", reason)
	release()


func release() -> void:
	_serial += 1
	if _sheet_fetch != null:
		_sheet_fetch.cancel()
		_sheet_fetch = null
	_kept.clear()
	_uses.clear()
	_kept_bytes = 0
	if is_instance_valid(_http):
		_http.cancel_request()
		_http.queue_free()
	_http = null
	if store != null:
		for group in _groups: store.release(group)
		store.data._masks.clear()
	gradients.clear()
	_groups.clear()
	_sheets.clear()
	_tier = {}
	loading = false
	store = null
	_queue.clear()
	_hashes = {}
	_bytes = PackedByteArray()
	_pending = ""
	_provider = Callable()
	_owner = null
	ready = false


static func _matches(rec: Dictionary, piece: Dictionary) -> bool:
	return rec.origin == piece.get("pixel_origin") and rec.scale == piece.get("scale") and rec.at == piece.get("at") \
		and rec.size == piece.get("pixel_size")


func lookup(piece: Dictionary) -> String:
	if not ready: return ""
	var file: String = piece.get("file", "")
	for id in store.data.source(file):
		var rec: Dictionary = store.data.index.sprites[id]
		if _matches(rec, piece):
			if store.ready(rec.group): return id
			break
	if not misses.has(file): print("SwfAtlas unavailable, using PNG: ", file)
	misses[file] = misses.get(file, 0) + 1
	return ""


## A split sprite occupies the same contiguous slot before any overlaid
## children, inside the same CanvasGroup. Each part samples its own gutter.
func place(rec: Dictionary, art: Dictionary, id: String) -> void:
	var sample := store.sprite(id)
	var sprite: Sprite2D = rec.sprite
	var parts: Array = rec.get_or_add("atlas_parts", [])
	while parts.size() > maxi(0, sample.parts.size() - 1):
		parts.pop_back().free()
	var parent := sprite.get_parent()
	while parts.size() < sample.parts.size() - 1:
		var extra := Sprite2D.new()
		extra.set_meta("swf_art", true)
		extra.centered = false
		extra.texture_filter = sprite.texture_filter
		parent.add_child(extra)
		parts.append(extra)
		parent.move_child(extra, sprite.get_index() + parts.size())
	# Stage pieces have no baked inverse. Local pieces already include it.
	# Padding is transparent in source space and cancels for unpadded tiles.
	var basis := (art.at as Transform2D).affine_inverse()
	var shift: Vector2 = basis.basis_xform(art.origin - art.pixel_origin / art.scale)
	if sample.space == "local": basis = Transform2D.IDENTITY
	sprite.texture = null
	sprite.region_enabled = false
	sprite.visible = true
	for i in sample.parts.size():
		var node: Sprite2D = sprite if i == 0 else parts[i - 1]
		var part: Dictionary = sample.parts[i]
		node.texture = part.texture
		node.region_enabled = true
		node.region_rect = part.region
		node.transform = (basis * part.transform).translated(shift)
		node.material = sprite.material
		node.self_modulate = art.get("modulate", Color.WHITE)
	rec.atlas_id = id


static func clear(rec: Dictionary) -> void:
	if not rec.has("atlas_id"): return
	for child in rec.atlas_parts: child.free()
	rec.erase("atlas_parts")
	rec.erase("atlas_id")
	rec.erase("placed")
	rec.sprite.texture = null
	rec.sprite.region_enabled = false
	rec.sprite.region_rect = Rect2()
	rec.sprite.visible = false