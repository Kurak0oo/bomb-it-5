extends SceneTree
## StateImage (tools/history/state_image.gd): an exact in-memory image of a node subtree
## plus every script object reachable from it, restored in place. The checks build their
## own synthetic nodes and objects (no game scene, no art) and cover the capture/restore
## rules one by one.
##
## Run:
##   godot --headless --path . --script res://tests/state_image_check.gd

const StateImageLib = preload("res://tools/history/state_image.gd")

var _failures: int = 0
var _checks: int = 0
var _roots: Array[Node] = []
var _lambda_hits: int = 0
var _method_hits: int = 0


class PlainObject extends RefCounted:
	var number: int = 1
	var text: String = "alpha"
	var vec: Vector2 = Vector2(3, 4)
	var typed: Array[StringName] = []
	var mapping: Dictionary = {}
	var packed: PackedInt32Array = []


class BaseObject extends RefCounted:
	var base_value: int = 1


class DerivedObject extends BaseObject:
	var derived_value: int = 2


class SharedObject extends RefCounted:
	var left: Array = []
	var right: Array = []
	var shared: Dictionary = {}
	var array_alias: Array = []
	var also: Dictionary = {}


class ShareObject extends RefCounted:
	var big: Array = []
	var change: Dictionary = {}
	var number: int = 0


class LinkNode extends Node:
	var first: Object = null
	var second: Object = null


class HolderNode extends Node:
	var object: Object = null


class VarNode extends Node2D:
	var energy: int = 10
	var tag: String = "ok"


class SignalNode extends Node2D:
	signal ping(value)
	var marker: int = 0


class DetachedHolder extends RefCounted:
	var held: Node = null


class DetachedNode extends Node2D:
	var counter: int = 0


class Peer extends RefCounted:
	var value: int = 0


class Dropper extends RefCounted:
	var peer: Peer = null


class StaticObject extends RefCounted:
	static var static_counter: int = 0
	var tick: int = 0
	var zero_tick: int = 0


class KeepObject extends RefCounted:
	var bomb: Dictionary = {}
	var direct: Dictionary = {}


class SkipObject extends RefCounted:
	var skipped_number: int = 1
	var restored_number: int = 2


class CycleObject extends RefCounted:
	var cycle: Array = []


class ReadOnlyNode extends Node:
	var locked: int:
		get:
			return 7
	var free_value: int = 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_values_restore()
	_test_inherited_vars()
	_test_aliasing()
	_test_restore_twice()
	_test_sharing_previous()
	_test_nodes()
	_test_per_instance_metadata()
	_test_detached_node()
	_test_signals()
	_test_dropped_refcounted()
	_test_static_vars_and_frame_stamps()
	_test_keep_keys_and_by_reference()
	_test_skips()
	_test_resource_reference()
	_test_shader_material()
	_test_digest_and_diff()
	_test_freed_node()
	_test_cycle()
	_test_read_only()
	for node in _roots:
		if is_instance_valid(node):
			node.free()
	_roots.clear()
	if _failures == 0:
		print("PASS: %d state image checks" % _checks)
	else:
		printerr("FAIL: %d of %d state image checks" % [_failures, _checks])
	quit(0 if _failures == 0 else 1)


## Rules 3 and 5c/5d: scalar, String, Vector2, typed Array, Dictionary and PackedInt32Array
## vars are captured by value and a mutated object gets every one back; typed arrays keep
## their element type.
func _test_values_restore() -> void:
	var object := PlainObject.new()
	object.typed = [&"one", &"two"]
	object.mapping = {"a": 1, "nested": {"b": 2}}
	object.packed = PackedInt32Array([1, 2, 3])
	var holder := _holder(object)
	var image = _capture([holder])
	var record := _record_for(image, object)
	_expect(not record.is_empty(), "values: a reachable RefCounted gets a record")
	_expect(int(record.vars.size()) == 6, "values: every member var is captured")
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "values: restoring a healthy object reports nothing missing")
	object.number = 9
	object.text = "changed"
	object.vec = Vector2(30, 40)
	object.typed.clear()
	object.mapping["a"] = 9
	object.mapping["nested"]["b"] = 9
	object.mapping["later"] = true
	object.packed.append(4)
	report = image.restore(0)
	_expect(object.number == 1, "values: int var restored")
	_expect(object.text == "alpha", "values: String var restored")
	_expect(object.vec == Vector2(3, 4), "values: Vector2 var restored")
	_expect(object.typed == [&"one", &"two"], "values: typed Array var restored")
	_expect(object.typed.is_typed() and object.typed.get_typed_builtin() == TYPE_STRING_NAME,
		"values: restored Array keeps its element type")
	_expect(object.mapping == {"a": 1, "nested": {"b": 2}}, "values: Dictionary var restored")
	_expect(object.packed == PackedInt32Array([1, 2, 3]), "values: PackedInt32Array var restored")
	_expect(report.vars_set >= 6, "values: restore reports the member vars it set")
	holder.free()


