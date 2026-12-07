extends SceneTree
## The dev playground's session files (tools/playground/playground.gd `save_session`,
## `open_session`; the format is tools/playground/session_file.gd): a free play with a
## shortcut, a round, keys and a Spawn action is saved, the playground starts over, and opening
## the file rebuilds the same play to the same frame with the same state (a StateImage digest
## of the whole app). The session's temporary folder exists while the session runs and is
## deleted when the next one starts; nothing is written to the workspace.
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StateImage := preload("res://tools/history/state_image.gd")
const History := preload("res://tools/playground/history.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")

var failures := 0
var checks := 0
var pg = null


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(77)
	pg.set_playing(false)
	var first_dir: String = pg.session_dir
	_expect(not first_dir.is_empty() and DirAccess.dir_exists_absolute(first_dir), "the session has a temporary folder")
	_expect(not first_dir.begins_with(ProjectSettings.globalize_path("res://")), "the temporary folder is outside the workspace (%s)" % first_dir)

	await pg.step(15)
	pg.go_to("show_character_select")
	await pg.step(30)
	pg.start_round(1, String(StageSets.available_sets()[0]), "arcade")
	await pg.step(90)
	_key(KEY_DOWN, true)
	await pg.step(12)
	_key(KEY_DOWN, false)
	_key(KEY_SPACE, true)
	await pg.step(1)
	_key(KEY_SPACE, false)
	var spawn = _plugin("spawn_panel")
	if spawn != null:
		spawn.give(&"speed")
	await pg.step(40)
	await pg._frame_end()
	var head := int(pg.runner.frame)
	var changes: int = pg.journal.size()
	var live := _digest()

	var path := OS.get_temp_dir().path_join("playground-session-check-%d.session.json" % OS.get_process_id())
	_expect(pg.save_session(path) == OK, "Save session writes the file")
	var text := FileAccess.get_file_as_string(path)
	_expect(not text.contains(ProjectSettings.globalize_path("res://")) and not text.contains(OS.get_environment("HOME")),
		"the file holds no machine paths")

	# Start over (a new session), then open the file.
	await pg.start_free(5)
	_expect(not DirAccess.dir_exists_absolute(first_dir), "starting over deletes the old session's temporary folder")
	var ok: bool = await pg.open_session(path)
	_expect(ok, "Open session reads the file")
	await pg._frame_end()
	_expect(pg.mode == "free" and pg.session_seed == 77, "the opened session is the saved free play (seed %d)" % pg.session_seed)
	_expect(int(pg.runner.frame) == head, "it is rebuilt to the saved frame %d (got %d)" % [head, int(pg.runner.frame)])
	_expect(pg.journal.size() == changes, "with every change (%d of %d)" % [pg.journal.size(), changes])
	_expect(_digest() == live, "the rebuilt state equals the saved play's")

	# Going back inside the opened session works like any other (keyframes were taken).
	await pg.seek(head - 50)
	_expect(int(pg.runner.frame) == head - 50, "the opened session can go back")
	DirAccess.remove_absolute(path)

	var bad := OS.get_temp_dir().path_join("playground-session-check-bad-%d.json" % OS.get_process_id())
	var file := FileAccess.open(bad, FileAccess.WRITE)
	file.store_string("{\"format\": \"something else\"}")
	file.close()
	var opened_bad: bool = await pg.open_session(bad)
	_expect(not opened_bad and pg.status_label.text.contains("This is not a playground session file."),
		"a wrong file is refused with a plain sentence (%s)" % pg.status_label.text)
	DirAccess.remove_absolute(bad)
	_finish()


func _digest() -> int:
	var roots: Array[Node] = [pg.app]
	return StateImage.capture(roots, History.CONFIG).digest()


func _key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	pg._send_to_game(event)


func _plugin(name: String):
	for child in pg.get_children():
		if child.get_script() != null and String(child.get_script().resource_path).get_file().get_basename() == name:
			return child
	return null


func _expect(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL: " + what)


func _finish() -> void:
	if failures == 0:
		print("PASS: %d playground session checks" % checks)
	quit(1 if failures > 0 else 0)
