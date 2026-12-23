extends Control
const Direct = preload("res://scripts/ui/direct_atlas.gd")
const WebPacks = preload("res://scripts/web_packs.gd")
## The Controls tab's TRY IT HERE box (checkpoint 6, C6-S2, #95; owner's decision 2026-12-16:
## preview only). A window onto the real Candy Factory map: its recorded arcade round's top
## rows (`board.rounds["candy_factory/arcade"]`), every wall, prop and box where the original
## puts them, drawn from the set's own art (the local pack). The player's robot, in their look,
## starts on the player's start cell and walks by the game's own movement rules
## (BombSimulation with movement only); the stick and the bomb button are the gameplay screen's
## own (TouchControls), at the sizes and opacity the tab sets. The button lights up when
## pressed but places nothing: no bomb, no blast. Nothing here touches a round or the save.

const SwfScreen = preload("res://scripts/ui/swf_screen.gd")
const TouchControls = preload("res://scripts/ui/touch_controls.gd")
const TouchInput = preload("res://scripts/touch_input.gd")
const Simulation = preload("res://scripts/simulation/bomb_simulation.gd")
const Scheduler = preload("res://scripts/simulation/tick_scheduler.gd")
const GameActors = preload("res://scripts/ui/game_actors.gd")
const HubDraw = preload("res://scripts/ui/hub_draw.gd")

const SET := "candy_factory"
const ROUND := "candy_factory/arcade"
const SET_PACK := "res://original/screens/game/sets/candy_factory/manifest.json"
const GAME_PACK := "res://original/screens/game/"
## The window: the map's top rows, all its columns. Row ROWS is solid in the simulation, so
## the robot never walks out of the picture.
const COLS := 17
const ROWS := 6
## The whole recorded map: a card can show any window of it.
const MAP_SIZE := Vector2i(17, 15)
## One cell in stage units (`board.grid` × the container's scale): 30 × 1.0667.
const CELL := 32.0
## Pixels per stage unit in the pack's images.
const PACK_SCALE := 3.0
const START := Vector2i(1, 1)
## The controls' sizes relative to the box's height: the gameplay screen's shares of the safe
## height (TouchControls) times this, so they read at the box's size as in the mockup.
const CONTROL_ZOOM := 1.6
const MAX_STEPS := 8

static var _data: Dictionary = {}

var robot := 0
var body := 0
var hat := 0
## The map cells shown (col, row, cols, rows), and whether the robot, the controls and touch
## are there (the Guide's cards show the map alone, with their own picture over it).
var window := Rect2i(0, 0, COLS, ROWS)
var live := true
## Over the map, under the frame (a Guide card's stick or button).
var overlay: Node2D
var touch := TouchInput.new()
var _drawn_direction := Vector2.ZERO
var sim: Simulation
var actor: Dictionary = {}
## Robot clip and frame being shown, and the eyes' loop age.
var clip_class := ""
var frame := 1
var loop_age := 0
var stick_center := Vector2.ZERO
var stick_radius := 0.0
var knob_radius := 0.0
var bomb_center := Vector2.ZERO
var bomb_radius := 0.0
var _pending := 0.0
var _textures := {}
var _art: Node2D
var _controls: Node2D
var _icon := Sprite2D.new()
var _frame_layer: Control