## Rule 1: for a script that extends another script, the inherited script's vars are
## member vars too and are captured and restored.
func _test_inherited_vars() -> void:
	var object := DerivedObject.new()
	var holder := _holder(object)
	var image = _capture([holder])
	var record := _record_for(image, object)
	_expect(record.vars.has("base_value") and record.vars.has("derived_value"),
		"inherited vars: both the base and the derived script var are captured")
	object.base_value = 10
	object.derived_value = 20
	image.restore(0)
	_expect(object.base_value == 1, "inherited vars: the base script var is restored")
	_expect(object.derived_value == 2, "inherited vars: the derived script var is restored")
	holder.free()


## Rule 1: metadata is a per-instance storage property, not a name in the shared
## (class, script) cache, so two nodes of one class keep their own metadata.
func _test_per_instance_metadata() -> void:
	var root_node := Node2D.new()
	root_node.name = "MetaRoot"
	var left := Node2D.new()
	left.name = "Left"
	left.set_meta("side", "left")
	var right := Node2D.new()
	right.name = "Right"
	right.set_meta("side", "right")
	right.set_meta("extra", 5)
	root_node.add_child(left)
	root_node.add_child(right)
	root.add_child(root_node)
	var image = _capture([root_node])
	left.set_meta("side", "changed")
	right.set_meta("side", "changed")
	right.set_meta("extra", 9)
	image.restore(0)
	_expect(String(left.get_meta("side", "")) == "left", "metadata: one instance's metadata is restored")
	_expect(String(right.get_meta("side", "")) == "right", "metadata: the sibling keeps its own value")
	_expect(int(right.get_meta("extra", 0)) == 5, "metadata: a second per-instance key is restored")
	root_node.free()


## Rule 3 (aliasing): one dictionary held in two Arrays and in two objects is captured
## once; restore rebuilds one shared copy so mutating through one path is seen by all,
## and that copy is not the live dictionary from capture time.
func _test_aliasing() -> void:
	var first := SharedObject.new()
	var second := SharedObject.new()
	var dictionary: Dictionary = {"n": 1}
	var shared_array: Array = [dictionary]
	first.shared = dictionary
	first.left = shared_array
	first.right = [shared_array]
	first.array_alias = shared_array
	second.also = dictionary
	var link := LinkNode.new()
	link.first = first
	link.second = second
	var image = _capture([link])
	var first_record := _record_for(image, first)
	var stored_dictionary = first_record.vars["shared"].value
	var stored_array = first_record.vars["array_alias"].value
	_expect(is_same(stored_dictionary, stored_array[0]),
		"aliasing: one dictionary reached twice is stored as one copy")
	dictionary["n"] = 99
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "aliasing: restore reports nothing missing")
	_expect(is_same(first.left[0], first.right[0][0]), "aliasing: two array paths get one dictionary")
	_expect(is_same(first.left[0], second.also), "aliasing: two objects get one dictionary")
	_expect(is_same(first.left, first.array_alias), "aliasing: one Array reached twice is one copy")
	_expect(not is_same(first.left[0], dictionary), "aliasing: restored copy is not the live dictionary")
	_expect(not is_same(first.left, shared_array), "aliasing: restored Array is not the live Array")
	_expect(first.left[0]["n"] == 1, "aliasing: restore uses capture-time content, not later mutations")
	first.left[0]["n"] = 42
	_expect(first.right[0][0]["n"] == 42 and second.also["n"] == 42,
		"aliasing: mutating through one path after restore is seen through the others")
	link.free()


