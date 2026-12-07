extends SceneTree
## The dev playground's compare mode (tools/playground/playground.gd): loading a case switches
## to comparison and the case's load point stays frozen while paused (no screen advances while
## window frames pass without game frames: the bug that made a paused Character Select drift
## away from its golden). The load points are labelled with their frame. Free play turns the
## compare panels off with a plain note.
const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const StateImage := preload("res://tools/history/state_image.gd")
const History := preload("res://tools/playground/history.gd")

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(5)
	pg.set_playing(false)
	var diff = _plugin(pg, "diff_panel")
	var peek = _plugin(pg, "reference_peek")
	_expect(diff != null and diff.diff_button.disabled and diff.summary.text.begins_with("Nothing to compare"),
		"free play: Diff vs golden is off with a plain note")
	_expect(peek == null or peek._status.text.begins_with("Nothing to compare"),
		"free play: the reference view says there is nothing to compare")
	_expect(pg.to_capture_button.disabled, "free play: ⏮ Capture is off (no load point)")

	# Load a menu case to a load point: compare mode, paused there, frozen while paused.
	await pg.load_case("character-select", "char3")
	_expect(pg.mode == "compare" and pg._compare_box.visible, "loading a case switches to compare mode")
	_expect(pg._session_label.text == "Comparing character-select to char3", "the side bar names the comparison (%s)" % pg._session_label.text)
	var label := ""
	for index in pg.capture_option.item_count:
		if String(pg.capture_option.get_item_metadata(index)) == "char3":
			label = pg.capture_option.get_item_text(index)
	_expect(label == "Stop at char3 · frame %d" % int(pg.capture_frames["char3"]), "a load point is labelled with its frame (%s)" % label)
	_expect(int(pg.runner.frame) == int(pg.capture_frames["char3"]), "the load stops on char3's frame")
	_expect(pg.status_label.text.is_empty(), "a load that reaches its point has no problem note (%s)" % pg.status_label.text)
	_expect(diff != null and not diff.diff_button.disabled, "compare: Diff vs golden is on")
	var before := StateImage.capture([pg.app], History.CONFIG).digest()
	for i in 90:
		await process_frame
	var after := StateImage.capture([pg.app], History.CONFIG).digest()
	_expect(before == after, "the paused load point stays frozen over 90 window frames")

	# Back to free play: the panels go quiet again.
	await pg.start_free(6)
	_expect(pg.mode == "free" and pg._free_box.visible, "New session returns to free play")
	_expect(diff != null and diff.diff_button.disabled, "free play again: Diff vs golden is off")
	_finish()


func _plugin(pg, name: String):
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
		print("PASS: %d playground compare mode checks" % checks)
	quit(1 if failures > 0 else 0)
