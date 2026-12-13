extends RefCounted
## The playground's session history: a keyframe of the whole app every INTERVAL game frames
## (tools/history/state_image.gd), so going back restores the keyframe at or before the target
## and steps on from there with the journalled changes, instead of replaying from the start.
##
## A keyframe at frame F is taken at the start of the window frame that runs game frame F + 1,
## before that frame's step: frame F has run and been drawn, and every change made by hand at
## frame F (the journal's entries at F) is already in it. Restoring it shows frame F as it was.
##
## While the history records, nodes the app lets go of (`Retire`) are kept rather than freed:
## a keyframe that still shows one puts the very same node back. A kept node no keyframe holds
## is freed at the next keyframe.
##
## Everything lives in memory and goes with the session (`reset`, `clear`): nothing is written.

const StateImage := preload("res://tools/history/state_image.gd")
const Retire := preload("res://scripts/retire.gd")

## Game frames between keyframes (one second of the original's 35 fps).
const INTERVAL := 35

## Exceptions to the generic capture (see StateImage's config keys). Everything not named here
## is captured: every node under the app, its storage properties, every script var and every
## object those reach.
const CONFIG := {
	# Accessor properties (a getter/setter over another var): the backing var is captured.
	"skip_vars": {
		"res://scripts/ui/button.gd": ["enable", "btn"],
		"res://scripts/ui/toggle_button.gd": ["enable", "isSelect", "btn"],
		"res://scripts/ui/clothes_panel.gd": ["robotId", "clothId", "hatId", "visible"],
		"res://scripts/ui/character_select_ui.gd": ["robot1ClothId", "robot1HatId", "robot2ClothId", "robot2HatId"],
		"res://scripts/ui/one_p_score_ui.gd": ["total"],
		"res://scripts/ui/how_to_play_ui.gd": ["onePOneUpDate", "onePOneLeftDate", "onePOneRightDate",
			"onePOneDownDate", "onePOneBombDate", "messenge"],
		"res://scripts/ui/game_inter_face.gd": ["scoreStr"],
		"*": ["Keydefault"],
	},
	# Loaded data the app never changes after it is made: kept by reference, not copied.
	"by_reference": {
		"res://scripts/ui/swf_screen.gd": ["layout", "_timeline", "_art"],
		"res://scripts/ui/game_actors.gd": ["_art", "_bomb_art", "_exp_art", "_item_art"],
		"res://scripts/ui/game_board.gd": ["set_data", "_art", "actor_art", "_mode_art", "_board"],
		"res://scripts/ui/fall_snow.gd": ["_snow", "_snowArr"],
		"res://scripts/ui/game_end_cartoon.gd": ["_art"],
	},
	# Inside a screen's node records, the recorded entry and its timeline data are loaded data.
	# A record's layout entry, matrix and recorded timeline are set when the record is built and
	# never changed, so they are kept by reference. Its `art` is not: a clip change clears and
	# refills it in place (SwfScreen `set_node_art`, `add_art_frames`), so it is copied.
	"keep_keys": {
		"res://scripts/ui/swf_screen.gd": {
			"_records": ["entry", "static", "track", "track_index"],
			"_by_path_rec": ["entry", "static", "track", "track_index"],
			"_by_name": ["entry", "static", "track", "track_index"],
			"_waiting": ["entry", "static", "track", "track_index"],
		},
	},
	# The playground turns the app's processing on for game frames only.
	"root_skip_props": ["process_mode"],
	"static_vars": {
		"res://scripts/quality.gd": ["level", "edges"],
		"res://scripts/ui/how_to_play_ui.gd": ["_onePOneUpDate", "_onePOneLeftDate", "_onePOneDownDate",
			"_onePOneRightDate", "_onePOneBombDate", "_twoPOneUpDate", "_twoPOneLeftDate", "_twoPOneDownDate",
			"_twoPOneRightDate", "_twoPOneBombDate", "_twoPTwoUpDate", "_twoPTwoLeftDate", "_twoPTwoDownDate",
			"_twoPTwoRightDate", "_twoPTwoBombDate"],
	},
	# Same-frame guards that hold an Engine.get_process_frames() value.
	"frame_stamps": {
		"res://scripts/ui/swf_screen.gd": ["_created_frame"],
		"res://scripts/game.gd": ["_delay_from"],
	},
	# Sounds start and end on the audio clock, not on game frames: the player nodes under
	# the audio node are left alone (the audio node's own vars are still captured).
	"skip_children_of": ["res://scripts/original_audio.gd"],
	# HC5: reuse node storage properties nothing writes (the generated set in
	# tools/history/skip_props.json), with a rotating re-read as the safety net.
	"reuse_props": true,
}

