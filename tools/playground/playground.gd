extends Control
## Dev-only playground: runs the real game frame by frame inside the comparison's 700×510
## SubViewport, drawn scaled to fit (or at 1× / 2×), with a full history of the session.
## (The viewport lives under a plain host node and its texture is painted by the container: a
## SubViewport parented directly by a SubViewportContainer does not register GUI roots for the
## runner's `push_input`. Mouse and key input over the stage are pushed into it here.)
## Development only: it is not part of any export and the export presets do not include it.
##
## Run it with `tools/playground.sh [--seed N] [--case NAME] [--capture NAME] [--session FILE]`,
## or directly: `godot --path . res://tools/playground/playground.tscn -- --case NAME ...`.
## `--session FILE --print-digest` opens a saved session headless, prints
## `SESSION: opened|failed frame N digest D` and quits.
##
## Two modes, never mixed; the side bar's Free play / Compare tabs switch between them:
## - Free play (the default): the real game from its title, with a seed. Shortcuts go to a
##   screen (Title, Menu, Settings, Characters, How to play) or start a round with a chosen
##   robot, map and mode; "New session" starts over with the seed typed.
## - Compare: loading a case (CaseRunner, as the comparison runs it) switches here; the runner
##   pauses at the chosen load point (a capture's drawn frame, or the whole case). The diff and
##   Reference panels work only in this mode and show a plain note in free play. A load point
##   the case cannot reach is reported in a sentence under the stage.
## Spawn, Inspector, Overlays, the timeline and screenshots work in both.
##
## History: every game frame of the session is reachable without reloading. History keeps a
## keyframe (a StateImage of the whole app) every History.INTERVAL frames; going back restores
## the nearest earlier keyframe in place and steps forward to the target, redoing the journal.
## The journal holds every live change with the game frame it reached the game at: keys and
## clicks sent to the game, the shortcuts above, and every plugin action recorded with
## `record_action(kind, args)` (the plugin registers how to redo it with
## `register_action(kind, callable)`). Live changes are queued (`queue_change`) and applied at
## the end of the current window frame, the same point where the journal replays them, so a
## replayed frame equals the live one. A new change after going back drops the journal's
## later entries (a new branch). Game input that arrives while loading or rebuilding is dropped.
##
## The session is temporary: history in memory and a temp folder (`session_dir`, for
## screenshots and diff images) removed on close or New session; nothing is written to the
## workspace. "Save session…" writes a small file (mode, seed or case and load point, the
## journal) where the person picks (tools/playground/session_file.gd); "Open session…" rebuilds
## the exact play from it.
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
##   capture_frames, trace_spans, journal, click_tool, mode ("free" or "compare"), session_dir,
##   note(text), record_action(kind, args), register_action(kind, callable),
##   queue_change(apply, kind, args);
##   signals case_loaded(case_name, capture_name), stepped(frame), stage_clicked(tool, point),
##   click_tool_changed(tool);
##   func step(n), func seek(frame), func set_playing(on: bool), func set_click_tool(tool),
##   func load_case(case, capture, hooks), func start_free(seed), func go_to(method),
##   func start_round(robot, stage, mode).
## Plugins are loaded by path (see PLUGINS), so a checkout without their .godot cache still parses.

