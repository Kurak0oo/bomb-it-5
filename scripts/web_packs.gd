extends CanvasLayer
## One serial transition at a time. Keep the pack files for the lifetime of the VFS.
static var test_root := ""
static var active: Node
static var actors := {}
static var layouts := {}
static var manifests := {}
static var mounted := {}
static var missing := {}
signal prefetch_finished
## A picture a screen needs is not on disk: the round fetches its art packs.
signal art_missing(file: String)
var _pending := ""
var _downloaded := {}
## Early bytes staged while the player is in the menus, one pack at a time.
var _prefetch_queue: Array = []
var _prefetch_running := false
var _foreground := ""
## Set while prepare() mounts a screen or round: early downloads stay stopped.
var _foreground_hold := false
var _wait_time := 0.0
var busy := false
var label := Label.new()


static func enabled() -> bool:
	return OS.has_feature("web") or not test_root.is_empty()


static func path(file: String) -> String:
	return file.simplify_path() if enabled() else ProjectSettings.globalize_path(file)


static func manifest(file: String) -> Variant:
	var screen := StringName(file.get_base_dir().get_file())
	if manifests.has(screen): return manifests[screen]
	return JSON.parse_string(FileAccess.get_file_as_string(file))


static func image(file: String) -> Image:
	if not enabled(): return Image.load_from_file(file)
	var result := Image.new()
	if result.load_png_from_buffer(FileAccess.get_file_as_bytes(file)) == OK: return result
	return null


func _ready() -> void:
	active = self
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 100
	var cover := ColorRect.new()
	cover.color = Color(0, 0, 0, 0.7)
	add_child(cover)
	cover.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cover.add_child(label)
	label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	hide()


func _exit_tree() -> void:
	if busy: get_tree().paused = false
	layouts.clear()
	manifests.clear()
	active = null


func _download(name: String, dest: String) -> bool:
	var loader := JavaScriptBridge.get_interface("gamePacks")
	if loader != null:
		var job: JavaScriptObject = loader.start(name, ProjectSettings.globalize_path(dest))
		while not job.done:
			await get_tree().process_frame
		return job.ok

	var http := HTTPRequest.new()
	add_child(http)
	http.timeout = 90
	http.download_file = dest
	var base: String = JavaScriptBridge.get_interface("document").baseURI
	var url: JavaScriptObject = JavaScriptBridge.create_object("URL", "packs/" + name + ".pck", base)
	var ok := false
	if http.request(url.href) == OK:
		var reply: Array = await http.request_completed
		ok = reply[0] == HTTPRequest.RESULT_SUCCESS and reply[1] == 200
	http.queue_free()
	return ok


func _can_prefetch() -> bool:
	return OS.has_feature("web") and test_root.is_empty()


## Packs every round needs before its seats are drawn: the shared gameplay data, the
## selected mode's art and a fixed arena. Bytes only; never sheets or outfits.
static func round_prefetch(mode: StringName, stage_set: StringName) -> Array:
	var packs := ["game", "items", "modes", "cartoons", "loading_map", "pause", "actors"]
	if MODE_ART.has(mode): packs.append(MODE_ART[mode])
	if stage_set != &"cinema" and stage_set != &"random": packs.append(String(stage_set))
	return packs


func _round_prefetch() -> Array:
	var mode := &"arcade"
	var stage_set := &"random"
	var owner := get_parent()
	if owner != null and owner.get("session") != null:
		var s = owner.session
		if s.get("mode") != null: mode = s.mode
		if s.get("stage") != null: stage_set = s.stage
	return round_prefetch(mode, stage_set)


## Start downloading the pack of the screen that comes next, if it is not here yet: ahead of
## everything else that is only staged early.
func prefetch_next(name: String) -> void:
	_prefetch_queue.erase(name)
	_enqueue_prefetch([name], true)


## Queue bytes to stage in the background, one at a time. The foreground transition
## still owns mounting and retry.
func _enqueue_prefetch(names: Array, first := false) -> void:
	if not _can_prefetch(): return
	for name in names:
		if mounted.has(name) or _downloaded.has(name) or name == _pending: continue
		if _prefetch_queue.has(name): continue
		if first: _prefetch_queue.push_front(name)
		else: _prefetch_queue.append(name)
	_run_prefetch()


func _run_prefetch() -> void:
	if _prefetch_running or not _can_prefetch(): return
	_prefetch_running = true
	while not _prefetch_queue.is_empty() and _foreground == "" and not _foreground_hold:
		var name: String = _prefetch_queue.pop_front()
		if mounted.has(name) or _downloaded.has(name): continue
		_pending = name
		if await _download(name, "user://" + name + ".pck"):
			_downloaded[name] = true
		_pending = ""
		prefetch_finished.emit()
	_prefetch_running = false


