extends RefCounted
## Fetches atlas sheets several at a time through the page's `gameSheets` and hands
## them over in order. HTTPRequest reads one chunk per frame, 64 KiB by default, so a
## 1 MiB sheet needs at least 16 frames there. At most one sheet body enters the game's
## memory per process frame. The caller still owns the upload slot (SwfAtlas.claim_upload).
static var _taken_frame := -1

## Set once a sheet is missing, late or corrupt. The queue is then closed.
var failure := ""
var delivered := 0
var _names := PackedStringArray()
var _bytes := 0
var _queue: Variant


## Each sheet is fetched once, however often its SHA-256 name repeats.
## `loader` stands in for the page's object in checks.
func start(base: String, names: Array, bytes: int, loader: Variant = null) -> void:
	cancel()
	failure = ""
	delivered = 0
	_bytes = bytes
	var seen := {}
	for name: String in names:
		if name.length() != 64 or not name.is_valid_hex_number():
			_fail("invalid sheet name " + name)
			return
		seen[name] = true
	if seen.is_empty(): return
	_names = PackedStringArray(seen.keys())
	if loader == null and OS.has_feature("web"): loader = JavaScriptBridge.get_interface("gameSheets")
	if loader == null:
		_fail("sheet loader unavailable")
		return
	_queue = loader.open(base, ",".join(_names), bytes)


## The sheet the next take() returns, or "" once all are delivered.
func front() -> String:
	return _names[delivered] if delivered < _names.size() else ""


## The next sheet's bytes, or nothing if it is not here yet.
func take() -> PackedByteArray:
	var none := PackedByteArray()
	if _queue == null or _taken_frame == Engine.get_process_frames(): return none
	if _queue.failed != "":
		_fail(_queue.failed)
		return none
	if not _queue.ready: return none
	_taken_frame = Engine.get_process_frames()
	var body: Variant = _queue.take()
	if body is JavaScriptObject: body = JavaScriptBridge.js_buffer_to_packed_byte_array(body)
	if not body is PackedByteArray or body.size() != _bytes or _digest(body) != front():
		_fail("corrupt " + front())
		return none
	delivered += 1
	if front() == "": _close()
	return body


func cancel() -> void:
	_close()
	_names = PackedStringArray()
	delivered = 0


func _fail(reason: String) -> void:
	cancel()
	failure = reason


func _close() -> void:
	if _queue != null: _queue.close()
	_queue = null


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _queue != null: _queue.close()


static func _digest(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(bytes)
	return context.finish().hex_encode()
