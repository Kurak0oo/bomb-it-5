extends RefCounted
## The dev playground's versioned session file: the session's choices, its seed and every change
## journalled by hand, written as plain JSON. No engine state, no absolute paths, no machine
## data: only the fields below.
##
## A session Dictionary holds "mode" ("free" or "compare"), "seed", "case", "capture",
## "head_frame", "screen" (the playground's screen shape index; 0, the original stage, when a
## file has none) and "journal". A journal entry is {"frame": int, "kind": String, "args": Array},
## with arguments as the playground journals them. Key, mouse button, mouse motion, screen touch
## and screen drag events are encoded field by field; every other built-in Variant is kept
## exactly through `var_to_str`.
##
## Load this script by path (`preload("res://tools/playground/session_file.gd")`): it has no
## class_name.

const FORMAT := "bomb-it-playground-session"
const VERSION := 1


## {format, version, mode, seed, case, capture, head_frame, journal:[{frame, kind, args}]} with
## every arg encoded (see the class notes). `session` has the same keys with live values.
static func encode(session: Dictionary) -> Dictionary:
	var result := _encode_session(session)
	if not result.ok:
		push_error(String(result.error))
		return {}
	return result.data


## The inverse of encode. Returns {"ok": true, "session": {...}} or
## {"ok": false, "error": "<plain sentence>"}.
static func decode(data: Dictionary) -> Dictionary:
	if not data.has("format") or not data["format"] is String \
			or String(data["format"]) != FORMAT:
		return _failure("This is not a playground session file.")
	var version := int(data.get("version", 0))
	if version > VERSION:
		return _failure("This session file is version %d; this playground reads version %d."
			% [version, VERSION])
	var mode := String(data.get("mode", ""))
	if mode != "free" and mode != "compare":
		return _failure("Unknown session mode \"%s\"." % mode)
	var case_name := String(data.get("case", ""))
	if mode == "compare" and case_name.is_empty():
		return _failure("A compare session file needs a case name.")
	var raw_journal = data.get("journal", [])
	if not raw_journal is Array:
		return _failure("Change 1 is malformed.")
	var journal: Array = []
	var previous := 0
	var has_previous := false
	for index in raw_journal.size():
		var raw = raw_journal[index]
		if not raw is Dictionary or not raw.has("frame") or not raw.has("kind") \
				or not raw.has("args"):
			return _failure("Change %d is malformed." % (index + 1))
		var frame = raw["frame"]
		if not (frame is int or frame is float) or (has_previous and int(frame) < previous):
			return _failure("Change %d is malformed." % (index + 1))
		if not raw["args"] is Array:
			return _failure("Change %d is malformed." % (index + 1))
		previous = int(frame)
		has_previous = true
		var kind := String(raw["kind"])
		var args: Array = []
		for raw_arg in raw["args"]:
			var arg := _decode_arg(raw_arg)
			if not arg.ok:
				return _failure("Change %d has an argument of unknown type \"%s\"."
					% [index + 1, String(arg.type)])
			args.append(arg.value)
		journal.append({"frame": int(frame), "kind": kind, "args": args})
	return {"ok": true, "session": {
		"mode": mode,
		"seed": int(data.get("seed", 0)),
		"case": case_name,
		"capture": String(data.get("capture", "")),
		"head_frame": int(data.get("head_frame", 0)),
		"screen": int(data.get("screen", 0)),
		"journal": journal,
	}}


## JSON text of encode(session), tab-indented, keys in the order listed above.
static func to_text(session: Dictionary) -> String:
	var data := encode(session)
	if data.is_empty():
		return ""
	return JSON.stringify(data, "\t", false, true)


## Parse text and decode; errors as decode (bad JSON: "The file is not JSON (line N: <message>).").
static func from_text(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return _failure("The file is not JSON (line %d: %s)."
			% [json.get_error_line(), json.get_error_message()])
	if not json.data is Dictionary:
		return _failure("This is not a playground session file.")
	return decode(json.data)


## Write to_text(session) to an absolute path; returns OK or the FileAccess error.
static func save(path: String, session: Dictionary) -> Error:
	var result := _encode_session(session)
	if not result.ok:
		push_error(String(result.error))
		return ERR_INVALID_DATA
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(result.data, "\t", false, true))
	file.close()
	return OK


