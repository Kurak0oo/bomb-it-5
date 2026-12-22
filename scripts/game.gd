extends Node2D
## Scene host: one scheduler, committed state, keyboard input and the round's flow. It draws
## nothing itself: the app shows the round on the generated gameplay screen (App._game_screen),
## with `swf_view` (scripts/game_view.gd) for what has no original art yet.

const Simulation = preload("res://scripts/simulation/bomb_simulation.gd")
const Scheduler = preload("res://scripts/simulation/tick_scheduler.gd")
const GameView = preload("res://scripts/game_view.gd")
const AIController = preload("res://scripts/simulation/ai_controller.gd")
const VisualSkin = preload("res://scripts/art/skin.gd")
const BoardData = preload("res://scripts/simulation/board_data.gd")
const ArcadeMode = preload("res://scripts/simulation/modes/arcade_mode.gd")
const AIProfiles = preload("res://scripts/simulation/ai_profiles.gd")
const Layouts = preload("res://scripts/simulation/layouts.gd")
const StageSets = preload("res://scripts/simulation/stage_sets.gd")
const Modes = preload("res://scripts/simulation/modes/modes.gd")
const SaveStore = preload("res://scripts/save_store.gd")
const Fidelity = preload("res://scripts/fidelity.gd")
const Audio = preload("res://scripts/original_audio.gd")
const Haptics = preload("res://scripts/haptics.gd")
const SwfScreen = preload("res://scripts/ui/swf_screen.gd")
const TouchInput = preload("res://scripts/touch_input.gd")
const ACTORS: Array[StringName] = [&"human", &"ruby", &"mint", &"gold"]
## Seat robots for the standalone match (Blue, Ruby, Mint, Gold); a session chooses its own.
const DEFAULT_ROBOTS: Array[int] = [0, 1, 6, 3]

## A session-driven level finished its ending; the host shows the score screen.
signal level_settled(snapshot: Dictionary)
signal main_menu_requested
## The round paused or resumed (`doGamePause` / `gameResume`): the generated gameplay
## screen shows the original pause screen (App, scripts/ui/pause_ui.gd).
signal pause_changed(is_paused: bool)
signal touch_bomb_result(result: StringName)

## Parallel to the human command's down events only. Never enters the replay.
var _bomb_from_touch: Array[bool] = []

var simulation: RefCounted
var scheduler: Node
## The frame-locked comparison keeps its scheduler out of the tree (see `_start_round`), so
## `_exit_tree` has to free it itself.
var _scheduler_detached := false
var state: Dictionary
var practice := true
var paused := false
var held: Array[int] = []
## The fixed stick and bomb button (scripts/touch_input.gd); the UI configures its areas.
var touch := TouchInput.new()
## The stick direction last given to the scheduler (`_sync_touch`).
var _touch_sent := Vector2.ZERO
var ai: RefCounted
var session_lives := 3
var total_score := 0
var result_credited := false
var visual_skin: RefCounted
var stage_set: StringName = &""
## Set before entering the tree: a session drives levels and hides development controls.
var session: RefCounted = null
var auto_start := true
## Desktop key per action (up/left/down/right/bomb); the app supplies saved bindings.
var bindings: Dictionary = SaveStore.DEFAULT_KEYS.duplicate()
## The `original` fidelity profile (frame-driven steps, HitMove, the Date clock), fixed when
## the node is ready.
var replica := false
## The step before `state`, for drawing between steps (#79); never fed back to the round.
var previous_state: Dictionary = {}
## Roster seats whose AI `stop_ai` stopped (the comparison's `ai-stop N`), until `resume_ai`.
var stopped_ai: Dictionary = {}
## The replica round clock's second source (#80): the wall clock unless checks inject one.
static var seconds_source: Callable
## The comparison loop steps the host itself (`capture_step`, one call per captured frame):
## the round must not gain ticks while a window's draw is delayed or occluded, or the whole
## board clock (the Cinema screen's film, bomb ages) lands later than the golden.
static var capture_clock := false
## Original pause (#81, `Game.gamePause`): the request takes effect `PAUSE_DELAY_STEPS` steps
## later (`setTimeout(doGamePause, 100)`); -1 when none is pending.
const PAUSE_DELAY_STEPS := 4
var pause_after := -1
## Wall clock in milliseconds for paused time; checks inject one.
static var msec_source: Callable
var _paused_at_msec := 0
## The generated gameplay screen (App._game_screen): its placeholder actors view, drawn in
## the screen's board container, and what the screen reads from each snapshot (the
## board's boxes, GameInterFace's fields).
var swf_view: Node2D
## The placeholder board (a stage set whose board art is not in the pack), under the row layers.
var swf_board_view: Node2D
var _swf_present: Callable
## While this returns true the host clock and the round's start delay are frozen: the
## loading screen sets it to hold the round until the actors pack is parsed, so the map's
## reveal and the round's first tick keep the same tick as a run without the delay. Unset,
## a pending pack (`SwfScreen.actor_art_pending`) still holds the first tick.
var clock_hold: Callable
var _clock_was_held := false
## Frames before the round's first step: the original builds the map one row per
## Timer(100) tick under its loading screen and starts the round 100 ms after
## (`MapMaster.timerHandle`, `Game.firstMapLoadOver`); the recorded number of frames
## (layout `board.round_start_after_input`).
var start_delay := 0:
	set(frames):
		start_delay = frames
		_delay_from = Engine.get_process_frames()
