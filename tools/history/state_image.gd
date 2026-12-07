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
##  "skip_vars":      {script_path: Array[String]} ("*" applies to every script)
##  "by_reference":   {script_path: Array[String]}
##  "keep_keys":      {script_path: {var_name: Array[String]}}
##  "skip_props":     {class_name: Array[String]}
##  "root_skip_props": Array[String]
##  "static_vars":    {script_path: Array[String]}
##  "frame_stamps":   {script_path: Array[String]}
##  "skip_children_of": Array[String] (a script path whose nodes are captured alone)
##  "retire":         Callable(node: Node)
##
## Data stored by reference (by_reference vars, keep_keys entries) is opaque: it is never
## walked, hashed, compared element-wise, serialised or counted, only kept as a reference.
##
## The only static is the per-(class, script) property-name cache.

static var _property_cache: Dictionary = {}

const _PACKED_TYPES := [TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY,
	TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY,
	TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY,
	TYPE_PACKED_VECTOR4_ARRAY, TYPE_PACKED_COLOR_ARRAY]

## Float/int component counts behind the byte estimate for vector-like built-ins.
const _LEAF_COMPONENTS := {
	TYPE_VECTOR2: 2, TYPE_VECTOR2I: 2, TYPE_RECT2: 4, TYPE_RECT2I: 4,
	TYPE_VECTOR3: 3, TYPE_VECTOR3I: 3, TYPE_TRANSFORM2D: 6,
	TYPE_VECTOR4: 4, TYPE_VECTOR4I: 4, TYPE_PLANE: 4, TYPE_QUATERNION: 4,
	TYPE_AABB: 6, TYPE_BASIS: 9, TYPE_TRANSFORM3D: 12, TYPE_PROJECTION: 16,
	TYPE_COLOR: 4,
}

const _PACKED_ELEMENT_BYTES := {
	TYPE_PACKED_BYTE_ARRAY: 1, TYPE_PACKED_INT32_ARRAY: 4, TYPE_PACKED_INT64_ARRAY: 8,
	TYPE_PACKED_FLOAT32_ARRAY: 4, TYPE_PACKED_FLOAT64_ARRAY: 8,
	TYPE_PACKED_VECTOR2_ARRAY: 8, TYPE_PACKED_VECTOR3_ARRAY: 12,
	TYPE_PACKED_VECTOR4_ARRAY: 16, TYPE_PACKED_COLOR_ARRAY: 16,
}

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
var _stat_nodes: int = 0
var _stat_objects: int = 0
var _stat_values: int = 0
var _stat_shared: int = 0
var _stat_copied: int = 0
var _added_bytes: int = 0
var _prev_nodes: Dictionary = {}
var _prev_objects: Dictionary = {}
var _identity: Dictionary = {}
var _copy_stack: Array = []
var _reaching: bool = false
var _skip_children_config: Array = []
var _skip_props_config: Dictionary = {}
var _root_skip_props_config: Array = []
## Per-call cache of path-less texture content tokens, so a texture is read once per
## digest()/diff().
var _texture_tokens: Dictionary = {}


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
		# A skip_children_of node's children are outside the image and stay untouched.
		if not record.get("skip_children", false):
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

	# c. Properties, in captured order. Nodes and plain objects (a built-in class with
	#    storage properties, e.g. RandomNumberGenerator.seed/state) both get them.
	for record in _records:
		if record.kind != "node" and record.kind != "object":
			continue
		if skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		var object = record.ref
		for name in record.props:
			var entry: Dictionary = record.props[name]
			# A property is never stored by reference today, but if one is, it stays opaque.
			var fresh = entry.value if entry.get("by_ref", false) else _restore_value(entry.value, [])
			var cyclic: bool = entry.get("cycle", false)
			var usage := int(entry.get("usage", 0))
			if not cyclic and _safe_equal(object.get(name), fresh):
				continue
			var old = object.get(name)
			object.set(name, fresh)
			if usage & PROPERTY_USAGE_READ_ONLY:
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			# A cyclic value is flagged at capture and never compared with ==.
			if not cyclic and _safe_equal(object.get(name), old) and not _safe_equal(old, fresh):
				_add_missing(missing, missing_seen, record.path + "." + name + " (read-only)")
				continue
			report.props_set += 1

	# d. Member vars: every captured var is set so aliasing is rebuilt; no value is read
	#    back. A getter-only var is still reported as read-only.
	for record in _records:
		if record.kind == "shader" or skipped.has(record.id) or not is_instance_valid(record.ref):
			continue
		var object = record.ref
		for name in record.vars:
			var entry: Dictionary = record.vars[name]
			# By-reference data is opaque in restore too: the stored reference is set
			# directly and never walked.
			var value
			if entry.get("by_ref", false):
				value = entry.value
			else:
				value = _restore_value(entry.value, _keep_keys(record.script_path, name))
			if entry.get("stamp", "") == "rel":
				value = int(entry.value) + stamp_base
			object.set(name, value)
			if int(entry.get("usage", 0)) & PROPERTY_USAGE_READ_ONLY or entry.get("read_only", false):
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
			var fresh = entry.value if entry.get("by_ref", false) else _restore_value(entry.value, [])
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
		# A static is never by_ref today; if one ever is, it stays opaque like a var.
		var value
		if entry.get("by_ref", false):
			value = entry.value
		else:
			value = _restore_value(entry.value, [])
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
	_texture_tokens = {}
	var view := _build_view()
	var lines: Array[String] = []
	for key in view.order:
		var record: Dictionary = view.records[key]
		lines.append("record:" + record.path + "|" + str(record.name))
		for field in record.fields:
			lines.append(str(key) + "." + str(field) + "=" + str(record.fields[field]))
	for key in view.statics:
		lines.append(str(key) + "=" + str(view.statics[key]))
	_texture_tokens = {}
	return "\n".join(lines).hash()


