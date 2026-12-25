extends SceneTree
## The phone Settings hub's shell (checkpoint 6, C6-S1, #95; scripts/ui/settings_hub.gd,
## scripts/app.gd `show_settings_hub`, `_relabel_settings`; owner's decisions 2026-12-16):
## in every playground phone shape the main menu's HOW TO PLAY button shows the SWF render
## relabelled SETTINGS (`record_screen.py phone`), and a click on it opens the hub on its
## Controls tab, laid out whole inside the safe area over the controls page's own background
## (its panel and buttons hidden). Each tab button selects its tab and only that tab's page
## shows; the power-ups link opens the Guide tab; the back button returns to the main menu.
## The original shape keeps the original label and the original how-to-play page.
## The tabs (C6-S2..S4): every page's controls lie inside the content area, clear of each
## other, in every phone shape. CONTROLS: S / M / L and the opacity are saved and applied to
## the gameplay screen's stick and button (their radius and alpha) and to the preview; RESET
## CONTROLS puts M, M, 100% back; in the preview a drag on the stick walks the robot by the
## game's movement rules (never into a wall) and the bomb button places no bomb. SOUND &
## DISPLAY: the sliders set and save the audio levels, VIBRATION switches Haptics and is saved,
## QUALITY sets the stage quality; RESET DEFAULTS puts 100%, 100%, ON and HIGH back. GUIDE: the
## sub-tabs show their part; TRY CONTROLS opens CONTROLS; the power-ups list and the four mode
## cards are the pack's images, each mode with its description.
##
## Run:
##   godot --headless --path . --fixed-fps 35 --script res://tests/settings_hub_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const SafeArea := preload("res://scripts/ui/safe_area.gd")
const SaveStore := preload("res://scripts/save_store.gd")
const TouchControls := preload("res://scripts/ui/touch_controls.gd")
const Haptics := preload("res://scripts/haptics.gd")
const Quality := preload("res://scripts/quality.gd")
const SwfScreen := preload("res://scripts/ui/swf_screen.gd")
const StageSets := preload("res://scripts/simulation/stage_sets.gd")
const HubWidgets := preload("res://scripts/ui/hub_widgets.gd")
const SEED := 4242
const EPS := 1.01
const PHONE_ART := "res://original/screens/menu/phone/phone.json"

var pg = null
var failures := 0
var checks := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	await _check_one_tap()
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	_expect_art(FileAccess.file_exists(PHONE_ART), "the pack holds the SETTINGS render (record_screen.py phone main-menu)")
	for index in [1, 2, 3, 4, 0]:
		await pg.set_screen(index, true)
		pg.set_playing(false)
		await _check_shape(index)
	print("%s: %d settings hub checks" % ["PASS" if failures == 0 else "FAIL", checks if failures == 0 else failures])
	pg.queue_free()
	await process_frame
	quit(1 if failures > 0 else 0)


## One real finger is one press (review of 881f49b..19cbe56, #95): with the project's
## touch/mouse emulation on, a tap reaches a Control as a touch and as an emulated mouse press.
## The switch flips once, the picker picks once, the slider starts and ends one drag.
func _check_one_tap() -> void:
	var emulating: bool = ProjectSettings.get_setting("input_devices/pointing/emulate_mouse_from_touch", false)
	_expect(emulating, "the project emulates a mouse from touch (the case this covers)")
	# Each widget in turn, in a viewport of its own.
	var toggle = HubWidgets.Toggle.new(true)
	var flips: Array = []
	toggle.toggled_to.connect(func(on: bool) -> void: flips.append(on))
	await _tap(toggle, func() -> Vector2: return toggle.get_global_rect().get_center())
	_expect(flips == [false], "one tap flips VIBRATION's switch once (%s)" % [flips])
	var picker = HubWidgets.Segmented.new([&"s", &"m", &"l"] as Array[StringName], ["S", "M", "L"] as Array[String], &"m")
	var picks: Array = []
	picker.changed.connect(func(v: StringName) -> void: picks.append(v))
	await _tap(picker, func() -> Vector2: return picker.get_global_transform() * picker.part_rect(2).get_center())
	_expect(picks == [&"l"], "one tap picks once (%s)" % [picks])
	var slider = HubWidgets.LevelSlider.new(0, 100, 50)
	var releases: Array = []
	slider.released.connect(func(v: int) -> void: releases.append(v))
	await _tap(slider, func() -> Vector2: return slider.get_global_transform() * slider.knob_at())
	_expect(releases.size() == 1, "one tap starts and ends one slider drag (%s releases)" % releases.size())


