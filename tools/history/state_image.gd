class_name StateImage extends RefCounted
## An exact in-memory image of a live Godot object graph: a node subtree plus every
## script object reachable from it. `capture` walks the roots depth first (internal
## children are engine-managed and are never touched), copies values with aliasing
## preserved, shares unchanged containers with a previous image, and records the
## outgoing signal connections of every node and object.
##
## `restore` puts the captured nodes and objects back in place synchronously: it rebuilds
## the child order, reparents moved nodes, retires live children the image does not know,
## sets properties and member vars, reconnects signals, restores static vars and maps
## frame stamps onto the caller's `stamp_base`. It never frees a node; an image keeps
## strong references to non-Node objects, so a RefCounted the app dropped stays alive
## while the image exists. A freed node or object is reported in `missing`.
##
## Config keys (all optional; a missing key means empty):
##  "skip_vars":      {script_path: Array[String]}
##  "by_reference":   {script_path: Array[String]}
##  "keep_keys":      {script_path: {var_name: Array[String]}}
##  "skip_props":     {class_name: Array[String]}
##  "root_skip_props": Array[String]
##  "static_vars":    {script_path: Array[String]}
##  "frame_stamps":   {script_path: Array[String]}
##  "retire":         Callable(node: Node)
##
## The only static is the per-(class, script) property-name cache.

static var _property_cache: Dictionary = {}

const _PACKED_TYPES := [TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY,
	TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY,
	TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY,
	TYPE_PACKED_VECTOR4_ARRAY, TYPE_PACKED_COLOR_ARRAY]

## The capture's Engine.get_process_frames().
var capture_frame: int = 0
## The report of the last restore() (same shape as its return value).
var last_restore: Dictionary = {}

var _config: Dictionary = {}
var _previous: StateImage = null
var _records: Array = []
var _node_by_id: Dictionary = {}
var _object_by_id: Dictionary = {}
var _static_records: Array = []
var _static_seen: Dictionary = {}
var _static_paths: Dictionary = {}
var _detached_index: int = 0
var _stats: Dictionary = {"nodes": 0, "objects": 0, "values": 0, "shared": 0, "copied": 0}
var _added_bytes: int = 0
var _prev_nodes: Dictionary = {}
var _prev_objects: Dictionary = {}
var _identity: Dictionary = {}
var _copy_stack: Array = []
var _reaching: bool = false


## Capture the subtrees of `roots` and every object they reach. `previous` (optional) is
## the last image of the same roots: unchanged containers are shared with it.
static func capture(roots: Array[Node], config: Dictionary, previous: StateImage = null) -> StateImage:
	var image := new()
	image._begin_capture(config, previous)
	for i in roots.size():
		var node := roots[i]
		if not is_instance_valid(node):
			continue
		image._capture_node(node, null, 0, not node.is_inside_tree(), i, "")
	image._finish_capture()
	return image