## Structural differences as readable lines, at most `limit`, plus "... N more".
static func diff(a: StateImage, b: StateImage, limit := 20) -> Array[String]:
	a._texture_tokens = {}
	b._texture_tokens = {}
	var left := a._build_view()
	var right := b._build_view()
	var all: Array[String] = []
	for key in left.order:
		if not right.records.has(key):
			all.append("only in a: " + str(left.records[key].path))
			continue
		var lr: Dictionary = left.records[key]
		var rr: Dictionary = right.records[key]
		if str(lr.name) != str(rr.name):
			all.append(str(lr.path) + ".name: " + str(lr.name) + " != " + str(rr.name))
		for field in lr.fields:
			var display := _field_display(str(field))
			if not rr.fields.has(field):
				all.append(str(lr.path) + "." + display + ": " + str(lr.fields[field]) + " != <missing>")
			elif lr.fields[field] != rr.fields[field]:
				all.append(str(lr.path) + "." + display + ": " + str(lr.fields[field])
					+ " != " + str(rr.fields[field]))
		for field in rr.fields:
			if not lr.fields.has(field):
				all.append(str(lr.path) + "." + _field_display(str(field)) + ": <missing> != "
					+ str(rr.fields[field]))
	for key in right.order:
		if not left.records.has(key):
			all.append("only in b: " + str(right.records[key].path))
	for key in left.statics:
		if not right.statics.has(key):
			all.append("only in a: " + str(key))
		elif left.statics[key] != right.statics[key]:
			all.append(str(key) + ": " + str(left.statics[key]) + " != " + str(right.statics[key]))
	for key in right.statics:
		if not left.statics.has(key):
			all.append("only in b: " + str(key))
	var result: Array[String] = []
	for i in mini(all.size(), limit):
		result.append(all[i])
	if all.size() > limit:
		result.append("... %d more" % (all.size() - limit))
	a._texture_tokens = {}
	b._texture_tokens = {}
	return result


## Bytes this image adds on top of `previous`: 64 per node/object record plus the size of
## every value it newly copied (containers, leaves and references; kept data is one
## reference). Values shared with `previous` add nothing.
func added_bytes() -> int:
	return _added_bytes


## Instance ids of every node record in the image (roots, descendants and detached roots).
func node_ids() -> PackedInt64Array:
	var ids := PackedInt64Array()
	for record in _records:
		if record.kind == "node":
			ids.append(int(record.id))
	return ids


## Counts: {"nodes": int, "objects": int, "values": int, "shared": int, "copied": int}.
func stats() -> Dictionary:
	return {"nodes": _stat_nodes, "objects": _stat_objects, "values": _stat_values,
		"shared": _stat_shared, "copied": _stat_copied}


func _begin_capture(config: Dictionary, previous: StateImage) -> void:
	_config = config.duplicate(true)
	_skip_children_config = _config.get("skip_children_of", [])
	_skip_props_config = _config.get("skip_props", {})
	_root_skip_props_config = _config.get("root_skip_props", [])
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
	_stat_nodes = 0
	_stat_objects = 0
	_stat_values = 0
	_stat_shared = 0
	_stat_copied = 0
	_added_bytes = 0
	_identity = {}
	_copy_stack = []
	_reaching = true


