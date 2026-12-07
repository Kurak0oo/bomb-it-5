class_name StateImage extends RefCounted
## An exact in-memory image of a live Godot object graph: a node subtree plus every
## script object reachable from it. `capture` walks the roots depth first (internal
## children are engine-managed and are never touched), stores values compactly with
## aliasing preserved, shares unchanged data with a previous image, and records the
## outgoing signal connections of every node and object.
##
## Storage is deliberately small: a record is one skeleton Array (kind, id, ref, parent,
## index, name, path, flags, script); its props/vars/params/signals are one
## PackedByteArray each, produced with var_to_bytes over an Array of values in a fixed
## name order. The names and flags of a section are its schema, interned once per image
## chain. Unchanged skeletons, schemas, section blobs and pool blobs are shared with the
## previous image, so a keyframe costs tens of kilobytes rather than megabytes.
##
## Values var_to_bytes cannot hold (Objects, Callables, Signals, RIDs), plus every
## by_reference value and keep_keys entry, are replaced by `{"__si_ref__": i}` markers
## into the image's live `refs` Array. Containers reached twice inside one section use
## `{"__si_alias__": n}`; containers reached from more than one section go into the
## image's shared pool as `{"__si_shared__": k}` blobs, decoded once per call.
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

## Skeleton record slots. A record is an Array, not a Dictionary, so an unchanged record
## shared with the previous image costs one slot in `_records`.
const R_KIND := 0
const R_REF := 1
const R_ID := 2
const R_PARENT := 3
const R_INDEX := 4
const R_NAME := 5
const R_PATH := 6
const R_ROOT := 7
const R_DETACHED := 8
const R_SCRIPT := 9
const R_SKIP_CHILDREN := 10

## Section slots in the parallel `_sections` Array: [schema, blob] pairs.
const S_PROPS := 0
const S_VARS := 2
const S_PARAMS := 4
const S_SIGNALS := 6

const _MARK_REF := "__si_ref__"
const _MARK_ALIAS := "__si_alias__"
const _MARK_SHARED := "__si_shared__"
const _MARK_TYPED := "__si_typed__"
const _MARK_ITEMS := "__si_items__"

## The capture's Engine.get_process_frames().
var capture_frame: int = 0
## The report of the last restore() (same shape as its return value).
var last_restore: Dictionary = {}

var _config: Dictionary = {}
var _previous: StateImage = null
var _records: Array = []
var _sections: Array = []
var _refs: Array = []
var _ref_base: int = 0
var _new_refs: Array = []
var _shared_blobs: Array = []
var _shared_refs: Array = []
var _shared_base: int = 0
var _new_shared_refs: Array = []
var _active_pools: Dictionary = {}
var _schema_table: Array = []
var _schema_lookup: Dictionary = {}
var _schema_base: int = 0
var _static_schema: int = -1
var _static_blob = null
var _static_scripts: Array = []
var _detached_index: int = 0
var _stat_nodes: int = 0
var _stat_objects: int = 0
var _stat_values: int = 0
var _stat_shared: int = 0
var _stat_copied: int = 0
var _added_bytes: int = 0
var _skip_children_config: Array = []
var _skip_props_config: Dictionary = {}
var _root_skip_props_config: Array = []
## Per-call cache of path-less texture content tokens, so a texture is read once per
## digest()/diff().
var _texture_tokens: Dictionary = {}

# Transient capture state, cleared by _finish_capture().
var _raw_sections: Array = []
var _pending_sections: Array = []
var _changed_sections: Array = []
var _reached_by_record: Dictionary = {}
var _reuse_record_ids: Dictionary = {}
var _raw_statics: Array = []
var _prev_index_by_id: Dictionary = {}
var _seen_node_by_id: Dictionary = {}
var _seen_object_by_id: Dictionary = {}
var _static_seen: Dictionary = {}
var _static_paths: Dictionary = {}
var _record_shared: Array = []
var _ref_id_index: Dictionary = {}
var _prev_ref_buckets: Dictionary = {}
var _prev_ref_buckets_ready: bool = false
var _walk_buckets: Dictionary = {}
var _all_containers: Array = []
var _pool_buckets: Dictionary = {}


## Capture the subtrees of `roots` and every object they reach. `previous` (optional) is
## the last image of the same roots: unchanged data is shared with it.
static func capture(roots: Array[Node], config: Dictionary, previous: StateImage = null) -> StateImage:
	var image := new()
	image._begin_capture(config, previous)
	for i in roots.size():
		var node := roots[i]
		if not is_instance_valid(node):
			continue
		image._capture_node(node, null, 0, not node.is_inside_tree(), i, "")
	image._collect_and_encode()
	return image


## Put every captured node and object back into its captured state.
func restore(stamp_base: int) -> Dictionary:
	var started := Time.get_ticks_usec()
	var missing: Array[String] = []
	var report: Dictionary = {"missing": missing, "detached": 0, "reparented": 0,
		"props_set": 0, "vars_set": 0, "signals_changed": 0, "msec": 0.0}
	var missing_seen := {}
	var skipped := {}
	var shared_state := {"shared": {}}
	var index_by_id := {}
	var node_ids := {}
	for i in _records.size():
		var record: Array = _records[i]
		var id := int(record[R_ID])
		index_by_id[id] = i
		if String(record[R_KIND]) == "node":
			node_ids[id] = i

	# a. Structure: roots first, then top-down; parents before children.
	for i in _records.size():
		var record: Array = _records[i]
		if String(record[R_KIND]) != "node":
			continue
		var id := int(record[R_ID])
		if not is_instance_valid(record[R_REF]):
			_add_missing(missing, missing_seen, String(record[R_PATH]) + " (freed node)")
			skipped[id] = true
			continue
		if int(record[R_PARENT]) != 0 and skipped.has(int(record[R_PARENT])):
			skipped[id] = true
			continue
		var node: Node = record[R_REF]
		if bool(record[R_ROOT]):
			if bool(record[R_DETACHED]) and node.get_parent() != null:
				node.get_parent().remove_child(node)
				report.reparented += 1
			# A captured tree root is anchored where it was: its own parent is outside
			# the captured subtree and is not part of the image.
		else:
			var target: Node = null
			if int(record[R_PARENT]) != 0:
				var parent_index = index_by_id.get(int(record[R_PARENT]), -1)
				if parent_index >= 0:
					var parent_ref = _records[parent_index][R_REF]
					if is_instance_valid(parent_ref):
						target = parent_ref
			if node.get_parent() != target:
				if node.get_parent() != null:
					node.get_parent().remove_child(node)
				if target != null:
					target.add_child(node)
				report.reparented += 1
		# Live children the image does not know are retired, whatever the node's level.
		# A skip_children_of node's children are outside the image and stay untouched.
		if not bool(record[R_SKIP_CHILDREN]):
			for child in node.get_children(false):
				if not node_ids.has(child.get_instance_id()):
					node.remove_child(child)
					_retire(child, report)
		if not bool(record[R_ROOT]):
			if node.get_parent() != null:
				var last: int = node.get_parent().get_child_count(false) - 1
				var wanted: int = clampi(int(record[R_INDEX]), 0, last)
				if node.get_index(false) != wanted:
					node.get_parent().move_child(node, wanted)

	for i in _records.size():
		var record: Array = _records[i]
		if String(record[R_KIND]) != "node" and not is_instance_valid(record[R_REF]):
			_add_missing(missing, missing_seen, String(record[R_PATH]) + " (freed object)")

	# b. Names.
	for i in _records.size():
		var record: Array = _records[i]
		if String(record[R_KIND]) != "node" or skipped.has(int(record[R_ID])) \
				or not is_instance_valid(record[R_REF]):
			continue
		if String(record[R_REF].name) != String(record[R_NAME]):
			record[R_REF].name = String(record[R_NAME])

	# c. Properties, in captured order. Nodes and plain objects (a built-in class with
	#    storage properties, e.g. RandomNumberGenerator.seed/state) both get them.
	for i in _records.size():
		var record: Array = _records[i]
		var kind := String(record[R_KIND])
		if kind != "node" and kind != "object":
			continue
		if skipped.has(int(record[R_ID])) or not is_instance_valid(record[R_REF]):
			continue
		var object = record[R_REF]
		var decoded := _decode_section(_sections[i], S_PROPS, shared_state)
		var schema: Array = decoded.schema
		var values: Array = decoded.values
		for j in schema.size():
			var desc: Array = schema[j]
			var name := String(desc[0])
			var usage := int(desc[1])
			var cyclic := bool(desc[5])
			var fresh = values[j]
			if not cyclic and _safe_equal(object.get(name), fresh):
				continue
			var old = object.get(name)
			object.set(name, fresh)
			if usage & PROPERTY_USAGE_READ_ONLY:
				_add_missing(missing, missing_seen, String(record[R_PATH]) + "." + name + " (read-only)")
				continue
			# A cyclic value is flagged at capture and never compared with ==.
			if not cyclic and _safe_equal(object.get(name), old) and not _safe_equal(old, fresh):
				_add_missing(missing, missing_seen, String(record[R_PATH]) + "." + name + " (read-only)")
				continue
			report.props_set += 1

	# d. Member vars: every captured var is set so aliasing is rebuilt; no value is read
	#    back. A getter-only var is still reported as read-only.
	for i in _records.size():
		var record: Array = _records[i]
		if String(record[R_KIND]) == "shader" or skipped.has(int(record[R_ID])) \
				or not is_instance_valid(record[R_REF]):
			continue
		var object = record[R_REF]
		var decoded := _decode_section(_sections[i], S_VARS, shared_state)
		var schema: Array = decoded.schema
		var values: Array = decoded.values
		for j in schema.size():
			var desc: Array = schema[j]
			var name := String(desc[0])
			var usage := int(desc[1])
			var stamp := String(desc[2])
			var by_ref := bool(desc[3])
			var read_only := bool(desc[4])
			# By-reference data is opaque in restore too: the stored reference is set
			# directly and never walked.
			var value = values[j]
			if stamp == "rel":
				value = int(values[j]) + stamp_base
			object.set(name, value)
			if usage & PROPERTY_USAGE_READ_ONLY or read_only:
				_add_missing(missing, missing_seen, String(record[R_PATH]) + "." + name + " (read-only)")
				continue
			report.vars_set += 1

	# e. ShaderMaterial parameters.
	for i in _records.size():
		var record: Array = _records[i]
		if String(record[R_KIND]) != "shader" or not is_instance_valid(record[R_REF]):
			continue
		var material: ShaderMaterial = record[R_REF]
		var decoded := _decode_section(_sections[i], S_PARAMS, shared_state)
		var schema: Array = decoded.schema
		var values: Array = decoded.values
		for j in schema.size():
			var desc: Array = schema[j]
			var name := String(desc[0])
			var fresh = values[j]
			if material.get_shader_parameter(name) != fresh:
				material.set_shader_parameter(name, fresh)
				report.props_set += 1

	# f. Signals.
	for i in _records.size():
		var record: Array = _records[i]
		if skipped.has(int(record[R_ID])) or not is_instance_valid(record[R_REF]):
			continue
		var decoded := _decode_section(_sections[i], S_SIGNALS, shared_state)
		_restore_signals(record[R_REF], decoded.schema, decoded.values, report)

	# g. Static vars (frame stamps on them included).
	if _static_blob != null:
		var decoded := _decode_static(shared_state)
		var schema: Array = decoded.schema
		var values: Array = decoded.values
		for j in schema.size():
			var desc: Array = schema[j]
			var script_path := String(desc[0])
			var name := String(desc[1])
			var stamp := String(desc[3])
			var script: Script = _static_scripts[j] if j < _static_scripts.size() else null
			if not is_instance_valid(script):
				_add_missing(missing, missing_seen, "static:" + script_path + " (freed script)")
				continue
			var value = values[j]
			if stamp == "rel":
				value = int(values[j]) + stamp_base
			script.set(name, value)
			report.vars_set += 1

	# h. Frame stamps are already mapped in d/g (relative entries add stamp_base).
	report.msec = (Time.get_ticks_usec() - started) / 1000.0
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


