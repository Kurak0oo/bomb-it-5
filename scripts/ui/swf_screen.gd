extends Node2D
const WebPacks = preload("res://scripts/web_packs.gd")
## One original screen built from its generated layout (scenes/swf/<screen>.json, from
## tools/convert/layout.py). Every layout node becomes a Node2D whose global transform is
## the node's stage matrix, so the screen sits in original stage units and reaches the
## window through one scale factor (`fit`).
##
## Timeline: the layout carries what the reference player recorded frame by frame from the
## moment the screen opened (record_screen.py timeline). The screen plays it on the
## original's 35 fps clock: node tracks (stage matrix, visibility, clip frame) up to the
## capture frame, then the recorded period in a loop. Sequence pieces switch their art at
## the recorded frames. `open_delay` frames pass before the screen shows, as in the original.
##
## Art comes from the local original pack: original/screens/<screen>/manifest.json, written
## on the machine with the SWF (route A: each piece rendered by the reference player at 3×
## with its masks, filters and blends). Without the pack a piece draws its render bounds as
## an outline, so layout, timing and input still work. Art is resampled once, with
## Lanczos, from 3× to the exact screen scale.
##
## Interactive instances get a hit area over their stage bounds. Buttons show the recorded
## hover and press frames; switches show the frame their owner sets (`set_frame`). The
## comparison loop's node dump reads the `swf_*` metas.

signal action(name: StringName)
signal opened
## After each `fit`: the scale, `view_rect` and, in the phone fit, `top_bar` are current.
signal fitted
## One frame of the screen's timeline has been shown (index `t` since it opened).
signal advanced(t: int)
## For screens driven by a ported controller: over / out / down / up / click on an instance.
signal mouse_event(instance: String, kind: StringName)
## Any mouse press on the stage, after the instances' own handlers (AS3 bubbling to the
## root). `press` counts presses, so a handler can ignore the press that added it.
signal stage_down(press: int)
## A key press, as the AS3 stage's KeyboardEvent sees it: the Flash keyCode.
signal key_down(keycode: int)

const STAGE := Vector2(700, 510)
const PACK := "res://original/screens/%s/manifest.json"
## The game's actors pack: the round's robots, weapons, bombs and board features (78 MB).
## Parsed once, in the background, and shared by every round (`actor_art`).
const ACTORS_PACK := "res://original/screens/game/actors/actors.json"
const FPS := 35.0
const BLEND_SHADER := preload("res://scripts/ui/swf_blend.gdshader")
const GLOW_SHADER := preload("res://scripts/ui/swf_glow.gdshader")
const OFFSET_SHADER := preload("res://scripts/ui/swf_color_add.gdshader")
const GRADIENT_GLOW_SHADER := preload("res://scripts/ui/swf_gradient_glow.gdshader")
const FlashKeys = preload("res://scripts/ui/flash_keys.gd")
const SafeArea = preload("res://scripts/ui/safe_area.gd")
const FONTS := "res://original/fonts/fonts.json"
## The picked robot's head and tip clips rendered by `record_screen.py tips` (generated).
const HEAD_ART := "res://scenes/swf/score_tip_art.json"
## Flash's TextField draws its text 2 units inside its bounds.
const GUTTER := 2.0
## flash.display.BlendMode names (as the reference player dumps them) -> shader modes.
const BLEND_MODES := {"Multiply": 1, "Screen": 2, "Lighten": 3, "Darken": 4, "Difference": 5,
	"Add": 6, "Subtract": 7, "Overlay": 8, "HardLight": 9}

## Set by the comparison loop (tools/compare/godot_capture.gd): advance one SWF frame per
## Godot frame instead of by elapsed time, as the reference player is stepped.
static var frame_locked := false


## The packed (web) build as it is played: art made a little at a time, screens opened early.
static func packed_live() -> bool:
	return not frame_locked and WebPacks.enabled()


const Atlas = preload("res://scripts/ui/swf_atlas.gd")
## Explicit experiment. Absolute HTTP directory plus the binary index SHA-256.
static var atlas_url := ""
var atlas: Atlas
var _atlas_attempted := false
## Set once the fallback art packs are mounted after the sheets failed while loading.
var fallback_ready := true
var _premultiplied: CanvasItemMaterial
## Optional functional probe for the synchronous and web source paths.
static var image_probe: Callable
## Dev tools only (the playground's history turns it on): a sprite shows the one texture made
## for its cached image (`_texture_of`) instead of a new one per placement, so a keyframe that
## holds a sprite's texture holds nothing the cache does not. The game leaves it off: a texture
## per cached image would keep up to ART_BUDGET of textures alive.
static var share_textures := false

## Art resampled to the screen scale, shared by every build of every screen (returning to a
## screen reuses it), filled from background threads (`warm`, `_request`) so the main thread
## never waits on decoding or resampling. Bounded: least recently shown dropped first.
const ART_BUDGET := 256 * 1024 * 1024
## Pinned images are exempt from the shared budget, so their own set is capped at half of it:
## beyond that, pinned art is evicted least recently shown first (the round's normal frames),
## keeping the current robots' four direction clips last.
const PIN_BUDGET := ART_BUDGET / 2
## ART_BUDGET of a packed build.
const WEB_ART_BUDGET := 48 * 1024 * 1024
## How far ahead of its animation a packed build's screen makes its own art, in SWF frames.
## Its whole timeline is many times the budget, and would push out what shows next: so the
## art made and not yet reached also stays within half of it.
const WEB_FILL_AHEAD := 70
## Resample requests `prefetch`/`pin` start per frame (round load), so a round's images do
## not queue all at once.
const PREFETCH_PER_FRAME := 256
## A round's art is handed over before the round (the loading screen calls
## `GameActors.prepare_round`): its key and resampled size are computed this many images per
## frame, and its resamples start as one background batch per `PREFETCH_PER_FRAME`, so the
## frame that builds the round never scans thousands of files or starts thousands of tasks.
const PREFETCH_PREPARE_PER_FRAME := 48
static var _resized := {}
static var _resized_order: Array[String] = []
static var _resized_bytes := 0
static var _queued := {}
## Resample requests that failed (`_make`: the source could not be decoded): `_switch_art`
## keeps the image already up, or shows the art's source resampled to the screen scale,
## instead of hiding the node. Bounded like the resized cache, and cleared per screen when it is torn down (a live
## screen's failures stay). `_failed_owners` records every screen that hit a failure.
const FAILED_LIMIT := 256
static var _failed := {}
static var _failed_owners := {}
static var _failed_order: Array[String] = []
## Source files already warned about: one `push_warning` per failed file for the process.
static var _warned := {}
## Resampled images the current round's prefetch owns (`PIN_PRIORITY_NORMAL` or the
## directions' `PIN_PRIORITY_LAST`): exempt from budget eviction until `unpin` (the round's
## screen is torn down) or the next round's ownership replaces them, bounded by PIN_BUDGET.
const PIN_PRIORITY_NORMAL := 1
const PIN_PRIORITY_LAST := 2
static var _pinned := {}
## The pinned `last` art a round opens on, by key, until it is made: the loading screen stays
## up for it (`opening_progress`). Its size with nothing made yet, and the art not keyed yet.
static var _opening := {}
static var _opening_total := 0
static var _opening_unkeyed := 0
static var _opening_round := 0
static var _pin_owner := 0
## 3× sources kept for hit tests only (`_image`).
static var _sources := {}
static var _cache_lock := Mutex.new()
static var _fonts := {}
# No worker threads in the LAN template. Visible requests have priority over
# speculative work. Drop unstarted work with its screen.
static var _visible_jobs := []
static var _background_jobs := {}
## The live screens' own later art (`_plan_fill`): {owner, px, base, rows, at, next, made, bytes}.
static var _fills: Array[Dictionary] = []
## The images `warm_opening` asked for, by key: they stay cached until the screen that asked
## goes away, and their jobs take every second frame of a screen whose own art never stops.
static var _next_page := {}
static var _next_owner := 0
## The page that comes next, built a little each frame outside the tree until `create` takes
## it, and its id while entries are left.
static var _ahead: Node2D = null
static var _ahead_screen := &""
static var _pump_frame := -1
static var _warm_tasks: Array[int] = []
## The actors pack parsed once (`actor_art`); `_actors_task` is its background parse and
## `_actors_failed` records a missing or corrupt pack once, so it is not parsed again every
## loading frame. `actors_parse_gate`, when set, runs in the parse task before the result is
## stored: `round_start_hitch_check` uses it to hold a cold parse (test only).
static var _actors_art := {}
static var _actors_task := -1
static var _actors_failed := false
static var _actors_lock := Mutex.new()
static var actors_parse_gate: Callable
## A parse that never completes must not hold the loading screen and the round's clock
## forever. After this many seconds of real time (not frames) from the parse's start, the
## gate opens with the missing-art path but the parse keeps running: if it finishes later,
## its art is stored and the running round picks it up. Frame-locked comparison captures
## keep waiting instead, for determinism.
const ACTOR_PARSE_WATCHDOG_SEC := 10.0
## Test override (0: the real watchdog): `round_start_hitch_check` uses a short one.
static var actors_parse_watchdog_sec := 0.0
static var _actors_started_msec := 0
static var _actors_watchdog_passed := false
static var _cancel_warm := false

var live_game := false  # Web gameplay only, never a recorded round or frame-locked comparison.
var screen_name: StringName
var _building := {}  # the pack manifest while entries are left to build
var _built := 0
var _pack_dir := ""  # this screen's pack folder, for `_add_art`
var layout: Dictionary
var by_path: Dictionary = {}
var art_loaded := 0
var open_delay := 0
var frames_since_created := 0
var index := 0
var is_open := false

var _records: Array[Dictionary] = []
var _by_path_rec: Dictionary = {}
var _extra_shown_at: Dictionary = {}
var _t := 0
var _by_name: Dictionary = {}
var _art: Array[Dictionary] = []
var _px := -1.0
var _clock := 0.0
var _timeline: Dictionary = {}
var _hits: Node2D
var press_count := 0
var _created_frame := -1
## Nodes whose wanted art is still being resampled (path -> record).
var _waiting := {}
var _warm_started := false
var _apply_queued := false
# Only a completed pass over a clockless live game can be reused. Some changes
# (row and logical frame) take effect on the next step without a deferred flush.
var _live_static := false
var _live_pending := false
var _applying := false
## Round prefetch jobs waiting for a frame's batch (`prefetch` / `pin`), so a round's 2,000
## images do not queue at once (`_pump_prefetch`).
var _prefetch_queue: Array[Dictionary] = []
var _prefetch_keys := {}
## Test/round gate: while it returns true the timeline does not advance (`hold_advance`).
var advance_gate: Callable
## Phone fit (checkpoint 6, #95): the part of the stage, in stage units, that shows whole
## inside the screen's safe area at the largest scale; the rest of the window shows what lies
## around it, with no letterbox. Empty keeps the original fit: the whole stage, letterboxed.
var focus := Rect2()
## Share of the safe area's height kept free above the focus (the phone HUD's top bar).
var top_share := 0.0
## That bar in window pixels, across the safe area's width, from the last phone `fit`.
var top_bar := Rect2()
## The window's visible area in stage units, from the last `fit`.
var view_rect := Rect2(Vector2.ZERO, STAGE)
var _background: Node2D
var _letterbox: Node2D
## Phone cover (checkpoint 6, C6-M1, #95; owner's pick: option B): the stage fits the safe
## area whole, and its background clips (`background_paths`) are enlarged evenly about the
## stage's centre to cover the whole window; the rest of the screen is clipped to the stage as
## the original's `scrollRect` clips it. Set before the first `fit`; not with `focus`.
var cover := false
## The layer the background clips draw in while `cover` is on (their records keep their paths).
var _cover: Node2D
## The cover's enlargement, from the last `fit` (1 when off).
var cover_scale := 1.0


static func create(screen: StringName, delay := 0) -> Node2D:
	var node: Node2D = _ahead if is_instance_valid(_ahead) and _ahead.screen_name == screen else null
	if node == null:
		node = load("res://scripts/ui/swf_screen.gd").new()
		node._begin_build(screen)
	else:
		_ahead = null
	drop_ahead()
	node.open_delay = delay
	node._finish_build()
	return node


## Free the page being built ahead: another one opens, or the app closes.
static func drop_ahead() -> void:
	if is_instance_valid(_ahead):
		_ahead._hits.free()  # not its child until the page is finished
		_ahead.free()
	_ahead = null
	_ahead_screen = &""


## Build some of the page `warm_opening` was asked for, up to the time `until`. True when
## there is nothing left to build.
static func _build_ahead(until: int) -> bool:
	if _ahead_screen == &"": return true
	if _ahead == null:
		_ahead = load("res://scripts/ui/swf_screen.gd").new()
		_ahead._begin_build(_ahead_screen)
	if not _ahead._build_entries(until): return false
	_ahead_screen = &""
	return true


static func layout_of(screen: StringName) -> Dictionary:
	if WebPacks.layouts.has(screen): return WebPacks.layouts[screen]
	return JSON.parse_string(FileAccess.get_file_as_string("res://scenes/swf/%s.json" % screen))


## Explicit local opt-in, including frame-locked tests. Inject before build.
func test_atlas(url: String, provider: Callable, format: String) -> void:
	if OS.has_feature("web") or not provider.is_valid() or format not in ["rgba", "astc"]: return
	release_atlas()
	atlas = Atlas.new()
	atlas.start(self, url, provider, format)
	if not _records.is_empty():
		for rec in _records:
			rec.erase("still_placed")
			rec.erase("placed")
		_queue_apply()


func release_atlas() -> void:
	if atlas == null: return
	for rec in _records:
		if rec.has("atlas_id"):
			Atlas.clear(rec)
			rec.shown_art = -1
		rec.erase("still_placed")
	atlas.release()
	atlas = null
	_live_static = false


## App._game_screen sets live_game after construction, before deferred fit.
## Recorded rounds never set it. LoadingMapUI already polls prepare_round.
func prepare_atlas(set_id: StringName) -> bool:
	if screen_name != &"game" or set_id != &"cinema":
		release_atlas()
		return true
	if atlas == null and not _atlas_attempted and live_game and not frame_locked and atlas_url != "":
		_atlas_attempted = true
		atlas = Atlas.new()
		atlas.start(self, atlas_url)
	if atlas == null: return true
	atlas.pump()
	if atlas.failure != "":
		# Hold the loading screen until the original art is mounted: never build or
		# show a board with missing pictures, and never hang on a failed sheet.
		if not fallback_ready: return false
		_atlas_attempted = true
		release_atlas()
		_queue_apply()
		return true
	return atlas.ready


## The missing art packs are mounted: forget failed resamples and apply the screen again.
func retry_missing_art() -> void:
	clear_failed(get_instance_id())
	_queue_apply()


func _atlas_id(art: Dictionary) -> String:
	if atlas == null or not atlas.ready or not art.has("source_piece"): return ""
	return atlas.lookup(art.source_piece)


func build(screen: StringName) -> void:
	_begin_build(screen)
	_finish_build()


func _begin_build(screen: StringName) -> void:
	if screen != &"game" or not _records.is_empty(): release_atlas()
	screen_name = screen
	_pack_dir = ""
	name = "Swf_" + String(screen)
	layout = layout_of(screen)
	_timeline = layout.get("timeline") if layout.get("timeline") is Dictionary else {}
	_building = _manifest()
	_built = 0
	var background := Node2D.new()
	background.name = "StageBackground"
	background.set_meta("swf_art", true)
	background.draw.connect(func(): background.draw_rect(view_rect if focus.has_area() or cover else Rect2(Vector2.ZERO, STAGE), _background_colour()))
	add_child(background)
	_background = background
	_hits = Node2D.new()
	_hits.name = "Hits"
	_hits.set_meta("swf_art", true)


## Make the nodes and records of the entries not built yet, up to the time `until` (0: all).
## True once none is left.
func _build_entries(until := 0) -> bool:
	var manifest := _building
	while _built < layout.nodes.size():
		if until > 0 and Time.get_ticks_usec() >= until: return false
		var entry: Dictionary = layout.nodes[_built]
		_built += 1
		var path: String = entry.path
		if by_path.has(path):
			push_error("duplicate layout path %s: re-record the golden with the current reference player" % path)
			continue
		var node := Node2D.new()
		node.name = _node_name(path)
		var parent: Node2D = by_path.get(entry.parent, self)
		parent.add_child(node)
		by_path[path] = node
		var moved: Array = entry.get("moved_by", [0.0, 0.0])
		var rec := {"entry": entry, "node": node, "parent": entry.parent, "path": path,
			"static": _matrix(entry.stage_matrix), "visible": bool(entry.effective_visible),
			"frame": entry.get("frame", 0), "offset": Vector2(moved[0], moved[1]),
			"track_index": PackedInt32Array(), "track": [], "art": [], "override": -1,
			"shown": not entry.get("initially_hidden", false), "hit": null,
			"alpha_at_capture": float(entry.get("alpha", 1.0))}
		if entry.has("track"):
			for change: Array in entry.track:
				rec.track_index.append(int(change[0]))
				rec.track.append(change[1])
		node.set_meta("swf_path", entry.get("golden_path", path))
		node.set_meta("swf_kind", entry.get("kind", ""))
		node.set_meta("swf_alpha", entry.get("alpha", 1.0))
		node.set_meta("swf_baked", entry.role in ["piece", "sequence"])
		if entry.has("covers"): node.set_meta("swf_covers", entry.covers)
		for key in ["frame", "button_state", "text", "clip_depth", "clip_mask", "mask"]:
			if entry.has(key): node.set_meta("swf_" + key, entry[key])
		_records.append(rec)
		_by_path_rec[path] = rec
		_add_piece_art(rec, manifest)
		if entry.has("action") and entry.has("stage_bounds"):
			rec.hit = _hit(rec)
			_hits.add_child(rec.hit)
		# Instances are addressed by name, or by their path relative to the screen root
		# (`robotStage1/robotMc/robot3/bodyMc`, `Art_clothPanel3/icon1`), as the AS3 does
		# with `_mc["robotStage1"]["robotMc"]`.
		if entry.has("name"):
			_by_name.get_or_add(String(entry.name).split("@")[0], rec)
		var relative := _relative(path)
		if not relative.is_empty(): _by_name[relative] = rec
	return true