## Put every captured node and object back into its captured state.
func restore(stamp_base: int) -> Dictionary:
	var started := Time.get_ticks_usec()
	var missing: Array[String] = []
	var report: Dictionary = {"missing": missing, "detached": 0, "reparented": 0,
		"props_set": 0, "vars_set": 0, "signals_changed": 0, "msec": 0.0}
	var missing_seen := {}
	var skipped := {}
	_identity = {}
	_copy_stack = []
	_reaching = false

	# a. Structure: roots first, then top-down; parents before children.
	for record in _records:
		if record.kind != "node":
			continue
		if not is_instance_valid(record.ref):
			_add_missing(missing, missing_seen, record.path + " (freed node)")
			skipped[record.id] = true
			continue
		if record.parent_id != 0 and skipped.has(record.parent_id):
			skipped[record.id] = true
			continue
		var node: Node = record.ref
		if record.is_root:
			if record.detached and node.get_parent() != null:
				node.get_parent().remove_child(node)
				report.reparented += 1
			# A captured tree root is anchored where it was: its own parent is outside
			# the captured subtree and is not part of the image.
		else:
			var target: Node = null
			if record.parent_id != 0:
				var parent_record = _node_by_id.get(record.parent_id)
				if parent_record != null and is_instance_valid(parent_record.ref):
					target = parent_record.ref
			if node.get_parent() != target:
				if node.get_parent() != null:
					node.get_parent().remove_child(node)
				if target != null:
					target.add_child(node)
				report.reparented += 1
		# Live children the image does not know are retired, whatever the node's level.
		for child in node.get_children(false):
			if not _node_by_id.has(child.get_instance_id()):
				node.remove_child(child)
				_retire(child, report)
		if not record.is_root:
			if node.get_parent() != null:
				var last: int = node.get_parent().get_child_count(false) - 1
				var wanted: int = clampi(record.index, 0, last)
				if node.get_index(false) != wanted:
					node.get_parent().move_child(node, wanted)

	for record in _records:
		if record.kind != "node" and not is_instance_valid(record.ref):
			_add_missing(missing, missing_seen, record.path + " (freed object)")

	# b. Names.
	for record in _records:
		if record.kind != "node" or skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		if String(record.ref.name) != record.name:
			record.ref.name = record.name

	# c. Properties, in captured order.
	for record in _records:
		if record.kind != "node" or skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		var node: Node = record.ref
		for name in record.props:
			var entry: Dictionary = record.props[name]
			var fresh = _restore_value(entry.value, [])
			if _safe_equal(node.get(name), fresh):
				continue
			var usage := int(entry.get("usage", 0))
			var old = node.get(name)
			node.set(name, fresh)
			if usage & PROPERTY_USAGE_READ_ONLY:
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			if _safe_equal(node.get(name), old) and not _safe_equal(old, fresh):
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			report.props_set += 1

	# d. Member vars: always set, so aliasing is rebuilt.
	for record in _records:
		if record.kind == "shader" or skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		var object = record.ref
		for name in record.vars:
			var entry: Dictionary = record.vars[name]
			var value = _restore_value(entry.value, _keep_keys(record.script_path, name))
			if entry.get("by_ref", false):
				value = entry.value
			if entry.get("stamp", "") == "rel":
				value = int(entry.value) + stamp_base
			var usage := int(entry.get("usage", 0))
			var old = object.get(name)
			object.set(name, value)
			if usage & PROPERTY_USAGE_READ_ONLY or entry.get("read_only", false):
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			if _safe_equal(object.get(name), old) and not _safe_equal(old, value):
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			report.vars_set += 1

	# e. ShaderMaterial parameters.
	for record in _records:
		if record.kind != "shader" or not is_instance_valid(record.ref):
			continue
		var material: ShaderMaterial = record.ref
		for name in record.params:
			var entry: Dictionary = record.params[name]
			var fresh = _restore_value(entry.value, [])
			if material.get_shader_parameter(name) != fresh:
				material.set_shader_parameter(name, fresh)
				report.props_set += 1

	# f. Signals.
	for record in _records:
		if skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		_restore_signals(record, report)

	# g. Static vars (frame stamps on them included).
	for static_record in _static_records:
		var script: Script = static_record.script
		if not is_instance_valid(script):
			_add_missing(missing, missing_seen, static_record.path + " (freed script)")
			continue
		var entry: Dictionary = static_record.entry
		var value = _restore_value(entry.value, [])
		if entry.get("stamp", "") == "rel":
			value = int(entry.value) + stamp_base
		script.set(static_record.name, value)
		report.vars_set += 1

	# h. Frame stamps are already mapped in d/g (relative entries add stamp_base).
	report.msec = (Time.get_ticks_usec() - started) / 1000.0
	_identity = {}
	_copy_stack = []
	if not missing.is_empty():
		push_warning("StateImage.restore: %d missing entries" % missing.size())
	last_restore = report
	return report


## Structural hash: equal for two images of equal state, even on different instances.
func digest() -> int:
	var view := _build_view()
	var lines: Array[String] = []
	for key in view.order:
		var record: Dictionary = view.records[key]
		lines.append("record:" + record.path + "|" + String(record.name))
		for field in record.fields:
			lines.append(String(key) + "." + String(field) + "=" + String(record.fields[field]))
	for key in view.statics:
		lines.append(String(key) + "=" + String(view.statics[key]))
	return "\n".join(lines).hash()


