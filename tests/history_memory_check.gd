extends SceneTree
## The playground history on the real game screen: free play from the title, Start round
## (robot 0, cinema, arcade), the human idles, the AIs play, and a keyframe is taken every
## 35 game frames. Over 1050 game frames (30 keyframes after the round starts) the real
## memory the history holds for the round and the capture times must stay small: a keyframe
## stores only what changed since the previous one.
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
const MAX_KB_PER_KEYFRAME := 150.0
const MAX_CAPTURE_AVG_MS := 60.0
const MAX_CAPTURE_WORST_MS := 150.0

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
	# The round starts through the same queued change the side bar uses; the first step below
	# applies it and begins the measured window.
	pg.start_round(0, "cinema", "arcade")

	var seen := {}
	for at in pg.history.keyframes.keys():
		seen[int(at)] = true
	var before_keys: int = pg.history.keyframes.size()
	var capture_ms: Array[float] = []
	var mem_before := Performance.get_monitor(Performance.MEMORY_STATIC)
	var done := 0
	while done < FRAMES:
		await pg.step(INTERVAL)
		done += INTERVAL
		var fresh := false
		for at in pg.history.keyframes.keys():
			if not seen.has(int(at)):
				seen[int(at)] = true
				fresh = true
		if fresh:
			capture_ms.append(float(pg.history.last_capture_msec))

	var mem_after := Performance.get_monitor(Performance.MEMORY_STATIC)
	var keyframes: int = pg.history.keyframes.size() - before_keys
	# Real memory the round's keyframes hold: what clearing the history hands back, kept
	# nodes included. Two frames let the last frees show in the static monitor.
	pg.history.clear()
	await process_frame
	await process_frame
	var freed_mb := (mem_after - Performance.get_monitor(Performance.MEMORY_STATIC)) / 1048576.0
	var kb_per_keyframe := freed_mb * 1024.0 / float(maxi(keyframes, 1))
	var total_capture := 0.0
	var worst := 0.0
	for i in capture_ms.size():
		total_capture += capture_ms[i]
		# The first keyframe after the round starts builds the whole round graph once; it is
		# not what a running round pays, so it is excluded from the worst.
		if i > 0:
			worst = maxf(worst, capture_ms[i])
	var avg := total_capture / float(maxi(capture_ms.size(), 1))
	print("HISTORY: %d keyframes, real %.2f MB freed, %.1f KB/keyframe, capture avg %.1f ms worst %.1f ms"
		% [keyframes, freed_mb, kb_per_keyframe, avg, worst])

	_expect(keyframes == KEYFRAMES, "the round took %d keyframes (got %d)" % [KEYFRAMES, keyframes])
	_expect(kb_per_keyframe <= MAX_KB_PER_KEYFRAME,
		"a keyframe holds %.1f KB of real memory (max %.0f KB)" % [kb_per_keyframe, MAX_KB_PER_KEYFRAME])
	_expect(avg <= MAX_CAPTURE_AVG_MS,
		"a keyframe captures in %.1f ms on average (max %.0f ms)" % [avg, MAX_CAPTURE_AVG_MS])
	_expect(worst <= MAX_CAPTURE_WORST_MS,
		"the worst running keyframe captures in %.1f ms (max %.0f ms)" % [worst, MAX_CAPTURE_WORST_MS])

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
