extends Node2D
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
const KNOB := Color(1, 1, 1, 0.55)

var touch: RefCounted
var _game: Node
var stick_center := Vector2.ZERO
var stick_radius := 0.0
var knob_radius := 0.0
var bomb_center := Vector2.ZERO
var bomb_radius := 0.0
var _screen: Node2D
var _bomb_art: Image
## The actors pack could not give the bomb (missing or corrupt pack): stop asking.
var _bomb_missing := false
## The bomb on the button: premultiplied, as the screens draw the pack's art.
var _icon := Sprite2D.new()
## What was drawn last: [knob offset, stick held, bomb held].
var _drawn := []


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


func _enter_tree() -> void:
	layout()


func _exit_tree() -> void:
	_clear()


func _paused(is_paused: bool) -> void:
	if not is_inside_tree(): return
	if is_paused: _clear()
	else: layout()


## No touch areas: the stick and button take no touch. Only the areas this control set: a
## gameplay screen replacing this one (a retry) may already have set its own.
func _clear() -> void:
	if int(touch.get_meta("controls", 0)) != get_instance_id(): return
	touch.configure(Vector2.ZERO, 0.0, Rect2(), Rect2())
	touch.remove_meta("controls")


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
	stick_radius = STICK_R * h
	knob_radius = KNOB_R * h
	bomb_radius = BOMB_R * h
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
	touch.configure(stick_center, stick_radius, stick_area, bomb_area)
	touch.set_meta("controls", get_instance_id())
	_icon.texture = _icon_texture()
	_icon.position = (bomb_center - Vector2(0, bomb_radius * 0.05)).round()
	_drawn = []
	queue_redraw()


func _process(_delta: float) -> void:
	if _bomb_art == null and not _bomb_missing: _take_bomb()
	var now := [touch.knob_offset(), touch.stick_held(), touch.bomb_held()]
	if now != _drawn: queue_redraw()


func _draw() -> void:
	_drawn = [touch.knob_offset(), touch.stick_held(), touch.bomb_held()]
	if stick_radius <= 0.0: return
	var stick_held: bool = _drawn[1]
	var bomb_held: bool = _drawn[2]
	var ring_w := maxf(2.0, stick_radius * 0.03)
	draw_circle(stick_center, stick_radius, GLASS_HELD if stick_held else GLASS, true, -1.0, true)
	draw_circle(stick_center, stick_radius - ring_w * 0.5, RING_HELD if stick_held else RING, false, ring_w, true)
	var knob_at: Vector2 = stick_center + (_drawn[0] as Vector2).limit_length(stick_radius - knob_radius)
	draw_circle(knob_at, knob_radius, KNOB if not stick_held else RING_HELD, true, -1.0, true)
	draw_circle(knob_at, knob_radius - 1.0, RING_HELD, false, 2.0, true)
	var bomb_w := maxf(2.0, bomb_radius * 0.05)
	draw_circle(bomb_center, bomb_radius, GLASS_HELD if bomb_held else GLASS, true, -1.0, true)
	draw_circle(bomb_center, bomb_radius - bomb_w * 0.5, RING_HELD if bomb_held else RING, false, bomb_w, true)
	var a := 1.0 if bomb_held else 0.9
	_icon.modulate = Color(a, a, a, a)


## The bomb resampled to its drawn height (1.25 × the button's radius), once per layout.
func _icon_texture() -> ImageTexture:
	if _bomb_art == null: return null
	var h := maxi(1, roundi(bomb_radius * 1.25))
	var w := maxi(1, roundi(float(_bomb_art.get_width()) * h / _bomb_art.get_height()))
	var image := _bomb_art.duplicate() as Image
	image.resize(w, h, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(image)


## `bomb0`'s first frame from the actors pack, once the screens' background parse has it
## (never parsed here: the pack is 78 MB). Its one small image is decoded then.
func _take_bomb() -> void:
	var actors: Dictionary = SwfScreen.actor_art()
	if actors.is_empty():
		_bomb_missing = SwfScreen.actor_art_failed()
		return
	var first: Dictionary = actors.get("played", {}).get("bomb0", {}).get("0", {})
	var path := ProjectSettings.globalize_path(SwfScreen.ACTORS_PACK.get_base_dir().get_base_dir().path_join(String(first.get("file", ""))))
	var image := Image.load_from_file(path) if first.has("file") and FileAccess.file_exists(path) else null
	if image == null:
		_bomb_missing = true
		return
	image.convert(Image.FORMAT_RGBA8)
	# Premultiplied before resampling, so transparent black does not bleed into the edge.
	image.premultiply_alpha()
	_bomb_art = image
	_icon.texture = _icon_texture()
