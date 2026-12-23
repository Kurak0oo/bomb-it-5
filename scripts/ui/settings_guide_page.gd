extends Control
const Direct = preload("res://scripts/ui/direct_atlas.gd")
const WebPacks = preload("res://scripts/web_packs.gd")
## The Settings hub's GUIDE tab (checkpoint 6, C6-S4, #95; the owner's mockup 03-Guide), in
## three parts:
## - BASICS: DRAG TO MOVE and TAP TO DROP, each a card showing a window of the real Candy
##   Factory map (ControlsPreview's map, no robot) under the gameplay screen's own stick or bomb
##   button, and TRY CONTROLS, which opens the Controls tab's preview.
## - POWER-UPS: the original power-ups page's own list (its panel piece `@447`, rendered from
##   the SWF: power-ups, weapons and vehicles with their icons and names).
## - MODES: the game settings screen's four mode cards (frame 1 of `arcadeMode`, `killMode`,
##   `collectMode`, `paintingMode`) with the original's one-line description of each
##   (localization ModeLoading_5-8).
## Cards, captions, arrows and the TRY CONTROLS button are new art (placeholders until the
## owner accepts them); the map, the bomb, the list and the mode cards are the original's.

const HubWidgets = preload("res://scripts/ui/hub_widgets.gd")
const HubDraw = preload("res://scripts/ui/hub_draw.gd")
const TouchControls = preload("res://scripts/ui/touch_controls.gd")
const ControlsPreview = preload("res://scripts/ui/controls_preview.gd")

signal try_controls

const PARTS: Array[StringName] = [&"basics", &"power_ups", &"modes"]
const PART_CAPTIONS: Array[String] = ["BASICS", "POWER-UPS", "MODES"]
const POWER_UPS_PACK := "res://original/screens/powerups/manifest.json"
const POWER_UPS_LIST := "/root1/__mainMc/GameMc/@0/@0/@447"
const SETTINGS_PACK := "res://original/screens/settings/manifest.json"
const MODE_ROOT := "/root1/__mainMc/GameMc/@0/@0/"
## The game settings screen's cards, in its order, with each mode's description string.
const MODES := [["arcadeMode", "ModeLoading_5"], ["killMode", "ModeLoading_6"], ["collectMode", "ModeLoading_7"],
	["paintingMode", "ModeLoading_8"]]
const LOCALIZATION := "res://scenes/swf/localization.json"
## The cards' map windows: the map's top-left and top-right corners.
const MOVE_WINDOW := Rect2i(0, 0, 7, 6)
const DROP_WINDOW := Rect2i(10, 0, 7, 6)
const CAPTION_H := 78.0

var part: StringName = &"basics"
var tabs: HubWidgets.Segmented
## (Untyped: the playground history cannot freeze a typed array of nodes yet; ledger C6-S1 note.)
var cards: Array = []
var try_button: BaseButton
var power_ups: TextureRect
var mode_cards: Array = []
var mode_texts: Array[String] = []


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	tabs = HubWidgets.Segmented.new(PARTS, PART_CAPTIONS, part)
	tabs.name = "Parts"
	tabs.light = true
	tabs.changed.connect(show_part)
	add_child(tabs)
	for kind in [&"move", &"drop"]:
		var card := Card.new(kind == &"move")
		card.name = "Card_" + String(kind)
		add_child(card)
		cards.append(card)
	try_button = TryButton.new()
	try_button.name = "TryControls"
	try_button.pressed.connect(func() -> void: try_controls.emit())
	add_child(try_button)
	power_ups = TextureRect.new()
	power_ups.name = "PowerUps"
	power_ups.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	power_ups.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	power_ups.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	power_ups.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(power_ups)
	var strings = JSON.parse_string(FileAccess.get_file_as_string(LOCALIZATION)) if FileAccess.file_exists(LOCALIZATION) else null
	for mode: Array in MODES:
		var card := TextureRect.new()
		card.name = "Mode_" + String(mode[0])
		card.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		card.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		card.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		card.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(card)
		mode_cards.append(card)
		mode_texts.append(String(strings.get("strings", {}).get(mode[1], "")) if strings is Dictionary else "")
	if not Direct.pending_guides: _images(null)
	show_part(part)


func _enter_tree() -> void:
	var lease: Direct = Direct.of(self)
	if lease != null:
		lease.watch(_released)
		_images(lease)
	elif power_ups.texture == null:
		_images(null)


func _exit_tree() -> void:
	_clear_images()


func _clear_images() -> void:
	for rect in [power_ups] + mode_cards:
		if rect.texture is Direct.SheetImage: rect.texture = null


func _released(_lease: Direct) -> void:
	if Direct.of(self) != null: return
	_clear_images()
	if is_inside_tree(): _images(null)


