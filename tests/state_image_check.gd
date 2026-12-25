extends SceneTree
## StateImage (tools/history/state_image.gd): an exact in-memory image of a node subtree
## plus every script object reachable from it, restored in place. The checks build their
## own synthetic nodes and objects (no game scene, no art) and cover the capture/restore
## rules one by one.
##
## Run:
##   godot --headless --path . --script res://tests/state_image_check.gd

const StateImageLib = preload("res://tools/history/state_image.gd")
const HistoryLib = preload("res://tools/playground/history.gd")

var _failures: int = 0
var _checks: int = 0
var _roots: Array[Node] = []
var _lambda_hits: int = 0
var _method_hits: int = 0
## Set at the end of the arbitrary-key check: a script error in capture aborts that test
## before its assertions, so the guard still reports a failure instead of a shorter PASS.
var _dict_keys_complete: bool = false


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


class KeyedNode extends Node:
	var mapping: Dictionary = {}


class CyclicReference extends RefCounted:
	var cycle: Dictionary = {}


## The deferred capture's graph: aliased containers, kept and by-reference entries, a cycle,
## a dropped RefCounted and a kept live reference.
## One node per freeze batch: several records share one frozen container, so the split
## worker must rebuild one copy for all of them.
class SplitNode extends Node2D:
	var shared_ref: Dictionary = {}
	var list: Array = []


class DeferredObject extends RefCounted:
	var left: Array = []
	var right: Array = []
	var shared: Dictionary = {}
	var kept: Dictionary = {}
	var direct: Dictionary = {}
	var cycle: Dictionary = {}
	var peer: Object = null
	var many_a: Array = []
	var many_b: Array = []


class TypedChip extends RefCounted:
	var value: int = 1


class TypedArrayNode extends Node2D:
	var nodes: Array[Node] = []
	var empty_nodes: Array[Node] = []
	var nullable_nodes: Array[Node] = []
	var chips: Array[TypedChip] = []
	var numbers: Array[int] = []
	var kept_nodes: Array[Node] = []
	var many_nodes: Array[Node] = []


class ReadOnlyNode extends Node:
	var locked: int:
		get:
			return 7
	var free_value: int = 1


class SkipChildrenNode extends Node2D:
	var marker: int = 5


class SkipChildrenChild extends Node2D:
	var note: int = 7


class CommonA extends RefCounted:
	var common: int = 1
	var own_a: int = 2


class CommonB extends RefCounted:
	var common: int = 3
	var own_b: int = 4


class RngHolder extends RefCounted:
	var rng: RandomNumberGenerator = null


class KeptBytes extends RefCounted:
	var direct: Array = []


class StampObject extends RefCounted:
	var tick: int = 0
	var zero_tick: int = 0


class CrossNode extends Node2D:
	var array_value: Array = []
	var dict_value: Dictionary = {}
	var object_value: Object = null


class CrossObject extends RefCounted:
	var mapping: Dictionary = {}


class AutoLinkRoot extends Node2D:
	var target: Node = null


class AutoOwnerNode extends Node2D:
	var peer: Peer = null


class CallableHolder extends Node2D:
	var watcher: Callable = Callable()


class CallablePool extends RefCounted:
	var commands: Dictionary = {}
	var numbers: Array = []

	func command(id: Variant) -> Variant:
		return id


class StaticView extends RefCounted:
	static var label: String = "alpha"
	static var counter: int = 1
	static var mapping: Dictionary = {"a": 1}


class BenchObject extends RefCounted:
	var v0: int = 0
	var v1: int = 0
	var v2: int = 0
	var v3: int = 0
	var v4: int = 0
	var v5: int = 0
	var v6: int = 0
	var v7: int = 0
	var v8: int = 0
	var v9: int = 0
	var v10: int = 0
	var v11: int = 0
	var v12: int = 0
	var v13: int = 0
	var v14: int = 0
	var v15: int = 0
	var v16: int = 0
	var v17: int = 0
	var v18: int = 0
	var v19: int = 0


class BenchScreen extends Node2D:
	var _records: Array = []
	var _by_path_rec: Dictionary = {}
	var _by_name: Dictionary = {}
	var _objects: Array = []


## The real screen's shape in miniature: one script var holds a big Array of small record
## Dictionaries, and only a few of them change between two keyframes.
class RecordBench extends Node2D:
	var rows: Array = []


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
	_test_metadata_containers()
	_test_detached_node()
	_test_signals()
	_test_bound_callables()
	_test_dropped_refcounted()
	_test_static_vars_and_frame_stamps()
	_test_static_view()
	_test_keep_keys_and_by_reference()
	_test_by_reference_cycle()
	_test_skips()
	_test_resource_reference()
	_test_runtime_resource_digests()
	_test_shader_material()
	_test_shader_material_untouched()
	_test_digest_and_diff()
	_test_freed_node()
	_test_cycle()
	_test_arbitrary_dictionary_keys()
	_expect(_dict_keys_complete, "dict keys: the arbitrary-key check runs to completion")
	_test_read_only()
	_test_node_ids()
	_test_skip_children_of()
	_test_skip_vars_star()
	_test_object_storage_props()
	_test_kept_is_opaque()
	_test_stamp_tokens()
	_test_cross_section_aliasing()
	_test_auto_name_digests()
	_test_auto_name_siblings()
	_test_detached_node_digests()
	_test_freed_object_tokens()
	_test_deferred_capture()
	_test_split_freeze()
	_test_typed_object_arrays_deferred()
	_test_history_incremental_prune()
	_test_reused_property_safety_net()
	_test_benchmark()
	_test_record_benchmark()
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


## Rule 1/9: metadata is a per-instance storage property whose value can be a big nested
## Dictionary (a screen's `_children`: layer path -> Array of node Dictionaries). Restoring
## it must hand back the captured Dictionary, fresh and with previous. One entry holds a
## detached Node the records point at: an unchanged Array of Objects still has to reach it.
func _test_metadata_containers() -> void:
	var node := Node2D.new()
	node.name = "MetaContainer"
	root.add_child(node)
	var marker := Node2D.new()
	marker.name = "Marker"
	marker.position = Vector2(3, 4)
	var mapping := {"flag": [marker]}
	for i in 80:
		mapping["/root1/__mainMc/GameMc/@0#%d/@0#1" % i] = [
			{"cell": [i % 10, i / 10], "class": "Art_%d" % (i % 3), "frame": i,
				"shown": true, &"path": "/clip/%d" % i},
			{"cell": [i % 10, (i + 1) / 10], "exist": false, "frame": i + 1},
		]
	node.set_meta("m", mapping)
	node.set_meta("n", 5)
	var captured: Dictionary = node.get_meta("m").duplicate(true)
	var image = _capture([node])

	# Mutate both in place, then restore the captured values.
	(node.get_meta("m") as Dictionary)["/root1/__mainMc/GameMc/@0#0/@0#1"][0]["frame"] = 999
	marker.position = Vector2(9, 9)
	node.set_meta("n", 9)
	node.set_meta("m", {})
	image.restore(0)
	_expect(node.get_meta("m") == captured, "metadata containers: the nested Dictionary is restored")
	_expect(int(node.get_meta("n")) == 5, "metadata containers: the sibling int is restored")
	_expect(marker.position == Vector2(3, 4), "metadata containers: the Node its Array holds is restored")

	# Capture the changed values with `previous`, then restore those instead.
	var next_values: Dictionary = captured.duplicate(true)
	next_values["/root1/__mainMc/GameMc/@0#0/@0#1"][0]["frame"] = 123
	marker.position = Vector2(5, 6)
	node.set_meta("m", next_values)
	node.set_meta("n", 7)
	var next = _capture([node], {}, image)
	marker.position = Vector2(9, 9)
	node.set_meta("m", {})
	node.set_meta("n", 0)
	next.restore(0)
	_expect(node.get_meta("m") == next_values,
		"metadata containers: with previous, the changed nested Dictionary is restored")
	_expect(int(node.get_meta("n")) == 7, "metadata containers: with previous, the sibling int is restored")
	_expect(marker.position == Vector2(5, 6),
		"metadata containers: with previous, the unchanged Array still reaches its Node")
	marker.free()
	node.free()


