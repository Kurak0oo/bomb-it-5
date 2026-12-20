extends SceneTree
## History skips audio children. A finished effect must not be detached after
## history.clear() forgets it, even when another effect is still playing.

const Audio = preload("res://scripts/original_audio.gd")
const History = preload("res://tools/playground/history.gd")
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var history := History.new()
	var audio := Audio.new()
	root.add_child(audio)
	Retire.keep = history.keep
	var sound := AudioStreamWAV.new()
	var samples := PackedByteArray()
	samples.resize(441000)
	sound.data = samples
	var resource: WeakRef = weakref(sound)
	for key in ["uiMusic@loop", "gameMusic_1@loop", "levelComplete", "bomb"]:
		audio._streams[key] = sound
	audio.create_ui_music()
	audio.create_game_music()
	audio.create_level_complete_music()
	audio.play_sounds([&"bomb", &"bomb"])
	sound = null
	var players := audio.get_children()
	_expect(players.size() == 5, "expected three music players and two overlapping effects")
	for player in players:
		_expect(player.playing, "player did not start")
	# Force completion before the history reset, independent of the audio clock.
	var finished := players.back() as AudioStreamPlayer
	finished.stop()
	finished.finished.emit()
	history.clear()
	await process_frame
	await process_frame
	_expect(not is_instance_valid(finished), "finished effect orphaned after history reset")
	audio.free()
	for player in players:
		_expect(not is_instance_valid(player), "player survived owner free")
		if is_instance_valid(player): player.free()
	# Allow the mixer to release stopped playbacks.
	for frame in 120:
		if resource.get_ref() == null: break
		await process_frame
	_expect(resource.get_ref() == null, "audio stream still in use")
	print("%s: audio exit checks" % ("PASS" if failures == 0 else "FAIL"))
	quit(0 if failures == 0 else 1)


func _expect(ok: bool, label: String) -> void:
	if not ok:
		failures += 1
		printerr(label)