## Structural differences as readable lines, at most `limit`, plus "... N more".
static func diff(a: StateImage, b: StateImage, limit := 20) -> Array[String]:
	var left := a._build_view()
	var right := b._build_view()
	var all: Array[String] = []
	for key in left.order:
		if not right.records.has(key):
			all.append("only in a: " + String(left.records[key].path))
			continue
		var lr: Dictionary = left.records[key]
		var rr: Dictionary = right.records[key]
		if String(lr.name) != String(rr.name):
			all.append(String(lr.path) + ".name: " + String(lr.name) + " != " + String(rr.name))
		for field in lr.fields:
			var display := _field_display(String(field))
			if not rr.fields.has(field):
				all.append(String(lr.path) + "." + display + ": " + String(lr.fields[field]) + " != <missing>")
			elif lr.fields[field] != rr.fields[field]:
				all.append(String(lr.path) + "." + display + ": " + String(lr.fields[field])
					+ " != " + String(rr.fields[field]))
		for field in rr.fields:
			if not lr.fields.has(field):
				all.append(String(lr.path) + "." + _field_display(String(field)) + ": <missing> != "
					+ String(rr.fields[field]))
	for key in right.order:
		if not left.records.has(key):
			all.append("only in b: " + String(right.records[key].path))
	for key in left.statics:
		if not right.statics.has(key):
			all.append("only in a: " + String(key))
		elif left.statics[key] != right.statics[key]:
			all.append(String(key) + ": " + String(left.statics[key]) + " != " + String(right.statics[key]))
	for key in right.statics:
		if not left.statics.has(key):
			all.append("only in b: " + String(key))
	var result: Array[String] = []
	for i in mini(all.size(), limit):
		result.append(all[i])
	if all.size() > limit:
		result.append("... %d more" % (all.size() - limit))
	return result


## Bytes this image adds on top of `previous`: 64 per node/object record plus the
## serialized size of every value it newly copied.
func added_bytes() -> int:
	return _added_bytes


## Counts: {"nodes": int, "objects": int, "values": int, "shared": int, "copied": int}.
func stats() -> Dictionary:
	return _stats.duplicate()


func _begin_capture(config: Dictionary, previous: StateImage) -> void:
	_config = config.duplicate(true)
	_previous = previous
	_prev_nodes = previous._node_by_id if previous != null else {}
	_prev_objects = previous._object_by_id if previous != null else {}
	capture_frame = Engine.get_process_frames()
	_records = []
	_node_by_id = {}
	_object_by_id = {}
	_static_records = []
	_static_seen = {}
	_static_paths = {}
	_detached_index = 0
	_stats = {"nodes": 0, "objects": 0, "values": 0, "shared": 0, "copied": 0}
	_added_bytes = 0
	_identity = {}
	_copy_stack = []
	_reaching = true


func _finish_capture() -> void:
	# Config may list a script that no captured object instantiates; resolve it by path so
	# its static vars are still part of the image.
	for path in _config.get("static_vars", {}):
		var script_path := String(path)
		if script_path.is_empty() or _static_paths.has(script_path):
			continue
		if not ResourceLoader.exists(script_path):
			continue
		var script = load(script_path)
		if script is Script:
			_note_script(script, script_path)
	_identity = {}
	_copy_stack = []
	_reaching = false
	_previous = null
	_prev_nodes = {}
	_prev_objects = {}
	_static_seen = {}
	_static_paths = {}