var _delay_from := -1
## Game.firstMapLoadOver / reMapLoadOver install input independently of the cover.
var map_loading := false
## A recorded board for the next round (the comparison loop's `round` action).
var recorded_board: Dictionary = {}
## The original's `Math.random` (scripts/simulation/avm_random.gd) the round draws from; the
## app shares its own (`App.math_random`). Unset, the round uses Godot's generator.
var math_random: RefCounted
## The generated gameplay screen shows the original pause screen: the page's own pause
## art and buttons stay hidden.
var swf_pause := false
const AvmRandom = preload("res://scripts/simulation/avm_random.gd")


func _init() -> void:
	touch.direction_sink = _touch_direction
	touch.bomb_sink = _touch_bomb


func _ready() -> void:
	if visual_skin == null: visual_skin = VisualSkin.new()
	replica = Fidelity.original
	if auto_start: start_session(true)


## Starts the session's current level on a freshly rolled board.
func play_level() -> void:
	session_lives = session.lives
	total_score = session.total_score
	stage_set = session.current_set
	_start_round(false, session.next_seed())
	# `gameStartHandler` starts the round's music once the board is up.
	if Audio.current != null: Audio.current.create_game_music()


func start_session(is_practice: bool = false, seed_value: int = -1) -> void:
	session_lives = 3
	total_score = 0
	stage_set = &""
	_start_round(is_practice, seed_value)


func retry_round() -> void:
	if practice:
		start_session(true)
	elif state.outcome != &"running":
		if session_lives <= 0:
			start_session(false)
		else:
			_start_round(false)