func _images(lease: Direct) -> void:
	var material: CanvasItemMaterial
	if lease != null:
		material = CanvasItemMaterial.new()
		material.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	_set_image(power_ups, POWER_UPS_PACK, "pieces", POWER_UPS_LIST, "", lease, material)
	for i in mode_cards.size():
		_set_image(mode_cards[i], SETTINGS_PACK, "frames", MODE_ROOT + String(MODES[i][0]), "1", lease, material)


func show_part(id: StringName) -> void:
	if not id in PARTS: return
	part = id
	tabs.set_value(id)
	for card: Control in cards: card.visible = id == &"basics"
	try_button.visible = id == &"basics"
	power_ups.visible = id == &"power_ups"
	for card: Control in mode_cards: card.visible = id == &"modes"
	queue_redraw()


func layout(area: Vector2) -> void:
	size = area
	tabs.size = Vector2(area.x - 8, 84)
	tabs.position = Vector2(4, 0)
	var top := 110.0
	var button_h := 96.0
	var card_h := area.y - top - button_h - 30.0
	var gap := 26.0
	var card_w := (area.x - gap) * 0.5
	for i in cards.size():
		cards[i].position = Vector2(i * (card_w + gap), top)
		cards[i].size = Vector2(card_w, card_h)
		cards[i].layout()
	try_button.size = Vector2(minf(600.0, area.x * 0.64), button_h)
	try_button.position = Vector2((area.x - try_button.size.x) * 0.5, area.y - button_h)
	power_ups.position = Vector2(0, top)
	power_ups.size = Vector2(area.x, area.y - top)
	var mode_w := (area.x - 3 * 18.0) / 4.0
	var text_h := 120.0
	for i in mode_cards.size():
		mode_cards[i].position = Vector2(i * (mode_w + 18.0), top + 10)
		mode_cards[i].size = Vector2(mode_w, minf(mode_w, area.y - top - text_h - 10))
	queue_redraw()


func _draw() -> void:
	if part != &"modes": return
	for i in mode_cards.size():
		var card: Control = mode_cards[i]
		var box := Rect2(card.position.x, card.position.y + card.size.y + 8, card.size.x, size.y - card.position.y - card.size.y - 8)
		HubDraw.fill(self, Rect2(box.position, Vector2(box.size.x, minf(box.size.y, 150))), 18, Color("a5faff"))
		_wrapped(mode_texts[i], box, 30)


## Dark text centred in `box`, broken into lines on spaces to fit its width.
func _wrapped(value: String, box: Rect2, font_size: int) -> void:
	var lines: Array[String] = []
	var line := ""
	for word in value.split(" "):
		var next := word if line == "" else line + " " + word
		if HubDraw.text_width(next, font_size) > box.size.x - 8 and line != "":
			lines.append(line)
			line = word
		else:
			line = next
	if line != "": lines.append(line)
	var step := font_size * 1.15
	var top := box.position.y + (minf(box.size.y, 150) - step * lines.size()) * 0.5
	for i in lines.size():
		HubDraw.text(self, Vector2(box.get_center().x, top + step * (i + 0.5)), lines[i], font_size,
			HubWidgets.LABEL, Color(0, 0, 0, 0), 0)


## TextureRect keeps its native aspect fit and clipping. Source images
## are straight-alpha with mipmaps. Sheets are premultiplied, one level.
func _set_image(rect: TextureRect, pack: String, kind: String, path: String, frame: String,
		lease: Direct, premult: CanvasItemMaterial) -> void:
	var manifest = WebPacks.manifest(pack) if FileAccess.file_exists(pack) else null
	var art = manifest.get(kind, {}).get(path) if manifest is Dictionary else null
	if art is Dictionary and frame != "": art = art.get(frame)
	rect.material = null
	rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	rect.texture = null
	if lease != null:
		var group := pack.get_base_dir().get_file()
		rect.texture = lease.lookup(self, group, group + "/", art if art is Dictionary else {})
		if rect.texture != null:
			rect.material = premult
			rect.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
			return
	if art is Dictionary: rect.texture = _pack_texture(pack, art)


static func _pack_texture(pack: String, art: Dictionary) -> Texture2D:
	var file := WebPacks.path(pack.get_base_dir().path_join(String(art.file)))
	var image := WebPacks.image(file) if FileAccess.file_exists(file) else null
	if image == null: return null
	image.convert(Image.FORMAT_RGBA8)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


