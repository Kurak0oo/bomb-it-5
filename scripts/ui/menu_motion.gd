extends RefCounted
## Optional menu adapter. Authenticate before parsing, then share these tables
## with the screen and store. Never retain a selection across an apply or upload.
const Data = preload("res://scripts/art/atlas/atlas_data.gd")
const Blend = preload("res://scripts/ui/swf_blend.gdshader")
const Packs = preload("res://scripts/web_packs.gd")
# Exact canonical v1 output of menu_motion.py. Changing any certified input,
# including a peak, requires a fresh offline qualification and allow-list.
const RECIPE := "79632d92751467cd12c703007537d1d6c30fc5c7c7e7bdd60e824447d7f06e12"
# Only two owner_edits explanations differ. Preserve the supplied document.
const LAYOUT_NOTES := "63ea03219a525d2813fd4d2e00837be596d9c61913245899852794daaee3b1ce"
const HARDLIGHT := "73c42f9fb6122bb1621aa516a14e1c79ff3ab0a90da3ba6fa3f4df560a3bec93"
const PHONE := "16aafe0c59f0cb523b6472b02ae51b178c26e550867557d7033f1c33cd413fe3"

var index := {}
var layout := {}
var manifest := {}
var _tracks := {}
var _owner: WeakRef


static func _digest(bytes: PackedByteArray) -> String:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(bytes)
	return hash.finish().hex_encode()


static func _freeze(value: Variant) -> void:
	if value is Dictionary or value is Array:
		for key in value:
			_freeze(value[key] if value is Dictionary else key)
		value.make_read_only()


func clear() -> void:
	_owner = null
	_tracks = {}
	index = {}
	layout = {}
	manifest = {}


## Load once in place of parsing these JSON inputs separately. Only these
## authenticated tables may be used. Provider must verify actual sheet bytes.
func configure(recipe: PackedByteArray, atlas: PackedByteArray, scene: PackedByteArray,
		pack: PackedByteArray) -> bool:
	clear()
	if recipe.size() > 2048 or _digest(recipe) != RECIPE: return false
	var spec: Dictionary = JSON.parse_string(recipe.get_string_from_utf8())
	if spec.version != 1 or spec.tracks.size() != 8 or atlas.size() > 16 << 20 \
			or scene.size() > 3 << 20 or pack.size() > 2 << 20: return false
	if _digest(atlas) != spec.index or _digest(scene) not in [spec.layout, LAYOUT_NOTES] \
			or _digest(pack) not in [spec.manifest, PHONE]: return false
	index = JSON.parse_string(atlas.get_string_from_utf8())
	layout = JSON.parse_string(scene.get_string_from_utf8())
	manifest = JSON.parse_string(pack.get_string_from_utf8())
	_tracks = spec.tracks
	_freeze([index, layout, manifest, _tracks])
	return true


## Bind after SwfScreen.build. A failed rebind also retires the old screen.
func attach(screen: Node2D) -> bool:
	_owner = null
	if _tracks.is_empty() or not is_instance_valid(screen) or screen.screen_name != &"menu" or screen.live_game \
			or not is_same(screen.layout, layout): return false
	for path in _tracks:
		var rec: Dictionary = screen._by_path_rec.get(path, {})
		if rec.is_empty() or rec.path != path or rec.entry.role != "sequence" or rec.hit != null \
				or rec.art.size() != manifest.sequences[path].size(): return false
		for k in rec.art.size():
			if not _matches(rec, k): return false
	_owner = weakref(screen)
	return true


func _matches(rec: Dictionary, k: int) -> bool:
	var art: Dictionary = rec.art[k]
	var path: String = rec.path
	var key := int(rec.entry.art_frames[k])
	var row: Dictionary = manifest.sequences[path][str(key)]
	var px: Variant = manifest.get("phone_sequences", {}).get(path)
	var origin := Vector2(row.pixel_origin[0], row.pixel_origin[1])
	if art.get("index") != key or art.get("file") != Packs.path("res://original/screens/menu/" + row.file) \
			or art.get("scale") != row.scale or art.get("pixel_origin") != origin \
			or art.get("size") != Vector2(row.pixel_size[0], row.pixel_size[1]) \
			or art.get("origin") != origin / row.scale or rec.get("phone_px") != px \
			or art.has("state") or art.has("of") or art.has("modulate"): return false
	var spec: Dictionary = _tracks[path]
	if px != null:
		var alias: Dictionary = index.aliases.get("menu/" + row.file, {})
		if alias.get("fit") != spec.fit or alias.get("sprite") != index.clips[spec.clip].frames[str(key)].sprite:
			return false
	return true