func _finish_capture() -> void:
	# Config may list a script that no captured object instantiates; resolve it by path so
	# its static vars are still part of the image.
	for path in _config.get("static_vars", {}):
		var script_path := str(path)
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
		"props": {}, "vars": {}, "params": {}, "signals": [], "skip_children": false}
	_node_by_id[id] = record
	_records.append(record)
	_stat_nodes += 1
	_added_bytes += 64
	var script: Script = node.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	record.script_path = script_path
	if script != null:
		_note_script(script, script_path)
		if not _skip_children_config.is_empty():
			record.skip_children = _name_in(_skip_children_config, script_path)
	var is_root: bool = parent_record == null
	_capture_node_props(record, node, script_path, is_root)
	_capture_member_vars(record, node, script_path)
	_capture_signals(record, node)
	if record.skip_children:
		return record
	var children := node.get_children(false)
	for i in children.size():
		_capture_node(children[i], record, i, detached, root_index, path)
	return record


func _capture_node_props(record: Dictionary, node: Node, script_path: String, is_root: bool) -> void:
	var previous_record = _prev_nodes.get(record.id) if _previous != null else null
	var cache := _property_cache_for(node)
	var node_class := String(node.get_class())
	var meta_names: Array[String] = []
	for meta_name in node.get_meta_list():
		meta_names.append("metadata/" + String(meta_name))
	var previous_props: Dictionary = {}
	var same: bool = previous_record != null and previous_record.has("props")
	var filtering := not _skip_props_config.is_empty() or (is_root and not _root_skip_props_config.is_empty())
	if same:
		previous_props = previous_record.props
		var wanted := 0
		for property in cache.props:
			var name := String(property.name)
			if name == "script" or name.begins_with("metadata/"):
				# Metadata lives on the instance, not the (class, script) cache: it is
				# added from get_meta_list() below for this node only.
				continue
			if filtering and _prop_skipped(node_class, name, is_root):
				continue
			wanted += 1
			var previous_entry = previous_props.get(name)
			if previous_entry == null or previous_entry.get("cycle", false) \
					or node.get(name) != previous_entry.value:
				same = false
				break
		if same:
			for name in meta_names:
				if filtering and _prop_skipped(node_class, name, is_root):
					continue
				wanted += 1
				var previous_entry = previous_props.get(name)
				if previous_entry == null or previous_entry.get("cycle", false) \
						or node.get(name) != previous_entry.value:
					same = false
					break
		if same and previous_props.size() != wanted:
			same = false
	if same:
		# Every property is unchanged: reuse the previous record's entries wholesale.
		record.props = previous_props
		_stat_values += previous_props.size()
		_stat_shared += previous_props.size()
		_reach_section(previous_props, record.path)
		return
	for property in cache.props:
		var name := String(property.name)
		if name == "script" or name.begins_with("metadata/"):
			continue
		if filtering and _prop_skipped(node_class, name, is_root):
			continue
		record.props[name] = _make_entry(node.get(name), record.path, name,
			script_path, previous_record, "props", "prop", int(property.usage))
	for name in meta_names:
		if filtering and _prop_skipped(node_class, name, is_root):
			continue
		record.props[name] = _make_entry(node.get(name), record.path, name,
			script_path, previous_record, "props", "prop", PROPERTY_USAGE_STORAGE)


func _capture_member_vars(record: Dictionary, object: Object, script_path: String) -> void:
	var cache := _property_cache_for(object)
	var previous_record = _prev_nodes.get(record.id) if _previous != null else null
	if record.kind == "object":
		previous_record = _prev_objects.get(record.id) if _previous != null else null
	var previous_vars: Dictionary = {}
	var same: bool = previous_record != null and previous_record.has("vars")
	if same:
		previous_vars = previous_record.vars
		var wanted := 0
		for property in cache.vars:
			var name := String(property.name)
			if _has_config_name("skip_vars", script_path, name) or _has_config_name("skip_vars", "*", name):
				continue
			wanted += 1
			if not previous_vars.has(name) or not _entry_matches(object.get(name), previous_vars[name],
					_keep_keys(script_path, name)):
				same = false
				break
		if same and previous_vars.size() != wanted:
			same = false
	if same:
		# Every member var is unchanged: reuse the previous record's entries wholesale.
		record.vars = previous_vars
		_stat_values += previous_vars.size()
		_stat_shared += previous_vars.size()
		_reach_section(previous_vars, record.path)
		return
	for property in cache.vars:
		var name := String(property.name)
		if _has_config_name("skip_vars", script_path, name) or _has_config_name("skip_vars", "*", name):
			continue
		var entry := _make_entry(object.get(name), record.path, name,
			script_path, previous_record, "vars", "var", int(property.usage))
		if cache.getter_only.has(name):
			entry["read_only"] = true
		record.vars[name] = entry


