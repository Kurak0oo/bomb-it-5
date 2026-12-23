extends Node2D
const Direct = preload("res://scripts/ui/direct_atlas.gd")
const WebPacks = preload("res://scripts/web_packs.gd")
## The fixed stick and the bomb button drawn over the gameplay screen in the phone layout
## (checkpoint 6, C6-T2, #95; owner's pick 2026-12-16: option A of
## .scratch/c6/design/C6-T2-options.png). Not in the original, which is played by keyboard.
##
## Dark see-through discs with white rings: the stick in the safe area's bottom-left corner,
## its knob following the finger within the ring (scripts/touch_input.gd `knob_offset`); the
## bomb button in the bottom-right corner, showing the board's own bomb (`bomb0`'s first frame
## from the actors pack, taken from the screens' shared background parse once it lands:
## `SwfScreen.actor_art`; the button shows without it until then). Both brighten while a finger holds them. It also tells the touch
## input where they are (`configure`), after every fit of the gameplay screen, so the drawn
## controls and the touch areas never part. It draws in window pixels and takes no mouse.
## While the pause screen covers it, and once the gameplay screen goes, the touch areas are
## cleared, so a touch there reaches the screen on top instead.

const SafeArea = preload("res://scripts/ui/safe_area.gd")
const SwfScreen = preload("res://scripts/ui/swf_screen.gd")

## Sizes as shares of the safe area's height (the mockup's, at 720 px).
const STICK_R := 0.135
const KNOB_R := 0.055
const BOMB_R := 0.10
const MARGIN := 0.055
## Touch areas around the drawn controls: the stick grabs a generous square, so a thumb that
## lands a little outside the ring still takes it; the button a little past its disc.
const STICK_REACH := 1.6
const BOMB_REACH := 1.35

const RING := Color(1, 1, 1, 0.59)
const RING_HELD := Color(1, 1, 1, 0.85)
const GLASS := Color(0, 0, 0, 0.31)
const GLASS_HELD := Color(0, 0, 0, 0.5)
# Cue dimensions are fractions of the corresponding disc radius.
const CUE := Color(0.55, 1.0, 0.94, 0.95)
const REFUSAL := Color(1.0, 0.82, 0.54, 0.96)
const SECTOR_WIDTH := 0.09
const SECTOR_HALF_ANGLE := PI / 8.0
const RESULT_SECONDS := 0.24
const RESULT_WIDTH := 0.065
const RESULT_EXPANSION := 0.35
const BADGE_DISTANCE := 1.31
const BADGE_RADIUS := 0.26
const BADGE_FILL := Color(0, 0, 0, 0.60)
const KNOB := Color(1, 1, 1, 0.55)

## The player's choices from the Settings hub's Controls tab (C6-S2; SaveStore `stick_size`,
## `bomb_size`, `control_opacity`): S / M / L scale each control's radius about its corner,
## and the opacity scales every alpha the controls draw. M and 100% are the look the owner
## picked (option A). Set by the app from the save and again whenever the hub changes them.
const SIZE_SCALE := {&"s": 0.8, &"m": 1.0, &"l": 1.2}
static var stick_scale := 1.0
static var bomb_scale := 1.0
static var opacity := 1.0
## `bomb0`'s first frame, premultiplied, shared by every set of controls and the preview.
static var _bomb_image: Image
static var _bomb_image_missing := false


static func apply_settings(stick_size: StringName, bomb_size: StringName, opacity_percent: int) -> void:
	stick_scale = float(SIZE_SCALE.get(stick_size, 1.0))
	bomb_scale = float(SIZE_SCALE.get(bomb_size, 1.0))
	opacity = clampf(opacity_percent / 100.0, 0.0, 1.0)


