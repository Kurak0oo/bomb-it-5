extends Node
## Playground inspector: with the playground's Inspect click tool, a click on the stage shows
## the stage node there (name, SWF path, position, scale, rotation, alpha, metas) and, while a
## round runs, the cell under the click with its board kind, pickup, bombs, fire and actors.
## The playground's overlay is 700×510 in stage units, so an overlay-local point is a stage point.
##
## `pick` returns the smallest visible node carrying `swf_path` whose drawn rect contains the
## point (ties go to the later-drawn node), so a click on the board finds the item or actor and
## not the backdrop behind it. Art nodes (`swf_art`) are skipped; a plain Node2D is measured by
## the art it owns (tools/playground/node_rects.gd).

const BoardGeometry := preload("res://tools/playground/board_geometry.gd")
const NodeRects := preload("res://tools/playground/node_rects.gd")
const CLICK_INSPECT := 1
const KEY := "[color=#9aa3b2]%s[/color]"

var playground: Node
## Turns the Inspect click tool on (the playground's own tool picker does the same).
var check: CheckBox
var output: RichTextLabel
var copy_button: Button
var marker: Node2D

var _picked: Dictionary = {}
var _rect := Rect2()
var _syncing := false


func setup(playground_node: Node) -> void:
	name = "Inspector"
	playground = playground_node
	var box: VBoxContainer = playground.add_section("Inspector", true) if playground.has_method("add_section") \
		else playground.plugin_box
	var row := HBoxContainer.new()
	box.add_child(row)
	check = CheckBox.new()
	check.text = "Inspect clicks"
	check.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	check.toggled.connect(_on_toggled)
	row.add_child(check)
	copy_button = Button.new()
	copy_button.text = "Copy path"
	copy_button.disabled = true
	copy_button.pressed.connect(func() -> void:
		if not _picked.is_empty():
			DisplayServer.clipboard_set(String(_picked.path)))
	row.add_child(copy_button)
	output = RichTextLabel.new()
	output.bbcode_enabled = true
	output.fit_content = true
	output.selection_enabled = true
	output.scroll_active = false
	output.custom_minimum_size = Vector2(0, 40)
	output.text = "[color=#9aa3b2]Pick the Inspect tool, then click the stage.[/color]"
	box.add_child(output)
	marker = Node2D.new()
	marker.name = "InspectorMarker"
	marker.draw.connect(_draw_marker)
	playground.overlay.add_child(marker)
	playground.case_loaded.connect(_on_case_loaded)
	if playground.has_signal("stage_clicked"):
		playground.stage_clicked.connect(_on_stage_clicked)
		playground.click_tool_changed.connect(_on_tool_changed)
	else:
		playground.overlay.gui_input.connect(_on_overlay_input)
	_set_enabled(false)


## The smallest visible node under `stage_point` that carries `swf_path`, or {}.
func pick(stage_point: Vector2) -> Dictionary:
	var candidates: Array[CanvasItem] = []
	NodeRects.collect(playground.viewport, candidates)
	var picked := {}
	var best_area := INF
	for index in range(candidates.size() - 1, -1, -1):
		var item := candidates[index]
		var rect := NodeRects.rect_of(item)
		if not rect.has_area() or not rect.has_point(stage_point):
			continue
		var area := rect.get_area()
		if area < best_area:
			best_area = area
			picked = {"path": String(item.get_meta("swf_path")), "node": item,
				"metas": _metas_of(item), "matrix": _matrix_of(item)}
			_rect = rect
	if picked.is_empty():
		_rect = Rect2()
	_picked = picked
	copy_button.disabled = picked.is_empty()
	output.text = _describe(picked, stage_point)
	marker.queue_redraw()
	return picked


func _set_enabled(on: bool) -> void:
	marker.visible = on
	marker.queue_redraw()
	if not playground.has_method("set_click_tool"):
		playground.overlay.mouse_filter = Control.MOUSE_FILTER_STOP if on else Control.MOUSE_FILTER_IGNORE


func _on_toggled(on: bool) -> void:
	_set_enabled(on)
	if not on:
		_rect = Rect2()
		marker.queue_redraw()
	if _syncing or not playground.has_method("set_click_tool"):
		return
	if on:
		playground.set_click_tool(CLICK_INSPECT)
	elif int(playground.click_tool) == CLICK_INSPECT:
		playground.set_click_tool(0)


func _on_tool_changed(tool: int) -> void:
	_syncing = true
	check.button_pressed = tool == CLICK_INSPECT
	_syncing = false
	_set_enabled(tool == CLICK_INSPECT)


func _on_stage_clicked(tool: int, point: Vector2) -> void:
	if tool == CLICK_INSPECT:
		pick(point)


func _on_case_loaded(_case: String, _capture: String) -> void:
	_picked = {}
	_rect = Rect2()
	copy_button.disabled = true
	output.text = ""
	marker.queue_redraw()


func _on_overlay_input(event: InputEvent) -> void:
	if not check.button_pressed:
		return
	if event is InputEventMouseButton:
		var mouse := event as InputEventMouseButton
		if mouse.button_index == MOUSE_BUTTON_LEFT and mouse.pressed:
			pick(mouse.position)


