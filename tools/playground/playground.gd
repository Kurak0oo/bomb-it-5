extends Control
## Dev-only compare playground: loads a tools/compare/cases case through the same CaseRunner the
## comparison uses, then lets a person pause, step and play the real game frame by frame. The
## stage is the comparison's 700×510 SubViewport, drawn scaled to fit (or at 1× / 2×); a compare
## capture is the pause point.
## (The viewport lives under a plain host node and its texture is painted by the container: a
## SubViewport parented directly by a SubViewportContainer does not register GUI roots for the
## runner's `push_input`. Mouse and key input over the stage are pushed into it here.)
## Development only: it is not part of any export and the export presets do not include it.
##
## Run it with `tools/playground.sh [--case NAME] [--capture NAME]`, or directly:
## `godot --path . res://tools/playground/playground.tscn -- --case NAME --capture NAME`.
## `--capture` stops at that capture's drawn frame; without it the whole case replays.
##
## Layout: the side bar holds the case, capture and click tool (fixed) above the plugins'
## collapsible sections (scrolling); under the stage, the timeline (captures as markers, the
## playhead at the runner's frame) and the transport row.
##
## The case keeps running under the playground: the runner pauses at the loaded frame
## (`CaseRunner.pause_frame`) and stepping on resumes it, so the case's own later keys and
## fixtures still happen at their frames, as in the comparison. Past the case's last action,
## steps are plain frames. Going back (−1, −10, the timeline, ⏮ Capture) replays the case from
## the start and pauses at the target: the replay is deterministic, so any frame is the one the
## comparison reaches (a trace tick T is frame start + T + 1).
##
## Changes made by hand since the load go into the journal with the runner frame they happened
## at: keys and clicks sent to the game, and every plugin action recorded with
## `record_action(kind, args)` (the plugin registers how to redo it with
## `register_action(kind, callable)`). Going back and stepping forward again redo them at their
## frames, so the replayed round is the one the person made. A new change drops the journal's
## later entries (a new branch, as an undo history does). Loading a case clears the journal.
## Input that arrives while frames are being stepped (during play) is held and sent when the
## step ends, at a frame boundary, so it is journalled at exactly the frame it reached the game.
## Game input that arrives while a case is loading or replaying is dropped: it would change the
## replay.
##
## Shortcuts (never the game's keys): K play/pause, L / Shift+L step 1 / 10, J / Shift+J back
## 1 / 10, Home back to the capture. Other keys go to the game while the mouse is over the stage
## (or after a click on it).
##
## Click tool: Game (clicks go to the game), Inspect, Move player, Place pickup. A tool other
## than Game makes the overlay take the click and emits `stage_clicked(tool, stage_point)`.
##
## Plugins (tools/playground/<name>.gd, `extends Node`) are optional. Each is instanced when
## present and gets `setup(playground)`; it can read and drive the playground through:
##   app, game() (the running Game or null), viewport, overlay (700×510 stage units, above the
##   stage), stage_view, side_panel, plugin_box, add_section(title, open) (a collapsible group in
##   plugin_box; returns its content VBox), runner, case_name, capture_name, case_data(),
##   capture_frames, trace_spans, journal, click_tool, note(text), record_action(kind, args),
##   register_action(kind, callable);
##   signals case_loaded(case_name, capture_name), stepped(frame), stage_clicked(tool, point),
##   click_tool_changed(tool);
##   func step(n), func seek(frame), func set_playing(on: bool), func set_click_tool(tool),
##   func load_case(case, capture, hooks).
## Plugins are loaded by path (see PLUGINS), so a checkout without their .godot cache still parses.

const CaseRunnerScript := preload("res://tools/compare/case_runner.gd")
const GameScript := preload("res://scripts/game.gd")
const SwfScreen := preload("res://scripts/ui/swf_screen.gd")
const MAIN_SCENE := preload("res://scenes/main.tscn")