## frame -> {"image": StateImage, "pos": Dictionary (the runner's position) or {}}
var keyframes: Dictionary = {}
## Nodes the app let go of while recording (see the class notes): instance id -> node.
var kept: Dictionary = {}
## Node instance id -> how many keyframes hold it. A kept node no keyframe holds is
## freed at the next keyframe; the counts make that check O(kept), not O(keyframes x nodes).
var _held: Dictionary = {}
var roots: Array[Node] = []
## Milliseconds of the last capture and restore, and the largest capture so far.
var last_capture_msec := 0.0
var worst_capture_msec := 0.0
var last_restore_msec := 0.0
## Main-thread milliseconds the history spent in the last window frame (snapshot + deferred).
var last_frame_msec := 0.0
var frame_msec := 0.0
var _last_image = null
## The frame `_last_image` was taken at, so dropping the branch drops it too.
var _last_frame := -1
## True after a capture in this window frame: the keyframe's assembly can wait one frame,
## so the frame that paid for the snapshot does not also pay for an assembly slice.
var _captured_this_frame := false


## Start recording a new session on `app` (drops the old one).
func reset(app: Node) -> void:
	clear()
	roots = [app]
	Retire.keep = keep
	# Build the per-class property/signal/static caches once, off the first keyframes.
	StateImage.prewarm(roots, _config())


## Drop the whole history and free what it kept; stop keeping retired nodes.
func clear() -> void:
	keyframes.clear()
	_last_image = null
	_last_frame = -1
	_held.clear()
	if Retire.keep == keep:
		Retire.keep = Callable()
	for node in kept.values():
		if is_instance_valid(node) and not node.is_inside_tree():
			node.free()
	kept.clear()
	roots.clear()
	StateImage.forget_reuse()


## Drop the session's images and the reuse cache before process teardown: a finished image
## keeps its deferred state, and Godot 4.5 can abort at quit when that state outlives the
## tree (the memory check, which calls clear(), exits cleanly; the budget check did not).
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		clear()


func has_keyframe(frame: int) -> bool:
	return keyframes.has(frame)


## CONFIG plus the restore's `retire` hook: a live node the keyframe does not know (made
## after it) is kept like a node the app let go of, so a later keyframe can reattach it and
## `_prune` frees it once no keyframe holds it.
func _config() -> Dictionary:
	var config := CONFIG.duplicate()
	config["retire"] = func(node: Node) -> void: keep(node, true)
	return config


## The window frame starts: roll the per-frame timing over.
func begin_frame() -> void:
	last_frame_msec = frame_msec
	frame_msec = 0.0
	_captured_this_frame = false


## Take frame `frame`'s keyframe when it is due (every INTERVAL frames) and not taken yet.
## Its image is a deferred capture: the frame-boundary snapshot is complete, the section
## assembly is done by `advance()` in the following window frames (or `restore`). On the
## frames between keyframes, re-read a slice of the reused properties (HC5 safety net).
func maybe_capture(frame: int, pos: Dictionary) -> void:
	if roots.is_empty() or keyframes.has(frame):
		return
	if frame % INTERVAL != 0:
		StateImage.warm_reuse(roots)
		_verify_reuse()
		return
	capture(frame, pos)
	# Subclasses (the budget check's ProbeHistory) replace capture() and do not set this
	# themselves: the keyframe frame must not also pay a deferred-assembly slice.
	_captured_this_frame = true


