extends RefCounted
## Port of `zlong.bombit5.ui.unlockCloth.UnlockTipScreen` (class UI_UNLOCK_TIP): the panel
## a score screen opens over itself when looks unlock, and on DRESS UP. Its clip
## (`Attach.getMovieClip("UI_UNLOCK_TIP")`, added to the score screen's `_mc`) is the hidden
## `UI_UNLOCK_TIP` instance of the generated score screen; `addChild` / `removeChild` /
## `visible` become `set_shown`. `GameModel.P1Robot / P1ClothId / P1HatId` are the app
## session's `robot / body / hat`.
##
## One player only (the owner removed 2-player play): `isOnePlayer` is always true, so
## `robotBtn2` stays hidden and its handlers, kept as written, cannot run.
##
## The clip plays its recorded timeline (from the unlock-tip capture); its last-frame
## script (`onLastFrameHandler`) starts the unlock bursts.
##
## Not ported: `_robotBtn1.x += 84` in `initSetting` (the screen cannot move an instance;
## the 1P head button stays where the layout puts it), `__mc.stop()` (the recording already
## stops there), and `AwardSender.sendAward5` (portal achievement) when
## `Cookie.checkAllUnlocked()`.

const UtilsButton = preload("res://scripts/ui/button.gd")  # zlong.bombit5.utils.Button
const ClothesPanel = preload("res://scripts/ui/clothes_panel.gd")
const UnlockAnimaPanel = preload("res://scripts/ui/unlock_anima_panel.gd")
const UnlockClothData = preload("res://scripts/ui/unlock_cloth_data.gd")
const SwfScreen = preload("res://scripts/ui/swf_screen.gd")

## The tip's instance on the generated score screen (`UI_UNLOCK_TIP`).
const UI_UNLOCK_TIP := "UI_UNLOCK_TIP"
## The tip's P1 head clip, baked into the generated button sequence: its per-robot frames.
## The tip's per-robot robotMc / robotHeadMc clips, rendered from the SWF by
## `record_screen.py tips` (the generated score screen holds robot 0 only).
const TIP_ART := "res://scenes/swf/score_tip_art.json"

var _screen: Node2D
var _events: RefCounted
var _app: Node
var __mc := ""
var __containerMc := ""
var _scoreText := ""
var _unlockData: UnlockClothData
var _robotBtn1 := ""
var _robotBtn2 := ""
var _robotMc := ""
var _clothesPanel: ClothesPanel
var _unlockAnimaPanel: UnlockAnimaPanel
var _okBt := ""
## `new Button(this._okBt)`: kept here so the RefCounted button stays alive.
var _okButton: UtilsButton
var _isOnePlayer := true
var _is1P := true
## `this._player`: `game.personalPlayers`, each a Dictionary with `totalPoint`.
var _player: Array = []
var _unlockTip := ""
## The picked robot's capture still (`_replace_preview`), hidden once the pane has popped.
var _preview := ""


## `UnlockTipScreen(pmc, players, unlockData, isOnePlayer, is1P = true, soundManager = null)`.
## `pmc` is the score screen itself (`_mc`); `events` its listeners; `app` stands in for
## the `SoundManger` and `GameModel`.
func _init(screen: Node2D, events: RefCounted, player: Array, unlockData: UnlockClothData,
		isOnePlayer: bool, is1P := true, app: Node = null) -> void:
	_screen = screen
	_events = events
	_unlockData = unlockData
	_is1P = is1P
	_isOnePlayer = isOnePlayer
	_app = app
	_player = player
	init()


func _sound(name: String) -> void:
	if name == "menuPress": _app.audio.menu_press()
	else: _app.audio.menu_touch()


## `init` (`Cookie.instance.checkAllUnlocked()` -> `AwardSender.sendAward5()`: portal only)
func init() -> void:
	initDis()
	initEvents()
	initSetting()


## `destory` (sic)
func destory() -> void:
	delCLothPanel()
	delEvents()
	delDis()
	_unlockData = null