func _fetch(name: String, file: String) -> bool:
	_prefetch_queue.erase(name)
	if _pending == name:
		await prefetch_finished
	elif not _pending.is_empty():
		# The player is waiting for this pack: it goes before the queued prefetches.
		# The prefetch loop stops while _foreground is set, and a prepare call keeps it
		# stopped after this pack until the whole prepare call is done (_foreground_hold).
		_foreground = name
		await prefetch_finished
	if _downloaded.erase(name):
		_foreground = ""
		if not _foreground_hold: _run_prefetch()
		return true
	var ok: bool = await _download(name, file)
	_foreground = ""
	if not _foreground_hold: _run_prefetch()
	return ok


## Bring in the pack of a screen that is about to open, without the overlay or a pause.
## False when a foreground transition is busy or takes the download over: it then mounts
## the pack itself, and a failed download is fetched again there.
func stage(name: String) -> bool:
	if mounted.has(name): return true
	var local := not test_root.is_empty()
	if busy or not (local or _can_prefetch()): return false
	var file := (test_root if local else "user://").path_join(name + ".pck")
	if local:
		if not FileAccess.file_exists(file): return false
	else:
		# Behind the pack that is downloading, ahead of the queue.
		prefetch_next(name)
		while _pending == name or _prefetch_queue.has(name): await get_tree().process_frame
		if busy or mounted.has(name) or not _downloaded.erase(name): return mounted.has(name)
	if not _load_pack(file): return false
	mounted[name] = true
	return true


func _load_pack(file: String) -> bool:
	return ProjectSettings.load_resource_pack(file)


func _process(delta: float) -> void:
	if busy and not visible:
		_wait_time += delta
		if _wait_time >= 0.2: show()


func _mount(name: String) -> bool:
	if mounted.has(name): return true
	var local := not test_root.is_empty()
	var file := (test_root if local else "user://").path_join(name + ".pck")
	while true:
		var fetched := FileAccess.file_exists(file) if local else await _fetch(name, file)
		if fetched and _load_pack(file): break
		if local:
			missing[name] = true
			return false
		label.text = "Retrying " + name + "…"
		await get_tree().create_timer(2.0).timeout
	label.text = "Loading…"
	mounted[name] = true
	await get_tree().process_frame
	if name == "actors" or (name.begins_with("look_") and not name.ends_with("_art")):
		var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(
			"res://original/screens/game/actors/%s.json" % ("index" if name == "actors" else name)))
		if name == "actors":
			actors = data
		else:
			for cls in data:
				actors.robots[cls].looks.merge(data[cls], true)
		await get_tree().process_frame
	return true


## Resolve against the complete key index, including clips with no body or hat.
static func looks_for(seats: Array, resolve: Callable) -> Array:
	var names := {}
	if not actors.has("robots"): return []
	for seat in seats:
		var robot := "r%d" % int(seat.robot)
		for cls: String in actors.robots:
			if not cls.begins_with("_" + robot + "_"): continue
			var clip: Dictionary = actors.robots[cls]
			var body := int(seat.get("body", 0))
			var hat := int(seat.get("hat", 0))
			for key: String in [resolve.call(clip, body, hat),
					resolve.call(clip, body if clip.body else -1, hat if clip.hat else -1)]:
				if clip.looks.has(key):
					names["look_" + robot + "_" + key.replace("|", "_")] = true
	return names.keys()


## Robot-only shared art packs the built manifest holds. Robot outfits are in
## their look packs; robots 6 and 7 have no shared robot frames. web_pack_check verifies
## this list against the built manifest.
const ROBOT_ART := [0, 1, 2, 3, 4, 5]
## Mode art packs: Green Zone's flag and progress, Pac-Man's coins. Arcade and Kill
## need neither.
const MODE_ART := {&"green_zone": "modes_green_zone_art", &"pac_man": "modes_pac_man_art"}


## Every pack a round needs, from the seats and the mode. App._start_level uses the
## same list to mount (prepare) and to test whether the round is already mounted.
static func round_packs(seats: Array, mode: StringName, stage: StringName) -> Array:
	var packs := ["game", "items", "modes", "cartoons", "loading_map", "pause", "actors"]
	if MODE_ART.has(mode): packs.append(MODE_ART[mode])
	if stage != &"cinema": packs.append(String(stage))
	return packs


const COVERAGE := "res://scripts/art/atlas/sheet_coverage.json"
static var _coverage := {}
static var _coverage_read := false


