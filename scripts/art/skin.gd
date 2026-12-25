extends RefCounted
## Art per slot: the skin manifest, then the original pack; defaults remain native drawings.

const Catalog = preload("res://scripts/art/catalog.gd")
const Fidelity = preload("res://scripts/fidelity.gd")
const ACTIVE := "res://assets/skins/active.json"
const IMPORTS := "res://assets/skins/imports/"
## Ignored local pack of original art built by tools/art_pipeline/original_pack.py (ADR 0008).
const ORIGINAL := "res://original/"
const ORIGINAL_PACK := "res://original/active.json"
var _records: Dictionary = {}
## Original-pack art shown beneath the records under the original profile; never applied or saved.
var _pack: Dictionary = {}
var _textures: Dictionary = {}
## Visible-pixel boxes per plate region, keyed by "path|region" (see `screen_frame`).
var _boxes: Dictionary = {}


func _init(saved: bool = true) -> void:
	if saved: _records = _read(ACTIVE)
	if Fidelity.original: _pack = _read(ORIGINAL_PACK, ORIGINAL)


func entry(id: String) -> Dictionary:
	return _records.get(id, {}).duplicate(true)


func texture(id: String) -> Texture2D:
	var record := _shown(id)
	var path: String = record.get("path", "")
	if not path.begins_with(IMPORTS) and not path.begins_with(ORIGINAL): return null
	if _textures.has(path): return _textures[path]
	if not FileAccess.file_exists(path): return null
	var image := Image.new()
	if image.load(path) != OK or image.is_empty(): return null
	var loaded := ImageTexture.create_from_image(image)
	_textures[path] = loaded
	return loaded


func button_texture(id: String) -> Texture2D:
	var image := texture(id)
	if image == null: return null
	var record := _shown(id)
	var first := AtlasTexture.new()
	first.atlas = image
	first.region = Rect2(Vector2.ZERO, Vector2(image.get_size()) / Vector2(record.get("columns", 1), record.get("rows", 1)))
	return first


func draw(canvas: CanvasItem, id: String, rect: Rect2, tick: float = 0,
		facing: Vector2 = Vector2.DOWN, progress: float = -1.0, modulation: Color = Color.WHITE) -> bool:
	var image := texture(id)
	if image == null: return false
	var record := _shown(id)
	var columns: int = record.get("columns", 1)
	var rows: int = record.get("rows", 1)
	var frame := mini(columns - 1, floori(clampf(progress, 0, 1) * columns)) if progress >= 0 else posmod(floori(tick * float(record.get("fps", 8)) / 35.0), columns)
	var row := 0
	if rows == 4: row = 0 if facing.y > 0 else 2 if facing.y < 0 else 1 if facing.x > 0 else 3
	var pitch := Vector2(image.get_size()) / Vector2(columns, rows)
	var bounds := rect.size * float(record.get("scale", 1))
	var size := pitch * minf(bounds.x / pitch.x, bounds.y / pitch.y)
	if id in ["ui.background", "ui.frame", "ui.board_frame", "board.floor_even", "board.floor_odd"] or id.begins_with("ui.button_"): size = bounds
	var offset := Vector2(float(record.get("x", 0)), float(record.get("y", 0)))
	canvas.draw_texture_rect_region(image, Rect2(rect.get_center() - size / 2 + offset, size),
		Rect2(Vector2(frame, row) * pitch, pitch), Color(record.get("tint", "ffffffff")) * modulation)
	return true


## A screen sheet, ready to draw: the record's first frame, or `crop` in sheet pixels.
## Crops exist only where the captured sheet needs one; see `scripts/art/screen_layout.gd`.
func screen_plate(id: String, crop := Rect2()) -> Texture2D:
	var image := texture(id)
	if image == null: return null
	var record := _shown(id)
	var region := crop if crop.size.x > 0 and crop.size.y > 0 else Rect2(Vector2.ZERO, _pitch(image, record))
	if region.size.x <= 0 or region.size.y <= 0: return null
	var plate := AtlasTexture.new()
	plate.atlas = image
	plate.region = region
	return plate


## Whether `id` has a usable screen sheet: a resolved record whose image loads.
func has_screen(id: String) -> bool:
	return screen_plate(id) != null