func _finish_build() -> void:
	_build_entries()
	_building = {}
	_created_frame = Engine.get_process_frames()
	add_child(_hits)
	# `UIManager.init`: `_mainMC.scrollRect = new Rectangle(0, 0, 700, 510)`: nothing shows
	# outside the stage (the menus' balloons and sweets drift off its sides). The letterbox
	# covers the window around the stage, over every piece, without masking the pieces (a
	# mask would cut the blend modes' screen copies).
	var letterbox := Node2D.new()
	letterbox.name = "Letterbox"
	letterbox.set_meta("swf_art", true)
	letterbox.z_as_relative = false
	letterbox.z_index = RenderingServer.CANVAS_ITEM_Z_MAX
	letterbox.draw.connect(func():
		var far := 100000.0
		letterbox.draw_rect(Rect2(-far, -far, 2.0 * far + STAGE.x, far), Color.BLACK)
		letterbox.draw_rect(Rect2(-far, STAGE.y, 2.0 * far + STAGE.x, far), Color.BLACK)
		letterbox.draw_rect(Rect2(-far, 0, far, STAGE.y), Color.BLACK)
		letterbox.draw_rect(Rect2(STAGE.x, 0, far, STAGE.y), Color.BLACK))
	add_child(letterbox)
	_letterbox = letterbox
	_apply(0)
	visible = open_delay <= 0
	is_open = open_delay <= 0
	_hits.visible = is_open


## Scale the stage to fit `size` and centre it: the one scale factor of rule 5.
func fit(size: Vector2) -> void:
	_live_static = false
	if focus.has_area():
		_fit_focus(size)
	else:
		var placed := _page_transform(size, cover, get_viewport() if is_inside_tree() else null)
		scale = placed.get_scale()
		position = placed.origin
	view_rect = Rect2(-position / scale.x, size / scale.x)
	if cover and not focus.has_area(): _fit_cover()
	if is_instance_valid(_letterbox): _letterbox.visible = not focus.has_area() and not is_instance_valid(_cover)
	if is_instance_valid(_background): _background.queue_redraw()
	_px = -1.0
	_refresh_art.call_deferred()
	fitted.emit()


## Where a menu page's stage sits in a window of `size`. With the phone cover the stage fits
## the safe area (clear of a notch and the home indicator), and the background covers the rest
## of the window.
static func _page_transform(size: Vector2, covered: bool, viewport: Viewport) -> Transform2D:
	var area := Rect2(Vector2.ZERO, size)
	if covered:
		var m := SafeArea.margins(viewport)
		area = Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))
	var factor := maxf(0.01, minf(area.size.x / STAGE.x, area.size.y / STAGE.y))
	# Whole pixels, so pieces aligned to the stage origin's pixel grid stay sharp (_pads).
	return Transform2D(0.0, Vector2(factor, factor), 0.0, (area.position + (area.size - STAGE * factor) * 0.5).round())


## Phone fit: one uniform scale that shows `focus` whole inside the safe area (below
## the `top_share` bar), the focus centred on the window where the safe area allows and centred
## vertically in it. Whole pixels, as the original fit.
func _fit_focus(size: Vector2) -> void:
	var m := SafeArea.margins(get_viewport() if is_inside_tree() else null)
	var safe_h: float = size.y - m[1] - m[3]
	var bar: float = roundf(safe_h * clampf(top_share, 0.0, 0.5))
	top_bar = Rect2(m[0], m[1], size.x - m[0] - m[2], bar)
	var safe := Rect2(Vector2(m[0], m[1] + bar), Vector2(size.x - m[0] - m[2], safe_h - bar))
	var k := maxf(0.01, minf(safe.size.x / focus.size.x, safe.size.y / focus.size.y))
	var low := safe.position.x - focus.position.x * k
	var high := safe.end.x - focus.end.x * k
	var x := clampf(size.x * 0.5 - focus.get_center().x * k, minf(low, high), maxf(low, high))
	var y := safe.position.y + (safe.size.y - focus.size.y * k) * 0.5 - focus.position.y * k
	scale = Vector2(k, k)
	position = Vector2(x, y).round()


## The screen's background clips, bottom first: the screen root's children up to the topmost
## one whose image is opaque over the whole stage (the title's sky, `@1147`, which hides the
## menu scene below it); with none, the children from the bottom while each covers the whole
## stage (the menus' `bg`, settings' `@1`). What lies above is the screen's own: the unlock
## tip and settings' clear full-stage shape `@711` cover the stage but are not backgrounds.
func background_paths() -> PackedStringArray:
	if has_meta(&"background_paths"): return get_meta(&"background_paths")
	var root: String = layout.get("screen_root", "")
	var children: Array[Dictionary] = []
	for entry: Dictionary in layout.nodes:
		if entry.get("parent", "") == root: children.append(entry)
	var count := 0
	while count < children.size() and _covers_stage(children[count]): count += 1
	for i in range(children.size() - 1, count - 1, -1):
		if _covers_stage(children[i]) and _opaque_over_stage(children[i].path):
			count = i + 1
			break
	var found := PackedStringArray()
	for i in count: found.append(children[i].path)
	set_meta(&"background_paths", found)
	return found


static func _covers_stage(entry: Dictionary) -> bool:
	var rb: Variant = entry.get("render_bounds")
	return rb is Array and (rb as Array).size() == 4 and float(rb[0]) <= 0.5 and float(rb[1]) <= 0.5 \
		and float(rb[2]) >= STAGE.x - 0.5 and float(rb[3]) >= STAGE.y - 0.5


## Whether a piece's first image is opaque over the whole stage, sampled on a 9×9 grid of
## stage points. False without the art (the cover then keeps to the plain rule). The answer is
## kept per screen and path (a few entries: one per full-stage piece above a background), so a
## screen opened again does not decode its 2100×1530 image again (10–17 ms).
func _opaque_over_stage(path: String) -> bool:
	var key := "%s|%s" % [screen_name, path]
	if _opaque_cache.has(key): return _opaque_cache[key]
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty() or String(rec.entry.get("role", "")) != "piece" or rec.art.is_empty(): return false
	var art: Dictionary = rec.art[0]
	var image := _decode(art.file)
	if image == null: return false
	var opaque := true
	var inverse := (rec.static as Transform2D).affine_inverse()
	for i in 9:
		for j in 9:
			var stage_point := Vector2((i + 0.5) / 9.0 * STAGE.x, (j + 0.5) / 9.0 * STAGE.y)
			var pixel := Vector2i(((inverse * stage_point) - (art.origin as Vector2)) * float(art.scale))
			if pixel.x < 0 or pixel.y < 0 or pixel.x >= image.get_width() or pixel.y >= image.get_height() \
					or image.get_pixelv(pixel).a < 0.99:
				opaque = false
	_opaque_cache[key] = opaque
	return opaque


static var _opaque_cache := {}


## `cover`: move the background clips into their own layer (made once), enlarge it to cover
## `view_rect`, and clip the rest of the screen to the stage. A scissor clip, not a mask, so
## the blends' screen copies still see the whole window (see the letterbox in `build`).
func _fit_cover() -> void:
	if not is_instance_valid(_cover):
		var paths := background_paths()
		if paths.is_empty(): return
		_cover = Node2D.new()
		_cover.name = "Cover"
		_cover.set_meta("swf_art", true)
		add_child(_cover)
		move_child(_cover, _background.get_index() + 1)
		# What draws before the screen root outside it (the loading and pause screens' copies
		# of the gameplay screen's board and HUD, under their opaque background) would draw
		# over the background once it moves down here: it stays hidden, as it showed.
		var path_of_node := {}
		for path: String in by_path: path_of_node[by_path[path]] = path
		var inner: Node = by_path.get(layout.get("screen_root", ""))
		while inner != null and inner.get_parent() != self and inner.get_parent() != null:
			for child in inner.get_parent().get_children():
				if child == inner: break
				if path_of_node.has(child): set_path_shown(path_of_node[child], false)
			inner = inner.get_parent()
		for path in paths:
			var node: Node2D = by_path.get(path)
			if node != null: node.reparent(_cover, false)
		for child in get_children():
			if child is Node2D and not child in [_background, _cover, _hits, _letterbox]:
				var rid: RID = (child as Node2D).get_canvas_item()
				RenderingServer.canvas_item_set_custom_rect(rid, true, (child as Node2D).transform.affine_inverse() * Rect2(Vector2.ZERO, STAGE))
				RenderingServer.canvas_item_set_clip(rid, true)
	# The least enlargement about the stage's centre that reaches every edge of the window.
	cover_scale = _cover_factor(view_rect)
	for path in background_paths():
		for r: Dictionary in subtree_records(path):
			r.px_scale = cover_scale
	_place_cover()


static func _cover_factor(rect: Rect2) -> float:
	var half := STAGE * 0.5
	return maxf(maxf(1.0, maxf((half.x - rect.position.x) / half.x, (rect.end.x - half.x) / half.x)),
		maxf((half.y - rect.position.y) / half.y, (rect.end.y - half.y) / half.y))


## The cover layer's transform: where the background clips' parent (the screen root) sits,
## enlarged by `cover_scale` about the stage's centre, so it stays behind the screen's UI.
func _place_cover() -> void:
	var root: Node2D = by_path.get(layout.get("screen_root", ""))
	var parent := Transform2D.IDENTITY
	var node: Node = root
	while node != null and node != self:
		parent = (node as Node2D).transform * parent
		node = node.get_parent()
	var k := cover_scale
	_cover.transform = Transform2D(0.0, Vector2(k, k), 0.0, STAGE * 0.5 * (1.0 - k)) * parent


## Screen pixels per stage unit for a record's art: the screen's, times the record's own
## enlargement (`px_scale`: the phone cover's background, resampled at the size it shows).
func _px_of(rec: Dictionary) -> float:
	return (_px if _px > 0.0 else pixels_per_unit()) * float(rec.get("px_scale", 1.0))


## Screen pixels per stage unit, through the window's own stretch.
func pixels_per_unit() -> float:
	if not is_inside_tree(): return scale.x
	return (get_viewport().get_final_transform() * get_global_transform_with_canvas()).get_scale().x


func node_for(path: String) -> Node2D:
	return by_path.get(path)


## `gotoAndStop(frame)` on an instance (1-based clip frame).
func set_frame(instance: String, frame: int) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	rec.override = frame
	_queue_apply(rec)


## `play()` on an instance stopped by `set_frame`: the clip runs on as the recording shows
## it (the original played it then too), so its recorded track takes over again.
func play(instance: String) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	rec.override = -1
	_queue_apply()


## `addFrameScript(frame - 1, script)`: `script` runs (deferred, after the frame is drawn
## up) each time the instance, on the display list, comes to `frame` (1-based).
func add_frame_script(instance: String, frame: int, script: Callable) -> void:
	_live_static = false
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	rec.get_or_add("scripts", {})[frame] = script


## `totalFrames` of an instance.
func get_total_frames(instance: String) -> int:
	return int(_by_name.get(instance, {}).get("entry", {}).get("total_frames", 1))


## `currentFrame` of an instance.
func get_frame(instance: String) -> int:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return 0
	if rec.override > 0: return rec.override
	var s = _state(rec, _state_index(rec, index))
	return int(s[7]) if s is Array and s.size() > 7 else int(rec.frame)


## `addChild` / `removeChild` of an instance on its parent, or its `visible`: shown, an
## instance the capture recorded hidden shows too (RESTART after a loss).
func set_shown(instance: String, shown: bool) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	rec.shown = shown
	rec.made_visible = shown
	_queue_apply(rec)


## `visible` of a node addressed by its path (a container the screen's controller hides).
func set_path_shown(path: String, shown: bool) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	rec.shown = shown
	rec.made_visible = shown
	_queue_apply(rec)


func is_shown(instance: String) -> bool:
	return bool(_by_name.get(instance, {}).get("shown", false))


## `mouseEnabled` of an instance.
func set_enabled(instance: String, enabled: bool) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty() or rec.hit == null: return
	rec.hit.mouse_filter = Control.MOUSE_FILTER_STOP if enabled else Control.MOUSE_FILTER_IGNORE


## Move an instance and everything inside it by `delta` stage units (`x`/`y` set by its
## controller: GameInterFace puts each robot's panel at its seat's slot). Its art and live
## text go with it.
func move_instance(instance: String, delta: Vector2) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty() or delta == Vector2.ZERO: return
	var root: String = rec.path
	for r: Dictionary in _records:
		if r.path == root or String(r.path).begins_with(root + "/"):
			r.static = Transform2D(r.static.x, r.static.y, r.static.origin + delta)
	_queue_apply()