func _init(robot_index := 0, robot_body := 0, robot_hat := 0, shown := Rect2i(0, 0, COLS, ROWS), with_robot := true) -> void:
	name = "ControlsPreview" if with_robot else "MapWindow"
	robot = robot_index
	body = robot_body
	hat = robot_hat
	window = shown
	live = with_robot
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP if live else Control.MOUSE_FILTER_IGNORE
	_art = Node2D.new()
	_art.name = "Art"
	var premult := CanvasItemMaterial.new()
	premult.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	_art.material = premult
	_art.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	_art.draw.connect(_draw_art)
	add_child(_art)
	_controls = Node2D.new()
	_controls.name = "Controls"
	_controls.draw.connect(_draw_controls)
	add_child(_controls)
	_icon.name = "BombIcon"
	_icon.material = premult
	add_child(_icon)
	overlay = Node2D.new()
	overlay.name = "Overlay"
	add_child(overlay)
	_frame_layer = Control.new()
	_frame_layer.name = "Frame"
	_frame_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_frame_layer.draw.connect(_draw_frame)
	add_child(_frame_layer)
	touch.bomb_sink = func(_event: StringName) -> void: _controls.queue_redraw()
	resized.connect(_layout)
	reset()


func _enter_tree() -> void:
	var lease: Direct = Direct.of(self)
	if lease != null: lease.watch(_released)
	if live and bomb_radius > 0: _set_icon()
	_art.queue_redraw()


func _exit_tree() -> void:
	TouchControls.clear_bomb(_icon)


func _released(_lease: Direct) -> void:
	if Direct.of(self) != null: return
	TouchControls.clear_bomb(_icon)
	_art.queue_redraw()


func _supported() -> bool:
	return not live or (body == 0 and hat == 0 and robot in [0, 1, 3, 6])


func _set_icon() -> void:
	var height := roundi(bomb_radius * 1.25)
	if not _supported():
		TouchControls.clear_bomb(_icon)
		_icon.texture = TouchControls.bomb_texture(height)
	else:
		TouchControls.set_bomb(self, _icon, height)


## The robot back on its start cell, standing, facing down.
func reset() -> void:
	var data := _load()
	var board := {}
	for y in ROWS + 1:
		for x in COLS:
			board[Vector2i(x, y)] = &"solid" if y == ROWS else &"floor"
	for box: Dictionary in data.get("boxes", []):
		var cell := Vector2i(int(box.cell[0]), int(box.cell[1]))
		if cell.y >= ROWS or cell.x >= COLS or not box.get("shown", false): continue
		board[cell] = &"soft" if box.get("exist", false) else &"solid"
	sim = Simulation.new([&"human"], {&"human": {"cell": START}}, board, {"movement": true})
	actor = sim.snapshot().actors[&"human"]
	touch.reset()
	clip_class = "_r%d_Down" % robot
	frame = 1
	_pending = 0.0
	_art.queue_redraw()


## Board and art data, read once: the recorded round's boxes, the set's tiles and floor.
static func _load() -> Dictionary:
	if not _data.is_empty(): return _data
	var game = SwfScreen.layout_of(&"game")
	var round: Dictionary = game.get("board", {}).get("rounds", {}).get(ROUND, {}) if game is Dictionary else {}
	var pack = JSON.parse_string(FileAccess.get_file_as_string(SET_PACK)) if FileAccess.file_exists(SET_PACK) else null
	_data = {"boxes": round.get("boxes", []), "tiles": pack.get("tiles", {}) if pack is Dictionary else {},
		"floor": (pack.get("pieces", {}).values()[0] if pack is Dictionary and not pack.get("pieces", {}).is_empty() else {})}
	return _data


## Stage units → this box's units: the window's width fills the box, centred in its height.
## (The live preview's window is the map's top rows; a card's window is any part of the map.)
func board_scale() -> float:
	return maxf(size.x / (window.size.x * CELL), size.y / (window.size.y * CELL))


## Where the map's cell (0, 0) lands: the window centred in the box.
func board_origin() -> Vector2:
	var k := board_scale()
	var shown := Vector2(window.size) * CELL * k
	return (size - shown) * 0.5 - Vector2(window.position) * CELL * k