## The stick: a dark disc, its white ring and the knob `offset` from the centre (clamped to
## the ring), brighter while held; every alpha times `alpha`.
static func draw_stick(ci: CanvasItem, center: Vector2, radius: float, knob: float, offset: Vector2, held: bool,
		alpha: float, direction := Vector2.ZERO) -> void:
	var ring_w := maxf(2.0, radius * 0.03)
	ci.draw_circle(center, radius, _faded(GLASS_HELD if held else GLASS, alpha), true, -1.0, true)
	ci.draw_circle(center, radius - ring_w * 0.5, _faded(RING_HELD if held else RING, alpha), false, ring_w, true)
	if direction != Vector2.ZERO:
		var angle := direction.angle()
		ci.draw_arc(center, radius, angle - SECTOR_HALF_ANGLE, angle + SECTOR_HALF_ANGLE,
			24, _faded(CUE, alpha), radius * SECTOR_WIDTH, true)
	var knob_at: Vector2 = center + offset.limit_length(radius - knob)
	ci.draw_circle(knob_at, knob, _faded(KNOB if not held else RING_HELD, alpha), true, -1.0, true)
	ci.draw_circle(knob_at, knob - 1.0, _faded(RING_HELD, alpha), false, 2.0, true)


## The bomb button's disc and ring; returns the modulate for the bomb drawn on it.
static func draw_bomb_disc(ci: CanvasItem, center: Vector2, radius: float, held: bool, alpha: float) -> Color:
	var bomb_w := maxf(2.0, radius * 0.05)
	ci.draw_circle(center, radius, _faded(GLASS_HELD if held else GLASS, alpha), true, -1.0, true)
	ci.draw_circle(center, radius - bomb_w * 0.5, _faded(RING_HELD if held else RING, alpha), false, bomb_w, true)
	var a := (1.0 if held else 0.9) * alpha
	return Color(a, a, a, a)  # premultiplied


static func _faded(colour: Color, alpha: float) -> Color:
	return Color(colour, colour.a * alpha)


