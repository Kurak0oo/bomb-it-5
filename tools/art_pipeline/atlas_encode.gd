extends SceneTree
## P1-ATL1b shelf packer. All inputs are sorted before the first-fit pass.
const BORDER := 4
var output: String
var side: int
var lookup := {}
var masks := {}
var unique := {}
var scales := {}
var failed := false


func _init() -> void:
	var path := OS.get_cmdline_user_args()[0]
	output = path.get_base_dir()
	var job: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	side = int(job.side)
	var groups := {}
	for file in job.files:
		var info: Dictionary = job.files[file]
		var image := Image.load_from_file(job.root.path_join(file))
		if image == null or image.get_size() != Vector2i(info.size[0], info.size[1]):
			printerr("Missing or wrong size: ", file)
			quit(1)
			return
		image.convert(Image.FORMAT_RGBA8)
		if info.get("hit", false):
			masks[file] = _mask(image)
		image.premultiply_alpha()
		var rect := image.get_used_rect()
		# Transformed edges sample the neighbouring transparent texel. Keep
		# that texel where present, clamp only at an actual PNG boundary.
		if rect.has_area():
			rect = rect.grow(1).intersection(Rect2i(Vector2i.ZERO, image.get_size()))
		lookup[file] = {"tile": "", "trim": [rect.position.x, rect.position.y, rect.size.x, rect.size.y]}
		if not rect.has_area():
			continue
		image = image.get_region(rect)
		var hash := HashingContext.new()
		hash.start(HashingContext.HASH_SHA256)
		hash.update(image.get_data())
		var key := "%dx%d@%s-" % [rect.size.x, rect.size.y, info.scale] + hash.finish().hex_encode().left(24)
		lookup[file].tile = key
		if not unique.has(key):
			unique[key] = image
			scales[key] = info.scale
			groups.get_or_add(info.group, []).append(key)
	var transforms := {}
	for id in job.sprites:
		var rec: Dictionary = job.sprites[id]
		transforms[id] = _registration(rec, lookup[rec.file].trim)
	var tiers := []
	for i in job.tiers.size():
		var tier: Dictionary = job.tiers[i]
		tier.merge({"tiles": {}, "sheets": {}, "side": side})
		for group in groups:
			_pack(tier, "t%d-%s" % [i, group.replace(":", "-")], groups[group])
		tiers.append(tier)
		print(tier.scale, "x ", tier.format, " sheets=", tier.sheets.size(), " tiles=", unique.size())
	if not failed:
		_write("encoded.json", JSON.stringify({"transforms": transforms, "lookup": lookup, "masks": masks, "tiers": tiers}, "", true, true).to_utf8_buffer())
	quit(1 if failed else 0)


## Match the engine's single-precision order even for empty frames with
## very large origins. Trim belongs to the source registration, not the hash.
static func _registration(rec: Dictionary, trim: Array) -> Array:
	var at := Transform2D.IDENTITY
	if rec.at != null:
		var m: Array = rec.at
		at = Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))
	var origin := Vector2(rec.origin[0], rec.origin[1]) / float(rec.scale)
	var size := Vector2(rec.size[0], rec.size[1])
	var unit := Vector2(size.x / rec.scale / size.x, size.y / rec.scale / size.y)
	var t := at.affine_inverse() * Transform2D(0.0, unit, 0.0, origin)
	t = t.translated_local(Vector2(trim[0], trim[1]))
	return [t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y]


func _mask(image: Image) -> String:
	var bytes := image.get_data()
	var bits := PackedByteArray()
	bits.resize((bytes.size() / 4 + 7) >> 3)
	for i in bytes.size() / 4:
		if bytes[4*i + 3] >= 128:
			bits[i >> 3] |= 1 << (i & 7)
	return Marshalls.raw_to_base64(bits)


