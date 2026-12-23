extends RefCounted
## One lease per page. Preparation owns verification, requests and upload pacing.
## The page (the common parent of the SWF and hub/HUD) owns this lease. Never
## infer ownership from the last screen created, visibility or the scene root.
const Store = preload("res://scripts/art/atlas/atlas_store.gd")
const KEY := &"_direct_atlas"
const GENERATION := &"_direct_generation"
const SCREEN_GROUPS := ["settings", "powerups", "settings:preview", "game_win:snow"]
const ACTOR_GROUPS := ["shared", "r0", "r1", "r3", "r6"]

# A parentless guide cannot identify its page yet. This only defers work until
# tree entry when a hub is being built. It never selects a provider.
static var pending_guides := 0
var misses := {}
var hits := 0
var _page: WeakRef
var _generation := 0
var _format := ""
var _pins := {}
var _listeners: Array[Callable] = []


func bind(page: Control, generation: int, format: String, screens: Store, cinema: Store, groups: Array) -> bool:
	if _page != null or not is_instance_valid(page) or page.is_queued_for_deletion() \
			or generation <= page.get_meta(GENERATION, 0) or page.has_meta(KEY) \
			or format not in ["astc", "rgba"] or groups.is_empty():
		return false
	_format = format
	for group in groups:
		var store := screens if group in SCREEN_GROUPS else cinema
		if not group is String or (group not in SCREEN_GROUPS and group not in ACTOR_GROUPS) or _pins.has(group) or store == null \
				or not store.ready(group) or not _valid_tier(store, group):
			_drop()
			return false
		store.retain(group)
		_pins[group] = {"store": store, "state": store._groups[group], "tier": store._groups[group].tier, "index": store.data.index}
	_page = weakref(page)
	_generation = generation
	page.set_meta(GENERATION, generation)
	page.set_meta(KEY, self)
	page.tree_exiting.connect(release, CONNECT_ONE_SHOT)
	if _guide(): pending_guides += 1
	return true


func _guide() -> bool:
	return _pins.has("powerups") or _pins.has("settings") or _pins.has("settings:preview")


func _valid_tier(store: Store, group: String) -> bool:
	if store.data.index.get("version") != 1: return false
	if (group in SCREEN_GROUPS) != store.data.index.has("loads"): return false
	var tier: Dictionary = store._groups[group].tier
	var scale := 3.0 if _format == "rgba" else 2.25
	if tier.get("format") != _format or tier.get("scale") != scale or tier.get("side") != 1024 \
			or not is_same(store.select_tier(scale, [_format]), tier) or not tier.groups.get(group) is Array:
		return false
	for file in tier.groups[group]:
		var texture = store._textures.get(file)
		if not texture is ImageTexture or texture.get_size() != Vector2(1024, 1024) \
				or tier.sheets.get(file) != 1024 * 1024 * (4 if _format == "rgba" else 1):
			return false
	return not tier.groups[group].is_empty()


static func of(view: Node):
	while is_instance_valid(view):
		if view.has_meta(GENERATION): return view.get_meta(KEY) if view.has_meta(KEY) else null
		view = view.get_parent()
	return null


func miss(key: String) -> void:
	misses[key] = misses.get(key, 0) + 1


func watch(callback: Callable) -> void:
	if callback not in _listeners: _listeners.append(callback)


func release() -> void:
	if _pins.is_empty(): return
	var page = _page.get_ref()
	if _guide(): pending_guides -= 1
	if is_instance_valid(page):
		if page.tree_exiting.is_connected(release): page.tree_exiting.disconnect(release)
		if page.has_meta(KEY) and page.get_meta(KEY) == self: page.remove_meta(KEY)
	for callback in _listeners:
		if callback.is_valid(): callback.call(self)
	_listeners.clear()
	_drop()


func _drop() -> void:
	for group in _pins:
		var pin: Dictionary = _pins[group]
		if is_same(pin.store._groups.get(group), pin.state): pin.store.release(group)
	_pins.clear()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and not _pins.is_empty():
		if _guide(): pending_guides -= 1
		_drop()


## A failed registration never returns a partial set, even if another group
## happens to own all the same sheets. The verified indexes are immutable.
func lookup(view: Node, group: String, prefix: String, art: Dictionary, clip := "", frame := "") -> SheetImage:
	var file := prefix + String(art.get("file", ""))
	var result := _resolve(view, group, file, art, clip, frame)
	if result == null:
		miss(file)
	else:
		hits += 1
	return result


