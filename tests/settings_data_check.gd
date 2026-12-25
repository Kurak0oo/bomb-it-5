extends SceneTree
## Checkpoint 6 phone features (#95): SaveStore's stick/bomb size, control opacity, audio
## levels and vibration; OriginalAudio level application and persistence; the Haptics helper
## and its two game calls.

const SaveStore = preload("res://scripts/save_store.gd")
const Audio = preload("res://scripts/original_audio.gd")
const Haptics = preload("res://scripts/haptics.gd")
const SAVE := "user://settings-data-check-save.json"

var failures := 0
var checks := 0


class FakeScheduler extends Node:
	var ticks: Array = []
	var events: Array = []
	var directions: Array = []

	func advance_time(_seconds: float) -> Dictionary:
		var batch := {"ticks": ticks}
		ticks = []
		return batch

	func enqueue_bomb_event(actor_id: StringName, event: StringName) -> void:
		events.append([actor_id, event])

	func set_direction(actor_id: StringName, direction: Vector2) -> bool:
		directions.append([actor_id, direction])
		return true


class FakeSession extends RefCounted:
	var lives := 3
	var total_score := 0
	func settle(_outcome: StringName, _score: int, lives_after: int) -> int:
		lives = lives_after
		return 0
	func level_text() -> String:
		return ""


func _initialize() -> void:
	load("res://scripts/ui/swf_screen.gd").frame_locked = true
	_run.call_deferred()


func _run() -> void:
	_save_checks()
	_audio_checks()
	_haptics_checks()
	await _game_checks()
	await _app_checks()
	Haptics.enabled = true
	Haptics.pulses.clear()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	print("%s: %d settings data checks" % ["PASS" if failures == 0 else "FAIL", checks])
	quit(0 if failures == 0 else 1)