## `initDis`
func initDis() -> void:
	__mc = UI_UNLOCK_TIP
	_screen.set_shown(__mc, true)  # this.__pmc.addChild(this.__mc)
	__containerMc = __mc + "/containerMc"
	_robotBtn1 = __containerMc + "/robotBtn1"
	_robotBtn2 = __containerMc + "/robotBtn2"
	# `_robotBtn1.buttonMode = _robotBtn1.buttonMode = true`: the hand cursor only.
	_robotMc = __containerMc + "/robotStage/robotMc"
	_unlockTip = __containerMc + "/unlock_tip"
	_screen.set_shown(_unlockTip, false)  # visible = false
	# `Art_unlockAnimas` is not in the tip's clip: only UnlockAnimaPanel adds it (`initDis`),
	# when looks were unlocked. The tip was recorded with a burst playing, so its generated
	# instance starts hidden here (DRESS UP showed a burst over the first outfit).
	_screen.set_shown(__containerMc + "/Art_unlockAnimas", false)
	_addRobotHead()
	# robotStage: mouseEnabled = mouseChildren = false, gotoAndStop(1)
	_screen.set_enabled(__containerMc + "/robotStage", false)
	_screen.set_frame(__containerMc + "/robotStage", 1)
	_okBt = __containerMc + "/okBt"
	_okButton = UtilsButton.new(_screen, _events, _okBt)
	_scoreText = __containerMc + "/scoreText"
	_screen.set_enabled(_scoreText, false)  # mouseEnabled = false
	_screen.set_text(_scoreText, str(_player[0].totalPoint))


## `initSetting` sets `_robotBtn1["robotHeadMc"].gotoAndStop(GameModel.P1Robot + 1)`, but the
## button was recorded baked (its head is robot 0's pixels). Add the clip's instance so the
## AS3 `gotoAndStop` addresses it; `_addPickedButton` gives a picked robot its SWF button.
func _addRobotHead() -> void:
	# Robot 0's head is baked in the recorded button, but `initSetting` still addresses its
	# clip; add the empty instance from the SWF's `robotHeadMc` data (`record_screen.py tips`).
	if _screen.has_instance(__containerMc + "/robotBtn1/robotHeadMc"): return
	if not FileAccess.file_exists(TIP_ART): return
	var data = JSON.parse_string(FileAccess.get_file_as_string(TIP_ART))
	if not data is Dictionary: return
	var head: Dictionary = data.get("robot_head", {})
	var matrix: Array = head.get("stage_matrix", [])
	if matrix.size() != 6 or not head.has("class"): return
	var base: String = _screen.golden_path_of(__containerMc + "/robotBtn1")
	if base.is_empty(): return
	var root := String(_screen.layout.get("screen_root", "")) + "/" + __containerMc + "/robotBtn1"
	var entry := {"path": root + "/robotHeadMc", "parent": root,
		"golden_path": base + "/robotHeadMc", "class": String(head["class"]),
		"kind": "movie_clip", "name": "robotHeadMc", "role": "piece",
		"frame": int(_app.session.robot) + 1,
		"total_frames": int(head.get("total_frames", 1)), "effective_visible": true,
		"stage_matrix": matrix}
	_screen.add_piece(entry, {})


## The recorded P1 button has robot 0's head baked in. Replace the whole button with the SWF
## render of that robot's selected button: its `robotHeadMc` child is part of the render, so
## the picked robot's face and white glow are the only ones drawn. The empty `robotHeadMc`
## instance stays for `initSetting`'s `gotoAndStop` and the display-list path.
func _addPickedButton(robotId: int) -> void:
	if robotId <= 0: return  # robot 0's button is the recorded one
	if not FileAccess.file_exists(TIP_ART): return
	var data = JSON.parse_string(FileAccess.get_file_as_string(TIP_ART))
	if not data is Dictionary or not data.has(str(robotId)): return
	var entry: Dictionary = data[str(robotId)]
	var head: Dictionary = entry.get("head", {})
	if not head.is_empty():
		# `initSetting` sets `robotHeadMc`, a library child of the button; keep the button's
		# own recorded frames (its white glow and selected-state animation) and draw the
		# picked robot's SWF head over the baked robot 0 head in that child. The local pack
		# may predate `tips` writing `tip-head-<robot>.png`: then the whole picked button's
		# render (DU1) still shows the right robot, statically.
		if _screen.add_art_frames(_robotBtn1 + "/robotHeadMc", {str(robotId + 1): head}) > 0:
			return
	var button: Dictionary = entry.get("button", {})
	if button.is_empty(): return
	_screen.add_art_frames(__containerMc + "/robotBtn1", button)


## `delDis`
func delDis() -> void:
	_okBt = ""
	_robotMc = ""
	_preview = ""
	_robotBtn1 = ""
	_robotBtn2 = ""
	_screen.set_shown(__mc, false)  # this.__pmc.removeChild(this.__mc)
	__containerMc = ""
	__mc = ""


