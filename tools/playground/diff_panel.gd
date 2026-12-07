extends Node
## Dev playground plugin: the comparison's node diff against the committed golden, on the stage.
##
## "Diff this frame" writes the stage's node dump (CaseRunner.write_nodes, the dump
## godot_capture.gd writes) under the name of the scene the golden holds for this frame: a trace
## tick when the frame is inside a trace (tick T is frame start + T + 1), else the capture at or
## before it (a capture on the frame itself wins over a trace tick on it). Then it runs
## `tools/compare/compare.py diff CASE --dumps DIR`: the same node diff `compare.py check`
## reports, with the golden's bounds for each missing or mismatched node. The rows list missing,
## extra and off nodes; selecting one outlines where the original drew it (yellow) and where the
## Godot node is (magenta).
##
## "Find first divergence" replays the whole case writing every capture and trace tick's dump,
## as the comparison does, then goes to the diverging frame itself (a capture, or a trace's tick)
## and shows that scene's rows.
##
## Dumps go to the playground session's temporary folder (`session_dir`/diff/<case>/), deleted
## with the session. Python: PLAYGROUND_PYTHON, else
## `.scratch/venv312/bin/python`, else python3 (the node diff needs no numpy).

const NodeRects := preload("res://tools/playground/node_rects.gd")
const GOLDEN_COLOUR := Color(1.0, 0.85, 0.1, 0.95)
const GODOT_COLOUR := Color(1.0, 0.2, 0.9, 0.95)
const ROW_LIMIT := 200
const FREE_PLAY_NOTE := "Nothing to compare in free play: a diff needs a case's golden. Pick a case in the Compare tab and Load it."

var playground: Node
var diff_button: Button
var first_button: Button
var summary: Label
var rows: ItemList
var detail: Label
var marker: Node2D

## The last result of `compare.py diff` (parsed JSON), or {}.
var result: Dictionary = {}
var _capture := ""
var _row_data: Array[Dictionary] = []
var _golden_rect := Rect2()
var _godot_rect := Rect2()
var _busy := false


func setup(playground_node: Node) -> void:
	name = "DiffPanel"
	playground = playground_node
	var box: VBoxContainer = playground.add_section("Diff vs golden", true) if playground.has_method("add_section") \
		else playground.plugin_box
	var row := HBoxContainer.new()
	box.add_child(row)
	diff_button = Button.new()
	diff_button.text = "Diff this frame"
	diff_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	diff_button.pressed.connect(func() -> void: diff_current())
	row.add_child(diff_button)
	first_button = Button.new()
	first_button.text = "First divergence"
	first_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	first_button.pressed.connect(func() -> void: find_first_divergence())
	row.add_child(first_button)
	summary = Label.new()
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	summary.add_theme_color_override("font_color", Color(0.62, 0.65, 0.7))
	summary.text = "Load a case to a capture, then diff it."
	box.add_child(summary)
	rows = ItemList.new()
	rows.custom_minimum_size = Vector2(0, 150)
	rows.auto_height = false
	rows.item_selected.connect(_on_row_selected)
	rows.visible = false
	box.add_child(rows)
	detail = Label.new()
	detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.visible = false
	box.add_child(detail)
	marker = Node2D.new()
	marker.name = "DiffMarker"
	marker.draw.connect(_draw_marker)
	playground.overlay.add_child(marker)
	playground.case_loaded.connect(_on_case_loaded)


## Diff the stage against the golden scene for the current frame (see the class notes).
## Returns the parsed result ({} on failure; the summary says why).
func diff_current() -> Dictionary:
	if _busy or playground.runner == null:
		return {}
	if playground.get("mode") == "free" or String(playground.case_name).is_empty():
		_set_summary(FREE_PLAY_NOTE)
		return {}
	var frame := int(playground.runner.frame)
	var scene := scene_at(frame)
	if scene.is_empty():
		_set_summary("No golden scene at or before frame %d." % frame)
		return {}
	var out := _clean_dir()
	playground.runner.write_nodes(out.path_join(String(scene.label) + ".nodes.json"))
	var parsed := _run_diff(out)
	if parsed.is_empty():
		return {}
	_show(parsed, String(scene.label))
	if frame != int(scene.frame):
		summary.text += "\nThe stage is at frame %d, %s at %d: differences may only be timing." \
			% [frame, String(scene.label), int(scene.frame)]
	return parsed


## The golden scene for `frame`: {label, frame}, a trace tick (`<trace>.tNNNN`) when the frame
## is inside a trace, else the latest capture at or before it; {} when there is none.
func scene_at(frame: int) -> Dictionary:
	# A trace's last tick and the capture after it share a frame: the capture wins.
	for name in playground.capture_frames:
		if int(playground.capture_frames[name]) == frame:
			return {"label": String(name), "frame": frame}
	for span in playground.trace_spans:
		var tick := frame - int(span.start) - 1
		if tick >= 0 and tick < int(span.ticks):
			return {"label": "%s.t%04d" % [String(span.name), tick], "frame": frame}
	var capture := _capture_at(frame)
	if capture.is_empty():
		return {}
	return {"label": capture, "frame": int(playground.capture_frames[capture])}