func _save_checks() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	var fresh := SaveStore.new(SAVE)
	_expect(_saved(fresh, "stick_size") == &"m" and _saved(fresh, "bomb_size") == &"m"
		and _saved(fresh, "control_opacity") == 100 and _saved(fresh, "music_level") == 100
		and _saved(fresh, "sound_level") == 100 and _saved(fresh, "vibration") == true,
		"the phone settings default to stick m, bomb m, opacity 100, levels 100 and vibration on")
	var constants: Dictionary = load("res://scripts/save_store.gd").get_script_constant_map()
	var sizes: Variant = constants.get("SIZES", [])
	_expect(sizes is Array and sizes.size() == 3 and &"s" in sizes and &"m" in sizes
		and &"l" in sizes, "the stick and bomb sizes are s, m and l")

	_write_save('{"stick_size": "xl", "control_opacity": 5, "music_level": 250, "vibration": "yes"}')
	var fallback := SaveStore.new(SAVE)
	_expect(_saved(fallback, "stick_size") == &"m" and _saved(fallback, "bomb_size") == &"m",
		"an unknown or missing size keeps the default")
	_expect(_saved(fallback, "control_opacity") == 20 and _saved(fallback, "music_level") == 100,
		"counterexample: opacity clamps to 20 and music clamps to 100")
	_expect(_saved(fallback, "vibration") == true, "counterexample: a non-bool vibration keeps the default")

	_write_save('{"stick_size": 3, "bomb_size": "xl", "control_opacity": 55.6, "music_level": 42.4, "sound_level": -5, "vibration": 1}')
	var wrong := SaveStore.new(SAVE)
	_expect(_saved(wrong, "stick_size") == &"m" and _saved(wrong, "bomb_size") == &"m",
		"wrong-typed and unknown sizes keep the default")
	_expect(_saved(wrong, "control_opacity") == 56 and _saved(wrong, "music_level") == 42,
		"fractional settings are rounded to int")
	_expect(_saved(wrong, "sound_level") == 0 and _saved(wrong, "vibration") == true,
		"sound level clamps up to 0 and a non-bool vibration keeps the default")

	_write_save('{"control_opacity": 250, "sound_level": 300}')
	var high := SaveStore.new(SAVE)
	_expect(_saved(high, "control_opacity") == 100 and _saved(high, "sound_level") == 100,
		"opacity and levels clamp down to their maximum")

	_write_save('{"stick_size": "l"}')
	var partial := SaveStore.new(SAVE)
	_expect(_saved(partial, "stick_size") == &"l" and _saved(partial, "bomb_size") == &"m"
		and _saved(partial, "control_opacity") == 100 and _saved(partial, "music_level") == 100
		and _saved(partial, "sound_level") == 100 and _saved(partial, "vibration") == true,
		"a missing settings field keeps its default")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	var saved := SaveStore.new(SAVE)
	saved.keys[&"bomb"] = KEY_Q
	saved.unlocks["1"] = [2, 3]
	saved.sound_on = false
	saved.music_on = false
	_set_saved(saved, "stick_size", &"l")
	_set_saved(saved, "bomb_size", &"s")
	_set_saved(saved, "control_opacity", 45)
	_set_saved(saved, "music_level", 30)
	_set_saved(saved, "sound_level", 70)
	_set_saved(saved, "vibration", false)
	_expect(saved.save_file(), "the settings save")
	var json := JSON.new()
	_expect(json.parse(FileAccess.get_file_as_string(SAVE)) == OK and json.data is Dictionary,
		"the save file is JSON")
	if json.data is Dictionary:
		var data: Dictionary = json.data
		_expect(data.get("stick_size") == "l" and data.get("bomb_size") == "s"
			and int(data.get("control_opacity", -1)) == 45 and int(data.get("music_level", -1)) == 30
			and int(data.get("sound_level", -1)) == 70 and data.get("vibration") == false,
			"the save file writes the phone settings under their JSON keys")
	var reloaded := SaveStore.new(SAVE)
	_expect(_saved(reloaded, "stick_size") == &"l" and _saved(reloaded, "bomb_size") == &"s"
		and _saved(reloaded, "control_opacity") == 45 and _saved(reloaded, "music_level") == 30
		and _saved(reloaded, "sound_level") == 70 and _saved(reloaded, "vibration") == false,
		"saved phone settings round-trip")
	_expect(reloaded.keys[&"bomb"] == KEY_Q and reloaded.unlocks.get("1") == [2, 3]
		and not reloaded.sound_on and not reloaded.music_on,
		"the existing keys, unlocks and switches still round-trip")

	var resettable := SaveStore.new(SAVE)
	_set_saved(resettable, "stick_size", &"l")
	_set_saved(resettable, "bomb_size", &"s")
	_set_saved(resettable, "control_opacity", 35)
	_set_saved(resettable, "music_level", 25)
	_set_saved(resettable, "sound_level", 65)
	_set_saved(resettable, "vibration", false)
	resettable.sound_on = false
	resettable.music_on = false
	if resettable.has_method("reset_controls"): resettable.reset_controls()
	_expect(_saved(resettable, "stick_size") == &"m" and _saved(resettable, "bomb_size") == &"m"
		and _saved(resettable, "control_opacity") == 100,
		"reset_controls restores stick size, bomb size and control opacity")
	_expect(_saved(resettable, "music_level") == 25 and _saved(resettable, "sound_level") == 65
		and _saved(resettable, "vibration") == false and not resettable.sound_on and not resettable.music_on,
		"reset_controls leaves the sound display and switches alone")
	_set_saved(resettable, "stick_size", &"l")
	_set_saved(resettable, "control_opacity", 40)
	if resettable.has_method("reset_sound_display"): resettable.reset_sound_display()
	_expect(_saved(resettable, "music_level") == 100 and _saved(resettable, "sound_level") == 100
		and _saved(resettable, "vibration") == true,
		"reset_sound_display restores both levels and vibration")
	_expect(not resettable.sound_on and not resettable.music_on
		and _saved(resettable, "stick_size") == &"l" and _saved(resettable, "control_opacity") == 40,
		"reset_sound_display leaves the switches and controls alone")