func _capture_node(node: Node, parent_record, child_index: int, detached: bool, root_index: int, path_prefix: String) -> Dictionary:
	var id := node.get_instance_id()
	if _node_by_id.has(id):
		return _node_by_id[id]
	var path := ""
	if parent_record == null:
		if detached:
			path = "detached:%d/%s" % [_detached_index, String(node.name)]
			_detached_index += 1
		else:
			path = "%d/%s" % [root_index, String(node.name)]
	else:
		path = path_prefix + "/" + String(node.name)
	var record := {"kind": "node", "ref": node, "id": id,
		"parent_id": 0 if parent_record == null else int(parent_record.id),
		"index": child_index, "name": String(node.name), "path": path,
		"is_root": parent_record == null, "detached": detached, "script_path": "",
		"props": {}, "vars": {}, "params": {}, "signals": []}
	_node_by_id[id] = record
	_records.append(record)
	_stats.nodes += 1
	_added_bytes += 64
	var script: Script = node.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	record.script_path = script_path
	if script != null:
		_note_script(script, script_path)
	var is_root: bool = parent_record == null
	_capture_node_props(record, node, script_path, is_root)
	_capture_member_vars(record, node, script_path)
	_capture_signals(record, node)
	var children := node.get_children(false)
	for i in children.size():
		_capture_node(children[i], record, i, detached, root_index, path)
	return record


func _capture_node_props(record: Dictionary, node: Node, script_path: String, is_root: bool) -> void:
	var previous_record = _prev_nodes.get(record.id) if _previous != null else null
	var cache := _property_cache_for(node)
	var node_class := String(node.get_class())
	for property in cache.props:
		var name := String(property.name)
		if name == "script" or name.begins_with("metadata/"):
			# Metadata lives on the instance, not the (class, script) cache: it is added
			# from get_meta_list() below for this node only.
			continue
		if _prop_skipped(node_class, name, is_root):
			continue
		record.props[name] = _make_entry(node.get(name), record.path + "." + name,
			script_path, previous_record, "props", name, "prop", int(property.usage))
	for meta_name in node.get_meta_list():
		var name := "metadata/" + String(meta_name)
		if _prop_skipped(node_class, name, is_root):
			continue
		record.props[name] = _make_entry(node.get(name), record.path + "." + name,
			script_path, previous_record, "props", name, "prop", PROPERTY_USAGE_STORAGE)


func _capture_member_vars(record: Dictionary, object: Object, script_path: String) -> void:
	var cache := _property_cache_for(object)
	var previous_record = _prev_nodes.get(record.id) if _previous != null else null
	if record.kind == "object":
		previous_record = _prev_objects.get(record.id) if _previous != null else null
	for property in cache.vars:
		var name := String(property.name)
		if _has_config_name("skip_vars", script_path, name):
			continue
		var entry := _make_entry(object.get(name), record.path + "." + name,
			script_path, previous_record, "vars", name, "var", int(property.usage))
		if cache.getter_only.has(name):
			entry["read_only"] = true
		record.vars[name] = entry


func _capture_shader(record: Dictionary, material: ShaderMaterial) -> void:
	var previous_record = _prev_objects.get(record.id) if _previous != null else null
	var shader := material.shader
	if shader == null:
		return
	for uniform in shader.get_shader_uniform_list():
		var name := String(uniform.get("name", ""))
		if name.is_empty():
			continue
		record.params[name] = _make_entry(material.get_shader_parameter(name),
			record.path + ".param:" + name, "", previous_record, "params", name, "param", 0)


func _capture_object(record: Dictionary, object: Object) -> void:
	record.vars = {}
	record.params = {}
	var script: Script = object.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	record.script_path = script_path
	if script != null:
		_note_script(script, script_path)
	_capture_member_vars(record, object, script_path)
	_capture_signals(record, object)


func _capture_signals(record: Dictionary, object: Object) -> void:
	record.signals = []
	for signal_info in object.get_signal_list():
		var name := String(signal_info.get("name", ""))
		if name.is_empty():
			continue
		for connection in object.get_signal_connection_list(name):
			record.signals.append({"name": name,
				"callable": connection.get("callable"),
				"flags": int(connection.get("flags", 0))})


