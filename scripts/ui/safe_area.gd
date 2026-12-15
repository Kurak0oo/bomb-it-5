extends RefCounted
## The screen's safe area (notch, punch hole, rounded corners, home bar) as margins in the
## viewport's own pixels: [left, top, right, bottom]. Phone layout keeps controls and the HUD
## inside it (checkpoint 6, #95). On a phone it is the OS's safe area; on desktop there is
## none; the playground's phone screen shapes set `override` to emulate one.

## [left, top, right, bottom] in viewport pixels while emulated; null otherwise.
static var override: Variant = null


## Whether the gameplay screen takes the phone layout: on a phone, or in the playground's
## phone screen shapes. Desktop and the comparison cases keep the original 700×510 fit.
static func phone() -> bool:
	return override != null or OS.has_feature("mobile")


static func margins(viewport: Viewport) -> Array:
	if override is Array and (override as Array).size() == 4:
		return (override as Array).duplicate()
	if viewport == null or not OS.has_feature("mobile"):
		return [0.0, 0.0, 0.0, 0.0]
	var screen := Vector2(DisplayServer.screen_get_size())
	var safe := Rect2(DisplayServer.get_display_safe_area())
	if screen.x <= 0.0 or screen.y <= 0.0 or safe.size.x <= 0.0 or safe.size.y <= 0.0:
		return [0.0, 0.0, 0.0, 0.0]
	# A phone game is full screen: screen pixels map onto the viewport by one factor per axis.
	var k := viewport.get_visible_rect().size / screen
	return [safe.position.x * k.x, safe.position.y * k.y,
		(screen.x - safe.end.x) * k.x, (screen.y - safe.end.y) * k.y]


## The safe area as a rect in viewport pixels.
static func rect(viewport: Viewport) -> Rect2:
	var size := viewport.get_visible_rect().size if viewport != null else Vector2.ZERO
	var m := margins(viewport)
	return Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))