## A reused section still has to give every object it references a record in this image.
func _reach_section(section: Dictionary, base_path: String) -> void:
	for name in section:
		var entry: Dictionary = section[name]
		if entry.has("objects"):
			for found in entry.objects:
				_reach_object(found, base_path + "." + str(name))


func _entry_matches(live: Variant, entry: Dictionary, keep_keys: Array) -> bool:
	if entry.get("cycle", false):
		return false
	if entry.get("by_ref", false):
		return is_same(live, entry.value)
	return _opaque_equal(live, entry.value, _kept_set(keep_keys))


func _capture_shader(record: Dictionary, material: ShaderMaterial) -> void:
	var previous_record = _prev_objects.get(record.id) if _previous != null else null
	var shader := material.shader
	if shader == null:
		return
	for uniform in shader.get_shader_uniform_list():
		var name := str(uniform.get("name", ""))
		if name.is_empty():
			continue
		record.params[name] = _make_entry(material.get_shader_parameter(name),
			record.path, name, "", previous_record, "params", "param", 0, "param:" + name)


func _capture_object(record: Dictionary, object: Object) -> void:
	record.vars = {}
	record.params = {}
	record.props = {}
	var script: Script = object.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	record.script_path = script_path
	if script != null:
		_note_script(script, script_path)
	var previous_record = _prev_objects.get(record.id) if _previous != null else null
	for property in _property_cache_for(object).props:
		var name := String(property.name)
		if name == "script":
			continue
		record.props[name] = _make_entry(object.get(name), record.path, name,
			script_path, previous_record, "props", "prop", int(property.usage))
	_capture_member_vars(record, object, script_path)
	_capture_signals(record, object)


func _capture_signals(record: Dictionary, object: Object) -> void:
	record.signals = []
	for signal_info in object.get_signal_list():
		var name := str(signal_info.get("name", ""))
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
		var key := str(name)
		if not static_names.has(key):
			continue
		var path := "static:%s.%s" % [script_path, key]
		var entry := _make_entry(script.get(key), "static:" + script_path, key, script_path,
			null, "statics", "static", int(static_names[key]))
		_static_records.append({"script": script, "script_path": script_path, "name": key,
			"path": path, "entry": entry})


func _make_entry(value: Variant, record_path: String, name: String, script_path: String,
		previous_record, section: String, field_kind: String, usage: int,
		path_name: String = "") -> Dictionary:
	_stat_values += 1
	var entry := {"value": null, "by_ref": false, "stamp": "", "usage": usage, "bytes": 0}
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
		# Opaque: the live reference is the stored value, counted as one reference.
		entry.value = value
		entry.by_ref = true
		entry.bytes = 8
		_added_bytes += 8
		return entry
	var previous_entry = null
	if previous_record != null and previous_record.has(section):
		previous_entry = previous_record[section].get(name)
	var has_previous := previous_entry != null
	if has_previous:
		has_previous = not previous_entry.get("by_ref", false) and not previous_entry.get("cycle", false)
	var previous_value = previous_entry.value if has_previous else null
	var kind := typeof(value)
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY and kind != TYPE_OBJECT and not (kind in _PACKED_TYPES):
		# Fast path for the common leaf: no copy pass, no alias bookkeeping.
		if has_previous and typeof(previous_value) == kind and previous_value == value:
			entry.value = previous_value
			_stat_shared += 1
			return entry
		entry.value = value
		entry.bytes = _leaf_bytes(value)
		_stat_copied += 1
		_added_bytes += entry.bytes
		return entry
	var keep := _keep_keys(script_path, name) if field_kind == "var" else []
	var path_name_used := path_name if not path_name.is_empty() else name
	var copied := _copy_value(value, record_path + "." + path_name_used, keep, previous_value, has_previous)
	entry.value = copied.value
	entry.bytes = copied.bytes
	if not copied.objects.is_empty():
		entry.objects = copied.objects
	if copied.cycle:
		entry.cycle = true
	if copied.reused:
		_stat_shared += 1
	else:
		_stat_copied += 1
	_added_bytes += copied.bytes
	return entry