## The records of the node at `path` and everything inside it (a phone layout keeps them:
## their paths change when the loading screen renames the HUD).
func subtree_records(path: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for r: Dictionary in _records:
		if r.path == path or String(r.path).begins_with(path + "/"): found.append(r)
	return found


## Place records by `xf` (stage units: a scale and a move) on top of their own placement;
## identity clears it. A button's hit area goes with it.
func set_phone_transform(records: Array[Dictionary], xf: Transform2D) -> void:
	for r: Dictionary in records:
		if xf == Transform2D.IDENTITY: r.erase("phone")
		else: r.phone = xf
		if r.hit != null:
			if not r.has("hit_base"): r.hit_base = Rect2(r.hit.position, r.hit.size)
			var base: Rect2 = r.hit_base
			r.hit.position = xf * base.position
			r.hit.size = base.size * xf.get_scale()
	_queue_apply()


## The stage position of an instance (its matrix's translation).
func instance_position(instance: String) -> Vector2:
	var rec: Dictionary = _by_name.get(instance, {})
	return Vector2.ZERO if rec.is_empty() else (rec.static as Transform2D).origin


## The recorded stage matrix of an instance (a layout clip or a run-time node).
func stage_matrix_of(instance: String) -> Transform2D:
	var rec: Dictionary = _by_name.get(instance, {})
	return Transform2D.IDENTITY if rec.is_empty() else rec.get("static", Transform2D.IDENTITY)


## The node path of an instance, as it is now.
func path_of(instance: String) -> String:
	return String(_by_name.get(instance, {}).get("path", ""))


## The golden's path for an instance (the recorded display-list address compare.py uses).
func golden_path_of(instance: String) -> String:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return ""
	return String(rec.entry.get("golden_path", rec.path))


## Another generated screen's manifest (the pack of `screen`), or {} without the local pack.
static func _manifest_of(screen: StringName) -> Dictionary:
	if WebPacks.manifests.has(screen): return WebPacks.manifests[screen]
	var file := PACK % screen
	if not FileAccess.file_exists(file): return {}
	return JSON.parse_string(FileAccess.get_file_as_string(file))


## Add a recorded subtree of another generated screen under this one. A library clip the
## capture held one instance of (the unlock tip's `robotMc` frames 1..8 and its
## `Art_clothPanel<N>`, of which the unlock-tip capture recorded robot 0 only; ClothesPanel
## makes each robot's panel from the library, `Attach.getSprite("Art_clothPanel" + robotId)`,
## and `UnlockTipScreen.selectRobotBtn` sends `GameModel.P1Robot` through `changeRobot`) can
## then be addressed by its class path for every robot. `map` takes the other screen's stage
## space to this one's: node matrices and bounds are remapped, while the art keeps its
## captured placement relative to its node. The added nodes are static (no recorded tracks);
## callers drive their frames as the AS3 does.
func import_subtree(from: StringName, from_prefix: String, to_prefix: String, map: Transform2D,
		golden_prefix := "") -> void:
	if not by_path.has(to_prefix.get_base_dir()):
		push_error("import_subtree: no parent for %s" % to_prefix)
		return
	if not FileAccess.file_exists("res://scenes/swf/%s.json" % from): return
	var source := layout_of(from)
	if source == null: return
	var manifest := _manifest_of(from)
	var picked: Array = []
	for entry: Dictionary in source.get("nodes", []):
		var path := String(entry.path)
		if path == from_prefix or path.begins_with(from_prefix + "/"): picked.append(entry)
	if picked.is_empty(): return
	# Parents before children.
	picked.sort_custom(func(a, b): return String(a.path).count("/") < String(b.path).count("/"))
	var prefix := "../%s/" % from
	# The source parts keep their own capture clock, but it starts when they first show here:
	# a private extra timeline (`char<N>` remapped) with the source's from-shown capture.
	var cap_keys := {}
	for entry: Dictionary in picked:
		var src := String(entry.path)
		var dst := to_prefix + src.substr(from_prefix.length())
		var parent := to_prefix.get_base_dir() if src == from_prefix \
			else to_prefix + String(entry.parent).substr(from_prefix.length())
		if not by_path.has(parent):
			push_error("import_subtree: %s comes before its parent %s" % [src, parent])
			continue
		var copy: Dictionary = entry.duplicate(true)
		copy.path = dst
		copy.parent = parent
		copy.erase("moved_by")
		if not golden_prefix.is_empty():
			copy.golden_path = golden_prefix + src.substr(from_prefix.length())
		var cap := String(entry.get("timeline_of", ""))
		if cap.is_empty():
			copy.erase("timeline_of")
		else:
			if not cap_keys.has(cap):
				var key := "import:%s:%d" % [to_prefix, cap_keys.size()]
				var conf: Dictionary = source.get("extra_timelines", {}).get(cap, {})
				if conf.is_empty(): conf = source.get("timeline", {})
				var timelines: Dictionary = layout.get_or_add("extra_timelines", {})
				timelines[key] = conf.duplicate(true)
				cap_keys[cap] = key
			copy.timeline_of = cap_keys[cap]
		if entry.get("track") is Array:
			copy.track = _mapped_track(entry.track, map)
		if entry.get("stage_matrix") is Array:
			copy.stage_matrix = _matrix_array(map * _matrix(entry.stage_matrix))
		for key in ["render_bounds", "stage_bounds"]:
			if entry.get(key) is Array: copy[key] = _mapped_bounds(entry[key], map)
		var rec := add_node(copy)
		rec.alpha_at_capture = float(entry.get("alpha", 1.0))
		if copy.get("golden_path") is String: rec.node.set_meta("swf_path", copy.golden_path)
		if src == from_prefix: rec.node.set_meta("swf_baked", true)  # the imported subtree
		# `add_node` is for laid-out run-time nodes; an imported node keeps its recorded
		# timeline (the tip's robot plays character select's robot clip).
		if copy.get("track") is Array:
			for change in copy.track:
				rec.track_index.append(int(change[0]))
				rec.track.append(change[1])
		for child in rec.node.get_children():
			if child.name == "Placeholder": Retire.node(child)  # the pack's art, below
		if copy.has("name"): _by_name.get_or_add(String(copy.name).split("@")[0], rec)
		var relative := _relative(dst)
		if not relative.is_empty(): _by_name[relative] = rec
		if copy.has("action") and copy.has("stage_bounds"):
			rec.hit = _hit(rec)
			_hits.add_child(rec.hit)
		_import_art(rec, src, manifest, prefix, map, source)


## The source pack's art for one imported node (`_add_piece_art` on the other screen):
## its piece/frames, its sequence frames, and every recorded widget frame. A frame-locked
## compare capture takes one pose from a sequence: the full idle clips would make it resample
## hundreds of images at once. Normal play keeps them, so the preview animates as it does on
## character select.
func _import_art(rec: Dictionary, path: String, manifest: Dictionary, prefix: String,
		map: Transform2D, source: Dictionary) -> void:
	var entry: Dictionary = rec.entry
	var capture: int = int(_timeline.get("capture_index", 0))
	if entry.role == "piece" and (entry.effective_visible or entry.has("first_visible")):
		var piece = manifest.get("pieces", {}).get(path)
		if piece is Dictionary:
			_import_art_piece(rec, piece, int(piece.get("index", capture)), -1, prefix, map,
				_source_at(source, path, int(piece.get("index", capture))))
	elif entry.role == "sequence":
		var frames = manifest.get("sequences", {}).get(path)
		if frames is Dictionary and not frames.is_empty():
			if frame_locked:
				var key := _sequence_key(frames, 0)
				_import_art_piece(rec, frames[key], int(key), -1, prefix, map,
					_source_at(source, path, int(key)))
			else:
				var keys: Array = frames.keys()
				keys.sort_custom(func(a, b): return int(a) < int(b))
				for key in keys:
					_import_art_piece(rec, frames[key], int(key), -1, prefix, map,
						_source_at(source, path, int(key)))
	# Recorded widget frames (`states` / `frames`), as `_add_piece_art` reads them.
	for source_kind in ["states", "frames"]:
		var by_frame = manifest.get(source_kind, {}).get(path)
		if by_frame is Dictionary:
			for frame in by_frame:
				_import_art_piece(rec, by_frame[frame], int(by_frame[frame].get("index", capture)),
					int(frame), prefix, map, _source_at(source, path, int(by_frame[frame].get("index", capture))))


## The sequence frame to show as a still: the latest one at or before `at`, else the first.
static func _sequence_key(frames: Dictionary, at: int) -> String:
	var best := ""
	var best_at := -1
	for key: String in frames:
		var k := int(key)
		if k <= at and k > best_at:
			best_at = k
			best = key
	if not best.is_empty(): return best
	var first := -1
	for key: String in frames:
		var k := int(key)
		if first < 0 or k < first:
			first = k
			best = key
	return best


## The source node's stage matrix at its recorded `at`: a track state or the capture matrix.
static func _source_at(source: Dictionary, path: String, at: int) -> Array:
	for entry: Dictionary in source.get("nodes", []):
		if String(entry.path) != path: continue
		var track: Array = entry.get("track", [])
		var best: Array = []
		var best_at := -1
		for change in track:
			if not change is Array or change.size() != 2 or not change[1] is Array: continue
			var state: Array = change[1]
			if state.size() < 6: continue
			if int(change[0]) <= at and int(change[0]) > best_at:
				best_at = int(change[0]); best = state
		if not best.is_empty(): return best.slice(0, 6)
		if entry.get("stage_matrix") is Array: return entry.stage_matrix
	return []


func _import_art_piece(rec: Dictionary, piece: Dictionary, at: int, state: int, prefix: String,
		map: Transform2D, source_at: Array = []) -> void:
	var moved: Dictionary = piece.duplicate()
	moved.file = prefix + String(piece.file)  # the other screen's pack, next to this one
	# The image was rendered at the source node's stage matrix; keep that `at` so the mapped
	# node places it where the source did (not at the target node's own capture matrix).
	if not source_at.is_empty(): moved["at"] = source_at
	var art := _add_art(rec, moved, at, state)
	if art.is_empty(): return
	# Sprite placement stays relative to the source node (see `_fit_of`); the hit test works
	# in this screen's stage space, so its origin is the mapped one.
	art.hit_origin = map * (art.origin as Vector2)


static func _matrix_array(t: Transform2D) -> Array:
	return [t.x.x, t.x.y, t.y.x, t.y.y, t.origin.x, t.origin.y]


static func _mapped_bounds(bounds: Array, map: Transform2D) -> Array:
	if bounds.size() != 4: return bounds
	var top_left := map * Vector2(bounds[0], bounds[1])
	var bottom_right := map * Vector2(bounds[2], bounds[3])
	return [top_left.x, top_left.y, bottom_right.x, bottom_right.y]


## The source capture's track states in this screen's stage space (an imported animation).
static func _mapped_track(track: Array, map: Transform2D) -> Array:
	var result := []
	for change in track:
		if change is Array and change.size() == 2 and change[1] is Array and change[1].size() >= 6:
			var state: Array = change[1].duplicate()
			var m := map * Transform2D(Vector2(state[0], state[1]), Vector2(state[2], state[3]),
				Vector2(state[4], state[5]))
			state[0] = m.x.x
			state[1] = m.x.y
			state[2] = m.y.x
			state[3] = m.y.y
			state[4] = m.origin.x
			state[5] = m.origin.y
			result.append([change[0], state])
		else:
			result.append(change.duplicate(true))
	return result


## `_singleRobotMc.gotoAndPlay(1)` (`ClothesPanel.onClickIcon`): the clip restarts from its
## first recorded frame. A part on the screen clock (character select) gets a play offset.
## A part on a capture's clock (the unlock tip's robot) replays only its own subtree: from the
## capture index where the clip shows its frame 1, for the clip's `total_frames`, each node at
## its recorded place relative to the clip, with the clip where it stands now (`_restart`).
## Restarting the capture's clock instead replayed the whole recorded tip, pane pop-in
## included (TIP1, 2026-12-14).
func play_from_start(instance: String) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	var cap := String(rec.entry.get("timeline_of", ""))
	if not cap.is_empty():
		var from := _first_frame_index(rec)
		# As a part shown by input: its first frame is the next one (see `_apply`).
		var restart := {"root": rec.path, "at": _t + (1 if _t > 0 else 0), "from": from,
			"length": maxi(1, int(rec.entry.get("total_frames", 1))),
			"pose_from": _full_size_index(rec, from)}
		for r: Dictionary in _records:
			if r.path != rec.path and not String(r.path).begins_with(rec.path + "/"): continue
			r.restart = restart
			if not _is_look_clip(String(r.path)): r.override = -1  # the clip plays again
		_queue_apply()
		return
	for r: Dictionary in _records:
		if r.path != instance and not String(r.path).begins_with(instance + "/"): continue
		if _is_look_clip(String(r.path)): continue
		r.play_from = index + 1
		r.erase("override")
	_queue_apply()


static func _is_look_clip(path: String) -> bool:
	return path.ends_with("/bodyMc") or path.ends_with("/hatMc")


## `PlayerScoreUI.initData` / `OnePGameOverUI.initData`: `p1head.gotoAndStop(GameModel.P1Robot + 1)`.
## The generated score/end screens hold robot 0's baked head sequence only; add the picked
## robot's head, rendered from the SWF by `record_screen.py tips` at the score screen's
## `p1head`. All three screens place that clip at the same 0.926 scale, so the recording's
## registration moves to this screen's `p1head` matrix. The head's eye clip blinks: the score
## screen keeps the win capture's closed eyes and the loss capture's open ones, and each end
## screen repeats one of those states.
func add_robot_head(instance: String, robot_id: int) -> void:
	if robot_id <= 0: return
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	if not FileAccess.file_exists(HEAD_ART): return
	var data = JSON.parse_string(FileAccess.get_file_as_string(HEAD_ART))
	if not data is Dictionary or not data.has(str(robot_id)): return
	var heads: Dictionary = data[str(robot_id)].get("score_head", {})
	if heads.is_empty(): return
	var phases: Dictionary = (layout.get("timeline", {}) as Dictionary).get("capture_index_of", {})
	var chosen := []
	if screen_name == &"score":
		for pair in [["win", "win-score"], ["loss", "loss-score"]]:
			if heads.has(pair[0]) and phases.has(pair[1]):
				chosen.append([int(phases[pair[1]]), heads[pair[0]]])
	if chosen.is_empty():
		var key := "win" if screen_name == &"game_over" else "loss"
		chosen.append([0, heads.get(key, heads.values()[0])])
	rec.art.clear()
	rec.erase("art_table")
	rec.erase("placed")
	rec.erase("placed_px")
	rec.erase("want_art")
	rec.shown_art = -1
	if rec.get("sprite") != null:
		rec.sprite.visible = false
		rec.sprite.texture = null
	var target: Transform2D = rec.static
	for item: Array in chosen:
		var piece: Dictionary = item[1]
		if not piece.get("at") is Array: continue
		var source := _matrix(piece.at)
		var scale := float(piece.scale)
		var delta := target.origin - source.origin
		var moved := piece.duplicate(true)
		moved.pixel_origin = [float(piece.pixel_origin[0]) + delta.x * scale,
			float(piece.pixel_origin[1]) + delta.y * scale]
		if piece.get("render_bounds") is Array:
			moved.render_bounds = [float(piece.render_bounds[0]) + delta.x, float(piece.render_bounds[1]) + delta.y,
				float(piece.render_bounds[2]) + delta.x, float(piece.render_bounds[3]) + delta.y]
		moved.at = _matrix_array(target)
		_add_art(rec, moved, int(item[0]), 0)
	_queue_apply()


## Replace an instance's recorded art with one image per widget frame (the tip's P1 button:
## `record_screen.py tips` renders the picked robot's selected button, its head included).
## Returns how many images were actually added: the local pack may not hold a new render,
## and the caller then keeps the recorded art (the tip's P1 button falls back to robot 0's
## baked head only when the picked head's image is missing).
func add_art_frames(instance: String, frames: Dictionary) -> int:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return 0
	rec.art.clear()
	rec.erase("art_table")
	rec.erase("placed")
	rec.erase("placed_px")
	rec.erase("want_art")
	rec.erase("raw_key")
	rec.shown_art = -1
	if rec.get("sprite") != null:
		rec.sprite.visible = false
		rec.sprite.texture = null
	var added := 0
	for frame in frames:
		var piece: Dictionary = frames[frame].duplicate()
		if not piece.has("at"): piece["at"] = entry_stage_matrix(rec)
		if not _add_art(rec, piece, 0, int(frame)).is_empty(): added += 1
	_queue_apply()
	return added


func entry_stage_matrix(rec: Dictionary) -> Array:
	return rec.entry.get("stage_matrix", [1.0, 0.0, 0.0, 1.0, 0.0, 0.0])


## A run-time library clip instance (the unlock tip's `robotBtn1/robotHeadMc`, added empty
## because the recorded button baked the head; the controller sets its frame to
## `GameModel.P1Robot + 1`). `frames`, when given, adds one image per clip frame.
func add_piece(entry: Dictionary, frames: Dictionary) -> void:
	var rec := add_node(entry)
	for child in rec.node.get_children():
		if child.name == "Placeholder": Retire.node(child)  # the frame art, below
	if entry.has("golden_path"): rec.node.set_meta("swf_path", entry.golden_path)
	if entry.get("no_dump", false): rec.node.remove_meta("swf_path")
	if entry.has("name"): _by_name.get_or_add(String(entry.name).split("@")[0], rec)
	var relative := _relative(String(entry.path))
	if not relative.is_empty(): _by_name[relative] = rec
	for frame in frames:
		var piece: Dictionary = frames[frame].duplicate()
		if not piece.has("at"): piece["at"] = entry.stage_matrix
		_add_art(rec, piece, 0, int(frame))


## A node its controller lays out at run time under a layout group (the board's boxes and
## portals, scripts/ui/game_board.gd). `entry` is shaped like a layout node (`path`,
## `parent`, `stage_matrix`, `role`, ...); `art`, if any, is an image of the local pack
## (manifest `tiles` / `features`) rendered on another node at stage matrix `art.at`: the
## sprite undoes that matrix, so the image lands on this node wherever it is.
func add_node(entry: Dictionary, art: Dictionary = {}) -> Dictionary:
	var path: String = entry.path
	var parent: Node2D = by_path.get(entry.parent, self)
	var node := Node2D.new()
	node.name = _node_name(path)
	_content(_by_path_rec.get(entry.parent, {}), parent).add_child(node)
	by_path[path] = node
	var rec := {"entry": entry, "node": node, "parent": entry.parent, "path": path,
		"static": _matrix(entry.stage_matrix), "visible": bool(entry.get("effective_visible", true)),
		"frame": entry.get("frame", 0), "offset": Vector2.ZERO, "track_index": PackedInt32Array(),
		"track": [], "art": [], "override": -1, "shown": true, "hit": null, "alpha_at_capture": 1.0}
	if entry.get("still", false): rec.still = true
	node.set_meta("swf_path", path)
	node.set_meta("swf_kind", entry.get("kind", "movie_clip"))
	node.set_meta("swf_alpha", 1.0)
	node.set_meta("swf_baked", entry.get("role", "piece") in ["piece", "sequence"])
	node.set_meta("swf_frame", int(entry.get("frame", 0)))
	for key in ["frame", "button_state", "text", "clip_depth", "clip_mask", "mask"]:
		if entry.has(key): node.set_meta("swf_" + key, entry[key])
	_records.append(rec)
	_by_path_rec[path] = rec
	if not art.is_empty():
		var added := _add_art(rec, art, 0, -1)
		if not added.is_empty(): added["at"] = _matrix(art.at)
	elif entry.get("render_bounds") is Array:
		_add_outline(rec, entry.render_bounds)
	_queue_apply(rec)
	return rec


## Take a run-time node (and its art, and the run-time nodes inside it) off the screen:
## `removeChild` of a box that broke, a robot leaving its row.
func remove_node(path: String) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	for r: Dictionary in _records.duplicate():
		if r.path == path or String(r.path).begins_with(path + "/"):
			if atlas != null: Atlas.clear(r)
			_records.erase(r)
			_by_path_rec.erase(r.path)
			by_path.erase(r.path)
			_waiting.erase(r.path)
	Retire.node(rec.node)


## A run-time node's display-list path changes (`@0#k` of the boxes after a removed one);
## the run-time nodes inside it follow.
## `addChild` on the UI container next to the HUD (the map-loading screen, the pause screen,
## the end cartoon): while the HUD is not the container's only child, its unnamed segment is
## `@0#0`, not `@0` (the reference player's path rule). One count for every such child, so
## they can overlap (a pause during the end cartoon). Returns the new child's index.
func add_ui_child(hud_path: String) -> int:
	var count: int = get_meta("ui_children", 0)
	if count == 0: rename_node(hud_path, hud_path.get_base_dir().path_join("@0#0"))
	set_meta("ui_children", count + 1)
	return count + 1


## `removeChild` of such a child: the HUD is `@0` again once it is alone.
func remove_ui_child(hud_path: String) -> void:
	var count: int = get_meta("ui_children", 0)
	if count <= 0: return
	set_meta("ui_children", count - 1)
	if count == 1: rename_node(hud_path.get_base_dir().path_join("@0#0"), hud_path)


func rename_node(path: String, new_path: String) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty() or path == new_path: return
	for r: Dictionary in _records:
		var old: String = r.path
		if old != path and not old.begins_with(path + "/"): continue
		var renamed := new_path + old.substr(path.length())
		_by_path_rec.erase(old)
		by_path.erase(old)
		if (live_game or atlas != null) and _waiting.has(old): _waiting[renamed] = r
		_waiting.erase(old)
		if atlas != null and r.has("atlas_id"):
			Atlas.clear(r)
			r.shown_art = -1
			_queue_apply(r)
		r.path = renamed
		# A copy, not an edit: the entry belongs to the cached layout (and history keeps it by
		# reference), so editing it in place would rename the next screen built from it too.
		r.entry = r.entry.duplicate()
		r.entry.path = renamed
		if old != path:
			r.parent = new_path + String(r.parent).substr(path.length())
			r.entry.parent = r.parent
		_by_path_rec[renamed] = r
		by_path[renamed] = r.node
		# (A node that only draws inside a baked clip has no display-list path to report.)
		if r.node.has_meta("swf_path"): r.node.set_meta("swf_path", renamed)
		if r.node.has_meta("swf_covers"):
			var covers: Array = []
			for covered: String in r.node.get_meta("swf_covers"):
				covers.append(new_path + covered.substr(path.length()) if covered.begins_with(path + "/") else covered)
			r.node.set_meta("swf_covers", covers)


## RobotView.resetMainContainer moves the same Sprite between rows.
func change_row(path: String, layer: String, new_path: String) -> void:
	var rec: Dictionary = _by_path_rec[path]
	rec.node.reparent(_content(_by_path_rec[layer], by_path[layer]), false)
	rename_node(path, new_path)
	rec.parent = layer
	rec.entry.parent = layer
	if _live_static: _dirty_live(rec)


## A run-time node moves (a robot walking): its stage matrix.
func move_node(path: String, stage_matrix: Array) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	rec.static = _matrix(stage_matrix)
	_queue_apply(rec)


## Draw a run-time node, with all it holds, `by` away from its place, in its parent's units and
## whole device pixels. Its place stays: only `move_node` and the timeline change that.
func shift_node(path: String, by: Vector2) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	var px: float = absf(rec.node.get_parent().get_global_transform_with_canvas().x.x)
	if px > 0.0: by = (by * px).round() / px
	var was: Vector2 = rec.get("shift", Vector2.ZERO)
	if by == was: return
	rec.shift = by
	rec.node.position += by - was


## A run-time node shows another image (a robot's clip at another frame): `art` as for
## `add_node` (an image of the local pack and the stage matrix it was rendered at), or none.
## `frame` is the clip frame it reports.
##
## The node keeps the image it already shows until the replacement is resampled, as a Flash
## MovieClip swaps its bitmap without leaving the display list: changing art never blinks the
## node out. An empty art (no image: a clip frame the original leaves empty) hides the node.
## If a resample cannot be made, the art's source resampled to the screen scale (or the image
## already up) stays in place, so a bad frame still draws something deterministic.
func set_node_art(path: String, art: Dictionary, frame := 0) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	if frame > 0:
		if _live_static and (frame != rec.frame or rec.override > 0): _dirty_live(rec)
		rec.frame = frame
		rec.node.set_meta("swf_frame", frame)
	var key := "%s|%s" % [art.get("file", ""), art.get("at", "")]
	if atlas != null:
		key = var_to_bytes([art.get("file"), art.get("at"), art.get("pixel_origin"), art.get("scale"), art.get("pixel_size"), art.get("pack")]).hex_encode()
		if rec.get("art_key", "") != key:
			Atlas.clear(rec)
			if rec.has("sprite"):
				rec.sprite.texture = null
				rec.sprite.visible = false
			rec.shown_art = -1
			rec.erase("placed")
			_waiting.erase(path)
			rec.erase("want_art")
	if live_game:
		# RobotView and GameBoard replace the whole sample, including its
		# registration matrix. Finish the pending sample before taking the
		# latest one. Never overwrite the slot the sprite still displays.
		rec.erase("next_art")
		if rec.get("art_key", "") == key: return
		if not art.is_empty() and _waiting.has(path):
			rec.next_art = art
			return
		if not art.is_empty():
			rec.art_key = key
			var shown := int(rec.get("shown_art", -1))
			var previous: Dictionary = rec.art[shown] if shown >= 0 else {}
			rec.art.clear()
			rec.erase("art_table")
			_add_art(rec, art, 0, -1)
			if shown >= 0:
				rec.art.append(previous)
				rec.shown_art = 1
				rec.placed = 1
			_queue_apply(rec)
			return
	if rec.get("art_key", "") == key: return
	rec.art_key = key
	rec.art.clear()
	rec.erase("art_table")
	rec.erase("placed")
	rec.erase("raw_key")
	rec.shown_art = -1
	if not art.is_empty():
		var added := _add_art(rec, art, 0, -1)
		if not added.is_empty():
			added["at"] = _matrix(art.at)
			# (the old image stays visible until the new one is placed by `_show_ready`)
			_queue_apply(rec)
			return
	# (an empty replacement, or art the pack has no file for: hide the node)
	_waiting.erase(path)
	rec.erase("want_art")
	if rec.has("sprite"):
		rec.sprite.visible = false
		rec.sprite.texture = null
	_queue_apply(rec)


## Resample a run-time node's art (`art` as for `add_node`) in the background, ahead of the
## frame that shows it, so a clip that changes image every frame (the end cartoon) need not wait.
## The images are requested in bounded per-frame batches (`PREFETCH_PER_FRAME`).
func prefetch(art: Dictionary) -> void:
	var job := _prefetch_job(art)
	if not job.is_empty(): _queue_prefetch(job)


## Exempt a prefetched image from budget eviction and request it: the round's own art
## (`GameActors.prepare_round`) stays in the cache until `unpin` or the next round's pins.
## `last` marks the current robots' four direction clips, evicted after the round's other
## pinned art when the pinned set reaches PIN_BUDGET.
func pin(art: Dictionary, last := false) -> void:
	var job := _prefetch_job(art)
	if job.is_empty(): return
	_cache_lock.lock()
	# (A new round's prefetch takes the set even when it pins nothing: see
	# `take_pin_ownership`.)
	var owner := get_instance_id()
	if _pin_owner != owner:
		_pinned.clear()
		_pin_owner = owner
	_pinned[job.key] = PIN_PRIORITY_LAST if last else PIN_PRIORITY_NORMAL
	# (No trim here: a round pins its whole set before any image is cached. `_cache_put`
	# trims as the images arrive, so pinning is one dictionary write per image.)
	_cache_lock.unlock()
	_queue_prefetch(job)


## Queue a whole round's art (or any list of `art` dictionaries) for preparation a batch per
## frame: `prefetch_arts` is called while the loading screen is up, so the frame that starts
## the round neither computes 2,000 cache keys nor starts 2,000 tasks. `pin`/`last` as `pin`.
func prefetch_arts(arts: Array, pin := false, last := false) -> void:
	if frame_locked: return
	var owner := get_instance_id()
	var opens := pin and last and _pin_owner == owner
	for art in arts:
		if art is Dictionary:
			_prefetch_queue.append({"art": art, "pin": pin, "last": last, "owner": owner,
				"opens": _opening_round if opens else -1})
			if opens:
				_opening_total += 1
				_opening_unkeyed += 1


## Start a round's pin set: release the previous owner's pins even when this round pins no
## art of its own (`GameActors._prefetch_round`), so a round with no pinned frames does not
## keep the last round's images protected.
func take_pin_ownership() -> void:
	_cache_lock.lock()
	_pinned.clear()
	_pin_owner = get_instance_id()
	_cache_lock.unlock()
	_forget_opening()
	if live_game:
		# GameInterFace.initData keeps "--" until firstMapLoadOver. Load the
		# recorded counter images at their final scale under the cover.
		for rec in _records:
			if not rec.entry.has("text") or not rec.has("live_text"): continue
			for art in rec.art:
				if _atlas_id(art) != "": continue
				var fit := _fit_of(art, _px_of(rec))
				_pinned[fit.key] = PIN_PRIORITY_NORMAL
				_request(art.file, fit, true, get_instance_id())


## How much of the art this round opens on is made, 0 to 1. Art that cannot be made counts
## as made.
func opening_progress() -> float:
	if _pin_owner != get_instance_id() or _opening_total == 0: return 1.0
	_cache_lock.lock()
	for key in _opening.keys():
		if not _queued.has(key): _opening.erase(key)
	_cache_lock.unlock()
	return 1.0 - float(_opening.size() + _opening_unkeyed) / _opening_total


static func _forget_opening() -> void:
	_opening_round += 1  # (art still queued for the last round does not count in this one)
	_opening.clear()
	_opening_total = 0
	_opening_unkeyed = 0


## Stop exempting this screen's prefetched images (its round is over). Returns whether it
## held the pins, so a teardown only clears the round's own residue.
func unpin() -> bool:
	var owned := false
	_cache_lock.lock()
	if _pin_owner == get_instance_id():
		_pinned.clear()
		_pin_owner = 0
		owned = true
	_cache_lock.unlock()
	if owned: _forget_opening()
	return owned


func _exit_tree() -> void:
	release_atlas()
	_live_static = false
	if WebPacks.enabled():
		_drop_fill()
		if _next_owner == get_instance_id(): _next_page = {}
		for key in _background_jobs.keys():
			if _background_jobs[key].owner == get_instance_id():
				_queued.erase(key)
				_background_jobs.erase(key)
		for i in range(_visible_jobs.size() - 1, -1, -1):
			if _visible_jobs[i].owner == get_instance_id():
				_queued.erase(_visible_jobs[i].key)
				_visible_jobs.remove_at(i)
	# The round's screen is gone: its pins stop protecting the cache, and only the failures
	# it recorded (bounded while it ran) no longer mean anything.
	unpin()
	clear_failed(get_instance_id())


## Forget the failed resamples recorded by screen `owner` only: another live screen's
## failures stay until that screen is torn down. `_warned` is per process, not per screen.
static func clear_failed(owner: int) -> void:
	_cache_lock.lock()
	for key: String in _failed.keys():
		var owners: Dictionary = _failed_owners.get(key, {})
		owners.erase(owner)
		if owners.is_empty():
			_failed.erase(key)
			_failed_owners.erase(key)
			_failed_order.erase(key)
	_cache_lock.unlock()


## LoadingMapUI: submit opening samples to the same budgeted FIFO as
## the visible rows, ahead of the speculative round and screen warmups.
func prepare_opening(art: Dictionary) -> void:
	var job := _prefetch_job(art)
	if not job.is_empty():
		_pinned[job.key] = PIN_PRIORITY_LAST
		_request(job.file, job.fit, true, get_instance_id())


## The source file, fit and cache key of `art`, or `{}` when it cannot be prefetched.
func _prefetch_job(art: Dictionary) -> Dictionary:
	if atlas != null and (not atlas.ready or (art.has("file") and atlas.lookup(art) != "")): return {}
	var size: Array = art.get("pixel_size", [])
	var px := _px if _px > 0.0 else pixels_per_unit()
	if frame_locked or size.size() != 2 or px <= 0.0: return {}
	var file := WebPacks.path((PACK % screen_name).get_base_dir().path_join(art.file))
	if not FileAccess.file_exists(file):
		if WebPacks.enabled(): WebPacks.missing[file] = true
		return {}
	var origin := Vector2(art.pixel_origin[0], art.pixel_origin[1])
	var fit := _fit(file, origin, Vector2(size[0], size[1]), float(art.scale), px)
	return {"file": file, "fit": fit, "key": fit.key, "owner": get_instance_id()}


## Queue one prefetch job unless its image is already cached, pending or known bad. A known
## failure is claimed for this screen too, so the live screen keeps its record after another
## owner is torn down.
func _queue_prefetch(job: Dictionary) -> void:
	var key: String = job.key
	_cache_lock.lock()
	var known: bool = _queued.has(key) or _resized.has(key) or _failed.has(key)
	if _failed.has(key):
		var owners: Dictionary = _failed_owners.get_or_add(key, {})
		owners[int(job.get("owner", get_instance_id()))] = true
	_cache_lock.unlock()
	if known or _prefetch_keys.has(key): return
	_prefetch_keys[key] = true
	_prefetch_queue.append(job)


## Start a frame's worth of prefetch jobs: prepare up to `PREFETCH_PREPARE_PER_FRAME`
## deferred images (their key and fit), then hand each `PREFETCH_PER_FRAME` batch to one
## background task. The round loads over several frames instead of flooding the main thread
## and WorkerThreadPool with a whole round's images at once.
func _pump_prefetch() -> void:
	if _prefetch_queue.is_empty(): return
	var prepared: Array[Dictionary] = []
	var rest: Array[Dictionary] = []
	var budget := PREFETCH_PREPARE_PER_FRAME
	for entry: Dictionary in _prefetch_queue:
		var job := entry
		if entry.has("art"):
			if budget <= 0:
				rest.append(entry)
				continue
			budget -= 1
			job = _prefetch_job(entry.art)
			var opens: bool = entry.opens == _opening_round
			if opens: _opening_unkeyed -= 1
			if job.is_empty(): continue
			if opens: _opening[job.key] = true
			job["owner"] = int(entry.get("owner", get_instance_id()))
			if bool(entry.get("pin", false)):
				_cache_lock.lock()
				# (Only the round that currently owns the pins: an old screen's queued art
				# must not pin into the new round's set.)
				if _pin_owner == int(job.owner):
					_pinned[job.key] = PIN_PRIORITY_LAST if bool(entry.get("last", false)) else PIN_PRIORITY_NORMAL
				_cache_lock.unlock()
			if _prefetch_keys.has(job.key): continue
			_prefetch_keys[job.key] = true
		prepared.append(job)
	_prefetch_queue = rest
	var index := 0
	while index < prepared.size():
		var batch: Array[Dictionary] = prepared.slice(index, mini(index + PREFETCH_PER_FRAME, prepared.size()))
		index += batch.size()
		_dispatch_prefetch(batch)


## Mark one prepared batch as in flight and resample it in one background task.

func _dispatch_prefetch(batch: Array[Dictionary]) -> void:
	var send: Array[Dictionary] = []
	_cache_lock.lock()
	for job: Dictionary in batch:
		_prefetch_keys.erase(job.key)
		if _failed.has(job.key):
			var owners: Dictionary = _failed_owners.get_or_add(job.key, {})
			owners[int(job.get("owner", get_instance_id()))] = true
		if _queued.has(job.key) or _resized.has(job.key) or _failed.has(job.key): continue
		_queued[job.key] = true
		send.append(job)
	_cache_lock.unlock()
	if send.is_empty(): return
	if WebPacks.enabled():
		for job in send: _background_jobs[job.key] = job
		return
	_warm_tasks.append(WorkerThreadPool.add_task(func(): _make_prefetch_batch(send), true))


## Resample a prepared batch on a background thread (`_make` removes each key from `_queued`).
static func _make_prefetch_batch(jobs: Array[Dictionary]) -> void:
	for job: Dictionary in jobs:
		var fit: Dictionary = job.fit
		_make(String(job.file), int(fit.w), int(fit.h), fit.pads, String(job.key), int(job.get("owner", 0)))


## Flash colour offsets on a run-time node's art (`InvincibilityCommand`'s +50 blink),
## added to every pixel it draws.
func set_node_offset(path: String, offset: Color) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	rec.color_offset = offset
	if rec.has("sprite"):
		_offset_material(rec)
		for extra in rec.get("atlas_parts", []): extra.material = rec.sprite.material


func _normal_material() -> CanvasItemMaterial:
	if atlas != null and _premultiplied != null: return _premultiplied
	var material := CanvasItemMaterial.new()
	material.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	if atlas != null: _premultiplied = material
	return material


func _offset_material(rec: Dictionary) -> void:
	var offset: Color = rec.get("color_offset", Color(0, 0, 0, 0))
	var sprite: Sprite2D = rec.sprite
	if offset == Color(0, 0, 0, 0):
		if sprite.material is ShaderMaterial and (sprite.material as ShaderMaterial).shader == OFFSET_SHADER:
			sprite.material = _normal_material()
		return
	if not (sprite.material is ShaderMaterial and (sprite.material as ShaderMaterial).shader == OFFSET_SHADER):
		var shader := ShaderMaterial.new()
		shader.shader = OFFSET_SHADER
		sprite.material = shader
	(sprite.material as ShaderMaterial).set_shader_parameter("offset", Vector3(offset.r, offset.g, offset.b))


## A run-time node's own alpha (`DisplayObject.alpha`: SendRobotCommand's fade), on the node
## and what it holds; reported as the node's alpha. The art is premultiplied.
func set_node_alpha(path: String, alpha: float) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	rec.node.set_meta("swf_alpha", alpha)
	rec.node.modulate = Color(alpha, alpha, alpha, alpha)


## A child drawn under its parent's own art (`addChildAt(child, 0)` inside a baked clip: the
## shield facing right) stays before the parent's art sprite; otherwise it goes on top.
func set_node_under(path: String, under: bool) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	var node: Node2D = rec.node
	node.set_meta("swf_under", under)
	node.get_parent().move_child(node, 0 if under else -1)


## Children drawn under the node's art come first among its content.
static func _under_count(content: Node) -> int:
	var k := 0
	for child in content.get_children():
		if not child.get_meta("swf_under", false): break
		k += 1
	return k


## Where a node's art and run-time children go: its filter group while it has one.
static func _content(rec: Dictionary, fallback: Node) -> Node:
	var group = rec.get("filter_group")
	return group if group != null else fallback


## A run-time node's filter (`DisplayObject.filters`), drawn over the node and everything it
## holds: a GradientGlowFilter as `{"type": "GradientGlowFilter", "distance", "angle", "colors",
## "alphas", "ratios", "blur_x", "blur_y", "strength", "quality", "inner", "knockout"}` (Flash
## units: degrees, 0-255 ratios), or `{}` for none (`filters = []`).
func set_node_filter(path: String, filter: Dictionary) -> void:
	var rec: Dictionary = _by_path_rec.get(path, {})
	if rec.is_empty(): return
	var node: Node2D = rec.node
	var group: CanvasGroup = rec.get("filter_group")
	if filter.is_empty():
		if group == null: return
		for child in group.get_children(): child.reparent(node, false)
		rec.erase("filter_group")
		rec.erase("filter_key")
		Retire.node(group)
		return
	if group == null:
		group = CanvasGroup.new()
		# (not `swf_art`: run-time nodes with display-list paths can live inside it)
		group.name = "Filters"
		var material := ShaderMaterial.new()
		material.shader = GRADIENT_GLOW_SHADER
		group.material = material
		for child in node.get_children(): child.reparent(group, false)
		node.add_child(group)
		rec.filter_group = group
	var px := maxf(0.01, _px if _px > 0.0 else pixels_per_unit())
	var key := "%s|%f" % [filter, px]
	if rec.get("filter_key", "") == key: return
	rec.filter_key = key
	_fit_gradient_glow(group, filter, px)


## The GradientGlowFilter's uniforms at this screen scale. The blur is sampled once per stage
## unit (Ruffle's blur size in screen pixels, (blur - 1) * scale + 1, over `stride`), so a
## kernel of `quality` passes fits the shader's 64 taps.
func _fit_gradient_glow(group: CanvasGroup, filter: Dictionary, px: float) -> void:
	var material: ShaderMaterial = group.material
	var passes := int(filter.get("quality", 1))
	var stride := maxf(1.0, px)
	var kx := _glow_kernel(((float(filter.get("blur_x", 0)) - 1.0) * px + 1.0) / stride, passes)
	var ky := _glow_kernel(((float(filter.get("blur_y", 0)) - 1.0) * px + 1.0) / stride, passes)
	var angle := deg_to_rad(float(filter.get("angle", 45)))
	var offset := Vector2(cos(angle), sin(angle)) * float(filter.get("distance", 4)) * px
	material.set_shader_parameter("nx", mini(kx.size(), 64))
	material.set_shader_parameter("ny", mini(ky.size(), 64))
	material.set_shader_parameter("wx", kx)
	material.set_shader_parameter("wy", ky)
	material.set_shader_parameter("stride", stride)
	material.set_shader_parameter("offset_px", offset)
	material.set_shader_parameter("strength", float(filter.get("strength", 1)))
	material.set_shader_parameter("inner", bool(filter.get("inner", false)))
	material.set_shader_parameter("knockout", bool(filter.get("knockout", false)))
	var stops := [filter.get("colors", []), filter.get("alphas", []), filter.get("ratios", [])]
	var gradient: ImageTexture = atlas.gradients.get(stops) if atlas != null else null
	if gradient == null:
		if atlas != null: atlas.gradient_misses += 1
		gradient = _gradient_table(stops[0], stops[1], stops[2])
	elif atlas != null:
		atlas.gradient_hits += 1
	material.set_shader_parameter("gradient", gradient)
	var reach := float(maxi(kx.size(), ky.size()) / 2 + 2) * stride + offset.length()
	group.fit_margin = reach
	group.clear_margin = reach * 2.0


## A Flash gradient's 256 entries (straight colour and alpha): each ratio (clamped to 0-255,
## as the filter's setter keeps them) places its colour; between two the colour is linear,
## before the first and after the last it is held.
static func _gradient_table(colors: Array, alphas: Array, ratios: Array) -> ImageTexture:
	var image := Image.create(256, 1, false, Image.FORMAT_RGBA8)
	var n := mini(colors.size(), mini(alphas.size(), ratios.size()))
	for i in 256:
		var c := Color(0, 0, 0, 0)
		if n > 0:
			var k := 0
			while k < n and clampi(int(ratios[k]), 0, 255) < i: k += 1
			if k == 0 or k >= n:
				c = _stop(colors, alphas, mini(k, n - 1))
			else:
				var r0 := clampi(int(ratios[k - 1]), 0, 255)
				var r1 := clampi(int(ratios[k]), 0, 255)
				c = _stop(colors, alphas, k - 1).lerp(_stop(colors, alphas, k), float(i - r0) / maxf(1.0, float(r1 - r0)))
		image.set_pixel(i, 0, c)
	return _new_texture(image, "gradient")


static func _stop(colors: Array, alphas: Array, k: int) -> Color:
	var rgb := int(colors[k])
	return Color8((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255, roundi(clampf(float(alphas[k]), 0.0, 1.0) * 255.0))


## The local pack's manifest of this screen (art the controllers lay out themselves).
func pack() -> Dictionary:
	if not has_meta("pack"): set_meta("pack", _manifest())
	return get_meta("pack")


## The game's actors pack (78 MB), parsed once in the background: `GameBoard` and
## `GameActors` use it as soon as it is ready and rebuild their tables. `wait` blocks only
## for the frame-locked comparison (timing is not the player's there) and as a last resort
## when a round needs the pack before the parse finished.
static func actor_art(wait := false) -> Dictionary:
	if WebPacks.enabled(): return WebPacks.actors
	_actors_lock.lock()
	var art: Dictionary = _actors_art
	var failed: bool = _actors_failed
	if not wait and not failed and _actors_watchdog_expired_locked():
		# The gate may open, but the parse is not a failure: a late result is stored.
		_actors_watchdog_passed = true
	_actors_lock.unlock()
	if not art.is_empty() or failed: return art
	if not wait and _actors_watchdog_passed:
		# The gate is open; do not spawn another parse. A task that finished is reaped and
		# its result stored below.
		if _actors_task < 0 or not WorkerThreadPool.is_task_completed(_actors_task): return art
	elif _actors_task < 0:
		_actors_started_msec = Time.get_ticks_msec()
		_actors_task = WorkerThreadPool.add_task(func():
			var parsed = null
			if FileAccess.file_exists(ACTORS_PACK):
				parsed = JSON.parse_string(FileAccess.get_file_as_string(ACTORS_PACK))
			if actors_parse_gate.is_valid(): actors_parse_gate.call()
			_actors_lock.lock()
			if parsed is Dictionary: _actors_art = parsed
			else: _actors_failed = true
			_actors_lock.unlock(), true)
	if wait:
		WorkerThreadPool.wait_for_task_completion(_actors_task)
		_actors_task = -1
	elif WorkerThreadPool.is_task_completed(_actors_task):
		WorkerThreadPool.wait_for_task_completion(_actors_task)
		_actors_task = -1
	else:
		return art
	_actors_lock.lock()
	art = _actors_art
	# Only a completion that leaves the art empty is a failure: the gate opens with the
	# missing-art path and no parse is spawned again. A late result was stored above.
	if art.is_empty(): _actors_failed = true
	_actors_lock.unlock()
	return art


## Whether the current parse has run past the real-time watchdog (call under `_actors_lock`).
static func _actors_watchdog_expired_locked() -> bool:
	if _actors_failed or _actors_task < 0 or not _actors_art.is_empty(): return false
	var seconds: float = actors_parse_watchdog_sec if actors_parse_watchdog_sec > 0.0 else ACTOR_PARSE_WATCHDOG_SEC
	return Time.get_ticks_msec() - _actors_started_msec >= int(seconds * 1000.0)


## Whether a background actors parse is still in progress (the loading screen and the
## round's clock wait for it).
static func actor_art_pending() -> bool:
	_actors_lock.lock()
	if not _actors_failed and _actors_watchdog_expired_locked(): _actors_watchdog_passed = true
	var pending: bool = not _actors_failed and not _actors_watchdog_passed and _actors_art.is_empty() and _actors_task >= 0
	_actors_lock.unlock()
	return pending


## Whether the watchdog opened the gate while the parse may still finish (its late art is
## used when it lands: `GameActors.update` re-syncs the display).
static func actor_art_watchdog_passed() -> bool:
	_actors_lock.lock()
	var passed := _actors_watchdog_passed
	_actors_lock.unlock()
	return passed


## Whether the actors pack cannot be parsed (missing or corrupt): the round continues with
## the missing-pack behaviour (outline/no art), as before, and the parse is not spawned again.
static func actor_art_failed() -> bool:
	_actors_lock.lock()
	var failed := _actors_failed
	_actors_lock.unlock()
	return failed


## Hold this screen's timeline until `condition` returns false (the loading screen holds the
## map load until the round's actor pack is ready). The screen still pumps prefetch and art
## while held.
func hold_advance(condition: Callable) -> void:
	advance_gate = condition


## `TextField.text = text`: the field's recorded art gives way to live text, drawn in the
## SWF's own font (original/fonts/, exported by record_screen.py fonts) with its format.
func set_text(instance: String, text: String) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty(): return
	# (A field with no art of its own, hidden at the capture, always draws live text.)
	if text == String(rec.entry.get("text", "")) and not rec.has("text_color") and not rec.art.is_empty():
		# The recorded text again: its art (with the field's filters) shows, not live text.
		if rec.has("label"):
			# (with the CanvasGroup that draws its filters, when it has one)
			Retire.node(rec.label.get_parent() if rec.label.get_parent() is CanvasGroup else rec.label)
			rec.erase("label")
			rec.erase("live_text")
			rec.node.set_meta("swf_text", text)
			_queue_apply(rec)
		return
	rec["live_text"] = text
	if not rec.has("label"): rec["label"] = _make_label(rec)
	rec.label.text = text
	rec.node.set_meta("swf_text", text)
	_fit_label(rec)
	_queue_apply(rec)


## `TextField.textColor = colour`: the field draws as live text in that colour.
func set_text_color(instance: String, colour: Color) -> void:
	var rec: Dictionary = _by_name.get(instance, {})
	if rec.is_empty() or rec.get("text_color") == colour: return
	rec.text_color = colour
	if rec.has("label"): rec.label.add_theme_color_override("font_color", colour)
	else: set_text(instance, get_text(instance))


func get_text(instance: String) -> String:
	var rec: Dictionary = _by_name.get(instance, {})
	return String(rec.get("live_text", rec.get("entry", {}).get("text", "")))


func _make_label(rec: Dictionary) -> Label:
	var f: Dictionary = rec.entry.get("text_format", {})
	var label := Label.new()
	label.name = "LiveText"
	label.set_meta("swf_art", true)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var font := _font(String(f.get("font", "")), bool(f.get("bold", false)))
	if font != null: label.add_theme_font_override("font", font)
	var colour: Array = f.get("color", [0, 0, 0])
	label.add_theme_color_override("font_color", rec.get("text_color", Color8(int(colour[0]), int(colour[1]), int(colour[2]))))
	label.horizontal_alignment = {"Left": HORIZONTAL_ALIGNMENT_LEFT, "Center": HORIZONTAL_ALIGNMENT_CENTER,
		"Right": HORIZONTAL_ALIGNMENT_RIGHT, "Justify": HORIZONTAL_ALIGNMENT_FILL}.get(String(f.get("align", "Left")), HORIZONTAL_ALIGNMENT_LEFT)
	label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if f.get("word_wrap", false) else TextServer.AUTOWRAP_OFF
	label.clip_text = false
	var glow := _glow_filter(rec.entry)
	if glow.is_empty():
		rec.node.add_child(label)
		return label
	# The field's GlowFilter: the text draws into a group whose shader adds the glow.
	var group := CanvasGroup.new()
	group.name = "LiveTextFilters"
	group.set_meta("swf_art", true)
	var material := ShaderMaterial.new()
	material.shader = GLOW_SHADER
	var colour_g: Array = glow.get("color", [255, 255, 255])
	material.set_shader_parameter("glow_color", Color8(int(colour_g[0]), int(colour_g[1]), int(colour_g[2]),
		roundi(float(glow.get("alpha", 1.0)) * 255.0)))
	material.set_shader_parameter("strength", float(glow.get("strength", 2.0)))
	material.set_shader_parameter("inner", bool(glow.get("inner", false)))
	material.set_shader_parameter("knockout", bool(glow.get("knockout", false)))
	material.set_shader_parameter("composite_source", bool(glow.get("composite_source", true)))
	group.material = material
	group.add_child(label)
	rec.node.add_child(group)
	return label


## The field's filters as the display dump records them (`filter_list`). Only a single
## GlowFilter is drawn for live text; any other list keeps its art and warns once.
static func _glow_filter(entry: Dictionary) -> Dictionary:
	var filters: Array = entry.get("filter_list", [])
	if filters.is_empty(): return {}
	if filters.size() > 1 or String(filters[0].get("type", "")) != "GlowFilter":
		push_warning("%s: live text draws only a single GlowFilter, not %s" % [entry.get("path", ""), filters])
		return {}
	return filters[0]


## One axis of a Flash blur in screen pixels: `quality` passes of Ruffle's box, which spans
## `size` pixels with whole taps inside and fractional end taps (render/wgpu/src/filters/
## blur.rs, BlurFilter::apply: radius = (size - 1) / 2, m = ceil(radius) - 1, end weight
## alpha = floor((radius - m) * 255) / 255, sum = size). Odd length, centred.
static func _glow_kernel(size: float, passes: int) -> PackedFloat32Array:
	var kernel := PackedFloat32Array([1.0])
	var full := minf(size, 255.0)
	if full <= 1.0: return kernel
	var radius := (full - 1.0) / 2.0
	var m := ceilf(radius) - 1.0
	var alpha := floorf((radius - m) * 255.0) / 255.0
	var box := PackedFloat32Array()
	box.append(alpha / full)
	for k in int(2.0 * m + 1.0): box.append(1.0 / full)
	box.append(alpha / full)
	for p in maxi(1, passes):
		var out := PackedFloat32Array()
		out.resize(kernel.size() + box.size() - 1)
		for i in kernel.size():
			for j in box.size(): out[i + j] += kernel[i] * box[j]
		kernel = out
	return kernel


## Font size for the real screen scale, so text stays sharp; the label is scaled back.
func _fit_label(rec: Dictionary) -> void:
	var label: Label = rec.label
	var f: Dictionary = rec.entry.get("text_format", {})
	var px := maxf(0.01, _px if _px > 0.0 else pixels_per_unit())
	var b: Array = f.get("local_bounds", [0, 0, 100, 20])
	var font_px := maxi(1, roundi(float(f.get("size", 12)) * px))
	label.add_theme_font_size_override("font_size", font_px)
	# Flash (Ruffle's edit_text.rs / html/layout.rs) puts the first baseline at the field's
	# top + GUTTER + the SWF font's ascent at the format's size (`ascent`, recorded from the
	# player's layout metrics), and each next line ascent + descent + leading lower. Godot's
	# Label puts it at its top + the shaped line's ascent from the exported TTF, whose
	# metrics are not the SWF font's: move the label by the difference.
	var line := TextLine.new()
	line.add_string(label.text if not label.text.is_empty() else " ", label.get_theme_font("font"), font_px)
	var top := 0.0
	var spacing := float(f.get("leading", 0)) * px
	if f.has("ascent"):
		top = float(f.ascent) - line.get_line_ascent() / px
		spacing = (float(f.ascent) + float(f.get("descent", 0)) + float(f.get("leading", 0))) * px \
			- line.get_line_ascent() - line.get_line_descent()
	label.add_theme_constant_override("line_spacing", roundi(spacing))
	var left := GUTTER + float(f.get("left_margin", 0))
	var right := GUTTER + float(f.get("right_margin", 0))
	label.position = Vector2(float(b[0]) + left, float(b[1]) + GUTTER + top)
	label.size = Vector2(float(b[2]) - float(b[0]) - left - right, float(b[3]) - float(b[1]) - 2 * GUTTER) * px
	label.scale = Vector2(1.0 / px, 1.0 / px)
	var group := label.get_parent() as CanvasGroup
	if group != null: _fit_glow(group, _glow_filter(rec.entry), px)


## The glow's kernels for the current screen scale. Ruffle scales a filter's blur with the
## stage matrix as (blur - 1) * scale + 1 (swf BlurFilter::scale_blur).
func _fit_glow(group: CanvasGroup, glow: Dictionary, px: float) -> void:
	var passes := int(glow.get("quality", 1))
	var kx := _glow_kernel((float(glow.get("blur_x", 0)) - 1.0) * px + 1.0, passes)
	var ky := _glow_kernel((float(glow.get("blur_y", 0)) - 1.0) * px + 1.0, passes)
	var material: ShaderMaterial = group.material
	material.set_shader_parameter("nx", mini(kx.size(), 64))
	material.set_shader_parameter("ny", mini(ky.size(), 64))
	material.set_shader_parameter("wx", kx)
	material.set_shader_parameter("wy", ky)
	# The group draws the glow around the text: its rect and cleared backbuffer reach past
	# the kernel (margins in local units or screen pixels, whichever is larger).
	var reach := float(maxi(kx.size(), ky.size()) / 2 + 2) * maxf(1.0, 1.0 / px)
	group.fit_margin = reach
	group.clear_margin = reach * 2.0


## The family's embedded subsets: the largest first, the others as fallbacks.
static func _font(family: String, bold: bool) -> Font:
	var key := family + ("|b" if bold else "")
	if _fonts.has(key): return _fonts[key]
	var font: Font = null
	if FileAccess.file_exists(FONTS):
		var families: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FONTS))
		var files: Array = families.get(family, [])
		var loaded: Array[Font] = []
		for file in files:
			var ff := FontFile.new()
			if WebPacks.enabled():
				ff.data = FileAccess.get_file_as_bytes(FONTS.get_base_dir().path_join(file))
				loaded.append(ff)
			elif ff.load_dynamic_font(ProjectSettings.globalize_path(FONTS.get_base_dir().path_join(file))) == OK:
				loaded.append(ff)
		if not loaded.is_empty():
			var primary: FontFile = loaded[0]
			primary.fallbacks = loaded.slice(1)
			font = primary
			if bold:
				var variation := FontVariation.new()
				variation.base_font = primary
				variation.variation_embolden = 0.6
				font = variation
	_fonts[key] = font
	return font