## The runner frame of a first-divergence entry ({at, tick}), or -1.
func frame_of(first: Dictionary) -> int:
	var at := String(first.get("at", ""))
	if playground.capture_frames.has(at) and first.get("tick") == null:
		return int(playground.capture_frames[at])
	for span in playground.trace_spans:
		if String(span.name) == at and first.get("tick") != null:
			return int(span.start) + int(first.tick) + 1
	return -1


## Replay the whole case writing every dump the comparison writes, diff them all, then load the
## capture at or after the first divergence.
func find_first_divergence() -> void:
	if _busy:
		return
	if playground.get("mode") == "free" or String(playground.case_name).is_empty():
		_set_summary(FREE_PLAY_NOTE)
		return
	_busy = true
	_set_buttons(false)
	var case_name := String(playground.case_name)
	var out := _clean_dir()
	_set_summary("Replaying %s and writing every dump…" % case_name)
	var hooks := {
		"on_capture": func(capture: String) -> void:
			playground.runner.write_nodes(out.path_join(capture + ".nodes.json")),
		"on_trace_tick": func(trace_name: String, tick: int) -> void:
			playground.runner.write_nodes(out.path_join("%s.t%04d.nodes.json" % [trace_name, tick])),
	}
	await playground.load_case(case_name, "", hooks)
	var parsed := _run_diff(out)
	_busy = false
	_set_buttons(true)
	if parsed.is_empty():
		return
	var first = parsed.get("first_divergence")
	if not first is Dictionary:
		_show(parsed, "")
		_set_summary("Every capture and trace tick matches its golden.")
		return
	var target := frame_of(first)
	if target < 0:
		_show(parsed, "")
		return
	_busy = true
	await playground.seek(target)
	_busy = false
	var label := String(first.at) if first.get("tick") == null else "%s.t%04d" % [String(first.at), int(first.tick)]
	_show(parsed, label)
	var where := String(first.at) + ((" tick %d (frame %d)" % [int(first.tick), target]) if first.get("tick") != null else "")
	summary.text = "First divergence: %s\n%s\n%s" % [where, "\n".join(PackedStringArray(Array(first.get("problems", [])).slice(0, 4).map(func(p): return "• " + str(p)))), summary.text]


func _run_diff(out: String) -> Dictionary:
	var python := _python()
	var script := ProjectSettings.globalize_path("res://tools/compare/compare.py")
	var output: Array = []
	_set_summary("Running compare.py diff…")
	var code := OS.execute(python, [script, "diff", String(playground.case_name), "--dumps", out], output, true)
	var text := "\n".join(PackedStringArray(output.map(func(part): return str(part))))
	var start := text.find("{")
	var parsed = JSON.parse_string(text.substr(start)) if start >= 0 else null
	if code != 0 or not parsed is Dictionary:
		_set_summary("compare.py diff failed (exit %d, %s):\n%s" % [code, python, text.strip_edges().right(600)])
		return {}
	result = parsed
	return parsed


func _show(parsed: Dictionary, capture: String) -> void:
	_capture = capture
	_row_data.clear()
	rows.clear()
	_golden_rect = Rect2()
	_godot_rect = Rect2()
	var captures: Dictionary = parsed.get("captures", {})
	var lines: Array[String] = []
	var tick_label := RegEx.create_from_string("\\.t\\d{4}$")
	for name in captures:
		# Trace ticks are summed up on their trace's line; only the shown one gets its own.
		if tick_label.search(String(name)) != null and name != capture:
			continue
		var node: Dictionary = captures[name].get("node", {})
		lines.append("%s %s: %d/%d matched, %d missing, %d extra, %d off" % ["✔" if node.get("passed", false) else "✘",
			name, int(node.get("matched", 0)), int(node.get("reference_nodes", 0)), Array(node.get("missing", [])).size(),
			Array(node.get("extra", [])).size(), Array(node.get("mismatches", [])).size()])
	for trace_name in parsed.get("traces", {}):
		var trace: Dictionary = parsed.traces[trace_name]
		lines.append("%s %s: %d ticks%s" % ["✔" if trace.get("passed", false) else "✘", trace_name,
			int(trace.get("ticks", 0)), "" if trace.get("passed", false) else ", first off at tick %d" % int(Array(trace.failed_ticks)[0])])
	_set_summary("\n".join(lines) if not lines.is_empty() else "No dump to diff.")
	if captures.has(capture):
		var entry: Dictionary = captures[capture]
		var node: Dictionary = entry.get("node", {})
		var bounds: Dictionary = entry.get("bounds", {})
		for item in node.get("mismatches", []):
			_add_row("off", String(item.path), "; ".join(PackedStringArray(item.get("problems", []))), bounds)
		for path in node.get("missing", []):
			_add_row("missing", String(path), "in the golden, not drawn by Godot", bounds)
		for path in node.get("extra", []):
			_add_row("extra", String(path), "drawn by Godot, not in the golden", bounds)
	rows.visible = rows.item_count > 0
	detail.visible = false
	marker.queue_redraw()