const CaseRunnerScript := preload("res://tools/compare/case_runner.gd")
const HistoryScript := preload("res://tools/playground/history.gd")
const GameScript := preload("res://scripts/game.gd")
const SwfScreen := preload("res://scripts/ui/swf_screen.gd")
const MAIN_SCENE := preload("res://scenes/main.tscn")
const AppScript := preload("res://scripts/app.gd")
const SessionScript := preload("res://scripts/session.gd")
const LooksScript := preload("res://scripts/looks.gd")
const SessionFile := preload("res://tools/playground/session_file.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
## Free play's "Go to" shortcuts: label, App method (called with no arguments).
const GO_TO := [["Title", "show_title"], ["Menu", "show_main_menu"], ["Settings", "show_settings"],
	["Characters", "show_character_select"], ["How to play", "show_how_to_play"]]

const STAGE_SIZE := Vector2(700, 510)
const CASES_DIR := "res://tools/compare/cases"
const SAVE_PATH := "user://playground-save.json"
const PLUGINS := ["res://tools/playground/diff_panel.gd", "res://tools/playground/inspector.gd",
	"res://tools/playground/overlays.gd", "res://tools/playground/spawn_panel.gd",
	"res://tools/playground/reference_peek.gd", "res://tools/playground/capture_panel.gd"]
const SPEEDS := [["Speed 0.25×", 0.25], ["Speed 0.5×", 0.5], ["Speed 1×", 1.0], ["Speed 2×", 2.0], ["Speed 4×", 4.0]]
const ZOOMS := [["Zoom: fit", 0.0], ["Zoom 1×", 1.0], ["Zoom 2×", 2.0]]
## Screen shapes (checkpoint 6, #95): the original stage, which comparisons use, then landscape
## phones and a tablet at 720 px high, with emulated safe areas [left, top, right, bottom] in
## those pixels (approximate: iPhone 15 notch 59/59/21 pt of 393, an Android 20:9 punch hole,
## an iPad home bar). In a phone shape the mouse is also finger 0 (touch events).
const SCREENS := [
	["Original", Vector2i(700, 510), [0.0, 0.0, 0.0, 0.0]],
	["16:9", Vector2i(1280, 720), [0.0, 0.0, 0.0, 0.0]],
	["19.5:9 notch", Vector2i(1560, 720), [108.0, 0.0, 108.0, 38.0]],
	["20:9 hole", Vector2i(1600, 720), [67.0, 0.0, 0.0, 0.0]],
	["4:3 tablet", Vector2i(960, 720), [0.0, 0.0, 0.0, 19.0]],
]

enum { CLICK_GAME, CLICK_INSPECT, CLICK_MOVE, CLICK_PLACE }


## Emits `done` at the end of each window frame's processing (it runs after every other node).
class LateNode extends Node:
	signal done

	func _process(_delta: float) -> void:
		done.emit()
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
## The game view's size: the original stage, or a phone screen shape (`SCREENS`).
var stage_size := STAGE_SIZE
var screen_index := 0
var screen_option: OptionButton
var _safe_frame: Control
var _touch_down := false
var click_tool := CLICK_GAME
## The loaded case's capture frames by name (the runner frame each capture is taken at).
var capture_frames: Dictionary = {}
## Frames in the whole loaded case.
var total_frames := 0
## The loaded case's traces: [{name, start, ticks}]; tick T's scene is at frame start + T + 1.
var trace_spans: Array = []
## Changes made by hand since the load: [{frame, kind, args}] in the order they were made.
var journal: Array[Dictionary] = []
## "free" (the real game from the title, no case) or "compare" (a case loaded).
var mode := "free"
## The free session's seed (the app's Math.random, the session's and the engine's RNG).
var session_seed := 0
## Keyframes of the session (tools/playground/history.gd).
var history = HistoryScript.new()
## The furthest frame the session has reached on its current branch.
var head_frame := 0

var _handlers: Dictionary = {}
var _replaying := false
## True while a seek rebuilds frames from a keyframe (input is dropped meanwhile).
var _rebuilding := false
var _previous_seconds_source: Callable
## Runs last in every window frame (see `_frame_end`).
var _late: Node
## After `_late`: live changes are applied here (see `queue_change`).
var _later: Node
## Live changes waiting for the end of this window frame: [{apply: Callable, kind, args}].
var _pending: Array[Dictionary] = []
var _previous_msec_source: Callable
var _previous_share_textures := false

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
## The side bar's tab ("free" or "compare"): which controls show. It never changes the
## running session; only Start/New session (free) and Load (compare) do.
var _tab := "free"
var _tab_buttons := {}
var _free_box: VBoxContainer
var _compare_box: VBoxContainer
var _robot_option: OptionButton
var _map_option: OptionButton
var _mode_option: OptionButton
var _seed_edit: LineEdit
var _session_label: Label
## The session's temporary folder (diff dumps, recordings in progress): outside the workspace,
## made when a session starts and deleted when the next one starts or the playground closes.
var session_dir := ""
var _file_dialog: FileDialog


func _ready() -> void:
	# The comparison's static hooks (tools/compare/godot_capture.gd): screens follow the stepped
	# frames and the round host is stepped by the capture, not by the window's clock.
	_previous_frame_locked = SwfScreen.frame_locked
	_previous_capture_clock = GameScript.capture_clock
	_previous_seconds_source = GameScript.seconds_source
	_previous_msec_source = GameScript.msec_source
	SwfScreen.frame_locked = true
	GameScript.capture_clock = true
	# Keyframes hold sprites' textures: one texture per cached image keeps them from pinning a
	# new texture for every placement (the same pixels either way).
	_previous_share_textures = SwfScreen.share_textures
	SwfScreen.share_textures = true
	# The round's clocks follow the game frames too (as a case's `--frame-clock`), so a frame
	# rebuilt from a keyframe sees the same seconds and pause time as the first time.
	GameScript.seconds_source = func() -> int: return int(_game_frame() / 35) % 60
	GameScript.msec_source = func() -> int: return int(_game_frame() * 1000 / 35)
	# First on the frame's start: the app runs on game frames only (see `_on_frame_start`).
	get_tree().process_frame.connect(_on_frame_start)
	_late = LateNode.new()
	_late.process_priority = 1 << 30
	_late.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_late)
	_later = LateNode.new()
	_later.process_priority = (1 << 30) + 1
	_later.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_later)
	_later.done.connect(_flush_pending)
	# The actors pack parses in the background in the game; here it is read now, so no frame
	# ever waits on it (a wait would differ between the first run and a rebuilt one).
	SwfScreen.actor_art(true)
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
	_build_session_controls()
	register_action("go_to", _do_go_to)
	register_action("start_round", _do_start_round)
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
	_build_screen_option()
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


## The window frame starts: the app processes only on a frame the runner steps (a game
## frame), so a paused playground shows a still frame and the screens' clocks do not run on.
## A keyframe is taken here, before the game frame's step (tools/playground/history.gd).
func _on_frame_start() -> void:
	if not is_instance_valid(app):
		return
	history.begin_frame()
	var stepping: bool = runner != null and runner.wants_frame
	app.process_mode = Node.PROCESS_MODE_INHERIT if stepping else Node.PROCESS_MODE_DISABLED
	if stepping:
		history.maybe_capture(int(runner.frame), runner.position())
	history.advance()


## The game frame the session stands at (0 without a runner).
func _game_frame() -> int:
	return int(runner.frame) if runner != null else 0