## Rule 6/9 and item 1c: restore does not consume or mutate the image, so calling it twice
## from one image produces the same state both times.
func _test_restore_twice() -> void:
	var object := PlainObject.new()
	object.typed = [&"x"]
	object.mapping = {"k": 1}
	var holder := _holder(object)
	var image = _capture([holder])
	var before: Dictionary = image.stats()
	var frame_before: int = image.capture_frame
	object.number = 7
	object.mapping = {"k": 9}
	image.restore(0)
	var first_number := object.number
	var first_mapping := object.mapping.duplicate(true)
	object.number = 70
	object.mapping = {"k": 90}
	var report: Dictionary = image.restore(0)
	_expect(object.number == first_number, "restore twice: the second restore returns the same int")
	_expect(object.mapping == first_mapping, "restore twice: the second restore returns the same dictionary")
	_expect(image.stats() == before and image.capture_frame == frame_before,
		"restore twice: the image keeps its counts and capture frame")
	holder.free()


## Rule 4: a capture with `previous` shares unchanged containers (same stored value) and
## reports the sharing; bytes only grow with what was newly copied.
func _test_sharing_previous() -> void:
	var object := ShareObject.new()
	for i in 200:
		object.big.append(i)
	for i in 40:
		object.change["key%d" % i] = i
	object.number = 1
	var holder := _holder(object)
	var first = _capture([holder])
	var first_bytes: int = first.added_bytes()
	object.change["key0"] = -1
	object.number = 2
	var second = _capture([holder], {}, first)
	var first_record := _record_for(first, object)
	var second_record := _record_for(second, object)
	var second_stats: Dictionary = second.stats()
	_expect(int(second_stats.shared) > 0, "sharing: the next image reports shared values")
	_expect(second.added_bytes() < first_bytes, "sharing: shared values do not add bytes")
	_expect(is_same(first_record.vars["big"].value, second_record.vars["big"].value),
		"sharing: an unchanged container is the previous image's stored container")
	holder.free()


## Rules 1 and 5a/5b/5c: child order, instances, names, positions, visibility, modulate,
## text, metadata and a script var are all restored; a live child the image does not know
## is removed and handed to `retire`.
func _test_nodes() -> void:
	var root_node := Node2D.new()
	root_node.name = "NodeRoot"
	var sprite := Sprite2D.new()
	sprite.name = "Sprite"
	sprite.position = Vector2(5, 6)
	sprite.set_meta("tag", "red")
	var scripted := VarNode.new()
	scripted.name = "Var"
	scripted.energy = 10
	scripted.tag = "ok"
	var label := Label.new()
	label.name = "Label"
	label.text = "before"
	root_node.add_child(sprite)
	root_node.add_child(scripted)
	root_node.add_child(label)
	root_node.position = Vector2(10, 20)
	root_node.set_meta("alpha", 1)
	root.add_child(root_node)
	var captured_children: Array[Node] = root_node.get_children(false)
	var captured_ids := captured_children.map(func(node: Node): return node.get_instance_id())
	var captured_position := root_node.position
	var captured_modulate := root_node.modulate
	var retired: Array[Node] = []
	var image = _capture([root_node], {"retire": func(node): retired.append(node)})
	# Mutate after capture, then restore.
	root_node.remove_child(scripted)
	var intruder := Node.new()
	intruder.name = "Intruder"
	root_node.add_child(intruder)
	root_node.move_child(label, 0)
	sprite.name = "Renamed"
	root_node.position = Vector2(-1, -2)
	root_node.visible = false
	root_node.modulate = Color.RED
	root_node.set_meta("alpha", 9)
	sprite.position = Vector2(50, 60)
	sprite.set_meta("tag", "blue")
	label.text = "after"
	scripted.energy = 99
	scripted.tag = "bad"
	var report: Dictionary = image.restore(0)
	var live_children: Array[Node] = root_node.get_children(false)
	var live_ids := live_children.map(func(node: Node): return node.get_instance_id())
	_expect(live_ids == captured_ids, "nodes: child instances and order are restored")
	_expect(live_children.map(func(node: Node): return String(node.name)) == ["Sprite", "Var", "Label"],
		"nodes: child names are restored")
	_expect(scripted.get_parent() == root_node and scripted.get_index(false) == 1,
		"nodes: the removed child is put back at its captured index")
	_expect(not is_instance_valid(intruder) or intruder.get_parent() == null,
		"nodes: the unknown live child is detached")
	_expect(retired.size() == 1 and retired[0] == intruder, "nodes: the unknown child reaches retire")
	intruder.free()
	_expect(report.detached == 1 and report.detached == image.last_restore.detached,
		"nodes: the restore report counts the retired child")
	_expect(report.reparented >= 1, "nodes: the removed child counts as reparented")
	_expect(root_node.position == captured_position, "nodes: root position restored")
	_expect(root_node.visible, "nodes: root visibility restored")
	_expect(root_node.modulate == captured_modulate, "nodes: root modulate restored")
	_expect(int(root_node.get_meta("alpha", 0)) == 1, "nodes: metadata restored")
	_expect(sprite.name == "Sprite" and sprite.position == Vector2(5, 6), "nodes: Sprite name and position restored")
	_expect(String(sprite.get_meta("tag", "")) == "red", "nodes: child metadata restored")
	_expect(label.text == "before", "nodes: Label text restored")
	_expect(scripted.energy == 10 and scripted.tag == "ok", "nodes: script vars on a node restored")
	root_node.free()