## Rule 1/5c: a Dictionary and an Array of bound Callables keep their own bound arguments.
## Godot's Callable equality compares only object and method, so the three binds of one
## method are equal to each other and a stored ref must compare the bound arguments too.
func _test_bound_callables() -> void:
	var pool := CallablePool.new()
	pool.commands = {"a": pool.command.bind("a"), "b": pool.command.bind("b"),
		"c": pool.command.bind("c")}
	pool.numbers = [pool.command.bind(1), pool.command.bind(2)]
	var holder := _holder(pool)
	var image = _capture([holder])
	pool.commands = {}
	pool.numbers = []
	image.restore(0)
	_expect(pool.commands["a"].get_bound_arguments() == ["a"],
		"bound callables: the first Dictionary entry keeps its own bound argument")
	_expect(pool.commands["b"].get_bound_arguments() == ["b"],
		"bound callables: the second Dictionary entry keeps its own bound argument")
	_expect(pool.commands["c"].get_bound_arguments() == ["c"],
		"bound callables: the third Dictionary entry keeps its own bound argument")
	_expect(pool.numbers[0].get_bound_arguments() == [1],
		"bound callables: the first Array entry keeps its own bound argument")
	_expect(pool.numbers[1].get_bound_arguments() == [2],
		"bound callables: the second Array entry keeps its own bound argument")

	# Capture new binds with `previous`: a ref of the same place must not stand in for them.
	pool.commands = {"a": pool.command.bind("x"), "b": pool.command.bind("y"),
		"c": pool.command.bind("z")}
	pool.numbers = [pool.command.bind(7), pool.command.bind(8)]
	var next = _capture([holder], {}, image)
	pool.commands = {}
	pool.numbers = []
	next.restore(0)
	_expect(pool.commands["a"].get_bound_arguments() == ["x"],
		"bound callables: with previous, the first Dictionary entry takes its new bound argument")
	_expect(pool.commands["b"].get_bound_arguments() == ["y"],
		"bound callables: with previous, the second Dictionary entry takes its new bound argument")
	_expect(pool.commands["c"].get_bound_arguments() == ["z"],
		"bound callables: with previous, the third Dictionary entry takes its new bound argument")
	_expect(pool.numbers[0].get_bound_arguments() == [7],
		"bound callables: with previous, the first Array entry takes its new bound argument")
	_expect(pool.numbers[1].get_bound_arguments() == [8],
		"bound callables: with previous, the second Array entry takes its new bound argument")
	holder.free()


## Rule 9/config static_vars: the digest/diff view reads a static var's own schema entry
## (script path, name, usage, stamp, by_ref), so a String, an int and a Dictionary token
## without a script error and a changed static shows in the diff.
func _test_static_view() -> void:
	StaticView.label = "alpha"
	StaticView.counter = 1
	StaticView.mapping = {"a": 1, "b": [2, 3]}
	var holder := _holder(StaticView.new())
	var config := {"static_vars": {"": ["label", "counter", "mapping"]}}
	var image = _capture([holder], config)
	var first_digest: int = image.digest()
	_expect(first_digest != 0, "statics view: a String/int/Dictionary static digests")
	StaticView.label = "beta"
	StaticView.counter = 2
	StaticView.mapping = {"a": 9}
	var changed = _capture([holder], config, image)
	_expect(changed.digest() != first_digest, "statics view: a changed static changes the digest")
	var lines: Array[String] = StateImageLib.diff(image, changed, 40)
	var counter_line := false
	for line in lines:
		if line.begins_with("static:") and line.contains("counter"):
			counter_line = true
	_expect(counter_line, "statics view: a changed static shows in the diff")
	var unchanged = _capture([holder], config, changed)
	_expect(StateImageLib.diff(changed, unchanged).is_empty(),
		"statics view: an unchanged static state diffs empty")
	holder.free()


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
	var unchanged = _capture([holder], {}, first)
	_expect(is_same(_section_blob_for(first, object, "vars"), _section_blob_for(unchanged, object, "vars")),
		"sharing: an unchanged section blob is the previous image's blob")
	object.change["key0"] = -1
	object.number = 2
	var second = _capture([holder], {}, first)
	var first_record := _record_for(first, object)
	var second_record := _record_for(second, object)
	var second_stats: Dictionary = second.stats()
	_expect(int(second_stats.shared) > 0, "sharing: the next image reports shared values")
	_expect(second.added_bytes() < first_bytes, "sharing: shared values do not add bytes")
	_expect(first_record.vars["big"].value == second_record.vars["big"].value,
		"sharing: the unchanged section decodes to the same content")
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


## Config by_reference: a cyclic value is opaque in restore too, so it is set directly
## instead of being walked. The walk of a large cyclic value is slow enough to notice.
func _test_by_reference_cycle() -> void:
	var object := CyclicReference.new()
	var cycle: Dictionary = {}
	var inner: Array = []
	cycle["array"] = inner
	inner.append(cycle)
	inner.resize(500000)
	object.cycle = cycle
	var holder := _holder(object)
	var image = _capture([holder], {"by_reference": {"": ["cycle"]}})
	var record := _record_for(image, object)
	_expect(record.vars["cycle"].by_ref, "by reference cycle: the var is stored by reference")
	object.cycle = {}
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "by reference cycle: restore reports nothing missing")
	_expect(is_same(object.cycle, cycle), "by reference cycle: the var is the captured instance after restore")
	_expect(is_same(object.cycle["array"][0], object.cycle),
		"by reference cycle: the cyclic structure is untouched")
	_expect(float(report.msec) < 100.0,
		"by reference cycle: restore does not walk the by-reference value")
	holder.free()


