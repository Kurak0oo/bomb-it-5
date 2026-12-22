extends RefCounted
const Data = preload("res://scripts/art/atlas/atlas_data.gd")

var data: Data
var fallbacks := []
var _bytes: Callable
var _groups := {}
var _textures := {}
var _last_frame := -1


func _init(index: Dictionary, provider: Callable) -> void:
	data = Data.new(index)
	_bytes = provider


## Supply actual supported formats in preference order. Never infer ASTC
## support from the texture format reported after upload.
func select_tier(px: float, formats: Array) -> Dictionary:
	var best := {}
	for format in formats:
		for tier in data.index.tiers:
			if tier.format != format:
				continue
			if best.is_empty() or (best.scale < px and tier.scale > best.scale) \
					or (tier.scale >= px and tier.scale < best.scale):
				best = tier
	return best


## Request owns one reference. Extra consumers retain it. A pinned group
## cannot change scale halfway through drawing or loading.
func request(group: String, px: float, formats: Array, preferred := "astc") -> bool:
	var tier := select_tier(px, formats)
	if tier.is_empty() or not tier.groups.has(group):
		data.miss("group:" + group)
		return false
	if _groups.has(group):
		return is_same(_groups[group].tier, tier) and retain(group)
	if tier.format != preferred:
		fallbacks.append({"group": group, "requested": preferred, "used": tier.format})
	_groups[group] = {"tier": tier, "refs": 1, "pending": tier.groups[group].duplicate(), "error": ""}
	return true


func retain(group: String) -> bool:
	if not _groups.has(group):
		return false
	_groups[group].refs += 1
	return true


func release(group: String) -> void:
	if not _groups.has(group):
		return
	var state: Dictionary = _groups[group]
	state.refs -= 1
	if state.refs > 0:
		return
	_groups.erase(group)
	for file in state.tier.groups[group]:
		if not _groups.keys().any(func(g): return file in _groups[g].tier.groups[g]):
			_textures.erase(file)


func ready(group: String) -> bool:
	return _groups.has(group) and _groups[group].pending.is_empty() and _groups[group].error == ""


## Payload accounting per sheet. The mounted copy survives release. Provider
## bytes and the decoded image may also coexist with the GPU upload.
static func budget(tier: Dictionary, file: String) -> Dictionary:
	var encoded := int(tier.sheets[file])
	var upload := encoded if tier.format == "astc" else int(tier.side * tier.side * 4)
	return {"vfs": encoded, "provider": encoded, "image": upload, "gpu": upload}


static func decode(tier: Dictionary, bytes: PackedByteArray) -> Image:
	var side := int(tier.side)
	if tier.format == "webp":
		var image := Image.new()
		if image.load_webp_from_buffer(bytes) != OK or image.get_size() != Vector2i(side, side):
			return null
		image.convert(Image.FORMAT_RGBA8)
		# Lossy chroma can return even on transparent pixels. Clear it *after*
		# decoding because these sheets are already premultiplied.
		var pixels := image.get_data().to_int32_array()
		for i in pixels.size():
			if (pixels[i] & 0xff000000) == 0:
				pixels[i] = 0
		image.set_data(side, side, false, Image.FORMAT_RGBA8, pixels.to_byte_array())
		return image
	var format := Image.FORMAT_ASTC_4x4 if tier.format == "astc" else Image.FORMAT_RGBA8
	return Image.create_from_data(side, side, false, format, bytes)


## At most one provider read, decode and upload per process frame, even
## when multiple consumers pump. A failed group stays unavailable.
func pump() -> bool:
	var now := Engine.get_process_frames()
	if now == _last_frame:
		return false
	for state in _groups.values():
		if state.error != "":
			continue
		while not state.pending.is_empty():
			var file: String = state.pending.pop_front()
			if _textures.has(file):
				continue
			_last_frame = now
			var bytes: PackedByteArray = _bytes.call(file)
			var image: Image
			if bytes.size() == int(state.tier.sheets[file]):
				image = decode(state.tier, bytes)
			if image != null:
				var texture := ImageTexture.create_from_image(image)
				if texture != null:
					_textures[file] = texture
					return true
			state.error = file
			data.miss(file)
			return false
	return false


func sprite(id: String) -> Dictionary:
	var rec: Dictionary = data.index.sprites.get(id, {})
	if rec.is_empty():
		return data.miss(id)
	if not ready(rec.group):
		return {}
	var base := Data.matrix(rec.transform)
	var result := {"space": rec.space, "transform": base, "parts": []}
	if rec.tile == "":
		return result
	var tile: Dictionary = _groups[rec.group].tier.tiles[rec.tile]
	var unit := Vector2(rec.trim[2], rec.trim[3]) / Vector2(tile.size[0], tile.size[1])
	for part in tile.parts:
		var r: Array = part.region
		var at := Vector2(part.offset[0], part.offset[1]) * unit
		result.parts.append({"texture": _textures[part.sheet], "region": Rect2(r[0],r[1],r[2],r[3]),
			"transform": base * Transform2D(0.0, unit, 0.0, at)})
	return result