func _register_identity_at(key: int, original: Variant, copy: Variant, found: Array) -> Array:
	var flag := [false]
	var bucket: Array = _identity.get(key, [])
	bucket.append([original, copy, found, flag])
	_identity[key] = bucket
	return flag


func _copy_value(value: Variant, path: String, keep_keys: Array, previous_value: Variant = null,
		has_previous: bool = false) -> Dictionary:
	var found: Array = []
	var state := {"bytes": 0, "cycle": false, "reused": false}
	var copy = _copy_inner(value, path, _kept_set(keep_keys), found, state,
		previous_value, has_previous, true)
	return {"value": copy, "objects": found, "bytes": int(state.bytes),
		"cycle": bool(state.cycle), "reused": bool(state.reused)}


## Copy a value, rebuilding the aliasing inside one capture. When `has_previous` is set the
## previous image's stored value is passed down in parallel: any value equal to it (with
## kept data compared by reference only) is reused instead of copied, so an unchanged
## subtree adds no bytes. Cycles are found by the copy stack; an entry that met one is
## flagged by the caller and never shared or compared again.
func _copy_inner(value: Variant, path: String, kept: Variant, found: Array, state: Dictionary,
		previous_value: Variant = null, has_previous: bool = false, top: bool = false) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_ARRAY:
		var source: Array = value
		if source.is_empty():
			if has_previous and typeof(previous_value) == TYPE_ARRAY \
					and (previous_value as Array).is_empty() \
					and _arrays_compatible(source, previous_value):
				if top:
					state.reused = true
				return previous_value
			state.bytes = int(state.bytes) + 16
			return source.duplicate(false)
		for pair in _copy_stack:
			if is_same(pair[0], source):
				state.cycle = true
				for stacked in _copy_stack:
					stacked[2][0] = true
				return pair[1]
		var key := _hash_key(source, kept)
		var bucket: Array = _identity.get(key, [])
		for pair in bucket:
			if is_same(pair[0], source):
				found.append_array(pair[2])
				if pair[3][0]:
					state.cycle = true
				return pair[1]
		var shared: Array = []
		var can_share := has_previous and typeof(previous_value) == TYPE_ARRAY
		if can_share:
			can_share = _arrays_compatible(source, previous_value) \
				and _opaque_equal(source, previous_value, kept, shared)
		if can_share:
			for shared_object in shared:
				_reach_object(shared_object, path)
			found.append_array(shared)
			_register_identity_at(key, source, previous_value, shared)
			if top:
				state.reused = true
			return previous_value
		var copy: Array = source.duplicate(false)
		var here: Array = []
		var flag := _register_identity_at(key, source, copy, here)
		_copy_stack.append([source, copy, flag])
		state.bytes = int(state.bytes) + 16
		var has_previous_array := has_previous and typeof(previous_value) == TYPE_ARRAY
		var previous_array: Array = previous_value if has_previous_array else []
		for i in source.size():
			var child_previous = null
			var child_has := false
			if has_previous_array and i < previous_array.size():
				child_previous = previous_array[i]
				child_has = true
			copy[i] = _copy_inner(source[i], path + "[" + str(i) + "]", kept, here, state,
				child_previous, child_has)
		_copy_stack.pop_back()
		found.append_array(here)
		return copy
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		if source.is_empty():
			if has_previous and typeof(previous_value) == TYPE_DICTIONARY \
					and (previous_value as Dictionary).is_empty():
				if top:
					state.reused = true
				return previous_value
			state.bytes = int(state.bytes) + 16
			return source.duplicate(false)
		for pair in _copy_stack:
			if is_same(pair[0], source):
				state.cycle = true
				for stacked in _copy_stack:
					stacked[2][0] = true
				return pair[1]
		var key := _hash_key(source, kept)
		var bucket: Array = _identity.get(key, [])
		for pair in bucket:
			if is_same(pair[0], source):
				found.append_array(pair[2])
				if pair[3][0]:
					state.cycle = true
				return pair[1]
		var shared: Array = []
		var can_share := has_previous and typeof(previous_value) == TYPE_DICTIONARY \
			and _opaque_equal(source, previous_value, kept, shared)
		if can_share:
			for shared_object in shared:
				_reach_object(shared_object, path)
			found.append_array(shared)
			_register_identity_at(key, source, previous_value, shared)
			if top:
				state.reused = true
			return previous_value
		var copy: Dictionary = source.duplicate(false)
		var here: Array = []
		var flag := _register_identity_at(key, source, copy, here)
		_copy_stack.append([source, copy, flag])
		state.bytes = int(state.bytes) + 16
		var has_previous_dict := has_previous and typeof(previous_value) == TYPE_DICTIONARY
		var previous_dict: Dictionary = previous_value if has_previous_dict else {}
		for dict_key in source:
			if typeof(dict_key) == TYPE_OBJECT:
				if _reaching:
					_reach_object(dict_key, path)
				here.append(dict_key)
			if kept != null and (kept as Dictionary).has(dict_key):
				copy[dict_key] = source[dict_key]
				state.bytes = int(state.bytes) + 8
				continue
			var child_previous = null
			var child_has := false
			if has_previous_dict and previous_dict.has(dict_key):
				child_previous = previous_dict[dict_key]
				child_has = true
			copy[dict_key] = _copy_inner(source[dict_key],
				path + "[" + str(dict_key) + "]", kept, here, state, child_previous, child_has)
		_copy_stack.pop_back()
		found.append_array(here)
		return copy
	if kind in _PACKED_TYPES:
		if has_previous and typeof(previous_value) == kind and previous_value == value:
			if top:
				state.reused = true
			return previous_value
		# Godot shares a packed array's buffer through a Dictionary/Array; capture a real
		# copy so a later in-place append cannot mutate the image's captured state.
		state.bytes = int(state.bytes) + _packed_bytes(value)
		return value.duplicate()
	if kind == TYPE_OBJECT:
		var object: Object = value
		if _reaching:
			_reach_object(object, path)
		found.append(object)
		if has_previous and typeof(previous_value) == TYPE_OBJECT and is_same(previous_value, object):
			if top:
				state.reused = true
			return previous_value
		state.bytes = int(state.bytes) + 8
		return object
	if has_previous and typeof(previous_value) == kind and previous_value == value:
		if top:
			state.reused = true
		return previous_value
	state.bytes = int(state.bytes) + _leaf_bytes(value)
	return value