func _note_script(script: Script, script_path: String) -> void:
	var id := script.get_instance_id()
	if _static_seen.has(id):
		return
	_static_seen[id] = true
	if not script_path.is_empty():
		_static_paths[script_path] = true
	var names = _config.get("static_vars", {}).get(script_path, [])
	if names.is_empty():
		return
	var static_names := {}
	for property in script.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			static_names[String(property.name)] = int(property.usage)
	for name in names:
		var key := String(name)
		if not static_names.has(key):
			continue
		var path := "static:%s.%s" % [script_path, key]
		var entry := _make_entry(script.get(key), path, script_path, null, "statics", key, "static",
			int(static_names[key]))
		_static_records.append({"script": script, "script_path": script_path, "name": key,
			"path": path, "entry": entry})


func _make_entry(value: Variant, path: String, script_path: String, previous_record,
		section: String, name: String, field_kind: String, usage: int) -> Dictionary:
	_stats.values += 1
	var entry := {"value": null, "objects": [], "shared": false, "copied": false,
		"by_ref": false, "stamp": "", "usage": usage, "bytes": 0}
	var stamp := ""
	if field_kind == "var" or field_kind == "static":
		if _name_in(_config.get("frame_stamps", {}).get(script_path, []), name) and typeof(value) == TYPE_INT:
			if int(value) > 0:
				value = int(value) - capture_frame
				stamp = "rel"
			else:
				stamp = "raw"
	entry.stamp = stamp
	if field_kind != "prop" and field_kind != "param" and _has_config_name("by_reference", script_path, name):
		entry.value = value
		entry.by_ref = true
		return entry
	var previous_entry = null
	if previous_record != null and previous_record.has(section):
		previous_entry = previous_record[section].get(name)
	if previous_entry != null and not previous_entry.by_ref and _shareable(value, previous_entry.value):
		entry.value = previous_entry.value
		entry.objects = previous_entry.objects
		entry.shared = true
		_stats.shared += 1
		_register_identity(value, entry.value, entry.objects)
		for found in entry.objects:
			_reach_object(found, path)
		return entry
	var keep := _keep_keys(script_path, name) if field_kind == "var" else []
	var copied := _copy_value(value, path, keep)
	entry.value = copied.value
	entry.objects = copied.objects
	entry.copied = true
	entry.bytes = copied.bytes
	_stats.copied += 1
	_added_bytes += copied.bytes
	return entry


func _shareable(live: Variant, stored: Variant) -> bool:
	var kind := typeof(live)
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
		return false
	if typeof(stored) != kind:
		return false
	if kind == TYPE_ARRAY:
		if (live as Array).is_empty():
			return false
		if (live as Array).is_typed() != (stored as Array).is_typed():
			return false
		if (live as Array).is_typed():
			var a: Array = live
			var b: Array = stored
			if a.get_typed_builtin() != b.get_typed_builtin():
				return false
			if a.get_typed_class_name() != b.get_typed_class_name():
				return false
			if a.get_typed_script() != b.get_typed_script():
				return false
	else:
		if (live as Dictionary).is_empty():
			return false
	if _has_cycle(live) or _has_cycle(stored):
		return false
	return live == stored


func _register_identity(original: Variant, copy: Variant, found: Array) -> void:
	var key := _hash_key(original)
	var bucket: Array = _identity.get(key, [])
	bucket.append([original, copy, found])
	_identity[key] = bucket


func _copy_value(value: Variant, path: String, keep_keys: Array) -> Dictionary:
	var found: Array = []
	var copy = _copy_inner(value, path, keep_keys, found)
	var size := 0
	if not _has_cycle(value):
		size = var_to_bytes(copy).size()
	return {"value": copy, "objects": found, "bytes": size}


