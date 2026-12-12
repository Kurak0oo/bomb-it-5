extends Node
## Dev playground plugin: the compare fixtures' round changes as panel buttons. A case drives
## these through the CaseRunner (`ai-stop N`, `pickup KIND`, `reposition X Y`); here a person
## does the same to the paused round. Every action calls the Game method the runner calls and
## writes one line to a small log.
##
## With the playground's "Move player here" or "Place pickup here" click tool, a click on the
## board moves the player to that cell or puts the chosen pickup there. Stop AI N toggles to
## Resume AI N (`Game.resume_ai`, playground only); the label follows `Game.stopped_ai`, so a seat
## the case stopped (`ai-stop`) can be resumed too.
##
## Every action is journalled with the playground (`record_action`), so going back and stepping
## forward redoes it at its frame.
##
## The score row gives the session's running total (the score screen's `total`): type a value,
## press Set score, or press Max for the highest `Looks.THRESHOLDS` entry. The next score
## screen unlocks the looks the total reaches through the game's own `OnePScoreUI.unlockCloth`;
## nothing here writes `store.unlocks`.
##
## The controls follow the loaded app: disabled on the title screen and while the round has no
## actors (`state.actors` empty), re-checked on `case_loaded` and `stepped`.

const BoardGeometry := preload("res://tools/playground/board_geometry.gd")
const Looks = preload("res://scripts/looks.gd")
## The typed score's upper bound (the display's total is an int; the unlock maximum is 48000).
const SCORE_LIMIT := 999999
const KINDS: Array[StringName] = [&"capacity", &"power", &"speed", &"life", &"shield",
	&"invincible", &"landmine", &"flamer", &"laser", &"hammer", &"triple", &"shotgun",
	&"boxing", &"car", &"moto", &"horse", &"dragon", &"kick", &"coin"]
## Ride pickups keep the original's class names as ids (`MotoCycleProp`, `HorseProp`,
## `DragonProp`), but their clips draw a skateboard (`_Skateboard`), a frog (`_forg`) and a
## mammoth (`_Elephant`): the menu names what you see, with the id in brackets.
const LABELS := {&"moto": "skateboard (moto)", &"horse": "frog (horse)", &"dragon": "mammoth (dragon)"}
const LOG_LINES := 4
const CLICK_MOVE := 2
const CLICK_PLACE := 3

var _playground = null
var _kind_option: OptionButton
var _give_button: Button
var _score_spin: SpinBox
var _score_button: Button
var _max_button: Button
var _stop_buttons: Array[Button] = []
var _spin_x: SpinBox
var _spin_y: SpinBox
var _move_button: Button
var _log: Label
var _lines: Array[String] = []
var _controls: Array[Control] = []