func _layout() -> void:
	if not live:
		_art.queue_redraw()
		_frame_layer.queue_redraw()
		return
	var h := size.y
	var gap := TouchControls.MARGIN * h
	stick_radius = TouchControls.STICK_R * h * CONTROL_ZOOM * TouchControls.stick_scale
	knob_radius = TouchControls.KNOB_R * h * CONTROL_ZOOM * TouchControls.stick_scale
	bomb_radius = TouchControls.BOMB_R * h * CONTROL_ZOOM * TouchControls.bomb_scale
	stick_center = Vector2(gap + stick_radius, h - gap - stick_radius)
	bomb_center = Vector2(size.x - gap * 1.5 - bomb_radius, h - gap * 1.4 - bomb_radius)
	var half := Vector2.ONE * stick_radius * TouchControls.STICK_REACH
	var reach := Vector2.ONE * bomb_radius * TouchControls.BOMB_REACH
	var box := Rect2(Vector2.ZERO, size)
	touch.configure(stick_center, stick_radius, Rect2(stick_center - half, half * 2.0).intersection(box),
		Rect2(bomb_center - reach, reach * 2.0).intersection(box))
	if is_inside_tree() or not Direct.pending_guides: _set_icon()
	_icon.position = (bomb_center - Vector2(0, bomb_radius * 0.05)).round()
	_art.queue_redraw()
	_controls.queue_redraw()


## The settings changed (TouchControls' statics): lay the controls out again.
func refresh() -> void:
	_layout()


