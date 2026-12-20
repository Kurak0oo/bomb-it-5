extends RefCounted
## The screen's safe area (notch, punch hole, rounded corners, home bar) as margins in the
## viewport's own pixels: [left, top, right, bottom]. Phone layout keeps controls and the HUD
## inside it (checkpoint 6, #95). On a phone it is the OS's safe area; on desktop there is
## none; the playground's phone screen shapes set `override` to emulate one.

## [left, top, right, bottom] in viewport pixels while emulated; null otherwise.
static var override: Variant = null


## Whether the gameplay screen takes the phone layout: on a phone, or in the playground's
## phone screen shapes. Desktop and the comparison cases keep the original 700×510 fit.
static func phone(feature: Callable = OS.has_feature, query: Callable = _phone_query) -> bool:
	if override != null:
		return true
	if not feature.call("web"):
		return feature.call("mobile")
	match query.call():
		"1": return true
		"0": return false
	return feature.call("web_android") or feature.call("web_ios")


static func _phone_query() -> Variant:
	return JavaScriptBridge.eval("new URLSearchParams(location.search).get('phone')")


# Shell supplies CSS padding followed by canvas client width and height.
static func web_margins(data: Variant, size: Vector2) -> Array:
	if data is Array and data.size() == 6 and data[4] > 0 and data[5] > 0:
		var k := size / Vector2(data[4], data[5])
		return [data[0] * k.x, data[1] * k.y, data[2] * k.x, data[3] * k.y]
	return [0.0, 0.0, 0.0, 0.0]


static func margins(viewport: Viewport) -> Array:
	if override is Array and (override as Array).size() == 4:
		return (override as Array).duplicate()
	if viewport == null or not phone():
		return [0.0, 0.0, 0.0, 0.0]
	if OS.has_feature("web"):
		var data: Variant = JavaScriptBridge.eval("JSON.stringify(window.phoneInsets?.())")
		return web_margins(JSON.parse_string(data) if data is String else null,
			viewport.get_visible_rect().size)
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