static func _material(rec: Dictionary, blend: String) -> bool:
	var sprite: Sprite2D = rec.get("sprite")
	if not is_instance_valid(sprite) or sprite.use_parent_material or sprite.modulate != Color.WHITE \
			or sprite.get_parent() != rec.node or sprite.centered or rec.has("color_offset") \
			or sprite.texture_filter != CanvasItem.TEXTURE_FILTER_LINEAR: return false
	var mat := sprite.material
	if mat == null or mat.next_pass != null: return false
	if blend == "Normal":
		return sprite.get_index() == 0 and mat is CanvasItemMaterial \
			and mat.blend_mode == CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	return blend == "HardLight" and mat is ShaderMaterial and mat.shader == Blend \
		and mat.shader.code.sha256_text() == HARDLIGHT \
		and mat.get_shader_parameter("mode") == 9 and sprite.get_index() == 1 \
		and rec.node.get_child(0) is BackBufferCopy and rec.node.get_child(0).visible \
		and rec.node.get_child(0).copy_mode == BackBufferCopy.COPY_MODE_VIEWPORT


## MainMenuUI.initView plays bg.stars and bg.mc. SwfScreen._apply sets
## swf_alpha but leaves sequence nodes white. Scale only each split sprite's
## self_modulate in SwfAtlas.place, using a shallow copy of its original art.
## {} means decline. A certified blank is an explicit zero-part draw.
func select(screen: Node2D, path: String, tier: Dictionary) -> Dictionary:
	if _owner == null or not is_instance_valid(screen) or _owner.get_ref() != screen \
			or not is_same(tier, index.tiers[1]) or not _tracks.has(path) \
			or not is_same(screen.layout, layout) or screen.live_game: return {}
	var rec: Dictionary = screen._by_path_rec.get(path, {})
	var k := int(rec.get("want_art", -1))
	if k < 0 or screen.screen_name != &"menu" or rec.path != path or rec.art.size() != manifest.sequences[path].size() \
			or k >= rec.art.size() or rec.hit != null or rec.override != -1 \
			or rec.has("state_frame") or rec.offset != Vector2.ZERO or not _matches(rec, k): return {}
	var art: Dictionary = rec.art[k]
	var key: int = art.index
	var keys: Array = rec.entry.art_frames
	if key > screen.index or (k+1 < keys.size() and keys[k+1] <= screen.index) \
			or screen._state_index(rec, screen.index) != screen.index \
			or art.get("at") != screen._global_at(rec, key): return {}
	var spec: Dictionary = _tracks[path]
	var frames: Dictionary = index.clips[spec.clip].frames
	var logical: String = frames[str(key)].sprite
	var alpha := float(rec.node.get_meta("swf_alpha"))
	var draw := logical
	var ratio := 1.0
	if spec.has("peak"):
		if not _material(rec, spec.blend) or rec.entry.blend_mode != spec.blend \
				or alpha != rec.entry.track[k][1][9] or art.at != Data.matrix(rec.entry.stage_matrix):
			return {}
		var r := rec
		while not r.is_empty():
			if r.parent != r.entry.parent or r.hit != null or r.offset != Vector2.ZERO or r.has("phone") or r.has("restart") \
					or r.has("play_from") or r.node.modulate != Color.WHITE or not r.node.visible \
					or r.static != Data.matrix(r.entry.stage_matrix) or r.has("color_offset") \
					or screen._global_at(r, screen.index) != Data.matrix(r.entry.stage_matrix): return {}
			if r.parent == "": break
			if not screen._by_path_rec.has(r.parent): return {}
			r = screen._by_path_rec[r.parent]
		ratio = alpha / spec.alpha
		draw = frames[str(int(spec.peak))].sprite
	# swf_blend.fragment uses texture(TEXTURE, UV) * COLOR. With the
	# texture already in COLOR, both samples contribute the source ratio.
	# Apply their product once, without changing logical alpha or the node.
	var factor := ratio * ratio if spec.get("blend") == "HardLight" else ratio
	var blank: bool = index.sprites[logical].tile == ""
	return {"logical": logical, "key": key, "alpha": alpha, "file": art.file,
		"draw": "" if blank else draw, "blank": blank, "ratio": ratio, "factor": factor}
