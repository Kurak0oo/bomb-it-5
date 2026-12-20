extends RefCounted
## Touch producer for the fixed stick and the bomb button (owner decision, issue #95;
## pre-restart DESIGN.md): the stick is eight-direction, the bomb button sends one down on a
## press and one up on its release with no repeat while held, and touches on the grid do
## nothing. It only translates screen touches and drags into scheduler calls: it draws
## nothing and owns no node. The caller configures the fixed stick and the button areas.

const DEAD_ZONE := 0.25
const DEAD_ZONE_EXIT := 0.20
const SECTOR_HYSTERESIS_DEG := 5.0

## Screen pixels: the fixed base's centre and the knob's full travel.
var stick_center := Vector2.ZERO
var stick_radius := 0.0
## Screen pixels: the generous area that grabs the stick and the bomb button's hit area.
var stick_area := Rect2()
var bomb_area := Rect2()
## func(direction: Vector2) -> void; called only when the quantized direction changes.
var direction_sink: Callable
## func(event: StringName) -> void with &"down" or &"up".
var bomb_sink: Callable

var _board := Rect2()
var _bomb_center := Vector2.ZERO
var _bomb_radius := 0.0
var _stick_finger := -1
var _bomb_finger := -1
var _direction := Vector2.ZERO
var _knob_offset := Vector2.ZERO


func configure(center: Vector2, radius: float, stick: Rect2, bomb: Rect2,
		board := Rect2(), bomb_center := Vector2.ZERO, bomb_radius := 0.0) -> void:
	stick_center = center
	stick_radius = radius
	stick_area = stick
	bomb_area = bomb
	_board = board
	_bomb_center = bomb_center
	_bomb_radius = bomb_radius
	reset()


func handle(event: InputEvent) -> bool:
	if not _configured():
		return false
	if event is InputEventScreenTouch:
		return _handle_touch(event)
	if event is InputEventScreenDrag:
		return _handle_drag(event)
	return false


func direction() -> Vector2:
	return _direction


func knob_offset() -> Vector2:
	return _knob_offset


## Whether a finger holds the stick / the bomb button now (the drawn controls light up).
func stick_held() -> bool:
	return _stick_finger != -1


func bomb_held() -> bool:
	return _bomb_finger != -1


## Drop the bomb button's finger without a release: its lift later does nothing.
func forget_bomb() -> void:
	_bomb_finger = -1


func reset() -> void:
	_stick_finger = -1
	_bomb_finger = -1
	_direction = Vector2.ZERO
	_knob_offset = Vector2.ZERO


func _configured() -> bool:
	return stick_radius > 0.0 and stick_area.has_area() and bomb_area.has_area()


func _handle_touch(event: InputEventScreenTouch) -> bool:
	if event.pressed:
		# #95: only the visible discs can capture a board press. Off the board
		# keep the full thumb reach. Drags and releases follow the captured finger.
		var point := event.position
		var on_board := _board.has_point(point)
		if (point.distance_to(stick_center) <= stick_radius if on_board else stick_area.has_point(point)):
			if _stick_finger != -1:
				return true
			_stick_finger = event.index
			_update_stick(event.position)
			return true
		if (point.distance_to(_bomb_center) <= _bomb_radius if on_board else bomb_area.has_point(point)):
			if _bomb_finger != -1:
				return true
			_bomb_finger = event.index
			_emit_bomb(&"down")
			return true
		return false
	if event.index == _stick_finger:
		_stick_finger = -1
		_knob_offset = Vector2.ZERO
		_set_direction(Vector2.ZERO)
		return true
	if event.index == _bomb_finger:
		_bomb_finger = -1
		_emit_bomb(&"up")
		return true
	return false


func _handle_drag(event: InputEventScreenDrag) -> bool:
	if event.index == _stick_finger:
		_update_stick(event.position)
		return true
	if event.index == _bomb_finger:
		return true
	return false


func _update_stick(position: Vector2) -> void:
	var offset := position - stick_center
	_knob_offset = offset.limit_length(stick_radius)
	var moving := _direction != Vector2.ZERO
	var threshold := DEAD_ZONE_EXIT if moving else DEAD_ZONE
	if offset.length() < threshold * stick_radius:
		_set_direction(Vector2.ZERO)
		return
	# Keep the acquired sector across small drags, including around LEFT at ±180°.
	if moving:
		var turn := absf(_direction.angle_to(offset))
		var limit := deg_to_rad(22.5 + SECTOR_HYSTERESIS_DEG)
		if turn <= limit or is_equal_approx(turn, limit):
			return
	# Eight 45-degree sectors centred on the eight directions; screen y grows downward, so a
	# finger above the centre is UP (0, -1). The sectors are not dominant-axis.
	var sectors: Array[Vector2] = [Vector2.RIGHT, Vector2(1, 1), Vector2.DOWN, Vector2(-1, 1),
		Vector2.LEFT, Vector2(-1, -1), Vector2.UP, Vector2(1, -1)]
	_set_direction(sectors[posmod(roundi(offset.angle() / (PI / 4.0)), 8)])


func _set_direction(next: Vector2) -> void:
	if next == _direction:
		return
	_direction = next
	if direction_sink.is_valid():
		direction_sink.call(next)


func _emit_bomb(event: StringName) -> void:
	if bomb_sink.is_valid():
		bomb_sink.call(event)