func capture(frame: int, pos: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	var image = StateImage.begin_deferred(roots, _config())
	if keyframes.has(frame):
		_release(keyframes[frame].image)
	keyframes[frame] = {"image": image, "pos": pos.duplicate(), "reused": image.reused_keys()}
	_hold(image)
	_last_image = image
	_last_frame = frame
	_captured_this_frame = true
	_prune()
	last_capture_msec = (Time.get_ticks_usec() - t0) / 1000.0
	frame_msec += last_capture_msec
	worst_capture_msec = maxf(worst_capture_msec, last_capture_msec)


## Re-read a rotating slice of the reused node properties. A mismatch means the generated
## skip set was wrong for this session: that property is read on every keyframe from now on
## (StateImage does that), and every keyframe that reused it may hold a stale value, so drop
## them from the earliest reuse on. The earlier keyframes read the value fresh and stay exact.
func _verify_reuse() -> void:
	var t0 := Time.get_ticks_usec()
	var mismatches: Array = StateImage.verify_reused()
	frame_msec += (Time.get_ticks_usec() - t0) / 1000.0
	if mismatches.is_empty():
		return
	var first := -1
	for mismatch in mismatches:
		var node_class := String(mismatch.class)
		var key := node_class + "|" + String(mismatch.property)
		push_warning("playground history: reused property %s changed; it is read every keyframe from now on" % key)
		if not StateImage.reuse_may_skip(node_class, String(mismatch.property)):
			continue
		for at in keyframes:
			var reused_classes: Dictionary = keyframes[at].get("reused", {})
			if reused_classes.has(node_class) and (first < 0 or int(at) < first):
				first = int(at)
	if first >= 0:
		drop_from(first)
		push_warning("playground history: dropped keyframes from %d because a reused property was stale" % first)


## Spend at most `budget_usec` of this window frame finishing pending keyframes.
func advance(budget_usec: int = StateImage.DEFERRED_BUDGET_USEC) -> void:
	if _captured_this_frame:
		# The keyframe frame just paid for the snapshot; the 35-frame interval leaves room
		# to assemble it on a later frame.
		_captured_this_frame = false
		return
	var t0 := Time.get_ticks_usec()
	for at in keyframes:
		var image = keyframes[at].image
		if image.is_finished():
			continue
		var used := Time.get_ticks_usec() - t0
		if used >= budget_usec:
			break
		image.advance(budget_usec - used)
	frame_msec += (Time.get_ticks_usec() - t0) / 1000.0


## True while a keyframe still has deferred assembly to do.
func has_pending() -> bool:
	for at in keyframes:
		if not keyframes[at].image.is_finished():
			return true
	return false


## Finish every pending keyframe now (a seek may take as long as it needs).
func finish_pending() -> void:
	for at in keyframes:
		if not keyframes[at].image.is_finished():
			keyframes[at].image.finish()


## The latest keyframe at or before `frame`, or -1.
func nearest(frame: int) -> int:
	var best := -1
	for at in keyframes:
		if int(at) <= frame and int(at) > best:
			best = int(at)
	return best


## Drop keyframes at `frame` and later (a change made at `frame` starts a new branch).
func drop_from(frame: int) -> void:
	for at in keyframes.keys():
		if int(at) >= frame:
			_release(keyframes[at].image)
			keyframes.erase(at)
	# The last capture's image is only a reference for later sharing: a dropped branch must
	# not keep its deferred work (or what it froze) alive.
	if _last_frame >= frame:
		_last_image = null
		_last_frame = -1


## Put the app back to keyframe `frame`. Call it on a window frame in which no game frame
## runs: the next game frame (F + 1) then runs on the next window frame.
func restore(frame: int) -> Dictionary:
	var entry: Dictionary = keyframes[frame]
	# A seek may take time: finish a keyframe whose deferred assembly is not done.
	entry.image.finish()
	var t0 := Time.get_ticks_usec()
	var report: Dictionary = entry.image.restore(Engine.get_process_frames() + 1)
	last_restore_msec = (Time.get_ticks_usec() - t0) / 1000.0
	if not report.get("missing", []).is_empty():
		push_warning("playground history: %d missing at keyframe %d: %s" % [report.missing.size(), frame, report.missing.slice(0, 3)])
	return {"pos": entry.pos, "report": report}


## `Retire.keep`: take the node out of the tree where its deletion would have happened (now,
## or after this frame's processing for a deferred deletion) and keep it.
func keep(node: Node, now: bool) -> void:
	kept[node.get_instance_id()] = node
	var parent := node.get_parent()
	if parent == null:
		return
	if now:
		parent.remove_child(node)
	else:
		(func():
			if is_instance_valid(node) and node.get_parent() == parent:
				parent.remove_child(node)).call_deferred()


## Memory the history holds: keyframes, the bytes their images added, and the kept nodes.
func memory() -> Dictionary:
	var bytes := 0
	for at in keyframes:
		bytes += int(keyframes[at].image.added_bytes())
	return {"keyframes": keyframes.size(), "image_bytes": bytes, "kept_nodes": kept.size()}


## Count `image`'s nodes as held: a kept node one keyframe holds is not freed at the next.
func _hold(image) -> void:
	for id in image.node_ids():
		_held[id] = int(_held.get(id, 0)) + 1


## Undo `_hold` for a keyframe being dropped.
func _release(image) -> void:
	for id in image.node_ids():
		var count := int(_held.get(id, 0)) - 1
		if count <= 0:
			_held.erase(id)
		else:
			_held[id] = count


## Free kept nodes that no keyframe holds and that are out of the tree.
func _prune() -> void:
	if kept.is_empty():
		return
	for id in kept.keys():
		var node = kept[id]
		if not is_instance_valid(node):
			kept.erase(id)
		elif not node.is_inside_tree() and not _held.has(id):
			kept.erase(id)
			node.free()