## `initEvents`
func initEvents() -> void:
	_screen.add_frame_script(__mc, _screen.get_total_frames(__mc), onLastFrameHandler)
	_events.add(_okBt, &"click", onClickOkBt)
	_events.add(_okBt, &"over", onRollOverHandler)
	_events.add(_robotBtn1, &"over", onOverRobotBtn1)
	_events.add(_robotBtn1, &"out", onOutRobotBtn1)
	_events.add(_robotBtn1, &"click", onClickRobotBtn1)
	_events.add(_robotBtn2, &"over", onOverRobotBtn2)
	_events.add(_robotBtn2, &"out", onOutRobotBtn2)
	_events.add(_robotBtn2, &"click", onClickRobotBtn2)


## `delEvents`. Quirk kept: the OK button's ROLL_OVER listener is not removed.
func delEvents() -> void:
	_events.remove(_okBt, &"click", onClickOkBt)
	_events.remove(_robotBtn1, &"over", onOverRobotBtn1)
	_events.remove(_robotBtn1, &"out", onOutRobotBtn1)
	_events.remove(_robotBtn1, &"click", onClickRobotBtn1)
	_events.remove(_robotBtn2, &"over", onOverRobotBtn2)
	_events.remove(_robotBtn2, &"out", onOutRobotBtn2)
	_events.remove(_robotBtn2, &"click", onClickRobotBtn2)


## `initSetting`
func initSetting() -> void:
	selectRobotBtn(_is1P)
	if _isOnePlayer:
		_screen.set_frame(_robotBtn1 + "/robotHeadMc", _unlockData.robot1Id + 1)
		_screen.set_shown(_robotBtn2, false)  # visible = false
		# TODO(move): `this._robotBtn1.x += 84` (see the header).
	else:
		_screen.set_frame(_robotBtn1 + "/robotHeadMc", _unlockData.robot1Id + 1)
		_screen.set_frame(_robotBtn2 + "/robotHeadMc", _unlockData.robot2Id + 1)


## `changeRobot`
func changeRobot(robotId: int, robotsMc: String) -> void:
	delCLothPanel()
	initClothPanel(robotId, robotsMc)


## `selectRobotBtn`: frame 3 marks the selected player's head button.
func selectRobotBtn(is1P: bool) -> void:
	_is1P = is1P
	if _is1P:
		_screen.set_frame(_robotBtn1, 3)
		_screen.set_frame(_robotBtn2, 1)
	else:
		_screen.set_frame(_robotBtn1, 1)
		_screen.set_frame(_robotBtn2, 3)
	_screen.set_shown(_unlockTip, false)  # visible = false
	var s = _app.session
	# GameModel.P2Robot / P2ClothId / P2HatId: no second player, 0.
	var robotId: int = s.robot if is1P else 0
	# Robot 0's clip and panel are the recorded ones: its path stays exactly the AS3's
	# `changeRobot` (no library copy, no panel hiding).
	if robotId > 0: _ensureRobot(robotId)
	# `initSetting`/`selectRobotBtn` re-address the P1 head on every tip (the DRESS UP button
	# opens a new tip); the picked robot's SWF art must replace the baked robot 0 pixels.
	_addPickedButton(robotId)
	changeRobot(robotId, _robotMc)
	_clothesPanel.changeCloth(s.body if is1P else 0, s.hat if is1P else 0)
	# The recorded tip's robot 0 preview is baked into its robotMc frame; hide it when the
	# picked robot's clip takes that frame (`robotMc.gotoAndStop(robotId + 1)`).
	_screen.set_shown(_robotMc + "/robot0", robotId == 0)
	if robotId > 0:
		# `ClothesPanel.delDis` removes the previous panel; the tip's capture shows robot 0's,
		# so hide the recorded one when another robot's panel takes its place.
		for other in 8:
			if other == robotId: continue
			var panel := __containerMc + "/Art_clothPanel" + str(other)
			if _screen.has_instance(panel): _screen.set_shown(panel, false)
	delUnlockAnimaPanel()
	if _is1P and not _unlockData.isUsed1:
		_unlockData.isUsed1 = true
		initUnlockAnimaPanel(_unlockData.unlockedP1Index)
	elif not _is1P and not _unlockData.isUsed2:
		_unlockData.isUsed2 = true
		initUnlockAnimaPanel(_unlockData.unlockedP2Index)