## One finger down and up on `widget`, delivered as a device with the project's emulation on
## delivers it: the touch, then the mouse press Godot makes of it (device DEVICE_ID_EMULATION).
## Pushed into a viewport of its own (a headless root window takes no GUI input).
func _tap(widget: Control, where: Callable) -> void:
	var view := SubViewport.new()
	view.size = Vector2i(200, 100)
	root.add_child(view)
	widget.position = Vector2(10, 10)
	widget.size = Vector2(180, 60)
	view.add_child(widget)
	await process_frame
	var at: Vector2 = where.call()
	for pressed in [true, false]:
		var tap := InputEventScreenTouch.new()
		tap.index = 0
		tap.position = at
		tap.pressed = pressed
		view.push_input(tap)
		var copy := InputEventMouseButton.new()
		copy.device = InputEvent.DEVICE_ID_EMULATION
		copy.button_index = MOUSE_BUTTON_LEFT
		copy.pressed = pressed
		copy.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
		copy.position = at
		copy.global_position = at
		view.push_input(copy)
		await process_frame
	view.queue_free()
	await process_frame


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
		_expect_art(relabelled and files.size() == 2, "%s: the button shows the SETTINGS render, rest and hover (%s)" % [label, files])
	else:
		_expect(not relabelled, "%s: the original label stays (%s)" % [label, files])
	# A click where the button draws.
	await _click((menu.transform * menu.get_global_transform().affine_inverse() * button.hit.get_global_rect()).get_center())
	await pg.step(30)
	var hub: Control = _hub()
	if not phone:
		_expect(hub == null and app.current != &"settings_hub", "%s: HOW TO PLAY opens the original page (%s)" % [label, app.current])
		# Leave the way a player does: the page's BACK (`HowToPlayUI.backHandle`) destroys its
		# controller, which holds its buttons and fields in cycles until then.
		var original: Node2D = _swf_named(&"controls")
		if _expect(original != null and original.has_meta("controller"), "%s: the original page has its controller" % label):
			original.get_meta("controller").backHandle("")
		await pg.step(30)
		_expect(app.current == &"menu", "%s: its BACK returns to the main menu (%s)" % [label, app.current])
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
	_check_page_layout(label, hub)
	if index == 1:
		await _check_controls(label, hub)
		await _check_sound(label, hub)
		await _check_guide(label, hub)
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


## Every page's widgets inside the content area and inside the safe area, clear of each other.
func _check_page_layout(label: String, hub: Control) -> void:
	var content: Rect2 = hub.content.get_global_rect()
	for id: StringName in hub.TABS:
		hub.select(id)
		var page: Control = hub.pages[id]
		var parts: Array = []
		match id:
			&"controls": parts = [page.preview, page.stick_size, page.bomb_size, page.opacity, page.reset_button]
			&"sound": parts = [page.music, page.sound, page.vibration, page.quality, page.reset_button]
			&"guide": parts = [page.tabs, page.cards[0], page.cards[1], page.try_button]
		for i in parts.size():
			var r: Rect2 = parts[i].get_global_rect()
			_expect(content.grow(EPS).encloses(r), "%s %s: %s inside the content area (%s in %s)" % [label, id, parts[i].name, r, content])
			for j in range(i + 1, parts.size()):
				_expect(not r.grow(-0.5).intersects(parts[j].get_global_rect().grow(-0.5)),
					"%s %s: %s and %s do not overlap" % [label, id, parts[i].name, parts[j].name])
	hub.select(&"controls")


func _saved() -> SaveStore:
	return SaveStore.new(pg.SAVE_PATH)