## Push an event into the app between frames. The app is off between game frames, so it is
## turned on for the push (a click on a button, a key) and off again.
func _push_to_app(event: InputEvent) -> void:
	if not is_instance_valid(app):
		return
	var was := app.process_mode
	app.process_mode = Node.PROCESS_MODE_INHERIT
	viewport.push_input(event)
	if is_instance_valid(app):
		app.process_mode = was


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


## Go to `target`: forward by stepping, back by restoring the keyframe at or before it and
## stepping on from there (the case's own keys and fixtures go on with it, and the journal is
## redone). Without a keyframe (a case loaded before history) the case replays from the start.
func seek(target: int) -> void:
	if runner == null or _loading:
		return
	set_playing(false)
	# Let a step in flight (play) end first, or the step below would be dropped.
	await _settle()
	if runner == null or _loading:
		return
	target = clampi(target, 0, maxi(maxi(total_frames, head_frame), int(runner.frame)))
	if target >= int(runner.frame):
		await _advance(target - int(runner.frame))
		return
	var keyframe := history.nearest(target)
	if keyframe >= 0:
		var restore := _fast_replay(true)
		_rebuilding = true
		await _restore_keyframe(keyframe)
		if runner != null and target > int(runner.frame):
			await _advance(target - int(runner.frame))
		_rebuilding = false
		_fast_replay(false, restore)
		note("back to frame %d (keyframe %d + %d frames)" % [_game_frame(), keyframe, _game_frame() - keyframe])
		_refresh_label()
		return
	if mode != "compare" or case_name.is_empty():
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
## A change before the session's furthest frame starts a new branch: the later changes and
## keyframes go.
func record_action(kind: String, args: Array = []) -> void:
	if _replaying or _loading or runner == null:
		return
	var frame := int(runner.frame)
	var later := journal.filter(func(entry): return int(entry.frame) > frame).size()
	if later > 0:
		journal = journal.filter(func(entry): return int(entry.frame) <= frame)
		note("a new change at frame %d dropped %d later change(s)" % [frame, later])
	history.drop_from(frame)
	head_frame = frame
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
	# (A load asked for while another session starts waits for it, then replaces it.)
	while _loading:
		await get_tree().process_frame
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
		note("There is no case named \"%s\" in %s." % [target, CASES_DIR])
		return
	# Cases are recorded on the original 700×510 stage and compared there, however they are
	# opened (the case list, or a saved comparison session rebuilt from a phone shape).
	if screen_index != 0:
		_apply_screen(0)
	_loading = true
	set_playing(false)
	var previous = runner
	runner = null
	while _stepping:
		await get_tree().process_frame
	if previous != null:
		previous.cancel()
	await _replace_app()
	mode = "compare"
	_show_tab("compare")
	head_frame = 0
	history.reset(app)
	case_name = String(entry.name)
	capture_name = cap if _has_capture(entry.data, cap) else ""
	_sync_options()
	_read_case_frames(entry.data)
	note("loading %s%s…" % [case_name, (" to " + capture_name) if not capture_name.is_empty() else ""])
	var active = CaseRunnerScript.new(get_tree(), viewport)
	active.push_input = _push_to_app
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
	head_frame = maxi(head_frame, int(active.frame))
	_loading = false
	note(_load_problem(active, entry.data))
	_refresh_label()
	case_loaded.emit(case_name, capture_name)


## A plain sentence when the load did not reach its load point, else "".
func _load_problem(active, case: Dictionary) -> String:
	if runner != active:
		return ""
	var wanted := int(active.pause_frame)
	if wanted >= 0 and not active.is_paused:
		var last_note := ""
		for line in active.log:
			if line is Dictionary and line.has("note"):
				last_note = String(line.note)
		return "The case ended at frame %d before reaching %s at frame %d.%s" % [int(active.frame),
			capture_name if not capture_name.is_empty() else "the stop", wanted,
			(" Last runner note: " + last_note) if not last_note.is_empty() else ""]
	if wanted >= 0 and int(active.frame) != wanted:
		return "Stopped at frame %d instead of %d." % [int(active.frame), wanted]
	return ""


## The screen shape picker, beside the zoom (`SCREENS`).
func _build_screen_option() -> void:
	screen_option = OptionButton.new()
	screen_option.name = "screen_option"
	for entry in SCREENS:
		screen_option.add_item(String(entry[0]))
	screen_option.select(0)
	for index in SCREENS.size():
		var shape: Vector2i = SCREENS[index][1]
		screen_option.set_item_tooltip(index, "%d×%d" % [shape.x, shape.y])
	screen_option.tooltip_text = "The game view's screen shape. Phone shapes emulate a safe area (outlined) and make the mouse finger 0. Cases always run on the original stage."
	zoom_option.get_parent().add_child(screen_option)
	zoom_option.get_parent().move_child(screen_option, zoom_option.get_index() + 1)
	screen_option.item_selected.connect(func(index: int) -> void: set_screen(index, true))
	_safe_frame = Control.new()
	_safe_frame.name = "safe_frame"
	_safe_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stage_frame.add_child(_safe_frame)
	_safe_frame.draw.connect(_draw_safe_frame)