## The tip's `robotMc` frames hold the eight robot clips (`BOMBIT5UI_fla.robot<N>_special`)
## and `ClothesPanel.initDis` makes the panel from the library
## (`Attach.getSprite("Art_clothPanel" + robotId)`); the unlock-tip capture recorded robot 0
## only. The character-select capture records the same classes for every robot
## (`CharacterSelectUI.setRobotClothPanel`), so bring the picked robot's clip and panel in
## under the tip's own addresses; `selectRobotBtn` then shows them for `GameModel.P1Robot`.
func _ensureRobot(robotId: int) -> void:
	if robotId <= 0: return  # robot 0's clip and panel are the recorded ones
	var panel := __containerMc + "/Art_clothPanel" + str(robotId)
	var robot := _robotMc + "/robot" + str(robotId)
	if _screen.has_instance(panel) and _screen.has_instance(robot): return
	if not _screen.has_method("import_subtree"): return  # a screen without the layout copy
	var other := &"character"
	if not FileAccess.file_exists("res://scenes/swf/%s.json" % other): return
	var layout: Dictionary = SwfScreen.layout_of(other)
	var root: String = String(layout.get("screen_root", ""))
	var sourceMc := root + "/robotStage1/robotMc"
	var robotMap: Transform2D = _screen.stage_matrix_of(_robotMc) \
		* _matrix_at(layout, sourceMc).affine_inverse()
	var panelMap: Transform2D = _screen.stage_matrix_of(__containerMc + "/Art_clothPanel0") \
		* _matrix_at(layout, root + "/Art_clothPanel0").affine_inverse()
	var tipRoot: String = String(_screen.layout.get("screen_root", "")) + "/"
	var robotZero := _robotMc + "/robot0"
	var robotGolden: String = _screen.golden_path_of(robotZero).trim_suffix("/robot0") \
		+ "/robot" + str(robotId)
	var panelGolden: String = _screen.golden_path_of(__containerMc + "/Art_clothPanel0")
	_screen.import_subtree(other, root + "/Art_clothPanel" + str(robotId), tipRoot + panel, panelMap,
		panelGolden)
	_screen.import_subtree(other, sourceMc + "/robot" + str(robotId), tipRoot + robot, robotMap,
		robotGolden)
	# The library instances have no track of the tip's capture clock; the tip's recorded
	# robot0 and panel0 do, so their pop-up (`changeRobot` at the pane's opening frame) is
	# what the picked parts follow here.
	_screen.adopt_track(panel, __containerMc + "/Art_clothPanel0")
	_screen.adopt_track(robot, robotZero)
	_replace_preview(robotId, robot)


## The tip's own recorded robot clip, not character select's (different children/pose):
## show the reference capture's picture at the imported root, whose track still runs.
func _replace_preview(robotId: int, robot: String) -> void:
	if not FileAccess.file_exists(TIP_ART): return
	var data = JSON.parse_string(FileAccess.get_file_as_string(TIP_ART))
	if not data is Dictionary or not data.has(str(robotId)): return
	var piece: Dictionary = data[str(robotId)].get("preview", {})
	if piece.is_empty(): return
	var tipRoot: String = String(_screen.layout.get("screen_root", "")) + "/"
	var path := tipRoot + robot + "/swfPreview"
	if _screen.has_instance(robot + "/swfPreview"):
		# A second tip (DRESS UP after the captured one) reuses the screen's instance; the
		# previous tip's last frame hid the still, so show it again for this opening.
		_preview = robot + "/swfPreview"
		_screen.set_shown(_preview, true)
		return
	var entry := {"path": path, "parent": tipRoot + robot, "golden_path": piece.get("golden_path", path),
		"kind": "movie_clip", "name": "swfPreview", "role": "piece", "frame": 1,
		"total_frames": 1, "effective_visible": true,
		"stage_matrix": piece["at"], "render_bounds": piece["render_bounds"], "no_dump": true}
	_screen.add_piece(entry, {"1": piece})
	_preview = robot + "/swfPreview"
	# The still is the reference capture's pose: keep it behind the imported clip, whose
	# body/hat sequences are the original idle loop (`onClickIcon` restarts them too), and
	# drop it once the pane has popped so the live clip is the only robot drawn.
	var node: Node2D = _screen.node_for(path)
	if node != null: node.get_parent().move_child(node, 0)