## Capture, diff and digest handle Dictionary keys of any type: the record path and the
## token text use str(), never String().
func _test_arbitrary_dictionary_keys() -> void:
	var node := KeyedNode.new()
	node.name = "Keyed"
	var peer := Peer.new()
	peer.value = 3
	node.mapping = {
		1: {"nested": 2},
		7: {"peer": peer},
		Vector2i(4, 5): {Vector2i(6, 7): "v"},
	}
	root.add_child(node)
	var image = _capture([node])
	var record := _record_for(image, node)
	_expect(not record.is_empty(), "dict keys: a node with arbitrary Dictionary keys captures")
	var stored: Dictionary = record.vars["mapping"].value
	_expect(int(stored[1]["nested"]) == 2, "dict keys: an int-keyed nested Dictionary is captured")
	_expect(str(stored[Vector2i(4, 5)][Vector2i(6, 7)]) == "v",
		"dict keys: a Vector2i-keyed nested Dictionary is captured")
	var peer_record := _record_for(image, peer)
	_expect(not peer_record.is_empty() and String(peer_record.path).contains("[7]"),
		"dict keys: a record path uses the key's str()")
	_expect(image.digest() != 0, "dict keys: digest works on arbitrary Dictionary keys")
	_expect(StateImageLib.diff(image, image).is_empty(),
		"dict keys: diff works on arbitrary Dictionary keys")
	node.free()
	_dict_keys_complete = true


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


## Digest rule 11: a runtime Resource without a resource_path is compared by content, so
## separately built textures and materials that show the same thing digest equal.
func _test_runtime_resource_digests() -> void:
	var image := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.25, 0.5, 0.75, 1.0))
	var first := _resource_tree(ImageTexture.create_from_image(image), null)
	var second := _resource_tree(ImageTexture.create_from_image(image), null)
	var first_image = _capture([first])
	var second_image = _capture([second])
	_expect(first_image.digest() == second_image.digest(),
		"runtime textures: equal images in new ImageTextures digest equal")
	_expect(StateImageLib.diff(first_image, second_image).is_empty(),
		"runtime textures: equal images produce an empty diff")
	var changed_image := image.duplicate()
	changed_image.set_pixel(0, 0, Color.RED)
	var third := _resource_tree(ImageTexture.create_from_image(changed_image), null)
	var third_image = _capture([third])
	_expect(first_image.digest() != third_image.digest(),
		"runtime textures: one changed pixel changes the digest")

	var material_a := CanvasItemMaterial.new()
	material_a.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	var material_b := CanvasItemMaterial.new()
	material_b.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	var material_tree_a := _resource_tree(null, material_a)
	var material_tree_b := _resource_tree(null, material_b)
	var material_image_a = _capture([material_tree_a])
	var material_image_b = _capture([material_tree_b])
	_expect(material_image_a.digest() == material_image_b.digest(),
		"runtime materials: equal CanvasItemMaterials digest equal")
	var material_c := CanvasItemMaterial.new()
	material_c.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	var material_tree_c := _resource_tree(null, material_c)
	var material_image_c = _capture([material_tree_c])
	_expect(material_image_a.digest() != material_image_c.digest(),
		"runtime materials: a different blend mode changes the digest")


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


## Taking or reading an image never changes the live material. Listing a ShaderMaterial's
## properties makes the engine drop a Color given to a plain vec4 uniform (the glow of the
## game's live text), so the playground's keyframe cleared the colour it was recording.
func _test_shader_material_untouched() -> void:
	var shader := Shader.new()
	shader.code = "shader_type canvas_item;\nuniform vec4 glow = vec4(1.0);\n"
	var red := Color(1, 0, 0, 1)
	for deferred in [false, true]:
		# The first material of a class met is the one whose list was read.
		StateImage._property_cache.erase("ShaderMaterial")
		var material := ShaderMaterial.new()
		material.shader = shader
		material.set_shader_parameter("glow", red)
		var sprite := Sprite2D.new()
		sprite.material = material
		root.add_child(sprite)
		var roots: Array[Node] = [sprite]
		var image = StateImage.begin_deferred(roots, {}) if deferred else _capture(roots)
		if deferred: image.finish()
		var kind := "deferred" if deferred else "direct"
		_expect(material.get_shader_parameter("glow") == red, "shader: a %s capture leaves the live colour" % kind)
		image._token_resource(material, null)
		_expect(material.get_shader_parameter("glow") == red, "shader: reading a material's token leaves it too (%s)" % kind)
		material.set_shader_parameter("glow", Color.BLUE)
		image.restore(0)
		_expect(material.get_shader_parameter("glow") == red, "shader: the %s capture restores the colour" % kind)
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


## Interface: node_ids() lists every node record's instance id, in record order, including
## detached roots and excluding object records.
func _test_node_ids() -> void:
	var root_node := Node2D.new()
	root_node.name = "IdsRoot"
	var left := Node2D.new()
	left.name = "Left"
	var right := Sprite2D.new()
	right.name = "Right"
	root_node.add_child(left)
	root_node.add_child(right)
	root.add_child(root_node)
	var holder_object := DetachedHolder.new()
	var detached := DetachedNode.new()
	detached.name = "Detached"
	detached.add_child(Node2D.new())
	holder_object.held = detached
	var holder := _holder(holder_object)
	var image = _capture([root_node, holder])
	var expected := PackedInt64Array()
	for record in image.get("_records"):
		if String(image._record_kind(record)) == "node":
			expected.append(int(image._record_id_of(record)))
	var ids: PackedInt64Array = image.node_ids()
	_expect(ids == expected, "node ids: every node record's id in record order")
	_expect(ids.has(detached.get_instance_id()), "node ids: detached roots are included")
	_expect(ids.size() == expected.size(), "node ids: no object record is included")
	root_node.free()
	holder.free()
	detached.free()


## Config skip_children_of: a listed script's node is captured (props, vars, signals) but
## its children are neither recorded nor restored, reordered or retired.
func _test_skip_children_of() -> void:
	var root_node := Node2D.new()
	root_node.name = "SkipChildrenRoot"
	var parent := SkipChildrenNode.new()
	parent.name = "Skipped"
	var first := SkipChildrenChild.new()
	first.name = "First"
	var second := Node2D.new()
	second.name = "Second"
	parent.add_child(first)
	parent.add_child(second)
	root_node.add_child(parent)
	root.add_child(root_node)
	var retired: Array[Node] = []
	var image = _capture([root_node], {"skip_children_of": [""],
		"retire": func(node): retired.append(node)})
	var ids: PackedInt64Array = image.node_ids()
	_expect(not ids.has(first.get_instance_id()) and not ids.has(second.get_instance_id()),
		"skip children: descendants of a listed script are not recorded")
	_expect(_record_for(image, first).is_empty(), "skip children: a skipped child has no record")
	var parent_record := _record_for(image, parent)
	_expect(not parent_record.is_empty() and parent_record.vars.has("marker"),
		"skip children: the listed node itself is captured")
	parent.remove_child(first)
	parent.add_child(Node2D.new())
	var intruder: Node = parent.get_child(1)
	intruder.name = "Intruder"
	parent.move_child(second, 1)
	parent.marker = 99
	var report: Dictionary = image.restore(0)
	_expect(parent.marker == 5, "skip children: the listed node's own vars are restored")
	_expect(first.get_parent() == null, "skip children: a removed child is not put back")
	_expect(intruder.get_parent() == parent, "skip children: a live child is not retired")
	_expect(second.get_index(false) == 1, "skip children: live children are not reordered")
	_expect(retired.is_empty() and int(report.detached) == 0,
		"skip children: restore never retires a skipped child")
	root_node.free()
	first.free()