## Pick screen shape `index` (`SCREENS`). The shape belongs to the whole session (a session
## file keeps it), so with `restart` a running session starts again from its seed in the new
## shape: free play from the title; a case (recorded on the original stage) gives way to free
## play in a phone shape. Without `restart` only the view is resized (before a session starts).
func set_screen(index: int, restart := false) -> void:
	_apply_screen(index)
	if not restart or runner == null:
		return
	if mode == "compare" and screen_index == 0:
		return
	await start_free(session_seed if mode == "free" else -1)
	note("Screen: %s. Free play started again in this shape." % String(SCREENS[screen_index][0]))


## Resize the game view to screen shape `index`: the app's root fills it, the safe area is
## emulated for `SafeArea`, and the mouse also sends touch in phone shapes.
func _apply_screen(index: int) -> void:
	index = clampi(index, 0, SCREENS.size() - 1)
	screen_index = index
	if screen_option != null and screen_option.selected != index:
		screen_option.select(index)
	var shape := Vector2(SCREENS[index][1])
	stage_size = shape
	viewport.size = Vector2i(shape)
	stage_view.custom_minimum_size = shape
	for control: Control in [stage_frame, stage_view, stage_texture, overlay, _safe_frame]:
		if control != null: control.size = shape
	SafeArea.override = null if index == 0 else (SCREENS[index][2] as Array).duplicate()
	_touch_down = false
	if _safe_frame != null: _safe_frame.queue_redraw()
	_layout_stage()


func _draw_safe_frame() -> void:
	if screen_index == 0: return
	var m: Array = SCREENS[screen_index][2]
	var safe := Rect2(Vector2(m[0], m[1]), stage_size - Vector2(m[0] + m[2], m[1] + m[3]))
	_safe_frame.draw_rect(safe, Color(1.0, 0.85, 0.2, 0.8), false, 2.0)


## The touch event the mouse makes as finger 0 in a phone shape (left button press, drag,
## release), at `point` in the game view's pixels; null otherwise.
func _touch_for(event: InputEventMouse, point: Vector2) -> InputEvent:
	if screen_index == 0:
		return null
	if event is InputEventMouseButton and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		var touch := InputEventScreenTouch.new()
		touch.index = 0
		touch.position = point
		touch.pressed = (event as InputEventMouseButton).pressed
		if touch.pressed == _touch_down:
			return null
		_touch_down = touch.pressed
		return touch
	if event is InputEventMouseMotion and _touch_down:
		var drag := InputEventScreenDrag.new()
		drag.index = 0
		drag.position = point
		drag.relative = (event as InputEventMouseMotion).relative / stage_frame.scale.x
		return drag
	return null


## The stage's rect in this window's coordinates.
func stage_rect_global() -> Rect2:
	return stage_frame.get_global_transform() * Rect2(Vector2.ZERO, stage_size)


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
			if active.cancelled():
				_stepping = false
				return
		if runner != active:
			break
		head_frame = maxi(head_frame, int(active.frame))
		var last := int(active.frame) >= goal
		if _journal_has(int(active.frame)) or last:
			# A change made by hand lands between frames, after its frame has run (as it did the
			# first time: the person acted on the frame they saw).
			await _frame_end()
			if runner != active:
				break
			_apply_journal_at(int(active.frame))
	_stepping = false
	# A load may have replaced the runner while the step awaited the next frame.
	if runner == active:
		stepped.emit(active.frame)
	_refresh_label()


## Put the session back to keyframe `frame`: a new runner stands paused at that frame (for a
## case, inside the case where the keyframe was taken), with the app as it was.
func _restore_keyframe(frame: int) -> void:
	_stepping = true
	var previous = runner
	runner = null
	if previous != null:
		previous.cancel()
	# On a window frame without a game frame: this frame's start found no runner, so the app
	# is off, and the restored frame is drawn as it is.
	await get_tree().process_frame
	var restored: Dictionary = history.restore(frame)
	var active = CaseRunnerScript.new(get_tree(), viewport)
	active.push_input = _push_to_app
	if previous != null:
		active.on_capture = previous.on_capture
		active.on_trace_tick = previous.on_trace_tick
	active.pause_frame = frame
	runner = active
	var pos: Dictionary = restored.pos
	if mode == "compare" and not pos.is_empty():
		# Not awaited: the case goes on from where the keyframe was taken, paused there.
		active.run_from(case_data(), pos)
		await _wait_runner(active)
	else:
		active.frame = frame
	_stepping = false


func _journal_has(frame: int) -> bool:
	for entry in journal:
		if int(entry.frame) == frame:
			return true
	return false


## The end of the current window frame's processing (after every node of the app has run;
## a headless run draws nothing, so the draw signals cannot mark it).
func _frame_end() -> void:
	await _late.done


## Until no step is in flight.
func _settle() -> void:
	while _stepping:
		await get_tree().process_frame


## Send game input to the stage and journal it at the current frame. Window input arrives
## between frames, after the current frame was drawn, which is where the journal redoes it.
## While a case loads or a seek rebuilds frames it is dropped. A mouse move is journalled at
## the session's furthest frame only (once per frame, the latest): moving the mouse while
## looking back must not start a new branch, and the frames ahead keep their recorded moves.
func _send_to_game(event: InputEvent) -> void:
	if _loading or runner == null or _rebuilding:
		return
	if event is InputEventMouseMotion and int(runner.frame) < head_frame:
		return
	var key := event as InputEventKey
	if key != null and key.echo:
		return
	var copy := event.duplicate()
	queue_change(func() -> void: _push_to_app(copy.duplicate()), "input", [copy])