func _start_round(is_practice: bool, seed_value: int = -1) -> void:
	if is_instance_valid(scheduler):
		Retire.node_now(scheduler)
	_scheduler_detached = false
	practice = is_practice
	paused = false
	pause_after = -1
	result_credited = false
	_clear_held()
	var mode_name: StringName = session.mode if session != null else &"arcade"
	var difficulty: StringName = session.difficulty if session != null else &"normal"
	var profile: Dictionary = AIProfiles.for_mode(mode_name, difficulty)
	var roster: Array[StringName] = []
	roster.assign([&"human"] if practice else ACTORS.slice(0, 1 + (session.enemies if session != null else 3)))
	var robots: Array[int] = DEFAULT_ROBOTS.duplicate()
	if session != null: robots.assign([session.robot] + session.ai_robots)
	var actors: Dictionary = {}
	var session_seed := Time.get_ticks_msec() if seed_value < 0 else seed_value
	var mode: RefCounted = Modes.create(mode_name, difficulty, &"cinema")
	var board: Dictionary
	var draws: Array = []
	var round_random: RefCounted = math_random
	var rolled := false
	if practice:
		board = BoardData.load_instance("res://assets/maps/cinema-stage1.csv")
	elif not recorded_board.is_empty():
		board = Layouts.recorded(recorded_board.template, recorded_board.boxes)
		if recorded_board.has("math_random"):
			var place := _recorded_draws(recorded_board.math_random, board.skin, mode_name == &"pac_man", mode.soft_chance())
			draws = place.pool
			round_random = place.random
			# The map rolled from the original's draws (Layouts.roll_set); it must be the
			# recorded one.
			if place.board.is_empty():
				pass
			elif place.board.layout == board.layout and place.board.cells == board.cells and place.board.variants == board.variants:
				board = place.board
			else:
				push_error("the map rolled from the recorded draws is not the recorded round's")
		stage_set = board.skin
		mode.stage_set = stage_set
		recorded_board = {}
	else:
		rolled = true
		var rng := RandomNumberGenerator.new()
		rng.seed = session_seed
		var choices := StageSets.available_sets()
		if stage_set == &"": stage_set = choices[rng.randi_range(0, choices.size() - 1)]
		mode.stage_set = stage_set
		var map_random: Object = rng
		if round_random != null and session != null and session.math_random != null:
			# The original's order from START: `AbstractGameMode.initMap` draws each Vehicle
			# entry of the drop pool, then the map (`MapMaster`, `<Set>MapData`) is rolled.
			for index in mode.drop_weights().get(&"vehicle", 0):
				draws.append(round_random.random())
			map_random = round_random
		board = Layouts.roll_set(stage_set, mode_name == &"pac_man", mode.soft_chance(), map_random)
	for index in roster.size():
		actors[roster[index]] = {"cell": board.spawns[index], "lives": session_lives if index == 0 else 1, "robot": robots[index]}
		if session != null:
			var look: Array = [session.hat, session.body] if index == 0 else session.ai_looks[index - 1]
			actors[roster[index]].merge({"hat": look[0], "body": look[1]})
		if index > 0:
			actors[roster[index]].merge({"speed": profile.speed, "power": profile.power, "capacity": profile.capacity})
		else:
			actors[roster[index]].speed = mode.player_speed()
	simulation = Simulation.new(roster, actors, board.cells,
		{"movement": true, "damage": true, "portals": board.portals, "round": not practice,
		"drops": true, "seed": session_seed, "random_draws": draws, "math_random": round_random, "mode": mode, "seconds": _seconds_source() if replica else null, "hit_move": replica, "glove_items": replica,
		"vehicles": StageSets.vehicles(board.skin),
		"features": board.get("features", {}), "center": board.get("center"), "skin": board.skin,
		"board_meta": {"skin": board.skin, "layout": board.layout, "size": board.size,
			"variants": board.get("variants", {}), "center": board.get("center", Vector2i(7, 6)),
			"portal_ids": board.get("portal_ids", {})}})
	scheduler = Scheduler.new(roster, simulation)
	scheduler.frame_driven = replica
	# The comparison loop (`SwfScreen.frame_locked`) steps the scheduler from the capture
	# driver, without a window the user drives. Keep it out of the tree there: application
	# focus notifications would otherwise pause it (scripts/simulation/tick_scheduler.gd
	# `_notification`), freezing the captured round at whatever tick the host stole focus.
	_scheduler_detached = SwfScreen.frame_locked
	if not _scheduler_detached: add_child(scheduler)
	scheduler.set_process(false)
	ai = AIController.new(session_seed, [], profile)
	# The AI draws from the round's `Math.random` when the round has the original's.
	if round_random != null and not practice: ai.math_random = round_random
	if rolled and round_random != null and session != null and session.math_random != null:
		_create_ai_players(round_random, roster)
	if not practice:
		for id in roster.slice(1):
			scheduler.set_controller(id, _ai_command.bind(id))
	state = simulation.snapshot()
	previous_state = {}
	_refresh()


## A rolled round's draws after the map, in the original's order: the player's `updateUI`
## (`AbstractPlayer.set scoreData`, two draws, traced: tools/compare/round_draws.py), then
## `AbstractGameMode.createAIPlayer` per AI: clothID `int(random * 7)`, hatID `int(random * 7)`,
## and its AI from the difficulty's list (`_xml.ai[difficulty].split("|")`; one profile in
## every mode, so the draw picks nothing). They follow the pool's and the map's draws
## (`_start_round`, Layouts.roll_set), as in the original.
func _create_ai_players(random: RefCounted, roster: Array[StringName]) -> void:
	random.random()
	random.random()
	for id in roster.slice(1):
		var cloth := int(random.random() * 7)
		var hat := int(random.random() * 7)
		random.random()
		var actor: Dictionary = simulation.actors()[id]
		# `RobotView.setRobotMc` sends the innermost look clips to clothID + 1 / hatID + 1;
		# past a clip's last frame Flash stays on that clip's last frame, so the draws stay
		# raw and every clip clamps them to its own grid (GameActors.resolve_look_key).
		actor.body = cloth
		actor.hat = hat