## Config skip_vars "*": names listed under "*" are skipped for every script, in addition
## to each script's own list.
func _test_skip_vars_star() -> void:
	var first := CommonA.new()
	var second := CommonB.new()
	var holder_a := _holder(first)
	var holder_b := _holder(second)
	var image = _capture([holder_a, holder_b], {"skip_vars": {"*": ["common"]}})
	first.common = 50
	first.own_a = 60
	second.common = 70
	second.own_b = 80
	image.restore(0)
	_expect(first.common == 50 and second.common == 70,
		"skip vars: * skips the name on every script")
	_expect(first.own_a == 2 and second.own_b == 4,
		"skip vars: * leaves every other var restorable")


## Rule 1: an object without a script captures and restores its storage properties; a
## RandomNumberGenerator resumes its exact sequence.
func _test_object_storage_props() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 987654321
	var holder_object := RngHolder.new()
	holder_object.rng = rng
	var holder := _holder(holder_object)
	var image = _capture([holder])
	var record := _record_for(image, rng)
	_expect(record.vars.has("seed") == false and record.props.has("seed") and record.props.has("state"),
		"object storage: a built-in object's storage properties are captured")
	var first := rng.randi()
	var second := rng.randi()
	rng.seed = 1
	rng.state = 12345
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "object storage: restoring a built-in object reports nothing missing")
	_expect(rng.randi() == first and rng.randi() == second,
		"object storage: the generator resumes its exact sequence after restore")


## Rule 1: data stored by reference is opaque; it counts as one reference and digest
## tokens it with one native hash instead of walking it.
func _test_kept_is_opaque() -> void:
	var object := KeptBytes.new()
	for i in 5000:
		object.direct.append(i)
	var holder := _holder(object)
	var image = _capture([holder], {"by_reference": {"": ["direct"]}})
	var record := _record_for(image, object)
	_expect(int(record.vars["direct"].bytes) == 8,
		"kept: a by-reference value counts 8 bytes, never its contents")
	var view: Dictionary = image._build_view()
	var token := ""
	for key in view.records:
		var fields: Dictionary = view.records[key].fields
		if fields.has("var:direct"):
			token = String(fields["var:direct"])
	_expect(token.begins_with("kept:"), "kept: digest tokens a by-reference value as kept:<hash>")


## Rule 10: a relative frame stamp tokens as "stamp:past"; a raw one keeps its value.
func _test_stamp_tokens() -> void:
	var object := StampObject.new()
	object.tick = Engine.get_process_frames() + 5
	object.zero_tick = 0
	var holder := _holder(object)
	var image = _capture([holder], {"frame_stamps": {"": ["tick", "zero_tick"]}})
	var fields: Dictionary = _fields_for(image, object)
	_expect(String(fields.get("var:tick", "")) == "stamp:past",
		"stamps: a relative frame stamp tokens as stamp:past")
	_expect(String(fields.get("var:zero_tick", "")) == "0",
		"stamps: a raw frame stamp tokens by its value")


## Behaviour 8: containers reached from more than one record/section are pooled once, so
## restore hands the same instance to every place that references it, for a fresh image and
## for an image captured with `previous`.
func _test_cross_section_aliasing() -> void:
	var shared_array: Array = [1, 2, 3]
	var shared_dict: Dictionary = {"n": 4, "nested": [5]}
	var object := CrossObject.new()
	object.mapping = shared_dict
	var first := CrossNode.new()
	first.name = "CrossFirst"
	first.array_value = shared_array
	first.dict_value = shared_dict
	var second := CrossNode.new()
	second.name = "CrossSecond"
	second.array_value = shared_array
	var third := CrossNode.new()
	third.name = "CrossThird"
	third.object_value = object
	root.add_child(first)
	root.add_child(second)
	root.add_child(third)

	var image = _capture([first, second, third])
	shared_array.append(99)
	shared_dict["n"] = 99
	shared_dict["nested"].append(99)
	object.mapping["later"] = true
	var report: Dictionary = image.restore(0)
	_expect(report.missing.is_empty(), "cross section: restore reports nothing missing")
	_expect(is_same(first.array_value, second.array_value),
		"cross section: one Array reached from two records is one instance after restore")
	_expect(is_same(first.dict_value, object.mapping),
		"cross section: one Dictionary reached from a node and an object is one instance after restore")
	_expect(first.array_value == [1, 2, 3],
		"cross section: the shared Array has its captured content")
	_expect(first.dict_value == {"n": 4, "nested": [5]},
		"cross section: the shared Dictionary has its captured content")

	# The same graph captured with `previous`: unchanged sections are shared blobs, and the
	# pool still hands one instance to every place that references it.
	var next = _capture([first, second, third], {}, image)
	first.array_value.append(7)
	object.mapping["n"] = 7
	report = next.restore(0)
	_expect(report.missing.is_empty(), "cross section: restore with previous reports nothing missing")
	_expect(is_same(first.array_value, second.array_value),
		"cross section: with previous, one Array reached from two records is one instance")
	_expect(is_same(first.dict_value, object.mapping),
		"cross section: with previous, one Dictionary reached from a node and an object is one instance")
	_expect(first.array_value == [1, 2, 3] and first.dict_value == {"n": 4, "nested": [5]},
		"cross section: with previous, restored contents equal the captured ones")
	first.free()
	second.free()
	third.free()


## Rule 11: Godot's process-wide auto-name counter is not state. Two trees built in one
## run get different `@Class@n` names; the digest view drops n from record paths, names
## and node tokens, including an object path derived from an auto-named node.
func _test_auto_name_digests() -> void:
	var first := _auto_tree()
	var second := _auto_tree()
	var first_image = _capture([first])
	var second_image = _capture([second])
	_expect(first_image.digest() == second_image.digest(),
		"auto names: separately built trees with auto-named nodes digest equal")
	_expect(StateImageLib.diff(first_image, second_image).is_empty(),
		"auto names: separately built trees with auto-named nodes diff empty")


