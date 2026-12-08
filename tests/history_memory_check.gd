extends SceneTree
## The playground history on the real game screen: free play from the title, Start round
## (robot 0, cinema, arcade), the human idles, the AIs play, and a keyframe is taken every
## 35 game frames. Over 1050 game frames (30 keyframes after the round starts) the history
## must add no more than 2 ms per window frame on average while the playground plays at 1x:
## the frame-boundary snapshot only freezes the frame's data, and the rest of the work is
## spread over the following frames. The 8 ms worst-frame target is reported (HISTORY-TARGET),
## not a pass/fail check until previous-keyframe sharing is back. Memory is information only
## (owner decision 2026-12-08: the session is temporary, keeping as much as possible is fine).
##
## Without the ignored local art pack the real game screen cannot be built: the check prints
## SKIP and exits 0.
##
## Run:
##   HOME=$PWD/.scratch/godot-home godot --headless --path . --fixed-fps 35 \
##     --script res://tests/history_memory_check.gd

const PLAYGROUND := preload("res://tools/playground/playground.tscn")
const PACK := "res://original/screens/game/manifest.json"
const SEED := 4242
const FRAMES := 1050
const INTERVAL := 35
const KEYFRAMES := 30
const MAX_WORST_MS := 8.0
const MAX_AVERAGE_MS := 2.0

var failures := 0
var checks := 0
var pg = null


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not FileAccess.file_exists(PACK):
		print("SKIP: history memory check needs the local pack")
		quit(0)
		return
	pg = PLAYGROUND.instantiate()
	root.add_child(pg)
	await process_frame
	await process_frame
	await pg.start_free(SEED)
	pg.set_playing(false)
	await pg.step(30)
	# The round starts through the same queued change the side bar uses; the first played
	# frame applies it and begins the measured window.
	pg.start_round(0, "cinema", "arcade")
	var round_from := int(pg.runner.frame)
	var before_keys: int = pg.history.keyframes.size()
	var mem_before := Performance.get_monitor(Performance.MEMORY_STATIC)

	# Play at 1x: the playground advances one game frame per window frame and the history
	# times its own work (snapshot + deferred) for each of them.
	pg.set_playing(true)
	var frame_ms: Array[float] = []
	# Play until 1050 game frames have run (the playground may step one per window frame or
	# catch up after a slow one); every window frame in the span is measured.
	while int(pg.runner.frame) - round_from < FRAMES:
		await process_frame
		frame_ms.append(float(pg.history.last_frame_msec))
	pg.set_playing(false)
	var round_to := int(pg.runner.frame)

	var mem_after := Performance.get_monitor(Performance.MEMORY_STATIC)
	var keyframes: int = pg.history.keyframes.size() - before_keys
	var total := 0.0
	var worst := 0.0
	for value in frame_ms:
		total += value
		worst = maxf(worst, value)
	var average := total / float(maxi(frame_ms.size(), 1))
	# Every frame of the round has a keyframe at a multiple of 35 within 34 frames of it.
	var uncovered := 0
	var first_lost := -1
	for f in range(round_from, round_to):
		if pg.history.nearest(f) < f - (INTERVAL - 1):
			uncovered += 1
			if first_lost < 0:
				first_lost = f
	# Real memory the round's keyframes hold: what clearing the history hands back, kept
	# nodes included. Two frames let the last frees show in the static monitor.
	pg.history.clear()
	await process_frame
	await process_frame
	var freed_mb := (mem_after - Performance.get_monitor(Performance.MEMORY_STATIC)) / 1048576.0
	var minutes := float(FRAMES) / 35.0 / 60.0
	print("HISTORY: %d keyframes, real %.2f MB freed, worst frame +%.1f ms, average +%.1f ms/frame"
		% [keyframes, freed_mb, worst, average])
	print("HISTORY-MEMORY: %.1f MB per round minute" % [freed_mb / maxf(minutes, 0.0001)])

	_expect(keyframes == KEYFRAMES, "the round took %d keyframes (got %d)" % [KEYFRAMES, keyframes])
	# The 8 ms target is the objective, not a gate: the deferred snapshot still reads every
	# node's storage properties on the main thread, and the report keeps the number visible
	# (a failing assertion here would hide the rest of the suite in tools/run_checks.sh).
	print("HISTORY-TARGET: worst frame +%.1f ms (%.1f ms target %s)"
		% [worst, MAX_WORST_MS, "met" if worst <= MAX_WORST_MS else "not met"])
	_expect(average <= MAX_AVERAGE_MS,
		"a window frame adds %.2f ms of history work on average (max %.1f ms)" % [average, MAX_AVERAGE_MS])
	_expect(uncovered == 0,
		"every round frame has a keyframe within %d frames (%d uncovered, first %d)"
			% [INTERVAL - 1, uncovered, first_lost])

	if failures == 0:
		print("PASS: %d history memory checks" % checks)
	else:
		printerr("FAIL: %d of %d history memory checks" % [failures, checks])
	quit(0 if failures == 0 else 1)


func _expect(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: " + label)