## Kept dictionary entries are stored by reference and never descended into.
func _kept_set(keep_keys: Array) -> Variant:
	if keep_keys.is_empty():
		return null
	var kept := {}
	for listed in keep_keys:
		kept[str(listed)] = true
	return kept


func _arrays_compatible(a: Array, b: Array) -> bool:
	if a.is_typed() != b.is_typed():
		return false
	if a.is_typed():
		if a.get_typed_builtin() != b.get_typed_builtin():
			return false
		if a.get_typed_class_name() != b.get_typed_class_name():
			return false
		if a.get_typed_script() != b.get_typed_script():
			return false
	return true


## Equality of a live value and a stored copy with kept data opaque: containers compare
## their non-kept values, kept entries must be the same reference. The stored side never
## contains a cycle (a cyclic entry is never offered for sharing), so this terminates.
func _opaque_equal(a: Variant, b: Variant, kept: Variant, objects: Variant = null) -> bool:
	var kind := typeof(a)
	if kind != typeof(b):
		return false
	if kind == TYPE_ARRAY:
		var left: Array = a
		var right: Array = b
		if left.size() != right.size() or not _arrays_compatible(left, right):
			return false
		for i in left.size():
			if not _opaque_equal(left[i], right[i], kept, objects):
				return false
		return true
	if kind == TYPE_DICTIONARY:
		var left: Dictionary = a
		var right: Dictionary = b
		if left.size() != right.size():
			return false
		for key in left:
			if not right.has(key):
				return false
			if kept != null and (kept as Dictionary).has(key):
				if not is_same(left[key], right[key]):
					return false
			elif not _opaque_equal(left[key], right[key], kept, objects):
				return false
		return true
	if kind == TYPE_OBJECT:
		if not is_same(a, b):
			return false
		if objects != null and a != null and is_instance_valid(a):
			(objects as Array).append(a)
		return true
	return a == b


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
	_stat_objects += 1
	_added_bytes += 64
	if object is ShaderMaterial:
		record.kind = "shader"
		_capture_shader(record, object)
		_capture_signals(record, object)
	else:
		_capture_object(record, object)


func _restore_value(value: Variant, keep_keys: Array) -> Variant:
	var found: Array = []
	var state := {"bytes": 0, "cycle": false, "reused": false}
	return _copy_inner(value, "", _kept_set(keep_keys), found, state)