func _unhandled_key_input(event: InputEvent) -> void:
	if not is_open or not is_visible_in_tree(): return
	if event is InputEventKey and event.pressed and not event.echo:
		var code := FlashKeys.from_godot(event.physical_keycode if event.keycode == KEY_NONE else event.keycode)
		if code != 0: key_down.emit(code)


func _input(event: InputEvent) -> void:
	if not is_open or not is_visible_in_tree(): return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		press_count += 1
		_emit_stage_down.call_deferred(press_count)


func _emit_stage_down(press: int) -> void:
	stage_down.emit(press)


func _web_menu() -> bool:
	return packed_live() and screen_name in [
		&"title", &"menu", &"settings", &"controls", &"powerups"]


func _coalesce_web_art() -> bool:
	return live_game or _web_menu() or (screen_name == &"character" and packed_live())


func _process(delta: float) -> void:
	if atlas != null and (atlas.loading or atlas.failure != ""): prepare_atlas(&"cinema")
	_reap_tasks()
	_pump_prefetch()
	if WebPacks.enabled() and _pump_frame != Engine.get_process_frames():
		_pump_frame = Engine.get_process_frames()
		# (The loading screen is all that moves while a round's opening art is made.)
		_pump_art(Time.get_ticks_usec() + (5000 if _opening.is_empty() else 12000))
	_show_ready()
	# A screen made by input (a click) during this frame has not run a frame yet: in the
	# original, input lands between frames and the next frame is the screen's first.
	if _created_frame > 0 and Engine.get_process_frames() == _created_frame: return
	if advance_gate.is_valid() and advance_gate.call(): return
	# The comparison loop steps frames, not time: one SWF frame per Godot frame.
	_clock += 1.0 / FPS if frame_locked else delta
	while _clock >= 1.0 / FPS - 1e-6:
		_clock -= 1.0 / FPS
		frames_since_created += 1
		var t := frames_since_created - open_delay
		if t < 0: continue
		if not is_open:
			_live_static = false
			is_open = true
			visible = true
			_hits.visible = true
			opened.emit()
		_t = t
		# GameInterFace, GameBoard and GameActors drive this page through
		# setters. Catch-up ticks still advance and signal individually.
		if not _live_static or _live_pending or _apply_queued or not _clockless_game():
			_apply(_timeline_index(t))
		# A synchronous observer may modify nodes directly or re-enter.
		if _live_static and advanced.has_connections(): _live_static = false
		advanced.emit(t)