func _copy_inner(value: Variant, path: String, keep_keys: Array, found: Array) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_ARRAY:
		var source: Array = value
		if source.is_empty():
			return source.duplicate(false)
		for pair in _copy_stack:
			if is_same(pair[0], source):
				return pair[1]
		var key := _hash_key(source)
		var bucket: Array = _identity.get(key, [])
		for pair in bucket:
			if is_same(pair[0], source):
				found.append_array(pair[2])
				return pair[1]
		var copy: Array = source.duplicate(false)
		var here: Array = []
		_register_identity(source, copy, here)
		_copy_stack.append([source, copy])
		for i in source.size():
			copy[i] = _copy_inner(source[i], path + "[" + str(i) + "]", keep_keys, here)
		_copy_stack.pop_back()
		found.append_array(here)
		return copy
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		if source.is_empty():
			return source.duplicate(false)
		for pair in _copy_stack:
			if is_same(pair[0], source):
				return pair[1]
		var key := _hash_key(source)
		var bucket: Array = _identity.get(key, [])
		for pair in bucket:
			if is_same(pair[0], source):
				found.append_array(pair[2])
				return pair[1]
		var copy: Dictionary = source.duplicate(false)
		var here: Array = []
		_register_identity(source, copy, here)
		_copy_stack.append([source, copy])
		for dict_key in source:
			if typeof(dict_key) == TYPE_OBJECT:
				if _reaching:
					_reach_object(dict_key, path)
				here.append(dict_key)
			var kept := false
			for listed in keep_keys:
				if String(listed) == String(dict_key):
					kept = true
					break
			if kept:
				copy[dict_key] = source[dict_key]
			else:
				copy[dict_key] = _copy_inner(source[dict_key],
					path + "[" + String(dict_key) + "]", keep_keys, here)
		_copy_stack.pop_back()
		found.append_array(here)
		return copy
	if kind in _PACKED_TYPES:
		# Godot shares a packed array's buffer through a Dictionary/Array; capture a real
		# copy so a later in-place append cannot mutate the image's captured state.
		return value.duplicate()
	if kind == TYPE_OBJECT:
		var object: Object = value
		if _reaching:
			_reach_object(object, path)
		found.append(object)
		return object
	return value


func _reach_object(object: Object, path: String) -> void:
	if object == null or not is_instance_valid(object):
		return
	if object is Node:
		var node: Node = object
		if node.is_inside_tree() or _node_by_id.has(node.get_instance_id()):
			return
		# A value can reach a child before its detached parent is walked. Ascend to the
		# topmost non-tree ancestor so the child is captured once, inside that subtree.
		var top: Node = node
		while top.get_parent() != null and not top.get_parent().is_inside_tree():
			var parent: Node = top.get_parent()
			if _node_by_id.has(parent.get_instance_id()):
				return
			top = parent
		if _node_by_id.has(top.get_instance_id()):
			return
		_capture_node(top, null, 0, true, -1, "")
		return
	if _object_by_id.has(object.get_instance_id()):
		return
	if object is Resource and not object is ShaderMaterial:
		# Textures, Images, Fonts, AudioStreams, Scripts, PackedScenes and ordinary
		# Materials are immutable references: no record, no copy, no walk (Rule 2d).
		return
	var record := {"kind": "object", "ref": object, "id": object.get_instance_id(),
		"path": path, "name": "", "script_path": "", "props": {}, "vars": {},
		"params": {}, "signals": []}
	_object_by_id[record.id] = record
	_records.append(record)
	_stats.objects += 1
	_added_bytes += 64
	if object is ShaderMaterial:
		record.kind = "shader"
		_capture_shader(record, object)
		_capture_signals(record, object)
	else:
		_capture_object(record, object)


func _restore_value(value: Variant, keep_keys: Array) -> Variant:
	var found: Array = []
	return _copy_inner(value, "", keep_keys, found)


func _restore_signals(record: Dictionary, report: Dictionary) -> void:
	var object = record.ref
	var captured := {}
	for connection in record.signals:
		var name := String(connection.name)
		captured.get_or_add(name, []).append(connection)
	var names: Array = []
	for signal_info in object.get_signal_list():
		names.append(String(signal_info.get("name", "")))
	for name in captured:
		if not names.has(name):
			names.append(name)
	for name in names:
		if String(name).is_empty():
			continue
		var wanted: Array = captured.get(name, [])
		for connection in object.get_signal_connection_list(name):
			var callable = connection.get("callable")
			var present := false
			for candidate in wanted:
				if candidate.callable == callable:
					present = true
					break
			if not present:
				object.disconnect(name, callable)
				report.signals_changed += 1
		var live: Array = object.get_signal_connection_list(name)
		for candidate in wanted:
			var callable = candidate.callable
			if callable is Callable and not callable.is_valid():
				continue
			var present := false
			for connection in live:
				if connection.get("callable") == callable:
					present = true
					break
			if present:
				continue
			if object.connect(name, callable, int(candidate.flags)) == OK:
				report.signals_changed += 1