func _gui_input(event: InputEvent) -> void:
	if not live: return
	# One finger is one press: skip the copy Godot's touch/mouse emulation makes of it.
	if event.device == InputEvent.DEVICE_ID_EMULATION: return
	# A mouse is one finger (index 0), as on the playground's phone shapes.
	var as_touch: InputEvent = event
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		as_touch = InputEventScreenTouch.new()
		as_touch.index = 0
		as_touch.position = event.position
		as_touch.pressed = event.pressed
	elif event is InputEventMouseMotion and (event.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0:
		as_touch = InputEventScreenDrag.new()
		as_touch.index = 0
		as_touch.position = event.position
		as_touch.relative = event.relative
	if touch.handle(as_touch):
		accept_event()
		_controls.queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		touch.reset()
		_drawn_direction = Vector2.ZERO
		_controls.queue_redraw()


func _process(delta: float) -> void:
	if not live or not is_visible_in_tree(): return
	if _icon.texture == null and bomb_radius > 0.0 and TouchControls.bomb_available(self):
		_set_icon()
	_pending = minf(_pending + delta * Scheduler.TICKS_PER_SECOND, MAX_STEPS)
	var steps := int(_pending)
	if steps == 0: return
	_pending -= steps
	for i in steps: step()
	_icon.modulate = Color(1, 1, 1, 1) * (TouchControls.opacity * (1.0 if touch.bomb_held() else 0.9))


## One game tick: the robot moves by the stick's direction; its walk plays while it moves.
func step() -> void:
	var before: Vector2 = actor.get("position", Vector2(START))
	# The stick as it is now: a reconfigure (a settings change) resets it, and a direction
	# cached from an earlier drag would keep walking (review of 881f49b..19cbe56, #95).
	var snapshot := sim.advance([{"actor_id": &"human", "direction": touch.direction(), "bomb_events": []}])
	actor = snapshot.actors[&"human"]
	var moved: bool = (actor.position as Vector2) != before
	var facing: Vector2 = actor.get("facing", Vector2.DOWN)
	var side := "Down"
	if absf(facing.x) > absf(facing.y): side = "Right" if facing.x > 0.0 else "Left"
	elif facing.y < 0.0: side = "Up"
	var cls := "_r%d_%s" % [robot, side]
	if cls != clip_class:
		clip_class = cls
		frame = 1
	elif moved:
		var clip: Dictionary = _robot_clip()
		frame = int(clip.get("next", {}).get(str(frame), 1)) if not clip.is_empty() else 1
	else:
		frame = 1
	loop_age += 1
	_art.queue_redraw()


func _robot_clip() -> Dictionary:
	return SwfScreen.actor_art().get("robots", {}).get(clip_class, {})


## The floor, then each row's walls, props and boxes with the robot in its own row, as the
## board's row layers stack them (boxes, then the player's robot).
func _draw_art() -> void:
	_draw_stack(Direct.of(self))


func _draw_stack(lease: Direct) -> void:
	var data := _load()
	var k := board_scale()
	var origin := board_origin()
	var floor_art: Dictionary = data.floor
	var draws := []
	if lease != null and not _supported():
		lease.miss(clip_class)
		lease = null
	var floor_tex := _image(floor_art, lease, "settings:preview")
	if floor_tex != null:
		# The floor image starts at cell (0, 0); the window's part of it, a cell past each side.
		var first := Vector2((window.position - Vector2i.ONE).max(Vector2i.ZERO))
		var last := Vector2((window.end + Vector2i.ONE).min(MAP_SIZE))
		var src := Rect2(first * CELL * PACK_SCALE, (last - first) * CELL * PACK_SCALE)
		src = src.intersection(Rect2(Vector2.ZERO, Vector2(floor_tex.get_size())))
		var dst := Rect2(origin + src.position / PACK_SCALE * k, src.size / PACK_SCALE * k)
		if lease == null: _art.draw_texture_rect_region(floor_tex, dst, src)
		else: draws.append([floor_tex, dst, src])
	var by_row := {}
	# A cell past the window's bottom too: its tall pieces reach up into the window.
	var rows := Vector2i(maxi(0, window.position.y - 1), mini(MAP_SIZE.y, window.end.y + 1))
	for box: Dictionary in data.boxes:
		var cell := Vector2i(int(box.cell[0]), int(box.cell[1]))
		if not box.get("shown", false) or cell.y < rows.x or cell.y >= rows.y: continue
		if cell.x < window.position.x - 1 or cell.x > window.end.x: continue
		by_row.get_or_add(cell.y, []).append(box)
	var robot_row := floori((actor.get("position", Vector2(START)) as Vector2).y + 0.5) if live else -1
	for y in range(rows.x, rows.y):
		for box: Dictionary in by_row.get(y, []):
			var tile: Dictionary = data.tiles.get("%d|%d" % [int(box.frame), int(box.exist)], {})
			_draw_piece(draws, lease, tile, origin + Vector2(int(box.cell[0]), y) * CELL * k, k)
		if y == robot_row: _draw_robot(draws, lease, origin, k)
	# Resolve the whole row stack before issuing the first draw. On a miss,
	# repeat the same selections on source, including the eyes and crop.
	if lease != null and (floor_tex == null or draws.any(func(d): return d[0] == null)):
		_draw_stack(null)
		return
	_art.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if lease != null else CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	for draw in draws:
		if draw.size() == 3: _art.draw_texture_rect_region(draw[0], draw[1], draw[2])
		else: _art.draw_texture_rect(draw[0], draw[1], false)


func _image(art: Dictionary, lease: Direct, group: String, clip := "", number := "") -> Texture2D:
	if lease == null: return _texture(String(art.get("file", "")))
	return lease.lookup(self, group, "game/" if group == "settings:preview" else "", art, clip, number)


## A pack image placed as on the board: its stage bounds relative to the cell it was
## rendered on (`at`), from this cell's corner.
func _draw_piece(draws: Array, lease: Direct, art: Dictionary, cell_corner: Vector2, k: float,
		from := Vector2.INF, group := "settings:preview", clip := "", number := "") -> void:
	var tex := _image(art, lease, group, clip, number)
	if tex == null:
		if lease != null: draws.append([null])
		return
	var rb: Array = art.render_bounds
	var at: Array = art.get("at", [1, 0, 0, 1, 0, 0])
	var anchor := Vector2(float(at[4]), float(at[5])) if from == Vector2.INF else from
	var offset := Vector2(float(rb[0]), float(rb[1])) - anchor
	var dst := Rect2(cell_corner + offset * k, Vector2(float(rb[2]) - float(rb[0]), float(rb[3]) - float(rb[1])) * k)
	if lease == null: _art.draw_texture_rect(tex, dst, false)
	else: draws.append([tex, dst])


## The robot clip's frame in the player's look, and its eye loops, where the game places them
## (scripts/ui/game_actors.gd `_robot_art`, `_show_loops`): relative to the actors pack's host
## matrix, from the robot's position.
func _draw_robot(draws: Array, lease: Direct, origin: Vector2, k: float) -> void:
	var actors := SwfScreen.actor_art()
	if actors.is_empty(): return
	var clip := _robot_clip()
	if clip.is_empty(): return
	var key := GameActors.resolve_look_key(clip, body if clip.get("body", false) else -1, hat if clip.get("hat", false) else -1)
	var art: Dictionary = clip.get("looks", {}).get(key, {}).get(str(frame), {})
	if art.is_empty(): return
	var host: Array = actors.get("at", [1, 0, 0, 1, 0, 0])
	var host_o := Vector2(float(host[4]), float(host[5]))
	var corner := origin + (actor.get("position", Vector2(START)) as Vector2) * CELL * k
	_draw_piece(draws, lease, art, corner, k, host_o, "r%d" % robot, clip_class, str(frame))
	for loop: Dictionary in art.get("loops", []):
		var frames: Dictionary = actors.get("loop_art", {}).get(String(loop.art), {})
		if frames.is_empty(): continue
		var number := str(maxi(0, loop_age - 1) % frames.size() + 1)
		var lf: Dictionary = frames.get(number, {})
		if lf.is_empty(): continue
		var lat: Array = lf.at
		# The loop's frame was rendered where its first instance sits; this one sits at loop.at.
		var shift := Vector2(float(loop.at[4]) - float(lat[4]), float(loop.at[5]) - float(lat[5]))
		_draw_piece(draws, lease, lf, corner + shift * k, k, host_o, "shared", "loop_art:" + String(loop.art), number)


func _draw_controls() -> void:
	if not live or stick_radius <= 0.0: return
	_drawn_direction = touch.direction()
	TouchControls.draw_stick(_controls, stick_center, stick_radius, knob_radius, touch.knob_offset(), touch.stick_held(),
		TouchControls.opacity, _drawn_direction)
	TouchControls.draw_bomb_disc(_controls, bomb_center, bomb_radius, touch.bomb_held(), TouchControls.opacity)


## A thin white keyline like the level cards. Keep the caption legible on moving tiles.
func _draw_frame() -> void:
	var rect := Rect2(Vector2.ZERO, size)
	_frame_layer.draw_rect(rect.grow(-3), Color.WHITE, false, 6.0, true)
	if live:
		var caption := "TRY IT HERE"
		var w := HubDraw.text_width(caption, 38) + 44
		var tag := Rect2((size.x - w) * 0.5, -14, w, 74)
		HubDraw.fill(_frame_layer, tag.grow(4), 24, Color.WHITE)
		HubDraw.fill(_frame_layer, tag, 20, Color("00cce8"), HubDraw.MARINE)
		HubDraw.text(_frame_layer, Vector2(size.x * 0.5, 30), caption, 38, Color.WHITE, HubDraw.MARINE, 4)


func _texture(file: String) -> Texture2D:
	if file == "": return null
	if _textures.has(file): return _textures[file]
	var path := WebPacks.path(GAME_PACK + file)
	var image := WebPacks.image(path) if FileAccess.file_exists(path) else null
	var tex: Texture2D = null
	if image != null:
		image.convert(Image.FORMAT_RGBA8)
		image.premultiply_alpha()
		image.generate_mipmaps()
		tex = ImageTexture.create_from_image(image)
	if tex != null or not WebPacks.enabled(): _textures[file] = tex
	return tex