## Read and from_text; a missing/unreadable file:
## {"ok": false, "error": "Cannot read <path>: <error_string>."}
static func open(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _failure("Cannot read %s: %s." % [path, error_string(FileAccess.get_open_error())])
	var text := file.get_as_text()
	file.close()
	return from_text(text)


## The encoded shape, without the push_error side effect (save reports its own).
static func _encode_session(session: Dictionary) -> Dictionary:
	var raw_journal = session.get("journal", [])
	var journal: Array = []
	if raw_journal is Array:
		for index in raw_journal.size():
			var entry = raw_journal[index]
			if not entry is Dictionary:
				return {"ok": false, "error": "Change %d is malformed." % (index + 1)}
			var kind := String(entry.get("kind", ""))
			var args: Array = []
			var raw_args = entry.get("args", [])
			if raw_args is Array:
				for value in raw_args:
					var arg := _encode_arg(value, kind)
					if not arg.ok:
						return arg
					args.append(arg.data)
			journal.append({"frame": int(entry.get("frame", 0)), "kind": kind, "args": args})
	return {"ok": true, "data": {
		"format": FORMAT,
		"version": VERSION,
		"mode": String(session.get("mode", "free")),
		"seed": int(session.get("seed", 0)),
		"case": String(session.get("case", "")),
		"capture": String(session.get("capture", "")),
		"head_frame": int(session.get("head_frame", 0)),
		"screen": int(session.get("screen", 0)),
		"journal": journal,
	}}


## One journalled argument as a JSON object. InputEvents are encoded field by field; every other
## built-in Variant goes through `var_to_str` so StringName, Vector2i and the rest keep their type.
static func _encode_arg(value, kind: String) -> Dictionary:
	if value is InputEventKey:
		var key := value as InputEventKey
		return {"ok": true, "data": {
			"t": "key",
			"keycode": int(key.keycode),
			"physical_keycode": int(key.physical_keycode),
			"unicode": int(key.unicode),
			"pressed": key.pressed,
			"echo": key.echo,
			"shift": key.shift_pressed,
			"ctrl": key.ctrl_pressed,
			"alt": key.alt_pressed,
			"meta": key.meta_pressed,
		}}
	if value is InputEventMouseButton:
		var button := value as InputEventMouseButton
		return {"ok": true, "data": {
			"t": "mouse_button",
			"button_index": int(button.button_index),
			"pressed": button.pressed,
			"double_click": button.double_click,
			"position": [button.position.x, button.position.y],
			"global_position": [button.global_position.x, button.global_position.y],
			"button_mask": int(button.button_mask),
		}}
	if value is InputEventMouseMotion:
		var motion := value as InputEventMouseMotion
		return {"ok": true, "data": {
			"t": "mouse_motion",
			"position": [motion.position.x, motion.position.y],
			"global_position": [motion.global_position.x, motion.global_position.y],
			"relative": [motion.relative.x, motion.relative.y],
			"button_mask": int(motion.button_mask),
		}}
	if value is InputEventScreenTouch:
		var touch := value as InputEventScreenTouch
		return {"ok": true, "data": {
			"t": "screen_touch",
			"index": touch.index,
			"pressed": touch.pressed,
			"position": [touch.position.x, touch.position.y],
		}}
	if value is InputEventScreenDrag:
		var drag := value as InputEventScreenDrag
		return {"ok": true, "data": {
			"t": "screen_drag",
			"index": drag.index,
			"position": [drag.position.x, drag.position.y],
			"relative": [drag.relative.x, drag.relative.y],
		}}
	if value is Object:
		return {"ok": false, "error": "Cannot save an argument of type %s in a %s change."
			% [value.get_class(), kind]}
	return {"ok": true, "data": {"t": "var", "v": var_to_str(value)}}


## The live argument behind one encoded argument, or {"ok": false, "type": <unknown t>}.
static func _decode_arg(raw) -> Dictionary:
	if not raw is Dictionary or not raw.has("t"):
		return {"ok": false, "type": String(raw.get("t", "")) if raw is Dictionary else ""}
	var arg_type := String(raw["t"])
	match arg_type:
		"key":
			var key := InputEventKey.new()
			key.keycode = int(raw.get("keycode", 0))
			key.physical_keycode = int(raw.get("physical_keycode", 0))
			key.unicode = int(raw.get("unicode", 0))
			key.pressed = bool(raw.get("pressed", false))
			key.echo = bool(raw.get("echo", false))
			key.shift_pressed = bool(raw.get("shift", false))
			key.ctrl_pressed = bool(raw.get("ctrl", false))
			key.alt_pressed = bool(raw.get("alt", false))
			key.meta_pressed = bool(raw.get("meta", false))
			return {"ok": true, "value": key}
		"mouse_button":
			var button := InputEventMouseButton.new()
			button.button_index = int(raw.get("button_index", 0))
			button.pressed = bool(raw.get("pressed", false))
			button.double_click = bool(raw.get("double_click", false))
			button.position = _vector2(raw.get("position", []))
			button.global_position = _vector2(raw.get("global_position", []))
			button.button_mask = int(raw.get("button_mask", 0))
			return {"ok": true, "value": button}
		"mouse_motion":
			var motion := InputEventMouseMotion.new()
			motion.position = _vector2(raw.get("position", []))
			motion.global_position = _vector2(raw.get("global_position", []))
			motion.relative = _vector2(raw.get("relative", []))
			motion.button_mask = int(raw.get("button_mask", 0))
			return {"ok": true, "value": motion}
		"screen_touch":
			var touch := InputEventScreenTouch.new()
			touch.index = int(raw.get("index", 0))
			touch.pressed = bool(raw.get("pressed", false))
			touch.position = _vector2(raw.get("position", []))
			return {"ok": true, "value": touch}
		"screen_drag":
			var drag := InputEventScreenDrag.new()
			drag.index = int(raw.get("index", 0))
			drag.position = _vector2(raw.get("position", []))
			drag.relative = _vector2(raw.get("relative", []))
			return {"ok": true, "value": drag}
		"var":
			return {"ok": true, "value": str_to_var(String(raw.get("v", "")))}
	return {"ok": false, "type": arg_type}


static func _vector2(raw) -> Vector2:
	if not raw is Array or raw.size() < 2:
		return Vector2.ZERO
	return Vector2(float(raw[0]), float(raw[1]))


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "error": message}
