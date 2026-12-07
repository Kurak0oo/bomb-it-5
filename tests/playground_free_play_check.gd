extends SceneTree
## The dev playground's free play (tools/playground/playground.gd): the side bar's shortcuts
## open a screen (`go_to`) and start a round with a chosen robot, map and mode (`start_round`)
## in the real game; both are journalled, so going back before them shows the screen that was
## there and going forward again redoes them at their frames. Free play's timeline is the
## session so far.
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const SEED := 99

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	_expect(pg.mode == "free", "the playground starts in free play")
	_expect(pg._session_label.text == "Free play · seed %d" % SEED, "the side bar names the session (%s)" % pg._session_label.text)
	_expect(pg._free_box.visible and not pg._compare_box.visible, "the free play controls show, the case picker does not")
	await pg.step(20)

	# Go to Character Select.
	pg.go_to("show_character_select")
	var went_at := int(pg.runner.frame)
	await pg.step(60)
	_expect(pg.app.current == &"character", "Go to Characters opens Character Select (%s)" % pg.app.current)
	_expect(pg.journal.any(func(e): return e.kind == "go_to" and int(e.frame) == went_at), "the shortcut is journalled at its frame")

	# Start a round: robot 3 (Gold), the first available map, Battle Royale.
	var map := String(StageSets.available_sets()[0])
	pg.start_round(3, map, "kill")
	var round_at := int(pg.runner.frame)
	await pg.step(40)
	_expect(pg.game() != null, "Start round starts a round")
	var session = pg.app.session
	_expect(session.robot == 3 and session.mode == &"kill" and String(session.current_set) == map,
		"the round has the chosen robot, mode and map (%d, %s, %s)" % [session.robot, session.mode, session.current_set])
	_expect(int(pg.timeline.total) >= round_at + 40, "free play's timeline is the session so far (%d)" % pg.timeline.total)

	# Back before the round: Character Select again; forward: the round is redone.
	await pg.seek(round_at - 3)
	_expect(int(pg.runner.frame) == round_at - 3, "seek back lands on frame %d (got %d)" % [round_at - 3, int(pg.runner.frame)])
	_expect(pg.game() == null and pg.app.current == &"character", "before the round, Character Select is back (%s)" % pg.app.current)
	await pg.seek(round_at + 20)
	_expect(pg.game() != null and pg.app.session.mode == &"kill", "forward again, the round is redone at its frame")

	# Before Go to: the title (or menu) again, not Character Select.
	await pg.seek(went_at - 2)
	_expect(pg.app.current != &"character", "before Go to, Character Select is not open (%s)" % pg.app.current)
	_finish()


func _expect(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: " + what)


func _finish() -> void:
	if failures == 0:
		print("PASS: %d playground free play checks" % checks)
	quit(1 if failures > 0 else 0)