## Rule 2b: a Node reached from a var that is not inside the tree is captured as a
## detached root, and its own properties/children/vars are restored.
func _test_detached_node() -> void:
	var held := DetachedNode.new()
	held.name = "OffTree"
	held.counter = 5
	held.position = Vector2(1, 2)
	var child := Node2D.new()
	child.name = "OffChild"
	child.position = Vector2(3, 4)
	held.add_child(child)
	var holder_object := DetachedHolder.new()
	holder_object.held = held
	var holder := _holder(holder_object)
	var image = _capture([holder])
	_expect(int(image.get("_records").size()) >= 3, "detached: the detached subtree gets records")
	held.counter = 50
	held.position = Vector2(9, 9)
	child.name = "Changed"
	child.position = Vector2(8, 8)
	var stray := Node2D.new()
	held.add_child(stray)
	var report: Dictionary = image.restore(0)
	_expect(held.counter == 5, "detached: a detached node's script var is restored")
	_expect(held.position == Vector2(1, 2), "detached: a detached node's property is restored")
	_expect(child.name == "OffChild" and child.position == Vector2(3, 4),
		"detached: a detached child name and property are restored")
	_expect(held.get_child_count(false) == 1 and report.detached == 1,
		"detached: a stray child of a detached root is retired")
	stray.free()
	held.free()


## Rule 1 (signals) and 5f: a connection removed after capture comes back, one added after
## capture is gone, and a lambda connection survives as the same callable.
func _test_signals() -> void:
	var node := SignalNode.new()
	node.name = "Signals"
	root.add_child(node)
	var lambda := func(value): _lambda_hits += 1
	node.ping.connect(_on_ping)
	node.ping.connect(lambda)
	var image = _capture([node])
	node.ping.disconnect(_on_ping)
	node.ping.connect(_on_other)
	var report: Dictionary = image.restore(0)
	var callables := _signal_callables(node, "ping")
	_expect(_has_callable(callables, _on_ping), "signals: the removed captured connection is back")
	_expect(not _has_callable(callables, _on_other), "signals: a connection added after capture is gone")
	var found_lambda := false
	for callable in callables:
		if callable == lambda:
			found_lambda = true
	_expect(found_lambda, "signals: the lambda connection survives with the same callable")
	_expect(report.signals_changed >= 2, "signals: the report counts reconnected/disconnected signals")
	node.free()


## Rule 2e/6: an object record holds a strong reference, so a RefCounted dropped by the
## live object after capture is still restored with its captured vars.
func _test_dropped_refcounted() -> void:
	var dropper := Dropper.new()
	var peer := Peer.new()
	peer.value = 5
	dropper.peer = peer
	var holder := _holder(dropper)
	var image = _capture([holder])
	_expect(int(image.stats().objects) >= 2, "dropped: nested RefCounted objects get records")
	dropper.peer = null
	peer.value = 99
	peer = null
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "dropped: the dropped object was kept alive, not reported missing")
	_expect(dropper.peer != null and is_instance_valid(dropper.peer), "dropped: the object is restored on the live object")
	_expect(int(dropper.peer.value) == 5, "dropped: the restored object has its captured var")
	holder.free()