## A BASICS card: a window of the map with the gameplay screen's stick (and the four ways it
## moves) or its bomb button (and the press it takes) over it, and its caption under it.
class Card extends Control:
	var move := true
	var map: ControlsPreview
	## The bomb on the button: premultiplied, as the gameplay screen's button draws it.
	var icon := Sprite2D.new()

	func _init(is_move: bool) -> void:
		move = is_move
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		map = ControlsPreview.new(0, 0, 0, MOVE_WINDOW if move else DROP_WINDOW, false)
		map.overlay.draw.connect(_draw_overlay)
		add_child(map)
		var premult := CanvasItemMaterial.new()
		premult.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
		icon.material = premult
		icon.name = "BombIcon"
		map.overlay.add_child(icon)

	func _enter_tree() -> void:
		var lease: Direct = Direct.of(self)
		if lease != null: lease.watch(_released)
		map.overlay.queue_redraw()

	func _exit_tree() -> void:
		TouchControls.clear_bomb(icon)

	func _released(_lease: Direct) -> void:
		if Direct.of(self) != null: return
		TouchControls.clear_bomb(icon)
		map.overlay.queue_redraw()

	func layout() -> void:
		map.position = Vector2.ZERO
		map.size = Vector2(size.x, size.y - CAPTION_H)
		map.overlay.queue_redraw()
		queue_redraw()

	func _process(_delta: float) -> void:
		# The bomb lands once the actors pack's background parse has it.
		if not move and is_visible_in_tree() and not has_meta("bomb_drawn") and TouchControls.bomb_available(self):
			set_meta("bomb_drawn", true)
			map.overlay.queue_redraw()

	func _draw_overlay() -> void:
		var ci := map.overlay
		var c := map.size * 0.5
		var r := minf(map.size.x, map.size.y) * 0.34
		if move:
			var knob := r * TouchControls.KNOB_R / TouchControls.STICK_R
			TouchControls.draw_stick(ci, c, r, knob, Vector2(r * 0.35, -r * 0.35), true, 1.0)
			for dir in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
				var tip: Vector2 = c + dir * r * 0.82
				var side: Vector2 = Vector2(-dir.y, dir.x) * r * 0.12
				var back: Vector2 = tip - dir * r * 0.12
				ci.draw_polyline(PackedVector2Array([back + side, tip, back - side]), Color(1, 1, 1, 0.9), r * 0.06, true)
		else:
			icon.modulate = TouchControls.draw_bomb_disc(ci, c, r, true, 1.0)
			TouchControls.set_bomb(self, icon, roundi(r * 1.25))
			icon.position = (c - Vector2(0, r * 0.05)).round()
			for i in 2:
				ci.draw_arc(c + Vector2(r * 0.55, r * 0.55), r * (0.18 + 0.14 * i), -0.2, PI * 0.7, 12,
					Color(1, 1, 1, 0.85), r * 0.05, true)

	func _draw() -> void:
		var rect := Rect2(Vector2.ZERO, size)
		HubDraw.fill(self, rect.grow(4.0), 20.0, Color.WHITE)
		HubDraw.fill(self, Rect2(0, size.y - CAPTION_H - 18, size.x, CAPTION_H + 18), 16, Color("42dfff"), Color("208ac4"))
		HubDraw.text(self, Vector2(size.x * 0.5, size.y - CAPTION_H * 0.5), "DRAG TO MOVE" if move else "TAP TO DROP", HubDraw.ROW_FONT, Color.WHITE, HubDraw.MARINE, 4)


## The big orange TRY CONTROLS button with its play triangle.
class TryButton extends BaseButton:
	func _init() -> void:
		focus_mode = Control.FOCUS_NONE
		mouse_filter = Control.MOUSE_FILTER_STOP
		button_down.connect(queue_redraw)
		button_up.connect(queue_redraw)
		HubWidgets.UiKit.menu_sounds(self)

	func _draw() -> void:
		var down := get_draw_mode() in [DRAW_PRESSED, DRAW_HOVER_PRESSED]
		var rect := Rect2(Vector2(0, 4 if down else 0), size)
		HubDraw.orange_pill(self, rect.grow(-8), size.y * 0.5 - 8, true)
		var c := rect.position + Vector2(size.y * 0.9, size.y * 0.5)
		var t := size.y * 0.18
		var tri := PackedVector2Array([c + Vector2(-t * 0.8, -t), c + Vector2(t, 0), c + Vector2(-t * 0.8, t)])
		var edge := PackedVector2Array(tri)
		edge.append(tri[0])
		draw_polyline(edge, HubDraw.INK, t * 0.22, true)
		draw_colored_polygon(tri, Color.WHITE)
		HubDraw.text(self, rect.position + Vector2(size.x * 0.5 + size.y * 0.35, size.y * 0.5), "TRY CONTROLS", HubDraw.ROW_FONT, Color.WHITE, HubDraw.TYPE_ORANGE, 4)