## Where the original's `Math.random` stands at a recorded round (tests/goldens/<case>/
## math_random.json, tools/compare/round_draws.py): the drop pool's Vehicle entries were drawn
## at `pool_draws` (`AbstractGameMode.initMap`), the map right after them (`MapMaster`,
## `<Set>MapData`: rolled here with Layouts.roll_set), and the round's own draws continue after
## `draws_before_round` (the menus' and the AI players' draws, which Godot takes from the
## recording instead). The same seed's generator replays them (checked against the recorded
## raw draws).
static func _recorded_draws(record: Dictionary, set_id: StringName, pac_man: bool, soft_chance: float) -> Dictionary:
	var random: RefCounted = AvmRandom.new(int(record.seed))
	var pool := []
	var pool_draws: Array = record.pool_draws.map(func(n): return int(n))
	var raw: Array = record.get("raw", [])
	var board := {}
	var map_from := -1
	for group: Dictionary in record.get("callers", []):
		if map_from < 0 and String(group.method).ends_with("MapMaster/init()"): map_from = int(group.first)
	# The mode's own `mapLoadOver` draws come after the AI players' (`createAIPlayer`):
	# GreenZoneMode's flag (`AbstractMoveObject.containerMove`) and pickups
	# (`Map.createRamdonProp`), PacManMode's `itemPosSetting` and items. The round's mode
	# makes them itself (`begin`), so the generator stops before them.
	var stop := int(record.draws_before_round)
	for caller: Dictionary in record.get("callers", []):
		if String(caller.get("method", "")).contains("AbstractGameMode/createAIPlayer"): stop = int(caller["last"])
	var ordinal := 0
	while ordinal < stop:
		if board.is_empty() and ordinal + 1 == map_from:
			var counted := CountedRandom.new(random)
			board = Layouts.roll_set(set_id, pac_man, soft_chance, counted)
			ordinal += counted.count
			continue
		var value: int = random.next_raw()
		ordinal += 1
		if ordinal <= raw.size() and int(raw[ordinal - 1]) != value:
			push_error("the original's draw %d does not match the Math.random port" % ordinal)
		if ordinal in pool_draws: pool.append(float(value) / 2147483648.0)
	return {"pool": pool, "random": random, "board": board}


## A `Math.random` that counts its draws (how many the map took).
class CountedRandom extends RefCounted:
	var source: RefCounted
	var count := 0

	func _init(from: RefCounted) -> void:
		source = from

	func random() -> float:
		count += 1
		return source.random()


## The `Math.random` the round draws from (the original's, for a recorded round from where
## it stood), shared by the screens made during the round (PauseUI).
func round_random() -> RefCounted:
	var source: RefCounted = simulation.random_source() if simulation != null else null
	return source if source != null else math_random


## `Game.countTime` polls `new Date().getSeconds()`; checks inject a deterministic source.
func _seconds_source() -> Callable:
	if seconds_source.is_valid(): return seconds_source
	return func() -> int: return Time.get_datetime_dict_from_system().second


func get_snapshot() -> Dictionary:
	var result := state.duplicate(true)
	result.paused = paused
	result.session = {"lives": session_lives if result_credited else state.actors[&"human"].lives,
		"total_score": total_score, "game_over": not practice and session_lives <= 0,
		"level": session.level_text() if session != null else ""}
	result.bindings = bindings
	return result


## The comparison loop only (`ai-stop N`, where the case stops the original's AI with the
## `ai-control stop` fixture, `AIControl.stop`): the AI robot of seat N gets no more commands.
func stop_ai(seat: int) -> void:
	var roster: Array = state.get("actors", {}).keys()
	if seat <= 0 or seat >= roster.size(): return
	scheduler.set_controller(roster[seat], func() -> Dictionary: return {"direction": Vector2.ZERO, "bomb_events": []})
	stopped_ai[seat] = true


## The playground only: undo `stop_ai`, giving seat N back the AI controller `_ready` set.
func resume_ai(seat: int) -> void:
	var roster: Array = state.get("actors", {}).keys()
	if seat <= 0 or seat >= roster.size(): return
	scheduler.set_controller(roster[seat], _ai_command.bind(roster[seat]))
	stopped_ai.erase(seat)


