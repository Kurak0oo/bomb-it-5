extends RefCounted
## A browser tells the page, not Godot, that the player went to another tab or app, and
## Godot sends no application notification for it (its canvas focus is a window's). The page's
## own events are passed on as the notifications the desktop and iOS builds get, so the game
## has one way to hear of it (`Game._notification`).

static var _page: JavaScriptObject
static var _listener: JavaScriptObject


static func watch() -> void:
	if not OS.has_feature("web") or _listener != null: return
	_page = JavaScriptBridge.get_interface("document")
	var window: JavaScriptObject = JavaScriptBridge.get_interface("window")
	_listener = JavaScriptBridge.create_callback(_told)
	_page.addEventListener("visibilitychange", _listener)
	for event in ["blur", "focus", "pageshow"]: window.addEventListener(event, _listener)


## Runs inside the page's event: a hidden page draws no frame to run it in.
static func _told(args: Array) -> void:
	var left: bool = _page.hidden or args[0].type == "blur"
	(Engine.get_main_loop() as SceneTree).root.propagate_notification(
		Node.NOTIFICATION_APPLICATION_FOCUS_OUT if left else Node.NOTIFICATION_APPLICATION_FOCUS_IN)