## Rule 11 and the view's duplicate rule: two auto-named siblings of one class share a key
## after the number is dropped, so `#2` keeps them in record order and their positions
## still tell the two trees apart (and agree when the order is the same).
func _test_auto_name_siblings() -> void:
	var equal_first := _auto_pair_tree(Vector2(1, 2), Vector2(3, 4))
	var equal_second := _auto_pair_tree(Vector2(1, 2), Vector2(3, 4))
	var swapped := _auto_pair_tree(Vector2(3, 4), Vector2(1, 2))
	var first_image = _capture([equal_first])
	var second_image = _capture([equal_second])
	var swapped_image = _capture([swapped])
	_expect(first_image.digest() == second_image.digest(),
		"auto names: auto-named siblings in the same order digest equal")
	_expect(first_image.digest() != swapped_image.digest(),
		"auto names: swapping two auto-named siblings' positions changes the digest")
	_expect(not StateImageLib.diff(first_image, swapped_image).is_empty(),
		"auto names: swapping two auto-named siblings' positions shows in diff")


## Rule 11: a detached node that capture does not walk (it is reached only through a
## Callable var) tokens by class and name, never by its instance id, so two runs agree.
func _test_detached_node_digests() -> void:
	var first := _callable_tree()
	var second := _callable_tree()
	var first_image = _capture([first])
	var second_image = _capture([second])
	_expect(first_image.digest() == second_image.digest(),
		"detached: a var referencing a detached Node2D X digests equal in separate trees")
	_expect(StateImageLib.diff(first_image, second_image).is_empty(),
		"detached: a var referencing a detached Node2D X diffs empty in separate trees")


## Rule 11/7: a node freed after capture must not make digest()/diff() error; the var
## that referenced it tokens as `freed` instead of rejecting the call's typed argument.
func _test_freed_object_tokens() -> void:
	var holder := HolderNode.new()
	holder.name = "FreeHolder"
	var doomed := Node2D.new()
	doomed.name = "Doomed"
	holder.object = doomed
	root.add_child(holder)
	_roots.append(holder)
	var image = _capture([holder])
	doomed.free()
	var fields: Dictionary = _fields_for(image, holder)
	_expect(String(fields.get("var:object", "")) == "freed",
		"freed: a var referencing a freed node tokens as freed")
	_expect(image.digest() != 0, "freed: digest works after a referenced node was freed")
	_expect(StateImageLib.diff(image, image).is_empty(),
		"freed: diff works after a referenced node was freed")


