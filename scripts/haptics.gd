extends RefCounted
## Phone vibration: a short buzz on a bomb press and a longer one when the player is hit.
## The device vibrates only on mobile; every requested pulse is recorded (newest 64 kept)
## so checks can read them.

const BOMB_MS := 25
const HIT_MS := 120
const MAX_PULSES := 64

static var enabled := true
## Every requested pulse length in milliseconds, oldest dropped past 64; checks read it.
static var pulses: Array[int] = []


static func pulse(ms: int) -> void:
	if not enabled: return
	pulses.append(ms)
	while pulses.size() > MAX_PULSES: pulses.pop_front()
	if OS.has_feature("mobile"):
		Input.vibrate_handheld(ms)