func _retire(node: Node, report: Dictionary) -> void:
	report.detached += 1
	var retire = _config.get("retire", Callable())
	if retire is Callable and retire.is_valid():
		retire.call(node)


func _add_missing(missing: Array[String], seen: Dictionary, line: String) -> void:
	if seen.has(line):
		return
	seen[line] = true
	missing.append(line)


func _prop_skipped(node_class: String, name: String, is_root: bool) -> bool:
	if is_root:
		for listed in _config.get("root_skip_props", []):
			if String(listed) == name:
				return true
	var table: Dictionary = _config.get("skip_props", {})
	for listed_class in table:
		var parent := String(listed_class)
		if node_class == parent or ClassDB.is_parent_class(parent, node_class):
			for listed in table[listed_class]:
				if String(listed) == name:
					return true
	return false


func _has_config_name(section: String, script_path: String, name: String) -> bool:
	return _name_in(_config.get(section, {}).get(script_path, []), name)


func _keep_keys(script_path: String, var_name: String) -> Array:
	return _config.get("keep_keys", {}).get(script_path, {}).get(var_name, [])


func _name_in(names, name: String) -> bool:
	for listed in names:
		if String(listed) == name:
			return true
	return false


func _property_cache_for(object: Object) -> Dictionary:
	var node_class := String(object.get_class())
	var script: Script = object.get_script() as Script
	var script_key := ""
	if script != null:
		script_key = script.resource_path
		if script_key.is_empty():
			script_key = "@" + str(script.get_instance_id())
	var key := node_class + "|" + script_key
	var cached = _property_cache.get(key)
	if cached != null:
		return cached
	var getters := {}
	var setters := {}
	for method in object.get_method_list():
		var method_name := String(method.name)
		if method_name.begins_with("@") and method_name.ends_with("_getter"):
			getters[method_name.substr(1, method_name.length() - 8)] = true
		elif method_name.begins_with("@") and method_name.ends_with("_setter"):
			setters[method_name.substr(1, method_name.length() - 8)] = true
	var getter_only := {}
	for name in getters:
		if not setters.has(name):
			getter_only[name] = true
	var built := {"props": [], "vars": [], "getter_only": getter_only}
	for property in object.get_property_list():
		var usage := int(property.usage)
		if usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			built.vars.append({"name": String(property.name), "usage": usage})
		elif usage & PROPERTY_USAGE_STORAGE:
			built.props.append({"name": String(property.name), "usage": usage})
	_property_cache[key] = built
	return built


func _hash_key(value: Variant) -> int:
	if _has_cycle(value):
		return -1
	return value.hash()


## Deep equality that does not recurse into a self-containing container (Godot reports
## "max recursion" from Array/Dictionary ==). A cyclic value is never considered equal
## for the read-only probe, which is conservative and keeps the restore path quiet.
func _safe_equal(a: Variant, b: Variant) -> bool:
	if _has_cycle(a) or _has_cycle(b):
		return false
	return a == b


func _has_cycle(value: Variant) -> bool:
	var ancestors: Array = []
	return _has_cycle_from(value, ancestors)


func _has_cycle_from(value: Variant, ancestors: Array) -> bool:
	var kind := typeof(value)
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
		return false
	for ancestor in ancestors:
		if is_same(ancestor, value):
			return true
	ancestors.append(value)
	var cyclic := false
	if kind == TYPE_ARRAY:
		for item in value:
			if _has_cycle_from(item, ancestors):
				cyclic = true
				break
	else:
		for key in value:
			if _has_cycle_from(value[key], ancestors):
				cyclic = true
				break
	ancestors.pop_back()
	return cyclic