func _audio_checks() -> void:
	_expect(is_equal_approx(Audio.volume_db(100), 0.0)
		and is_equal_approx(Audio.volume_db(50), linear_to_db(0.5))
		and Audio.volume_db(0) == -80.0,
		"volume_db maps 0..100 linearly to dB and 0 to -80 dB")
	var audio = Audio.new()
	root.add_child(audio)
	_expect(audio.music_level == 100 and audio.sound_level == 100, "the audio levels default to 100")
	var calls: Array = []
	audio.persist_levels = func(sound_level: int, music_level: int): calls.append([sound_level, music_level])
	audio.set_music_level(40)
	_expect(audio.music_level == 40 and calls == [[100, 40]],
		"set_music_level persists its level as (sound_level, music_level)")
	_expect(_music_players(audio).all(func(player): return is_equal_approx(player.volume_db, Audio.volume_db(40))),
		"every music player takes volume_db(music_level)")
	audio._streams["uiMusic@loop"] = AudioStreamWAV.new()
	audio.create_ui_music()
	audio.set_music_level(25)
	var ui := audio.get_node("UiMusic") as AudioStreamPlayer
	_expect(audio.played == [&"uiMusic"] and is_equal_approx(ui.volume_db, Audio.volume_db(25)),
		"a music level change applies at once to a music player already playing")
	audio.set_music_level(-10)
	_expect(audio.music_level == 0 and is_equal_approx(ui.volume_db, -80.0) and calls[-1] == [100, 0],
		"a music level below 0 clamps to 0 (silent -80 dB)")
	audio.set_sound_level(-5)
	_expect(audio.sound_level == 0 and calls[-1] == [0, 0],
		"set_sound_level clamps below 0 and persists (sound_level, music_level)")
	audio.played.clear()
	var zero_stream := AudioStreamWAV.new()
	audio._streams["menuPress"] = zero_stream
	audio.play_sound(&"menuPress")
	var zero_player := _sound_player(audio, zero_stream)
	_expect(audio.played == [&"menuPress"] and zero_player != null and zero_player.volume_db == -80.0,
		"a sound at level 0 is silent but still records played")
	audio.set_sound_level(35)
	_expect(audio.sound_level == 35 and calls[-1] == [35, 0],
		"set_sound_level persists its level as (sound_level, music_level)")
	audio.played.clear()
	var bomb_stream := AudioStreamWAV.new()
	audio._streams["bomb"] = bomb_stream
	audio.play_sound(&"bomb")
	var bomb_player := _sound_player(audio, bomb_stream)
	_expect(bomb_player != null and is_equal_approx(bomb_player.volume_db, Audio.volume_db(35))
		and audio.played == [&"bomb"],
		"a sound player made in play_sound takes volume_db(sound_level)")
	audio.set_sound_level(250)
	_expect(audio.sound_level == 100 and calls[-1] == [100, 0]
		and zero_player != null and is_equal_approx(zero_player.volume_db, Audio.volume_db(100)),
		"set_sound_level clamps above 100 and applies to existing sound players")
	audio.set_sound_level(70)
	audio.set_music_level(45)
	var switch_calls: Array = []
	audio.persist = func(sound: bool, music: bool): switch_calls.append([sound, music])
	audio.set_sound(false)
	audio.set_music(false, false)
	_expect(audio.sound_level == 70 and audio.music_level == 45,
		"the sound and music switches do not change the levels")
	_expect(switch_calls == [[false, true], [false, false]],
		"the sound and music switches still persist through persist")
	root.remove_child(audio)
	audio.free()