## Bytes this image adds on top of `previous`: the blobs it does not share, 8 per refs
## entry, 64 per skeleton/section slot it does not share, and 64 per interned schema
## field it adds. The slot counts keep the estimate within a factor of 2 of the real
## memory of Godot Arrays, which are much larger than one Variant slot.
func added_bytes() -> int:
	return _added_bytes


## Instance ids of every node record in the image (roots, descendants and detached roots).
func node_ids() -> PackedInt64Array:
	var ids := PackedInt64Array()
	for record in _records:
		if String(record[R_KIND]) == "node":
			ids.append(int(record[R_ID]))
	return ids


## Counts: {"nodes": int, "objects": int, "values": int, "shared": int, "copied": int}.
func stats() -> Dictionary:
	return {"nodes": _stat_nodes, "objects": _stat_objects, "values": _stat_values,
		"shared": _stat_shared, "copied": _stat_copied}


# ---------------------------------------------------------------------------------------
# Capture
# ---------------------------------------------------------------------------------------

func _begin_capture(config: Dictionary, previous: StateImage) -> void:
	_config = config.duplicate(true)
	_skip_children_config = _config.get("skip_children_of", [])
	_skip_props_config = _config.get("skip_props", {})
	_root_skip_props_config = _config.get("root_skip_props", [])
	_previous = previous
	_prev_index_by_id = {}
	if previous != null:
		for i in previous._records.size():
			_prev_index_by_id[int(previous._records[i][R_ID])] = i
		_schema_table = previous._schema_table
		_schema_lookup = previous._schema_lookup
	else:
		_schema_table = []
		_schema_lookup = {}
	_schema_base = _schema_table.size()
	_ref_base = previous._refs.size() if previous != null else 0
	_shared_base = previous._shared_refs.size() if previous != null else 0
	capture_frame = Engine.get_process_frames()
	_records = []
	_sections = []
	_refs = []
	_new_refs = []
	_shared_blobs = []
	_shared_refs = previous._shared_refs if previous != null else []
	_new_shared_refs = []
	_active_pools = {}
	_raw_sections = []
	_raw_statics = []
	_pending_sections = []
	_changed_sections = []
	_reached_by_record = {}
	_reuse_record_ids = {}
	_seen_node_by_id = {}
	_seen_object_by_id = {}
	_static_seen = {}
	_static_paths = {}
	_record_shared = []
	_ref_id_index = {}
	_prev_ref_buckets = {}
	_prev_ref_buckets_ready = false
	if previous != null:
		for i in previous._refs.size():
			var previous_ref = previous._refs[i]
			if typeof(previous_ref) == TYPE_OBJECT and is_instance_valid(previous_ref):
				_ref_id_index[previous_ref.get_instance_id()] = i
	_walk_buckets = {}
	_all_containers = []
	_pool_buckets = {}
	_static_schema = -1
	_static_blob = null
	_static_scripts = []
	_detached_index = 0
	_stat_nodes = 0
	_stat_objects = 0
	_stat_values = 0
	_stat_shared = 0
	_stat_copied = 0
	_added_bytes = 0


func _capture_node(node: Node, parent_record, child_index: int, detached: bool, root_index: int, path_prefix: String) -> Array:
	var id := node.get_instance_id()
	if _seen_node_by_id.has(id):
		return _seen_node_by_id[id]
	var path := ""
	if parent_record == null:
		if detached:
			path = "detached:%d/%s" % [_detached_index, String(node.name)]
			_detached_index += 1
		else:
			path = "%d/%s" % [root_index, String(node.name)]
	else:
		path = path_prefix + "/" + String(node.name)
	var script: Script = node.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	var skip_children := false
	if script != null and not _skip_children_config.is_empty():
		skip_children = _name_in(_skip_children_config, script_path)
	var skeleton: Array = ["node", node, id, 0 if parent_record == null else int(parent_record[R_ID]),
		child_index, String(node.name), path, parent_record == null, detached,
		script_path, skip_children]
	var prev_index := int(_prev_index_by_id.get(id, -1))
	var shared := false
	if prev_index >= 0 and _skeleton_equal(skeleton, _previous._records[prev_index]):
		skeleton = _previous._records[prev_index]
		shared = true
	_records.append(skeleton)
	_record_shared.append(shared)
	_seen_node_by_id[id] = skeleton
	_stat_nodes += 1
	_raw_sections.append(_capture_node_raw(node, script_path, parent_record == null))
	if script != null:
		_note_script(script, script_path)
	if skip_children:
		return skeleton
	var children := node.get_children(false)
	for i in children.size():
		_capture_node(children[i], skeleton, i, detached, root_index, path)
	return skeleton