## Which pictures of the pinned sheets cover, generated from the atlas index by
## tools/web/sheet_coverage.gd: packs, robots whose shared frames stay in actors_art, and
## the robot looks the sheets hold. Empty or another index means unknown: fetch the art.
static func coverage() -> Dictionary:
	if not _coverage_read:
		_coverage_read = true
		var text := FileAccess.get_file_as_string(COVERAGE)
		var data: Variant = JSON.parse_string(text) if text != "" else null
		if data is Dictionary: _coverage = data
	return _coverage


static func sheet_index() -> String:
	return String(coverage().get("index", ""))


static func covers_looks(looks: Array) -> bool:
	var cov := coverage()
	if cov.is_empty(): return false
	var table: Dictionary = cov.get("looks", {})
	for look in looks:
		if not bool(table.get(look, false)): return false
	return true


## The art packs a round needs. With usable sheets, pictures the sheets cover are left
## out and anything uncovered or unknown is fetched; without them every art pack is.
static func round_art(seats: Array, looks: Array, sheets: bool) -> Array:
	var all := ["game_art", "items_art", "cartoons_art", "actors_art", "actors_shared_art"]
	var robots := {}
	for seat in seats:
		var robot: int = int(seat.get("robot", 0))
		robots[robot] = true
		if robot in ROBOT_ART: all.append("actors_r%d_art" % robot)
	for look in looks: all.append(String(look) + "_art")
	if not sheets: return all
	var cov := coverage()
	if cov.is_empty(): return all
	var covered: Dictionary = cov.get("looks", {})
	var packs: Dictionary = cov.get("packs", {})
	# Every look pack a seated robot shows must be covered to skip its share of the art.
	var robot_ok := {}
	for robot in robots:
		var ok := true
		for look in looks:
			if String(look).begins_with("look_r%d_" % robot) and not bool(covered.get(look, false)): ok = false
		robot_ok[robot] = ok
	var needed := []
	for pack in ["game_art", "items_art", "cartoons_art"]:
		if not bool(packs.get(pack, false)): needed.append(pack)
	# Effect art is covered whenever the index says so; the 14 shared robot frames are
	# only needed when a seated robot 2/6/7 shows an outfit the sheets do not cover.
	if not bool(packs.get("actors_art", false)): needed.append("actors_art")
	var shared_ok := true
	for robot in cov.get("actors_robots", []):
		if robots.has(int(robot)) and not robot_ok.get(int(robot), false): shared_ok = false
	if not shared_ok: needed.append("actors_shared_art")
	for look in looks:
		if not bool(covered.get(look, false)): needed.append(String(look) + "_art")
	for robot in robots:
		if robot in ROBOT_ART and not robot_ok[robot]: needed.append("actors_r%d_art" % robot)
	return needed


func prepare(names: Array, seats := [], resolve := Callable()) -> bool:
	if busy: return false
	busy = true
	_foreground_hold = true
	label.text = "Loading…"
	_wait_time = 0.0
	if not _can_prefetch(): show()
	get_tree().paused = true
	await get_tree().process_frame
	var ok := true
	for name in ["common"] + names:
		if not await _mount(name):
			ok = false
			break
	if ok and not seats.is_empty():
		for name in looks_for(seats, resolve):
			if not await _mount(name):
				ok = false
				break
	# Parse each screen once before synchronous constructors, yielding between tables.
	# Only a screen prepare refreshes them: a call that mounts only art packs, or only a
	# new look table (empty names), keeps the round's game/loading_map/pause tables.
	var first := String(names[0]) if not names.is_empty() else ""
	var screen := false
	for name in names:
		if FileAccess.file_exists("res://scenes/swf/%s.json" % name) or FileAccess.file_exists("res://original/screens/%s/manifest.json" % name):
			screen = true
			break
	if ok and screen and not first.begins_with("robotIcon"):
		layouts.clear()
		manifests.clear()
		for name in names:
			var layout := "res://scenes/swf/%s.json" % name
			if not FileAccess.file_exists(layout): continue
			layouts[StringName(name)] = JSON.parse_string(FileAccess.get_file_as_string(layout))
			await get_tree().process_frame
			var manifest := "res://original/screens/%s/manifest.json" % name
			if not FileAccess.file_exists(manifest): continue
			manifests[StringName(name)] = JSON.parse_string(FileAccess.get_file_as_string(manifest))
			await get_tree().process_frame
	get_tree().paused = false
	hide()
	busy = false
	_foreground_hold = false
	if ok and _can_prefetch():
		match first:
			"title": prefetch_next("menu")
			"menu": prefetch_next("settings")
			"settings": _enqueue_prefetch(["character"] + _round_prefetch())
	_run_prefetch()
	return ok
