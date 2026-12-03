extends Control
## The playground's timeline: the loaded case's frames as a bar, a marker at each capture (and
## a band over each trace), the playhead at the runner's frame. Clicking or dragging previews a
## frame; releasing asks the playground to go there (`seek_requested`).

signal seek_requested(frame: int)

const BAR_HEIGHT := 8.0
const BAR_TOP := 22.0
const BG := Color(0.11, 0.12, 0.14)
const BAR := Color(0.27, 0.29, 0.34)
const PLAYED := Color(0.36, 0.55, 0.85)
const CAPTURE := Color(1.0, 0.78, 0.25)
const TRACE := Color(0.55, 0.85, 0.55, 0.55)
const HEAD := Color(1.0, 1.0, 1.0)
const PREVIEW := Color(1.0, 1.0, 1.0, 0.45)
const TEXT := Color(0.85, 0.87, 0.9)
const DIM := Color(0.6, 0.63, 0.68)

## Frames in the whole case (the sum of its steps and trace ticks).
var total := 0
## The runner's frame.
var frame := 0
## [{name, frame}] in case order.
var captures: Array = []
## [{name, start, ticks}] in case order.
var traces: Array = []

var _font: Font
var _dragging := false
var _preview := -1


func _ready() -> void:
	_font = get_theme_default_font()
	custom_minimum_size = Vector2(0, 44)
	mouse_filter = Control.MOUSE_FILTER_STOP
	tooltip_text = "Click or drag to go to a frame. Going back replays the case from the capture at or before that frame."


func set_case(p_total: int, p_captures: Array, p_traces: Array) -> void:
	total = p_total
	captures = p_captures
	traces = p_traces
	_preview = -1
	queue_redraw()


func set_frame(p_frame: int) -> void:
	if p_frame == frame:
		return
	frame = p_frame
	queue_redraw()


## The bar's x for a frame.
func x_of(at: int) -> float:
	var left := 8.0
	var width := maxf(size.x - 16.0, 1.0)
	return left + width * clampf(float(at) / float(maxi(total, 1)), 0.0, 1.0)


## The frame under a bar x.
func frame_at(x: float) -> int:
	var left := 8.0
	var width := maxf(size.x - 16.0, 1.0)
	return clampi(roundi((x - left) / width * float(maxi(total, 1))), 0, total)


func _gui_input(event: InputEvent) -> void:
	if total <= 0:
		return
	if event is InputEventMouseButton and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		var mouse := event as InputEventMouseButton
		if mouse.pressed:
			_dragging = true
			_preview = _snap(frame_at(mouse.position.x))
		elif _dragging:
			_dragging = false
			var target := _snap(frame_at(mouse.position.x))
			_preview = -1
			seek_requested.emit(target)
		queue_redraw()
		accept_event()
	elif event is InputEventMouseMotion and _dragging:
		_preview = _snap(frame_at((event as InputEventMouseMotion).position.x))
		queue_redraw()
		accept_event()


## A frame within 4 px of a capture marker snaps to it.
func _snap(at: int) -> int:
	for capture in captures:
		if absf(x_of(int(capture.frame)) - x_of(at)) <= 4.0:
			return int(capture.frame)
	return at


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG)
	if total <= 0:
		draw_string(_font, Vector2(10, 28), "Load a case to see its timeline", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)
		return
	var bar := Rect2(Vector2(8.0, BAR_TOP), Vector2(maxf(size.x - 16.0, 1.0), BAR_HEIGHT))
	draw_rect(bar, BAR)
	draw_rect(Rect2(bar.position, Vector2(x_of(frame) - bar.position.x, BAR_HEIGHT)), PLAYED)
	for trace in traces:
		var a := x_of(int(trace.start))
		var b := x_of(int(trace.start) + int(trace.ticks))
		draw_rect(Rect2(Vector2(a, BAR_TOP - 3.0), Vector2(maxf(b - a, 2.0), BAR_HEIGHT + 6.0)), TRACE)
	var last_label_end := -1000.0
	for capture in captures:
		var x := x_of(int(capture.frame))
		draw_line(Vector2(x, BAR_TOP - 6.0), Vector2(x, BAR_TOP + BAR_HEIGHT + 4.0), CAPTURE, 2.0)
		var label := String(capture.name)
		var width := _font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		var left := clampf(x - width * 0.5, 2.0, size.x - width - 2.0)
		if left > last_label_end + 4.0:
			draw_string(_font, Vector2(left, 13.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, CAPTURE)
			last_label_end = left + width
	var head := x_of(frame)
	draw_line(Vector2(head, BAR_TOP - 8.0), Vector2(head, BAR_TOP + BAR_HEIGHT + 8.0), HEAD, 2.0)
	draw_colored_polygon(PackedVector2Array([Vector2(head - 5, BAR_TOP + BAR_HEIGHT + 8.0),
		Vector2(head + 5, BAR_TOP + BAR_HEIGHT + 8.0), Vector2(head, BAR_TOP + BAR_HEIGHT + 2.0)]), HEAD)
	if _preview >= 0:
		var px := x_of(_preview)
		draw_line(Vector2(px, BAR_TOP - 8.0), Vector2(px, BAR_TOP + BAR_HEIGHT + 8.0), PREVIEW, 2.0)
		draw_string(_font, Vector2(clampf(px + 4.0, 2.0, size.x - 60.0), BAR_TOP + BAR_HEIGHT + 14.0),
			"→ %d" % _preview, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, TEXT)
	var end_label := "%d" % total
	draw_string(_font, Vector2(size.x - 8.0 - _font.get_string_size(end_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x,
		BAR_TOP + BAR_HEIGHT + 14.0), end_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, DIM)
	draw_string(_font, Vector2(8.0, BAR_TOP + BAR_HEIGHT + 14.0), "0", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, DIM)