func _build_view() -> Dictionary:
	var records := {}
	var order: Array = []
	for record in _records:
		var key := String(record.path)
		if records.has(key):
			var suffix := 2
			while records.has(key + "#" + str(suffix)):
				suffix += 1
			key = key + "#" + str(suffix)
		var fields := {}
		for name in record.props:
			fields["prop:" + String(name)] = _token(record.props[name].value)
		for name in record.vars:
			fields["var:" + String(name)] = _token(record.vars[name].value)
		for name in record.params:
			fields["param:" + String(name)] = _token(record.params[name].value)
		fields["signals"] = _signals_token(record.signals)
		records[key] = {"path": record.path, "name": record.name, "fields": fields}
		order.append(key)
	var statics := {}
	for static_record in _static_records:
		var key := "static:%s.%s" % [static_record.script_path, static_record.name]
		statics[key] = _token(static_record.entry.value)
	return {"order": order, "records": records, "statics": statics}


func _signals_token(signals: Array) -> String:
	var parts: Array[String] = []
	for connection in signals:
		parts.append("%s>%s:%d" % [String(connection.name),
			_token_callable(connection.callable), int(connection.flags)])
	parts.sort()
	return "|".join(parts)


func _token(value: Variant, seen = null) -> String:
	if seen == null:
		seen = []
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		return _token_object(value)
	if kind == TYPE_CALLABLE:
		return _token_callable(value)
	if kind == TYPE_SIGNAL:
		return "sig:" + _token_object(value.get_object()) + ":" + String(value.get_name())
	if kind == TYPE_RID:
		return "rid:" + str(value.get_id())
	if kind == TYPE_ARRAY:
		var source: Array = value
		for ancestor in seen:
			if is_same(ancestor, source):
				return "<cycle>"
		seen.append(source)
		var parts: Array[String] = []
		for item in source:
			parts.append(_token(item, seen))
		seen.pop_back()
		return "[" + ",".join(parts) + "]"
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		for ancestor in seen:
			if is_same(ancestor, source):
				return "<cycle>"
		seen.append(source)
		var pairs: Array = []
		for key in source:
			pairs.append([_token(key, seen), _token(source[key], seen)])
		pairs.sort_custom(func(a, b): return String(a[0]) < String(b[0]))
		seen.pop_back()
		var parts: Array[String] = []
		for pair in pairs:
			parts.append(String(pair[0]) + ":" + String(pair[1]))
		return "{" + ",".join(parts) + "}"
	return var_to_str(value)


func _token_object(object: Object) -> String:
	if object == null:
		return "null"
	if not is_instance_valid(object):
		return "freed"
	var id := object.get_instance_id()
	var node_record = _node_by_id.get(id)
	if node_record != null:
		return node_record.path
	if object is Node:
		var node: Node = object
		if node.is_inside_tree():
			return "node:" + str(node.get_path())
		return "node:detached:" + String(node.get_class()) + ":" + str(id)
	var object_record = _object_by_id.get(id)
	if object_record != null:
		return "obj:" + object_record.path
	if object is Resource:
		var resource: Resource = object
		if not resource.resource_path.is_empty():
			return "res:" + resource.resource_path
		return "res:" + String(resource.get_class()) + ":" + str(id)
	return "objref:" + String(object.get_class()) + ":" + str(id)


func _token_callable(callable: Callable) -> String:
	if not callable.is_valid():
		return "call:invalid"
	# Bound arguments are tokenized like any other value: an engine connection can bind
	# the node itself, and a raw str() would leak its instance id (Rule 11).
	var bound: Array[String] = []
	for argument in callable.get_bound_arguments():
		bound.append(_token(argument))
	return "call:" + _token_object(callable.get_object()) + ":" + String(callable.get_method()) \
		+ ":[" + ",".join(bound) + "]"


static func _field_display(field: String) -> String:
	for prefix in ["prop:", "var:", "param:"]:
		if field.begins_with(prefix):
			return field.substr(prefix.length())
	return field
