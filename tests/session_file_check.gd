extends SceneTree
## The playground's versioned session file (tools/playground/session_file.gd): the choices, seed
## and journalled changes round-trip through JSON, including InputEvent arguments, and every
## malformed file is refused with a plain sentence.
##
## Run:
##   godot --headless --path . --script res://tests/session_file_check.gd

const SessionFile := preload("res://tools/playground/session_file.gd")

const TOP_LEVEL_KEYS := ["format", "version", "mode", "seed", "case", "capture", "head_frame", "screen", "journal"]

var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var journal := _journal()
	var session := _free_session(journal)

	# The text is JSON with exactly the documented top-level keys, in order, and integer
	# numbers are written without a fractional part.
	var text := SessionFile.to_text(session)
	_expect(not text.is_empty(), "to_text writes a free session")
	var json := JSON.new()
	_expect(json.parse(text) == OK, "the session text is JSON")
	var parsed = json.data
	_expect(parsed is Dictionary, "the session text is a JSON object")
	if parsed is Dictionary:
		_expect(parsed.keys() == TOP_LEVEL_KEYS, "the top-level keys are exactly the documented ones")
		_expect(parsed.get("format") == "bomb-it-playground-session", "the format is written")
		_expect(int(parsed.get("version", 0)) == 1, "the version is written")
		_expect(int(parsed.get("seed", 0)) == 4242, "the seed is written")
		_expect(not text.contains("4242.0"), "the seed is written as an integer")
		_expect(not text.contains("900.0"), "the head frame is written as an integer")
		_expect(text.contains("\"frame\": 900,"), "a journal frame is written as an integer")

	# The free session round-trips field by field.
	var decoded_result := SessionFile.from_text(text)
	_expect(decoded_result.get("ok") == true, "the free session decodes")
	var decoded: Dictionary = decoded_result.get("session", {})
	_expect(String(decoded.get("mode", "")) == "free", "the free mode round-trips")
	_expect(typeof(decoded.get("seed")) == TYPE_INT, "the decoded seed is an int")
	_expect(int(decoded.get("seed", 0)) == 4242, "the decoded seed round-trips")
	_expect(typeof(decoded.get("head_frame")) == TYPE_INT, "the decoded head frame is an int")
	_expect(int(decoded.get("head_frame", 0)) == 900, "the decoded head frame round-trips")
	_expect(String(decoded.get("case", "")) == "", "the free case is empty")
	_expect(String(decoded.get("capture", "")) == "", "the free capture is empty")
	var decoded_journal: Array = decoded.get("journal", [])
	_expect(decoded_journal.size() == journal.size(), "the free journal keeps its count")
	for index in journal.size():
		if index >= decoded_journal.size():
			break
		var before: Dictionary = journal[index]
		var after: Dictionary = decoded_journal[index]
		_expect(typeof(after.get("frame")) == TYPE_INT, "change %d decodes its frame as an int" % (index + 1))
		_expect(int(after.get("frame", -1)) == int(before.frame), "change %d keeps its frame" % (index + 1))
		_expect(String(after.get("kind", "")) == String(before.kind), "change %d keeps its kind" % (index + 1))
		var before_args: Array = before.args
		var after_args: Array = after.get("args", [])
		_expect(after_args.size() == before_args.size(), "change %d keeps its argument count" % (index + 1))
		for arg_index in mini(before_args.size(), after_args.size()):
			_expect(_same_arg(before_args[arg_index], after_args[arg_index]),
				"change %d argument %d round-trips" % [index + 1, arg_index + 1])

	# A compare session keeps its case and capture.
	var compare := _compare_session(journal)
	var compare_result := SessionFile.from_text(SessionFile.to_text(compare))
	_expect(compare_result.get("ok") == true, "the compare session decodes")
	var compare_decoded: Dictionary = compare_result.get("session", {})
	_expect(String(compare_decoded.get("mode", "")) == "compare", "the compare mode round-trips")
	_expect(int(compare_decoded.get("seed", -1)) == 0, "the compare seed is 0")
	_expect(String(compare_decoded.get("case", "")) == "gameplay-cinema-item", "the compare case round-trips")
	_expect(String(compare_decoded.get("capture", "")) == "drop", "the compare capture round-trips")
	_expect(int(compare_decoded.get("head_frame", 0)) == 1234, "the compare head frame round-trips")
	_expect((compare_decoded.get("journal", []) as Array).size() == journal.size(),
		"the compare journal keeps its count")

	# A phone-shape session keeps its screen shape and its touch input (checkpoint 6); a file
	# without "screen" opens on the original stage.
	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.pressed = true
	touch.position = Vector2(120.5, 600.25)
	var drag := InputEventScreenDrag.new()
	drag.index = 0
	drag.position = Vector2(150.0, 580.0)
	drag.relative = Vector2(29.5, -20.25)
	var phone := {"mode": "free", "seed": 77, "case": "", "capture": "", "head_frame": 12, "screen": 2,
		"journal": [{"frame": 10, "kind": "input", "args": [touch]},
			{"frame": 11, "kind": "input", "args": [drag]}]}
	var phone_back := SessionFile.from_text(SessionFile.to_text(phone))
	_expect(phone_back.get("ok") == true, "a phone-shape session with touch input decodes")
	var phone_session: Dictionary = phone_back.get("session", {})
	_expect(int(phone_session.get("screen", -1)) == 2, "the screen shape round-trips")
	var phone_journal: Array = phone_session.get("journal", [])
	var touch_back = phone_journal[0].args[0] if phone_journal.size() == 2 else null
	var drag_back = phone_journal[1].args[0] if phone_journal.size() == 2 else null
	_expect(touch_back is InputEventScreenTouch and touch_back.index == 0 and touch_back.pressed
		and touch_back.position == touch.position, "a screen touch round-trips")
	_expect(drag_back is InputEventScreenDrag and drag_back.index == 0
		and drag_back.position == drag.position and drag_back.relative == drag.relative,
		"a screen drag round-trips")
	var old_text := SessionFile.to_text(phone).replace("\"screen\": 2,", "")
	var old_back := SessionFile.from_text(old_text)
	_expect(old_back.get("ok") == true and int(old_back.get("session", {}).get("screen", -1)) == 0,
		"a file without a screen shape opens on the original stage")

	# save() and open() on a real file under the cache (or temp) directory.
	var directory := OS.get_cache_dir()
	if directory.is_empty():
		directory = OS.get_temp_dir()
	var path := directory.path_join("bomb-it-session-check-%d.json" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(directory)
	_expect(SessionFile.save(path, session) == OK, "save writes a session file")
	_expect(FileAccess.file_exists(path), "save leaves the session file on disk")
	var opened := SessionFile.open(path)
	_expect(opened.get("ok") == true, "open reads the session file back")
	var opened_session: Dictionary = opened.get("session", {})
	_expect(int(opened_session.get("seed", 0)) == 4242, "the opened session keeps its seed")
	_expect((opened_session.get("journal", []) as Array).size() == journal.size(),
		"the opened session keeps its journal")
	DirAccess.remove_absolute(path)
	_expect(not FileAccess.file_exists(path), "the test session file is deleted")

	# Every validation refusal, with its exact sentence.
	var bad: Dictionary = SessionFile.encode(session).duplicate(true)
	bad["format"] = "something-else"
	_expect(String(SessionFile.decode(bad).get("error", "")) == "This is not a playground session file.",
		"a wrong format is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad.erase("format")
	_expect(String(SessionFile.decode(bad).get("error", "")) == "This is not a playground session file.",
		"a missing format is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["version"] = 2
	_expect(String(SessionFile.decode(bad).get("error", ""))
		== "This session file is version 2; this playground reads version 1.",
		"a newer version is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["mode"] = "bogus"
	_expect(String(SessionFile.decode(bad).get("error", "")) == "Unknown session mode \"bogus\".",
		"an unknown mode is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["mode"] = "compare"
	bad["case"] = ""
	_expect(String(SessionFile.decode(bad).get("error", "")) == "A compare session file needs a case name.",
		"a compare session without a case is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["journal"] = [{"frame": 0, "kind": "go_to"}]
	_expect(String(SessionFile.decode(bad).get("error", "")) == "Change 1 is malformed.",
		"a change without arguments is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["journal"] = [{"frame": 5, "kind": "go_to", "args": []},
		{"frame": 4, "kind": "go_to", "args": []}]
	_expect(String(SessionFile.decode(bad).get("error", "")) == "Change 2 is malformed.",
		"decreasing change frames are refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["journal"] = [{"frame": 0, "kind": "go_to", "args": [{"t": "bogus"}]}]
	_expect(String(SessionFile.decode(bad).get("error", ""))
		== "Change 1 has an argument of unknown type \"bogus\".", "an unknown argument type is refused")
	bad = SessionFile.encode(session).duplicate(true)
	bad["journal"] = [{"frame": 0, "kind": "go_to", "args": []},
		{"frame": 1, "kind": "go_to", "args": [{"t": "nope"}]}]
	_expect(String(SessionFile.decode(bad).get("error", ""))
		== "Change 2 has an argument of unknown type \"nope\".", "the change number in an argument error is 1-based")
	var malformed_json := SessionFile.from_text("{not json")
	_expect(String(malformed_json.get("error", "")).begins_with("The file is not JSON (line "),
		"bad JSON is refused with its line")

	# Objects other than the three input events cannot be journalled; save reports invalid data.
	var joypad := InputEventJoypadButton.new()
	joypad.button_index = JOY_BUTTON_A
	joypad.pressed = true
	var invalid := session.duplicate(true)
	invalid["journal"] = [{"frame": 0, "kind": "give", "args": [joypad]}]
	_expect(String(SessionFile._encode_session(invalid).get("error", ""))
		== "Cannot save an argument of type InputEventJoypadButton in a give change.",
		"an object argument is refused with its exact sentence")
	var invalid_path := path + ".invalid"
	# save() must push_error by contract; silence that expected line so the suite's own output
	# stays clean for tools/run_checks.sh.
	var print_errors := Engine.print_error_messages
	Engine.print_error_messages = false
	var save_result := SessionFile.save(invalid_path, invalid)
	Engine.print_error_messages = print_errors
	_expect(save_result == ERR_INVALID_DATA,
		"save returns ERR_INVALID_DATA for an object argument")
	_expect(not FileAccess.file_exists(invalid_path), "an invalid session is not written")

	_finish()


## One entry of every kind the playground journals today.
func _journal() -> Array:
	var key_press := InputEventKey.new()
	key_press.keycode = KEY_A
	key_press.physical_keycode = KEY_A
	key_press.unicode = 97
	key_press.pressed = true
	key_press.echo = false
	key_press.shift_pressed = true

	var key_release := InputEventKey.new()
	key_release.keycode = KEY_A
	key_release.physical_keycode = KEY_A
	key_release.pressed = false

	var button := InputEventMouseButton.new()
	button.button_index = MOUSE_BUTTON_LEFT
	button.pressed = true
	button.double_click = true
	button.position = Vector2(123.5, 77)
	button.global_position = Vector2(200.25, 150.5)
	button.button_mask = MOUSE_BUTTON_MASK_LEFT

	var motion := InputEventMouseMotion.new()
	motion.position = Vector2(10.5, 20.25)
	motion.global_position = Vector2(110.5, 220.25)
	motion.relative = Vector2(3, -2)
	motion.button_mask = MOUSE_BUTTON_MASK_RIGHT

	var entries: Array = [
		{"frame": 900, "kind": "input", "args": [key_press]},
		{"frame": 901, "kind": "input", "args": [key_release]},
		{"frame": 902, "kind": "input", "args": [button]},
		{"frame": 903, "kind": "input", "args": [motion]},
		{"frame": 904, "kind": "go_to", "args": ["show_character_select"]},
		{"frame": 905, "kind": "start_round", "args": [1, "stage", "mode"]},
		{"frame": 906, "kind": "give", "args": [&"speed"]},
		{"frame": 907, "kind": "place", "args": [Vector2i(4, 5), &"shield"]},
		{"frame": 908, "kind": "stop_ai", "args": [2]},
		{"frame": 909, "kind": "resume_ai", "args": [2]},
		{"frame": 910, "kind": "move", "args": [Vector2i(1, 1)]},
	]
	return entries


func _free_session(journal: Array) -> Dictionary:
	return {"mode": "free", "seed": 4242, "case": "", "capture": "", "head_frame": 900,
		"journal": journal}


func _compare_session(journal: Array) -> Dictionary:
	return {"mode": "compare", "seed": 0, "case": "gameplay-cinema-item", "capture": "drop",
		"head_frame": 1234, "journal": journal}


## The decoded argument equals the original, comparing InputEvents property by property.
func _same_arg(before, after) -> bool:
	if before is InputEventKey:
		if not after is InputEventKey:
			return false
		return before.get_class() == after.get_class() \
			and before.keycode == after.keycode \
			and before.physical_keycode == after.physical_keycode \
			and before.unicode == after.unicode \
			and before.pressed == after.pressed \
			and before.echo == after.echo \
			and before.shift_pressed == after.shift_pressed \
			and before.ctrl_pressed == after.ctrl_pressed \
			and before.alt_pressed == after.alt_pressed \
			and before.meta_pressed == after.meta_pressed
	if before is InputEventMouseButton:
		if not after is InputEventMouseButton:
			return false
		return before.get_class() == after.get_class() \
			and before.button_index == after.button_index \
			and before.pressed == after.pressed \
			and before.double_click == after.double_click \
			and before.position == after.position \
			and before.global_position == after.global_position \
			and before.button_mask == after.button_mask
	if before is InputEventMouseMotion:
		if not after is InputEventMouseMotion:
			return false
		return before.get_class() == after.get_class() \
			and before.position == after.position \
			and before.global_position == after.global_position \
			and before.relative == after.relative \
			and before.button_mask == after.button_mask
	return typeof(before) == typeof(after) and before == after


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: " + label)


func _finish() -> void:
	print("%s: %d session file checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)