## Apply a live change at the end of this window frame (after the game frame it may run) and
## journal it at the frame it then stands on. Window input, the side bar's shortcuts and test
## code all land there, which is exactly where the journal redoes changes, so a rebuilt frame
## sees every change at the same point of the game's frame as the first time.
func queue_change(apply: Callable, kind: String, args: Array) -> void:
	_pending.append({"apply": apply, "kind": kind, "args": args})


func _flush_pending() -> void:
	if _pending.is_empty():
		return
	var changes := _pending
	_pending = []
	if runner == null or _loading or _rebuilding or _replaying:
		return
	for change in changes:
		var args: Array = change.args
		var motion: bool = String(change.kind) == "input" and args[0] is InputEventMouseMotion
		if motion and int(runner.frame) < head_frame:
			continue
		(change.apply as Callable).call()
		if motion and not journal.is_empty() and int(journal[-1].frame) == int(runner.frame) \
				and String(journal[-1].kind) == "input" and journal[-1].args[0] is InputEventMouseMotion:
			# One mouse position per frame: the latest.
			journal[-1].args = args
		else:
			record_action(String(change.kind), args)
	_refresh_label()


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
			_push_to_app((entry.args[0] as InputEvent).duplicate())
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


func _replace_app(unlock_all := false) -> void:
	history.clear()
	_new_session_dir()
	if is_instance_valid(app):
		viewport.remove_child(app)
		app.queue_free()
		app = null
		await get_tree().process_frame
	# The comparison starts with no SharedObject; the playground likewise starts with no save.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	if unlock_all:
		_save_all_unlocked()
	app = MAIN_SCENE.instantiate()
	if "save_path" in app:
		app.save_path = SAVE_PATH
	# Off until the runner steps its first frame (as the comparison, whose app first runs on
	# the case's first frame).
	app.process_mode = Node.PROCESS_MODE_DISABLED
	viewport.add_child(app)
	await get_tree().process_frame


## Free play starts with every look of every robot unlocked (owner, 2026-12-14: the score
## control was only used to unlock the clothes). It is the save file the app loads, written
## in `SaveStore`'s format before the app is made, so DRESS UP and the unlock tip offer every
## hat and outfit; compare sessions still start with no save, as the recordings did.
func _save_all_unlocked() -> void:
	var unlocks := {}
	for robot in SessionScript.ROBOTS.size():
		unlocks[str(robot)] = range(1, LooksScript.THRESHOLDS.size() + 1)
	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"unlocks": unlocks}, "\t"))


## Start a free session: the real game from its title, no case. The seed makes it repeatable
## (the app's Math.random, the session's own RNG and the engine's global one); -1 picks one.
func start_free(seed := -1) -> void:
	while _loading:
		await get_tree().process_frame
	_loading = true
	set_playing(false)
	var previous = runner
	runner = null
	while _stepping:
		await get_tree().process_frame
	if previous != null:
		previous.cancel()
	journal.clear()
	session_seed = seed if seed > 0 else 1 + (int(Time.get_unix_time_from_system() * 1000.0) & 0x3FFFFFFF)
	# The engine's global RNG (the music order) is drawn while the app is made.
	seed(session_seed)
	await _replace_app(true)
	mode = "free"
	_show_tab("free")
	head_frame = 0
	if app.has_method("seed_math_random"):
		app.seed_math_random(session_seed)
	var session = app.get("session")
	if session != null and session.get("_rng") is RandomNumberGenerator:
		(session.get("_rng") as RandomNumberGenerator).seed = session_seed
	capture_frames = {}
	trace_spans = []
	total_frames = 0
	timeline.set_case(0, [], [])
	var active = CaseRunnerScript.new(get_tree(), viewport)
	active.push_input = _push_to_app
	runner = active
	# No actions: the runner ends at once and steps plain frames from here.
	await active.run({"actions": []})
	history.reset(app)
	_loading = false
	note("")
	_refresh_label()
	case_loaded.emit("", "")


## Free play: open a screen as its menu would (`GO_TO`). Journalled, so going back and
## forward redoes it at its frame. Compare sessions refuse it: a case is played as recorded.
func go_to(method: String) -> void:
	if not _can_change_free():
		return
	queue_change(_do_go_to.bind(method), "go_to", [method])
	note("going to %s" % _go_to_label(method))


## Free play: start a round now with this robot (Session.ROBOTS index), map (a StageSets id or
## "random") and mode (App.MODE_ORDER), as START on Character Select does (App.start_session).
func start_round(robot: int, stage: String, game_mode: String) -> void:
	if not _can_change_free():
		return
	queue_change(_do_start_round.bind(robot, stage, game_mode), "start_round", [robot, stage, game_mode])
	note("starting a round: %s, %s, %s" % [SessionScript.ROBOT_TITLES[robot], _map_title(stage), String(game_mode)])


func _can_change_free() -> bool:
	if runner == null or _loading or _rebuilding or not is_instance_valid(app):
		return false
	if mode != "free":
		note("Shortcuts change free play only. Start free play first (Free play tab, New session).")
		return false
	return true


## The shortcut's App call, between frames, with the app on for it (as a pushed click).
func _do_go_to(method: String) -> void:
	if not is_instance_valid(app) or not app.has_method(method):
		return
	var was := app.process_mode
	app.process_mode = Node.PROCESS_MODE_INHERIT
	app.call(method)
	if is_instance_valid(app):
		app.process_mode = was