## The comparison loop only (`pickup KIND`, where the case uses the reference player's `pickup`
## fixture: the original's pickup class made on the player's cell, `AbstractItem.init`): the
## pickup lies on the player's cell, and the round's next step collects it.
func give_pickup(kind: StringName) -> void:
	var human: Dictionary = simulation.actors()[&"human"]
	simulation.pickups()[human.cell] = kind


## The comparison loop only (`reposition X Y`, where the case uses the reference player's
## `reposition` fixture: the player's view set to `grid * 30` on empty floor through the
## original's setters): the player stands on that cell, at rest.
func reposition_human(cell: Vector2i) -> void:
	var human: Dictionary = simulation.actors()[&"human"]
	human.cell = cell
	human.position = Vector2(cell)
	human.velocity = Vector2.ZERO


func _ai_command(id: StringName) -> Dictionary:
	return ai.command(simulation.snapshot(), id)


func advance_time(seconds: float) -> void:
	var update: Dictionary = scheduler.advance_time(seconds)
	for tick in update.ticks:
		if tick.get("accepted", false): _bomb_from_touch.clear()
		var was_ending: bool = state.get("round_stage") == &"ending"
		previous_state = state
		state = tick
		_play_audio(was_ending)
		var before: Dictionary = previous_state.get("actors", {}).get(&"human", {})
		var human: Dictionary = state.actors[&"human"]
		var lost_life: bool = int(human.get("lives", 0)) < int(before.get("lives", 0))
		var died: bool = bool(before.get("alive", false)) and not bool(human.get("alive", false))
		if lost_life or died:
			Haptics.pulse(Haptics.HIT_MS)
		if pause_after > 0:
			pause_after -= 1
			if pause_after == 0 and state.outcome == &"running":
				_begin_original_pause()
				return
		if state.get("round_stage") == &"ending":
			_clear_held()
		if not state.actors[&"human"].alive:
			# `AbstractRobot.kill` → `RobotController.robotStop` → `PersonInteractiveController.
			# stopMoveListener` removes the movement listeners and `clearMoveStage` clears the
			# held flags; `RobotController.clearMovStage` drops `movArr` and the movement callback.
			# The scene's `held` and the scheduler's held direction stand in for that stage, so a
			# key released while the listener is gone must not stay latched: `relive` starts from
			# `moveStop`, and `movement_rearm` waits for that stop before a fresh press moves.
			_clear_held()
			scheduler.set_direction(&"human", Vector2.ZERO)
		elif _jump_started():
			# `HorseProp.frog`: `robotMoveStop` / `robotBombStop` take the movement and bomb
			# listeners away for the jump and `clearMoveStage` clears the held flags, so a key
			# released while the jump runs must not walk the robot on after landing.
			_clear_human_input()
		if not practice and state.outcome != &"running" and not result_credited:
			result_credited = true
			session_lives = state.actors[&"human"].lives
			total_score += state.result_score
			_clear_held()
			if session != null:
				level_settled.emit(get_snapshot())
				return
	# Every tick of this batch has now been admitted; the last snapshot carries the release
	# command for the display, so the staged note can go.
	if not update.ticks.is_empty() and simulation != null: simulation.clear_releases()
	_refresh()


## `HorseProp.frog` starts on the tick the horse reaches the box or bomb ahead: the tick
## before it the human's `jump` was empty.
func _jump_started() -> bool:
	var before: Dictionary = previous_state.get("actors", {}).get(&"human", {})
	return (before.get("jump", {}) as Dictionary).is_empty() \
		and not (state.actors[&"human"].get("jump", {}) as Dictionary).is_empty()


## `HorseProp.frog`'s `robotMoveStop` / `robotBombStop`: the scene's `held` and the
## scheduler's held direction stand in for the move stage those listeners cleared, and the
## bomb queue for the bomb listener. The queue's own capture/acknowledge pair drops its
## pending events (the scheduler has finished its ticks by the time this runs).
func _clear_human_input() -> void:
	_clear_held()
	if scheduler == null: return
	scheduler.set_direction(&"human", Vector2.ZERO)
	var queues = scheduler.get("_bomb_queues")
	if queues is Dictionary and queues.has(&"human"):
		var queue = queues[&"human"]
		queue.acknowledge(queue.capture().token, true)


