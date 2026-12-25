extends SceneTree
## The web sheet path of SwfAtlas (`_start_fetch`, `_pump_web`): the distinct sheet
## hashes in first-use order, one body per frame, one upload per frame, repeated logical
## sheets served from kept bytes and freed after their last use, missing/corrupt/stalled
## failures, and release() while loading. Each case is broken in tools' mutation run.
const Atlas = preload("res://scripts/ui/swf_atlas.gd")
const SIZE := 1 << 20

class Page:
	var opened := []
	var queue: Queue
	func open(base: String, names: String, bytes: int) -> Queue:
		opened.append([base, names, bytes])
		queue = Queue.new()
		return queue

class Queue:
	var failed := ""
	var ready := false
	var closed := false
	var bodies := []
	func put(body) -> void:
		bodies.append(body)
		ready = true
	func take():
		if bodies.is_empty(): return null
		var body = bodies.pop_front()
		ready = not bodies.is_empty()
		return body
	func close() -> void:
		closed = true
		bodies.clear()
		ready = false

class FakeStore extends "res://scripts/art/atlas/atlas_store.gd":
	var pumps := 0
	var released := []
	func _init() -> void:
		super({}, Callable())
	func pump() -> bool:
		pumps += 1
		return true
	func ready(_group: String) -> bool:
		return true
	func release(group: String) -> void:
		released.append(group)

var checks := 0
var failures := 0
var holder: Node2D


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL ", message)


func sheet(value: int) -> PackedByteArray:
	var body := PackedByteArray()
	body.resize(SIZE)
	body.fill(value)
	return body


## An atlas with a mounted-looking store and the given logical queue. No index is loaded:
## only the sheet path under test runs.
func make(files: Array, hashes: Array, page: Page) -> Atlas:
	var atlas := Atlas.new()
	atlas._owner = holder
	atlas._base = "http://x/atlas"
	atlas._index_hash = "0".repeat(64)
	atlas._format = "astc"
	atlas._hashes = {}
	for i in files.size():
		atlas._hashes[files[i]] = hashes[i]
	atlas._queue = files.duplicate()
	atlas._sheets = {}
	for file in files:
		atlas._sheets[file] = true
	atlas._tier = {"groups": {"game": ["sheet-0"]}, "sheets": {"sheet-0": SIZE}, "scale": 2.25, "format": "astc", "side": 1024}
	atlas._groups = ["game"]
	atlas.store = FakeStore.new()
	atlas.set_meta("fake_store", atlas.store)
	atlas.loading = true
	atlas.ready = false
	atlas.failure = ""
	atlas._provider = Callable()
	atlas._pending = ""
	atlas._bytes = PackedByteArray()
	atlas._kept = {}
	atlas._uses = {}
	atlas._kept_bytes = 0
	atlas._start_fetch(page)
	return atlas


