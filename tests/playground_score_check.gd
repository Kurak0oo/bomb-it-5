extends SceneTree
## The playground's Spawn panel gives the session score (tools/playground/spawn_panel.gd): a
## typed value or the one-click Max (the last `Looks.THRESHOLDS` entry). Finishing the round
## opens the score screen, whose own `OnePScoreUI.unlockCloth` unlocks every look the total
## reaches, so the dress-up tip offers the whole panel without playing for it; the Spawn
## panel never writes `store.unlocks` itself. Free play starts with every look unlocked (its
## save file, owner 2026-12-14); this check clears that first to test the score path. The change is journalled like every other playground
## action: seeking back before it restores the round's own total, seeking forward redoes it.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/playground_score_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const Looks := preload("res://scripts/looks.gd")
const SEED := 4242
const ROBOT := 2
## Between the second and third thresholds: exactly looks 1 and 2.
const TYPED_SCORE := 7200

var pg = null
var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	# Free play starts with every look of every robot unlocked (owner, 2026-12-14).
	var every: Array = range(1, Looks.THRESHOLDS.size() + 1)
	var locked_robots := []
	for robot in 8:
		if pg.app.store.unlocks.get(str(robot), []) != every:
			locked_robots.append(robot)
	_expect(locked_robots.is_empty(),
		"free play starts with every look unlocked (not robots %s)" % [locked_robots])
	# The score path below unlocks from nothing, as a fresh save would; the
	# history starts again from here so seeking back keeps it.
	pg.app.store.unlocks = {}
	pg.history.reset(pg.app)

	var map := String(StageSets.available_sets()[0])
	pg.start_round(ROBOT, map, "arcade")
	await pg.step(40)
	_expect(pg.game() != null, "the playground runs a round for the score control")
	var spawn = pg.find_child("SpawnPanel", false, false)
	_expect(spawn != null, "the Spawn panel is installed")
	if pg.game() == null or spawn == null:
		_finish()
		return
	var has_controls: bool = spawn.has_method("set_score") and spawn.has_method("max_score")
	_expect(has_controls, "the Spawn panel has the score controls")
	if not has_controls:
		_finish()
		return

	# The typed value: the session total the score screen reads.
	spawn.set_score(TYPED_SCORE)
	var scored_at := int(pg.runner.frame)
	_expect(pg.app.session.total_score == TYPED_SCORE,
		"Set score gives the session %d (got %d)" % [TYPED_SCORE, pg.app.session.total_score])
	var journalled := false
	for entry in pg.journal:
		if String(entry.kind) == "score" and int(entry.args[0]) == TYPED_SCORE:
			journalled = true
	_expect(journalled, "the score change is journalled at its frame")

	# History: before the change the round's own total; forward again the given one.
	await pg.seek(scored_at - 2)
	_expect(pg.app.session.total_score == 0,
		"before the score change the session total is the round's own (got %d)"
		% pg.app.session.total_score)
	await pg.seek(scored_at + 2)
	_expect(pg.app.session.total_score == TYPED_SCORE,
		"forward again, the journalled score is redone (got %d)" % pg.app.session.total_score)

	# The one-click maximum, then the round ends through the game's own level_settled signal.
	spawn.max_score()
	_expect(pg.app.session.total_score == int(Looks.THRESHOLDS.back()),
		"Max gives the session the last unlock threshold %d (got %d)"
		% [Looks.THRESHOLDS.back(), pg.app.session.total_score])
	var finished = pg.game()
	if finished != null:
		finished.level_settled.emit({"outcome": &"won", "result_score": 0,
			"actors": {&"human": {"lives": 3}}, "result_breakdown": {}})
	await pg.step(2)
	_expect(pg.app.current == &"score", "finishing the round opens the score screen (%s)" % pg.app.current)
	var score = pg.app.screen.get_child(0) if pg.app.current == &"score" else null
	_expect(score != null, "the score screen is built")
	if score != null:
		_expect(String(score.get_text("total")) == str(Looks.THRESHOLDS.back()),
			"the score screen shows the given total (%s)" % score.get_text("total"))

	var want: Array[int] = []
	for n in range(1, Looks.THRESHOLDS.size() + 1):
		want.append(n)
	var unlocked: Array = pg.app.store.unlocks.get(str(ROBOT), [])
	_expect(unlocked == want, "every look of robot %d is unlocked (got %s)" % [ROBOT, unlocked])

	# The automatic unlock tip opens on the score screen with an unlocked (frame 1) icon for
	# every hat and outfit of the picked robot.
	if score != null and pg.app.current == &"score":
		_expect(score.is_shown("UI_UNLOCK_TIP"), "the unlocks open the dress-up tip")
		var panel := "UI_UNLOCK_TIP/containerMc/Art_clothPanel%d" % ROBOT
		var locked := []
		for n in range(1, Looks.THRESHOLDS.size() + 1):
			var look: Array = Looks.look(ROBOT, n)
			var icon_name: String = "hat%d" if look[0] == &"hat" else "icon%d"
			var icon: String = panel + "/" + (icon_name % int(look[1]))
			if not score.has_instance(icon) or score.get_frame(icon) != 1:
				locked.append(icon)
		_expect(locked.is_empty(), "every outfit and hat in the tip is unlocked (locked %s)" % [locked])
	_finish()


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: " + label)


func _finish() -> void:
	print("%s: %d playground score checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)