const STAGE_SIZE := Vector2(700, 510)
const CASES_DIR := "res://tools/compare/cases"
const SAVE_PATH := "user://playground-save.json"
const PLUGINS := ["res://tools/playground/diff_panel.gd", "res://tools/playground/inspector.gd",
	"res://tools/playground/overlays.gd", "res://tools/playground/spawn_panel.gd",
	"res://tools/playground/reference_peek.gd"]
const SPEEDS := [["Speed 0.25×", 0.25], ["Speed 0.5×", 0.5], ["Speed 1×", 1.0], ["Speed 2×", 2.0], ["Speed 4×", 4.0]]
const ZOOMS := [["Zoom: fit", 0.0], ["Zoom 1×", 1.0], ["Zoom 2×", 2.0]]

enum { CLICK_GAME, CLICK_INSPECT, CLICK_MOVE, CLICK_PLACE }
const CLICK_TOOLS := ["Game input", "Inspect", "Move player here", "Place pickup here"]

const ACCENT := Color(0.45, 0.68, 1.0)
const PANEL := Color(0.14, 0.15, 0.18)
const SECTION := Color(0.18, 0.19, 0.23)
const MUTED := Color(0.62, 0.65, 0.7)

signal case_loaded(case_name: String, capture_name: String)
signal stepped(frame: int)
signal stage_clicked(tool: int, point: Vector2)
signal click_tool_changed(tool: int)

@onready var side_panel: VBoxContainer = $Layout/SideBar/SideColumn/SideScroll/SideMargin/side_panel
@onready var plugin_box: VBoxContainer = $Layout/SideBar/SideColumn/SideScroll/SideMargin/side_panel/plugin_box
@onready var stage_area: Control = $Layout/StageColumn/Stage
@onready var stage_frame: Control = $Layout/StageColumn/Stage/stage_frame
@onready var stage_view: SubViewportContainer = $Layout/StageColumn/Stage/stage_frame/stage_view
@onready var viewport: SubViewport = $Layout/StageColumn/Stage/stage_frame/stage_view/ViewportHost/viewport
@onready var stage_texture: TextureRect = $Layout/StageColumn/Stage/stage_frame/stage_view/stage_texture
@onready var overlay: Control = $Layout/StageColumn/Stage/stage_frame/overlay
@onready var case_option: OptionButton = $Layout/SideBar/SideColumn/RunMargin/run_box/case_option
@onready var capture_option: OptionButton = $Layout/SideBar/SideColumn/RunMargin/run_box/capture_row/capture_option
@onready var load_button: Button = $Layout/SideBar/SideColumn/RunMargin/run_box/capture_row/load_button
@onready var click_option: OptionButton = $Layout/SideBar/SideColumn/RunMargin/run_box/click_row/click_option
@onready var status_label: Label = $Layout/SideBar/SideColumn/RunMargin/run_box/status_label
@onready var title_label: Label = $Layout/SideBar/SideColumn/RunMargin/run_box/title
@onready var timeline = $Layout/StageColumn/Transport/TransportMargin/TransportBox/timeline
@onready var frame_label: Label = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/frame_label
@onready var to_capture_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/to_capture
@onready var back_ten_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/back_ten
@onready var back_one_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/back_one
@onready var step_one_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/step_one
@onready var step_ten_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/step_ten
@onready var play_button: Button = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/play
@onready var speed_option: OptionButton = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/speed_option
@onready var zoom_option: OptionButton = $Layout/StageColumn/Transport/TransportMargin/TransportBox/actions/zoom_option

## The app instanced from the main scene in the stage viewport (the comparison does the same).
var app: Node = null
## Replays the loaded case; null until a case is loaded.
var runner = null
var case_name := ""
var capture_name := ""
var speed := 1.0
## Stage scale: 0 fits the stage to its area, otherwise a fixed factor.
var zoom := 0.0
var click_tool := CLICK_GAME
## The loaded case's capture frames by name (the runner frame each capture is taken at).
var capture_frames: Dictionary = {}
## Frames in the whole loaded case.
var total_frames := 0
## The loaded case's traces: [{name, start, ticks}]; tick T's scene is at frame start + T + 1.
var trace_spans: Array = []
## Changes made by hand since the load: [{frame, kind, args}] in the order they were made.
var journal: Array[Dictionary] = []

