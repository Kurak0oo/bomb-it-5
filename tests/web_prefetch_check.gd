extends SceneTree
const Packs = preload("res://scripts/web_packs.gd")

class FakePacks extends Packs:
	signal release
	var calls := []
	var loads := []
	var result := false
	var block_all := false

	func _can_prefetch() -> bool:
		return test_root.is_empty()

	func _download(pack: String, dest: String) -> bool:
		calls.append(pack)
		if block_all or pack == "menu" or pack == "settings":
			await release
			return result
		return true

	func _load_pack(file: String) -> bool:
		loads.append(file.get_file().get_basename())
		return true

var failures := 0

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		print("FAIL ", message)


func until(condition: Callable, frames := 60) -> bool:
	for i in frames:
		if condition.call(): return true
		await process_frame
	return false


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var packs := FakePacks.new()
	root.add_child(packs)
	check(await packs.prepare(["title"]), "title")
	check(packs.calls == ["common", "title", "menu"], "menu starts after title")
	check(not paused and not packs.busy and not packs.visible, "background stays interactive")
	packs.prepare(["menu"])
	check(paused and packs.busy and not packs.visible, "input blocked before overlay")
	for frame in 12: await process_frame
	check(packs.visible and packs.calls.count("menu") == 1, "slow join shows overlay")
	packs.result = true
	packs.release.emit()
	for frame in 8: await process_frame
	check(packs.loads.count("menu") == 1 and packs.calls.count("settings") == 1, "single mount and next request")
	check(not paused and not packs.busy and not packs.visible, "menu usable during settings fetch")
	packs.result = false
	packs.release.emit()
	check(not paused and not packs.busy and packs.calls.count("settings") == 1, "failure stays idle")
	packs.prepare(["settings"])
	for frame in 3: await process_frame
	check(packs.calls.count("settings") == 2, "foreground retries failed speculation")
	packs.result = true
	packs.release.emit()
	for frame in 8: await process_frame
	check(not paused and not packs.busy and not packs.visible, "retry cleanup")
	check(packs.loads == ["common", "title", "menu", "settings"], "mount order")
	var before := packs.calls.size()
	packs.prepare(["menu"])
	for frame in 10:
		await process_frame
		check(not packs.visible, "cached transition stays clear")
	check(packs.calls.size() == before and before == 13 and packs.loads.size() == 4, "no extra transfers or mounts")
	check(packs.calls == ["common", "title", "menu", "settings", "settings", "character", "game", "items", "modes", "cartoons", "loading_map", "pause", "actors"], "character then round packs staged after settings")
	check(not packs.calls.any(func(n): return n.begins_with("look_") or n.ends_with("_art") or n.begins_with("actors_r")), "no outfit or art pack prefetched")
	check(not paused and not packs.busy, "cached cleanup")
	# A fast transfer can finish before the player requests the next screen.
	Packs.mounted.erase("menu")
	check(await packs.prepare(["title"]), "return to title")
	packs.release.emit()
	check(not paused and not packs.busy and not Packs.mounted.has("menu"), "only stage bytes")
	check(await packs.prepare(["menu"]), "consume completed download")
	check(packs.calls.size() == before + 1 and packs.loads.size() == 5, "reuse completed transfer")
	check(not paused and not packs.busy and not packs.visible, "completed transfer cleanup")
	packs.free()
	# After settings, character is fetched, then the packs every round needs, one at a
	# time. A pack the player is waiting for goes before the rest of the queue.
	Packs.mounted.clear()
	Packs.test_root = ""
	var early := FakePacks.new()
	early.block_all = true
	root.add_child(early)
	early.prepare(["settings"])
	check(await until(func(): return early.calls == ["common"]), "settings starts after common: " + str(early.calls))
	check(early.loads.is_empty(), "prefetch stages bytes only")
	early.result = true
	early.release.emit()
	check(await until(func(): return early.calls == ["common", "settings"]), "settings next: " + str(early.calls))
	early.release.emit()
	check(await until(func(): return early.calls == ["common", "settings", "character"]), "character fetched after settings: " + str(early.calls))
	check(early.loads == ["common", "settings"], "prefetch stages bytes only")
	early.release.emit()
	check(await until(func(): return early.calls.size() == 4), "round packs start after character: " + str(early.calls))
	check(early.calls[3] == "game", "game first after character")
	# The player opens a menu while game is prefetching; the waited pack goes first.
	early.prepare(["menu"])
	check(await until(func(): return early._foreground == "menu"), "foreground request takes priority")
	early.release.emit()
	check(await until(func(): return early.calls.size() == 5), "waited pack starts: " + str(early.calls))
	check(early.calls[4] == "menu", "waited pack goes before the rest: " + str(early.calls))
	early.release.emit()
	check(await until(func(): return early.calls.size() >= 6), "prefetch resumes after the waited pack: " + str(early.calls))
	check(early.calls[5] == "items", "queue resumes at items")
	check(not early.calls.any(func(n): return n.begins_with("look_") or n.ends_with("_art") or n.begins_with("actors_r")), "no outfit or art pack prefetched early")
	early.free()
	# (4) The player presses START while character/round packs are still queued: after each
	# waited pack the early queue stays stopped until the whole prepare call is done.
	Packs.mounted.clear()
	Packs.test_root = ""
	var startp := FakePacks.new()
	startp.block_all = true
	root.add_child(startp)
	startp.prepare(["settings"])
	check(await until(func(): return startp.calls == ["common"]), "start: common")
	startp.result = true
	startp.release.emit()
	check(await until(func(): return startp.calls == ["common", "settings"]), "start: settings")
	startp.release.emit()
	check(await until(func(): return startp.calls == ["common", "settings", "character"]), "start: character")
	startp.prepare(["game", "pause"])
	check(await until(func(): return startp._foreground == "game"), "start: game waits for character")
	startp.release.emit()
	check(await until(func(): return startp.calls == ["common", "settings", "character", "game"]), "start: game fetched")
	startp.release.emit()
	check(await until(func(): return startp.calls.size() >= 5), "start: next download: " + str(startp.calls))
	if startp.calls.size() >= 5 and startp.calls[4] == "pause":
		check(not startp.calls.any(func(n): return n == "items"), "start: early queue stays stopped during prepare: " + str(startp.calls))
		startp.release.emit()
		check(await until(func(): return startp.calls.size() >= 6), "start: queue resumes after prepare: " + str(startp.calls))
		check(startp.calls[5] == "items", "start: early queue resumes after prepare: " + str(startp.calls))
	else:
		check(false, "start: the next waited pack goes next; no early pack starts inside prepare: " + str(startp.calls))
	startp.release.emit()
	await process_frame
	startp.free()
	# The screen that opens next is prepared ahead of the round packs still queued, even when
	# another download is running (`App._warm_next`).
	Packs.mounted.clear()
	Packs.test_root = ""
	var ahead := FakePacks.new()
	ahead.block_all = true
	ahead.result = true
	root.add_child(ahead)
	ahead._enqueue_prefetch(["character", "game", "items", "loading_map"])
	var staged := {}
	var stage := func(): staged.ok = await ahead.stage("loading_map")
	stage.call()
	check(ahead.calls == ["character"], "stage: waits for the running download: " + str(ahead.calls))
	ahead.release.emit()
	check(await until(func(): return ahead.calls.size() == 2), "stage: next download")
	check(ahead.calls[1] == "loading_map", "stage: the next screen goes ahead of the round packs: " + str(ahead.calls))
	check(not staged.has("ok"), "stage: still waiting for its pack")
	ahead.release.emit()
	check(await until(func(): return staged.has("ok")), "stage: finishes")
	check(staged.get("ok") == true and ahead.loads == ["loading_map"], "stage: mounts only the next screen")
	check(ahead.calls.count("loading_map") == 1 and ahead.calls[2] == "game", "stage: the queue resumes: " + str(ahead.calls))
	ahead.release.emit()
	await process_frame
	ahead.free()
	if not failures: print("PASS: web prefetch overlap, reuse, retry, early chain, priority, round start and overlay cleanup")
	quit(int(failures > 0))