func _haptics_checks() -> void:
	Haptics.pulses.clear()
	Haptics.enabled = true
	Haptics.pulse(Haptics.BOMB_MS)
	Haptics.pulse(Haptics.HIT_MS)
	_expect(Haptics.pulses == [25, 120] and Haptics.BOMB_MS == 25 and Haptics.HIT_MS == 120,
		"haptics records the bomb and hit pulse lengths")
	Haptics.pulses.clear()
	Haptics.enabled = false
	Haptics.pulse(Haptics.BOMB_MS)
	_expect(Haptics.pulses.is_empty(), "a disabled haptics helper records no pulse")
	Haptics.enabled = true
	for index in 70:
		Haptics.pulse(index)
	_expect(Haptics.pulses.size() == 64 and Haptics.pulses[0] == 6 and Haptics.pulses[63] == 69,
		"haptics keeps the newest 64 pulses")
	Haptics.pulses.clear()
	Haptics.enabled = true


func _game_checks() -> void:
	var game = load("res://scripts/game.gd").new()
	game.auto_start = false
	root.add_child(game)
	await process_frame
	game.set_process(false)
	var fake := FakeScheduler.new()
	game.scheduler = fake
	game.simulation = null
	game.practice = true
	game.session = null
	game.paused = false

	Haptics.pulses.clear()
	game.state = _human_tick(3, true)
	fake.ticks = [_human_tick(2, true)]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses == [Haptics.HIT_MS],
		"a tick that drops the human's lives pulses the hit haptic once")

	Haptics.pulses.clear()
	game.state = _human_tick(2, true)
	fake.ticks = [_human_tick(2, true)]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses.is_empty(),
		"a tick that leaves the human's lives and life unchanged does not pulse")

	Haptics.pulses.clear()
	game.state = _human_tick(1, true)
	fake.ticks = [_human_tick(2, true)]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses.is_empty(),
		"a tick that raises the human's lives does not pulse")

	Haptics.pulses.clear()
	game.state = _human_tick(1, true)
	fake.ticks = [_human_tick(1, false)]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses == [Haptics.HIT_MS],
		"a tick where the human goes from alive to dead pulses the hit haptic once")

	Haptics.pulses.clear()
	game.state = _human_tick(3, true)
	fake.ticks = [_human_tick(2, true), _human_tick(2, true), _human_tick(1, true)]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses == [Haptics.HIT_MS, Haptics.HIT_MS],
		"the hit haptic follows each tick's own previous state")

	Haptics.pulses.clear()
	game.practice = false
	game.session = FakeSession.new()
	game.result_credited = false
	game.state = _human_tick(3, true)
	fake.ticks = [_human_tick(2, false, &"lost", &"ending")]
	game.advance_time(1.0 / 35.0)
	_expect(Haptics.pulses == [Haptics.HIT_MS] and game.result_credited,
		"a tick that both drops lives and ends the round pulses the hit haptic once")
	game.practice = true
	game.session = null
	game.result_credited = false

	Haptics.pulses.clear()
	fake.events.clear()
	game.paused = false
	game.state = _human_tick(3, true)
	game._touch_bomb(&"down")
	_expect(fake.events == [[&"human", &"down"]] and Haptics.pulses == [Haptics.BOMB_MS],
		"a touch bomb press enqueues the event and pulses the bomb haptic")
	fake.events.clear()
	Haptics.pulses.clear()
	game._touch_bomb(&"up")
	_expect(fake.events == [[&"human", &"up"]] and Haptics.pulses.is_empty(),
		"a touch bomb release enqueues the event without a bomb haptic")
	fake.events.clear()
	Haptics.pulses.clear()
	game.paused = true
	game._touch_bomb(&"down")
	_expect(fake.events.is_empty() and Haptics.pulses.is_empty(),
		"a touch bomb press while the round cannot be controlled does not pulse")
	game.paused = false

	Haptics.pulses.clear()
	fake.events.clear()
	var key := InputEventKey.new()
	key.keycode = game.bindings.bomb
	key.pressed = true
	game._input(key)
	_expect(fake.events == [[&"human", &"down"]] and Haptics.pulses.is_empty(),
		"a keyboard bomb press places its event without a bomb haptic")

	root.remove_child(game)
	game.free()
	fake.free()