var _handlers: Dictionary = {}
var _replaying := false
## Game input held while frames were being stepped; sent when the step ends (see the notes).
var _pending_input: Array[InputEvent] = []

var _cases: Array[Dictionary] = []
var _loading := false
var _playing := false
var _stepping := false
var _stage_clicked := false
var _accum := 0.0
var _label_clock := 0.0
var _previous_frame_locked := false
var _previous_capture_clock := false
var _note := ""


func _ready() -> void:
	# The comparison's static hooks (tools/compare/godot_capture.gd): screens follow the stepped
	# frames and the round host is stepped by the capture, not by the window's clock.
	_previous_frame_locked = SwfScreen.frame_locked
	_previous_capture_clock = GameScript.capture_clock
	SwfScreen.frame_locked = true
	GameScript.capture_clock = true
	theme = _build_theme()
	title_label.add_theme_font_size_override("font_size", 16)
	title_label.add_theme_color_override("font_color", ACCENT)
	status_label.add_theme_color_override("font_color", MUTED)
	frame_label.add_theme_color_override("font_color", MUTED)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.gui_input.connect(_on_overlay_input)
	# The shared CaseRunner pushes mouse/key events straight into the stage. A SubViewport
	# parented directly by a SubViewportContainer does not register its GUI roots for
	# `push_input` (Godot handles its input from the container instead), so the stage keeps the
	# viewport under a plain Node and paints its texture in this container.
	viewport.handle_input_locally = true
	stage_texture.texture = viewport.get_texture()
	stage_area.resized.connect(_layout_stage)

	_scan_cases()
	_build_options()
	case_option.item_selected.connect(_on_case_selected)
	capture_option.item_selected.connect(_on_capture_selected)
	load_button.pressed.connect(func() -> void: load_case())
	to_capture_button.pressed.connect(back_to_capture)
	back_ten_button.pressed.connect(func() -> void: step_back(10))
	back_one_button.pressed.connect(func() -> void: step_back(1))
	step_one_button.pressed.connect(func() -> void: step(1))
	step_ten_button.pressed.connect(func() -> void: step(10))
	play_button.pressed.connect(func() -> void: set_playing(not _playing))
	speed_option.item_selected.connect(func(index: int) -> void: speed = float(speed_option.get_item_metadata(index)))
	zoom_option.item_selected.connect(func(index: int) -> void:
		zoom = float(zoom_option.get_item_metadata(index))
		_layout_stage())
	click_option.item_selected.connect(func(index: int) -> void: set_click_tool(index))
	timeline.seek_requested.connect(func(frame: int) -> void: seek(frame))
	if not _cases.is_empty():
		case_option.select(0)
		case_name = String(_cases[0].name)
		_fill_captures(_cases[0].data)
		capture_name = ""
	await _replace_app()
	_setup_plugins()
	_layout_stage.call_deferred()
	_refresh_label()
	_apply_args.call_deferred()


func _process(delta: float) -> void:
	_label_clock -= delta
	if _label_clock <= 0.0:
		_label_clock = 0.1
		_refresh_label()
	if not _playing or _loading or runner == null:
		return
	_accum += delta * 35.0 * speed
	if _stepping:
		_accum = minf(_accum, 4.0)
		return
	# At most four frames per window frame: a slow draw must not make play sprint to catch up.
	var frames := mini(int(_accum), 4)
	if frames <= 0:
		return
	_accum -= frames
	_advance(frames)


## The round host of the loaded app, or null while the title screen (or no app) runs.
func game():
	if app == null or not is_instance_valid(app):
		return null
	var running = app.get("game")
	if running == null or not is_instance_valid(running):
		return null
	return running


## Step N frames through the shared runner; manual stepping pauses playback.
func step(n: int) -> void:
	if runner == null or _loading:
		return
	set_playing(false)
	await _settle()
	await _advance(n)