## The page rectangle the whole plate draws into: its visible pixels fitted to the page
## height and centred, never cropped. Transparent plate margins show `screen_fill`.
func screen_frame(id: String, crop := Rect2()) -> Rect2:
	var plate := screen_plate(id, crop)
	if plate == null: return Rect2()
	var box := _alpha_box(id, plate.region)
	if box.size.y <= 0: return Rect2()
	var scale := 720.0 / box.size.y
	return Rect2(Vector2(640, 360) - (box.position + box.size / 2) * scale, plate.region.size * scale)


## Most common opaque pixel on the visible plate's edge: the colour behind its margins.
func screen_fill(id: String, crop := Rect2()) -> Color:
	var plate := screen_plate(id, crop)
	if plate == null: return Color("102c3b")
	var box := _alpha_box(id, plate.region)
	var image: Image = plate.atlas.get_image()
	var counts := {}
	for colour in _edge_pixels(image, Rect2(box.position + plate.region.position, box.size)):
		var key := colour.to_html(false)
		counts[key] = counts.get(key, 0) + 1
	if counts.is_empty(): return Color("102c3b")
	var best := ""
	for key in counts:
		if best == "" or counts[key] > counts[best]: best = key
	return Color(best)


func _pitch(image: Texture2D, record: Dictionary) -> Vector2:
	return Vector2(image.get_size()) / Vector2(int(record.get("columns", 1)), int(record.get("rows", 1)))


## The region's visible pixels, cached by path and region (Alpha boxes never change).
func _alpha_box(id: String, region: Rect2) -> Rect2:
	var path: String = _shown(id).get("path", "")
	var key := "%s|%s" % [path, region]
	if not _boxes.has(key):
		var image: Image = texture(id).get_image() if texture(id) != null else null
		_boxes[key] = image.get_region(Rect2i(region)).get_used_rect() if image != null else Rect2i()
	return Rect2(_boxes[key])


func _edge_pixels(image: Image, box: Rect2) -> Array[Color]:
	var pixels: Array[Color] = []
	var x0 := int(box.position.x)
	var y0 := int(box.position.y)
	var x1 := x0 + int(box.size.x) - 1
	var y1 := y0 + int(box.size.y) - 1
	for x in range(x0, x1 + 1):
		for y in [y0, y1]:
			var colour := image.get_pixel(x, y)
			if colour.a > 0.5: pixels.append(colour)
	for y in range(y0, y1 + 1):
		for x in [x0, x1]:
			var colour := image.get_pixel(x, y)
			if colour.a > 0.5: pixels.append(colour)
	return pixels


## A chosen replacement, else the original pack's art for the slot.
## The original clip's box around its registration point, in the clip's 32-unit cell
## (`Box.setItem`): a pack record draws at the original size and may overhang its cell.
## Workbench replacements carry none and fit their slot rectangle.
func registration(id: String) -> Rect2:
	var box: Array = _shown(id).get("registration", [])
	return Rect2(box[0], box[1], box[2], box[3]) if box.size() == 4 else Rect2()


func _shown(id: String) -> Dictionary:
	return _records.get(id, _pack.get(id, {})).duplicate(true)


func _read(path: String, folder: String = IMPORTS) -> Dictionary:
	if not FileAccess.file_exists(path): return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary or parsed.get("version") != 1: return {}
	var stored: Variant = parsed.get("overrides", {})
	if not stored is Dictionary: return {}
	var valid := {}
	for id in stored:
		if not id is String or Catalog.find(id).is_empty() or not stored[id] is Dictionary: continue
		var record: Dictionary = stored[id].duplicate(true)
		if not record.get("path", "") is String or not record.get("path", "").begins_with(folder): continue
		valid[id] = _normalize(record)
	return valid


func _normalize(record: Dictionary) -> Dictionary:
	var normalized := record.duplicate(true)
	for setting in [["columns", 1, 1, 64], ["rows", 1, 1, 4], ["fps", 8, 0, 35],
		["scale", 1, 0.1, 4], ["x", 0, -128, 128], ["y", 0, -128, 128]]:
		var value: Variant = record.get(setting[0], setting[1])
		if not (value is int or value is float): value = setting[1]
		normalized[setting[0]] = clampf(float(value), setting[2], setting[3])
	normalized.columns = int(normalized.columns)
	normalized.rows = 4 if int(normalized.rows) == 4 else 1
	normalized.tint = record.get("tint", "ffffffff") if record.get("tint", "ffffffff") is String else "ffffffff"
	return normalized