## Timeline index of one node: the screen's, or for a part from another capture its own
## loop, counted from when it was shown so that the recorded capture comes as many frames
## after showing as it did in the original.
func _local_index(rec: Dictionary, i_screen: int) -> int:
	return _capture_index(rec.entry.get("timeline_of", ""), i_screen)


## Timeline index on capture `cap`'s own loop ("" is the screen's), at screen index `i_screen`.
func _capture_index(cap: String, i_screen: int) -> int:
	if cap.is_empty(): return i_screen
	var own: Dictionary = layout.get("extra_timelines", {}).get(cap, {})
	var period: int = maxi(1, int(own.get("period", 1)))
	var since: int = _t - int(_extra_shown_at.get(cap, _t))
	if own.get("from_shown", false):
		# Recorded from the frame the part shows, through its capture, then a loop. A
		# wall-time screen's part may run some frames ahead (`shown_offset`, layout.py).
		since = maxi(0, since + int(own.get("shown_offset", 0)))
		var capture: int = int(own.capture_index)
		return since if since <= capture else capture + (since - capture) % period
	return posmod(since - int(own.get("shown_before_capture", 0)), period)


func _timeline_index(t: int) -> int:
	if _timeline.is_empty(): return 0
	var capture: int = int(_timeline.capture_index)
	var period: int = maxi(1, int(_timeline.period))
	return t if t <= capture else capture + (t - capture) % period


# ------------------------------------------------------------------ playback

func _state(rec: Dictionary, i: int):
	if rec.track_index.is_empty(): return null
	var k: int = (rec.track_index as PackedInt32Array).bsearch(i, false) - 1
	if k < 0: return []  # not yet present
	return rec.track[k] if rec.track[k] != null else []


## The clip frame a node shows at timeline index `i` (an override from `set_frame` wins).
## The track index for a record at screen index `i_screen`, after a `play_from_start`
## offset (a clip restarted on the screen clock).
func _state_index(rec: Dictionary, i_screen: int) -> int:
	var k := _restart_index(rec)
	if k >= 0: return k
	var i := _local_index(rec, i_screen)
	if rec.has("play_from"): i = maxi(0, i - int(rec.play_from))
	return i


## The replayed track index of a record restarted by `play_from_start` on a capture clock,
## or -1 when it is not restarted or its clip has played through (it then rejoins its clock).
func _restart_index(rec: Dictionary) -> int:
	var restart: Dictionary = rec.get("restart", {})
	if restart.is_empty(): return -1
	var since := maxi(0, _t - int(restart.at))
	if since >= int(restart.length): return -1
	return int(restart.from) + since


## The first capture index at or after `from` where the clip is drawn at least half its size
## now. The tip's robot shows its frame 1 while the pane is still popping in (scale 0.0004,
## matrices kept to 4 decimals): a pose taken relative to it there magnifies the rounding,
## so the first replayed frames take their pose from here (art and frames still replay).
func _full_size_index(rec: Dictionary, from: int) -> int:
	var now := absf(_global_at(rec, _local_index(rec, index)).determinant())
	var keys: PackedInt32Array = rec.track_index
	for k in keys.size():
		if keys[k] < from: continue
		var s = rec.track[k]
		if not (s is Array and s.size() >= 6): continue
		var area := absf(float(s[0]) * float(s[3]) - float(s[1]) * float(s[2]))
		if area >= 0.25 * now: return keys[k]
	return from


## The capture index where a clip first shows its frame 1 (its first present index if none).
func _first_frame_index(rec: Dictionary) -> int:
	var first := -1
	var keys: PackedInt32Array = rec.track_index
	for k in keys.size():
		var s = rec.track[k]
		if not (s is Array and s.size() > 7): continue
		if first < 0: first = keys[k]
		if int(s[7]) == 1: return keys[k]
	return maxi(first, 0)