## Rule 9 and config static_vars: static vars are captured/restored; a positive frame stamp
## becomes relative to capture_frame and maps onto stamp_base, a non-positive one stays raw.
func _test_static_vars_and_frame_stamps() -> void:
	var object := StaticObject.new()
	StaticObject.static_counter = 3
	var frame := Engine.get_process_frames()
	object.tick = frame + 5
	object.zero_tick = 0
	var holder := _holder(object)
	var config := {"static_vars": {"": ["static_counter"]},
		"frame_stamps": {"": ["tick", "zero_tick"]}}
	var image = _capture([holder], config)
	_expect(image.capture_frame == Engine.get_process_frames(), "stamps: the image records the capture frame")
	StaticObject.static_counter = 99
	object.tick = 777
	object.zero_tick = 888
	var report: Dictionary = image.restore(1000)
	_expect(StaticObject.static_counter == 3, "statics: a static var is restored")
	_expect(object.tick == (frame + 5 - image.capture_frame) + 1000,
		"stamps: a positive stamp is stored relative and mapped onto stamp_base")
	_expect(object.zero_tick == 0, "stamps: a zero stamp is stored raw and stays zero")
	_expect(report.vars_set >= 3, "statics: restore reports static vars among the values it set")
	holder.free()


## Config keep_keys/by_reference: a listed dictionary entry and a by-reference var are the
## live objects at capture and after restore, while the rest of the value is a copy.
func _test_keep_keys_and_by_reference() -> void:
	var object := KeepObject.new()
	object.bomb = {"keep": {"n": 1}, "copy": {"n": 2}}
	object.direct = {"n": 3}
	var holder := _holder(object)
	var config := {"keep_keys": {"": {"bomb": ["keep"]}},
		"by_reference": {"": ["direct"]}}
	var image = _capture([holder], config)
	var record := _record_for(image, object)
	_expect(not record.is_empty(), "keep keys: the object has a record")
	var keep_ref: Dictionary = object.bomb["keep"]
	var copy_ref: Dictionary = object.bomb["copy"]
	var direct_ref: Dictionary = object.direct
	_expect(is_same(record.vars["bomb"].value["keep"], keep_ref),
		"keep keys: the kept entry is stored by reference")
	_expect(not is_same(record.vars["bomb"].value["copy"], copy_ref),
		"keep keys: a non-kept entry is stored as a copy")
	object.bomb["keep"]["n"] = 10
	object.bomb["copy"]["n"] = 20
	object.bomb["extra"] = 1
	object.direct["n"] = 30
	image.restore(0)
	_expect(is_same(object.bomb["keep"], keep_ref), "keep keys: the kept value is the live object after restore")
	_expect(int(object.bomb["keep"]["n"]) == 10, "keep keys: mutations through the kept live object are visible")
	_expect(not is_same(object.bomb["copy"], copy_ref), "keep keys: the non-kept sibling is a fresh copy")
	_expect(int(object.bomb["copy"]["n"]) == 2, "keep keys: the non-kept sibling has capture-time content")
	_expect(not object.bomb.has("extra"), "keep keys: the copied rest of the value excludes later live keys")
	_expect(is_same(object.direct, direct_ref), "by reference: the var is assigned back as is")
	_expect(int(object.direct["n"]) == 30, "by reference: later mutations are visible after restore")
	_expect(is_same(record.vars["direct"].value, direct_ref), "by reference: the stored value is the live object")
	holder.free()


