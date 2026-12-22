extends SceneTree
const Packs = preload("res://scripts/web_packs.gd")

class FakePacks extends Packs:
	signal release
	var calls := []
	var loads := []
	var result := false

	func _can_prefetch() -> bool:
		return test_root.is_empty()

	func _download(pack: String, dest: String) -> bool:
		calls.append(pack)
		if pack == "menu" or pack == "settings":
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
	check(packs.calls.size() == before and before == 5 and packs.loads.size() == 4, "no extra transfers or mounts")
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
	if not failures: print("PASS: web prefetch overlap, reuse, retry and overlay cleanup")
	quit(int(failures > 0))