## The bomb resampled to `height` pixels (premultiplied), or null until the actors pack's
## background parse has it (never parsed here: the pack is 78 MB).
static func bomb_texture(height: int) -> ImageTexture:
	var image := bomb_image()
	if image == null: return null
	var h := maxi(1, height)
	var w := maxi(1, roundi(float(image.get_width()) * h / image.get_height()))
	var copy := image.duplicate() as Image
	copy.resize(w, h, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(copy)


static func bomb_image() -> Image:
	if _bomb_image != null or _bomb_image_missing: return _bomb_image
	var actors: Dictionary = SwfScreen.actor_art()
	if actors.is_empty():
		_bomb_image_missing = SwfScreen.actor_art_failed()
		return null
	var first: Dictionary = actors.get("played", {}).get("bomb0", {}).get("0", {})
	var path := WebPacks.path(SwfScreen.ACTORS_PACK.get_base_dir().get_base_dir().path_join(String(first.get("file", ""))))
	var image := WebPacks.image(path) if first.has("file") and FileAccess.file_exists(path) else null
	if image == null:
		_bomb_image_missing = not WebPacks.enabled()
		return null
	image.convert(Image.FORMAT_RGBA8)
	# Premultiplied before resampling, so transparent black does not bleed into the edge.
	image.premultiply_alpha()
	_bomb_image = image
	return image

## Keep the same rounded destination as bomb_texture, even on a non-integer
## tier. The icon is independent of the pack-wide source image cache.
static func set_bomb(view: Node, icon: Sprite2D, height: int) -> void:
	var lease: Direct = Direct.of(view)
	if lease != null:
		var actors := SwfScreen.actor_art()
		if actors.is_empty() and not SwfScreen.actor_art_failed():
			clear_bomb(icon)
			return
		var first: Dictionary = actors.get("played", {}).get("bomb0", {}).get("0", {})
		var image := lease.lookup(view, "shared", "", first, "played:bomb0", "0")
		if image != null:
			var h := maxi(1, height)
			var w := maxi(1, roundi(image.extent.x * h / image.extent.y))
			icon.scale = Vector2(w, h) / image.extent
			icon.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
			icon.texture = image
			return
	clear_bomb(icon)
	icon.texture = bomb_texture(height)


static func bomb_available(view: Node) -> bool:
	if Direct.of(view) != null: return not SwfScreen.actor_art().is_empty()
	return bomb_image() != null


static func clear_bomb(icon: Sprite2D) -> void:
	if icon.texture is Direct.SheetImage:
		icon.texture = null
		icon.scale = Vector2.ONE
		icon.texture_filter = CanvasItem.TEXTURE_FILTER_PARENT_NODE


var touch: RefCounted
var _game: Node
var stick_center := Vector2.ZERO
var stick_radius := 0.0
var knob_radius := 0.0
var bomb_center := Vector2.ZERO
var bomb_radius := 0.0
var _screen: Node2D
## The bomb on the button: premultiplied, as the screens draw the pack's art.
var _icon := Sprite2D.new()
var _results: Array[StringName] = []
var _elapsed := 0.0
## What was drawn last: [knob offset, stick held, bomb held].
var _drawn := []
var _drawn_direction := Vector2.ZERO


func _init(screen: Node2D, game: Node) -> void:
	name = "TouchControls"
	_screen = screen
	_game = game
	touch = game.touch
	_icon.name = "BombIcon"
	_icon.centered = true
	var material := CanvasItemMaterial.new()
	material.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	_icon.material = material
	add_child(_icon)
	screen.fitted.connect(layout)
	game.pause_changed.connect(_paused)
	game.touch_bomb_result.connect(_show_result)


func _enter_tree() -> void:
	var lease: Direct = Direct.of(self)
	if lease != null: lease.watch(_released)
	layout()


func _released(_lease: Direct) -> void:
	if Direct.of(self) != null: return
	clear_bomb(_icon)
	if is_visible_in_tree() and is_instance_valid(_game) and not _game.paused and is_instance_valid(_screen):
		set_bomb(self, _icon, roundi(bomb_radius * 1.25))


func _exit_tree() -> void:
	clear_bomb(_icon)
	_clear()


func _paused(is_paused: bool) -> void:
	if not is_inside_tree(): return
	if is_paused: _clear()
	else: layout()


## No touch areas: the stick and button take no touch. Only the areas this control set: a
## gameplay screen replacing this one (a retry) may already have set its own.
func _clear() -> void:
	_results.clear()
	_elapsed = 0.0
	queue_redraw()
	if int(touch.get_meta("controls", 0)) != get_instance_id(): return
	touch.configure(Vector2.ZERO, 0.0, Rect2(), Rect2())
	touch.remove_meta("controls")


## The board's cells in window pixels: the screen's focus (the board, C6-V1) as it is drawn.
func board_rect() -> Rect2:
	var focus: Rect2 = _screen.focus
	var k: float = _screen.scale.x
	return Rect2(_screen.position + focus.position * k, focus.size * k)


## Place both controls in the safe area's bottom corners and configure the touch areas.
func layout() -> void:
	if not is_inside_tree(): return
	if is_instance_valid(_game) and _game.paused:
		_clear()
		return
	var size := get_viewport_rect().size
	var m := SafeArea.margins(get_viewport())
	var safe := Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))
	var h := safe.size.y
	var gap := MARGIN * h
	stick_radius = STICK_R * h * stick_scale
	knob_radius = KNOB_R * h * stick_scale
	bomb_radius = BOMB_R * h * bomb_scale
	stick_center = Vector2(safe.position.x + gap + stick_radius, safe.end.y - gap - stick_radius)
	bomb_center = Vector2(safe.end.x - gap * 1.5 - bomb_radius, safe.end.y - gap * 1.4 - bomb_radius)
	# Below the HUD's bar, inside the safe area, and never reaching across the middle.
	var below := Rect2(safe.position.x, safe.position.y + _screen.top_bar.size.y, safe.size.x,
		safe.size.y - _screen.top_bar.size.y)
	var half := Vector2.ONE * stick_radius * STICK_REACH
	var stick_area := Rect2(stick_center - half, half * 2.0).intersection(below)
	stick_area = stick_area.intersection(Rect2(safe.position, Vector2(safe.size.x * 0.5, safe.size.y)))
	var reach := Vector2.ONE * bomb_radius * BOMB_REACH
	var bomb_area := Rect2(bomb_center - reach, reach * 2.0).intersection(below)
	bomb_area = bomb_area.intersection(Rect2(safe.get_center().x, safe.position.y, safe.size.x * 0.5, safe.size.y))
	# The extra reach round each control stops at the board's edge, so a finger on a cell
	# never starts the stick or a bomb; the drawn control itself stays touchable where it
	# overlaps the board (a narrow window, or the L size). Review of 881f49b..19cbe56, #95.
	var board := board_rect()
	if board.has_area():
		var stick_end := maxf(board.position.x, stick_center.x + stick_radius)
		if stick_area.end.x > stick_end:
			stick_area.size.x = maxf(0.0, stick_end - stick_area.position.x)
		var bomb_start := minf(board.end.x, bomb_center.x - bomb_radius)
		if bomb_area.position.x < bomb_start:
			bomb_area = Rect2(bomb_start, bomb_area.position.y, maxf(0.0, bomb_area.end.x - bomb_start), bomb_area.size.y)
	touch.configure(stick_center, stick_radius, stick_area, bomb_area, board, bomb_center, bomb_radius)
	touch.set_meta("controls", get_instance_id())
	set_bomb(self, _icon, roundi(bomb_radius * 1.25))
	_icon.position = (bomb_center - Vector2(0, bomb_radius * 0.05)).round()
	_drawn = []
	queue_redraw()