## GameInterFace.pauseHandle dispatches Game.gamePause, never gameResume.
## A repeated down leaves the first doGamePause timeout in place (#81).
func gamePause() -> void:
	if paused or map_loading or pause_after >= 0 or state.get("outcome") != &"running": return
	if replica:
		pause_after = PAUSE_DELAY_STEPS
	else:
		toggle_pause()


func toggle_pause() -> void:
	if not state.is_empty() and state.outcome != &"running":
		return
	if replica and not paused:
		# `gamePause` waits 100 ms; a second press inside that window cancels it (`gameResume`
		# with `gamePaused` still false clears the timeout).
		if pause_after < 0:
			pause_after = PAUSE_DELAY_STEPS
		else:
			pause_after = -1
			# The cancelling `gameResume` calls `createGameMusic`: the round's track starts
			# again and the next round's choice moves on.
			if Audio.current != null: Audio.current.create_game_music()
		return
	if paused:
		if scheduler.resume():
			paused = false
			if replica: _credit_paused_time()
			# `doGameResume` restarts the music 100 ms later, from the start of the track.
			if Audio.current != null: Audio.current.restart_game_music()
	else:
		scheduler.pause()
		paused = true
	_clear_held()
	_refresh()
	pause_changed.emit(paused)


## The step's sounds, and the win or lose jingle when the ending begins (`win`/`lose`:
## `stopPause` stops the round music, then `playWinMusic`/`playLoseMusic`; every mode's
## `timeOut` plays the lose jingle, whoever `judgeHandler` then finds the winner).
func _play_audio(was_ending: bool) -> void:
	var audio := Audio.current
	if audio == null: return
	audio.play_sounds(state.get("sounds", []))
	if was_ending or state.get("round_stage") != &"ending": return
	audio.pause_game_music()
	audio.null_game_music()
	var won: bool = state.get("pending_outcome", &"") == &"won" and not state.get("ending_timed_out", false)
	if won: audio.create_level_complete_music()
	else: audio.create_level_failed_music()


## The pause takes effect: the engine stops and every robot's movement stage is cleared.
func _begin_original_pause() -> void:
	pause_after = -1
	scheduler.pause()
	paused = true
	if Audio.current != null: Audio.current.pause_game_music()
	simulation.hold_movement()
	_paused_at_msec = _now_msec()
	_clear_held()
	_refresh()
	pause_changed.emit(true)


## TweenMax timers kept running while the engine was stopped.
func _credit_paused_time() -> void:
	var steps := roundi((_now_msec() - _paused_at_msec) * Scheduler.TICKS_PER_SECOND / 1000.0)
	simulation.pass_host_time(steps)
	if ai != null: ai.pass_host_time(steps, state.get("tick", 0))


func _now_msec() -> int:
	return msec_source.call() if msec_source.is_valid() else Time.get_ticks_msec()


## The frame-locked comparison keeps its scheduler out of the tree (see `_start_round`);
## free it with the host, or the last capture leaks it at exit.
func _exit_tree() -> void:
	if _scheduler_detached and is_instance_valid(scheduler): Retire.node_now(scheduler)


func _notification(what: int) -> void:
	# iOS sends PAUSED when the app goes to the background as well as FOCUS_OUT on resign.
	if what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED] and is_instance_valid(scheduler) and state.get("outcome", &"running") == &"running":
		# In the frame-locked capture the host's focus is not game input: a window that
		# loses focus while the driver steps frames (another capture, a sleeping display)
		# must not pause the round or open the pause screen over the board.
		if SwfScreen.frame_locked: return
		# Leaving the app pauses at once (Q15); no frames run in the background to wait 100 ms.
		if replica and not paused:
			_begin_original_pause()
			return
		scheduler.pause()
		paused = true
		_clear_held()
		_refresh()
		pause_changed.emit(true)


func _process(delta: float) -> void:
	# The frame-locked capture drives this with `capture_step` (tools/compare/godot_capture.gd).
	if capture_clock: return
	_host_step(delta)


## One host frame, as the capture's stepped frames count them.
func capture_step(delta: float) -> void:
	_host_step(delta)