func _do_start_round(robot: int, stage: String, game_mode: String) -> void:
	if not is_instance_valid(app):
		return
	var was := app.process_mode
	app.process_mode = Node.PROCESS_MODE_INHERIT
	# A round in progress ends first (as leaving it for the menu does).
	app._end_game()
	var session = app.session
	session.robot = robot
	session.stage = StringName(stage)
	session.mode = StringName(game_mode)
	app.start_session()
	if is_instance_valid(app):
		app.process_mode = was


func _go_to_label(method: String) -> String:
	for entry in GO_TO:
		if entry[1] == method:
			return entry[0]
	return method


func _map_title(stage: String) -> String:
	return "random map" if stage == "random" else StageSets.title(StringName(stage))


## The side bar's session controls: the Free play / Compare tabs and the free play box (Go to,
## Start round, New session). The case and capture rows of the scene make the compare box.
func _build_session_controls() -> void:
	var run_box: VBoxContainer = title_label.get_parent()
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 6)
	run_box.add_child(tabs)
	run_box.move_child(tabs, title_label.get_index() + 1)
	var group := ButtonGroup.new()
	for entry in [["free", "Free play"], ["compare", "Compare"]]:
		var button := Button.new()
		button.text = entry[1]
		button.toggle_mode = true
		button.button_group = group
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var tab: String = entry[0]
		button.pressed.connect(func() -> void: _show_tab(tab))
		tabs.add_child(button)
		_tab_buttons[tab] = button
	_session_label = Label.new()
	_session_label.add_theme_color_override("font_color", ACCENT)
	_session_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	run_box.add_child(_session_label)
	run_box.move_child(_session_label, tabs.get_index() + 1)

	# Compare: the scene's case and capture rows, and a plain note.
	_compare_box = VBoxContainer.new()
	_compare_box.add_theme_constant_override("separation", 6)
	run_box.add_child(_compare_box)
	run_box.move_child(_compare_box, _session_label.get_index() + 1)
	var capture_row := capture_option.get_parent()
	for control in [case_option, capture_row]:
		control.reparent(_compare_box)
	load_button.text = "Load"
	load_button.tooltip_text = "Load the case to the capture: ends free play and starts a comparison"
	var compare_note := Label.new()
	compare_note.text = "Loading a case ends free play and plays the case as the comparison does."
	compare_note.add_theme_color_override("font_color", MUTED)
	compare_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_compare_box.add_child(compare_note)

	# Free play: Go to, Start round, New session.
	_free_box = VBoxContainer.new()
	_free_box.add_theme_constant_override("separation", 6)
	run_box.add_child(_free_box)
	run_box.move_child(_free_box, _compare_box.get_index() + 1)
	var go_label := Label.new()
	go_label.text = "Go to"
	go_label.add_theme_color_override("font_color", MUTED)
	_free_box.add_child(go_label)
	var go_flow := HFlowContainer.new()
	go_flow.add_theme_constant_override("h_separation", 4)
	go_flow.add_theme_constant_override("v_separation", 4)
	_free_box.add_child(go_flow)
	for entry in GO_TO:
		var button := Button.new()
		button.text = entry[0]
		var method: String = entry[1]
		button.tooltip_text = "Open %s now (App.%s)" % [entry[0], method]
		button.pressed.connect(func() -> void: go_to(method))
		go_flow.add_child(button)

	var round_label := Label.new()
	round_label.text = "Round"
	round_label.add_theme_color_override("font_color", MUTED)
	_free_box.add_child(round_label)
	var round_row := HBoxContainer.new()
	round_row.add_theme_constant_override("separation", 4)
	_free_box.add_child(round_row)
	_robot_option = OptionButton.new()
	for index in SessionScript.ROBOT_TITLES.size():
		_robot_option.add_item(SessionScript.ROBOT_TITLES[index])
	_map_option = OptionButton.new()
	_map_option.add_item("Random map")
	_map_option.set_item_metadata(0, "random")
	for set_id in StageSets.available_sets():
		_map_option.add_item(StageSets.title(set_id))
		_map_option.set_item_metadata(_map_option.item_count - 1, String(set_id))
	_mode_option = OptionButton.new()
	for game_mode in AppScript.MODE_ORDER:
		_mode_option.add_item(String(AppScript.MODE_TITLES.get(game_mode, game_mode)))
		_mode_option.set_item_metadata(_mode_option.item_count - 1, String(game_mode))
	for option in [_robot_option, _map_option, _mode_option]:
		option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		option.clip_text = true
		option.fit_to_longest_item = false
		round_row.add_child(option)
	var start_button := Button.new()
	start_button.text = "Start round"
	start_button.tooltip_text = "Start a round now with this robot, map and mode (as START on Character Select)"
	start_button.pressed.connect(func() -> void:
		start_round(_robot_option.selected, String(_map_option.get_item_metadata(_map_option.selected)),
			String(_mode_option.get_item_metadata(_mode_option.selected))))
	_free_box.add_child(start_button)

	var seed_row := HBoxContainer.new()
	seed_row.add_theme_constant_override("separation", 4)
	_free_box.add_child(seed_row)
	var seed_label := Label.new()
	seed_label.text = "Seed"
	seed_label.add_theme_color_override("font_color", MUTED)
	seed_row.add_child(seed_label)
	_seed_edit = LineEdit.new()
	_seed_edit.placeholder_text = "random"
	_seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	seed_row.add_child(_seed_edit)
	var new_button := Button.new()
	new_button.text = "New session"
	new_button.tooltip_text = "Start free play over from the title (the history is discarded)"
	new_button.pressed.connect(func() -> void:
		var text := _seed_edit.text.strip_edges()
		await start_free(int(text) if text.is_valid_int() else -1)
		set_playing(true))
	seed_row.add_child(new_button)
	_show_tab("free")

	# Save / Open session: both modes (the file says which one it was).
	var file_row := HBoxContainer.new()
	file_row.add_theme_constant_override("separation", 4)
	run_box.add_child(file_row)
	run_box.move_child(file_row, _free_box.get_index() + 1)
	var save_button := Button.new()
	save_button.text = "Save session…"
	save_button.tooltip_text = "Write this session's choices, seed and every change (with its frame) to a small file you pick"
	save_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save_button.pressed.connect(func() -> void: _ask_file(true))
	file_row.add_child(save_button)
	var open_button := Button.new()
	open_button.text = "Open session…"
	open_button.tooltip_text = "Rebuild a saved session exactly, to the frame it was saved at"
	open_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	open_button.pressed.connect(func() -> void: _ask_file(false))
	file_row.add_child(open_button)