func _capture_node_raw(node: Node, script_path: String, is_root: bool) -> Array:
	var props: Array = []
	var vars: Array = []
	var signals: Array = []
	_capture_node_props(props, node, script_path, is_root)
	_capture_member_vars(vars, node, script_path)
	_capture_signals(signals, node)
	return [props, vars, null, signals]


func _capture_node_props(props: Array, node: Node, script_path: String, is_root: bool) -> void:
	var cache := _property_cache_for(node)
	var node_class := String(node.get_class())
	var meta_names: Array[String] = []
	for meta_name in node.get_meta_list():
		meta_names.append("metadata/" + String(meta_name))
	var filtering := not _skip_props_config.is_empty() or (is_root and not _root_skip_props_config.is_empty())
	for property in cache.props:
		var name := String(property.name)
		if name == "script" or name.begins_with("metadata/"):
			# Metadata lives on the instance, not the (class, script) cache: it is
			# added from get_meta_list() below for this node only.
			continue
		if filtering and _prop_skipped(node_class, name, is_root):
			continue
		props.append([name, node.get(name), int(property.usage), "", false, false])
	for name in meta_names:
		if filtering and _prop_skipped(node_class, name, is_root):
			continue
		props.append([name, node.get(name), PROPERTY_USAGE_STORAGE, "", false, false])


func _capture_member_vars(vars: Array, object: Object, script_path: String) -> void:
	var cache := _property_cache_for(object)
	for property in cache.vars:
		var name := String(property.name)
		if _has_config_name("skip_vars", script_path, name) or _has_config_name("skip_vars", "*", name):
			continue
		var value = object.get(name)
		var stamp := ""
		if _name_in(_config.get("frame_stamps", {}).get(script_path, []), name) \
				and typeof(value) == TYPE_INT:
			if int(value) > 0:
				value = int(value) - capture_frame
				stamp = "rel"
			else:
				stamp = "raw"
		var by_ref := _has_config_name("by_reference", script_path, name)
		var read_only: bool = (cache.getter_only as Dictionary).has(name)
		vars.append([name, value, int(property.usage), stamp, by_ref, read_only])


func _capture_shader(params: Array, material: ShaderMaterial) -> void:
	var shader := material.shader
	if shader == null:
		return
	for uniform in shader.get_shader_uniform_list():
		var name := str(uniform.get("name", ""))
		if name.is_empty():
			continue
		params.append([name, material.get_shader_parameter(name), 0, "", false, false])


func _capture_signals(signals: Array, object: Object) -> void:
	for signal_info in object.get_signal_list():
		var name := str(signal_info.get("name", ""))
		if name.is_empty():
			continue
		for connection in object.get_signal_connection_list(name):
			signals.append([name, connection.get("callable"), int(connection.get("flags", 0))])


func _capture_object(object: Object, path: String) -> Array:
	var id := object.get_instance_id()
	var script: Script = object.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	var kind := "shader" if object is ShaderMaterial else "object"
	var skeleton: Array = [kind, object, id, 0, 0, "", path, false, false, script_path, false]
	var prev_index := int(_prev_index_by_id.get(id, -1))
	var shared := false
	if prev_index >= 0 and _skeleton_equal(skeleton, _previous._records[prev_index]):
		skeleton = _previous._records[prev_index]
		shared = true
	_records.append(skeleton)
	_record_shared.append(shared)
	_seen_object_by_id[id] = skeleton
	_stat_objects += 1
	var props: Array = []
	var vars: Array = []
	var params: Array = []
	var signals: Array = []
	if kind == "shader":
		_capture_shader(params, object)
	else:
		for property in _property_cache_for(object).props:
			var name := String(property.name)
			if name == "script":
				continue
			props.append([name, object.get(name), int(property.usage), "", false, false])
		_capture_member_vars(vars, object, script_path)
	_capture_signals(signals, object)
	_raw_sections.append([props, vars, params, signals])
	if script != null:
		_note_script(script, script_path)
	return skeleton


func _skeleton_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if i == R_REF:
			if not is_same(a[i], b[i]):
				return false
		elif typeof(a[i]) == TYPE_STRING or typeof(b[i]) == TYPE_STRING:
			if String(a[i]) != String(b[i]):
				return false
		elif a[i] != b[i]:
			return false
	return true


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
		var value = script.get(key)
		var stamp := ""
		if _name_in(_config.get("frame_stamps", {}).get(script_path, []), key) \
				and typeof(value) == TYPE_INT:
			if int(value) > 0:
				value = int(value) - capture_frame
				stamp = "rel"
			else:
				stamp = "raw"
		var by_ref := _has_config_name("by_reference", script_path, key)
		_raw_statics.append([script, script_path, key, "static:" + script_path + "." + key,
			value, int(static_names[key]), stamp, by_ref, false])


func _collect_and_encode() -> void:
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

	# Match every section against the previous image first. Only changed sections are
	# walked for object/container identities; unchanged sections reuse the previous blob
	# and the identities the previous image already recorded.
	_pending_sections = []
	_changed_sections = []
	var record_index := 0
	while record_index < _records.size():
		if record_index >= _pending_sections.size():
			_prematch_record(record_index)
		var raw: Array = _raw_sections[record_index]
		var record: Array = _records[record_index]
		var changed: Array = _changed_sections[record_index]
		var has_changed := false
		for section_id in 4:
			if bool(changed[section_id]):
				has_changed = true
				break
		var reached: Array = _reached_by_record.get(int(record[R_ID]), [])
		if has_changed:
			reached = (reached as Array).duplicate()
			for section_id in 4:
				if not bool(changed[section_id]) or section_id == 3:
					continue
				var fields = raw[section_id]
				_walk_fields(fields, record_index * 4 + section_id, String(record[R_PATH]),
					section_id, String(record[R_SCRIPT]), reached)
			if not reached.is_empty():
				_reached_by_record[int(record[R_ID])] = reached
		for reached_id in reached:
			_reuse_record_ids[int(reached_id)] = true
		record_index += 1
	var appended := 0
	while appended < _records.size():
		appended = _records.size()
		if _reuse_record_ids.is_empty():
			break
		_append_reused_records()
		var next := appended
		while next < _records.size():
			if next >= _pending_sections.size():
				_prematch_record(next)
			var record2: Array = _records[next]
			var raw2: Array = _raw_sections[next]
			var changed2: Array = _changed_sections[next]
			var has_changed2 := false
			for section_id in 4:
				if bool(changed2[section_id]):
					has_changed2 = true
					break
			var reached2: Array = _reached_by_record.get(int(record2[R_ID]), [])
			if has_changed2:
				reached2 = (reached2 as Array).duplicate()
				for section_id in 4:
					if not bool(changed2[section_id]) or section_id == 3:
						continue
					_walk_fields(raw2[section_id], next * 4 + section_id, String(record2[R_PATH]),
						section_id, String(record2[R_SCRIPT]), reached2)
				if not reached2.is_empty():
					_reached_by_record[int(record2[R_ID])] = reached2
			for reached_id in reached2:
				_reuse_record_ids[int(reached_id)] = true
			next += 1
	_walk_statics()
	_assign_pools()

	# Encode the shared pool first, then every record's changed sections, then statics.
	_shared_blobs = []
	for k in _shared_refs.size():
		_shared_blobs.append(_encode_pool(k))
	if _previous != null and _new_shared_refs.is_empty() \
			and _shared_blobs.size() == _previous._shared_blobs.size():
		var pools_same := true
		for k in _shared_blobs.size():
			if not is_same(_shared_blobs[k], _previous._shared_blobs[k]):
				pools_same = false
				break
		if pools_same:
			_shared_blobs = _previous._shared_blobs
	for i in _records.size():
		_sections.append(_encode_record_sections(i))
	_encode_statics()

	_share_with_previous()
	_finish_capture()