## Config skip_vars/skip_props/root_skip_props: listed names are never restored, while
## their neighbours are; "Node" in skip_props applies to every node class.
func _test_skips() -> void:
	var object := SkipObject.new()
	var holder := _holder(object)
	var image = _capture([holder], {"skip_vars": {"": ["skipped_number"]}})
	object.skipped_number = 50
	object.restored_number = 60
	image.restore(0)
	_expect(object.skipped_number == 50, "skip vars: a listed var is untouched by restore")
	_expect(object.restored_number == 2, "skip vars: a var not listed is restored")
	holder.free()

	var root_node := Node2D.new()
	root_node.name = "SkipRoot"
	root_node.position = Vector2(1, 1)
	root_node.modulate = Color(0.5, 0.5, 0.5, 1.0)
	var child := Node2D.new()
	child.name = "SkipChild"
	child.position = Vector2(2, 2)
	child.modulate = Color(0.25, 0.25, 0.25, 1.0)
	child.visible = true
	root_node.add_child(child)
	root.add_child(root_node)
	var config := {"skip_props": {"Node2D": ["position"]},
		"root_skip_props": ["modulate", "position"]}
	image = _capture([root_node], config)
	root_node.position = Vector2(9, 9)
	root_node.modulate = Color.RED
	child.position = Vector2(8, 8)
	child.modulate = Color.BLUE
	child.visible = false
	image.restore(0)
	_expect(root_node.position == Vector2(9, 9), "skip props: root_skip_props leaves the root position alone")
	_expect(root_node.modulate == Color.RED, "skip props: root_skip_props leaves the root modulate alone")
	_expect(child.position == Vector2(8, 8), "skip props: a listed class property is left alone")
	_expect(child.modulate == Color(0.25, 0.25, 0.25, 1.0) and child.visible,
		"skip props: an unlisted property of the same node is restored")

	var other := Node2D.new()
	other.name = "AllNode"
	root.add_child(other)
	image = _capture([other], {"skip_props": {"Node": ["visible"]}})
	other.visible = false
	image.restore(0)
	_expect(other.visible, "skip props: the Node class entry applies to every node")
	root_node.free()
	other.free()


## Rule 2d: any other Resource (Texture2D here) is a reference only, not an object record.
func _test_resource_reference() -> void:
	var texture := ImageTexture.new()
	var holder := _holder(texture)
	var image = _capture([holder])
	_expect(int(image.stats().objects) == 0, "resource: an ordinary Resource gets no object record")
	_expect(_record_for(image, texture).is_empty(), "resource: the Resource is reference-only")
	holder.free()


## Rule 2c/5e: a ShaderMaterial reached from a node is an object record whose state is its
## shader parameters, and restore sets them again.
func _test_shader_material() -> void:
	var shader := Shader.new()
	shader.code = "shader_type canvas_item;\nuniform float strength : hint_range(0.0, 1.0) = 0.5;\n"
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("strength", 0.75)
	var sprite := Sprite2D.new()
	sprite.name = "MatSprite"
	sprite.material = material
	root.add_child(sprite)
	var image = _capture([sprite])
	_expect(int(image.stats().objects) >= 1, "shader: the material gets an object record")
	material.set_shader_parameter("strength", 0.1)
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "shader: restoring a material reports nothing missing")
	_expect(is_equal_approx(float(material.get_shader_parameter("strength")), 0.75),
		"shader: the captured parameter is restored")
	sprite.free()


## Rule 11/12: separate but equal trees digest equal and diff empty; one changed property
## changes the digest and names the path in diff.
func _test_digest_and_diff() -> void:
	var first := _digest_tree(Vector2(1, 2))
	var second := _digest_tree(Vector2(1, 2))
	var first_image = _capture([first])
	var second_image = _capture([second])
	_expect(first_image.digest() == second_image.digest(),
		"digest: equal trees of different instances have equal digests")
	_expect(StateImageLib.diff(first_image, second_image).is_empty(),
		"digest: equal trees produce an empty diff")
	var changed := _digest_tree(Vector2(1, 2))
	changed.get_node("Child").position = Vector2(99, 2)
	var changed_image = _capture([changed])
	_expect(first_image.digest() != changed_image.digest(), "digest: a changed property changes the digest")
	var lines: Array[String] = StateImageLib.diff(first_image, changed_image)
	var named := false
	for line in lines:
		if line.contains("Child") and line.contains("position"):
			named = true
	_expect(not lines.is_empty() and named, "diff: the changed child property is named in a readable line")
	first.get_parent().free()
	second.get_parent().free()
	changed.get_parent().free()


