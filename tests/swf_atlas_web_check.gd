extends SceneTree
## Run directly for the native controls. The release scene calls check_web
## with the same content-addressed fixture served outside the client PCK.
const Atlas = preload("res://scripts/ui/swf_atlas.gd")
const Cartoon = preload("res://scripts/ui/game_end_cartoon.gd")
const NAMES := ["winCartoon", "loseCartoon", "timeUpCartoon"]
const UNAVAILABLE := "ASTC 4x4 LDR unavailable"


static func _piece(id: String) -> Dictionary:
	return {"file": id, "pixel_origin": [0, 0], "pixel_size": [1, 1], "scale": 1}


static func _manifest(host: Node2D) -> void:
	var cartoon := Cartoon.new(host, "")
	for id in NAMES:
		cartoon._art[id] = {"total_frames": 1, "frames": {"1": _piece(id)}}
	host.set_meta("end_cartoon", cartoon)


static func _fixture() -> Dictionary:
	# Repeat one ASTC LDR void-extent block to fill a 1024-square sheet.
	var sheet := "fcfdffffffffffffffffffffffffffff".hex_decode()
	while sheet.size() < 1 << 20:
		sheet.append_array(sheet.duplicate())
	var key := Atlas.digest(sheet)
	var tile := {"size": [1, 1], "parts": [{"sheet": "shared", "region": [0, 0, 1, 1], "offset": [0, 0]}]}
	var tier := {"format": "astc", "scale": 2.25, "side": 1024, "tiles": {"t": tile},
		"groups": {}, "sheets": {"shared": sheet.size()}}
	var index := {"version": 1, "tiers": [tier], "hashes": {"shared": key},
		"sources": {}, "sprites": {}, "masks": {}, "clips": {}}
	for group in Atlas.GROUPS:
		tier.groups[group] = ["shared"]
	for id in NAMES:
		var group := "cartoons:" + str(id)
		tier.groups[group] = ["shared"]
		index.sources[id] = [id]
		index.masks[id] = "AQ=="
		index.sprites[id] = {"file": id, "group": group, "tile": "t", "scale": 1,
			"origin": [0, 0], "size": [1, 1], "at": null, "space": "local",
			"trim": [0, 0, 1, 1], "transform": [1, 0, 0, 1, 0, 0]}
		index.clips[group] = {"total": 1, "frames": {"1": {"sprite": id}}}
	var bytes := var_to_bytes(index).compress(FileAccess.COMPRESSION_DEFLATE)
	var address := Atlas.digest(bytes)
	return {"address": address, "sheet": key, "files": {address: bytes, key: sheet}}


static func _released(atlas: Atlas) -> bool:
	return not atlas.loading and not atlas.ready and atlas.store == null and atlas._http == null \
		and atlas._pending.is_empty() and atlas._bytes.is_empty() and atlas._queue.is_empty() \
		and atlas._groups.is_empty() and atlas._sheets.is_empty() and atlas._owner == null


static func _finish(host: Node2D, atlas: Atlas, corrupt: bool) -> bool:
	var tree := host.get_tree()
	var deadline := Time.get_ticks_msec() + 20000
	while atlas.loading and Time.get_ticks_msec() < deadline:
		atlas.pump()
		await tree.process_frame
	if corrupt:
		return atlas.failure.begins_with("missing or corrupt ") and atlas.index_bytes > 0 \
			and atlas.uploads == 0 and _released(atlas)
	if not atlas.ready or atlas.uploads != 1 or atlas.lookup(_piece(NAMES[0])) != NAMES[0]:
		atlas.release()
		return false
	var store := atlas.store
	var texture: Texture2D = store.sprite(NAMES[0]).parts[0].texture
	var ref: WeakRef = weakref(texture)
	var ok := texture.get_size() == Vector2(1024, 1024) and store._textures.size() == 1 \
		and store.fallbacks.is_empty() and atlas._bytes.is_empty() and atlas.failure.is_empty()
	texture = null
	atlas.release()
	await tree.process_frame
	return ok and _released(atlas) and store._textures.is_empty() and store._groups.is_empty() \
		and ref.get_ref() == null


## The shell probes the actual running context independently. Exercise start
## first so a diagnostic getExtension cannot enable the adapter by accident.
static func check_web(host: Node2D, url: String) -> Dictionary:
	_manifest(host)
	var atlas := Atlas.new()
	atlas.start(host, url.replace("/ok/", "/corrupt/"))
	var raw: Variant = JavaScriptBridge.eval("true")
	var result := {"pass": false, "raw_type": typeof(raw), "raw_value": str(raw),
		"string_true": JavaScriptBridge.eval("String(true)") == "true",
		"supported": Atlas.supports_astc(), "fallback": atlas.failure == UNAVAILABLE,
		"requests_started": atlas._http != null, "released": _released(atlas),
		"dummy": AudioServer.get_driver_name() == "Dummy", "release": OS.has_feature("release"),
		"threads": OS.has_feature("threads"), "corrupt": false, "uploads": 0}
	if not result.supported or not result.requests_started:
		atlas.release()
		return result
	result.corrupt = await _finish(host, atlas, true)
	if not result.corrupt:
		atlas.release()
		return result
	atlas = Atlas.new()
	atlas.start(host, url)
	result.released = await _finish(host, atlas, false)
	result.uploads = atlas.uploads
	result.pass = result.released and result.uploads == 1
	return result


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var host := Node2D.new()
	root.add_child(host)
	_manifest(host)
	var fixture := _fixture()
	var url: String = "res://fixture/" + fixture.address
	var atlas := Atlas.new()
	atlas.start(host, url)
	var ok := not Atlas.supports_astc() and atlas.failure == UNAVAILABLE and _released(atlas)
	atlas = Atlas.new()
	atlas.start(host, url, Callable(), "rgba")
	ok = ok and atlas.failure == "unsupported format" and _released(atlas)
	for key in [fixture.address, fixture.sheet]:
		for missing in [true, false]:
			var provider := func(name: String) -> PackedByteArray:
				var bytes: PackedByteArray = fixture.files[name]
				if name == key:
					if missing: return PackedByteArray()
					bytes = bytes.duplicate()
					bytes[0] ^= 1
				return bytes
			atlas = Atlas.new()
			atlas.start(host, url, provider)
			atlas.pump()
			ok = ok and atlas.failure == "missing or corrupt " + key and _released(atlas)
			await process_frame
	atlas = Atlas.new()
	atlas.start(host, url, func(name): return fixture.files[name])
	var recovered := await _finish(host, atlas, false)
	host.free()
	if not ok or not recovered:
		printerr("FAIL: SwfAtlas native rejection or recovery")
		quit(1)
		return
	var directory := OS.get_environment("SWF_ATLAS_FIXTURE")
	if directory != "":
		for key in fixture.files:
			FileAccess.open(directory.path_join(key), FileAccess.WRITE).store_buffer(fixture.files[key])
	print("PASS: SwfAtlas non-Web, unsupported format, missing/corrupt index and sheet, recovery and release")
	quit()