func _check_controls(label: String, hub: Control) -> void:
	hub.select(&"controls")
	var page: Control = hub.pages[&"controls"]
	var preview: Control = page.preview
	var r0: float = preview.stick_radius
	var b0: float = preview.bomb_radius
	await _click_part(page.stick_size, 2)
	await _click_part(page.bomb_size, 0)
	_expect(page.store.stick_size == &"l" and _saved().stick_size == &"l", "%s: STICK SIZE L is saved (%s)" % [label, _saved().stick_size])
	_expect(page.store.bomb_size == &"s" and _saved().bomb_size == &"s", "%s: BOMB SIZE S is saved (%s)" % [label, _saved().bomb_size])
	_expect(is_equal_approx(TouchControls.stick_scale, 1.2) and is_equal_approx(TouchControls.bomb_scale, 0.8),
		"%s: the gameplay controls take L and S (%s, %s)" % [label, TouchControls.stick_scale, TouchControls.bomb_scale])
	_expect(is_equal_approx(preview.stick_radius, r0 * 1.2) and is_equal_approx(preview.bomb_radius, b0 * 0.8),
		"%s: the preview's stick and button resize (%s -> %s, %s -> %s)" % [label, r0, preview.stick_radius, b0, preview.bomb_radius])
	# The opacity: a drag to the track's left end, then let go.
	var slider: Control = page.opacity
	var track: Rect2 = slider.track()
	var start: Vector2 = slider.get_global_transform() * slider.knob_at()
	var end: Vector2 = slider.get_global_transform() * Vector2(track.position.x - 40, slider.size.y * 0.5)
	await _drag(start, end)
	_expect(int(page.store.control_opacity) == 20 and _saved().control_opacity == 20,
		"%s: OPACITY drags to its 20%% floor and is saved on release (%d, saved %d)" % [label, page.store.control_opacity, _saved().control_opacity])
	_expect(is_equal_approx(TouchControls.opacity, 0.2), "%s: the controls' alpha follows (%s)" % [label, TouchControls.opacity])
	# The preview: the stick pushed right walks the robot right, along row 1, never into a wall.
	var before: Vector2 = preview.actor.position
	var stick: Vector2 = preview.get_global_transform() * preview.stick_center
	var right: Vector2 = preview.get_global_transform() * (preview.stick_center + Vector2(preview.stick_radius, 0))
	_mouse(stick, true)
	await process_frame
	_motion(right)
	for i in 60: preview.step()
	# Row 1 of the recorded map: floor at columns 1-2, a box at column 3 (scenes/swf/game.json).
	var at: Vector2 = preview.actor.position
	_expect(at.x > before.x + 0.5 and at.x < 2.5 and is_equal_approx(at.y, before.y),
		"%s: the preview's robot walks right and stops at the box in column 3 (%s -> %s)" % [label, before, at])
	_expect(preview.sim.snapshot().board.get(Vector2i(3, 1)) == &"soft", "%s: (the box is there)" % label)
	_expect(preview.clip_class.ends_with("_Right"), "%s: facing right (%s)" % [label, preview.clip_class])
	var cell := Vector2i((preview.actor.position as Vector2).round())
	_expect(preview.sim.snapshot().board.get(cell) == &"floor", "%s: it stands on floor (%s)" % [label, cell])
	_mouse(right, false)
	await process_frame
	# Held left while a setting changes (the preview lays out again), then let go: the robot
	# stops (review of 881f49b..19cbe56, #95: it kept walking on a cached direction).
	var left: Vector2 = preview.get_global_transform() * (preview.stick_center - Vector2(preview.stick_radius, 0))
	_mouse(stick, true)
	await process_frame
	_motion(left)
	for i in 2: preview.step()
	preview.refresh()
	_mouse(left, false)
	await process_frame
	var let_go: Vector2 = preview.actor.position
	for i in 5: preview.step()
	_expect(not preview.touch.stick_held() and preview.touch.direction() == Vector2.ZERO
		and (preview.actor.position as Vector2).is_equal_approx(let_go),
		"%s: let go after a settings change, the preview's robot stops (%s -> %s)" % [label, let_go, preview.actor.position])
	var bomb: Vector2 = preview.get_global_transform() * preview.bomb_center
	_mouse(bomb, true)
	await process_frame
	_expect(preview.touch.bomb_held(), "%s: the preview's bomb button lights up" % label)
	for i in 10: preview.step()
	_expect(preview.sim.snapshot().bombs.is_empty(), "%s: the preview places no bomb" % label)
	_mouse(bomb, false)
	await process_frame
	# The gameplay screen takes the sizes and opacity.
	await _click(page.reset_button.get_global_rect().get_center())
	_expect(page.store.stick_size == &"m" and page.store.bomb_size == &"m" and int(page.store.control_opacity) == 100,
		"%s: RESET CONTROLS puts M, M, 100%% back" % label)
	_expect(_saved().stick_size == &"m" and _saved().control_opacity == 100 and is_equal_approx(TouchControls.opacity, 1.0),
		"%s: and saves and applies them" % label)
	_expect(page.stick_size.value == &"m" and page.opacity.value == 100, "%s: the widgets show them" % label)