## Go back N frames (a replay from the capture at or before the target; see the class notes).
func step_back(n: int) -> void:
	if runner == null:
		return
	await seek(int(runner.frame) - n)


## Back to the frame of the capture the case was loaded to (or the first capture).
func back_to_capture() -> void:
	if runner == null:
		return
	var target := int(capture_frames.get(capture_name, -1))
	if target < 0 and not capture_frames.is_empty():
		target = int(capture_frames.values().min())
	if target >= 0:
		await seek(target)


## Go to `target`: forward by stepping, back by replaying the case from the start and pausing
## there (the case's own keys and fixtures replay with it, and the journal is redone).
func seek(target: int) -> void:
	if runner == null or _loading or case_name.is_empty():
		return
	set_playing(false)
	# Let a step in flight (play) end first, or the step below would be dropped.
	await _settle()
	if runner == null or _loading:
		return
	target = clampi(target, 0, maxi(total_frames, int(runner.frame)))
	if target >= int(runner.frame):
		await _advance(target - int(runner.frame))
		return
	# Pause at the earliest journalled frame up to the target, so it can be redone there.
	var start := target
	for entry in journal:
		start = mini(start, int(entry.frame))
	var keep_capture := capture_name
	await _load(case_name, keep_capture, {}, start)
	if runner == null:
		return
	# The capture the case was loaded to stays the one ⏮ Capture returns to.
	capture_name = keep_capture
	_sync_options()
	_stepping = true
	_apply_journal_at(int(runner.frame))
	_stepping = false
	if target > int(runner.frame):
		await _advance(target - int(runner.frame))
	var redone := journal.filter(func(entry): return int(entry.frame) <= target).size()
	note("replayed the case to frame %d%s" % [int(runner.frame),
		"" if journal.is_empty() else ", redoing %d of %d changes made by hand" % [redone, journal.size()]])


func set_playing(on: bool) -> void:
	_playing = on and runner != null and not _loading
	if not _playing:
		_accum = 0.0
	play_button.text = "Pause" if _playing else "Play"


func set_click_tool(tool: int) -> void:
	click_tool = clampi(tool, 0, CLICK_TOOLS.size() - 1)
	if click_option.selected != click_tool:
		click_option.select(click_tool)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE if click_tool == CLICK_GAME else Control.MOUSE_FILTER_STOP
	overlay.mouse_default_cursor_shape = Control.CURSOR_ARROW if click_tool == CLICK_GAME else Control.CURSOR_CROSS
	click_tool_changed.emit(click_tool)


## One line under the case picker, for what the last action did (cleared on the next load).
func note(text: String) -> void:
	_note = text
	status_label.text = text


## Journal a change made by hand at the current frame (see the class notes). Plugins call this
## after doing the change; nothing is recorded while the journal itself is being redone.
func record_action(kind: String, args: Array = []) -> void:
	if _replaying or _loading or runner == null:
		return
	var frame := int(runner.frame)
	var later := journal.filter(func(entry): return int(entry.frame) > frame).size()
	if later > 0:
		journal = journal.filter(func(entry): return int(entry.frame) <= frame)
		note("a new change at frame %d dropped %d later change(s)" % [frame, later])
	journal.append({"frame": frame, "kind": kind, "args": args})


## How to redo a journalled `kind`: `callable.callv(args)`.
func register_action(kind: String, callable: Callable) -> void:
	_handlers[kind] = callable


## The loaded case's data, or {}.
func case_data() -> Dictionary:
	var entry := _find_case(case_name)
	return entry.get("data", {})


## Load a compare case and stop at `p_capture`'s drawn frame (an empty capture runs the whole
## case). With neither argument, the current `case_name`/`capture_name` are used. `hooks` may
## carry `on_capture` and `on_trace_tick` Callables for the runner (the diff panel's replay).
func load_case(p_case = null, p_capture = null, hooks: Dictionary = {}) -> void:
	if _loading:
		return
	journal.clear()
	await _load(p_case, p_capture, hooks)


