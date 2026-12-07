extends SceneTree
## The playground's history puts the round's display back on the frame it was live: after a
## seek, the robots must be made on the same round tick and their blink loops (`~loopN` art,
## scripts/ui/game_actors.gd) must stand on the same frame as they did live. The map-loading
## gate that makes the robots (`App._game_screen`) is part of the history, not a lambda's
## captured local, or a rebuild from a keyframe taken while the map loads makes them a tick
## late and every blink loop is one frame behind. Headless: no renderer needed.
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const SEED := 4242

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
	pg.start_round(2, String(StageSets.available_sets()[0]), "kill")

	# Live: the frame the robots are made on, and their loop ages there and ten frames on.
	var robots_at := -1
	var ages_at := {}
	var ages_later := {}
	for i in 200:
		if i > 0:
			await pg.step(1)
		if not _robots(pg).is_empty():
			robots_at = int(pg.runner.frame)
			ages_at = _ages(pg)
			break
	_expect(robots_at > 35, "the map loads after the first keyframe (robots at %d)" % robots_at)
	if robots_at <= 35:
		_finish()
		return
	var later := robots_at + 10
	while int(pg.runner.frame) < later:
		await pg.step(1)
	ages_later = _ages(pg)

	# Seek back to a keyframe taken while the map was still loading, then go forward again.
	var keyframe := int(pg.history.nearest(robots_at - 1))
	_expect(keyframe >= 0 and keyframe < robots_at, "a keyframe before the robots (%d)" % keyframe)
	await pg.seek(keyframe)
	_expect(int(pg.runner.frame) == keyframe, "the seek lands on keyframe %d (got %d)" % [keyframe, int(pg.runner.frame)])
	while int(pg.runner.frame) < robots_at:
		await pg.step(1)
	_expect(not _robots(pg).is_empty(), "robots are made on their live frame (%d) after the seek" % robots_at)
	_expect(_ages(pg) == ages_at, "their blink loops are on the live frame at %d" % robots_at)
	while int(pg.runner.frame) < later:
		await pg.step(1)
	_expect(_ages(pg) == ages_later, "their blink loops stay on the live frame at %d" % later)
	_finish()


## The round's robot views (GameActors), or {} before the round's screen has them.
func _robots(pg) -> Dictionary:
	var screen = pg.app.get("_game_swf")
	if screen == null or not is_instance_valid(screen) or not screen.has_meta("actors"):
		return {}
	var actors = screen.get_meta("actors")
	if actors == null:
		return {}
	return actors.get("_robots")


## actor id -> the blink loop frame its view is on.
func _ages(pg) -> Dictionary:
	var ages := {}
	var robots := _robots(pg)
	for id in robots:
		ages[id] = int(robots[id].get("loop_age", -1))
	return ages


func _expect(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: " + what)


func _finish() -> void:
	if failures == 0:
		print("PASS: %d history display checks" % checks)
	quit(1 if failures > 0 else 0)