func _add_row(kind: String, path: String, problem: String, bounds: Dictionary) -> void:
	if _row_data.size() >= ROW_LIMIT:
		return
	var parts := path.split("/", false)
	var short := "/".join(parts.slice(maxi(0, parts.size() - 2)))
	rows.add_item("%s  %s" % [kind, short])
	rows.set_item_tooltip(rows.item_count - 1, path + "\n" + problem)
	rows.set_item_custom_fg_color(rows.item_count - 1, {"off": Color(1, 0.8, 0.4), "missing": Color(1, 0.5, 0.5),
		"extra": Color(0.6, 0.8, 1)}[kind])
	_row_data.append({"kind": kind, "path": path, "problem": problem, "bounds": bounds.get(path, [])})


func _on_row_selected(index: int) -> void:
	if index < 0 or index >= _row_data.size():
		return
	var row: Dictionary = _row_data[index]
	_golden_rect = Rect2()
	var box: Array = row.bounds
	if box.size() >= 4:
		_golden_rect = Rect2(Vector2(float(box[0]), float(box[1])), Vector2(float(box[2]) - float(box[0]), float(box[3]) - float(box[1])))
	_godot_rect = Rect2()
	var item := NodeRects.find(playground.viewport, String(row.path))
	if item != null:
		_godot_rect = NodeRects.rect_of(item)
	detail.text = "%s\n%s\n%s" % [String(row.path), String(row.problem),
		("golden: yellow" if _golden_rect.has_area() else "golden: no bounds") + "   " +
		("godot: magenta" if _godot_rect.has_area() else "godot: not drawn")]
	detail.visible = true
	marker.queue_redraw()


func _on_case_loaded(case_loaded_name: String, capture: String) -> void:
	if _busy:
		return
	if case_loaded_name.is_empty():
		# Free play: no golden to diff against.
		_capture = ""
		rows.clear()
		_row_data.clear()
		rows.visible = false
		detail.visible = false
		_golden_rect = Rect2()
		_godot_rect = Rect2()
		marker.queue_redraw()
		_set_buttons(false)
		summary.text = FREE_PLAY_NOTE
		return
	_set_buttons(true)
	if capture != _capture:
		rows.clear()
		_row_data.clear()
		rows.visible = false
		detail.visible = false
		_golden_rect = Rect2()
		_godot_rect = Rect2()
		marker.queue_redraw()
		# The load hint is stale once a case is loaded.
		summary.text = "Diff this frame: the stage at a capture or trace tick against its golden."


## The capture taken at or before `frame` (the latest), or "".
func _capture_at(frame: int) -> String:
	var best := ""
	var best_frame := -1
	for name in playground.capture_frames:
		var at := int(playground.capture_frames[name])
		if at <= frame and at > best_frame:
			best = name
			best_frame = at
	return best


func _clean_dir() -> String:
	# In the session's temporary folder (deleted with the session), never the workspace.
	var base := String(playground.get("session_dir"))
	if base.is_empty():
		base = OS.get_temp_dir().path_join("bomb-it-playground")
	var out := base.path_join("diff").path_join(String(playground.case_name))
	DirAccess.make_dir_recursive_absolute(out)
	var dir := DirAccess.open(out)
	if dir != null:
		for file in dir.get_files():
			if file.ends_with(".nodes.json"):
				dir.remove(file)
	return out


func _python() -> String:
	var wanted := OS.get_environment("PLAYGROUND_PYTHON")
	if not wanted.is_empty():
		return wanted
	var venv := ProjectSettings.globalize_path("res://").path_join(".scratch/venv312/bin/python")
	if FileAccess.file_exists(venv):
		return venv
	return "python3"


func _set_summary(text: String) -> void:
	summary.text = text


func _set_buttons(on: bool) -> void:
	diff_button.disabled = not on
	first_button.disabled = not on


func _draw_marker() -> void:
	if _golden_rect.has_area():
		marker.draw_rect(_golden_rect, GOLDEN_COLOUR, false, 2.0)
	if _godot_rect.has_area():
		marker.draw_rect(_godot_rect, GODOT_COLOUR, false, 2.0)