func _check_sound(label: String, hub: Control) -> void:
	await _click(hub.tab_buttons[&"sound"].get_global_rect().get_center())
	var page: Control = hub.pages[&"sound"]
	var audio: Node = pg.app.audio
	var slider: Control = page.music
	var t: Rect2 = slider.track()
	await _drag(slider.get_global_transform() * slider.knob_at(), slider.get_global_transform() * (t.position + Vector2(t.size.x * 0.4, 0)))
	_expect(int(audio.music_level) == 40 and _saved().music_level == 40, "%s: MUSIC drags to 40%% and is saved (%d, saved %d)" % [label, audio.music_level, _saved().music_level])
	_expect(is_equal_approx(audio._ui.volume_db, linear_to_db(0.4)), "%s: the menu music plays at 40%% (%s dB)" % [label, audio._ui.volume_db])
	slider = page.sound
	t = slider.track()
	await _drag(slider.get_global_transform() * slider.knob_at(), slider.get_global_transform() * (t.position - Vector2(30, 0)))
	_expect(int(audio.sound_level) == 0 and _saved().sound_level == 0, "%s: SOUND FX drags to 0%% and is saved (%d)" % [label, audio.sound_level])
	await _click(page.vibration.get_global_rect().get_center())
	_expect(not Haptics.enabled and not _saved().vibration, "%s: VIBRATION OFF switches the buzz off and is saved" % label)
	var pulses := Haptics.pulses.size()
	Haptics.pulse(Haptics.BOMB_MS)
	_expect(Haptics.pulses.size() == pulses, "%s: no buzz while off" % label)
	await _click_part(page.quality, 0)
	_expect(Quality.level == &"low", "%s: QUALITY LOW sets the stage quality (%s)" % [label, Quality.level])
	await _click(page.reset_button.get_global_rect().get_center())
	_expect(int(audio.music_level) == 100 and int(audio.sound_level) == 100 and Haptics.enabled and Quality.level == &"high",
		"%s: RESET DEFAULTS puts 100%%, 100%%, ON and HIGH back (%d, %d, %s, %s)" % [label, audio.music_level, audio.sound_level, Haptics.enabled, Quality.level])
	var saved := _saved()
	_expect(saved.music_level == 100 and saved.sound_level == 100 and saved.vibration, "%s: and saves them" % label)
	_expect(page.music.value == 100 and page.vibration.on and page.quality.value == &"high", "%s: the widgets show them" % label)


func _check_guide(label: String, hub: Control) -> void:
	await _click(hub.tab_buttons[&"guide"].get_global_rect().get_center())
	var page: Control = hub.pages[&"guide"]
	_expect(page.part == &"basics" and page.cards[0].visible and not page.power_ups.visible, "%s: GUIDE opens on BASICS" % label)
	await _click_part(page.tabs, 1)
	_expect(page.part == &"power_ups" and page.power_ups.visible and not page.cards[0].visible, "%s: POWER-UPS shows the list" % label)
	_expect_art(page.power_ups.texture != null, "%s: the list is the original's image" % label)
	await _click_part(page.tabs, 2)
	_expect(page.part == &"modes" and page.mode_cards[0].visible, "%s: MODES shows the cards" % label)
	for i in page.mode_cards.size():
		_expect(page.mode_texts[i] != "", "%s: mode %d has its description" % [label, i])
		_expect_art(page.mode_cards[i].texture != null, "%s: mode %d has its card" % [label, i])
	await _click_part(page.tabs, 0)
	await _click(page.try_button.get_global_rect().get_center())
	_expect(hub.tab == &"controls", "%s: TRY CONTROLS opens CONTROLS (%s)" % [label, hub.tab])


## A click on part `index` of a segmented choice.
func _click_part(widget: Control, index: int) -> void:
	await _click(widget.get_global_transform() * widget.part_rect(index).get_center())


func _drag(from: Vector2, to: Vector2) -> void:
	_mouse(from, true)
	await process_frame
	for i in 6:
		_motion(from.lerp(to, (i + 1) / 6.0))
		await process_frame
	_mouse(to, false)
	await pg.step(1)
	await process_frame


func _mouse(at: Vector2, pressed: bool) -> void:
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = pressed
	click.position = at
	click.global_position = at
	click.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	pg._push_to_app(click)


func _motion(at: Vector2) -> void:
	var move := InputEventMouseMotion.new()
	move.position = at
	move.global_position = at
	move.button_mask = MOUSE_BUTTON_MASK_LEFT
	pg._push_to_app(move)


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


## An expectation about the original's own images: it holds when any local art is present,
## and is noted as skipped when there is none.
func _expect_art(ok: bool, message: String) -> void:
	if DirAccess.dir_exists_absolute("res://original"): _expect(ok, message)
	else: print("SKIP (no local art): " + message)