## The session as a session file holds it (tools/playground/session_file.gd).
func session_data() -> Dictionary:
	return {"mode": mode, "seed": session_seed if mode == "free" else 0,
		"case": case_name if mode == "compare" else "", "capture": capture_name if mode == "compare" else "",
		"head_frame": maxi(head_frame, _game_frame()), "journal": journal.duplicate(),
		"screen": screen_index if mode == "free" else 0}


## Write the session to `path` (a place the person picked). Returns OK or the error.
func save_session(path: String) -> Error:
	if runner == null or _loading:
		note("Nothing to save yet: the session is still starting.")
		return ERR_BUSY
	var result := SessionFile.save(path, session_data())
	if result == OK:
		note("Saved the session (%d changes, to frame %d) to %s." % [journal.size(), int(session_data().head_frame), path])
	else:
		note("Could not save the session to %s: %s." % [path, error_string(result)])
	return result


## Open a session file and rebuild it to the frame it was saved at.
func open_session(path: String) -> bool:
	var opened := SessionFile.open(path)
	if not opened.ok:
		note("Could not open %s: %s" % [path, String(opened.error)])
		return false
	await rebuild_session(opened.session)
	note("Opened %s: rebuilt to frame %d with %d changes." % [path.get_file(), _game_frame(), journal.size()])
	return true


## Rebuild a session (a decoded session file): start it as it was started, put its changes in
## the journal and play to its furthest frame; every change is redone at its frame.
func rebuild_session(data: Dictionary) -> void:
	var changes: Array[Dictionary] = []
	for entry in data.get("journal", []):
		changes.append(entry)
	var first := int(data.head_frame)
	for entry in changes:
		first = mini(first, int(entry.frame))
	if String(data.mode) == "compare":
		var capture := String(data.get("capture", ""))
		while _loading:
			await get_tree().process_frame
		journal.clear()
		# Paused at the first change (or the load point), so the changes are redone from there.
		var stop := first if not changes.is_empty() else int(_capture_frame_of(String(data.case), capture))
		await _load(String(data.case), capture, {}, stop)
	else:
		_apply_screen(int(data.get("screen", 0)))
		await start_free(int(data.seed))
		set_playing(false)
	if runner == null:
		return
	journal = changes
	_stepping = true
	await _frame_end()
	_apply_journal_at(int(runner.frame))
	_stepping = false
	var restore := _fast_replay(true)
	_rebuilding = true
	if int(data.head_frame) > int(runner.frame):
		await _advance(int(data.head_frame) - int(runner.frame))
	_rebuilding = false
	_fast_replay(false, restore)
	_refresh_label()


func _capture_frame_of(target_case: String, capture: String) -> int:
	var entry := _find_case(target_case)
	if entry.is_empty() or capture.is_empty():
		return -1
	var frame := 0
	for action in entry.data.get("actions", []):
		if not action is Dictionary:
			continue
		var words := String(action.get("godot_command", action.get("command", ""))).split(" ", false)
		if words.size() == 2 and words[0] == "step":
			frame += int(words[1])
		if String(action.get("capture", "")) == capture:
			return frame
		if action.has("trace"):
			frame += int(action.ticks)
	return -1


## The system's file dialog: save to or open from a place the person picks.
func _ask_file(saving: bool) -> void:
	if _file_dialog == null:
		_file_dialog = FileDialog.new()
		_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_file_dialog.use_native_dialog = true
		_file_dialog.filters = PackedStringArray(["*.session.json ; Playground sessions", "*.json ; JSON"])
		add_child(_file_dialog)
		_file_dialog.file_selected.connect(func(path: String) -> void:
			if _file_dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE:
				save_session(path)
			else:
				open_session(path))
	_file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE if saving else FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.title = "Save session" if saving else "Open session"
	if saving:
		_file_dialog.current_file = "%s-%d.session.json" % [("free-seed-%d" % session_seed) if mode == "free" else case_name, _game_frame()]
	_file_dialog.popup_centered_ratio(0.6)