func _pack(tier: Dictionary, prefix: String, keys: Array) -> void:
	var pieces := []
	var limit := side - 2 * BORDER
	for key in keys:
		var image: Image = unique[key]
		# The Cinema and actor PNGs are rendered at 3x. Registration below
		# compensates for the independent rounding of the two axes.
		var factor: float = tier.scale / scales[key]
		if factor != 1.0:
			image = image.duplicate()
			image.resize(maxi(1, roundi(image.get_width()*factor)),
				maxi(1, roundi(image.get_height()*factor)), Image.INTERPOLATE_LANCZOS)
		tier.tiles[key] = {"size": [image.get_width(), image.get_height()], "parts": []}
		for y in range(0, image.get_height(), limit):
			for x in range(0, image.get_width(), limit):
				var w := mini(limit, image.get_width()-x)
				var h := mini(limit, image.get_height()-y)
				pieces.append({"rect": Rect2i(x,y,w,h), "key": key, "image": image, "id": pieces.size()})
	pieces.sort_custom(_larger)
	var shelves := []
	var sheets := []
	for p in pieces:
		var rect: Rect2i = p.rect
		var w := (rect.size.x + 2*BORDER + 3) & ~3
		var h := (rect.size.y + 2*BORDER + 3) & ~3
		var slot := {}
		for shelf in shelves:
			if shelf.x + w <= side and shelf.h >= h:
				slot = shelf
				break
		if slot.is_empty():
			var y: int = side if shelves.is_empty() else shelves.back().y + shelves.back().h
			if y + h > side:
				sheets.append(Image.create_empty(side, side, false, Image.FORMAT_RGBA8))
				y = 0
			slot = {"n": sheets.size()-1, "x": 0, "y": y, "h": h}
			shelves.append(slot)
		var dst := Vector2i(slot.x + BORDER, slot.y + BORDER)
		slot.x += w
		var file := "%s-%03d.%s" % [prefix, slot.n, tier.format]
		tier.tiles[p.key].parts.append({"sheet": file, "offset": [rect.position.x, rect.position.y],
			"region": [dst.x, dst.y, rect.size.x, rect.size.y]})
		_blit(sheets[slot.n], p.image, rect, dst)
	for n in sheets.size():
		var file := "%s-%03d.%s" % [prefix, n, tier.format]
		var bytes := _encode(sheets[n], tier.format)
		tier.sheets[file] = bytes.size()
		_write(file, bytes)


static func _larger(a: Dictionary, b: Dictionary) -> bool:
	if a.rect.size.y != b.rect.size.y:
		return a.rect.size.y > b.rect.size.y
	if a.rect.size.x != b.rect.size.x:
		return a.rect.size.x > b.rect.size.x
	return a.id < b.id


## Extrude edges for bilinear sampling. Internal cuts use real neighbours.
static func _blit(sheet: Image, image: Image, rect: Rect2i, dst: Vector2i) -> void:
	sheet.blit_rect(image, rect, dst)
	var w := rect.size.x
	var h := rect.size.y
	for i in [-3, -2, -1, w, w+1, w+2]:
		var x := clampi(rect.position.x+i, 0, image.get_width()-1)
		sheet.blit_rect(image, Rect2i(x, rect.position.y, 1, h), dst + Vector2i(i, 0))
	for j in [-3, -2, -1, h, h+1, h+2]:
		var y := clampi(rect.position.y+j, 0, image.get_height()-1)
		sheet.blit_rect(image, Rect2i(rect.position.x, y, w, 1), dst + Vector2i(0, j))
		for i in [-3, -2, -1, w, w+1, w+2]:
			var x := clampi(rect.position.x+i, 0, image.get_width()-1)
			sheet.set_pixelv(dst + Vector2i(i,j), image.get_pixel(x,y))


func _encode(image: Image, format: String) -> PackedByteArray:
	if format == "astc":
		var error := image.compress(Image.COMPRESS_ASTC, Image.COMPRESS_SOURCE_GENERIC, Image.ASTC_FORMAT_4x4)
		if error != OK or image.get_format() != Image.FORMAT_ASTC_4x4:
			failed = true
			return PackedByteArray()
	elif format == "webp":
		return image.save_webp_to_buffer(true, 0.90)
	return image.get_data()


func _write(name: String, bytes: PackedByteArray) -> void:
	var stream := FileAccess.open(output.path_join(name), FileAccess.WRITE)
	if bytes.is_empty() or stream == null or not stream.store_buffer(bytes):
		failed = true
		printerr("Failed to write ", name)