func _host_step(delta: float) -> void:
	_sync_touch()
	# The round's clock waits while the actors pack parses (`SwfScreen.actor_art`): the
	# loading screen's hold and the round stop together, and resume where they were. The
	# snapshot is still presented on a held frame, so the display can build its robots as
	# soon as the pack lands (no round tick is drawn without them).
	if _clock_held():
		_clock_was_held = true
		_refresh()
		return
	if _clock_was_held:
		# The first frame after the hold: let the display build its actors with this
		# snapshot before the clock moves again.
		_clock_was_held = false
		_refresh()
	# LoadingMapUI advances at SWF rate, independent of the display refresh
	# rate. Only gameStartHandler releases the live round (including on retry).
	if not SwfScreen.frame_locked and (map_loading or clock_hold.is_valid()): return
	if start_delay > 0:
		# The frame the round was made in (by START's press) is not one of them: input lands
		# between the original's frames, so its next frame is the first (as SwfScreen).
		if Engine.get_process_frames() != _delay_from: start_delay -= 1
		return
	if is_instance_valid(scheduler):
		advance_time(delta)


## Whether the round's clock is held for the actor pack. The loading screen's gate covers
## its whole map-load timeline; without one (or before it exists) a pending pack still
## holds the first tick, so no tick is drawn without robots.
func _clock_held() -> bool:
	if clock_hold.is_valid(): return clock_hold.call()
	return not SwfScreen.frame_locked and SwfScreen.actor_art_pending()


## Before a new round's screen: the previous one's placeholder layer goes.
func detach_swf() -> void:
	if is_instance_valid(swf_view): Retire.node(swf_view)
	swf_view = null
	if is_instance_valid(swf_board_view): Retire.node(swf_board_view)
	swf_board_view = null
	_swf_present = Callable()
	start_delay = 0
	swf_pause = false


## Draw the round on the generated gameplay screen: `present` is called with every snapshot,
## and the placeholder layer (scripts/game_view.gd: what has no original art yet; the board
## itself for a stage set whose art is not in the pack) sits in `parent`, the screen's board
## container, through `transform`. `first_row`: the board's first row layer; a board drawn
## here goes just under it, over the stage's floor art (the container's earlier children).
func attach_swf(parent: Node2D, transform_in_parent: Transform2D, present: Callable, draw_board := false, first_row: Node = null) -> void:
	swf_view = GameView.new()
	swf_view.name = "PlaceholderLayer"
	swf_view.skin = visual_skin
	swf_view.transform = transform_in_parent
	parent.add_child(swf_view)
	# A board drawn here goes on a layer of its own under the row layers (its boxes, robots
	# and bombs) but over the floor art (the container's children before the first row);
	# the effects stay on the layer over every row.
	if draw_board:
		swf_board_view = GameView.new()
		swf_board_view.name = "PlaceholderBoard"
		swf_board_view.skin = visual_skin
		swf_board_view.draw_board = true
		swf_board_view.board_only = true
		swf_board_view.transform = transform_in_parent
		parent.add_child(swf_board_view)
		parent.move_child(swf_board_view, first_row.get_index() if is_instance_valid(first_row) and first_row.get_parent() == parent else 0)
	_swf_present = present
	_refresh()


## Direct advance_time drives the simulation independently of the presentation
## clock when the host is detached. Live play and capture_step both follow the map.
func _waiting_for_map() -> bool:
	return map_loading and (is_processing() or capture_clock or not SwfScreen.frame_locked)


func _input(event: InputEvent) -> void:
	# Before the listeners exist even a held finger must not latch a later move.
	if _waiting_for_map(): return
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		if touch.handle(event):
			get_viewport().set_input_as_handled()
		return
	if event is InputEventKey:
		if event.keycode == KEY_P and event.pressed and not event.echo:
			toggle_pause()
		elif event.keycode == bindings.bomb and _can_control():
			_queue_bomb(&"down" if event.pressed else &"up", false)
		elif event.keycode in [bindings.up, bindings.down, bindings.left, bindings.right] and _can_control():
			var directions := {bindings.up: Vector2.UP, bindings.down: Vector2.DOWN,
				bindings.left: Vector2.LEFT, bindings.right: Vector2.RIGHT}
			if event.pressed and not event.echo:
				held.erase(event.keycode)
				held.append(event.keycode)
			elif not event.pressed:
				var was_held: bool = held.has(event.keycode)
				held.erase(event.keycode)
				# `InteractiveController.moveStop`: the release that empties `movArr` still
				# names the direction the previous release dispatched (the other key, or a
				# tap); stage it on the command for the simulation/display.
				if was_held and held.is_empty() and _can_release():
					simulation.stage_release(&"human", directions[event.keycode])
			scheduler.set_direction(&"human", Vector2.ZERO if held.is_empty() else directions[held.back()])