func _prematch_record(index: int) -> void:
	var record: Array = _records[index]
	var raw: Array = _raw_sections[index]
	var prev_index := int(_prev_index_by_id.get(int(record[R_ID]), -1))
	var prev_entry = null
	if prev_index >= 0 and _previous != null and prev_index < _previous._sections.size():
		prev_entry = _previous._sections[prev_index]
	var pending: Array = [-1, null, -1, null, -1, null, -1, null]
	var changed: Array = [false, false, false, false]
	var any_reused := false
	for section_id in 4:
		var fields = raw[section_id]
		if fields == null or (fields as Array).is_empty():
			continue
		var matches := false
		if prev_entry != null:
			if section_id == 3:
				matches = _signals_match_previous(fields, prev_entry)
			else:
				matches = _section_matches_previous(fields, section_id, record, prev_entry)
		if matches:
			any_reused = true
			var slot := section_id * 2
			pending[slot] = prev_entry[slot]
			pending[slot + 1] = prev_entry[slot + 1]
			_stat_values += (fields as Array).size()
			_stat_shared += (fields as Array).size()
		else:
			changed[section_id] = true
	_pending_sections.append(pending)
	_changed_sections.append(changed)
	if any_reused and _previous != null:
		var record_id := int(record[R_ID])
		var previous_reached = _previous._reached_by_record.get(record_id, [])
		if not (previous_reached as Array).is_empty():
			_reached_by_record[record_id] = previous_reached
			for reached_id in previous_reached:
				_reuse_record_ids[int(reached_id)] = true


func _note_reached(value: Variant, reached: Array) -> void:
	if value == null or not is_instance_valid(value):
		return
	if value is Node:
		var node: Node = value
		if node.is_inside_tree():
			return
	var id := (value as Object).get_instance_id()
	if _seen_object_by_id.has(id) or _seen_node_by_id.has(id):
		if not reached.has(id):
			reached.append(id)


func _append_reused_records() -> void:
	if _previous == null:
		return
	for id_key in _reuse_record_ids:
		var id := int(id_key)
		if _seen_object_by_id.has(id) or _seen_node_by_id.has(id):
			continue
		var previous_index := int(_prev_index_by_id.get(id, -1))
		if previous_index < 0:
			continue
		var previous_record: Array = _previous._records[previous_index]
		var ref = previous_record[R_REF]
		if not is_instance_valid(ref):
			continue
		if String(previous_record[R_KIND]) == "node":
			var node: Node = ref
			var skeleton: Array = previous_record
			_records.append(skeleton)
			_record_shared.append(true)
			_seen_node_by_id[id] = skeleton
			_stat_nodes += 1
			_raw_sections.append(_capture_node_raw(node, String(skeleton[R_SCRIPT]), false))
		else:
			_capture_object(ref, String(previous_record[R_PATH]))


func _walk_fields(fields: Array, section_key: int, record_path: String, section_id: int, script_path: String, reached: Array) -> void:
	for field in fields:
		if bool(field[4]):
			continue
		var name := String(field[0])
		var keep: Array = _keep_keys(script_path, name) if section_id == 1 else []
		_walk_value(field[1], _field_path(record_path, section_id, name), _kept_set(keep), section_key, reached)


func _walk_statics() -> void:
	if _raw_statics.is_empty():
		return
	var section_key := 0x7FFF0000
	for static_entry in _raw_statics:
		if bool(static_entry[7]):
			continue
		_walk_value(static_entry[4], String(static_entry[3]), null, section_key, [])


func _walk_value(value: Variant, path: String, kept: Variant, section_key: int, reached: Array) -> void:
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		var before := _records.size()
		_reach_object(value, path)
		for k in range(before, _records.size()):
			var new_id := int(_records[k][R_ID])
			if not reached.has(new_id):
				reached.append(new_id)
		_note_reached(value, reached)
		return
	if kind == TYPE_ARRAY:
		if not _walk_container(value, section_key):
			return
		for item in value:
			_walk_value(item, path, kept, section_key, reached)
		return
	if kind == TYPE_DICTIONARY:
		if not _walk_container(value, section_key):
			return
		for key in value:
			if typeof(key) == TYPE_OBJECT:
				_reach_object(key, path)
				_note_reached(key, reached)
			if typeof(key) == TYPE_ARRAY or typeof(key) == TYPE_DICTIONARY:
				continue
			if kept != null and (kept as Dictionary).has(key):
				continue
			_walk_value(value[key], path + "[" + str(key) + "]", kept, section_key, reached)
		return
	# Packed arrays, scalars, Callable/Signal/RID: nothing to reach.


## Returns true the first time this container is seen; marks it shared when a later
## section reaches the same instance.
func _walk_container(value: Variant, section_key: int) -> bool:
	var key := _hash_key(value)
	var bucket: Array = _walk_buckets.get(key, [])
	for entry in bucket:
		if is_same(entry[0], value):
			if int(entry[1]) != section_key:
				entry[2] = true
			return false
	var entry := [value, section_key, false]
	bucket.append(entry)
	_walk_buckets[key] = bucket
	_all_containers.append(entry)
	return true


func _assign_pools() -> void:
	_pool_buckets = {}
	if _previous != null:
		for k in _previous._shared_refs.size():
			_add_pool_bucket(_previous._shared_refs[k], k)
	_new_shared_refs = []
	_active_pools = {}
	for entry in _all_containers:
		if not bool(entry[2]):
			continue
		var existing := _pool_index(entry[0])
		if existing >= 0:
			_active_pools[existing] = true
			continue
		var index := _shared_base + _new_shared_refs.size()
		_new_shared_refs.append(entry[0])
		_active_pools[index] = true
		_add_pool_bucket(entry[0], index)
	if _previous == null or not _new_shared_refs.is_empty():
		_shared_refs = (_previous._shared_refs if _previous != null else []) + _new_shared_refs


func _add_pool_bucket(container: Variant, index: int) -> void:
	var key := _hash_key(container)
	var bucket: Array = _pool_buckets.get(key, [])
	bucket.append([container, index])
	_pool_buckets[key] = bucket


func _reach_object(object: Object, path: String) -> void:
	if object == null or not is_instance_valid(object):
		return
	if object is Node:
		var node: Node = object
		if node.is_inside_tree() or _seen_node_by_id.has(node.get_instance_id()):
			return
		# A value can reach a child before its detached parent is walked. Ascend to the
		# topmost non-tree ancestor so the child is captured once, inside that subtree.
		var top: Node = node
		while top.get_parent() != null and not top.get_parent().is_inside_tree():
			var parent: Node = top.get_parent()
			if _seen_node_by_id.has(parent.get_instance_id()):
				return
			top = parent
		if _seen_node_by_id.has(top.get_instance_id()):
			return
		_capture_node(top, null, 0, true, -1, "")
		return
	if _seen_object_by_id.has(object.get_instance_id()):
		return
	if object is Resource and not object is ShaderMaterial:
		# Textures, Images, Fonts, AudioStreams, Scripts, PackedScenes and ordinary
		# Materials are immutable references: no record, no copy, no walk (Rule 2d).
		return
	_capture_object(object, path)


# ---------------------------------------------------------------------------------------
# Encoding
# ---------------------------------------------------------------------------------------

func _new_encode_ctx() -> Dictionary:
	return {"aliases": [], "seen": {}, "stack": [], "stack_entries": [],
		"field_cycle": false, "refs_used": {}, "pools_used": {}}


func _local_entry(value: Variant, ctx: Dictionary) -> Variant:
	var key := _hash_key(value)
	var bucket: Array = ctx.seen.get(key, [])
	for entry in bucket:
		if is_same(entry[0], value):
			return entry
	return null


func _register_local(value: Variant, ctx: Dictionary) -> Array:
	var entry := [value, (ctx.aliases as Array).size(), false]
	(ctx.aliases as Array).append(value)
	var key := _hash_key(value)
	var bucket: Array = ctx.seen.get(key, [])
	bucket.append(entry)
	ctx.seen[key] = bucket
	return entry


func _pool_index(value: Variant) -> int:
	var key := _hash_key(value)
	var bucket: Array = _pool_buckets.get(key, [])
	for entry in bucket:
		if is_same(entry[0], value):
			return int(entry[1])
	return -1


func _encode_value(value: Variant, ctx: Dictionary, kept: Variant, path: String = "") -> Variant:
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		if value == null:
			return null
		return _encode_ref(value, ctx)
	if kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
		return _encode_ref(value, ctx)
	if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
		var entry = _local_entry(value, ctx)
		if entry != null:
			if _entry_in_stack(entry, ctx):
				_mark_cycle(ctx)
			elif bool(entry[2]):
				ctx.field_cycle = true
			return {_MARK_ALIAS: int(entry[1])}
		var pool := _pool_index(value)
		if pool >= 0:
			ctx.pools_used[pool] = true
			return {_MARK_SHARED: pool}
		entry = _register_local(value, ctx)
		(ctx.stack as Array).append(value)
		(ctx.stack_entries as Array).append(entry)
		var encoded
		if kind == TYPE_ARRAY:
			encoded = _encode_array_body(value, ctx, kept)
		else:
			encoded = _encode_dict_body(value, ctx, kept)
		(ctx.stack as Array).pop_back()
		(ctx.stack_entries as Array).pop_back()
		return encoded
	if kind in _PACKED_TYPES:
		return value
	return value


