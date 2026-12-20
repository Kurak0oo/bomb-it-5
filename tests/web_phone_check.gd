extends SceneTree

const Safe := preload("res://scripts/ui/safe_area.gd")
const Haptics := preload("res://scripts/haptics.gd")

var failures := 0
var vibrations := []


func check(ok: bool, label: String) -> void:
	if not ok:
		push_error(label)
		failures += 1


func route(tags: Array, param: String, expected: bool, buzz: bool, supported := true) -> void:
	var feature := func(tag): return tag in tags
	var query := func(): return param
	var label := str(tags, " phone=", param, " override=", Safe.override)
	check(Safe.phone(feature, query) == expected, label)
	if "web" in tags:
		vibrations.clear()
		Haptics.pulse(25, feature, query, func(): return supported, vibrations.append)
		check(vibrations == ([25] if buzz else []), "vibration " + label)


func _initialize() -> void:
	var android := ["web", "web_android"]
	route([], "", false, false)
	route(["mobile"], "", true, false)
	route(["web", "mobile"], "", false, false)
	route(["web"], "1", true, false)
	route(["web", "web_ios"], "", true, false)
	route(android, "", true, true)
	route(android, "0", false, false)
	route(android, "1", true, false, false)
	Safe.override = [1, 2, 3, 4]
	route(android, "0", true, false)
	route(android, "1", true, false)
	check(Safe.margins(null) == Safe.override, "playground margins")
	Safe.override = null
	check(Haptics.pulses.size() == 8, "history")
	Haptics.enabled = false
	route(android, "", true, false)
	check(Haptics.pulses.size() == 8, "disabled")
	var size := Vector2(200, 300)
	for data in [null, [0, 0, 0, 0, 100, 100], [1, 2, 3, 4, 0, 100]]:
		check(Safe.web_margins(data, size) == [0.0, 0.0, 0.0, 0.0], "zero margins")
	check(Safe.web_margins([1, 2, 3, 4, 100, 100], size) == [2.0, 6.0, 6.0, 12.0], "axes")
	if failures == 0:
		print("PASS: web phone checks")
	quit(int(failures > 0))