func _restore_signals(record: Dictionary, report: Dictionary) -> void:
	var object = record.ref
	var captured := {}
	for connection in record.signals:
		var name := String(connection.name)
		captured.get_or_add(name, []).append(connection)
	var names: Array = []
	for signal_info in object.get_signal_list():
		names.append(str(signal_info.get("name", "")))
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
		for listed in _root_skip_props_config:
			if str(listed) == name:
				return true
	for listed_class in _skip_props_config:
		var parent := str(listed_class)
		if node_class == parent or ClassDB.is_parent_class(parent, node_class):
			for listed in _skip_props_config[listed_class]:
				if str(listed) == name:
					return true
	return false


func _has_config_name(section: String, script_path: String, name: String) -> bool:
	return _name_in(_config.get(section, {}).get(script_path, []), name)


func _keep_keys(script_path: String, var_name: String) -> Array:
	return _config.get("keep_keys", {}).get(script_path, {}).get(var_name, [])


func _name_in(names, name: String) -> bool:
	for listed in names:
		if str(listed) == name:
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


## Alias-table key: a shallow mix of the immediate children, skipping keep-key entries so
## a record's key never hashes its timeline arrays. Nested containers contribute their type
## only (the bucket is resolved exactly with is_same), which keeps the key free of any deep
## walk and safe on cyclic values.
func _hash_key(value: Variant, kept: Variant = null) -> int:
	var kind := typeof(value)
	if kind == TYPE_ARRAY:
		var source: Array = value
		var h := (17 + kind * 31) * 1000003 + source.size()
		for item in source:
			var item_kind := typeof(item)
			var part: int = hash(item) if item_kind != TYPE_ARRAY and item_kind != TYPE_DICTIONARY else 17 + item_kind * 31
			h = (h * 1000003 + part) & 0x7FFFFFFF
		return h
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		var h := (17 + kind * 31) * 1000003 + source.size()
		for dict_key in source:
			if kept != null and (kept as Dictionary).has(dict_key):
				continue
			var key_kind := typeof(dict_key)
			var key_part: int = hash(dict_key) if key_kind != TYPE_ARRAY and key_kind != TYPE_DICTIONARY else 17 + key_kind * 31
			h = (h * 1000003 + key_part) & 0x7FFFFFFF
			var child = source[dict_key]
			var child_kind := typeof(child)
			var child_part: int = hash(child) if child_kind != TYPE_ARRAY \
				and child_kind != TYPE_DICTIONARY else 17 + child_kind * 31
			h = (h * 1000003 + child_part) & 0x7FFFFFFF
		return h
	return hash(value)


## Plain equality for the property probe. Callers skip entries whose copy met a cycle.
func _safe_equal(a: Variant, b: Variant) -> bool:
	return a == b


## Approximate bytes a freshly copied value adds. Containers count their own header and
## each leaf; references count one pointer. Kept data is one reference.
func _leaf_bytes(value: Variant) -> int:
	var kind := typeof(value)
	if kind == TYPE_NIL:
		return 0
	if kind == TYPE_BOOL or kind == TYPE_INT or kind == TYPE_FLOAT:
		return 8
	if kind == TYPE_STRING or kind == TYPE_STRING_NAME or kind == TYPE_NODE_PATH:
		return 4 + String(value).to_utf8_buffer().size()
	if _LEAF_COMPONENTS.has(kind):
		return 8 * int(_LEAF_COMPONENTS[kind])
	if kind == TYPE_OBJECT or kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
		return 8
	return 8


func _packed_bytes(value: Variant) -> int:
	var kind := typeof(value)
	if kind == TYPE_PACKED_STRING_ARRAY:
		var total := 0
		for item in value:
			total += 4 + String(item).to_utf8_buffer().size()
		return total
	return int(value.size()) * int(_PACKED_ELEMENT_BYTES.get(kind, 1))


func _build_view() -> Dictionary:
	var records := {}
	var order: Array = []
	for record in _records:
		var key := str(record.path)
		if records.has(key):
			var suffix := 2
			while records.has(key + "#" + str(suffix)):
				suffix += 1
			key = key + "#" + str(suffix)
		var fields := {}
		for name in record.props:
			fields["prop:" + str(name)] = _token_entry(record.props[name], [])
		for name in record.vars:
			fields["var:" + str(name)] = _token_entry(record.vars[name],
				_keep_keys(record.script_path, name))
		for name in record.params:
			fields["param:" + str(name)] = _token_entry(record.params[name], [])
		fields["signals"] = _signals_token(record.signals)
		records[key] = {"path": record.path, "name": record.name, "fields": fields}
		order.append(key)
	var statics := {}
	for static_record in _static_records:
		var key := "static:%s.%s" % [static_record.script_path, static_record.name]
		statics[key] = _token_entry(static_record.entry, [])
	return {"order": order, "records": records, "statics": statics}