func _new_session_dir() -> void:
	_remove_session_dir()
	var base := OS.get_temp_dir().path_join("bomb-it-playground")
	session_dir = base.path_join("session-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	DirAccess.make_dir_recursive_absolute(session_dir)


## Delete the session's temporary folder and everything in it.
func _remove_session_dir() -> void:
	if session_dir.is_empty() or not DirAccess.dir_exists_absolute(session_dir):
		session_dir = ""
		return
	_remove_tree(session_dir)
	session_dir = ""


static func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file in dir.get_files():
		dir.remove(file)
	for sub in dir.get_directories():
		_remove_tree(path.path_join(sub))
	DirAccess.remove_absolute(path)


func _show_tab(tab: String) -> void:
	_tab = tab
	if _tab_buttons.has(tab):
		(_tab_buttons[tab] as Button).set_pressed_no_signal(true)
	_free_box.visible = tab == "free"
	_compare_box.visible = tab == "compare"


## Which session runs, in plain words (the tabs only choose the controls shown).
func _refresh_session_label() -> void:
	if _session_label == null:
		return
	if runner == null and not _loading:
		_session_label.text = "No session"
	elif mode == "free":
		_session_label.text = "Free play · seed %d" % session_seed
	else:
		_session_label.text = "Comparing %s%s" % [case_name,
			(" to " + capture_name) if not capture_name.is_empty() else " (whole case)"]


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
		scale_factor = maxf(minf((area.x - 24.0) / stage_size.x, (area.y - 24.0) / stage_size.y), 0.1)
	stage_frame.scale = Vector2(scale_factor, scale_factor)
	var drawn := stage_size * scale_factor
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
	capture_option.add_item("Whole case (no stop)")
	capture_option.set_item_metadata(0, "")
	# Each load point: its capture name and the game frame the case reaches it at.
	var frame := 0
	for action in case.get("actions", []):
		if not action is Dictionary:
			continue
		var words := String(action.get("godot_command", action.get("command", ""))).split(" ", false)
		if words.size() == 2 and words[0] == "step":
			frame += int(words[1])
		if action.has("capture"):
			capture_option.add_item("Stop at %s · frame %d" % [String(action.capture), frame])
			capture_option.set_item_metadata(capture_option.item_count - 1, String(action.capture))
		if action.has("trace"):
			frame += int(action.ticks)
	capture_option.select(0)


func _sync_options() -> void:
	for index in _cases.size():
		if String(_cases[index].name) == case_name:
			case_option.select(index)
			_fill_captures(_cases[index].data)
			break
	var selected := 0
	for index in capture_option.item_count:
		if index > 0 and String(capture_option.get_item_metadata(index)) == capture_name:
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
	var session_path := _arg(args, "--session")
	if not session_path.is_empty():
		# `--session FILE`: rebuild a saved session; with `--print-digest`, print where it
		# stands and quit (the headless rebuild).
		var ok: bool = await open_session(session_path)
		if args.has("--print-digest"):
			await _frame_end()
			var roots: Array[Node] = [app]
			print("SESSION: %s frame %d digest %d" % ["opened" if ok else "failed", _game_frame(),
				StateImage.capture(roots, HistoryScript.CONFIG).digest()])
			get_tree().quit(0 if ok else 1)
		return
	var wanted := _arg(args, "--case")
	if wanted.is_empty():
		var wanted_seed := _arg(args, "--seed")
		await start_free(int(wanted_seed) if not wanted_seed.is_empty() else -1)
		if not args.has("--paused"):
			set_playing(true)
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
	if mode == "free":
		# Free play has no end: the timeline is the session so far.
		timeline.total = maxi(head_frame, frame)
		timeline.queue_redraw()
	_refresh_session_label()
	var busy := _loading or runner == null
	for button in [to_capture_button, back_ten_button, back_one_button, step_one_button, step_ten_button, play_button]:
		button.disabled = busy
	# Free play has no load point to go back to.
	to_capture_button.disabled = busy or mode != "compare" or capture_frames.is_empty()
	to_capture_button.tooltip_text = "Back to the load point" if mode == "compare" else "Free play has no load point"


func _on_case_selected(index: int) -> void:
	if index < 0 or index >= _cases.size():
		return
	case_name = String(_cases[index].name)
	capture_name = ""
	_fill_captures(_cases[index].data)


func _on_capture_selected(index: int) -> void:
	capture_name = "" if index <= 0 else String(capture_option.get_item_metadata(index))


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
	# A mouse event carries its own window position (a pushed event as well as a real one).
	var pointer := (event as InputEventMouse).position if event is InputEventMouse else get_global_mouse_position()
	var over_stage := stage_rect_global().has_point(pointer)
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
		# Hover changes the menus (button states), so it is journalled like a click
		# (`_send_to_game`: at the session's furthest frame only).
		_send_to_game(forwarded)
		var touch := _touch_for(event as InputEventMouse, point)
		if touch != null:
			_send_to_game(touch)
		return
	if event is InputEventMouseButton and _touch_down and not (event as InputEventMouseButton).pressed \
			and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT and viewport != null:
		# A finger lifted off the stage still ends its touch.
		var lifted := _touch_for(event as InputEventMouse, to_stage((event as InputEventMouse).position))
		if lifted != null:
			_send_to_game(lifted)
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
	GameScript.seconds_source = _previous_seconds_source
	GameScript.msec_source = _previous_msec_source
	SwfScreen.share_textures = _previous_share_textures
	history.clear()
	_remove_session_dir()