func _shown_frame(rec: Dictionary, i: int) -> int:
	if int(rec.override) > 0: return int(rec.override)
	var s = _state(rec, i)
	return int(s[7]) if s is Array and s.size() > 7 else int(rec.frame)


func _global_at(rec: Dictionary, i: int) -> Transform2D:
	var s = _state(rec, i)
	if s is Array and s.size() >= 6:
		return Transform2D(Vector2(s[0], s[1]), Vector2(s[2], s[3]), Vector2(s[4], s[5]) + rec.offset)
	return rec.static


func _clockless_game() -> bool:
	return live_game and packed_live() and screen_name == &"game" \
		and _timeline.is_empty() and layout.get("extra_timelines", {}).is_empty() \
		and _extra_shown_at.is_empty() and not advance_gate.is_valid()


func _dirty_live(rec: Dictionary) -> void:
	rec.live_dirty = true
	_live_pending = true


## Changes made by a controller (often dozens in one handler: a clothes panel sets every
## icon) are applied once, at the end of the frame, instead of once each.
func _queue_apply(rec: Dictionary = {}) -> void:
	if _live_static:
		if rec.is_empty(): _live_static = false  # bulk edits, tracks and playback
		else: _dirty_live(rec)
	if _apply_queued: return
	_apply_queued = true
	_flush_apply.call_deferred()


func _flush_apply() -> void:
	if _apply_queued: _apply(index)


func _apply(i_screen: int) -> void:
	var nested := _applying
	_applying = true
	var reuse := _live_static and _live_pending
	_live_static = not nested and i_screen == 0 and _clockless_game()
	reuse = reuse and _live_static
	_live_pending = false
	_apply_queued = false
	index = i_screen
	var globals := {}
	var shown := {}
	for rec: Dictionary in _records:
		# Preserve display-list order. A visited parent appears in globals,
		# so all descendants inherit its new placement, frame and visibility.
		if reuse and not rec.has("live_dirty") and not globals.has(rec.parent): continue
		if _live_static:
			rec.erase("live_dirty")
			if not rec.track_index.is_empty() or rec.entry.has("timeline_of") \
					or rec.has("restart") or rec.has("play_from") or rec.has("scripts"):
				_live_static = false
		# A run-time node that never moves, changes or hides (`still`, the phone surround's
		# scenery) is placed once: it has no track, no frame and no input.
		if rec.get("still", false):
			if rec.has("still_placed"): continue
			rec.still_placed = true
		var i := _state_index(rec, i_screen)
		var s = _state(rec, i)
		var present: bool = s == null or (s is Array and s.size() > 0)
		var g: Transform2D = _global_at(rec, i) if present else rec.static
		if present and _restart_index(rec) >= 0:
			# A replayed clip stays where its clock has it now; its subtree moves as recorded
			# relative to it (the pane around it is not replayed).
			var root_rec: Dictionary = _by_path_rec.get(rec.restart.root, {})
			if not root_rec.is_empty():
				var pose := maxi(i, int(rec.restart.pose_from))
				g = _global_at(root_rec, _local_index(root_rec, i_screen)) \
					* _global_at(root_rec, pose).affine_inverse() * _global_at(rec, pose)
		var vis: bool = present and rec.shown and ((rec.visible if s == null else bool(s[6])) or rec.get("made_visible", false))
		# A clip's timeline shows different children per frame (robotMc shows robot<N> on
		# frame N+1): once the parent is sent to a frame, only that frame's children show.
		var parent_rec: Dictionary = _by_path_rec.get(rec.parent, {})
		if vis and rec.entry.has("parent_frame") and not parent_rec.is_empty():
			vis = _shown_frame(parent_rec, _state_index(parent_rec, i_screen)) == int(rec.entry.parent_frame)
		var frame: int = int(rec.frame) if s == null or not present else int(s[7])
		var parent_g: Transform2D = globals.get(rec.parent, Transform2D.IDENTITY)
		var parent_shown: bool = shown.get(rec.parent, true)
		var cached := reuse and not globals.has(rec.parent) and parent_rec.has("live_global")
		if cached:
			parent_g = parent_rec.live_global
			parent_shown = parent_rec.live_shown
		# A run-time child with no track of its own (the unlock tip's P1 head) was placed
		# where it sits with its parent settled; it moves with the parent (the pane's pop-in),
		# as a display-list child does.
		if rec.entry.get("follow_parent", false) and s == null and not parent_rec.is_empty() \
				and (cached or globals.has(rec.parent)):
			g = parent_g * (parent_rec.static as Transform2D).affine_inverse() * rec.static
		# Moved by a phone layout (C6-H1: the HUD's clips in the top bar), on top of what the
		# timeline and its controller give.
		if rec.has("phone"): g = rec.phone * g
		if _live_static:
			rec.live_global = g
			rec.live_shown = vis and parent_shown
		var node: Node2D = rec.node
		node.transform = parent_g.affine_inverse() * g
		if rec.has("shift"): node.position += rec.shift
		node.visible = vis or (present and rec.shown and not parent_shown)
		globals[rec.path] = g
		shown[rec.path] = vis and parent_shown
		# The first part of another capture to show starts that capture's own clock.
		var cap: String = rec.entry.get("timeline_of", "")
		if not cap.is_empty() and _by_path_rec.get(rec.parent, {}).get("entry", {}).get("timeline_of", "") != cap:
			if vis and parent_shown:
				# Shown later by input (a robot after its icon's click): as a screen made by
				# input (see _created_frame), its first frame is the next one. A part shown as
				# the screen opens (the unlock tip) starts with the screen, which already
				# skipped its creation frame.
				if not _extra_shown_at.has(cap): _extra_shown_at[cap] = _t + (1 if _t > 0 else 0)
			else:
				_extra_shown_at.erase(cap)
		if rec.hit != null: rec.hit.visible = vis and parent_shown
		if rec.override > 0: frame = rec.override
		if frame > 0: node.set_meta("swf_frame", frame)
		if rec.has("scripts"):
			var on_list: bool = vis and parent_shown
			if on_list and frame != int(rec.get("script_frame", -1)) and rec.scripts.has(frame):
				(rec.scripts[frame] as Callable).call_deferred()
			rec.script_frame = frame if on_list else -1
		# Recorded alpha (older timelines have none): the art carries the alpha it was
		# rendered with at the capture, so the node scales by the ratio.
		if s is Array and s.size() > 9:
			var alpha := float(s[9])
			node.set_meta("swf_alpha", alpha)
			var base := float(rec.alpha_at_capture)
			var ratio := alpha / base if base > 0.0 else alpha
			# A sequence's frames were rendered with its alpha at each frame.
			if rec.entry.get("role", "") == "sequence": ratio = 1.0
			# The art is premultiplied: colour scales with alpha, or a fade-in stays dark.
			node.modulate = Color(ratio, ratio, ratio, ratio)
		# Art is picked (and resampled) only for what shows: hidden robots and panels wait.
		if vis and parent_shown:
			_show_art(rec, i, frame)
		elif _coalesce_web_art():
			# A subsequent fit must not request an obsolete, now hidden pick.
			_waiting.erase(rec.path)
			rec.erase("want_art")
			if live_game and rec.has("next_art"): set_node_art(rec.path, rec.next_art)
	_applying = nested


func _show_art(rec: Dictionary, i: int, _frame: int) -> void:
	# (`_frame` is the clip frame the node shows at timeline index `i`)
	if rec.art.is_empty(): return
	if rec.has("live_text"):
		_switch_art(rec, -1)
		return
	if live_game and rec.has("art_key"):
		if not _waiting.has(rec.path): _switch_art(rec, 0)
		return
	if not rec.has("art_table"): rec.art_table = _art_table(rec.art)
	var table: Dictionary = rec.art_table
	var by_state: Dictionary = table.by_state
	var pick := -1
	var wanted: int = rec.override if rec.override > 0 else int(rec.get("state_frame", -1))
	# At its recorded frame a widget plays its recorded art (a sequence when it animates).
	if wanted == int(rec.frame) and rec.entry.role == "sequence": wanted = -1
	if wanted > 0:
		pick = by_state.get(wanted, -1)
		# A frame that animates at another capture (the selected robot's icon) plays that
		# capture's sequence on its clock while that capture's part shows (layout.py
		# `frame_sequences`): its latest art at or before that clock's index.
		var seq: Dictionary = table.of.get(wanted, {})
		if not seq.is_empty() and _extra_shown_at.has(seq.of):
			pick = _latest(seq, _capture_index(seq.of, index))
	if pick < 0 and rec.entry.role == "group":
		# A group widget's art is its frame art, for the frame it shows now.
		pick = by_state.get(_frame, -1)
	if pick < 0 and not table.plain.k.is_empty():
		# A sequence shows its latest art at or before this frame; a static piece its one image.
		pick = _latest(table.plain, i)
	if pick < 0:
		# A widget with no art at rest (hidden at its capture) shows its frame's art.
		pick = by_state.get(_frame, -1)
	# Finish one sample before asking for the latest timeline pick. A hover or
	# selection change supersedes it immediately, even on a slow web decoder.
	if _coalesce_web_art():
		if pick >= 0 and _waiting.has(rec.path) and rec.get("pending_state") == wanted:
			return
		rec.pending_state = wanted
	_switch_art(rec, pick)


## Lookup tables over a node's art, so a frame picks its image without scanning them all:
## `plain` (sequence frames and still pieces, by timeline index), `by_state` (clip frame ->
## its art) and `of` (clip frame -> a sequence on another capture's clock).
static func _art_table(arts: Array) -> Dictionary:
	var plain := {"i": PackedInt32Array(), "k": PackedInt32Array()}
	var by_state := {}
	var of := {}
	var order := range(arts.size())
	order.sort_custom(func(a, b): return int(arts[a].index) < int(arts[b].index) or (int(arts[a].index) == int(arts[b].index) and a < b))
	for k in order:
		var art: Dictionary = arts[k]
		if not art.has("state"):
			plain.i.append(int(art.index))
			plain.k.append(k)
		elif art.has("of"):
			var seq: Dictionary = of.get_or_add(int(art.state), {"of": art.of, "i": PackedInt32Array(), "k": PackedInt32Array()})
			seq.i.append(int(art.index))
			seq.k.append(k)
	for k in arts.size():
		if arts[k].has("state") and not arts[k].has("of"): by_state[int(arts[k].state)] = k
	return {"plain": plain, "by_state": by_state, "of": of}


## The latest art of a sorted table at or before index `i` (its first when none is).
static func _latest(table: Dictionary, i: int) -> int:
	var j: int = (table.i as PackedInt32Array).bsearch(i, false) - 1
	return table.k[maxi(j, 0)]


## Show art `pick` of a node (-1: none). Its image is resampled off the main thread: until
## it is ready the node keeps the art it shows (a sequence lags a frame), then `_process`
## swaps it in. When the resample fails, the source resampled to the screen scale (or the
## image already up) is shown instead. The comparison loop (frame-locked) resamples it at once instead.
func _switch_art(rec: Dictionary, pick: int) -> void:
	var coalesce := _coalesce_web_art()
	if coalesce: _waiting.erase(rec.path)
	rec.want_art = pick
	if pick < 0:
		if atlas != null: Atlas.clear(rec)
		if rec.get("shown_art", -1) >= 0:
			rec.sprite.visible = false
			rec.sprite.texture = null
			rec.erase("placed")
		rec.shown_art = -1
		return
	# (before the screen is fitted its scale is unknown: `_refresh_art` places the art)
	if _px <= 0.0 and not frame_locked: return
	var art: Dictionary = rec.art[pick]
	# First placement must survive the opening tick even when the shared
	# decode budget is exhausted. Subsequent samples keep the previous texture. What a
	# packed screen shows already is not made again when the cache drops it.
	if (coalesce or packed_live()) and rec.get("placed", -1) == pick \
			and is_equal_approx(rec.placed_px, _px_of(rec)):
		return
	if atlas != null and not atlas.ready:
		_waiting[rec.path] = rec
		return
	if rec.has("atlas_id") and _atlas_id(art) != rec.atlas_id: Atlas.clear(rec)
	if rec.has("phone_px") and _atlas_id(art) == "":
		_place_phone_frame(rec, pick)
		return
	# Other transition screens also need a texture on the dispatch tick.
	var first := int(rec.get("shown_art", -1)) < 0 and (_web_menu() or (
		WebPacks.enabled() and screen_name in [&"character", &"loading_map", &"pause", &"score"]))
	var state := _ensure_state(art, float(rec.get("px_scale", 1.0)), first)
	if state == &"failed":
		_live_static = false  # retry even if a previous texture is still visible
		# The resample cannot be made: keep the image already up (Flash keeps the last
		# bitmap), and with none show the source resampled on `_fit`'s grid.
		if rec.has("sprite") and rec.sprite.texture != null: return
		if rec.get("raw_key", "") == rec.get("art_key", ""): return
		rec.raw_key = rec.art_key
		if _place_raw(rec, art):
			rec.shown_art = pick
			rec.erase("placed")
			return
		# (no previous image and the source cannot be decoded: nothing is left to show)
		if rec.has("sprite") and rec.sprite.texture == null: rec.sprite.visible = false
		rec.shown_art = -1
		return
	if state != &"ready":
		_waiting[rec.path] = rec
		return
	if _place(rec, pick):
		rec.shown_art = pick
		rec.erase("raw_key")
	else:
		_waiting[rec.path] = rec  # (dropped from the cache meanwhile: made again)


## Phone pack frames are already premultiplied on the export grid. Read only the
## current sample of each sequence. The sprite owns its texture until replacement
## or screen retirement, including while the next screen is opening.
func _place_phone_frame(rec: Dictionary, pick: int) -> void:
	var art: Dictionary = rec.art[pick]
	var fit := _fit_of(art, rec.phone_px)
	var sprite := _sprite(rec)
	var previous := int(rec.get("shown_art", -1))
	if previous < 0 or rec.art[previous].file != art.file:
		var image := Image.new()
		if image.load_webp_from_buffer(FileAccess.get_file_as_bytes(art.file)) != OK \
				or image.get_size() != Vector2i(fit.w, fit.h):
			WebPacks.missing[art.file] = true
			return
		sprite.texture = _new_texture(image, art.file)
	sprite.transform = fit.transform
	sprite.self_modulate = art.get("modulate", Color.WHITE)
	sprite.visible = true
	rec.shown_art = pick
	rec.placed = pick
	rec.placed_px = _px_of(rec)


## The node's one art sprite, made when it first shows art. It draws beneath the node's
## children (as the art was laid out before them), after the screen copy of a blend.
func _sprite(rec: Dictionary) -> Sprite2D:
	if rec.has("sprite"): return rec.sprite
	var sprite := Sprite2D.new()
	sprite.name = "Art"
	sprite.set_meta("swf_art", true)
	sprite.centered = false
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	sprite.visible = false
	var blend: int = BLEND_MODES.get(String(rec.entry.get("blend_mode", "Normal")), 0)
	if blend > 0:
		# A piece that blends with what lies below it (Flash blend mode), via the screen.
		# The screen is copied right before it, so it sees everything already drawn.
		var copy := BackBufferCopy.new()
		copy.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
		copy.set_meta("swf_art", true)
		rec.node.add_child(copy)
		rec.node.move_child(copy, 0)
		var shader := ShaderMaterial.new()
		shader.shader = BLEND_SHADER
		shader.set_shader_parameter("mode", blend)
		sprite.material = shader
	else:
		sprite.material = _normal_material()
	var content := _content(rec, rec.node)
	content.add_child(sprite)
	content.move_child(sprite, (1 if blend > 0 else 0) + _under_count(content))
	rec.sprite = sprite
	if rec.has("color_offset"): _offset_material(rec)
	return sprite


## Put art `k` (its image ready) on the node's sprite, at the screen scale.
func _place(rec: Dictionary, k: int) -> bool:
	var sprite := _sprite(rec)
	var px := _px_of(rec)
	if sprite.texture != null and int(rec.get("placed", -1)) == k and is_equal_approx(float(rec.get("placed_px", -1.0)), px):
		sprite.visible = true
		return true
	var art: Dictionary = rec.art[k]
	var id := _atlas_id(art)
	if id != "":
		atlas.place(rec, art, id)
		rec.placed = k
		rec.placed_px = px
		return true
	if atlas != null: Atlas.clear(rec)
	var fit := _fit_of(art, px)
	var image := _cached(fit.key)
	if image == null:
		if not frame_locked: _request(art.file, fit, true, get_instance_id())
		return false
	sprite.texture = _texture_of(image, art.file) if share_textures else _new_texture(image, art.file)
	sprite.transform = fit.transform
	sprite.self_modulate = art.get("modulate", Color.WHITE)
	sprite.visible = true
	rec.placed = k
	rec.placed_px = px
	return true


## `share_textures`: the texture made once for a cached image (kept in its metadata, so it
## goes when the cache drops the image).
static func _new_texture(image: Image, file: String) -> ImageTexture:
	if image_probe.is_valid(): image_probe.call("texture", file)
	return ImageTexture.create_from_image(image)


## Share one texture per cached image when the playground opts in.
static func _texture_of(image: Image, file := "") -> ImageTexture:
	if image.has_meta(&"shared_texture"):
		return image.get_meta(&"shared_texture")
	var texture := _new_texture(image, file)
	image.set_meta(&"shared_texture", texture)
	return texture


## The source art as a last resort (`_switch_art` when its resample failed and no image is
## up): resampled to `_fit`'s w×h with Lanczos, exactly like `_make`, so the fallback looks
## like a resampled frame instead of a 3× texture. False when it cannot be decoded.
func _place_raw(rec: Dictionary, art: Dictionary) -> bool:
	var source := _decode(art.file)
	if source == null: return false
	var px := _px_of(rec)
	var fit := _fit_of(art, px)
	var image := source
	var pad_before: Vector2 = fit.pads[0]
	var pad_after: Vector2 = fit.pads[1]
	if pad_before != Vector2.ZERO or pad_after != Vector2.ZERO:
		var size := Vector2i(source.get_width() + int(pad_before.x + pad_after.x),
			source.get_height() + int(pad_before.y + pad_after.y))
		image = Image.create_empty(size.x, size.y, false, source.get_format())
		image.blit_rect(source, Rect2i(Vector2i.ZERO, source.get_size()), Vector2i(pad_before))
	if int(fit.w) != image.get_width() or int(fit.h) != image.get_height():
		if image_probe.is_valid(): image_probe.call("resize", art.file)
		image.resize(int(fit.w), int(fit.h), Image.INTERPOLATE_LANCZOS)
	var sprite := _sprite(rec)
	sprite.texture = _new_texture(image, art.file)
	sprite.transform = fit.transform
	sprite.self_modulate = art.get("modulate", Color.WHITE)
	sprite.visible = true
	return true


