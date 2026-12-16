extends SceneTree
## The phone Settings hub's shell (checkpoint 6, C6-S1, #95; scripts/ui/settings_hub.gd,
## scripts/app.gd `show_settings_hub`, `_relabel_settings`; owner's decisions 2026-12-16):
## in every playground phone shape the main menu's HOW TO PLAY button shows the SWF render
## relabelled SETTINGS (`record_screen.py phone`), and a click on it opens the hub on its
## Controls tab, laid out whole inside the safe area over the controls page's own background
## (its panel and buttons hidden). Each tab button selects its tab and only that tab's page
## shows; the power-ups link opens the Guide tab; the back button returns to the main menu.
## The original shape keeps the original label and the original how-to-play page.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/settings_hub_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const SEED := 4242
const EPS := 1.01
const PHONE_ART := "res://original/screens/menu/phone/phone.json"

var pg = null
var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	_expect(FileAccess.file_exists(PHONE_ART), "the pack holds the SETTINGS render (record_screen.py phone main-menu)")
	for index in [1, 2, 3, 4, 0]:
		await pg.set_screen(index, true)
		pg.set_playing(false)
		await _check_shape(index)
	print("%s: %d settings hub checks" % ["PASS" if failures == 0 else "FAIL", checks if failures == 0 else failures])
	pg.queue_free()
	await process_frame
	quit(1 if failures > 0 else 0)


func _check_shape(index: int) -> void:
	var label := String(pg.SCREENS[index][0])
	var phone := index != 0
	var app = pg.app
	app.show_main_menu()
	await pg.step(40)
	var menu: Node2D = _swf_named(&"menu")
	if not _expect(menu != null, "%s: the main menu opens" % label): return
	var button := _rec_named(menu, "howToPlay")
	if not _expect(not button.is_empty() and button.hit != null, "%s: the menu has its HOW TO PLAY button" % label): return
	var files := []
	for art: Dictionary in button.art: files.append(String(art.file).get_file())
	var relabelled := files.size() > 0
	for f in files: relabelled = relabelled and String(f).begins_with("settings-")
	if phone:
		_expect(relabelled and files.size() == 2, "%s: the button shows the SETTINGS render, rest and hover (%s)" % [label, files])
	else:
		_expect(not relabelled, "%s: the original label stays (%s)" % [label, files])
	# A click where the button draws.
	await _click((menu.transform * menu.get_global_transform().affine_inverse() * button.hit.get_global_rect()).get_center())
	await pg.step(30)
	var hub: Control = _hub()
	if not phone:
		_expect(hub == null and app.current != &"settings_hub", "%s: HOW TO PLAY opens the original page (%s)" % [label, app.current])
		return
	if not _expect(hub != null and app.current == &"settings_hub", "%s: SETTINGS opens the hub (%s)" % [label, app.current]): return
	_expect(hub.visible and hub.tab == &"controls", "%s: the hub shows, on Controls (%s)" % [label, hub.tab])
	var page: Node2D = _swf_named(&"controls")
	if _expect(page != null, "%s: over the controls page" % label):
		var shown := 0
		var keep: PackedStringArray = page.background_paths()
		for rec: Dictionary in page._records:
			if String(rec.path).get_base_dir() == String(page.layout.screen_root) and rec.shown and not String(rec.path) in keep:
				shown += 1
		_expect(shown == 0, "%s: the page's own panel and buttons are hidden (%d shown)" % [label, shown])
		_expect(page.get_node_or_null("Cover") != null, "%s: its background covers the window" % label)
	_check_layout(label, hub)
	for id: StringName in hub.TABS:
		await _click(hub.tab_buttons[id].get_global_rect().get_center())
		_expect(hub.tab == id, "%s: the %s tab button selects it (%s)" % [label, id, hub.tab])
		for key in hub.pages:
			_expect(hub.pages[key].visible == (key == id), "%s: only %s's page shows (%s)" % [label, id, key])
	# The power-ups link (`show_how_to_play(&"power_ups")`) opens the Guide tab.
	app.show_how_to_play(&"power_ups")
	await pg.step(30)
	hub = _hub()
	_expect(hub != null and hub.tab == &"guide", "%s: the power-ups link opens Guide" % label)
	if hub == null: return
	await _click(hub.back_button.get_global_rect().get_center())
	await pg.step(30)
	_expect(app.current == &"menu" and _hub() == null, "%s: back returns to the main menu (%s)" % [label, app.current])


## The hub's canvas, back button, tabs and content all lie inside the safe area, at one
## scale, the canvas filling the safe height (or its width where the shape is narrower).
func _check_layout(label: String, hub: Control) -> void:
	var size := Vector2(pg.viewport.size)
	var m: Array = SafeArea.margins(pg.viewport)
	var safe := Rect2(Vector2(m[0], m[1]), size - Vector2(m[0] + m[2], m[1] + m[3]))
	var canvas: Control = hub.canvas
	var drawn := Rect2(canvas.global_position, canvas.size * canvas.scale)
	_expect(safe.grow(EPS).encloses(drawn), "%s: the hub lies inside the safe area (%s in %s)" % [label, drawn, safe])
	_expect(absf(drawn.size.y - safe.size.y) <= EPS or absf(drawn.size.x - safe.size.x) <= EPS,
		"%s: the hub fills the safe height or width (%s of %s)" % [label, drawn.size, safe.size])
	_expect(is_equal_approx(canvas.scale.x, canvas.scale.y), "%s: one scale (%s)" % [label, canvas.scale])
	var parts: Array[Control] = [hub.back_button, hub.content]
	for id in hub.TABS: parts.append(hub.tab_buttons[id])
	for part in parts:
		_expect(safe.grow(EPS).encloses(part.get_global_rect()), "%s: %s inside the safe area (%s)" % [label, part.name, part.get_global_rect()])
	for i in hub.TABS.size():
		for j in range(i + 1, hub.TABS.size()):
			_expect(not hub.tab_buttons[hub.TABS[i]].get_global_rect().intersects(hub.tab_buttons[hub.TABS[j]].get_global_rect()),
				"%s: tabs %d and %d do not overlap" % [label, i, j])
	_expect(not hub.content.get_global_rect().intersects(hub.tab_buttons[hub.TABS[0]].get_global_rect()),
		"%s: the content area is clear of the tabs" % label)
	_expect(hub.back_button.get_global_rect().size.x >= 44.0, "%s: back is big enough to tap (%s)" % [label, hub.back_button.get_global_rect().size])


func _click(at: Vector2) -> void:
	for pressed in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = pressed
		click.position = at
		click.global_position = at
		pg._push_to_app(click)
		await pg.step(1)
		await process_frame


func _hub() -> Control:
	for child in pg.app.screen.get_children():
		if child.name == "SettingsHub" and not child.is_queued_for_deletion(): return child
	return null


func _swf_named(id: StringName) -> Node2D:
	for child in pg.app.screen.get_children():
		if child is Node2D and "screen_name" in child and child.screen_name == id and not child.is_queued_for_deletion():
			return child
	return null


func _rec_named(swf: Node2D, name: String) -> Dictionary:
	for rec: Dictionary in swf._records:
		if String(rec.path).get_file() == name: return rec
	return {}


func _expect(ok: bool, message: String) -> bool:
	checks += 1
	if not ok:
		failures += 1
		push_error("FAIL: " + message)
		print("FAIL: " + message)
	return ok
