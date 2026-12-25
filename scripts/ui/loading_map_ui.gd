extends "res://scripts/ui/abstract_ui.gd"
## Port of `zlong.bombit5.ui.LoadingMapUI` (class UI_reading) onto its generated screen
## (scenes/swf/loading_map.json): the map-loading screen `UIManager.gamePlay` opens over the
## gameplay screen at START (`loadingMap`) and `Game.gameStartHandler` destroys when the
## round starts.
##
## `progress(rows / MAP_HEIGHT)` (`MapMaster.createRow` -> `Game.mapProgress`, before each
## row) tweens processBarMc's frame to `int(p * 100)` in 0.1 s (TweenMax, linear), here on
## the frame clock at 35 fps. The reference player runs TweenMax on the host's clock, so
## the bar's frame is not compared frame for frame (the case's `wall_clock_frame`).
## `setStageQuality` (the default quality set HIGH on processBarMc's last frame) is the
## quality switch's business and not ported here. The loading sound plays as the bar
## passes its frames (`addFrameScript`).
##
## The gameplay screen under it (`schedule`, recorded with this screen's timeline,
## record_screen.py timeline `game_schedule`) follows the original's map building:
## `MapMaster.timerHandle` makes one board row per Timer(100) tick (`rows`: the frame each
## row gets its boxes) and `Game.firstMapLoadOver` the robots and their HUD counters
## (`robots`); `closed_index` is the round's first frame.

const ARCADE_MODE := &"arcade"
const KILL_MODE := &"kill"
const PAC_MAN_MODE := &"pac_man"
const GREEN_ZONE := &"green_zone"

var txt_mode := ""
var txt_mode_dec := ""
var _processBarMc := ""
var _modePaint := ""
var _sound_frames: Array = []
## TweenMax on processBarMc's frame: from, to, seconds elapsed.
var _tween := {}
var _bar := 0.0
## The round's art was handed to `GameActors` while this screen still covers it.
var _round_art_prepared := false
const FPS := 35.0
## The longest the map waits for the round's opening art, in frames: a device too slow for it
## starts the round with images still arriving rather than never.
const MAX_WAIT := 280
var _waited := 0
## The share of the map that is built, and of the opening art that is made: the bar shows the
## smaller, so it cannot run ahead of the loading.
var _map := 0.0
var _art := 1.0
var _share := -1.0


## `init`
func init() -> void:
	super.init()
	setMC("UI_reading")


## `initListener`: hold the loading screen's timeline until the round's actor pack is ready,
## so the map's rows, robots and `gameStartHandler` cannot run before `GameActors` can build
## them (the round start must not wait for the 78 MB parse on the main thread).
func initListener() -> void:
	if _mc != null and _mc.has_method("hold_advance"):
		_mc.hold_advance(func(): return not _prepare_round_art())
	# The round's own clock waits with this screen: the map's reveal and the first tick then
	# keep the tick they would have without the parse delay.
	var game = _root.get("game") if _root != null else null
	if game != null:
		game.clock_hold = func(): return not _prepare_round_art()


## `destroy`: the screen is gone, so its holds go too (`gameStartHandler` starts the round).
func destroy() -> void:
	if _mc != null and _mc.has_method("hold_advance"): _mc.hold_advance(Callable())
	var game = _root.get("game") if _root != null else null
	if game != null: game.clock_hold = Callable()
	super.destroy()


## `initData`: the mode's frame on the mode title, its description and its picture; the
## loading sound on processBarMc's frames 23, 37, 51, 65, 80 and 88 less 10.
func initData() -> void:
	txt_mode = "modeMc"  # _mc.getChildByName("modeMc")
	txt_mode_dec = "mode_dec"
	_processBarMc = "processBarMc"
	for frame in [23, 37, 51, 65, 80, 88]:
		# `addFrameScript(frame - 10, playSound)`: 0-based, so frame - 9 counted from 1.
		_sound_frames.append(frame - 9)
	_modePaint = "modePaint"  # _mc["modePaint"]
	var mode := 0
	match _root.session.mode:
		ARCADE_MODE: mode = 1
		KILL_MODE: mode = 2
		PAC_MAN_MODE: mode = 3
		GREEN_ZONE: mode = 4
	_mc.set_frame(txt_mode_dec, mode)
	_mc.set_frame(txt_mode, mode)
	_mc.set_frame(_modePaint, mode)


## `playSound`: `createSound("loadingBomb")`.
func playSound() -> void:
	if _root.audio != null: _root.audio.play_sound(&"loadingBomb")


## The recorded schedule of the gameplay screen under this one (see the header).
func schedule() -> Dictionary:
	var timeline = _mc.layout.get("timeline")
	if not timeline is Dictionary: return {}
	var recorded: Dictionary = timeline.get("game_schedule", {})
	return {"rows": recorded.get("rows", {}), "robots": int(recorded.get("robots", 0)),
		"closed": int(timeline.get("closed_index", 0))}


## `progress(param1)`: `TweenMax.to(_processBarMc, 0.1, {frame: int(param1 * 100), ease: Linear})`.
func progress(param1: float) -> void:
	if _tween.is_empty(): _bar = float(_mc.get_frame(_processBarMc))
	_tween = {"from": _bar, "to": float(int(param1 * 100.0)), "t": 0.0}


## The map's clock at this screen's frame `shown`: the recorded one, but it stops on the frame
## before the robots until the round's opening art is made. The robots, the controls and the
## round's start then follow at their recorded distances.
func map_time(shown: int, robots: int, art: float) -> int:
	var t := shown - _waited
	if t >= robots and art < 1.0 and _waited < MAX_WAIT:
		_waited += t - robots + 1
		t = robots - 1
	_art = art
	_fill()
	return t


## `Game.mapProgress`, as far as the opening art allows.
func map_progress(share: float) -> void:
	_map = share
	_fill()


func _fill() -> void:
	var share := minf(_map, _art)
	if share <= _share: return
	_share = share
	progress(share)


## One frame of the tween (the screen's frame clock).
func tick() -> void:
	_prepare_round_art()
	if _tween.is_empty(): return
	_tween.t += 1.0 / FPS
	var was := int(_bar + 0.5)
	_bar = lerpf(_tween.from, _tween.to, minf(1.0, _tween.t / 0.1))
	if _tween.t >= 0.1: _tween = {}
	var frame := clampi(int(_bar + 0.5), 1, _mc.get_total_frames(_processBarMc))
	_mc.set_frame(_processBarMc, frame)
	for f in _sound_frames:
		if was < f and frame >= f: playSound()


## Prepare the round's art while the map loads: the owner's freeze was the round asking for
## ~2,000 resamples (and starting ~2,000 tasks) on the frame the map finished loading. The
## gameplay screen and its actors exist before this screen's first frame (`App._game_screen`),
## so hand the art over now and let it resample behind the loading bar.
func _prepare_round_art() -> bool:
	if _round_art_prepared: return true
	var swf = _root.get("_game_swf") if _root != null else null
	if not is_instance_valid(swf) or not swf.has_meta("actors"): return false
	var game = _root.get("game")
	if game == null: return false
	var actors = swf.get_meta("actors")
	if actors == null or not actors.has_method("prepare_round"): return true
	# `prepare_round` returns false until the shared actors pack has been parsed; the gate
	# in `initListener` keeps this screen up and retries on the next frame.
	if actors.prepare_round(game.get_snapshot()):
		_round_art_prepared = true
		return true
	return false