## Nodes waiting for an image: each shows its wanted art as soon as it is ready.
func _show_ready() -> void:
	if atlas != null and not atlas.ready: return
	if _waiting.is_empty(): return
	# The web pump runs on this thread. Once requested urgently, another
	# waiter for that exact fit is pending too. Never cache a placement.
	var pending := {}
	var share := live_game and packed_live()
	for path in _waiting.keys():
		var rec: Dictionary = _waiting[path]
		var pick: int = rec.get("want_art", -1)
		if pick < 0:
			_waiting.erase(path)
			_switch_art(rec, pick)
			continue
		if rec.get("shown_art", -1) == pick and not _coalesce_web_art():
			_waiting.erase(path)
			continue
		var art: Dictionary = rec.art[pick]
		if share and art.has("fit") and is_equal_approx(art.fit_px, _px_of(rec)) and pending.has(art.fit.key):
			continue
		if _ensure_state(art, float(rec.get("px_scale", 1.0))) == &"pending":
			if share and art.has("fit"): pending[art.fit.key] = true
		else:
			_waiting.erase(path)
			_switch_art(rec, pick)
			if live_game and rec.has("next_art") and not _waiting.has(path):
				set_node_art(path, rec.next_art)


# ------------------------------------------------------------------ art

func _manifest() -> Dictionary:
	var file := PACK % screen_name
	if not FileAccess.file_exists(file): return {}
	var manifest := _manifest_of(screen_name)
	if manifest.get("golden_sha256", "") != layout.source.golden_sha256:
		push_warning("original pack for %s was rendered from another golden; re-run the converter" % screen_name)
	return manifest


func _add_piece_art(rec: Dictionary, manifest: Dictionary) -> void:
	var entry: Dictionary = rec.entry
	var path: String = rec.path
	var capture: int = int(_timeline.get("capture_index", 0))
	if entry.role == "piece" and (entry.effective_visible or entry.has("first_visible")):
		var piece = manifest.get("pieces", {}).get(path)
		if piece is Dictionary:
			_add_art(rec, piece, int(piece.get("index", capture)), -1)
		elif entry.effective_visible:
			_add_outline(rec, entry.get("render_bounds", entry.get("stage_bounds", [])))
	elif entry.role == "sequence":
		var frames = manifest.get("sequences", {}).get(path)
		if frames is Dictionary:
			if WebPacks.enabled() and manifest.get("phone_sequences", {}).has(path):
				rec.phone_px = float(manifest.phone_sequences[path])
			for key in _by_number(frames): _add_art(rec, frames[key], int(key), -1)
		else:
			_add_outline(rec, entry.get("render_bounds", entry.get("stage_bounds", [])))
	# Art per clip frame: recorded hover/press states, and every frame of a widget.
	for source in ["states", "frames"]:
		var by_frame = manifest.get(source, {}).get(path)
		if by_frame is Dictionary:
			for frame in by_frame: _add_art(rec, by_frame[frame], int(by_frame[frame].get("index", capture)), int(frame))
	# A widget frame that plays as a sequence on another capture's clock (`frame_sequences`):
	# each image is indexed on that capture's timeline. The widget itself is on this
	# screen's timeline, so the art undoes its transform at the capture.
	var frame_seqs = manifest.get("frame_sequences", {}).get(path)
	if frame_seqs is Dictionary:
		for frame in frame_seqs:
			var seq: Dictionary = frame_seqs[frame]
			for key in seq.frames:
				var art := _add_art(rec, seq.frames[key], int(key), int(frame))
				if art.is_empty(): continue
				art["of"] = String(seq.capture)
				art["at"] = _global_at(rec, capture)


## A sequence's frame keys in number order: the packs are written that way, so sorting them,
## the slow part of building a page, is only for one that is not.
static func _by_number(frames: Dictionary) -> Array:
	var keys := frames.keys()
	var last := -1
	for key: String in keys:
		if int(key) < last:
			keys.sort_custom(func(a, b): return int(a) < int(b))
			break
		last = int(key)
	return keys


## One rendered image of a piece. It was rendered in stage space at timeline `at`: its sprite
## undoes the node's transform at that frame, so later motion of the node carries the art.
## The image is decoded and resampled only when the art is first shown (or by `warm`).
func _add_art(rec: Dictionary, piece: Dictionary, at: int, state: int) -> Dictionary:
	# The screen's own pack, or another screen's when the art comes from its capture (the
	# picked robot's head, rendered once on the score screen and placed on both end screens).
	if _pack_dir.is_empty(): _pack_dir = WebPacks.path((PACK % screen_name).get_base_dir()) + "/"
	var file: String = _pack_dir + piece.file
	if piece.get("pack") is String: file = WebPacks.path(("res://original/screens/" + String(piece.pack)).path_join(piece.file))
	elif file.contains(".."): file = WebPacks.path(file)
	if atlas == null and not WebPacks.enabled() and not FileAccess.file_exists(file): return {}
	var size: Array = piece.get("pixel_size", [])
	var art := {"file": file, "scale": float(piece.scale), "index": at,
		"size": Vector2(size[0], size[1]) if size.size() == 2 else Vector2.ZERO,
		# Rendered where another capture placed the node (record_screen.py panels): that matrix.
		"at": _matrix(piece.at) if piece.get("at") is Array else _global_at(rec, at),
		"origin": Vector2(piece.pixel_origin[0], piece.pixel_origin[1]) / float(piece.scale) + rec.offset,
		"pixel_origin": Vector2(piece.pixel_origin[0], piece.pixel_origin[1])}
	if screen_name == &"game" and not piece.has("pack") and (atlas != null or atlas_url != ""):
		art.source_piece = piece.duplicate(true)
		# GameSurround copies Cinema's stage floor and supplies its capture
		# matrix. Keep that inverse on art.at, outside the source identity.
		if rec.get("parent") == "/surround/floor" and piece.get("at") == layout.board.container_matrix:
			art.source_piece.erase("at")
	if state > 0: art["state"] = state
	if state <= 0 and rec.entry.has("art_index"): art["modulate"] = _undo_art_alpha(rec, at)
	rec.art.append(art)
	art_loaded += 1
	return art


## A still piece rendered away from the capture (layout.py `art_index`: its group was faded
## out there) carries its chain's alpha at that frame, while `_apply` scales each node of the
## chain by its alpha relative to the capture: the sprite undoes the difference.
func _undo_art_alpha(rec: Dictionary, at: int) -> Color:
	var fix := 1.0
	var r := rec
	var cap: String = rec.entry.get("timeline_of", "")
	while not r.is_empty() and String(r.entry.get("timeline_of", "")) == cap:
		var s = _state(r, at)
		if s is Array and s.size() > 9 and float(s[9]) > 0.0:
			var base := float(r.alpha_at_capture)
			fix *= (base if base > 0.0 else 1.0) / float(s[9])
		r = _by_path_rec.get(r.parent, {})
	return Color(fix, fix, fix, fix)


## Apply initData after fit on the dispatch tick. Keep the recorded timeline
## at its initial index and let the deferred refresh warm later frames as usual.
func present_opening() -> void:
	_live_static = false
	if not packed_live(): return
	_px = pixels_per_unit()
	_apply(index)


func _refresh_art() -> void:
	if live_game and atlas_url != "" and has_meta("board"): prepare_atlas(get_meta("board").set_id)
	_px = pixels_per_unit()
	for rec: Dictionary in _records:
		if rec.has("label"): _fit_label(rec)
	for rec: Dictionary in _records:
		if int(rec.get("want_art", -1)) >= 0: _switch_art(rec, rec.want_art)
	# Resample the rest of this screen's art in the background, entrances first, so later
	# frames and other robots show without waiting.
	if atlas == null and not frame_locked and not _warm_started:
		_warm_started = true
		if not WebPacks.enabled(): warm(screen_name, _px, get_instance_id())
		elif is_inside_tree(): _plan_fill()


## Whether the art's image is ready at the screen scale, or being resampled, or cannot be:
## `ready`, `pending` (a background resample is on its way) or `failed` (the source could not
## be decoded: `_switch_art` falls back to it unscaled or to the image already shown). When
## frame-locked it resamples at once instead (the comparison loop needs every frame drawn).
func _ensure_state(art: Dictionary, px_scale := 1.0, first := false) -> StringName:
	if atlas != null:
		if not atlas.ready: return &"pending"
		if _atlas_id(art) != "": return &"ready"
	var px := (_px if _px > 0.0 else pixels_per_unit()) * px_scale
	if art.size == Vector2.ZERO:
		# (no recorded pixel size: read it from the image)
		var source := _decode(art.file)
		if source == null: return &"failed"
		art.size = Vector2(source.get_width(), source.get_height())
	var fit := _fit_of(art, px)
	if _has_cached(fit.key): return &"ready"
	if _is_failed(fit.key, get_instance_id()): return &"failed"
	if _web_menu() and WebPacks.missing.has(art.file) and not FileAccess.file_exists(art.file):
		return &"failed"
	# Title prewarms menu art. Consume that job here instead of decoding it twice.
	if first: _background_jobs.erase(fit.key)
	if frame_locked or first:
		_make(art.file, fit.w, fit.h, fit.pads, fit.key, get_instance_id())
		if _has_cached(fit.key): return &"ready"
		return &"failed"
	_request(art.file, fit, true, get_instance_id())
	return &"pending"


## How art shows at screen scale `px`: the resampled size, its cache key, and the sprite
## transform (stage units per texture pixel; the rounded size keeps the exact extent).
static func _fit_of(art: Dictionary, px: float) -> Dictionary:
	if art.has("fit") and is_equal_approx(float(art.fit_px), px): return art.fit
	var fit := _fit(art.file, art.pixel_origin, art.size, art.scale, px)
	var origin: Vector2 = art.origin - (fit.pads[0] as Vector2) / art.scale
	fit.transform = (art.at as Transform2D).affine_inverse() * Transform2D(0.0, fit.unit, 0.0, origin)
	art.fit = fit
	art.fit_px = px
	return fit


static func _fit(file: String, pixel_origin: Vector2, size: Vector2, scale: float, px: float) -> Dictionary:
	var pads := _pads(pixel_origin, size, scale, px)
	var padded: Vector2 = size + pads[0] + pads[1]
	var w := maxi(1, roundi(padded.x * px / scale))
	var h := maxi(1, roundi(padded.y * px / scale))
	return {"key": "%s|%d|%d|%s|%s" % [file, w, h, pads[0], pads[1]], "w": w, "h": h, "pads": pads,
		"unit": Vector2(padded.x / scale / w, padded.y / scale / h)}


## Transparent source pixels to add before ([0]) and after ([1]) a piece, per axis, so its
## resampled texels fall on the screen's pixel grid: a piece rendered at 3× starts on a
## third of a stage unit, which at 1× would sit between screen pixels and be blurred by
## the texture filter. Exact where 3×/px is whole (1×, 3×); nearest otherwise.
static func _pads(pixel_origin: Vector2, size: Vector2, scale: float, px: float) -> Array:
	var before := Vector2.ZERO
	var after := Vector2.ZERO
	var count := int(ceil(scale / maxf(px, 0.001) - 0.0001))
	for axis in 2:
		var best := INF
		for p in count:
			var at := (pixel_origin[axis] - p) * px / scale
			var off := absf(at - roundf(at))
			if off < best - 0.0001:
				best = off
				before[axis] = p
		best = INF
		for q in count:
			var extent := (size[axis] + before[axis] + q) * px / scale
			var off := absf(extent - roundf(extent))
			if off < best - 0.0001:
				best = off
				after[axis] = q
	return [before, after]


## The premultiplied 3× image of a piece file (not kept: see `_image`).
static func _decode(file: String) -> Image:
	if image_probe.is_valid(): image_probe.call("decode", file)
	# (the pack's art is PNG: a missing or non-image file is refused before the loader logs)
	var stream := FileAccess.open(file, FileAccess.READ)
	if stream:
		var magic := stream.get_buffer(8)
		stream.close()
		if magic.size() < 8 or magic[0] != 0x89 or magic[1] != 0x50 or magic[2] != 0x4e or magic[3] != 0x47:
			return null
		var image := WebPacks.image(file)
		if image:
			# Premultiplied alpha, so resampling does not bleed the black of transparent pixels
			# into edges (dark fringes on thin lines).
			image.premultiply_alpha()
			return image
	return null


## The 3× image of a piece a hit area tests, decoded once and kept (hit areas only: every
## piece at 3× would take over a gigabyte).
static func _image(file: String) -> Image:
	_cache_lock.lock()
	var image: Image = _sources.get(file)
	_cache_lock.unlock()
	if image != null: return image
	image = _decode(file)
	if image == null: return null
	_cache_lock.lock()
	_sources[file] = image
	_cache_lock.unlock()
	return image


## Shared by the offline phone export and the original runtime sampler.
static func _resample(source: Image, w: int, h: int, pads: Array, file := "") -> Image:
	var image: Image
	if pads[0] != Vector2.ZERO or pads[1] != Vector2.ZERO:
		var before: Vector2 = pads[0]
		var size := Vector2i(Vector2(source.get_width(), source.get_height()) + before + (pads[1] as Vector2))
		image = Image.create_empty(size.x, size.y, false, source.get_format())
		image.blit_rect(source, Rect2i(0, 0, source.get_width(), source.get_height()), Vector2i(before))
	else:
		image = source
	if w != image.get_width() or h != image.get_height():
		if image_probe.is_valid(): image_probe.call("resize", file)
		image.resize(w, h, Image.INTERPOLATE_LANCZOS)
	return image


## Resample a piece file to w×h with its pads, into the cache (any thread). `owner` is the
## screen whose request made the resample, so a failure is cleared with that screen.
static func _make(file: String, w: int, h: int, pads: Array, key: String, owner := 0) -> void:
	if WebPacks.enabled() and not FileAccess.file_exists(file):
		# Missing art is a failure, not an invisible node waiting forever: record it,
		# ask for the round's art packs, and let a later retry show the picture.
		_queued.erase(key)
		_cache_lock.lock()
		_failed[key] = file
		var missing_owners: Dictionary = _failed_owners.get_or_add(key, {})
		missing_owners[owner] = true
		if _failed_order.size() > FAILED_LIMIT:
			var old: String = _failed_order.pop_front()
			_failed.erase(old)
			_failed_owners.erase(old)
		_failed_order.append(key)
		_cache_lock.unlock()
		if not WebPacks.missing.has(file):
			WebPacks.missing[file] = true
			if WebPacks.active != null: WebPacks.active.art_missing.emit(file)
		return
	var source := _decode(file) if not _cancel_warm else null
	if source:
		var image := _resample(source, w, h, pads, file)
		_cache_put(key, image)
	elif not _cancel_warm:
		# (a request that cannot be made: nodes waiting for it keep their image or show the
		# source; `_is_failed` warns once per source file, and the record is kept per owner)
		_cache_lock.lock()
		if not _failed.has(key):
			_failed[key] = file
			_failed_order.append(key)
		var owners: Dictionary = _failed_owners.get_or_add(key, {})
		owners[owner] = true
		while _failed_order.size() > FAILED_LIMIT:
			var old: String = _failed_order.pop_front()
			_failed.erase(old)
			_failed_owners.erase(old)
		_cache_lock.unlock()
	_cache_lock.lock()
	_queued.erase(key)
	_cache_lock.unlock()


## The cached bytes the pinned set holds (pins still queued take none yet).
static func _pinned_bytes_locked() -> int:
	var total := 0
	for key in _pinned:
		var image: Image = _resized.get(key)
		if image != null: total += image.get_data_size()
	return total


## Evict pinned art beyond PIN_BUDGET, least recently shown first, but the current robots'
## four direction clips (PIN_PRIORITY_LAST) only after every other pinned image.
static func _trim_pinned_locked() -> void:
	# (The pinned set cannot exceed the whole cache, so below the pinned cap there is
	# nothing to trim: a round pins its images before they are cached.)
	var limit := 24 * 1024 * 1024 if WebPacks.enabled() else PIN_BUDGET
	if _resized_bytes <= limit: return
	var pinned_bytes := _pinned_bytes_locked()
	if pinned_bytes <= limit: return
	for priority in [PIN_PRIORITY_NORMAL, PIN_PRIORITY_LAST]:
		var i := 0
		while pinned_bytes > limit and i < _resized_order.size():
			var key: String = _resized_order[i]
			if not _pinned.has(key) or int(_pinned[key]) != priority:
				i += 1
				continue
			var image: Image = _resized[key]
			_resized_order.remove_at(i)
			_resized_bytes -= image.get_data_size()
			pinned_bytes -= image.get_data_size()
			_resized.erase(key)
			_pinned.erase(key)


## Resampled art, shared by every build of every screen (returning to a screen reuses it),
## least recently shown dropped first beyond ART_BUDGET bytes. The pinned set is capped
## separately (PIN_BUDGET), so it can never keep the whole cache above its budget.
static func _cache_put(key: String, image: Image) -> void:
	_cache_lock.lock()
	if not _resized.has(key):
		_resized[key] = image
		_resized_order.append(key)
		_resized_bytes += image.get_data_size()
		_trim_pinned_locked()
		# Least recently shown first, but never a pinned image (the round's prefetch): the
		# clip a turn or ride change shows must stay ready.
		var i := 0
		while _resized_bytes > (WEB_ART_BUDGET if WebPacks.enabled() else ART_BUDGET) and i < _resized_order.size():
			var old: String = _resized_order[i]
			if _pinned.has(old) or _next_page.has(old):
				i += 1
				continue
			_resized_order.remove_at(i)
			_resized_bytes -= (_resized[old] as Image).get_data_size()
			_resized.erase(old)
	_cache_lock.unlock()


static func _has_cached(key: String) -> bool:
	_cache_lock.lock()
	var has := _resized.has(key)
	_cache_lock.unlock()
	return has


## Whether `key` is a known failure; `owner` claims it, so tearing another screen down does
## not forget a live screen's failure.
static func _is_failed(key: String, owner := 0) -> bool:
	_cache_lock.lock()
	var failed := _failed.has(key)
	var file: String = _failed.get(key, "") if failed else ""
	if failed:
		var owners: Dictionary = _failed_owners.get_or_add(key, {})
		owners[owner] = true
	_cache_lock.unlock()
	if failed and not file.is_empty(): _warn_failed(file)
	return failed


## One warning per source file for the whole process (not cleared with a screen).
static func _warn_failed(file: String) -> void:
	# (the same source can arrive through a `..` path and its normalized form)
	var key := file.simplify_path()
	_cache_lock.lock()
	if _warned.has(key):
		_cache_lock.unlock()
		return
	_warned[key] = true
	_cache_lock.unlock()
	push_warning("could not resample %s: the pack file is missing or not an image" % file)


static func _cached(key: String) -> Image:
	_cache_lock.lock()
	var image: Image = _resized.get(key)
	if image != null:
		_resized_order.erase(key)
		_resized_order.append(key)
	_cache_lock.unlock()
	return image