## Behaviour 6/7: a synthetic screen shaped like the real app (650 nodes, one script node
## holding 600 records aliased through three vars, ten RefCounted objects) has to capture,
## restore and digest inside the playground's budget, and its real memory has to stay small.
func _test_benchmark() -> void:
	var root_node := Node2D.new()
	root_node.name = "BenchRoot"
	var screen := BenchScreen.new()
	screen.name = "BenchScreen"
	root_node.add_child(screen)
	root.add_child(root_node)
	_roots.append(root_node)
	var sprites: Array[Sprite2D] = []
	var nodes: Array[Node] = []
	for i in 650:
		var node: Node = null
		var pick := i % 20
		if pick < 15:
			var sprite := Sprite2D.new()
			sprite.name = "S%d" % i
			sprites.append(sprite)
			node = sprite
		elif pick < 18:
			var plain := Node2D.new()
			plain.name = "N%d" % i
			node = plain
		else:
			var label := Label.new()
			label.name = "L%d" % i
			label.text = "label%d" % i
			node = label
		if i % 2 == 0:
			node.set_meta("swf_path", "/swf/node%d" % i)
		root_node.add_child(node)
		nodes.append(node)
	var records: Array = []
	var by_path: Dictionary = {}
	var by_name: Dictionary = {}
	for i in 600:
		var track: Array = []
		for j in 120:
			track.append([float(i), float(j), 0.0, 1.0, 2.0, 3.0, 4.0, 5.0])
		var entry := {}
		for k in 30:
			entry["k%d" % k] = k + i
		var art: Array = []
		for a in 4:
			art.append({"frame": a, "x": float(a), "y": float(i % 7)})
		var record := {
			"id": i, "name": "rec%d" % i, "path": "/rec/%d" % i,
			"visible": true, "depth": i % 10, "x": float(i), "y": float(i * 2),
			"w": 10.0, "h": 20.0, "tag": "tag%d" % i, "kind": 1, "parent": -1,
			"entry": entry,
			"static": Transform2D(Vector2(1, 0), Vector2(0, 1), Vector2(i, i)),
			"track": track,
			"track_index": PackedInt32Array(range(120)),
			"art": art,
			"node": sprites[i % sprites.size()],
		}
		records.append(record)
		by_path["/rec/%d" % i] = record
		by_name["name%d" % i] = record
	screen._records = records
	screen._by_path_rec = by_path
	screen._by_name = by_name
	var objects: Array = []
	for i in 10:
		var object := BenchObject.new()
		for k in 20:
			object.set("v%d" % k, i * 100 + k)
		screen._objects.append(object)
		objects.append(object)
	var keep := ["entry", "static", "track", "track_index", "art"]
	var config := {"keep_keys": {"": {"_records": keep, "_by_path_rec": keep, "_by_name": keep}}}

	# Real memory of the images themselves: Performance.MEMORY_STATIC before/after each
	# capture, with every measured image kept alive until all numbers are printed.
	var mem_before := Performance.get_monitor(Performance.MEMORY_STATIC)
	var started := Time.get_ticks_usec()
	var fresh = StateImageLib.capture([root_node], config)
	var capture_fresh := (Time.get_ticks_usec() - started) / 1000.0
	var real_fresh_kb := (Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1024.0

	nodes[0].position += Vector2(3, 4)
	mem_before = Performance.get_monitor(Performance.MEMORY_STATIC)
	started = Time.get_ticks_usec()
	var with_previous = StateImageLib.capture([root_node], config, fresh)
	var capture_previous_one := (Time.get_ticks_usec() - started) / 1000.0
	var real_previous_one_kb := (Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1024.0

	started = Time.get_ticks_usec()
	with_previous.restore(0)
	var restore_ms := (Time.get_ticks_usec() - started) / 1000.0

	# Put the live screen back to the state `fresh` captured, then move 100 nodes and one
	# var on each of the ten script objects.
	fresh.restore(0)
	for i in 100:
		nodes[i].position += Vector2(1, 1)
	for i in objects.size():
		objects[i].set("v0", int(objects[i].get("v0")) + 1)
	mem_before = Performance.get_monitor(Performance.MEMORY_STATIC)
	started = Time.get_ticks_usec()
	var moved = StateImageLib.capture([root_node], config, fresh)
	var capture_previous_moved := (Time.get_ticks_usec() - started) / 1000.0
	var real_previous_moved_kb := (Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1024.0

	started = Time.get_ticks_usec()
	var digest: int = moved.digest()
	var digest_ms := (Time.get_ticks_usec() - started) / 1000.0

	var added_fresh_kb := fresh.added_bytes() / 1024.0
	var added_previous_one_kb := with_previous.added_bytes() / 1024.0
	var added_moved_kb := moved.added_bytes() / 1024.0
	print("BENCH: capture %.1f ms fresh, %.1f ms with previous (one record changed), %.1f ms with previous (100 nodes moved); restore %.1f ms; digest %.1f ms; real %.1f KB fresh, %.1f KB with previous (one record), %.1f KB with previous (100 nodes); added %.1f KB fresh, %.1f KB with previous (one record)"
		% [capture_fresh, capture_previous_one, capture_previous_moved, restore_ms, digest_ms,
			real_fresh_kb, real_previous_one_kb, real_previous_moved_kb,
			added_fresh_kb, added_previous_one_kb])

	screen._by_path_rec["/rec/0"]["tag"] = "aliased"
	_expect(String(screen._records[0]["tag"]) == "aliased",
		"bench: records stay aliased across _records and _by_path_rec after restore")
	_expect(real_fresh_kb <= 3000.0, "bench: fresh image real memory under 3000 KB")
	_expect(real_previous_one_kb <= 64.0, "bench: image with previous (one record) real memory under 64 KB")
	_expect(real_previous_moved_kb <= 160.0, "bench: image with previous (100 nodes moved) real memory under 160 KB")
	_expect(capture_fresh <= 200.0, "bench: fresh capture under 200 ms")
	_expect(capture_previous_one <= 80.0, "bench: capture with previous (one record) under 80 ms")
	_expect(capture_previous_moved <= 80.0, "bench: capture with previous (100 nodes moved) under 80 ms")
	_expect(restore_ms <= 200.0, "bench: restore under 200 ms")
	_expect(digest_ms <= 200.0, "bench: digest under 200 ms")
	_expect(added_fresh_kb >= 0.5 * real_fresh_kb and added_fresh_kb <= 2.0 * real_fresh_kb,
		"bench: fresh added_bytes is within a factor of 2 of real memory")
	_expect(added_moved_kb >= 0.5 * real_previous_moved_kb and added_moved_kb <= 2.0 * real_previous_moved_kb,
		"bench: 100-nodes-moved added_bytes is within a factor of 2 of real memory")
	_expect(digest != 0, "bench: digest handles the synthetic screen")


## The real case: one script var holds an Array of 800 small record Dictionaries (12 fields
## each: ints, Strings, Vector2s, Transform2Ds) and 10 elements change between captures.
## The keyframe must store the ten changed rows, not the whole Array, so real memory with a
## previous image stays small and the capture stays quick.
func _test_record_benchmark() -> void:
	var root_node := Node2D.new()
	root_node.name = "RecordBenchRoot"
	var bench := RecordBench.new()
	bench.name = "RecordBench"
	root_node.add_child(bench)
	root.add_child(root_node)
	_roots.append(root_node)
	var rows: Array = []
	for i in 800:
		rows.append({
			"id": i,
			"name": "row%d" % i,
			"pos": Vector2(float(i), float(i) * 2.0),
			"vel": Vector2(float(i % 7), float(i % 11)),
			"xf": Transform2D(Vector2(1, 0), Vector2(0, 1), Vector2(float(i), float(i % 5))),
			"tag": "tag%d" % (i % 17),
			"layer": i % 5,
			"frame": i % 120,
			"alpha": 1.0,
			"scale": Vector2(1.0 + float(i % 3), 1.0),
			"matrix": Transform2D(Vector2(1, 0), Vector2(0, 1), Vector2(float(i % 13), 0.0)),
			"label": "label%d" % i,
		})
	bench.rows = rows

	var mem_before := Performance.get_monitor(Performance.MEMORY_STATIC)
	var started := Time.get_ticks_usec()
	var fresh = StateImageLib.capture([root_node], {})
	var capture_fresh := (Time.get_ticks_usec() - started) / 1000.0
	var real_fresh_kb := (Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1024.0

	# Ten of the 800 rows change in place, as actor and timeline records do every frame.
	for k in 10:
		var row: Dictionary = rows[k * 73]
		row["pos"] = (row["pos"] as Vector2) + Vector2(1, 2)
		row["frame"] = (int(row["frame"]) + 1) % 120
		row["matrix"] = Transform2D(Vector2(1, 0), Vector2(0, 1), Vector2(float(k), 3.0))
	mem_before = Performance.get_monitor(Performance.MEMORY_STATIC)
	started = Time.get_ticks_usec()
	var with_previous = StateImageLib.capture([root_node], {}, fresh)
	var capture_previous := (Time.get_ticks_usec() - started) / 1000.0
	var real_previous_kb := (Performance.get_monitor(Performance.MEMORY_STATIC) - mem_before) / 1024.0

	print("BENCH-ROWS: capture %.1f ms fresh, %.1f ms with previous (10 of 800 rows changed); real %.1f KB fresh, %.1f KB with previous"
		% [capture_fresh, capture_previous, real_fresh_kb, real_previous_kb])
	_expect(real_previous_kb <= 64.0,
		"record bench: 800-row Array with 10 changed rows real memory under 64 KB")
	_expect(capture_previous <= 40.0,
		"record bench: 800-row Array with 10 changed rows capture under 40 ms")
	# The ten changed rows come back with the image, not the live ten.
	rows[0]["pos"] = Vector2(-1, -1)
	with_previous.restore(0)
	_expect((bench.rows[0]["pos"] as Vector2) != Vector2(-1, -1),
		"record bench: the changed rows restore from the keyframe")


## The deferred capture (tools/history/state_image.gd `begin_deferred`): the synchronous
## snapshot freezes the frame's containers, the section assembly finishes later, and a
## restore/digest/diff of the finished image equals an immediate capture even after the live
## containers were mutated in between. Kept and by-reference data stays the live instance.
func _test_deferred_capture() -> void:
	var object := DeferredObject.new()
	var shared := {"n": 1}
	var keep_ref := {"n": 2}
	var direct_ref := {"n": 4}
	object.left = [shared]
	object.right = [shared]
	object.shared = shared
	object.kept = {"keep": keep_ref, "copy": {"n": 3}}
	object.direct = direct_ref
	object.cycle = {}
	object.cycle["self"] = object.cycle
	var peer := Peer.new()
	peer.value = 7
	object.peer = peer
	# Large containers (> _FREEZE_SMALL of weight) take the native-copy path: a container
	# nested inside two of them must still come back as one, or a write through one copy
	# would not reach the other (the board's child list and a robot's item, for one).
	var nested_shared := {"n": 5}
	for i in 80:
		object.many_a.append({"i": i, "shared": nested_shared})
		object.many_b.append({"i": i, "shared": nested_shared})
	var holder := _holder(object)
	var config := {"keep_keys": {"": {"kept": ["keep"]}}, "by_reference": {"": ["direct"]}}
	var immediate = _capture([holder], config)
	var deferred = StateImageLib.begin_deferred([holder], config)
	_expect(not deferred.is_finished(), "deferred: the capture is not assembled yet")
	# The game keeps running after the snapshot: the frozen image must keep this state.
	shared["n"] = 99
	keep_ref["n"] = 20
	direct_ref["n"] = 40
	peer.value = 70
	deferred.advance(0)
	deferred.finish()
	_expect(deferred.is_finished(), "deferred: the deferred work finishes")
	_expect(immediate.digest() == deferred.digest(),
		"deferred: its digest equals an immediate capture of the same frame")
	_expect(StateImageLib.diff(immediate, deferred).is_empty(),
		"deferred: its diff against the immediate capture is empty")
	# Restoring the deferred image gives the captured state, with aliasing and the cycle.
	immediate.restore(0)
	var immediate_digest: int = _capture([holder], config).digest()
	deferred.restore(0)
	_expect(_capture([holder], config).digest() == immediate_digest,
		"deferred: a restore equals the immediate capture's restore")
	_expect(int(object.left[0]["n"]) == 1, "deferred: restore uses the capture-time container")
	_expect(is_same(object.left[0], object.right[0]) and is_same(object.left[0], object.shared),
		"deferred: restore rebuilds container aliasing")
	_expect(is_same(object.cycle["self"], object.cycle), "deferred: restore rebuilds a cycle")
	_expect(is_same(object.many_a[0]["shared"], object.many_b[0]["shared"]),
		"deferred: a container shared inside two large ones stays one")
	_expect(is_same(object.kept["keep"], keep_ref) and int(keep_ref["n"]) == 20,
		"deferred: kept entries stay the live opaque value")
	_expect(is_same(object.direct, direct_ref) and int(direct_ref["n"]) == 40,
		"deferred: by-reference values stay the live opaque value")
	_expect(peer.value == 7 and object.peer == peer,
		"deferred: a dropped object's state is restored from the frame")
	holder.free()


## The split freeze worker: many records' batches share one container, so the registry must
## rebuild one frozen copy across threads, not one per batch. Restoring proves the alias.
func _test_split_freeze() -> void:
	var root_node := Node2D.new()
	root_node.name = "SplitRoot"
	root.add_child(root_node)
	_roots.append(root_node)
	var shared := {"n": 7}
	var nodes: Array = []
	for i in 48:
		var node := SplitNode.new()
		node.name = "Split%d" % i
		node.shared_ref = shared
		node.list = [shared]
		root_node.add_child(node)
		nodes.append(node)
	var config := {}
	var immediate = StateImageLib.capture([root_node], config)
	var deferred = StateImageLib.begin_deferred([root_node], config)
	deferred.finish()
	_expect(immediate.digest() == deferred.digest(),
		"split freeze: its digest equals an immediate capture")
	deferred.restore(0)
	var first = nodes[0].shared_ref
	_expect(not is_same(first, shared), "split freeze: restore makes a fresh container")
	for node in nodes:
		if not is_same(node.shared_ref, first) or not is_same(node.list[0], first):
			_expect(false, "split freeze: every record shares the one frozen container")
			return
	_expect(true, "split freeze: every record shares the one frozen container")
	root_node.free()


## C6-HR1: the background freeze path (`begin_deferred` drives `_freeze_run_jobs` /
## `_freeze_run_batch` and the native copy path) freezes typed Object arrays without
## pushing encoded ref Dictionaries into an Object-typed container, and restore rebuilds
## the exact element type and the same object references in order.
func _test_typed_object_arrays_deferred() -> void:
	var root_node := Node2D.new()
	root_node.name = "TypedArraysRoot"
	root.add_child(root_node)
	_roots.append(root_node)
	var first := Node2D.new()
	first.name = "TypedChildA"
	var second := Node2D.new()
	second.name = "TypedChildB"
	root_node.add_child(first)
	root_node.add_child(second)
	var doomed := Node2D.new()
	doomed.name = "TypedDoomed"
	root_node.add_child(doomed)
	var nullable: Array[Node] = [doomed, null]
	var chip_a := TypedChip.new()
	chip_a.value = 11
	var chip_b := TypedChip.new()
	chip_b.value = 22
	var holder := TypedArrayNode.new()
	holder.name = "TypedArrays"
	holder.nodes = [first, second]
	holder.empty_nodes = []
	holder.nullable_nodes = nullable
	holder.chips = [chip_a, chip_b]
	holder.numbers = [3, 5, 8]
	holder.kept_nodes = [second, first]
	var expected_chip_class := holder.chips.get_typed_class_name()
	var expected_chip_script = holder.chips.get_typed_script()
	doomed.free()
	# More than _FREEZE_SMALL of weight: this typed Object array takes _freeze_native.
	for i in 80:
		holder.many_nodes.append(first if i % 2 == 0 else second)
	root_node.add_child(holder)
	var config := {"keep_keys": {"": {"kept_nodes": ["unused"]}}}
	var deferred = StateImageLib.begin_deferred([root_node], config)
	deferred.finish()
	# The game keeps running after the snapshot: clear/mutate every live array before restore.
	holder.nodes.clear()
	holder.empty_nodes.append(first)
	holder.nullable_nodes.clear()
	holder.chips.clear()
	holder.numbers.clear()
	holder.kept_nodes.clear()
	holder.many_nodes.clear()
	deferred.restore(0)
	_expect(holder.nodes.is_typed() and holder.nodes.get_typed_builtin() == TYPE_OBJECT
		and holder.nodes.get_typed_class_name() == "Node"
		and holder.nodes.get_typed_script() == null,
		"typed object arrays: Array[Node] restores with the exact type")
	_expect(holder.nodes.size() == 2 and is_same(holder.nodes[0], first)
		and is_same(holder.nodes[1], second),
		"typed object arrays: Array[Node] restores the same child nodes in order")
	_expect(holder.empty_nodes.is_typed()
		and holder.empty_nodes.get_typed_builtin() == TYPE_OBJECT
		and holder.empty_nodes.get_typed_class_name() == "Node"
		and holder.empty_nodes.is_empty(),
		"typed object arrays: an empty Array[Node] restores empty with its type")
	_expect(holder.nullable_nodes.is_typed()
		and holder.nullable_nodes.get_typed_builtin() == TYPE_OBJECT
		and holder.nullable_nodes.get_typed_class_name() == "Node"
		and holder.nullable_nodes.size() == 2
		and holder.nullable_nodes[0] == null and holder.nullable_nodes[1] == null,
		"typed object arrays: a freed or null element restores as null")
	_expect(holder.chips.is_typed() and holder.chips.get_typed_builtin() == TYPE_OBJECT
		and holder.chips.get_typed_class_name() == expected_chip_class
		and holder.chips.get_typed_script() == expected_chip_script
		and holder.chips.size() == 2 and is_same(holder.chips[0], chip_a)
		and is_same(holder.chips[1], chip_b),
		"typed object arrays: script-typed Array keeps its exact type and objects")
	_expect(holder.numbers.is_typed() and holder.numbers.get_typed_builtin() == TYPE_INT
		and holder.numbers == [3, 5, 8],
		"typed object arrays: Array[int] keeps its type and values")
	_expect(holder.kept_nodes.is_typed()
		and holder.kept_nodes.get_typed_builtin() == TYPE_OBJECT
		and holder.kept_nodes.get_typed_class_name() == "Node"
		and holder.kept_nodes.size() == 2 and is_same(holder.kept_nodes[0], second)
		and is_same(holder.kept_nodes[1], first),
		"typed object arrays: a keep_keys Array[Node] restores its type and elements")
	_expect(holder.many_nodes.is_typed()
		and holder.many_nodes.get_typed_builtin() == TYPE_OBJECT
		and holder.many_nodes.get_typed_class_name() == "Node"
		and holder.many_nodes.size() == 80 and is_same(holder.many_nodes[0], first)
		and is_same(holder.many_nodes[79], second),
		"typed object arrays: a large Array[Node] restores its type and elements")
	root_node.free()


## HC5 property reuse: a skipped property read once and reused by the next keyframe is
## caught by the rotating re-read when a test changes it, the property becomes always-read,
## and both the reused image and the image captured after the finding still restore exactly.
func _test_reused_property_safety_net() -> void:
	var node := Node2D.new()
	node.name = "ReuseSafetyNet"
	root.add_child(node)
	_roots.append(node)
	var config := {"reuse_props": true}
	StateImageLib.prewarm([node], config)
	# The first keyframe reads every property; the second reuses the ones in the set.
	var first = StateImageLib.begin_deferred([node], config)
	first.finish()
	var second = StateImageLib.begin_deferred([node], config)
	second.finish()
	_expect(second.reused_keys().has("Node2D"),
		"reuse: a keyframe reuses cached Node2D properties")
	# `editor_description` is in the generated set (never written, never changed on the round).
	node.editor_description = "changed after the keyframe"
	var found: Array = StateImageLib.verify_reused(1 << 20)
	_expect(found.size() == 1, "reuse: the safety net catches a changed skipped property (%d)" % found.size())
	var always: Dictionary = StateImageLib.reuse_always()
	_expect((always.get("Node2D", {}) as Dictionary).has("editor_description"),
		"reuse: the changed property is always-read for the rest of the session")
	# The image captured after the finding reads the live value; both restores are exact.
	var third = StateImageLib.begin_deferred([node], config)
	third.finish()
	second.restore(0)
	_expect(node.editor_description == "", "reuse: the reused keyframe still restores its value")
	third.restore(0)
	_expect(node.editor_description == "changed after the keyframe",
		"reuse: the keyframe after the finding restores the changed value")
	_expect(StateImageLib.reuse_report().size() == 1, "reuse: the safety net reports the change")
	# Leave the static cache off for the checks after this one.
	StateImageLib.prewarm([root], {})


## Incremental prune (History): a kept node stays while any keyframe holds it and is freed
## once the branch that held it is dropped.
func _test_history_incremental_prune() -> void:
	var root_node := Node2D.new()
	root_node.name = "PruneRoot"
	root.add_child(root_node)
	var held := Node2D.new()
	held.name = "Held"
	root_node.add_child(held)
	var history = HistoryLib.new()
	history.reset(root_node)
	history.capture(0, {})
	root_node.remove_child(held)
	history.kept[held.get_instance_id()] = held
	history.capture(35, {})
	_expect(is_instance_valid(held), "prune: a kept node one keyframe holds is kept")
	history.drop_from(0)
	history.capture(70, {})
	_expect(not is_instance_valid(held), "prune: a kept node no keyframe holds is freed")
	history.clear()
	root_node.free()


func _fields_for(image, object: Object) -> Dictionary:
	var view: Dictionary = image._build_view()
	var records: Array = image.get("_records")
	for i in records.size():
		if records[i][StateImageLib.R_REF] == object:
			if i >= (view.order as Array).size():
				return {}
			var shaped: Dictionary = view.records[view.order[i]]
			return shaped.get("fields", {})
	return {}


func _holder(object: Object) -> HolderNode:
	var holder := HolderNode.new()
	holder.name = "Holder"
	holder.object = object
	root.add_child(holder)
	_roots.append(holder)
	return holder


## A Sprite2D tree whose art is one runtime texture and/or material.
func _resource_tree(texture: Texture2D, material: Material) -> Node2D:
	var root_node := Node2D.new()
	root_node.name = "ResourceRoot"
	var sprite := Sprite2D.new()
	sprite.name = "Art"
	sprite.texture = texture
	sprite.material = material
	root_node.add_child(sprite)
	var wrapper := Node.new()
	wrapper.name = "Resource%d" % (_roots.size() + 500)
	wrapper.add_child(root_node)
	root.add_child(wrapper)
	_roots.append(wrapper)
	return root_node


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


## A tree whose root "R" holds one unnamed Node2D (Godot auto-names it), a script var on
## the root pointing at it, and one unnamed node owning a RefCounted. Built twice in one
## run, the auto-name counter differs between the two trees.
func _auto_tree() -> Node2D:
	var root_node := AutoLinkRoot.new()
	root_node.name = "R"
	var target := Node2D.new()
	var owner := AutoOwnerNode.new()
	owner.peer = Peer.new()
	root_node.add_child(target)
	root_node.add_child(owner)
	root_node.target = target
	var wrapper := Node.new()
	wrapper.name = "AutoWrap%d" % (_roots.size() + 300)
	wrapper.add_child(root_node)
	root.add_child(wrapper)
	_roots.append(wrapper)
	return root_node


## A tree with two unnamed Node2D siblings of the same class, positioned in `first` and
## `second` order.
func _auto_pair_tree(first: Vector2, second: Vector2) -> Node2D:
	var root_node := Node2D.new()
	root_node.name = "Pairs"
	var left := Node2D.new()
	left.position = first
	var right := Node2D.new()
	right.position = second
	root_node.add_child(left)
	root_node.add_child(right)
	var wrapper := Node.new()
	wrapper.name = "PairWrap%d" % (_roots.size() + 700)
	wrapper.add_child(root_node)
	root.add_child(wrapper)
	_roots.append(wrapper)
	return root_node


## A captured node whose Callable var points at a detached Node2D named "X". Capture does
## not walk Callables, so X stays without a record and its token is the detached one.
func _callable_tree() -> Node2D:
	var holder := CallableHolder.new()
	holder.name = "CallHolder"
	var detached := Node2D.new()
	detached.name = "X"
	holder.watcher = Callable(detached, "get_name")
	var wrapper := Node.new()
	wrapper.name = "CallWrap%d" % (_roots.size() + 600)
	wrapper.add_child(holder)
	root.add_child(wrapper)
	_roots.append(wrapper)
	_roots.append(detached)
	return holder


func _capture(roots: Array[Node], config: Dictionary = {}, previous = null):
	return StateImageLib.capture(roots, config, previous)


## Test-only probe of the image's records: the public interface has no value accessor, and
## Rule 4's "same stored container" (and the aliasing checks) can only be asserted there.
func _record_for(image, object: Object) -> Dictionary:
	return image._debug_record_view(object)


## The image no longer keeps a container instance per stored value: an unchanged
## section is shared as one PackedByteArray, which this probe exposes.
func _section_blob_for(image, object: Object, section: String) -> PackedByteArray:
	return image._debug_section_blob(object, section)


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