## Load the case and pause at `pause_at` (a frame), else at `p_capture`'s frame, else run it
## to the end. The runner keeps the case running while paused, so stepping on replays the
## case's own later actions.
func _load(p_case, p_capture, hooks: Dictionary, pause_at := -1) -> void:
	if _loading:
		return
	var target := case_name if p_case == null else String(p_case)
	var cap := capture_name if p_capture == null else String(p_capture)
	var entry := _find_case(target)
	if entry.is_empty():
		push_error("playground: no compare case named %s" % target)
		return
	_loading = true
	set_playing(false)
	_pending_input.clear()
	var previous = runner
	runner = null
	while _stepping:
		await get_tree().process_frame
	if previous != null:
		previous.cancel()
	await _replace_app()
	case_name = String(entry.name)
	capture_name = cap if _has_capture(entry.data, cap) else ""
	_sync_options()
	_read_case_frames(entry.data)
	note("loading %s%s…" % [case_name, (" to " + capture_name) if not capture_name.is_empty() else ""])
	var active = CaseRunnerScript.new(get_tree(), viewport)
	runner = active
	if pause_at >= 0:
		active.pause_frame = pause_at
	elif not capture_name.is_empty():
		active.pause_frame = int(capture_frames[capture_name])
	if hooks.has("on_capture"):
		active.on_capture = hooks.on_capture
	if hooks.has("on_trace_tick"):
		active.on_trace_tick = hooks.on_trace_tick
	_refresh_label()
	var restore := _fast_replay(true)
	# Not awaited: `run` stays suspended at each pause until `resume_to`.
	active.run(entry.data)
	await _wait_runner(active)
	_fast_replay(false, restore)
	_loading = false
	note("")
	_refresh_label()
	case_loaded.emit(case_name, capture_name)


## The stage's rect in this window's coordinates.
func stage_rect_global() -> Rect2:
	return stage_frame.get_global_transform() * Rect2(Vector2.ZERO, STAGE_SIZE)


## A window point in stage units.
func to_stage(global_point: Vector2) -> Vector2:
	return stage_frame.get_global_transform().affine_inverse() * global_point