func _entry_in_stack(entry: Array, ctx: Dictionary) -> bool:
	for stacked in ctx.stack_entries:
		if is_same(stacked, entry):
			return true
	return false


func _mark_cycle(ctx: Dictionary) -> void:
	ctx.field_cycle = true
	for entry in ctx.stack_entries:
		entry[2] = true


func _encode_array_body(source: Array, ctx: Dictionary, kept: Variant) -> Variant:
	if source.is_typed():
		var meta: Array = [source.get_typed_builtin(), String(source.get_typed_class_name())]
		var script = source.get_typed_script()
		meta.append(_encode_ref(script, ctx) if script != null else null)
		var items: Array = []
		for item in source:
			items.append(_encode_value(item, ctx, kept))
		return {_MARK_TYPED: meta, _MARK_ITEMS: items}
	var out: Array = []
	for item in source:
		out.append(_encode_value(item, ctx, kept))
	return out


func _encode_dict_body(source: Dictionary, ctx: Dictionary, kept: Variant) -> Dictionary:
	var out: Dictionary = {}
	for key in source:
		var key_kind := typeof(key)
		var encoded_key
		if key_kind == TYPE_OBJECT and key == null:
			encoded_key = null
		elif key_kind == TYPE_OBJECT or key_kind == TYPE_CALLABLE or key_kind == TYPE_SIGNAL \
				or key_kind == TYPE_RID:
			encoded_key = _encode_ref(key, ctx)
		elif key_kind == TYPE_ARRAY or key_kind == TYPE_DICTIONARY:
			# The old store kept container keys live and never walked them; keep that.
			encoded_key = _encode_ref(key, ctx)
		else:
			encoded_key = key
		if kept != null and (kept as Dictionary).has(key):
			out[encoded_key] = _encode_ref(source[key], ctx)
		else:
			out[encoded_key] = _encode_value(source[key], ctx, kept)
	return out


func _encode_ref(value: Variant, ctx: Dictionary) -> Variant:
	if value == null:
		return null
	var index := _ref_index(value)
	ctx.refs_used[index] = true
	return {_MARK_REF: index}


func _ref_index(value: Variant) -> int:
	if value == null:
		return -1
	if typeof(value) == TYPE_OBJECT and is_instance_valid(value):
		var id: int = (value as Object).get_instance_id()
		if _ref_id_index.has(id):
			return int(_ref_id_index[id])
		var index := _ref_base + _new_refs.size()
		_new_refs.append(value)
		_ref_id_index[id] = index
		return index
	# A kept value already in the previous image keeps its ref slot, so unchanged
	# stanzas keep byte-identical markers.
	_ensure_prev_ref_buckets()
	var key := _hash_key(value)
	var bucket: Array = _prev_ref_buckets.get(key, [])
	for pair in bucket:
		if _same_ref(pair[0], value):
			return int(pair[1])
	var index := _ref_base + _new_refs.size()
	_new_refs.append(value)
	return index


func _ensure_prev_ref_buckets() -> void:
	if _prev_ref_buckets_ready:
		return
	_prev_ref_buckets_ready = true
	if _previous == null:
		return
	for i in _previous._refs.size():
		var previous_ref = _previous._refs[i]
		var ref_key := _hash_key(previous_ref)
		var ref_bucket: Array = _prev_ref_buckets.get(ref_key, [])
		ref_bucket.append([previous_ref, i])
		_prev_ref_buckets[ref_key] = ref_bucket


func _ref_at(index: int) -> Variant:
	if index < _ref_base:
		return _previous._refs[index]
	return _new_refs[index - _ref_base]



func _encode_pool(k: int) -> PackedByteArray:
	var container = _shared_refs[k]
	var ctx := _new_encode_ctx()
	var encoded
	var entry := _register_local(container, ctx)
	(ctx.stack as Array).append(container)
	(ctx.stack_entries as Array).append(entry)
	if typeof(container) == TYPE_ARRAY:
		encoded = _encode_array_body(container, ctx, null)
	else:
		encoded = _encode_dict_body(container, ctx, null)
	(ctx.stack as Array).pop_back()
	(ctx.stack_entries as Array).pop_back()
	var blob: PackedByteArray = var_to_bytes(encoded)
	if _previous != null and k < _previous._shared_blobs.size() \
			and k < _previous._shared_refs.size():
		var previous_blob = _previous._shared_blobs[k]
		# A previous pool entry no longer reached by the live graph is a stale snapshot:
		# sections reused from the previous image still point at it, so keep its bytes.
		if not _active_pools.has(k):
			return previous_blob
		if is_same(_previous._shared_refs[k], container) and previous_blob != null \
				and previous_blob == blob and _ctx_reusable(ctx, _previous):
			return previous_blob
	_added_bytes += blob.size()
	return blob


func _encode_record_sections(index: int) -> Array:
	var record: Array = _records[index]
	var raw: Array = _raw_sections[index]
	var sections: Array = _pending_sections[index]
	var changed: Array = _changed_sections[index]
	for section_id in 4:
		if not bool(changed[section_id]):
			continue
		var fields = raw[section_id]
		var part := _encode_section(fields, section_id, record, null)
		var slot := section_id * 2
		sections[slot] = part[0]
		sections[slot + 1] = part[1]
	var prev_index := int(_prev_index_by_id.get(int(record[R_ID]), -1))
	if prev_index >= 0 and _previous != null and prev_index < _previous._sections.size() \
			and _section_entry_equal(sections, _previous._sections[prev_index]):
		return _previous._sections[prev_index]
	return sections


func _section_entry_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if i % 2 == 0:
			if int(a[i]) != int(b[i]):
				return false
		elif not is_same(a[i], b[i]):
			return false
	return true


## True when every live field still equals what the previous image stored, so the
## previous section blob can be reused without encoding this section at all.
func _section_matches_previous(fields: Array, section_id: int, record: Array, previous_entry: Array) -> bool:
	var slot := section_id * 2
	var schema_index := int(previous_entry[slot])
	if schema_index < 0 or previous_entry[slot + 1] == null:
		return false
	if previous_entry[slot + 1] is PackedByteArray and (previous_entry[slot + 1] as PackedByteArray).is_empty():
		return fields.is_empty()
	var previous_schema: Array = _previous._schema_table[schema_index]
	if previous_schema.size() != fields.size():
		return false
	for j in fields.size():
		var field: Array = fields[j]
		var desc: Array = previous_schema[j]
		if bool(desc[5]):
			return false
		if String(field[0]) != String(desc[0]) or int(field[2]) != int(desc[1]) \
				or String(field[3]) != String(desc[2]) or bool(field[4]) != bool(desc[3]) \
				or bool(field[5]) != bool(desc[4]):
			return false
	# Fast path: a section of scalars and references can be compared straight against
	# the decoded bytes, without materialising any container.
	var encoded = bytes_to_var(previous_entry[slot + 1])
	if (encoded as Array).size() != fields.size():
		return false
	var complex := false
	for j in fields.size():
		var field: Array = fields[j]
		var live = field[1]
		if bool(field[4]):
			if not _encoded_ref_same(live, encoded[j]):
				return false
			continue
		var kind := typeof(live)
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			complex = true
			break
		if kind == TYPE_OBJECT or kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
			if not _encoded_ref_same(live, encoded[j]):
				return false
		elif not _encoded_scalar_same(live, encoded[j]):
			return false
	if not complex:
		return true
	var ctx := {"aliases": [], "shared": {}}
	var script_path := String(record[R_SCRIPT])
	for j in fields.size():
		var field: Array = fields[j]
		if bool(field[4]):
			if not _encoded_ref_same(field[1], encoded[j]):
				return false
			continue
		var keep: Array = _keep_keys(script_path, String(field[0])) if section_id == 1 else []
		if not _encoded_deep_equal(field[1], encoded[j], _kept_set(keep), ctx):
			return false
	return true


