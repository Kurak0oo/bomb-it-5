extends SceneTree
## The game side of sheet fetching. tools/web/test_sheet_loader.cjs covers the page side.
const Fetch = preload("res://scripts/art/atlas/sheet_fetch.gd")
const BYTES := 64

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
		var body = bodies.pop_front()
		ready = not bodies.is_empty()
		return body
	func close() -> void: closed = true

var checks := 0
var failures := 0


func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		print("FAIL ", message)


func _initialize() -> void:
	run.call_deferred()


func sheet(value: int) -> PackedByteArray:
	var body := PackedByteArray()
	body.resize(BYTES)
	body.fill(value)
	return body


func run() -> void:
	var bodies := [sheet(1), sheet(2), sheet(3)]
	var names := bodies.map(Fetch._digest)
	var page := Page.new()
	var fetch := Fetch.new()

	# Repeats share one transfer, in first-use order.
	fetch.start("http://x/atlas", [names[0], names[1], names[0], names[2], names[1]], BYTES, page)
	check(page.opened == [["http://x/atlas", ",".join(names), BYTES]], "request")
	var queue := page.queue
	check(fetch.take().is_empty() and fetch.failure == "" and fetch.front() == names[0], "nothing ready")
	for body in bodies: queue.put(body)
	for i in 3:
		await process_frame
		check(fetch.front() == names[i], "front %d" % i)
		check(fetch.take() == bodies[i], "body %d" % i)
		check(fetch.take().is_empty(), "one per frame %d" % i)
	check(fetch.delivered == 3 and fetch.front() == "" and fetch.failure == "" and queue.closed, "complete")
	await process_frame
	check(fetch.take().is_empty() and fetch.failure == "", "take after the end")

	# One allowance covers every fetcher.
	var other := Fetch.new()
	var other_page := Page.new()
	fetch.start("b", [names[0]], BYTES, page)
	other.start("b", [names[1]], BYTES, other_page)
	page.queue.put(bodies[0])
	other_page.queue.put(bodies[1])
	await process_frame
	check(not fetch.take().is_empty() and other.take().is_empty(), "shared frame")
	await process_frame
	check(other.take() == bodies[1], "next frame")

	for bad in [["wrong hash", bodies[1]], ["short", bodies[0].slice(1)], ["no buffer", null]]:
		fetch.start("b", [names[0], names[1]], BYTES, page)
		queue = page.queue
		queue.put(bad[1])
		await process_frame
		check(fetch.take().is_empty() and fetch.failure == "corrupt " + names[0], bad[0])
		check(queue.closed and fetch.front() == "", bad[0] + " closes")

	fetch.start("b", [names[0]], BYTES, page)
	page.queue.failed = "status 404"
	await process_frame
	check(fetch.take().is_empty() and fetch.failure == "status 404" and page.queue.closed, "page failure")

	# A retry starts clean and closes what it replaces.
	fetch.start("b", [names[0]], BYTES, page)
	queue = page.queue
	check(fetch.failure == "", "retry clears failure")
	fetch.start("b", [names[1]], BYTES, page)
	check(queue.closed and not page.queue.closed, "replaced")
	page.queue.put(bodies[1])
	await process_frame
	check(fetch.take() == bodies[1], "retry body")

	fetch.start("b", [names[0]], BYTES, page)
	fetch.cancel()
	check(page.queue.closed and fetch.front() == "" and fetch.take().is_empty() and fetch.failure == "", "cancel")
	fetch.start("b", [names[0]], BYTES, page)
	fetch = null
	check(page.queue.closed, "dropped fetcher closes its queue")

	fetch = Fetch.new()
	var opened := page.opened.size()
	fetch.start("b", ["../x"], BYTES, page)
	check(fetch.failure != "" and page.opened.size() == opened, "invalid name")
	fetch.start("b", [], BYTES, page)
	check(fetch.failure == "" and fetch.front() == "" and page.opened.size() == opened, "empty")
	fetch.start("b", [names[0]], BYTES)
	check(fetch.failure == "sheet loader unavailable", "no page")
	if failures == 0: print("PASS: %d sheet fetch checks" % checks)
	quit(int(failures > 0))