func _resolve(view: Node, group: String, file: String, art: Dictionary, clip: String, frame: String) -> SheetImage:
	if not _pins.has(group) or of(view) != self: return null
	var page = _page.get_ref()
	if not is_instance_valid(page) or page.is_queued_for_deletion() or page.get_meta(GENERATION) != _generation \
			or not (view == page or page.is_ancestor_of(view)): return null
	var pin: Dictionary = _pins[group]
	var store: Store = pin.store
	if not is_same(store.data.index, pin.index) or not is_same(store._groups.get(group), pin.state) \
			or not store.ready(group): return null
	var tier: Dictionary = pin.state.tier
	if not is_same(tier, pin.tier) or tier.format != _format or tier.side != 1024 or tier.scale != (3.0 if _format == "rgba" else 2.25): return null
	var ids = pin.index.sources.get(file)
	if not ids is Array or not _grid(art.get("pixel_size"), 2) or not _grid(art.get("pixel_origin"), 2) \
			or art.get("scale") not in [1.0, 3.0]: return null
	var match_id := ""
	for id in ids:
		var rec = pin.index.sprites.get(id)
		if not id is String or not rec is Dictionary or rec.get("file") != file: return null
		if rec.get("origin") != art.get("pixel_origin") or rec.get("size") != art.get("pixel_size") \
				or rec.get("scale") != art.get("scale") or not rec.has("at") or rec.at != art.get("at"): continue
		if not match_id.is_empty() or rec.get("group") != group \
				or rec.get("space") != ("stage" if rec.at == null else "local"): return null
		match_id = id
	if match_id.is_empty(): return null
	if clip != "" and pin.index.clips.get(clip, {}).get("frames", {}).get(frame, {}).get("sprite") != match_id:
		return null
	var row: Dictionary = pin.index.sprites[match_id]
	if not _grid(row.get("size"), 2) or not _grid(row.get("trim"), 4) or not row.get("tile") is String: return null
	var size := Vector2(row.size[0], row.size[1])
	if size.x <= 0 or size.y <= 0: return null
	var image := SheetImage.new()
	image.extent = size
	if row.tile == "":
		if group != "shared" and group != "settings:preview": return null
		return image if row.trim.all(func(v): return v == 0) else null
	var trim := Rect2(row.trim[0], row.trim[1], row.trim[2], row.trim[3])
	if not trim.has_area() or not Rect2(Vector2.ZERO, size).encloses(trim): return null
	var tile = tier.tiles.get(row.tile)
	if not tile is Dictionary or not _grid(tile.get("size"), 2) or not tile.get("parts") is Array: return null
	var grid := Vector2(tile.size[0], tile.size[1])
	if grid != (trim.size * minf(1.0, tier.scale / row.scale)).round().max(Vector2.ONE): return null
	var covered := []
	var area := 0.0
	for part in tile.parts:
		if not part is Dictionary or not _grid(part.get("offset"), 2) or not _grid(part.get("region"), 4) \
				or part.get("sheet") not in tier.groups[group]: return null
		var texture = store._textures.get(part.sheet)
		if not texture is ImageTexture or texture.get_size() != Vector2.ONE * tier.side: return null
		var r: Array = part.region
		var region := Rect2(r[0], r[1], r[2], r[3])
		if not region.has_area() or not Rect2(Vector2.ZERO, texture.get_size()).encloses(region): return null
		var rect := Rect2(Vector2(part.offset[0], part.offset[1]), region.size)
		if not Rect2(Vector2.ZERO, grid).encloses(rect): return null
		for other in covered:
			if rect.intersects(other): return null
		covered.append(rect)
		area += rect.get_area()
		image.parts.append([weakref(texture), region, Rect2(trim.position + rect.position * trim.size / grid, rect.size * trim.size / grid)])
	return image if area == grid.x * grid.y else null


static func _grid(values: Variant, count: int) -> bool:
	if not values is Array or values.size() != count: return false
	for n in values:
		if not (n is float or n is int) or not is_finite(n) or n != floor(n): return false
	return true


## A logical source rectangle, not an upload. Let Sprite2D and TextureRect do
## their normal centring, aspect fit and clipping. Map each part separately
## because the bake rounds the two axes independently, including the last strip.
class SheetImage extends Texture2D:
	var extent: Vector2
	var parts := []

	func _get_width() -> int: return int(extent.x)
	func _get_height() -> int: return int(extent.y)

	func _draw_rect(canvas: RID, rect: Rect2, _tile: bool, color: Color, _transpose: bool) -> void:
		_draw_rect_region(canvas, rect, Rect2(Vector2.ZERO, extent), color, false, true)

	func _draw_rect_region(canvas: RID, rect: Rect2, src: Rect2, color: Color, _transpose: bool, clip: bool) -> void:
		if not src.has_area(): return
		for part in parts:
			var region: Rect2 = part[1]
			var original: Rect2 = part[2]
			var visible := original.intersection(src)
			if not visible.has_area(): continue
			var dst := Rect2(rect.position + (visible.position - src.position) * rect.size / src.size,
					visible.size * rect.size / src.size)
			var uv := Rect2(region.position + (visible.position - original.position) * region.size / original.size,
					visible.size * region.size / original.size)
			var texture: Texture2D = part[0].get_ref()
			if texture != null: texture.draw_rect_region(canvas, dst, uv, color, false, clip)