## Compare a live value with a previous section's encoded value without materialising
## containers. Containers register in pre-order in `ctx.aliases`, exactly as the encoder
## numbered them, so alias/shared markers compare the right live instances.
func _encoded_deep_equal(live: Variant, encoded: Variant, kept: Variant, ctx: Dictionary) -> bool:
	if encoded is Dictionary:
		var marker: Dictionary = encoded
		if marker.size() == 1:
			if marker.has(_MARK_REF):
				return _encoded_ref_same(live, marker)
			if marker.has(_MARK_ALIAS):
				var alias := int(marker[_MARK_ALIAS])
				if alias < 0 or alias >= (ctx.aliases as Array).size():
					return false
				return _container_same(live, ctx.aliases[alias])
			if marker.has(_MARK_SHARED):
				return _encoded_pool_equal(live, int(marker[_MARK_SHARED]), ctx.shared)
		if marker.has(_MARK_TYPED):
			if typeof(live) != TYPE_ARRAY or not (live as Array).is_typed():
				return false
			var meta: Array = marker[_MARK_TYPED]
			var live_typed: Array = live
			if live_typed.get_typed_builtin() != int(meta[0]) \
					or String(live_typed.get_typed_class_name()) != String(meta[1]):
				return false
			(ctx.aliases as Array).append(live_typed)
			var items: Array = marker[_MARK_ITEMS]
			if live_typed.size() != items.size():
				return false
			for i in items.size():
				if not _encoded_deep_equal(live_typed[i], items[i], kept, ctx):
					return false
			return true
		if typeof(live) != TYPE_DICTIONARY:
			return false
		var live_dict: Dictionary = live
		if live_dict.size() != (encoded as Dictionary).size():
			return false
		(ctx.aliases as Array).append(live_dict)
		for encoded_key in encoded:
			var live_key = _encoded_key_value(encoded_key)
			if not live_dict.has(live_key):
				return false
			if kept != null and (kept as Dictionary).has(live_key):
				if not _encoded_ref_same(live_dict[live_key], (encoded as Dictionary)[encoded_key]):
					return false
			elif not _encoded_deep_equal(live_dict[live_key], (encoded as Dictionary)[encoded_key], kept, ctx):
				return false
		return true
	if encoded is Array:
		if typeof(live) != TYPE_ARRAY:
			return false
		var live_array: Array = live
		var encoded_array: Array = encoded
		if live_array.is_typed() or live_array.size() != encoded_array.size():
			return false
		(ctx.aliases as Array).append(live_array)
		for i in encoded_array.size():
			if not _encoded_deep_equal(live_array[i], encoded_array[i], kept, ctx):
				return false
		return true
	if typeof(live) == TYPE_OBJECT or typeof(live) == TYPE_CALLABLE \
			or typeof(live) == TYPE_SIGNAL or typeof(live) == TYPE_RID:
		return _encoded_ref_same(live, encoded)
	return _encoded_scalar_same(live, encoded)


func _encoded_key_value(encoded_key: Variant) -> Variant:
	if encoded_key is Dictionary:
		var marker: Dictionary = encoded_key
		if marker.size() == 1 and marker.has(_MARK_REF):
			var index := int(marker[_MARK_REF])
			if index >= 0 and index < _previous._refs.size():
				return _previous._refs[index]
	return encoded_key


func _container_same(live: Variant, previous_live: Variant) -> bool:
	if live is Array or live is Dictionary:
		return is_same(live, previous_live)
	return live == previous_live


func _encoded_pool_equal(live: Variant, k: int, shared: Dictionary) -> bool:
	if shared.has(k):
		return _container_same(live, shared[k])
	if k < 0 or k >= _previous._shared_blobs.size():
		return false
	shared[k] = live
	var decoded = bytes_to_var(_previous._shared_blobs[k])
	var local := {"aliases": [], "shared": shared}
	return _encoded_deep_equal(live, decoded, null, local)


func _encoded_ref_same(live: Variant, encoded: Variant) -> bool:
	if live == null:
		return encoded == null
	if typeof(encoded) != TYPE_DICTIONARY:
		return false
	var marker: Dictionary = encoded
	if marker.size() != 1 or not marker.has(_MARK_REF):
		return false
	var index := int(marker[_MARK_REF])
	if index < 0 or index >= _previous._refs.size():
		return false
	return _same_ref(_previous._refs[index], live)


func _encoded_scalar_same(live: Variant, encoded: Variant) -> bool:
	if live == null:
		return encoded == null
	if typeof(live) != typeof(encoded):
		return false
	# A packed array is a value, not a reference.
	return live == encoded


func _signals_match_previous(fields: Array, previous_entry: Array) -> bool:
	var schema_index := int(previous_entry[S_SIGNALS])
	if schema_index < 0 or previous_entry[S_SIGNALS + 1] == null:
		return fields.is_empty()
	var previous_schema: Array = _previous._schema_table[schema_index]
	if previous_schema.size() != fields.size():
		return false
	for j in fields.size():
		var desc: Array = previous_schema[j]
		if String(fields[j][0]) != String(desc[0]) or int(fields[j][2]) != int(desc[1]):
			return false
	var decoded := _decode_previous_section(previous_entry, S_SIGNALS)
	for j in fields.size():
		if not (fields[j][1] == decoded.values[j]):
			return false
	return true


func _decode_previous_section(previous_entry: Array, section_id: int) -> Dictionary:
	var saved_schema := _schema_table
	var saved_refs := _refs
	var saved_blobs := _shared_blobs
	_schema_table = _previous._schema_table
	_refs = _previous._refs
	_shared_blobs = _previous._shared_blobs
	var decoded := _decode_section(previous_entry, section_id, {"shared": {}})
	_schema_table = saved_schema
	_refs = saved_refs
	_shared_blobs = saved_blobs
	return decoded


func _encode_section(fields: Array, section_id: int, record: Array, previous_entry) -> Array:
	if section_id == 3:
		return _encode_signals(fields, previous_entry)
	var slot := section_id * 2
	if previous_entry != null and _section_matches_previous(fields, section_id, record, previous_entry):
		var previous_schema := int(previous_entry[slot])
		if previous_schema >= 0 and previous_entry[slot + 1] != null:
			_stat_values += fields.size()
			_stat_shared += fields.size()
			return [previous_schema, previous_entry[slot + 1]]
	var previous_blob = previous_entry[slot + 1] if previous_entry != null else null
	var schema: Array = []
	var encoded: Array = []
	var ctx := _new_encode_ctx()
	var script_path := String(record[R_SCRIPT])
	for field in fields:
		var name := String(field[0])
		var stamp := String(field[3])
		var by_ref := bool(field[4])
		var read_only := bool(field[5])
		var cycle := false
		var value_encoded
		if by_ref:
			value_encoded = _encode_ref(field[1], ctx)
		else:
			ctx.field_cycle = false
			var keep: Array = _keep_keys(script_path, name) if section_id == 1 else []
			value_encoded = _encode_value(field[1], ctx, _kept_set(keep))
			cycle = bool(ctx.field_cycle)
		schema.append([name, int(field[2]), stamp, by_ref, read_only, cycle])
		encoded.append(value_encoded)
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = var_to_bytes(encoded)
	var reused := false
	if previous_blob != null and previous_blob == blob and _ctx_reusable(ctx, _previous):
		blob = previous_blob
		reused = true
	else:
		_added_bytes += blob.size()
	_stat_values += fields.size()
	if reused:
		_stat_shared += fields.size()
	else:
		_stat_copied += fields.size()
	return [schema_index, blob]


func _encode_signals(fields: Array, previous_entry) -> Array:
	if previous_entry != null and _signals_match_previous(fields, previous_entry):
		_stat_values += fields.size()
		_stat_shared += fields.size()
		return [int(previous_entry[S_SIGNALS]), previous_entry[S_SIGNALS + 1]]
	var previous_blob = previous_entry[S_SIGNALS + 1] if previous_entry != null else null
	var schema: Array = []
	var encoded: Array = []
	var ctx := _new_encode_ctx()
	for connection in fields:
		schema.append([String(connection[0]), int(connection[2])])
		encoded.append(_encode_ref(connection[1], ctx))
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = var_to_bytes(encoded)
	var reused := false
	if previous_blob != null and previous_blob == blob and _ctx_reusable(ctx, _previous):
		blob = previous_blob
		reused = true
	else:
		_added_bytes += blob.size()
	_stat_values += fields.size()
	if reused:
		_stat_shared += fields.size()
	else:
		_stat_copied += fields.size()
	return [schema_index, blob]