## One field's token: a relative frame stamp depends on when the capture ran, a value
## stored by reference is one native hash. Kept dictionary entries are tokenised the same
## way inside `_token`.
func _token_entry(entry: Dictionary, keep_keys: Array) -> String:
	if str(entry.get("stamp", "")) == "rel":
		return "stamp:past"
	if entry.get("by_ref", false):
		return _token_kept(entry.value)
	return _token(entry.value, null, _kept_set(keep_keys))


func _token_kept(value: Variant) -> String:
	return "kept:" + str(hash(value))


func _signals_token(signals: Array) -> String:
	var parts: Array[String] = []
	for connection in signals:
		parts.append("%s>%s:%d" % [str(connection.name),
			_token_callable(connection.callable), int(connection.flags)])
	parts.sort()
	return "|".join(parts)


func _token(value: Variant, seen = null, kept: Variant = null) -> String:
	if seen == null:
		seen = []
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		return _token_object(value, seen)
	if kind == TYPE_CALLABLE:
		return _token_callable(value, seen)
	if kind == TYPE_SIGNAL:
		return "sig:" + _token_object(value.get_object(), seen) + ":" + str(value.get_name())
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
			parts.append(_token(item, seen, kept))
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
			if kept != null and (kept as Dictionary).has(key):
				pairs.append([_token(key, seen, kept), _token_kept(source[key])])
			else:
				pairs.append([_token(key, seen, kept), _token(source[key], seen, kept)])
		pairs.sort_custom(func(a, b): return str(a[0]) < str(b[0]))
		seen.pop_back()
		var parts: Array[String] = []
		for pair in pairs:
			parts.append(str(pair[0]) + ":" + str(pair[1]))
		return "{" + ",".join(parts) + "}"
	return var_to_str(value)


func _token_object(object: Object, seen = null) -> String:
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
		return "node:detached:" + str(node.get_class()) + ":" + str(id)
	var object_record = _object_by_id.get(id)
	if object_record != null:
		return "obj:" + object_record.path
	if object is Resource:
		var resource: Resource = object
		if not resource.resource_path.is_empty():
			return "res:" + resource.resource_path
		# A runtime resource is shown by content: an instance id would differ between
		# two equal rebuilt frames.
		if resource is Texture2D:
			return _token_texture(resource)
		return _token_resource(resource, seen)
	return "objref:" + str(object.get_class()) + ":" + str(id)


## A path-less texture is shown by its pixels: size, format and a hash of the bytes.
func _token_texture(texture: Texture2D) -> String:
	var id := texture.get_instance_id()
	var cached = _texture_tokens.get(id)
	if cached != null:
		return str(cached)
	var token := ""
	var image := texture.get_image()
	if image == null:
		token = "tex:%dx%d:noimage" % [texture.get_width(), texture.get_height()]
	else:
		token = "tex:%dx%d:%d:%s" % [image.get_width(), image.get_height(),
			int(image.get_format()), str(hash(image.get_data()))]
	_texture_tokens[id] = token
	return token


## A path-less non-texture resource is shown by its stored properties, tokenised with the
## same rules; `seen` guards a resource reached inside itself.
func _token_resource(resource: Resource, seen: Variant) -> String:
	if seen == null:
		seen = []
	for ancestor in seen:
		if is_same(ancestor, resource):
			return "<cycle>"
	seen.append(resource)
	var parts: Array[String] = []
	for property in resource.get_property_list():
		var name := str(property.name)
		if name == "script" or name.begins_with("resource_"):
			continue
		if not (int(property.usage) & PROPERTY_USAGE_STORAGE):
			continue
		parts.append(name + "=" + _token(resource.get(name), seen))
	seen.pop_back()
	return "res:" + str(resource.get_class()) + "{" + ",".join(parts) + "}"


func _token_callable(callable: Callable, seen = null) -> String:
	if not callable.is_valid():
		return "call:invalid"
	# Bound arguments are tokenized like any other value: an engine connection can bind
	# the node itself, and a raw str() would leak its instance id (Rule 11).
	var bound: Array[String] = []
	for argument in callable.get_bound_arguments():
		bound.append(_token(argument, seen))
	return "call:" + _token_object(callable.get_object(), seen) + ":" + str(callable.get_method()) \
		+ ":[" + ",".join(bound) + "]"


static func _field_display(field: String) -> String:
	for prefix in ["prop:", "var:", "param:"]:
		if field.begins_with(prefix):
			return field.substr(prefix.length())
	return field