func setup(playground) -> void:
	name = "SpawnPanel"
	_playground = playground
	var box: VBoxContainer = playground.add_section("Spawn", true) if playground.has_method("add_section") \
		else playground.plugin_box

	var give_row := HBoxContainer.new()
	box.add_child(give_row)
	_kind_option = OptionButton.new()
	_kind_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for kind in KINDS:
		_kind_option.add_item(String(LABELS.get(kind, kind)))
	give_row.add_child(_kind_option)
	_give_button = Button.new()
	_give_button.text = "Give"
	_give_button.tooltip_text = "Put the pickup on the player's cell (the `pickup KIND` fixture)"
	_give_button.pressed.connect(func() -> void:
		var index: int = maxi(0, _kind_option.selected)
		give(KINDS[index]))
	give_row.add_child(_give_button)

	var score_row := HBoxContainer.new()
	box.add_child(score_row)
	_score_spin = _spin(SCORE_LIMIT, "score ")
	_score_spin.custom_minimum_size = Vector2(112, 0)
	score_row.add_child(_score_spin)
	_score_button = Button.new()
	_score_button.text = "Set score"
	_score_button.tooltip_text = "Set the session's running total: the next score screen unlocks the looks it reaches"
	_score_button.pressed.connect(func() -> void: set_score(int(_score_spin.value)))
	score_row.add_child(_score_button)
	_max_button = Button.new()
	_max_button.text = "Max"
	_max_button.tooltip_text = "Set the session score to the last unlock threshold (%d)" % Looks.THRESHOLDS.back()
	_max_button.pressed.connect(func() -> void: max_score())
	score_row.add_child(_max_button)

	var stop_row := HBoxContainer.new()
	box.add_child(stop_row)
	for seat in [1, 2, 3]:
		var button := Button.new()
		button.text = "Stop AI %d" % seat
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.pressed.connect(func() -> void:
			if _is_stopped(seat):
				resume_ai(seat)
			else:
				stop_ai(seat))
		stop_row.add_child(button)
		_stop_buttons.append(button)

	var move_row := HBoxContainer.new()
	box.add_child(move_row)
	_spin_x = _spin(16, "x ")
	_spin_y = _spin(14, "y ")
	move_row.add_child(_spin_x)
	move_row.add_child(_spin_y)
	_move_button = Button.new()
	_move_button.text = "Move player"
	_move_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_move_button.pressed.connect(func() -> void:
		move_player(Vector2i(int(_spin_x.value), int(_spin_y.value))))
	move_row.add_child(_move_button)

	if playground.has_method("set_click_tool"):
		var tool_row := HBoxContainer.new()
		box.add_child(tool_row)
		for entry in [["Click to move", CLICK_MOVE], ["Click to place", CLICK_PLACE]]:
			var tool_button := Button.new()
			tool_button.text = String(entry[0])
			tool_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var tool: int = entry[1]
			tool_button.pressed.connect(func() -> void: playground.set_click_tool(tool))
			tool_row.add_child(tool_button)
		playground.stage_clicked.connect(_on_stage_clicked)

	_log = Label.new()
	_log.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_log.custom_minimum_size = Vector2(0, 18)
	_log.add_theme_color_override("font_color", Color(0.62, 0.65, 0.7))
	box.add_child(_log)

	_controls = [_kind_option, _give_button, _score_spin, _score_button, _max_button, _spin_x, _spin_y, _move_button]
	_controls.append_array(_stop_buttons)
	playground.case_loaded.connect(_on_case_loaded)
	playground.stepped.connect(_on_stepped)
	if playground.has_method("register_action"):
		playground.register_action("give", func(kind: StringName) -> void: give(kind))
		playground.register_action("place", func(cell: Vector2i, kind: StringName) -> void: place_pickup(cell, kind))
		playground.register_action("stop_ai", func(seat: int) -> void: stop_ai(seat))
		playground.register_action("resume_ai", func(seat: int) -> void: resume_ai(seat))
		playground.register_action("move", func(cell: Vector2i) -> void: move_player(cell))
		playground.register_action("score", func(value: int) -> void: set_score(value))
	_refresh_enabled()


## The `pickup KIND` fixture: `Game.give_pickup` puts the pickup on the human's cell; the next
## round tick collects it.
func give(kind: StringName) -> void:
	var running = _game()
	if running == null:
		return
	running.give_pickup(kind)
	_record("give", [kind])
	_note("frame %d: gave %s" % [_frame(), kind])


## Give the session its running total (the score screen's `total`): the next score screen
## unlocks the looks whose `Looks.THRESHOLDS` it reaches, through `OnePScoreUI.unlockCloth` as
## a played session does. The change is journalled like every other playground action.
func set_score(value: int) -> void:
	if _game() == null:
		return
	var app = _playground.app
	if app == null or not is_instance_valid(app):
		return
	var session = app.get("session")
	if session == null:
		return
	var score: int = maxi(0, value)
	session.total_score = score
	_score_spin.value = score
	_record("score", [score])
	_note("frame %d: session score %d" % [_frame(), score])


## The one-click maximum: the highest `Looks.THRESHOLDS` entry, so the next score screen
## unlocks every look.
func max_score() -> void:
	set_score(int(Looks.THRESHOLDS.back()))