## Rule 5a/7: a freed captured node is reported in `missing` and the rest of the restore
## still runs.
func _test_freed_node() -> void:
	var root_node := Node2D.new()
	root_node.name = "FreedRoot"
	var gone := Node2D.new()
	gone.name = "Gone"
	gone.position = Vector2(4, 5)
	var stays := Node2D.new()
	stays.name = "Stays"
	stays.position = Vector2(6, 7)
	root_node.add_child(gone)
	root_node.add_child(stays)
	root.add_child(root_node)
	var image = _capture([root_node])
	gone.free()
	stays.position = Vector2(60, 70)
	var report: Dictionary = image.restore(0)
	_expect(not report.missing.is_empty(), "freed: a freed node is reported missing")
	var mentioned := false
	for line in report.missing:
		if String(line).contains("Gone"):
			mentioned = true
	_expect(mentioned, "freed: the missing line describes the freed node")
	_expect(stays.position == Vector2(6, 7), "freed: the rest of the tree is still restored")
	_expect(root_node.get_child_count(false) == 1, "freed: the surviving sibling stays in place")
	root_node.free()


## Rule 3 (cycles): an Array that contains itself is copied and restored without hanging,
## and restore rebuilds the cycle.
func _test_cycle() -> void:
	var object := CycleObject.new()
	object.cycle = []
	object.cycle.append(object.cycle)
	var holder := _holder(object)
	var image = _capture([holder])
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "cycle: capturing and restoring a self-containing Array does not fail")
	_expect(is_same(object.cycle, object.cycle[0]), "cycle: the restored Array contains itself")
	_expect(image.added_bytes() > 0 and image.digest() != 0,
		"cycle: added_bytes and digest handle the cycle without an error")
	object.cycle.clear()
	holder.free()


## Rule 5c/7: a set that Godot refuses (a read-only property) is reported as
## "<path>.<name> (read-only)" and the rest of the restore still runs.
func _test_read_only() -> void:
	var node := ReadOnlyNode.new()
	node.name = "ReadRoot"
	node.free_value = 1
	root.add_child(node)
	var image = _capture([node])
	node.free_value = 9
	var report: Dictionary = image.restore(0)
	_expect(not report.missing.is_empty(), "read-only: the refused set is reported")
	var mentioned := false
	for line in report.missing:
		if String(line).contains("locked") and String(line).contains("(read-only)"):
			mentioned = true
	_expect(mentioned, "read-only: the missing line names the property and says read-only")
	_expect(int(node.free_value) == 1, "read-only: a writable neighbour is still restored")
	_expect(report == image.last_restore and float(report.msec) >= 0.0,
		"read-only: the report is stored in last_restore and carries msec")
	node.free()


func _holder(object: Object) -> HolderNode:
	var holder := HolderNode.new()
	holder.name = "Holder"
	holder.object = object
	root.add_child(holder)
	_roots.append(holder)
	return holder


func _digest_tree(position: Vector2) -> Node2D:
	var root_node := Node2D.new()
	root_node.name = "DigestRoot"
	root_node.position = position
	var child := Sprite2D.new()
	child.name = "Child"
	child.position = position + Vector2(2, 3)
	var label := Label.new()
	label.name = "Text"
	label.text = "hello"
	root_node.add_child(child)
	root_node.add_child(label)
	var wrapper := Node.new()
	wrapper.name = "Wrap%d" % (_roots.size() + 100)
	wrapper.add_child(root_node)
	root.add_child(wrapper)
	_roots.append(wrapper)
	return root_node


func _capture(roots: Array[Node], config: Dictionary = {}, previous = null):
	return StateImageLib.capture(roots, config, previous)


## Test-only probe of the image's records: the public interface has no value accessor, and
## Rule 4's "same stored container" (and the aliasing checks) can only be asserted there.
func _record_for(image, object: Object) -> Dictionary:
	for record in image.get("_records"):
		if record.ref == object:
			return record
	return {}


func _signal_callables(node: Node, signal_name: String) -> Array:
	var callables := []
	for connection in node.get_signal_connection_list(signal_name):
		callables.append(connection.get("callable"))
	return callables


func _has_callable(callables: Array, wanted: Callable) -> bool:
	for callable in callables:
		if callable == wanted:
			return true
	return false


func _on_ping(_value) -> void:
	_method_hits += 1


func _on_other(_value) -> void:
	_method_hits += 1


func _expect(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		printerr("FAIL: " + label)