func _encode_statics() -> void:
	if _raw_statics.is_empty():
		_static_schema = -1
		_static_blob = null
		_static_scripts = []
		return
	var schema: Array = []
	var encoded: Array = []
	var scripts: Array = []
	var ctx := _new_encode_ctx()
	for static_entry in _raw_statics:
		var name := String(static_entry[2])
		var stamp := String(static_entry[6])
		var by_ref := bool(static_entry[7])
		var cycle := false
		var value_encoded
		if by_ref:
			value_encoded = _encode_ref(static_entry[4], ctx)
		else:
			ctx.field_cycle = false
			value_encoded = _encode_value(static_entry[4], ctx, null)
			cycle = bool(ctx.field_cycle)
		schema.append([String(static_entry[1]), name, int(static_entry[5]), stamp, by_ref, false, cycle])
		encoded.append(value_encoded)
		scripts.append(static_entry[0])
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = var_to_bytes(encoded)
	if _previous != null and _previous._static_blob != null \
			and _previous._static_blob == blob and _ctx_reusable(ctx, _previous):
		blob = _previous._static_blob
	else:
		_added_bytes += blob.size()
	_static_schema = schema_index
	_static_blob = blob
	_static_scripts = scripts
	_stat_values += _raw_statics.size()
	if _previous != null and _previous._static_blob != null and blob == _previous._static_blob:
		_stat_shared += _raw_statics.size()
	else:
		_stat_copied += _raw_statics.size()


func _intern_schema(schema: Array) -> int:
	var found = _schema_lookup.get(schema)
	if found != null:
		return int(found)
	var index := _schema_table.size()
	_schema_table.append(schema)
	_schema_lookup[schema] = index
	# One descriptor Array per field is the schema's real cost (Godot Arrays are far
	# larger than one slot); this keeps added_bytes honest against the benchmark.
	_added_bytes += 64 + schema.size() * 64
	return index


func _ctx_reusable(ctx: Dictionary, previous: StateImage) -> bool:
	if previous == null:
		return false
	for index in ctx.refs_used:
		var i := int(index)
		if i >= previous._refs.size():
			return false
		if not _same_ref(previous._refs[i], _ref_at(i)):
			return false
	for index in ctx.pools_used:
		var k := int(index)
		if k >= _shared_refs.size() or k >= previous._shared_refs.size():
			return false
		if not is_same(previous._shared_refs[k], _shared_refs[k]):
			return false
	return true


func _same_ref(a: Variant, b: Variant) -> bool:
	var kind := typeof(a)
	if kind == TYPE_OBJECT or kind == TYPE_ARRAY or kind == TYPE_DICTIONARY \
			or kind in _PACKED_TYPES:
		return is_same(a, b)
	return is_same(a, b) or a == b


func _share_with_previous() -> void:
	if _previous == null:
		_refs = _new_refs
		_added_bytes += _refs.size() * 8
		for i in _records.size():
			_added_bytes += _records[i].size() * 64
			_added_bytes += 8 * 64
		return
	if _new_refs.is_empty():
		_refs = _previous._refs
	else:
		_refs = _previous._refs + _new_refs
		_added_bytes += _new_refs.size() * 8
	# A record costs 64 bytes unless both its skeleton and its section entry are shared.
	for i in _records.size():
		var skeleton_shared := bool(_record_shared[i])
		var sections_shared := false
		var prev_index := int(_prev_index_by_id.get(int(_records[i][R_ID]), -1))
		if prev_index >= 0 and prev_index < _previous._sections.size():
			sections_shared = is_same(_sections[i], _previous._sections[prev_index])
		if not skeleton_shared:
			_added_bytes += _records[i].size() * 64
		if not sections_shared:
			_added_bytes += 8 * 64
	# The whole arrays are immutable after capture; share them when every slot matches.
	var records_same := false
	if _records.size() == _previous._records.size():
		records_same = true
		for i in _records.size():
			if not is_same(_records[i], _previous._records[i]):
				records_same = false
				break
		if records_same:
			_records = _previous._records
	if records_same and _sections.size() == _previous._sections.size():
		var sections_same := true
		for i in _sections.size():
			if not is_same(_sections[i], _previous._sections[i]):
				sections_same = false
				break
		if sections_same:
			_sections = _previous._sections


func _finish_capture() -> void:
	_previous = null
	_prev_index_by_id = {}
	_raw_sections = []
	_raw_statics = []
	_pending_sections = []
	_changed_sections = []
	_reuse_record_ids = {}
	_seen_node_by_id = {}
	_seen_object_by_id = {}
	_static_seen = {}
	_static_paths = {}
	_record_shared = []
	_ref_id_index = {}
	_prev_ref_buckets = {}
	_prev_ref_buckets_ready = false
	_walk_buckets = {}
	_all_containers = []
	_pool_buckets = {}
	_active_pools = {}


# ---------------------------------------------------------------------------------------
# Decoding (restore, digest/diff, and the test probes)
# ---------------------------------------------------------------------------------------

func _decode_section(entry: Array, section_id: int, shared_state: Dictionary) -> Dictionary:
	var schema_index := int(entry[section_id])
	var blob = entry[section_id + 1]
	if schema_index < 0 or blob == null:
		return {"schema": [], "values": []}
	var schema: Array = _schema_table[schema_index]
	var encoded = bytes_to_var(blob)
	var ctx := {"aliases": [], "shared": shared_state.shared}
	var values: Array = []
	for value in encoded:
		values.append(_materialize_value(value, ctx))
	return {"schema": schema, "values": values}


func _decode_static(shared_state: Dictionary) -> Dictionary:
	if _static_blob == null or _static_schema < 0:
		return {"schema": [], "values": []}
	var schema: Array = _schema_table[_static_schema]
	var encoded = bytes_to_var(_static_blob)
	var ctx := {"aliases": [], "shared": shared_state.shared}
	var values: Array = []
	for value in encoded:
		values.append(_materialize_value(value, ctx))
	return {"schema": schema, "values": values}


func _materialize_value(value: Variant, ctx: Dictionary) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_DICTIONARY:
		var dict: Dictionary = value
		if dict.size() == 1:
			if dict.has(_MARK_REF):
				var ref_index := int(dict[_MARK_REF])
				return _refs[ref_index] if ref_index >= 0 and ref_index < _refs.size() else null
			if dict.has(_MARK_ALIAS):
				var alias := int(dict[_MARK_ALIAS])
				return ctx.aliases[alias] if alias >= 0 and alias < (ctx.aliases as Array).size() else null
			if dict.has(_MARK_SHARED):
				return _materialize_shared(int(dict[_MARK_SHARED]), ctx)
		if dict.has(_MARK_TYPED):
			var typed := _make_typed_empty(dict, ctx)
			(ctx.aliases as Array).append(typed)
			for item in dict[_MARK_ITEMS]:
				typed.append(_materialize_value(item, ctx))
			return typed
		var out: Dictionary = {}
		(ctx.aliases as Array).append(out)
		for key in dict:
			var materialized_key: Variant = _materialize_value(key, ctx)
			out[materialized_key] = _materialize_value(dict[key], ctx)
		return out
	if kind == TYPE_ARRAY:
		var out: Array = []
		(ctx.aliases as Array).append(out)
		for item in value:
			out.append(_materialize_value(item, ctx))
		return out
	return value


func _materialize_shared(k: int, ctx: Dictionary) -> Variant:
	var shared: Dictionary = ctx.shared
	if shared.has(k):
		return shared[k]
	if k < 0 or k >= _shared_blobs.size():
		return null
	var encoded = bytes_to_var(_shared_blobs[k])
	var local := {"aliases": [], "shared": shared}
	if typeof(encoded) == TYPE_DICTIONARY and (encoded as Dictionary).has(_MARK_TYPED):
		var typed := _make_typed_empty(encoded, local)
		shared[k] = typed
		(local.aliases as Array).append(typed)
		for item in (encoded as Dictionary)[_MARK_ITEMS]:
			typed.append(_materialize_value(item, local))
		return typed
	if typeof(encoded) == TYPE_DICTIONARY:
		var out: Dictionary = {}
		shared[k] = out
		(local.aliases as Array).append(out)
		for key in encoded:
			var materialized_key: Variant = _materialize_value(key, local)
			out[materialized_key] = _materialize_value((encoded as Dictionary)[key], local)
		return out
	var array: Array = []
	shared[k] = array
	(local.aliases as Array).append(array)
	for item in encoded:
		array.append(_materialize_value(item, local))
	return array


func _make_typed_empty(wrapper: Dictionary, ctx: Dictionary) -> Array:
	var meta: Array = wrapper[_MARK_TYPED]
	var script = null
	if meta.size() >= 3 and meta[2] != null:
		script = _materialize_value(meta[2], ctx)
	return Array([], int(meta[0]), StringName(str(meta[1])), script)