## Put a pickup on any cell (the same pickups map `Game.give_pickup` writes).
func place_pickup(cell: Vector2i, kind: StringName) -> void:
	var running = _game()
	if running == null:
		return
	running.simulation.pickups()[cell] = kind
	_record("place", [cell, kind])
	_note("frame %d: placed %s at %d,%d" % [_frame(), kind, cell.x, cell.y])


## The `ai-stop N` fixture: `Game.stop_ai` gives the AI robot at roster seat N no more commands.
func stop_ai(seat: int) -> void:
	var running = _game()
	if running == null:
		return
	running.stop_ai(seat)
	_record("stop_ai", [seat])
	_refresh_stop_labels()
	_note("frame %d: stopped AI %d" % [_frame(), seat])


## Undo `stop_ai`: `Game.resume_ai` gives the seat its AI controller back.
func resume_ai(seat: int) -> void:
	var running = _game()
	if running == null:
		return
	running.resume_ai(seat)
	_record("resume_ai", [seat])
	_refresh_stop_labels()
	_note("frame %d: resumed AI %d" % [_frame(), seat])


## The `reposition X Y` fixture: `Game.reposition_human` puts the player on that floor cell.
func move_player(cell: Vector2i) -> void:
	var running = _game()
	if running == null:
		return
	running.reposition_human(cell)
	_record("move", [cell])
	_spin_x.value = cell.x
	_spin_y.value = cell.y
	_note("frame %d: moved player to %d,%d" % [_frame(), cell.x, cell.y])


func _on_stage_clicked(tool: int, point: Vector2) -> void:
	if tool != CLICK_MOVE and tool != CLICK_PLACE:
		return
	if _game() == null:
		_note("no round running")
		return
	var cell := BoardGeometry.stage_to_cell(BoardGeometry.board_layout(), point)
	if cell.x < 0 or cell.y < 0 or cell.x > int(_spin_x.max_value) or cell.y > int(_spin_y.max_value):
		_note("(%d, %d) is off the board" % [cell.x, cell.y])
		return
	if tool == CLICK_MOVE:
		move_player(cell)
	else:
		place_pickup(cell, KINDS[maxi(0, _kind_option.selected)])
	_playground.overlay.queue_redraw()


func _game():
	if _playground == null:
		return null
	var running = _playground.game()
	if running == null or not is_instance_valid(running):
		return null
	var state = running.get("state")
	if not state is Dictionary or state.is_empty():
		return null
	var actors = state.get("actors", {})
	if not actors is Dictionary or actors.is_empty():
		return null
	return running


func _frame() -> int:
	return int(_playground.runner.frame) if _playground.runner != null else 0


func _spin(maximum: int, prefix: String) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = 0
	spin.max_value = maximum
	spin.step = 1
	spin.allow_greater = false
	spin.allow_lesser = false
	spin.prefix = prefix
	spin.custom_minimum_size = Vector2(72, 0)
	return spin


func _note(line: String) -> void:
	_lines.append(line)
	while _lines.size() > LOG_LINES:
		_lines.pop_front()
	_log.text = "\n".join(_lines)


func _record(kind: String, args: Array) -> void:
	if _playground.has_method("record_action"):
		_playground.record_action(kind, args)


## Whether the running round's AI at roster seat N is stopped (by this panel or by the case).
func _is_stopped(seat: int) -> bool:
	var running = _game()
	if running == null:
		return false
	var stopped = running.get("stopped_ai")
	return stopped is Dictionary and stopped.has(seat)


func _refresh_stop_labels() -> void:
	for index in _stop_buttons.size():
		var seat := index + 1
		_stop_buttons[index].text = ("Resume AI %d" if _is_stopped(seat) else "Stop AI %d") % seat


func _refresh_enabled() -> void:
	var on: bool = _game() != null
	for control in _controls:
		if control is BaseButton:
			(control as BaseButton).disabled = not on
		elif control is SpinBox:
			(control as SpinBox).editable = on


func _on_case_loaded(_case_name: String, _capture_name: String) -> void:
	_refresh_stop_labels()
	_refresh_enabled()


func _on_stepped(_frame_number: int) -> void:
	_refresh_stop_labels()
	_refresh_enabled()
