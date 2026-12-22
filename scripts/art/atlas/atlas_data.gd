extends RefCounted
## Immutable index. Matrices map uncentred pixels to local or stage units.
var index: Dictionary
var missing := {}
var _masks := {}


func _init(contents: Dictionary) -> void:
	index = contents


static func matrix(m: Array) -> Transform2D:
	return Transform2D(Vector2(m[0], m[1]), Vector2(m[2], m[3]), Vector2(m[4], m[5]))


func miss(key: String) -> Dictionary:
	missing[key] = missing.get(key, 0) + 1
	return {}


func source(file: String) -> Array:
	if not index.sources.has(file):
		miss(file)
	return index.sources.get(file, [])


func resolve_look_key(name: String, cloth: int, hat: int) -> String:
	if not index.robots.has(name):
		miss(name)
		return ""
	var info: Dictionary = index.robots[name]
	# RobotView.setRobotMc selects body, then hat. Past the last frame
	# each part stops independently, including the absent (-1) case.
	var key := "%d|%d" % [cloth, hat]
	if info.keys.has(key):
		return key
	key = "%d|%d" % [mini(cloth, int(info.body_frames)-1), mini(hat, int(info.hat_frames)-1)]
	if info.keys.has(key):
		return key
	return "%d|%d" % [0 if info.body else -1, 0 if info.hat else -1]


func robot_frame(name: String, number: int, cloth := 0, hat := 0) -> Dictionary:
	var key := resolve_look_key(name, cloth, hat)
	if key.is_empty():
		return {}
	var robot: Dictionary = index.robots[name]
	if not robot.looks.has(key):
		return miss(name + ":" + key)
	var result := frame(robot.looks[key], number)
	if not result.is_empty():
		result.hand = Vector2(robot.hand[0], robot.hand[1])
	return result


func frame(clip: String, number: Variant) -> Dictionary:
	var key := str(number)
	var frames: Dictionary = index.clips.get(clip, {}).get("frames", {})
	if not frames.has(key):
		return miss(clip + ":" + key)
	var row: Dictionary = frames[key]
	var result := row.duplicate()
	result.attachments = []
	for a in row.get("attachments", []):
		result.attachments.append({"clip": a.clip, "transform": matrix(a.transform)})
	if row.has("counter"):
		result.counter = matrix(row.counter)
	return result


func hit(id: String, pixel: Vector2i) -> bool:
	var rec: Dictionary = index.sprites.get(id, {})
	if rec.is_empty() or not index.masks.has(rec.file):
		miss("mask:" + id)
		return false
	if not Rect2i(0, 0, rec.size[0], rec.size[1]).has_point(pixel):
		return false
	if not _masks.has(rec.file):
		_masks[rec.file] = Marshalls.base64_to_raw(index.masks[rec.file])
	var i := pixel.y * int(rec.size[0]) + pixel.x
	return (_masks[rec.file][i >> 3] & (1 << (i & 7))) != 0