func _app_checks() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE))
	var saved := SaveStore.new(SAVE)
	saved.sound_on = true
	saved.music_on = true
	_set_saved(saved, "stick_size", &"l")
	_set_saved(saved, "bomb_size", &"s")
	_set_saved(saved, "control_opacity", 45)
	_set_saved(saved, "music_level", 27)
	_set_saved(saved, "sound_level", 64)
	_set_saved(saved, "vibration", false)
	saved.save_file()
	Haptics.enabled = true
	Haptics.pulses.clear()
	root.size = Vector2i(1280, 720)
	var app = load("res://scenes/main.tscn").instantiate()
	app.save_path = SAVE
	root.add_child(app)
	await process_frame
	_expect(app.audio.music_level == 27 and app.audio.sound_level == 64,
		"the app loads the saved audio levels into the audio node")
	_expect(_music_players(app.audio).all(func(player): return is_equal_approx(player.volume_db, Audio.volume_db(27))),
		"the app applies the loaded music level to the music players")
	_expect(_saved(app.store, "music_level") == 27 and _saved(app.store, "sound_level") == 64,
		"the app store keeps the loaded levels")
	_expect(not Haptics.enabled, "the app copies the saved vibration switch into the haptics helper")

	_set_saved(app.store, "stick_size", &"s")
	_set_saved(app.store, "control_opacity", 12)
	_set_saved(app.store, "vibration", true)
	app.audio.set_music_level(80)
	_expect(_saved(app.store, "music_level") == 80 and _saved(app.store, "sound_level") == 64,
		"persist_levels updates the app store")
	var disk := SaveStore.new(SAVE)
	_expect(_saved(disk, "music_level") == 80 and _saved(disk, "sound_level") == 64,
		"persist_levels saves the changed music level to disk")
	_expect(_saved(disk, "stick_size") == &"l" and _saved(disk, "bomb_size") == &"s"
		and _saved(disk, "control_opacity") == 45 and _saved(disk, "vibration") == false
		and disk.sound_on and disk.music_on,
		"persist_levels leaves every other field as it stands on disk")
	app.audio.set_sound_level(55)
	_expect(_saved(app.store, "sound_level") == 55 and _saved(app.store, "music_level") == 80,
		"persist_levels updates the store on a sound level change")
	disk = SaveStore.new(SAVE)
	_expect(_saved(disk, "music_level") == 80 and _saved(disk, "sound_level") == 55
		and _saved(disk, "stick_size") == &"l" and _saved(disk, "control_opacity") == 45
		and _saved(disk, "vibration") == false,
		"persist_levels saves only the two levels, not other in-memory store edits")
	app.queue_free()
	await process_frame


func _saved(store: Object, key: String) -> Variant:
	return store.get(key)


func _set_saved(store: Object, key: String, value: Variant) -> void:
	store.set(key, value)


func _write_save(text: String) -> void:
	var file := FileAccess.open(SAVE, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _music_players(audio: Node) -> Array:
	return [audio.get_node("UiMusic"), audio.get_node("GameMusic"), audio.get_node("Jingle")]


func _sound_player(audio: Node, stream: AudioStream) -> AudioStreamPlayer:
	for child in audio.get_children():
		if child is AudioStreamPlayer and child.stream == stream:
			return child as AudioStreamPlayer
	return null


func _human_tick(lives: int, alive: bool, outcome: StringName = &"running", stage: StringName = &"") -> Dictionary:
	var tick := {
		"outcome": outcome,
		"actors": {&"human": {"lives": lives, "alive": alive, "jump": {}}},
		"result_score": 0,
	}
	if stage != &"": tick["round_stage"] = stage
	return tick


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr(label)