## A layout entry's recorded stage matrix.
static func _matrix_at(layout: Dictionary, path: String) -> Transform2D:
	for entry: Dictionary in layout.get("nodes", []):
		if String(entry.path) == path and entry.get("stage_matrix") is Array:
			var m: Array = entry.stage_matrix
			return Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))
	return Transform2D.IDENTITY


## `initClothPanel`: the panel is added to `__containerMc`. `_clothesPanel.x = 142; y = 214`
## is not ported: the generated layout places `Art_clothPanel<N>` (see ClothesPanel
## `set x` / `set y`).
func initClothPanel(robotId: int, robotsMc: String) -> void:
	_clothesPanel = ClothesPanel.new(_screen, _events, robotId, robotsMc, _app, __containerMc)
	_clothesPanel.CHANGE_CLOTH.connect(onChangeCloth)
	_clothesPanel.CHANGE_HAT.connect(onChangeHat)


## `delCLothPanel`
func delCLothPanel() -> void:
	if _clothesPanel:
		_clothesPanel.CHANGE_CLOTH.disconnect(onChangeCloth)
		_clothesPanel.CHANGE_HAT.disconnect(onChangeHat)
		_clothesPanel.destroy()
		_clothesPanel = null


## `onChangeCloth`: GameModel.P1ClothId (P2ClothId has no second player to go to).
func onChangeCloth(avatarId: int) -> void:
	if _is1P:
		_app.session.body = avatarId


## `onChangeHat`: GameModel.P1HatId (P2HatId has no second player to go to).
func onChangeHat(avatarId: int) -> void:
	if _is1P:
		_app.session.hat = avatarId


## `initUnlockAnimaPanel`. `x = 142; y = 214` not ported (see UnlockAnimaPanel).
func initUnlockAnimaPanel(unlockIds: Array) -> void:
	if unlockIds.size() > 0:
		_screen.set_shown(_unlockTip, true)  # visible = true
		_unlockAnimaPanel = UnlockAnimaPanel.new(_screen, __containerMc, unlockIds, _app)


## `delUnlockAnimaPanel`
func delUnlockAnimaPanel() -> void:
	if _unlockAnimaPanel:
		_unlockAnimaPanel.destroy()
		_unlockAnimaPanel = null


## `onLastFrameHandler` (the tip clip's last-frame script)
func onLastFrameHandler() -> void:
	# `this.__mc.stop()`: the recorded timeline stops there already.
	if _preview != "":
		_screen.set_shown(_preview, false)
		_preview = ""
	if _unlockAnimaPanel:
		_unlockAnimaPanel.startPlay()


## `onClickOkBt`
func onClickOkBt(_t: String) -> void:
	destory()
	_sound("menuPress")  # SoundManger.getInstance().menuPress()


## `onRollOverHandler`
func onRollOverHandler(_t: String) -> void:
	_sound("menuTouch")


## `onOverRobotBtn1`
func onOverRobotBtn1(_t: String) -> void:
	if _screen.get_frame(_robotBtn1) == 1:
		_screen.set_frame(_robotBtn1, 2)
	_sound("menuTouch")


## `onOutRobotBtn1`
func onOutRobotBtn1(_t: String) -> void:
	if _screen.get_frame(_robotBtn1) == 2:
		_screen.set_frame(_robotBtn1, 1)


## `onClickRobotBtn1`
func onClickRobotBtn1(_t: String) -> void:
	_screen.set_text(_scoreText, str(_player[0].totalPoint))
	if _screen.get_frame(_robotBtn1) != 3:
		selectRobotBtn(true)
		if _unlockAnimaPanel:
			_unlockAnimaPanel.startPlay()
	_sound("menuPress")


## `onOverRobotBtn2`
func onOverRobotBtn2(_t: String) -> void:
	if _screen.get_frame(_robotBtn2) == 1:
		_screen.set_frame(_robotBtn2, 2)
	_sound("menuTouch")


## `onOutRobotBtn2`
func onOutRobotBtn2(_t: String) -> void:
	if _screen.get_frame(_robotBtn2) == 2:
		_screen.set_frame(_robotBtn2, 1)


## `onClickRobotBtn2` (hidden with one player; `_player[1]` exists only with two)
func onClickRobotBtn2(_t: String) -> void:
	_screen.set_text(_scoreText, str(_player[1].totalPoint))
	if _screen.get_frame(_robotBtn2) != 3:
		selectRobotBtn(false)
		if _unlockAnimaPanel:
			_unlockAnimaPanel.startPlay()
	_sound("menuPress")
