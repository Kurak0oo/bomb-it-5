extends RefCounted
## Phone vibration: a short buzz on a bomb press and a longer one when the player is hit.
## The device vibrates only on mobile; every requested pulse is recorded (newest 64 kept)
## so checks can read them.

const SafeArea := preload("res://scripts/ui/safe_area.gd")
const BOMB_MS := 25
const HIT_MS := 120
const MAX_PULSES := 64

static var enabled := true
## Every requested pulse length in milliseconds, oldest dropped past 64; checks read it.
static var pulses: Array[int] = []


static func pulse(ms: int, feature: Callable = OS.has_feature,
		query: Callable = SafeArea._phone_query, supported: Callable = _can_vibrate,
		vibrate: Callable = _vibrate) -> void:
	if not enabled: return
	pulses.append(ms)
	while pulses.size() > MAX_PULSES: pulses.pop_front()
	if SafeArea.override != null:
		return
	if feature.call("web"):
		if feature.call("web_android") and SafeArea.phone(feature, query) and supported.call():
			vibrate.call(ms)
	elif feature.call("mobile"):
		Input.vibrate_handheld(ms)


static func _can_vibrate() -> bool:
	return JavaScriptBridge.eval("window.phoneStarted === true && typeof navigator.vibrate === 'function'") == true


static func _vibrate(ms: int) -> void:
	JavaScriptBridge.eval("navigator.vibrate(%d)" % ms)