func store_of(atlas: Atlas) -> FakeStore:
	return atlas.get_meta("fake_store")


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	holder = Node2D.new()
	root.add_child(holder)
	var a := sheet(1)
	var b := sheet(2)
	var c := sheet(3)
	var ha := Atlas.digest(a)
	var hb := Atlas.digest(b)
	var hc := Atlas.digest(c)

	# --- distinct hashes in first-use order; repeated sheets share one transfer ----------
	var files4 := ["f0", "f1", "f2", "f3"]
	var hashes4 := [ha, hb, ha, hc]
	var page := Page.new()
	var atlas := make(files4, hashes4, page)
	check(page.opened.size() == 1 and page.opened[0] == ["http://x/atlas", ",".join([ha, hb, hc]), SIZE], "first-use order request")
	check(atlas._uses == {ha: 2, hb: 1, hc: 1}, "use counts per distinct hash")
	check(atlas._sheet_fetch != null and atlas._sheet_fetch.front() == ha and not atlas._queue.is_empty(), "fetch starts at the first sheet")
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 0 and atlas._kept_bytes == 0 and atlas.failure == "", "nothing ready yet")

	# --- one body per frame, one upload per frame, repeated sheet from kept bytes --------
	var files3 := ["f0", "f1", "f2"]
	var hashes3 := [ha, hb, ha]
	page = Page.new()
	atlas = make(files3, hashes3, page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE and atlas._kept.has(ha), "first body kept and uploaded")
	check(atlas._uses.get(ha) == 1 and atlas._queue.size() == 2 and atlas.loading and not atlas.ready, "use left after first upload")
	# A second body can arrive in the same frame, but only one enters and one uploads.
	page.queue.put(b)
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE and not atlas._kept.has(hb), "one body per frame")

	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 2 and atlas._queue.size() == 1, "second body uploaded next frame")
	check(atlas._kept.has(ha) and not atlas._kept.has(hb) and atlas._kept_bytes == SIZE, "last-use bytes freed in the same frame")
	check(not atlas._uses.has(hb) and atlas._uses.get(ha) == 1, "last-use count removed")

	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 3 and atlas._queue.is_empty(), "repeated sheet served without a request")
	check(atlas._kept.is_empty() and atlas._kept_bytes == 0 and atlas._uses.is_empty(), "bytes freed after last use")
	check(atlas.ready and not atlas.loading and atlas.failure == "", "round complete")
	check(page.opened.size() == 1 and page.queue.closed, "no second request and the page queue closed")
	check(store_of(atlas).released.is_empty() and store_of(atlas).pumps >= 3, "store pumped without releasing the live group")

	# --- one upload per frame even when the kept bytes already hold the sheet ------------
	page = Page.new()
	atlas = make(["f0", "f1", "f2"], [ha, ha, ha], page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE and atlas._queue.size() == 2, "same-sheet first upload")
	await process_frame
	atlas._pump_web()
	atlas._pump_web()
	check(atlas.uploads == 2 and atlas._kept_bytes == SIZE and atlas._queue.size() == 1, "one upload per frame from kept bytes")
	page.queue.close()
	page = Page.new()

	# --- missing sheet -----------------------------------------------------------------
	page = Page.new()
	atlas = make(["f0", "f1"], [ha, hb], page)
	await process_frame
	page.queue.failed = "status 404 " + ha
	atlas._pump_web()
	check(atlas.failure == "missing or corrupt " + ha + ": status 404 " + ha, "missing sheet failure: " + atlas.failure)
	check(page.queue.closed and atlas._sheet_fetch == null and not atlas.loading and not atlas.ready, "missing sheet cancelled and closed")
	check(atlas._kept_bytes == 0 and atlas._queue.is_empty() and store_of(atlas).released == ["game"] and store_of(atlas).data._masks.is_empty(), "missing sheet released")
	check(atlas.uploads == 0, "missing sheet never uploaded")

	# --- stalled sheet (silence timeout named by hash) -----------------------------------
	page = Page.new()
	atlas = make(["f0", "f1"], [ha, hb], page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept.is_empty() and atlas._kept_bytes == 0 and atlas.loading, "before the stall")
	await process_frame
	page.queue.failed = "timeout " + hb
	atlas._pump_web()
	check(atlas.failure == "missing or corrupt " + hb + ": timeout " + hb, "stalled sheet failure: " + atlas.failure)
	check(page.queue.closed and atlas._sheet_fetch == null and not atlas.loading and atlas._queue.is_empty(), "stalled sheet cancelled")
	check(atlas._kept.is_empty() and atlas._kept_bytes == 0 and atlas.uploads == 1, "stalled sheet keeps no bytes")

	# --- the page reports a failure while the next logical sheet is a repeated one -------
	# (no new body is needed, so the page's failure must be noticed at the top of _pump_web)
	page = Page.new()
	atlas = make(["f0", "f1", "f2"], [ha, ha, hb], page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE, "repeat before the failure")
	await process_frame
	page.queue.failed = "timeout " + hb
	atlas._pump_web()
	check(atlas.failure == "missing or corrupt " + hb + ": timeout " + hb, "prompt page failure: " + atlas.failure)
	check(atlas.uploads == 1 and atlas._kept.is_empty() and atlas._kept_bytes == 0 and page.queue.closed, "no upload after the page failed")

	# --- corrupt sheet: the wrong bytes for the first hash --------------------------------
	page = Page.new()
	atlas = make(["f0"], [ha], page)
	await process_frame
	page.queue.put(b)
	atlas._pump_web()
	check(atlas.failure == "missing or corrupt " + ha + ": corrupt " + ha, "corrupt sheet failure: " + atlas.failure)
	check(page.queue.closed and atlas._sheet_fetch == null and not atlas.loading and atlas.uploads == 0, "corrupt sheet cancelled, never uploaded")
	check(atlas._kept.is_empty() and atlas._kept_bytes == 0 and atlas._queue.is_empty(), "corrupt sheet keeps no bytes")

	# --- corrupt later sheet: a repeated sheet already kept -------------------------------
	page = Page.new()
	atlas = make(files3, hashes3, page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	await process_frame
	page.queue.put(c)  # f1 expects b
	atlas._pump_web()
	check(atlas.failure == "missing or corrupt " + hb + ": corrupt " + hb, "corrupt second sheet: " + atlas.failure)
	check(atlas.uploads == 1 and atlas._kept.is_empty() and atlas._kept_bytes == 0, "partial kept bytes freed on failure")

	# --- release() while loading ----------------------------------------------------------
	page = Page.new()
	atlas = make(files3, hashes3, page)
	await process_frame
	page.queue.put(a)
	await process_frame
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE and atlas.loading, "loading before release")
	atlas.release()
	check(page.queue.closed and atlas._sheet_fetch == null, "release cancels the fetcher")
	check(atlas._kept.is_empty() and atlas._kept_bytes == 0 and atlas._queue.is_empty() and atlas._uses.is_empty(), "release frees kept bytes and queue")
	check(not atlas.loading and not atlas.ready and atlas.failure == "" and atlas._owner == null, "release resets the atlas")
	check(atlas.uploads == 1 and store_of(atlas).released == ["game"] and store_of(atlas).data._masks.is_empty(), "release stops uploads and frees the store")
	atlas.release()
	check(atlas.uploads == 1 and atlas._kept_bytes == 0, "second release is harmless")

	# --- _start_fetch failure paths ------------------------------------------------------
	page = Page.new()
	atlas = make([], [], page)
	check(atlas.failure == "no sheets" and page.opened.is_empty(), "empty queue")
	page = Page.new()
	atlas = make(["f0"], ["not-a-hash"], page)
	check(atlas.failure.begins_with("missing or corrupt ") and atlas.failure.contains("invalid sheet name") and page.opened.is_empty(), "invalid hash: " + atlas.failure)
	page = Page.new()
	atlas = make(files3, hashes3, page)
	await process_frame
	atlas._start_fetch(page)  # a retry replaces the running fetcher
	check(page.opened.size() == 2 and page.queue.closed == false and atlas.failure == "", "retry opens a new queue")
	await process_frame
	page.queue.put(a)
	atlas._pump_web()
	check(atlas.uploads == 1 and atlas._kept_bytes == SIZE, "retry uploads")

	holder.queue_free()
	if failures == 0:
		print("PASS: %d swf atlas web path checks" % checks)
	quit(int(failures > 0))