func _metas_of(item: CanvasItem) -> Dictionary:
	var metas := {}
	for key in item.get_meta_list():
		var meta := String(key)
		if meta.begins_with("swf_") and meta != "swf_art" and meta != "swf_path":
			metas[meta] = _jsonable(item.get_meta(key))
	return metas


func _matrix_of(item: CanvasItem) -> Array:
	var transform := item.get_global_transform()
	return [transform.x.x, transform.x.y, transform.y.x, transform.y.y, transform.origin.x, transform.origin.y]


func _describe(picked: Dictionary, point: Vector2) -> String:
	var lines: Array[String] = []
	if picked.is_empty():
		lines.append("Nothing under (%.1f, %.1f)." % [point.x, point.y])
	else:
		var node: CanvasItem = picked.node
		var path := String(picked.path)
		lines.append("[b]%s[/b]  [color=#9aa3b2]%s[/color]" % [_escape(String(node.name)), node.get_class()])
		lines.append(_row("path", _short_path(path)))
		var parts := NodeRects.decompose(picked.matrix)
		lines.append(_row("pos", "%s, %s" % [_num(parts.x), _num(parts.y)]))
		lines.append(_row("scale", "%s × %s" % [_num(parts.sx, 3), _num(parts.sy, 3)]))
		if not is_zero_approx(float(parts.rotation)):
			lines.append(_row("rot", "%s°" % _num(parts.rotation, 1)))
		var alpha := node.modulate.a * node.self_modulate.a
		if not is_equal_approx(alpha, 1.0):
			lines.append(_row("alpha", _num(alpha, 2)))
		lines.append(_row("rect", "%s, %s  %s × %s" % [_num(_rect.position.x), _num(_rect.position.y),
			_num(_rect.size.x), _num(_rect.size.y)]))
		for key in picked.metas:
			lines.append(_row(String(key).trim_prefix("swf_"), _escape(_short(picked.metas[key]))))
	var running = playground.game()
	if running != null:
		var board := BoardGeometry.board_layout()
		var snapshot: Dictionary = running.get_snapshot()
		var cell := BoardGeometry.stage_to_cell(board, point)
		var board_cell: Dictionary = snapshot.get("board", {})
		var pickups: Dictionary = snapshot.get("pickups", {})
		lines.append("")
		lines.append("[b]cell %d, %d[/b]  [color=#9aa3b2]%s[/color]" % [cell.x, cell.y, str(board_cell.get(cell, &"floor"))])
		if pickups.has(cell):
			lines.append(_row("pickup", str(pickups[cell])))
		for bomb in snapshot.get("bombs", []):
			if bomb is Dictionary and _cell_of(bomb.get("cell", Vector2i(-1, -1))) == cell:
				lines.append(_row("bomb", _escape(_short(_jsonable(bomb)))))
		if Array(snapshot.get("fire", [])).any(func(value): return _cell_of(value) == cell):
			lines.append(_row("fire", "yes"))
		for id in snapshot.get("actors", {}):
			var actor = snapshot.actors[id]
			if actor is Dictionary and _cell_of(actor.get("cell", Vector2i(-1, -1))) == cell:
				var where: Vector2 = actor.get("position", Vector2.ZERO) if actor.get("position") is Vector2 else Vector2.ZERO
				lines.append(_row(str(id), "at %s, %s  lives %s" % [_num(where.x, 2), _num(where.y, 2),
					str(actor.get("lives", "-"))]))
	return "\n".join(lines)


func _row(key: String, value: String) -> String:
	return (KEY % key) + "  " + value


## The last three path segments (the full path is on Copy path).
func _short_path(path: String) -> String:
	var parts := path.split("/", false)
	if parts.size() <= 3:
		return _escape(path)
	return "…/" + _escape("/".join(parts.slice(parts.size() - 3)))


func _short(value) -> String:
	var text := JSON.stringify(_round_all(value))
	return text if text.length() <= 80 else text.substr(0, 79) + "…"


func _round_all(value):
	if value is float:
		return snappedf(value, 0.01)
	if value is Array:
		return value.map(func(item): return _round_all(item))
	if value is Dictionary:
		var result := {}
		for key in value:
			result[key] = _round_all(value[key])
		return result
	return value


func _num(value, digits := 1) -> String:
	var number := snappedf(float(value), pow(10.0, -digits))
	if is_equal_approx(number, roundf(number)):
		return str(int(roundf(number)))
	return String.num(number, digits)


func _escape(text: String) -> String:
	return text.replace("[", "[lb]")


func _cell_of(value) -> Vector2i:
	if value is Vector2i:
		return value
	if value is Vector2:
		return Vector2i(value)
	if value is Array and value.size() >= 2:
		return Vector2i(int(value[0]), int(value[1]))
	return Vector2i(-1, -1)


func _jsonable(value):
	if value is Dictionary:
		var result := {}
		for key in value:
			result[str(key)] = _jsonable(value[key])
		return result
	if value is Array:
		var result := []
		for item in value:
			result.append(_jsonable(item))
		return result
	if value is Vector2i or value is Vector2:
		return [value.x, value.y]
	if value is StringName:
		return String(value)
	if value is Color:
		return value.to_html()
	if value is Object:
		return str(value)
	return value


func _draw_marker() -> void:
	if _rect.has_area():
		marker.draw_rect(_rect, Color(0.15, 0.9, 1.0, 0.95), false, 2.0)