## Resample one piece in the background (once, however often it is asked for).
static func _request(file: String, fit: Dictionary, urgent: bool, owner := 0) -> void:
	_cache_lock.lock()
	var known: bool = _queued.has(fit.key) or _resized.has(fit.key)
	if not known: _queued[fit.key] = true
	_cache_lock.unlock()
	if WebPacks.enabled() and urgent and _background_jobs.has(fit.key):
		_background_jobs.erase(fit.key)
		known = false
	if known: return
	if WebPacks.enabled():
		var job := {"file": file, "fit": fit, "key": fit.key, "owner": owner}
		if urgent: _visible_jobs.append(job)
		else: _background_jobs[fit.key] = job
		return
	var w: int = fit.w
	var h: int = fit.h
	var pads: Array = fit.pads
	var key: String = fit.key
	_warm_tasks.append(WorkerThreadPool.add_task(func(): _make(file, w, h, pads, key, owner), urgent))


## Resample a screen's art for screen scale `px` in a background thread, in timeline order
## (what shows first, first), up to part of the cache budget so warming never pushes out
## art in use. Called for the next screen while another shows, and by each screen for
## its own remaining art.
static func warm(screen: StringName, px: float, owner := 0) -> void:
	var file := PACK % screen
	if not FileAccess.file_exists(file) or px <= 0.0: return
	var manifest := _manifest_of(screen)
	var base := WebPacks.path(file.get_base_dir())
	var jobs := []
	for piece in manifest.get("pieces", {}).values(): jobs.append([int(piece.get("index", 0)), piece])
	for source in ["states", "frames"]:
		for by_frame in manifest.get(source, {}).values():
			for piece in by_frame.values(): jobs.append([int(piece.get("index", 0)), piece])
	for path in manifest.get("sequences", {}):
		var frames: Dictionary = manifest.sequences[path]
		for at in frames: jobs.append([int(at), frames[at]])
	for by_frame in manifest.get("frame_sequences", {}).values():
		for seq in by_frame.values():
			for at in seq.frames: jobs.append([int(at), seq.frames[at]])
	jobs.sort_custom(func(a, b): return a[0] < b[0])
	_warm_tasks.append(WorkerThreadPool.add_task(func():
		for job in jobs:
			if _cancel_warm: return
			_cache_lock.lock()
			var full := _resized_bytes > ART_BUDGET * 3 / 4
			_cache_lock.unlock()
			if full: return
			var piece: Dictionary = job[1]
			var size: Array = piece.get("pixel_size", [])
			if size.size() != 2: continue
			var path: String = base.path_join(piece.file)
			var fit := _fit(path, Vector2(piece.pixel_origin[0], piece.pixel_origin[1]), Vector2(size[0], size[1]),
				float(piece.scale), px)
			_cache_lock.lock()
			var known: bool = _queued.has(fit.key) or _resized.has(fit.key)
			if not known: _queued[fit.key] = true
			_cache_lock.unlock()
			if not known: _make(path, fit.w, fit.h, fit.pads, fit.key, owner), false))


## Queue, behind what shows now, the still pieces that page `screen` shows on its first
## frame, at the size `fit` will give them in a window of `size`. `live` is the screen showing
## now: its frames make the images and its end drops those not made. Needs the page's pack.
static func warm_opening(screen: StringName, live: Node2D, size: Vector2, covered: bool) -> void:
	if not packed_live(): return
	var pieces: Dictionary = _manifest_of(screen).get("pieces", {})
	var page := layout_of(screen)
	var viewport := live.get_viewport()
	var placed := _page_transform(size, covered, viewport)
	var px := placed.get_scale().x * viewport.get_final_transform().get_scale().x
	var enlarged := px
	if covered: enlarged *= _cover_factor(placed.affine_inverse() * Rect2(Vector2.ZERO, size))
	var base := (PACK % screen).get_base_dir()
	var shown := {}
	var backdrop := {}
	_next_page = {}
	_next_owner = live.get_instance_id()
	drop_ahead()
	_ahead_screen = screen
	# Beside a round's pinned art a quarter of the cache still turns over.
	_cache_lock.lock()
	var room := mini(WEB_ART_BUDGET / 2, WEB_ART_BUDGET * 3 / 4 - _pinned_bytes_locked())
	_cache_lock.unlock()
	var leading := true  # still among the stage-covering clips at the bottom (`background_paths`)
	for entry: Dictionary in page.nodes:
		var path: String = entry.path
		var parent: String = entry.parent
		if parent == page.screen_root:
			leading = leading and _covers_stage(entry)
			backdrop[path] = leading
		else:
			backdrop[path] = backdrop.get(parent, false)
		var track: Array = entry.get("track", [])
		var on: bool = entry.effective_visible
		if not track.is_empty():
			# The state on the first frame (`_state` at index 0); none: not on the stage yet.
			var state = track[0][1] if int(track[0][0]) <= 0 else null
			on = state is Array and state.size() > 6 and bool(state[6])
		shown[path] = on and shown.get(parent, true) and not entry.get("initially_hidden", false)
		var piece: Dictionary = pieces.get(path, {})
		var pixels: Array = piece.get("pixel_size", [])
		if not shown[path] or entry.role != "piece" or pixels.size() != 2: continue
		var file := WebPacks.path(base.path_join(piece.file))
		if not FileAccess.file_exists(file): continue
		var fit := _fit(file, Vector2(piece.pixel_origin[0], piece.pixel_origin[1]), Vector2(pixels[0], pixels[1]),
			float(piece.scale), enlarged if covered and backdrop[path] else px)
		if _next_page.has(fit.key): continue
		room -= int(fit.w) * int(fit.h) * 4
		if room < 0: break
		_next_page[fit.key] = true
		_request(file, fit, false, live.get_instance_id())


## Packed builds: make art on the main thread up to the time `until`. What shows comes first,
## then this round's requests, the live screens' next two seconds, and the page that comes
## next. A screen whose own art never stops (the menu) gives that page every second frame once
## its first second is over.
func _pump_art(until: int) -> void:
	var yields := _next_owner == get_instance_id() and _pump_frame % 2 == 0 and frames_since_created > FPS
	while Time.get_ticks_usec() < until:
		var job := _take_job(true) if yields else {}
		if job.is_empty() and yields and not _build_ahead(until): continue
		if job.is_empty() and not _visible_jobs.is_empty(): job = _visible_jobs.pop_front()
		if job.is_empty(): job = _take_job(false)
		if job.is_empty(): job = _take_fill()
		if job.is_empty(): job = _take_job(true)
		if not job.is_empty(): _make(job.file, job.fit.w, job.fit.h, job.fit.pads, job.key, job.owner)
		elif _build_ahead(until): return


## The first background job that is, or is not, an image of the page that comes next.
static func _take_job(next_page: bool) -> Dictionary:
	for key in _background_jobs:
		if _next_page.has(key) != next_page: continue
		var job: Dictionary = _background_jobs[key]
		_background_jobs.erase(key)
		return job
	return {}


## The next image a live screen's animation comes to, if it is near.
static func _take_fill() -> Dictionary:
	for fill in _fills:
		var now: int = instance_from_id(fill.owner).index
		while not fill.made.is_empty() and fill.made[0][0] <= now: fill.bytes -= fill.made.pop_front()[1]
		while fill.at <= now + WEB_FILL_AHEAD and fill.bytes < WEB_ART_BUDGET / 2:
			var row: Array = fill.rows.get(fill.at, [])
			if fill.next >= row.size():
				fill.at += 1
				fill.next = 0
				continue
			var piece: Dictionary = row[fill.next]
			fill.next += 1
			var size: Array = piece.get("pixel_size", [])
			var file: String = fill.base.path_join(piece.file).simplify_path()
			if size.size() != 2 or not FileAccess.file_exists(file): continue
			var fit := _fit(file, Vector2(piece.pixel_origin[0], piece.pixel_origin[1]),
				Vector2(size[0], size[1]), float(piece.scale), fill.px)
			if _queued.has(fit.key) or _failed.has(fit.key): continue
			if fill.at > now:
				var bytes := int(fit.w) * int(fit.h) * 4
				fill.made.append([fill.at, bytes])
				fill.bytes += bytes
			if _cached(fit.key) != null: continue  # and now the last to be dropped
			return {"file": file, "fit": fit, "key": fit.key, "owner": fill.owner}
	return {}


## Packed builds: the screen's art by the timeline index it first shows at, for `_take_fill`.
func _plan_fill() -> void:
	var manifest := _manifest_of(screen_name)
	var rows := {}
	for path in manifest.get("pieces", {}):
		var piece: Dictionary = manifest.pieces[path]
		# A still that shows is there from the start: its own index is when it was rendered.
		var shows: bool = _by_path_rec.has(path) and _by_path_rec[path].entry.effective_visible
		rows.get_or_add(0 if shows else int(piece.get("index", 0)), []).append(piece)
	for source in ["states", "frames"]:
		for by_frame in manifest.get(source, {}).values():
			for piece in by_frame.values(): rows.get_or_add(int(piece.get("index", 0)), []).append(piece)
	for path in manifest.get("sequences", {}):
		if manifest.get("phone_sequences", {}).has(path): continue
		var frames: Dictionary = manifest.sequences[path]
		for at in frames: rows.get_or_add(int(at), []).append(frames[at])
	for by_frame in manifest.get("frame_sequences", {}).values():
		for seq in by_frame.values():
			for at in seq.frames: rows.get_or_add(int(at), []).append(seq.frames[at])
	_drop_fill()
	_fills.append({"owner": get_instance_id(), "px": _px, "rows": rows, "at": 0, "next": 0, "made": [], "bytes": 0,
		"base": WebPacks.path((PACK % screen_name).get_base_dir())})


func _drop_fill() -> void:
	for i in range(_fills.size() - 1, -1, -1):
		if _fills[i].owner == get_instance_id(): _fills.remove_at(i)


## Collect finished background tasks (each must be waited for once).
static func _reap_tasks() -> void:
	var running: Array[int] = []
	for task in _warm_tasks:
		if WorkerThreadPool.is_task_completed(task): WorkerThreadPool.wait_for_task_completion(task)
		else: running.append(task)
	_warm_tasks = running


## Stop background work and wait for it before the program exits.
static func finish_warming() -> void:
	_cancel_warm = true
	for task in _warm_tasks: WorkerThreadPool.wait_for_task_completion(task)
	_warm_tasks.clear()
	if _actors_task >= 0:
		# Always join the parse. A parse that never ends would also hang exit; accepted:
		# it is a bounded file read, and only a broken task could outlive it.
		WorkerThreadPool.wait_for_task_completion(_actors_task)
		_actors_task = -1
	_cancel_warm = false


func _add_outline(rec: Dictionary, bounds: Array) -> void:
	if bounds.size() != 4: return
	# A Line2D, not a draw callback: plain data, so a history snapshot restores it as drawn
	# (a lambda would keep drawing through the node it captured).
	var outline := Line2D.new()
	outline.name = "Placeholder"
	outline.set_meta("swf_art", true)
	outline.transform = (rec.static as Transform2D).affine_inverse()
	var x0: float = bounds[0]
	var y0: float = bounds[1]
	var x1: float = bounds[2]
	var y1: float = bounds[3]
	outline.points = PackedVector2Array([Vector2(x0, y0), Vector2(x1, y0), Vector2(x1, y1), Vector2(x0, y1)])
	outline.closed = true
	outline.width = 1.0
	outline.default_color = Color(1, 1, 1, 0.35)
	rec.node.add_child(outline)


# ------------------------------------------------------------------ input

## A hit area tested against the art itself, as Flash tests a clip's shapes rather than
## its bounding box: a point counts where the shown art is at least half opaque.
class HitArea extends Button:
	var screen: Node2D
	var rec: Dictionary

	func _has_point(point: Vector2) -> bool:
		if not Rect2(Vector2.ZERO, size).has_point(point): return false
		# A TextField is hit anywhere in its box (Flash tests its bounds, not its glyphs).
		if rec.entry.get("kind", "") == "text": return true
		var shown: int = rec.get("shown_art", -1)
		var art: Dictionary = rec.art[shown] if shown >= 0 else {}
		# A controller's widget is hit on its recorded frame's shape: other frames may show
		# parts that take no mouse (ClothesPanel's info panel, `mouseEnabled = false`), which
		# would cover the neighbouring icons.
		if rec.entry.has("widget_frames"):
			for candidate: Dictionary in rec.art:
				if int(candidate.get("state", -1)) == int(rec.entry.get("frame", 1)): art = candidate
		if art.is_empty(): return true  # no art (outline placeholder): the bounds decide
		var stage := position + point
		# A phone layout moved the button and its area (C6-H1): back to where its art was drawn.
		if rec.has("phone"): stage = (rec.phone as Transform2D).affine_inverse() * stage
		# The art was rendered in stage space at its render frame; buttons do not move. An
		# imported node's art comes from another screen at another place (`hit_origin`).
		var origin: Vector2 = art.get("hit_origin", art.origin)
		var pixel: Vector2 = ((stage - origin) * float(art.scale)).floor()
		var id: String = screen._atlas_id(art)
		if id != "" and screen.atlas.store.data.index.masks.has(art.source_piece.file):
			return screen.atlas.store.data.hit(id, Vector2i(pixel))
		var image: Image = screen._image(art.file)
		# An unknown hit (no mask and no source image) is not a click anywhere.
		if image == null: return false
		if pixel.x < 0 or pixel.y < 0 or pixel.x >= image.get_width() or pixel.y >= image.get_height():
			return false
		return image.get_pixelv(Vector2i(pixel)).a >= 0.5


func _hit(rec: Dictionary) -> Button:
	var entry: Dictionary = rec.entry
	var bounds: Array = entry.stage_bounds
	var hit := HitArea.new()
	hit.screen = self
	hit.rec = rec
	hit.name = String(entry.name).split("@")[0] if entry.has("name") else _node_name(entry.path)
	hit.flat = true
	hit.focus_mode = Control.FOCUS_NONE
	for style in ["normal", "hover", "pressed", "disabled", "focus"]:
		hit.add_theme_stylebox_override(style, StyleBoxEmpty.new())
	# The area covers every state's art (a hovered button may draw larger than at rest).
	# (A moved node's stage_bounds are already shifted by layout.py's owner edit.)
	var area := Rect2(Vector2(bounds[0], bounds[1]), Vector2(bounds[2] - bounds[0], bounds[3] - bounds[1]))
	# Not a sequence's frames: they follow the clip's recorded motion (the unlock tip flying in).
	for art: Dictionary in rec.art:
		if entry.role == "sequence" and not art.has("state"): continue
		# A controller's widget is hit on its recorded frame's shape (see HitArea).
		if entry.has("widget_frames") and int(art.get("state", -1)) != int(entry.get("frame", 1)): continue
		if art.size != Vector2.ZERO:
			var origin: Vector2 = art.get("hit_origin", art.origin)
			area = area.merge(Rect2(origin, art.size / art.scale))
	hit.position = area.position
	hit.size = area.size
	hit.set_meta("swf_art", true)
	hit.set_meta("swf_hit", entry.path)
	var act := StringName(entry.action)
	var states: Dictionary = entry.get("states", {})
	if states.get("kind", "") == "button":
		# The frames the original shows (recorded by record_screen.py states).
		# Bound methods, not lambdas: a history snapshot tells bound arguments apart but not
		# what a lambda captured, so a restored button could fire another button's lambda.
		# The record is found from its node: a bound record would be compared (and restored)
		# by content, as a copy that is no longer the screen's.
		var node: Node2D = rec.node
		hit.mouse_entered.connect(_hit_state.bind(node, states.get("hover")))
		hit.mouse_exited.connect(_hit_state.bind(node, null))
		hit.button_down.connect(_hit_state.bind(node, states.get("press")))
		hit.button_up.connect(_hit_released.bind(node, states.get("hover"), hit))
	if layout.get("controller") != null:
		# The address relative to the screen root: several panels each have an `icon1`.
		var instance := _relative(entry.path)
		hit.mouse_entered.connect(_hit_event.bind(instance, &"over"))
		hit.mouse_exited.connect(_hit_event.bind(instance, &"out"))
		hit.button_down.connect(_hit_event.bind(instance, &"down"))
		hit.button_up.connect(_hit_event.bind(instance, &"up"))
		hit.pressed.connect(_hit_event.bind(instance, &"click"))
	elif states.get("acts_on", "release") == "press":
		hit.button_down.connect(_hit_action.bind(act))
	else:
		hit.pressed.connect(_hit_action.bind(act))
	return hit


## A button hit's state frame on the record of `node`.
func _hit_state(node: Node2D, frame) -> void:
	for rec: Dictionary in _records:
		if rec.node == node:
			_state_frame(rec, frame)
			return


## A button hit's release: the hover frame while the pointer is still on it.
func _hit_released(node: Node2D, hover, hit: Control) -> void:
	_hit_state(node, hover if hit.is_hovered() else null)


## A controller screen's mouse event on instance `instance` (see SwfEvents).
func _hit_event(instance: String, kind: StringName) -> void:
	if WebPacks.enabled() and screen_name == &"character" and kind == &"click":
		var icon := instance.get_file()
		if icon.begins_with("robotIcon") and icon != "robotIcon0" and not WebPacks.mounted.has(icon):
			if not await WebPacks.active.prepare([icon]): return
			if not is_inside_tree(): return
	mouse_event.emit(instance, kind)


func _hit_action(act: StringName) -> void:
	action.emit(act)


func _state_frame(rec: Dictionary, frame) -> void:
	if frame == null or int(frame) == int(rec.entry.get("states", {}).get("rest", -1)):
		rec.erase("state_frame")
	else:
		rec["state_frame"] = int(frame)
	_queue_apply(rec)


# ------------------------------------------------------------------ helpers

func _background_colour() -> Color:
	var bg = layout.stage.get("background")
	if bg is Array and bg.size() >= 3: return Color8(int(bg[0]), int(bg[1]), int(bg[2]))
	return Color.WHITE


static func _matrix(m: Array) -> Transform2D:
	return Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))


func has_instance(instance: String) -> bool:
	return _by_name.has(instance)


## A path relative to the screen root, in instance names (`@depth` segments kept as is).
func _relative(path: String) -> String:
	var root: String = layout.get("screen_root", "")
	if not path.begins_with(root + "/"): return ""
	var parts := path.substr(root.length() + 1).split("/")
	for k in parts.size(): parts[k] = parts[k].split("@")[0] if not parts[k].begins_with("@") else parts[k]
	return "/".join(parts)


## Layout nodes are named `swf_<segment>` so hit areas can carry the plain instance names.
static func _node_name(path: String) -> String:
	return ("swf_" + path.rsplit("/", true, 1)[-1].replace("@", "d")).validate_node_name()
