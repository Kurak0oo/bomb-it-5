extends "res://tests/transition_timing_check.gd"
## Run with the same live packs as board_art_check. Count actual traversals,
## not timer samples. Use the generated game layout and its pause hit target.

class CountedScreen extends Swf:
	var walks := 0
	var visits := 0

	func _apply(i_screen: int) -> void:
		walks += 1
		super(i_screen)

	func _show_art(rec: Dictionary, i: int, frame: int) -> void:
		visits += 1
		super(rec, i, frame)


func _route(_args: PackedStringArray) -> void:
	var s := CountedScreen.new()
	s.open_delay = 2
	s.build(&"game")
	s.live_game = true
	view.add_child(s)
	s.set_process(false)
	s._created_frame = -1
	var events := []
	var hit = s._hits.get_child(0)
	var child: Dictionary = hit.rec
	var parent: Dictionary = s._by_path_rec[child.parent]
	s.opened.connect(func(): events.append("open"))
	var observe := func(t: int):
		events.append([t, hit.visible, child.node.is_visible_in_tree()])
		if t == 0: s.set_path_shown(parent.path, false)
		if t == 1: s.set_path_shown(parent.path, true)
		if t == 2: child.node.hide()
	s.advanced.connect(observe)
	s._process(5.0 / Swf.FPS)
	_check(events == ["open", [0,true,true], [1,false,false], [2,true,true], [3,true,true]],
		"open, ordered signals and synchronous mutations " + str(events))
	s.advanced.disconnect(observe)
	s._process(1.0 / Swf.FPS)
	s.walks = 0
	s.visits = 0
	var at: Array = child.entry.stage_matrix
	s.move_node(parent.path, at)
	s._process(4.0 / Swf.FPS)
	_check(child.node.transform.is_equal_approx(Transform2D.IDENTITY), "parent move reaches child")
	s.set_path_shown(parent.path, false)
	s._process(5.0 / Swf.FPS)
	_check(not hit.visible and child.node.visible and not child.node.is_visible_in_tree(), "hidden ancestor")
	s.move_node(child.path, parent.entry.stage_matrix)
	s._process(1.0 / Swf.FPS)
	_check(not hit.visible and child.node.global_transform.is_equal_approx(Swf._matrix(parent.entry.stage_matrix)),
		"cached parent placement and hit visibility")
	s.set_path_shown(parent.path, true)
	s._process(1.0 / Swf.FPS)
	_check(hit.visible and child.node.is_visible_in_tree(), "visible ancestor")
	s._process(5.0 / Swf.FPS)
	s._flush_apply()
	print("live walks=", s.walks, " art visits=", s.visits, " steps=", s.frames_since_created)
	_check(s.frames_since_created == 22 and s._t == 20, "elapsed steps")
	_check(s.walks == 4, "redundant live traversals " + str(s.walks))
	s.walks = 0
	s._timeline = {"capture_index": 2, "period": 4}
	s._process(5.0 / Swf.FPS)
	_check(s.walks == 5 and s.index == s._timeline_index(s._t), "timeline fallback")
	s._timeline = {}
	s.live_game = false
	s.walks = 0
	s._process(4.0 / Swf.FPS)
	_check(s.walks == 4, "recorded fallback")
	s.live_game = true
	Swf.frame_locked = true
	s._process(5.0 / Swf.FPS)
	Swf.frame_locked = false
	_check(s.walks == 5 and s._t == 30, "locked single step")
	s.free()
	if failures == 0: print("PASS live apply")