# ---------------------------------------------------------------------------------------
# Signals, missing, config and property cache
# ---------------------------------------------------------------------------------------

func _restore_signals(object: Object, schema: Array, values: Array, report: Dictionary) -> void:
	var captured := {}
	for j in schema.size():
		var desc: Array = schema[j]
		var name := String(desc[0])
		captured.get_or_add(name, []).append({"callable": values[j], "flags": int(desc[1])})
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


func _kept_set(keep_keys: Array) -> Variant:
	if keep_keys.is_empty():
		return null
	var kept := {}
	for listed in keep_keys:
		kept[str(listed)] = true
	return kept


func _name_in(names, name: String) -> bool:
	for listed in names:
		if str(listed) == name:
			return true
	return false


func _field_path(record_path: String, section_id: int, name: String) -> String:
	if section_id == 2:
		return record_path + ".param:" + name
	return record_path + "." + name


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


## Plain equality for the property probe. Callers skip entries whose value met a cycle.
func _safe_equal(a: Variant, b: Variant) -> bool:
	return a == b


## Godot names a node added without a name `@<Class>@<n>`, where n is a process-wide
## counter: the number says how many unnamed nodes the process made before, not what the
## state is. The digest/diff view drops it wherever it appears in a path or a name, so a
## rebuilt run or a keyframe image of the same state has the same keys. Names cannot
## contain '@', so only generated names match; an object record path such as
## `0/R/@Node2D@12.var:peer` is normalised too.
func _view_auto_names(text: String) -> String:
	var out := text
	var search := 0
	while true:
		var first := out.find("@", search)
		if first < 0:
			break
		var i := first + 1
		if i < out.length() and _auto_name_char(out.unicode_at(i), true):
			i += 1
			while i < out.length() and _auto_name_char(out.unicode_at(i), false):
				i += 1
			if i < out.length() and out.unicode_at(i) == 64:  # '@'
				var digits := i + 1
				var end := digits
				while end < out.length() and out.unicode_at(end) >= 48 \
						and out.unicode_at(end) <= 57:
					end += 1
				if end > digits:
					out = out.substr(0, i + 1) + out.substr(end)
					search = i + 1
					continue
		search = first + 1
	return out


static func _auto_name_char(code: int, first: bool) -> bool:
	if code == 95 or (code >= 65 and code <= 90) or (code >= 97 and code <= 122):
		return true
	return not first and code >= 48 and code <= 57


func _build_view() -> Dictionary:
	var records := {}
	var order: Array = []
	var shared_state := {"shared": {}}
	for i in _records.size():
		var record: Array = _records[i]
		var key := _view_auto_names(String(record[R_PATH]))
		if records.has(key):
			var suffix := 2
			while records.has(key + "#" + str(suffix)):
				suffix += 1
			key = key + "#" + str(suffix)
		var fields := {}
		var section_entry: Array = _sections[i]
		var props := _decode_section(section_entry, S_PROPS, shared_state)
		for j in props.schema.size():
			var desc: Array = props.schema[j]
			fields["prop:" + str(desc[0])] = _token_value(props.values[j], desc)
		var vars := _decode_section(section_entry, S_VARS, shared_state)
		for j in vars.schema.size():
			var desc: Array = vars.schema[j]
			var name := String(desc[0])
			fields["var:" + name] = _token_value(vars.values[j], desc,
				_keep_keys(String(record[R_SCRIPT]), name))
		var params := _decode_section(section_entry, S_PARAMS, shared_state)
		for j in params.schema.size():
			var desc: Array = params.schema[j]
			fields["param:" + str(desc[0])] = _token_value(params.values[j], desc)
		var signals := _decode_section(section_entry, S_SIGNALS, shared_state)
		var connections: Array = []
		for j in signals.schema.size():
			var desc: Array = signals.schema[j]
			connections.append({"name": String(desc[0]), "callable": signals.values[j],
				"flags": int(desc[1])})
		fields["signals"] = _signals_token(connections)
		records[key] = {"path": _view_auto_names(String(record[R_PATH])),
			"name": _view_auto_names(String(record[R_NAME])), "fields": fields}
		order.append(key)
	var statics := {}
	if _static_blob != null:
		var decoded := _decode_static(shared_state)
		for j in decoded.schema.size():
			var desc: Array = decoded.schema[j]
			var key := "static:%s.%s" % [String(desc[0]), String(desc[1])]
			statics[key] = _token_value(decoded.values[j], desc)
	return {"order": order, "records": records, "statics": statics}


## One field's token: a relative frame stamp depends on when the capture ran, a value
## stored by reference is one native hash. Kept dictionary entries are tokenised the same
## way inside `_token`.
func _token_value(value: Variant, desc: Array, keep_keys: Array = []) -> String:
	if String(desc[2]) == "rel":
		return "stamp:past"
	if bool(desc[3]):
		return _token_kept(value)
	return _token(value, null, _kept_set(keep_keys))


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


## `object` is untyped on purpose: a Node freed after capture reaches here as a Variant
## whose class is no longer a subclass of the typed parameter, and the check below must
## win over the call's argument check.
func _token_object(object, seen = null) -> String:
	if typeof(object) != TYPE_OBJECT:
		return "null"
	if not is_instance_valid(object):
		return "freed"
	var id := int(object.get_instance_id())
	for i in _records.size():
		if int(_records[i][R_ID]) == id and String(_records[i][R_KIND]) == "node":
			return _view_auto_names(String(_records[i][R_PATH]))
	if object is Node:
		var node: Node = object
		if node.is_inside_tree():
			return "node:" + _view_auto_names(str(node.get_path()))
		return "node:detached:" + str(node.get_class()) + ":" \
			+ _view_auto_names(String(node.name))
	for i in _records.size():
		if int(_records[i][R_ID]) == id and String(_records[i][R_KIND]) != "node":
			return "obj:" + _view_auto_names(String(_records[i][R_PATH]))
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


# ---------------------------------------------------------------------------------------
# Test/playground probes (the public interface has no value accessor)
# ---------------------------------------------------------------------------------------

func _record_kind(record: Array) -> String:
	return String(record[R_KIND])


func _record_id_of(record: Array) -> int:
	return int(record[R_ID])


func _debug_record_view(object: Object) -> Dictionary:
	for i in _records.size():
		if _records[i][R_REF] == object:
			return _record_view_at(i)
	return {}


func _record_view_at(index: int) -> Dictionary:
	var record: Array = _records[index]
	var view := {"kind": String(record[R_KIND]), "ref": record[R_REF], "id": int(record[R_ID]),
		"parent_id": int(record[R_PARENT]), "index": int(record[R_INDEX]),
		"name": String(record[R_NAME]), "path": String(record[R_PATH]),
		"is_root": bool(record[R_ROOT]), "detached": bool(record[R_DETACHED]),
		"script_path": String(record[R_SCRIPT]),
		"skip_children": bool(record[R_SKIP_CHILDREN])}
	var shared_state := {"shared": {}}
	view["props"] = _debug_entries(index, S_PROPS, shared_state)
	view["vars"] = _debug_entries(index, S_VARS, shared_state)
	view["params"] = _debug_entries(index, S_PARAMS, shared_state)
	return view


func _debug_entries(index: int, section_id: int, shared_state: Dictionary) -> Dictionary:
	var entry: Array = _sections[index]
	if int(entry[section_id]) < 0:
		return {}
	var decoded := _decode_section(entry, section_id, shared_state)
	var out := {}
	for j in decoded.schema.size():
		var desc: Array = decoded.schema[j]
		var name := String(desc[0])
		var by_ref := bool(desc[3])
		out[name] = {"value": decoded.values[j], "by_ref": by_ref,
			"stamp": String(desc[2]), "usage": int(desc[1]),
			"read_only": bool(desc[4]), "bytes": 8 if by_ref else 0,
			"cycle": bool(desc[5])}
	return out


func _debug_section_blob(object: Object, section: String) -> Variant:
	var positions := {"props": S_PROPS, "vars": S_VARS, "params": S_PARAMS, "signals": S_SIGNALS}
	if not positions.has(section):
		return null
	for i in _records.size():
		if _records[i][R_REF] == object:
			var blob = _sections[i][int(positions[section]) + 1]
			return blob if blob != null else PackedByteArray()
	return PackedByteArray()