## A collapsible group in the side panel: a header button over a padded content box (returned).
func add_section(title: String, open := true) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.name = "Section" + title.replace(" ", "")
	var style := StyleBoxFlat.new()
	style.bg_color = SECTION
	style.set_corner_radius_all(6)
	style.set_content_margin_all(0)
	panel.add_theme_stylebox_override("panel", style)
	plugin_box.add_child(panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	panel.add_child(column)
	var header := Button.new()
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.toggle_mode = true
	header.button_pressed = open
	header.add_theme_color_override("font_color", ACCENT)
	header.add_theme_color_override("font_pressed_color", ACCENT)
	header.add_theme_color_override("font_hover_pressed_color", ACCENT)
	header.add_theme_font_size_override("font_size", 14)
	column.add_child(header)
	var margin := MarginContainer.new()
	for side in ["left", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	margin.add_theme_constant_override("margin_top", 2)
	column.add_child(margin)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 6)
	margin.add_child(content)
	var update := func(on: bool) -> void:
		header.text = ("▾  " if on else "▸  ") + title
		margin.visible = on
	header.toggled.connect(update)
	update.call(open)
	return content


func _advance(frames: int) -> void:
	if runner == null or _stepping or frames <= 0:
		return
	_stepping = true
	var active = runner
	var goal := int(active.frame) + frames
	# Stop at each journalled frame on the way and redo what was done there.
	while runner == active and int(active.frame) < goal:
		var next := goal
		for entry in journal:
			var at := int(entry.frame)
			if at > int(active.frame) and at < next:
				next = at
		if active.running:
			# The case is still replaying: let it run its own actions up to `next`.
			active.resume_to(next)
			await _wait_runner(active)
		if runner == active and not active.running and int(active.frame) < next:
			# Past the case's last action: plain frames.
			await active.step(next - int(active.frame))
		if runner != active:
			break
		_apply_journal_at(int(active.frame))
	_stepping = false
	# A load may have replaced the runner while the step awaited the next frame.
	if runner == active:
		_flush_pending_input()
		stepped.emit(active.frame)
	_refresh_label()


## Until no step is in flight.
func _settle() -> void:
	while _stepping:
		await get_tree().process_frame


## Send game input to the stage and journal it at the current frame. While frames are being
## stepped the frame is not settled, so the event is held until the step ends; while a case
## loads or replays it is dropped.
func _send_to_game(event: InputEvent) -> void:
	if _loading or runner == null:
		return
	if _stepping:
		_pending_input.append(event)
		return
	viewport.push_input(event)
	var key := event as InputEventKey
	if event is InputEventMouseButton or (key != null and not key.echo):
		record_action("input", [event.duplicate()])


func _flush_pending_input() -> void:
	var held := _pending_input
	_pending_input = []
	for event in held:
		_send_to_game(event)


## Until the runner pauses or the case ends.
func _wait_runner(active) -> void:
	while active.running and not active.is_paused:
		await get_tree().process_frame


func _apply_journal_at(frame: int) -> void:
	_replaying = true
	for entry in journal:
		if int(entry.frame) != frame:
			continue
		if String(entry.kind) == "input":
			viewport.push_input((entry.args[0] as InputEvent).duplicate())
		elif _handlers.has(entry.kind):
			(_handlers[entry.kind] as Callable).callv(entry.args)
	_replaying = false


## While a case replays, draw as fast as the machine can: the round follows the stepped frames
## (`Game.capture_clock`), not the window's clock, so the replay reaches the same state.
func _fast_replay(on: bool, restore: Dictionary = {}) -> Dictionary:
	if on:
		var before := {"max_fps": Engine.max_fps, "vsync": DisplayServer.window_get_vsync_mode()}
		Engine.max_fps = 0
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		return before
	if not restore.is_empty():
		Engine.max_fps = int(restore.max_fps)
		DisplayServer.window_set_vsync_mode(int(restore.vsync))
	return {}


func _replace_app() -> void:
	if is_instance_valid(app):
		viewport.remove_child(app)
		app.queue_free()
		app = null
		await get_tree().process_frame
	# The comparison starts with no SharedObject; the playground likewise starts with no save.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	app = MAIN_SCENE.instantiate()
	if "save_path" in app:
		app.save_path = SAVE_PATH
	viewport.add_child(app)
	await get_tree().process_frame


## Capture frames and trace spans from the case's own steps (the frames the runner counts).
func _read_case_frames(case: Dictionary) -> void:
	capture_frames = {}
	var captures: Array = []
	var traces: Array = []
	var frame := 0
	trace_spans = traces
	for action in case.get("actions", []):
		if not action is Dictionary:
			continue
		var words := String(action.get("godot_command", action.get("command", ""))).split(" ", false)
		if words.size() == 2 and words[0] == "step":
			frame += int(words[1])
		if action.has("capture"):
			capture_frames[String(action.capture)] = frame
			captures.append({"name": String(action.capture), "frame": frame})
		if action.has("trace"):
			traces.append({"name": String(action.trace), "start": frame, "ticks": int(action.ticks)})
			frame += int(action.ticks)
	total_frames = frame
	timeline.set_case(total_frames, captures, traces)


func _layout_stage() -> void:
	if stage_area == null:
		return
	var area := stage_area.size
	var scale_factor := zoom
	if scale_factor <= 0.0:
		scale_factor = maxf(minf((area.x - 24.0) / STAGE_SIZE.x, (area.y - 24.0) / STAGE_SIZE.y), 0.25)
	stage_frame.scale = Vector2(scale_factor, scale_factor)
	var drawn := STAGE_SIZE * scale_factor
	stage_frame.position = Vector2(maxf((area.x - drawn.x) * 0.5, 0.0), maxf((area.y - drawn.y) * 0.5, 0.0))
	var whole := is_equal_approx(scale_factor, roundf(scale_factor))
	stage_texture.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if whole else CanvasItem.TEXTURE_FILTER_LINEAR


func _build_theme() -> Theme:
	var built := Theme.new()
	built.default_font_size = 13
	var side := StyleBoxFlat.new()
	side.bg_color = PANEL
	built.set_stylebox("panel", "PanelContainer", side)
	for type in ["Button", "OptionButton"]:
		for state in ["normal", "hover", "pressed", "disabled", "focus"]:
			var box := StyleBoxFlat.new()
			box.bg_color = {"normal": Color(0.24, 0.26, 0.31), "hover": Color(0.3, 0.33, 0.39),
				"pressed": Color(0.2, 0.32, 0.5), "disabled": Color(0.2, 0.21, 0.24),
				"focus": Color(0, 0, 0, 0)}[state]
			if state == "focus":
				box.border_color = ACCENT
				box.set_border_width_all(1)
				box.draw_center = false
			box.set_corner_radius_all(4)
			box.content_margin_left = 10
			box.content_margin_right = 10
			box.content_margin_top = 5
			box.content_margin_bottom = 5
			built.set_stylebox(state, type, box)
	return built


func _scan_cases() -> void:
	var dir := DirAccess.open(CASES_DIR)
	if dir == null:
		push_error("playground: cannot open %s" % CASES_DIR)
		return
	var files: Array[String] = []
	for file in dir.get_files():
		if file.ends_with(".json"):
			files.append(file)
	files.sort()
	for file in files:
		var data = JSON.parse_string(FileAccess.get_file_as_string(CASES_DIR.path_join(file)))
		if data is Dictionary:
			_cases.append({"name": String(data.get("name", file.get_basename())), "file": file, "data": data})
	_cases.sort_custom(func(a, b): return String(a.name) < String(b.name))
	for entry in _cases:
		case_option.add_item(String(entry.name))


func _find_case(target: String) -> Dictionary:
	var file := target.get_file()
	for entry in _cases:
		if String(entry.name) == target or String(entry.file) == file \
				or String(entry.file).get_basename() == file.get_basename():
			return entry
	return {}


func _has_capture(case: Dictionary, capture: String) -> bool:
	if capture.is_empty():
		return true
	for action in case.get("actions", []):
		if action is Dictionary and String(action.get("capture", "")) == capture:
			return true
	return false


func _fill_captures(case: Dictionary) -> void:
	capture_option.clear()
	capture_option.add_item("(whole case)")
	for action in case.get("actions", []):
		if action is Dictionary and action.has("capture"):
			capture_option.add_item(String(action.capture))
	capture_option.select(0)


func _sync_options() -> void:
	for index in _cases.size():
		if String(_cases[index].name) == case_name:
			case_option.select(index)
			_fill_captures(_cases[index].data)
			break
	var selected := 0
	for index in capture_option.item_count:
		if index > 0 and capture_option.get_item_text(index) == capture_name:
			selected = index
			break
	if selected == 0:
		capture_name = ""
	capture_option.select(selected)


func _build_options() -> void:
	for entry in SPEEDS:
		speed_option.add_item(String(entry[0]))
		speed_option.set_item_metadata(speed_option.item_count - 1, float(entry[1]))
	speed_option.select(2)
	speed = 1.0
	for entry in ZOOMS:
		zoom_option.add_item(String(entry[0]))
		zoom_option.set_item_metadata(zoom_option.item_count - 1, float(entry[1]))
	zoom_option.select(0)
	for label in CLICK_TOOLS:
		click_option.add_item(label)
	click_option.select(CLICK_GAME)


func _setup_plugins() -> void:
	for path in PLUGINS:
		if not ResourceLoader.exists(path):
			continue
		var script = load(path)
		if script == null:
			continue
		var plugin = script.new()
		if not plugin is Node:
			push_warning("playground: %s does not extend Node" % path)
			continue
		add_child(plugin)
		if plugin.has_method("setup"):
			plugin.setup(self)


func _apply_args() -> void:
	var args := OS.get_cmdline_user_args()
	var wanted := _arg(args, "--case")
	if wanted.is_empty():
		return
	case_name = wanted
	capture_name = _arg(args, "--capture")
	load_case()


func _refresh_label() -> void:
	var frame: int = int(runner.frame) if runner != null else 0
	timeline.set_frame(frame)
	var tick := "-"
	var running = game()
	if running != null:
		var state = running.get("state")
		if state is Dictionary and not state.is_empty():
			tick = str(int(running.get_snapshot().get("tick", 0)))
	var where := ""
	var nearest := ""
	var nearest_frame := -1
	for name in capture_frames:
		var at := int(capture_frames[name])
		if at <= frame and at > nearest_frame:
			nearest = name
			nearest_frame = at
	if not nearest.is_empty():
		where = "  ·  %s%s" % [nearest, "" if frame == nearest_frame else " +%d" % (frame - nearest_frame)]
	var of_total := (" / %d" % total_frames) if total_frames > 0 else ""
	var by_hand := ("  ·  %d by hand" % journal.size()) if not journal.is_empty() else ""
	frame_label.text = "frame %d%s  ·  tick %s%s%s" % [frame, of_total, tick, where, by_hand]
	var busy := _loading or runner == null
	for button in [to_capture_button, back_ten_button, back_one_button, step_one_button, step_ten_button, play_button]:
		button.disabled = busy


func _on_case_selected(index: int) -> void:
	if index < 0 or index >= _cases.size():
		return
	case_name = String(_cases[index].name)
	capture_name = ""
	_fill_captures(_cases[index].data)


func _on_capture_selected(index: int) -> void:
	capture_name = "" if index <= 0 else capture_option.get_item_text(index)


func _on_overlay_input(event: InputEvent) -> void:
	if click_tool == CLICK_GAME:
		return
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if mouse.button_index == MOUSE_BUTTON_LEFT and mouse.pressed:
			stage_clicked.emit(click_tool, mouse.position)
			overlay.accept_event()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and _shortcut(event as InputEventKey):
		get_viewport().set_input_as_handled()
		return
	var over_stage := stage_rect_global().has_point(get_global_mouse_position())
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if mouse.pressed:
			_stage_clicked = stage_rect_global().has_point(mouse.position)
	if event is InputEventMouse and click_tool == CLICK_GAME and viewport != null and over_stage:
		# Clicks and hovers over the stage go to the game, in stage units.
		var forwarded := event.duplicate() as InputEventMouse
		var point := to_stage((event as InputEventMouse).position)
		forwarded.position = point
		forwarded.global_position = point
		if forwarded is InputEventMouseButton:
			_send_to_game(forwarded)
		else:
			# Hover is not journalled and does not change the round: send it straight away.
			viewport.push_input(forwarded)
		return
	if event is InputEventKey and viewport != null:
		if _stage_clicked or over_stage:
			_send_to_game(event.duplicate())
			get_viewport().set_input_as_handled()


## J/K/L/Home drive the transport (none is a game key); true when the event was one.
func _shortcut(key: InputEventKey) -> bool:
	if key.echo and key.keycode != KEY_J and key.keycode != KEY_L:
		return false
	if key.ctrl_pressed or key.meta_pressed or key.alt_pressed:
		return false
	if get_viewport().gui_get_focus_owner() is LineEdit:
		return false
	match key.keycode:
		KEY_K:
			if key.pressed:
				set_playing(not _playing)
			return true
		KEY_L:
			if key.pressed:
				step(10 if key.shift_pressed else 1)
			return true
		KEY_J:
			if key.pressed:
				step_back(10 if key.shift_pressed else 1)
			return true
		KEY_HOME:
			if key.pressed:
				back_to_capture()
			return true
	return false


func _arg(args: PackedStringArray, flag: String) -> String:
	var index := args.find(flag)
	return args[index + 1] if index >= 0 and index + 1 < args.size() else ""


func _exit_tree() -> void:
	_playing = false
	if runner != null:
		runner.cancel()
	runner = null
	# Restore the static hooks the comparison owns (`godot_capture.gd` does the same on exit).
	SwfScreen.frame_locked = _previous_frame_locked
	GameScript.capture_clock = _previous_capture_clock