func _show_result(result: StringName) -> void:
	if int(touch.get_meta("controls", 0)) == get_instance_id():
		_results.append(result)
		queue_redraw()


func _process(delta: float) -> void:
	# Give even two taps admitted in one tick separate, full responses.
	if not _results.is_empty():
		_elapsed += delta
		if _elapsed >= RESULT_SECONDS:
			_results.pop_front()
			_elapsed = 0.0
		queue_redraw()
	if _icon.texture == null and stick_radius > 0.0 and bomb_available(self):
		set_bomb(self, _icon, roundi(bomb_radius * 1.25))
	var now := [touch.knob_offset(), touch.stick_held(), touch.bomb_held()]
	if now != _drawn or touch.direction() != _drawn_direction: queue_redraw()


func _draw() -> void:
	_drawn = [touch.knob_offset(), touch.stick_held(), touch.bomb_held()]
	_drawn_direction = touch.direction()
	if stick_radius <= 0.0: return
	draw_stick(self, stick_center, stick_radius, knob_radius, _drawn[0], _drawn[1], opacity, _drawn_direction)
	_icon.modulate = draw_bomb_disc(self, bomb_center, bomb_radius, _drawn[2], opacity)
	if not _results.is_empty():
		_draw_result(_results.front(), _elapsed / RESULT_SECONDS)


func _draw_result(result: StringName, progress: float) -> void:
	var alpha := opacity * (1.0 - progress * progress)
	var width := bomb_radius * RESULT_WIDTH
	if result == &"placed":
		var radius := bomb_radius * (1.0 + RESULT_EXPANSION * progress)
		draw_circle(bomb_center, radius, _faded(CUE, alpha), false, width, true)
		return
	# Above the thumb: crossed empty slot, occupied dot, or blocked bar.
	var center := bomb_center + Vector2.UP * bomb_radius * BADGE_DISTANCE
	var radius := bomb_radius * BADGE_RADIUS
	var ink := _faded(REFUSAL, alpha)
	draw_circle(center, radius, _faded(BADGE_FILL, alpha), true, -1.0, true)
	draw_circle(center, radius, ink, false, width, true)
	match result:
		&"spent":
			for diagonal in [Vector2.ONE, Vector2(1, -1)]:
				var arm: Vector2 = diagonal * radius * 0.5
				draw_line(center - arm, center + arm, ink, width, true)
		&"occupied":
			draw_circle(center, radius * 0.48, ink, true, -1.0, true)
		&"blocked":
			var bar := Vector2.RIGHT * radius * 0.65
			draw_line(center - bar, center + bar, ink, width, true)