## Clear the held movement keys and any release they still owe the next snapshot (pause,
## death, jump, ending: `RobotController.clearMovStage` drops `movArr`). The stick's finger
## stays held (it runs on every dead tick: a stick pressed while dead must drive the robot
## after respawn without a new press); its direction is only sent again once control returns
## (`_sync_touch`). The bomb button's finger is dropped, so its late release sends nothing.
func _clear_held() -> void:
	_bomb_from_touch.clear()
	held.clear()
	_touch_sent = Vector2.ZERO
	touch.forget_bomb()
	if simulation != null: simulation.clear_releases()


## The stick and bomb button reach the scheduler through the same calls as the keyboard,
## dropped while input cannot control the human. The stick sends no `stage_release`: that is
## the original keyboard's `moveStop` quirk, not applicable to the stick.
func _touch_direction(_direction: Vector2) -> void:
	_sync_touch()


## Give the scheduler the stick's direction when it differs from the one last given and the
## human can be controlled: at once from the stick, and again at every host step, so a stick
## pressed while the robot is dead (or a jump or the pause holds it) drives it as soon as
## control returns, instead of waiting for the finger to cross into another direction. A
## direction the keyboard set meanwhile stands until the stick changes.
func _sync_touch() -> void:
	if not _can_control() or not is_instance_valid(scheduler):
		return
	var direction := touch.direction()
	if direction != _touch_sent and scheduler.set_direction(&"human", direction):
		_touch_sent = direction


func _queue_bomb(event: StringName, from_touch: bool) -> void:
	if scheduler.enqueue_bomb_event(&"human", event) and event == &"down":
		_bomb_from_touch.append(from_touch)
		if from_touch and not simulation.bomb_admission.is_connected(_on_bomb_admission):
			simulation.bomb_admission.connect(_on_bomb_admission)


func _on_bomb_admission(actor_id: StringName, ordinal: int, result: StringName) -> void:
	if actor_id == &"human" and ordinal < _bomb_from_touch.size() and _bomb_from_touch[ordinal]:
		touch_bomb_result.emit(result)


func _touch_bomb(event: StringName) -> void:
	if _can_control() and is_instance_valid(scheduler):
		_queue_bomb(event, true)
		if event == &"down":
			Haptics.pulse(Haptics.BOMB_MS)


## Whether a key release may reach the robot now: `PersonInteractiveController.
## stopMoveListener` is off while a portal sends it, a weapon action owns the movement
## callback (`robotMoveStop`), or a toy hand pushes it, so a release then must not latch a
## turn for the next snapshot.
func _can_release() -> bool:
	if not _can_control() or simulation == null: return false
	var human: Dictionary = simulation.actors().get(&"human", {})
	if human.is_empty(): return false
	var tick := int(state.get("tick", 0))
	return int(human.get("transit_until", 0)) <= tick \
		and int(human.get("busy_until", 0)) <= tick \
		and (human.get("pushed", {}) as Dictionary).is_empty() \
		and (human.get("jump", {}) as Dictionary).is_empty()


func _refresh() -> void:
	if is_instance_valid(swf_view) and not state.is_empty():
		var snapshot := get_snapshot()
		var between: float = scheduler.interpolation() if replica and not paused and is_instance_valid(scheduler) else 1.0
		swf_view.present(snapshot, practice, paused, previous_state, between)
		if is_instance_valid(swf_board_view): swf_board_view.present(snapshot, practice, paused, previous_state, between)
		_swf_present.call(snapshot)


func _can_control() -> bool:
	if _waiting_for_map() or paused or state.is_empty() or state.outcome != &"running" or state.get("round_stage") == &"ending":
		return false
	var human: Dictionary = state.actors.get(&"human", {})
	# `HorseProp.frog` calls `robotMoveStop` / `robotBombStop` while the jump runs, so the
	# movement and bomb listeners are off until `robotMoveStart` on landing.
	if not human.get("alive", false) or not (human.get("jump", {}) as Dictionary).is_empty():
		return false
	return true
