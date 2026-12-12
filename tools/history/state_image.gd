class_name StateImage extends RefCounted
## An exact in-memory image of a live Godot object graph: a node subtree plus every
## script object reachable from it. `capture` walks the roots depth first (internal
## children are engine-managed and are never touched), stores values compactly with
## aliasing preserved, shares unchanged data with a previous image, and records the
## outgoing signal connections of every node and object.
##
## Storage is deliberately small and change-shaped: a record is one skeleton Array (kind,
## id, ref, parent, index, name, path, flags, script); its props/vars/params/signals are one
## PackedByteArray each, produced with var_to_bytes over an Array of values in a fixed name
## order. The names and flags of a section are its schema, interned once per image chain.
## Unchanged skeletons, schemas and section blobs are shared with the previous image.
##
## An Array or Dictionary value is never stored inline: it is one chunk, a PackedByteArray
## of its body, keyed by the value's place in the graph (the field, then the dictionary key
## or Array index chain). A body holds scalars and `{"__si_chunk__": key}` markers for nested
## containers, so an unchanged container is one shared blob and a changed element replaces
## only its own chunk; the containers above it keep their bytes. Chunks live in a layered
## store (`ChunkStore`) that each capture extends with only the blobs it changed.
##
## Values var_to_bytes cannot hold (Objects, Callables, Signals, RIDs), plus every
## by_reference value and keep_keys entry, are replaced by `{"__si_ref__": i}` markers into
## the image's live `refs` Array. Two paths to one container encode one chunk, so restore
## rebuilds one shared copy; a self-containing container is a marker back to its own chunk.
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
## `begin_deferred` is the playground history's path: the synchronous snapshot reads the
## nodes' fields and freezes every container value (native deep copies, aliasing kept), then
## the section schemas and storage are assembled later in time-sliced `advance()` calls, or
## skipped where the frozen copies make them unnecessary. The container copies are made on a
## worker thread: it touches only Array/Dictionary values, never a Node (Godot's thread
## guards), while the main thread reads the nodes' properties and signals; the game frame has
## not stepped yet, so nothing either thread reads can change, and the thread is joined before
## `begin_deferred` returns. The image is unusable until `finish()`; restore/digest/diff
## finish it first.
##
## The only statics are the per-(class, script) property-name caches.

static var _property_cache: Dictionary = {}
static var _signal_name_cache: Dictionary = {}
## Script path -> its script variable names and usages (the static_vars schema).
static var _static_name_cache: Dictionary = {}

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
const _MARK_CHUNK := "__si_chunk__"
const _MARK_TYPED := "__si_typed__"
const _MARK_ITEMS := "__si_items__"
const _MARK_SLICES := "__si_slices__"
const _MARK_SLICE_KIND := "__si_slice_kind__"
const _MARK_SIZE := "__si_size__"
## A value kept by reference in a deferred image: materialised as the live value itself.
const _MARK_KEPT := "__si_kept__"
## Small containers are frozen recursively (aliasing, cycles and keeps preserved); larger
## ones are copied natively and their immediate children are shared by identity.
const _FREEZE_SMALL := 64
## Main-thread budget of one deferred assembly step (the schemas and packed sections).
const DEFERRED_BUDGET_USEC := 1000
## Entries per stored slice of a large container body: a growing or locally changing
## container rewrites one small slice, not its whole body.
const _SLICE := 64
## A chunk whose body is exactly var_to_bytes(value) (no refs, no nested containers) has
## this bit set in its key: the decoder returns the deserialised value directly and an
## unchanged one is a byte compare, never a GDScript walk.
const _RAW_BIT := 1 << 62
const _RAW_MASK := 0x3FFFFFFFFFFFFFFF
## A leaf that holds refs can cache its raw serialisation too, bounded so a fresh image
## stays as small as its encoded bodies.
const _RAW_MAX := 1024
const _RAW_BUDGET := 192 * 1024
const _LEAF_NONE := 0
const _LEAF_REFS := 1
const _LEAF_PLAIN := 2

## The capture's Engine.get_process_frames().
var capture_frame: int = 0
## The report of the last restore() (same shape as its return value).
var last_restore: Dictionary = {}

## A layered immutable chunk store: this capture's store adds only the blobs it changed and
## falls back to its base for the rest, so an image never keeps the previous image alive,
## only the blobs it did not rewrite.
class LayerStore extends RefCounted:
	var base = null
	var blobs: Dictionary = {}
	## Leaf container key -> its raw var_to_bytes, or false when it holds containers.
	var raws: Dictionary = {}

	func fetch(key: int):
		var store = self
		while store != null:
			if store.blobs.has(key):
				return store.blobs[key]
			store = store.base
		return null

	func fetch_raw(key: int):
		var store = self
		while store != null:
			if store.raws.has(key):
				return store.raws[key]
			store = store.base
		return null


var _config: Dictionary = {}
var _previous: StateImage = null
var _records: Array = []
var _sections: Array = []
var _refs: Array = []
var _ref_base: int = 0
var _new_refs: Array = []
var _chunks = null
## This image's kept-value ref slots (structural hint -> index into refs), layered like chunks.
var _ref_slots = null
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
var _raw_statics: Array = []
var _prev_index_by_id: Dictionary = {}
var _seen_node_by_id: Dictionary = {}
var _seen_object_by_id: Dictionary = {}
var _static_seen: Dictionary = {}
var _static_paths: Dictionary = {}
var _record_shared: Array = []
var _ref_id_index: Dictionary = {}
var _ref_step = null
## The capture's chunk store; its base is the previous image's store.
var _chunk_step = null
## Container identity (shallow key + is_same) -> chunk key, for aliasing and cycles.
var _chunk_buckets: Dictionary = {}
## Chunk keys already used in this capture; a structural collision gets a salted key.
var _chunk_used: Dictionary = {}
## Transient count of containers encoded in this capture, for leaf detection.
var _container_count: int = 0
## Bytes of leaf raw serialisations stored in this capture (bounded).
var _raw_used: int = 0

# Deferred capture state (see `begin_deferred`).
## True for an image built by `begin_deferred`.
var _deferred: bool = false
## False until `advance`/`finish` assembled the sections.
var _deferred_done: bool = true
var _deferred_index: int = 0
## Lean field schemas: "p|class|script|root|metadata names" or "v|class|script". Static:
## the descriptor lists are read-only and the same for every image, so each keyframe does
## not rebuild them (the stamps a capture applies are a per-record copy in `_snapshot_vars`).
static var _field_schemas: Dictionary = {}
## Frozen field values per record (deferred path), and their schemas.
var _frozen_schemas: Array = []
var _frozen_values: Array = []
var _frozen_section_count: int = 0
## Frozen static values (deferred path).
var _static_frozen_schema = null
var _static_frozen_values: Array = []
var _frozen_static_count: int = 0
## Live container -> frozen copy, for aliasing and cycles (deferred path), striped by a key
## bit so the freeze threads rarely contend on one lock.
var _freeze_buckets: Array = []
var _freeze_locks: Array = []
## Objects met while freezing containers; their own records are captured on the main thread.
var _freeze_objects: Array = []
## Flat hand-off to the freeze workers: one batch per record section, appended under
## `_freeze_lock`, plus the shared cursor `_freeze_state` and `done` flag.
var _freeze_jobs: Array = []
var _freeze_state: Dictionary = {}
## Protects the job queues and their cursor; the main thread appends while workers pop, so
## this is separate from `_freeze_lock` (the container registry) to keep appends cheap.
var _freeze_queue_lock: Mutex = null
var _freeze_lock: Mutex = null
var _freeze_threads: Array = []
var _freeze_workers: Array = []
## How many threads the container copies are split across (2-3 keeps the copy under the
## main thread's read window, so a keyframe never waits for it).
const _FREEZE_THREADS := 3
## A section whose container values hold more than this many entries is split by field.
## Registry stripes: a bucket key's low bits choose the bucket dictionary and its lock.
const _FREEZE_STRIPES := 64
## The next container value is a keep_keys map (`_freeze_keep_map`, see there).
var _freeze_keep_top := false
## Where the freeze currently is (record, section, field, order within the field), so the
## objects it finds are captured in the encoder's order.
var _freeze_record: int = 0
var _freeze_section: int = 0
var _freeze_field: int = 0
var _freeze_seq: int = 0
## Records the deferred assembly has to build.
var _deferred_records: int = 0


## Fill the per-class property, signal and static script caches for these roots now, so the
## first keyframes do not pay for building them. Call once at history start; later classes
## still cache lazily.
static func prewarm(roots: Array[Node], config: Dictionary) -> void:
	var image := new()
	# The field schemas are static too; build them here so the first keyframe does not pay
	# for them inside its timed frame.
	image._config = config.duplicate(true)
	image._skip_props_config = image._config.get("skip_props", {})
	image._root_skip_props_config = image._config.get("root_skip_props", [])
	for node in roots:
		if is_instance_valid(node):
			image._prewarm_node(node, true)
	for path in config.get("static_vars", {}):
		var script_path := str(path)
		if script_path.is_empty() or _static_name_cache.has(script_path):
			continue
		if not ResourceLoader.exists(script_path):
			continue
		var script = load(script_path)
		if script is Script:
			image._static_names(script, script_path)


func _prewarm_node(node: Node, is_root: bool) -> void:
	_property_cache_for(node)
	_signal_names_for(node)
	var script: Script = node.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	_snapshot_node_props(node, script_path, is_root)
	_snapshot_vars(node, script_path)
	for child in node.get_children(false):
		_prewarm_node(child, false)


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


## Begin a deferred capture of the subtrees of `roots` and every object they reach: the
## synchronous snapshot below freezes every container value at this frame, and the section
## schemas/storage are assembled later by `advance()` (or skipped: the frozen copies are the
## storage). The image is unusable until `finish()`.
static func begin_deferred(roots: Array[Node], config: Dictionary) -> StateImage:
	var image := new()
	image._begin_deferred_capture(config)
	for i in roots.size():
		var node := roots[i]
		if not is_instance_valid(node):
			continue
		image._snapshot_node(node, null, 0, not node.is_inside_tree(), i, "")
	image._freeze_deferred()
	return image


## Do a slice of the deferred assembly (at most `budget_usec`), returning true when the
## image is usable. The slice is only schema interning and section packing over the frozen
## snapshot; nothing here reads a live object.
func advance(budget_usec: int = DEFERRED_BUDGET_USEC) -> bool:
	if not _deferred or _deferred_done:
		return true
	var started := Time.get_ticks_usec()
	while _deferred_index < _deferred_records:
		_deferred_build(_deferred_index)
		_deferred_pack(_deferred_index)
		_deferred_index += 1
		if Time.get_ticks_usec() - started >= budget_usec:
			break
	if _deferred_index >= _deferred_records:
		_deferred_pack_statics()
		_refs = _new_refs
		_deferred_done = true
		_raw_sections = []
		_raw_statics = []
		_freeze_buckets = []
		_freeze_locks = []
		_freeze_objects = []
	return _deferred_done


## Finish the deferred assembly now (a seek may take as long as it needs).
func finish() -> void:
	if _deferred and not _deferred_done:
		while not advance(1 << 40):
			pass


func is_finished() -> bool:
	return _deferred_done


func is_deferred() -> bool:
	return _deferred


func _ensure_finished() -> void:
	if not _deferred_done:
		finish()


# ---------------------------------------------------------------------------------------
# Deferred capture: the synchronous snapshot
# ---------------------------------------------------------------------------------------

func _begin_deferred_capture(config: Dictionary) -> void:
	_begin_capture(config, null)
	_deferred = true
	_deferred_done = false
	_deferred_index = 0
	_frozen_schemas = []
	_frozen_values = []
	_frozen_section_count = 0
	_static_frozen_schema = null
	_static_frozen_values = []
	_frozen_static_count = 0
	_freeze_buckets = []
	for i in _FREEZE_STRIPES:
		_freeze_buckets.append({})
	_freeze_locks = []
	for i in _FREEZE_STRIPES:
		_freeze_locks.append(Mutex.new())
	_freeze_objects = []
	_freeze_jobs = []
	_freeze_state = {}
	_freeze_lock = Mutex.new()
	_freeze_queue_lock = Mutex.new()
	_freeze_threads = []
	_freeze_workers = []
	_freeze_keep_top = false


## The node walk: skeleton records only; their fields are read below, once per record.
func _snapshot_node(node: Node, parent_record, child_index: int, detached: bool, root_index: int, path_prefix: String) -> Array:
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
	_records.append(skeleton)
	_record_shared.append(false)
	_seen_node_by_id[id] = skeleton
	_stat_nodes += 1
	_raw_sections.append([null, null, null, null, null, null, null])
	if script != null:
		_note_script(script, script_path)
	if skip_children:
		return skeleton
	var children := node.get_children(false)
	for i in children.size():
		_snapshot_node(children[i], skeleton, i, detached, root_index, path)
	return skeleton


## An object record's skeleton; its fields are read once the capture reaches it.
func _snapshot_object(object: Object, path: String) -> Array:
	var id := object.get_instance_id()
	var script: Script = object.get_script() as Script
	var script_path := "" if script == null else script.resource_path
	var kind := "shader" if object is ShaderMaterial else "object"
	var skeleton: Array = [kind, object, id, 0, 0, "", path, false, false, script_path, false]
	_records.append(skeleton)
	_record_shared.append(false)
	_seen_object_by_id[id] = skeleton
	_stat_objects += 1
	_raw_sections.append([null, null, null, null, null, null, null])
	if script != null:
		_note_script(script, script_path)
	return skeleton


## `_reach_object` for the deferred snapshot: make the object's record; containers are not
## read here (the freeze pass reads them, still at this frame).
func _snapshot_reach_object(object: Object, path: String) -> void:
	if object == null or not is_instance_valid(object):
		return
	if object is Node:
		var node: Node = object
		if node.is_inside_tree() or _seen_node_by_id.has(node.get_instance_id()):
			return
		var top: Node = node
		while top.get_parent() != null and not top.get_parent().is_inside_tree():
			var parent: Node = top.get_parent()
			if _seen_node_by_id.has(parent.get_instance_id()):
				return
			top = parent
		if _seen_node_by_id.has(top.get_instance_id()):
			return
		_snapshot_node(top, null, 0, true, -1, "")
		return
	if _seen_object_by_id.has(object.get_instance_id()):
		return
	if object is Resource and not object is ShaderMaterial:
		return
	_snapshot_object(object, path)


## Read every record's fields and freeze its containers. Script vars are read first (they
## hold the large containers) and queued to the freeze threads; the node properties, shader
## parameters and signals are read on the main thread while those threads copy the queued
## sections. Objects met in the containers are captured in the same order the chunk encoder
## would meet them.
func _freeze_deferred() -> void:
	# Config statics whose script no captured object instantiates are still part of the image.
	for path in _config.get("static_vars", {}):
		var script_path := str(path)
		if script_path.is_empty() or _static_paths.has(script_path):
			continue
		if not ResourceLoader.exists(script_path):
			continue
		var script = load(script_path)
		if script is Script:
			_note_script(script, script_path)
	var nodes := _records.size()
	# Start the freeze threads as soon as the first sections are queued, not after every
	# script var has been read: they copy the large containers while the main thread reads
	# the rest, so the join at the end has little or nothing left to wait for.
	var started := false
	var _read_t0 := Time.get_ticks_usec()
	for i in nodes:
		_deferred_read(i, [1], true)
		if not started and (_freeze_jobs.size() >= 4 or Time.get_ticks_usec() - _read_t0 >= 1000):
			_deferred_start_workers()
			started = true
	if not started:
		_deferred_start_workers()
	# Statics are already read (during the walk): freeze them now, while the workers copy,
	# so they are not left for the tail. Objects a script met later add more statics below.
	_deferred_freeze_statics(0)
	var frozen_statics := _raw_statics.size()
	# The node properties and signals are read on the main thread while the workers copy.
	# Every so often, objects the workers met in the containers are turned into records and
	# their fields queued too, so their copy joins the same run instead of waiting for it.
	var next_record := nodes
	for i in nodes:
		_deferred_read(i, [0, 3], true)
		if i % 32 == 31:
			next_record = _process_known_objects(next_record)
	next_record = _process_known_objects(next_record)
	# Objects met in the frozen containers are read and queued at this frame, pass after
	# pass; a static met later (a new record's script) is frozen in the same loop.
	while true:
		next_record = _process_known_objects(next_record)
		if frozen_statics < _raw_statics.size():
			_deferred_freeze_statics(frozen_statics)
			frozen_statics = _raw_statics.size()
			continue
		if _freeze_threads.is_empty() and not _freeze_jobs.is_empty():
			_deferred_start_workers()
		# The main thread takes its share of whatever is still queued (batches and the
		# priority slice/chunk pieces) so the join is not idle time.
		var remaining := maxi(0, _freeze_jobs.size() - int(_freeze_state.get("pos", 0)))
		_freeze_help_main(maxi(1, ceili(remaining / float(_FREEZE_THREADS + 1))))
		_deferred_finish_workers()
		if not _objects_pending() and next_record >= _records.size():
			break
	# The object records are ordered by path, so the image's record order never depends on
	# which freeze thread found an object first.
	_sort_object_records(nodes)
	_deferred_records = _records.size()


## Turn the objects the freeze met so far into records and read/queue their fields while the
## freeze threads keep running. Returns the new `next_record`.
func _process_known_objects(next_record: int) -> int:
	for entry in _drain_objects():
		_snapshot_reach_object(entry[4], String(entry[5]))
	while next_record < _records.size():
		_deferred_read(next_record, [0, 1, 2, 3], true)
		next_record += 1
		if _freeze_threads.is_empty() and not _freeze_jobs.is_empty():
			_deferred_start_workers()
	return next_record


## The objects the workers have met since the last drain, in the encoder's discovery order.
func _drain_objects() -> Array:
	if _freeze_objects.is_empty():
		return []
	_freeze_queue_lock.lock()
	var entries := _freeze_objects.duplicate()
	_freeze_objects.clear()
	_freeze_queue_lock.unlock()
	entries.sort_custom(_freeze_before)
	return entries


func _objects_pending() -> bool:
	if _freeze_objects.is_empty():
		return false
	_freeze_queue_lock.lock()
	var pending := not _freeze_objects.is_empty()
	_freeze_queue_lock.unlock()
	return pending


## Sort the object records (everything after the walked nodes) by path and permute the
## parallel raw-section array with them.
func _sort_object_records(nodes: int) -> void:
	if _records.size() <= nodes:
		return
	var order: Array = []
	for i in range(nodes, _records.size()):
		order.append(i)
	order.sort_custom(func(a: int, b: int) -> bool:
		var left := String(_records[a][R_PATH])
		var right := String(_records[b][R_PATH])
		if left == right:
			return a < b
		return left < right)
	var records: Array = []
	var raw: Array = []
	for i in nodes:
		records.append(_records[i])
		raw.append(_raw_sections[i])
	for i in order:
		records.append(_records[i])
		raw.append(_raw_sections[i])
	_records = records
	_raw_sections = raw


## The default encoder's discovery order: record, then section, then field, then the order
## inside the field.
static func _freeze_before(a: Array, b: Array) -> bool:
	for i in 4:
		if int(a[i]) != int(b[i]):
			return int(a[i]) < int(b[i])
	return false


## Read `sections` of record `index` (0 props, 1 vars, 2 params, 3 signals). With
## `queue_worker`, its container values are queued for the freeze worker.
func _deferred_read(index: int, sections: Array, queue_worker: bool) -> void:
	var record: Array = _records[index]
	var object = record[R_REF]
	var kind := String(record[R_KIND])
	var script_path := String(record[R_SCRIPT])
	var raw: Array = _raw_sections[index]
	# A ShaderMaterial's parameter list is read before its property list: the engine rebuilds
	# (and clears) that list in get_property_list(), so reading the vars first would lose it.
	var params_read := false
	if kind == "shader" and sections.has(2):
		var params: Array = _snapshot_shader(object)
		raw[4] = params[0]
		raw[5] = params[1]
		if queue_worker:
			_deferred_queue_section(index, 2, params[0], params[1], script_path, false)
		else:
			_deferred_note_direct_objects(params[0], params[1], index, 2)
			_deferred_freeze_fields(index, 2, params[0], params[1], false)
		params_read = true
	for section in sections:
		var section_id := int(section)
		match section_id:
			0:
				if kind == "shader":
					continue
				var props: Array = (_snapshot_node_props(object, script_path, bool(record[R_ROOT])) if kind == "node"
					else _snapshot_object_props(object, script_path))
				raw[0] = props[0]
				raw[1] = props[1]
				if queue_worker:
					_deferred_queue_section(index, 0, props[0], props[1], script_path, false)
				else:
					_deferred_freeze_fields(index, section_id, props[0], props[1], false)
			1:
				var vars: Array = _snapshot_vars(object, script_path)
				raw[2] = vars[0]
				raw[3] = vars[1]
				if queue_worker:
					_deferred_queue_section(index, 1, vars[0], vars[1], script_path, true)
				else:
					_deferred_note_direct_objects(vars[0], vars[1], index, 1)
					_deferred_freeze_fields(index, section_id, vars[0], vars[1], true)
			2:
				if kind != "shader" or params_read:
					continue
				var params: Array = _snapshot_shader(object)
				raw[4] = params[0]
				raw[5] = params[1]
				if queue_worker:
					_deferred_queue_section(index, 2, params[0], params[1], script_path, false)
				else:
					_deferred_note_direct_objects(params[0], params[1], index, 2)
					_deferred_freeze_fields(index, section_id, params[0], params[1], false)
			3:
				raw[6] = _snapshot_signals(object)
				_stat_values += (raw[6] as Array).size()


## Capturing a direct Object value means making its record; the freeze loop does that after
## the containers are copied. By-reference values are opaque and are not reached.
func _deferred_note_direct_objects(schema: Array, values: Array, index: int, section: int) -> void:
	var record: Array = _records[index]
	_freeze_record = index
	_freeze_section = section
	for j in schema.size():
		if bool(schema[j][3]):
			continue
		var value = values[j]
		if typeof(value) == TYPE_OBJECT and value != null:
			_freeze_field = j
			_freeze_seq = 0
			_freeze_note_object(value, _field_path(String(record[R_PATH]), section, String(schema[j][0])))


## Freeze the container values of one section on the main thread.
func _deferred_freeze_fields(index: int, section: int, schema: Array, values: Array, keepable: bool) -> void:
	if schema.is_empty():
		return
	var record: Array = _records[index]
	var script_path := String(record[R_SCRIPT])
	_freeze_record = index
	_freeze_section = section
	for j in schema.size():
		var desc: Array = schema[j]
		if bool(desc[3]):
			continue
		var value = values[j]
		var kind := typeof(value)
		if kind == TYPE_OBJECT:
			_freeze_field = j
			_freeze_seq = 0
			_freeze_note_object(value, _field_path(String(record[R_PATH]), section, String(desc[0])))
			continue
		if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
			continue
		var keep = null
		if keepable:
			var keys := _keep_keys(script_path, String(desc[0]))
			if not keys.is_empty():
				keep = _kept_set(keys)
		_freeze_field = j
		_freeze_seq = 0
		_freeze_keep_top = keep != null
		values[j] = _freeze_value(value, keep, _field_path(String(record[R_PATH]), section, String(desc[0])))


## Turn a record's frozen values into its sections: by-reference, object and callable values
## get a ref marker; frozen containers and scalars stay.
func _deferred_build(index: int) -> void:
	var record: Array = _records[index]
	var raw: Array = _raw_sections[index]
	var schemas := [null, null, null, null]
	var values := [null, null, null, null]
	for section in 4:
		if section == 3:
			var signals: Array = raw[6]
			if (signals as Array).is_empty():
				continue
			var signal_schema: Array = []
			var signal_values: Array = []
			for j in signals.size():
				var connection: Array = signals[j]
				var name := String(connection[0])
				signal_schema.append([name, int(connection[2])])
				signal_values.append(_encode_ref(connection[1], _mix_key(hash(name), j)))
			schemas[3] = signal_schema
			values[3] = signal_values
			continue
		var schema = raw[section * 2]
		var raw_values = raw[section * 2 + 1]
		if schema == null or (schema as Array).is_empty():
			continue
		var out: Array = []
		for j in (schema as Array).size():
			var desc: Array = schema[j]
			var name := String(desc[0])
			var value = raw_values[j]
			var kind := typeof(value)
			if bool(desc[3]) or kind == TYPE_OBJECT or kind == TYPE_CALLABLE \
					or kind == TYPE_SIGNAL or kind == TYPE_RID:
				out.append(_encode_ref(value, _field_key(record, section, name)))
			else:
				out.append(value)
			_stat_values += 1
		schemas[section] = schema
		values[section] = out
	_frozen_schemas.append(schemas)
	_frozen_values.append(values)


## Freeze the static var values from `first` on (they are read while the tree is walked).
func _deferred_freeze_statics(first: int) -> void:
	var schemas: Array = _static_frozen_schema if _static_frozen_schema != null else []
	var values: Array = _static_frozen_values
	var scripts: Array = _static_scripts
	for i in range(first, _raw_statics.size()):
		var entry: Array = _raw_statics[i]
		var script = entry[0]
		var script_path := String(entry[1])
		var name := String(entry[2])
		var value = entry[4]
		var by_ref := bool(entry[7])
		var hint := _mix_key(hash(String(entry[3])), 0x1234567)
		var kind := typeof(value)
		if by_ref:
			value = _encode_ref(value, hint)
		elif kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			value = _freeze_value(value, null, String(entry[3]))
		elif kind == TYPE_OBJECT or kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
			value = _encode_ref(value, hint)
		schemas.append([script_path, name, int(entry[5]), String(entry[6]), by_ref, false, false])
		values.append(value)
		scripts.append(script)
		_stat_values += 1
	_static_frozen_schema = schemas if not schemas.is_empty() else null
	_static_frozen_values = values
	_static_scripts = scripts


# ---------------------------------------------------------------------------------------
# Deferred capture: the freeze worker
# ---------------------------------------------------------------------------------------

## The budget check's ProbeImage overrides these single-worker hooks and the fields they
## use to time one worker; the production capture below splits the copy across
## `_FREEZE_THREADS` and does not call them, but they stay declared so that subclass parses
## and its other overrides still land on the same calls.
var _freeze_thread: Thread = null
var _freeze_worker = null
var _freeze_results: Array = []


func _deferred_start_worker() -> void:
	pass


func _deferred_join_worker() -> void:
	pass


## The threads running the container copies, joined before `begin_deferred` returns. The
## main thread appends one batch per record section while they run, so a keyframe never
## waits for a long copy that started late.
func _deferred_start_workers() -> void:
	if not _freeze_threads.is_empty():
		return
	if _freeze_jobs.is_empty():
		return
	_freeze_state = {"pos": 0, "done": false}
	for i in _FREEZE_THREADS:
		var worker := new()
		worker._config = _config
		worker._freeze_jobs = _freeze_jobs
		worker._freeze_state = _freeze_state
		worker._freeze_lock = _freeze_lock
		worker._freeze_queue_lock = _freeze_queue_lock
		worker._freeze_buckets = _freeze_buckets
		worker._freeze_locks = _freeze_locks
		worker._new_refs = _new_refs
		worker._ref_base = _ref_base
		worker._ref_id_index = _ref_id_index
		worker._ref_step = _ref_step
		worker._freeze_objects = _freeze_objects
		worker._freeze_threads = []
		worker._freeze_workers = []
		var thread := Thread.new()
		thread.start(Callable(worker, "_freeze_run_jobs"))
		_freeze_threads.append(thread)
		_freeze_workers.append(worker)


## The worker body: pop one queued section batch at a time (the main thread keeps appending
## while they run) until it has been marked done and nothing is left. Only Array/Dictionary
## values are touched, never a Node (Godot's thread guards).
func _freeze_run_jobs() -> void:
	while true:
		_freeze_queue_lock.lock()
		var job = null
		var pos := int(_freeze_state.get("pos", 0))
		if pos < _freeze_jobs.size():
			job = _freeze_jobs[pos]
			_freeze_state["pos"] = pos + 1
		var done: bool = bool(_freeze_state.get("done", false)) \
			and int(_freeze_state.get("pos", 0)) >= _freeze_jobs.size()
		_freeze_queue_lock.unlock()
		if job != null:
			_freeze_run_batch(job)
			continue
		if done:
			break
		# The producer is still reading fields: keep the thread cheap while it waits.
		OS.delay_usec(100)


## Freeze one record section's container values. The section's schema and values belong to
## this worker for the duration (the main thread only reads them back after the join), so it
## walks them itself: the hand-off costs the main thread one Array append, not per-field work.
func _freeze_run_batch(batch: Array) -> void:
	var index := int(batch[0])
	var section := int(batch[1])
	var schema: Array = batch[2]
	var values: Array = batch[3]
	var record_path := String(batch[4])
	var script_path := String(batch[5])
	var keepable := bool(batch[6])
	_freeze_record = index
	_freeze_section = section
	for j in schema.size():
		var desc: Array = schema[j]
		if bool(desc[3]):
			continue
		var name := String(desc[0])
		var value = values[j]
		var kind := typeof(value)
		_freeze_field = j
		_freeze_seq = 0
		if kind == TYPE_OBJECT:
			if value != null:
				_freeze_note_object(value, _field_path(record_path, section, name))
			continue
		if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
			continue
		var keep = null
		if keepable:
			var keys := _keep_keys(script_path, name)
			if not keys.is_empty():
				keep = _kept_set(keys)
		_freeze_keep_top = keep != null
		values[j] = _freeze_value(value, keep, _field_path(record_path, section, name))


## The main thread takes its share of the queued batches while the workers run them (the
## join would otherwise be idle time): with `_FREEZE_THREADS + 1` processors the copy ends
## sooner and the keyframe frame waits less.
func _freeze_help_main(share: int) -> void:
	var done := 0
	while done < share:
		_freeze_queue_lock.lock()
		var pos := int(_freeze_state.get("pos", 0))
		var job = null
		if pos < _freeze_jobs.size():
			job = _freeze_jobs[pos]
			_freeze_state["pos"] = pos + 1
		_freeze_queue_lock.unlock()
		if job == null:
			return
		_freeze_run_batch(job)
		done += 1


func _deferred_finish_workers() -> void:
	if _freeze_threads.is_empty():
		return
	_freeze_queue_lock.lock()
	_freeze_state["done"] = true
	_freeze_queue_lock.unlock()
	for thread in _freeze_threads:
		thread.wait_to_finish()
	for worker in _freeze_workers:
		_added_bytes += worker._added_bytes
	_freeze_threads = []
	_freeze_workers = []
	_freeze_jobs = []
	_freeze_state = {}
	_freeze_keep_top = false


## Hand one record section to the freeze workers as one flat batch. The main thread does no
## per-field bookkeeping: the worker walks the schema and freezes the containers it finds,
## and a large keep-map Array inside it is split into index-slice jobs for the other threads.
func _deferred_queue_section(index: int, section: int, schema: Array, values: Array,
		script_path: String, keepable: bool) -> void:
	if schema.is_empty():
		return
	var record: Array = _records[index]
	_freeze_queue_lock.lock()
	_freeze_jobs.append([index, section, schema, values, String(record[R_PATH]),
		script_path, keepable])
	_freeze_queue_lock.unlock()


# ---------------------------------------------------------------------------------------
# Deferred capture: frozen values
# ---------------------------------------------------------------------------------------

## A cheap bucket key for a live container: type and size plus a few sampled scalars. Two
## different containers may share a bucket; `is_same` decides.
static func _freeze_key(value: Variant) -> int:
	var kind := typeof(value)
	var size := (value as Array).size() if kind == TYPE_ARRAY else (value as Dictionary).size()
	if kind == TYPE_ARRAY:
		var source: Array = value
		var h := (17 + size) * 1000003
		for i in [0, size / 2, size - 1]:
			if i < 0 or i >= size:
				continue
			var item = source[i]
			var item_kind := typeof(item)
			h = (h * 1000003 + item_kind \
				+ (hash(item) if item_kind < TYPE_OBJECT else 0)) & 0x3FFFFFFF
		return h
	var source: Dictionary = value
	var h := (17 + source.size()) * 1000003 + 31
	var taken := 0
	for key in source:
		var item = source[key]
		var item_kind := typeof(item)
		# Scalar values hash natively; containers and objects only contribute their type, so
		# a big opaque entry (a loaded SWF record's `entry`) is never walked here.
		h = (h * 1000003 + hash(key) + item_kind \
			+ (hash(item) if item_kind < TYPE_OBJECT else 0)) & 0x3FFFFFFF
		taken += 1
		if taken >= 6:
			break
	return h


func _freeze_lookup(value: Variant, key: int):
	var stripe := key & (_FREEZE_STRIPES - 1)
	if _freeze_locks.is_empty():
		return _freeze_lookup_unlocked(value, key, stripe)
	var lock: Mutex = _freeze_locks[stripe]
	lock.lock()
	var found = _freeze_lookup_unlocked(value, key, stripe)
	lock.unlock()
	return found


func _freeze_lookup_unlocked(value: Variant, key: int, stripe: int):
	var bucket = _freeze_buckets[stripe].get(key)
	if bucket == null:
		return null
	for entry in bucket:
		if is_same(entry[0], value):
			return entry[1]
	return null


## Atomically look `value` up and, when it is not frozen yet, install `placeholder` as its
## copy: [copy, true] when this call owns the placeholder (and must fill it), [copy, false]
## when another thread already froze (or is filling) the same live container. One shared
## registry per capture keeps aliasing and cycles exact when the copy is split across threads.
func _freeze_claim(value: Variant, key: int, placeholder: Variant) -> Array:
	var stripe := key & (_FREEZE_STRIPES - 1)
	var lock: Mutex = null if _freeze_locks.is_empty() else _freeze_locks[stripe]
	if lock != null:
		lock.lock()
	var buckets: Dictionary = _freeze_buckets[stripe]
	var bucket = buckets.get(key)
	if bucket == null:
		bucket = []
		buckets[key] = bucket
	else:
		for entry in bucket:
			if is_same(entry[0], value):
				var found = entry[1]
				if lock != null:
					lock.unlock()
				return [found, false]
	bucket.append([value, placeholder])
	if lock != null:
		lock.unlock()
	_added_bytes += 64 + ((value as Array).size() if value is Array else (value as Dictionary).size()) * 16
	return [placeholder, true]


## A container's size including one level of children; a big one uses the native copy.
static func _freeze_weight(value: Variant) -> int:
	var total := (value as Array).size() if value is Array else (value as Dictionary).size()
	var sampled := 0
	if value is Array:
		for item in value:
			if item is Array:
				total += (item as Array).size()
			elif item is Dictionary:
				total += (item as Dictionary).size()
			sampled += 1
			if sampled >= 16:
				break
	else:
		for key in value:
			var item = value[key]
			if item is Array:
				total += (item as Array).size()
			elif item is Dictionary:
				total += (item as Dictionary).size()
			sampled += 1
			if sampled >= 16:
				break
	return total


## Freeze a container value: a frozen deep copy that shares one copy per live container
## (aliasing and cycles preserved), keeps kept entries opaque, and never walks a Node.
## Small containers are copied recursively (cycles included); a large one is copied natively
## and its immediate children are shared by identity.
func _freeze_value(value: Variant, keep, path: String) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		if value == null:
			return null
		_freeze_note_object(value, path)
		return _encode_ref(value, hash(path))
	if kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
		return _encode_ref(value, hash(path))
	if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
		if _freeze_keep_top:
			_freeze_keep_top = false
			return _freeze_keep_map(value, keep, path, _freeze_key(value))
		var key := _freeze_key(value)
		var found = _freeze_lookup(value, key)
		if found != null:
			return found
		if _freeze_weight(value) <= _FREEZE_SMALL:
			return _freeze_recursive(value, keep, path, key)
		return _freeze_native(value, keep, path, key)
	return value


func _freeze_note_object(object: Object, path: String) -> void:
	if not is_instance_valid(object):
		return
	if object is Node:
		if (object as Node).is_inside_tree():
			return
	elif object is Resource and not object is ShaderMaterial:
		return
	if _freeze_queue_lock != null:
		_freeze_queue_lock.lock()
	_freeze_objects.append([_freeze_record, _freeze_section, _freeze_field, _freeze_seq, object, path])
	if _freeze_queue_lock != null:
		_freeze_queue_lock.unlock()
	_freeze_seq += 1


func _freeze_recursive(value: Variant, keep, path: String, key: int) -> Variant:
	if value is Array:
		var source: Array = value
		var copy: Array
		if source.is_typed():
			copy = Array([], source.get_typed_builtin(), source.get_typed_class_name(), source.get_typed_script())
		else:
			copy = []
		var claim := _freeze_claim(source, key, copy)
		copy = claim[0]
		if not claim[1]:
			return copy
		for i in source.size():
			copy.append(_freeze_value(source[i], keep, path))
		return copy
	var source: Dictionary = value
	var copy: Dictionary = {}
	var claim := _freeze_claim(source, key, copy)
	copy = claim[0]
	if not claim[1]:
		return copy
	for dict_key in source:
		var item = source[dict_key]
		if keep != null and (keep as Dictionary).has(dict_key):
			copy[dict_key] = _encode_ref(item, hash(path) ^ hash(dict_key))
		elif typeof(dict_key) == TYPE_ARRAY or typeof(dict_key) == TYPE_DICTIONARY:
			copy[_encode_ref(dict_key, hash(path) ^ hash(dict_key))] = _freeze_value(item, keep,
				path + "[" + str(dict_key) + "]")
		else:
			copy[dict_key] = _freeze_value(item, keep, path + "[" + str(dict_key) + "]")
	return copy


## A container's copy: a shallow copy when its immediate children are already frozen (the
## maps of records are the common case: one lookup per value), else a recursive copy that
## registers every nested container as it goes, so aliasing and cycles stay exact. The
## recursive copy is the one that keeps two fields that shared a container (a board's child
## list and a robot's own item dictionary, say) sharing it after a restore: a native deep
## copy would give each path its own, and a write through one would diverge from the other.
func _freeze_native(value: Variant, keep, path: String, key: int) -> Variant:
	# A Dictionary of records (the SWF path/name maps) shares its values with the array of
	# records already frozen: a shallow copy plus one lookup per value is enough. A record
	# array gets its kept entries put back as live references (they are opaque).
	if (value is Dictionary and keep != null) or _children_known(value):
		var shallow = value.duplicate()
		var claim := _freeze_claim(value, key, shallow)
		shallow = claim[0]
		if not claim[1]:
			return shallow
		if value is Array:
			for i in (value as Array).size():
				_share_or_freeze_child((value as Array)[i], shallow, i, keep, path + "[" + str(i) + "]")
		else:
			for dict_key in value:
				_share_or_freeze_child((value as Dictionary)[dict_key], shallow, dict_key, keep,
					path + "[" + str(dict_key) + "]")
		return shallow
	var copy = value.duplicate(true)
	var claim := _freeze_claim(value, key, copy)
	copy = claim[0]
	if not claim[1]:
		return copy
	_freeze_relink(value, copy, keep, path)
	return copy


## A keep_keys field is a map of records: its immediate record entries are the only
## containers another field shares (the SWF `_records` array and its `_by_path_rec` /
## `_by_name` / `_waiting` maps), and nothing under a record is shared with anything else
## (its `art` arrays are made per record). Copy it in one native deep copy and register just
## its immediate entries, so the other maps find them; a full walk of every art entry would
## cost more than the whole rest of the keyframe.
func _freeze_keep_map(value: Variant, keep, path: String, key: int) -> Variant:
	var placeholder: Variant = _empty_container(value)
	var claim := _freeze_claim(value, key, placeholder)
	var copy = claim[0]
	if not claim[1]:
		return copy
	# A map's own keys can be the kept ones (a record Dictionary), and so can an entry's
	# (the `_records` array: one record Dictionary per slot).
	if value is Dictionary and keep != null:
		_apply_keep(value, copy, keep, path, 0)
	if value is Array:
		var source: Array = value
		for i in source.size():
			copy[i] = _freeze_keep_item(source[i], keep, path)
		return copy
	var source: Dictionary = value
	for dict_key in source:
		if keep != null and (keep as Dictionary).has(dict_key):
			continue
		copy[dict_key] = _freeze_keep_item(source[dict_key], keep, path)
	return copy


## An empty Array (with the source's type and size) or Dictionary, the placeholder a keep-map
## value is claimed with before it is filled.
func _empty_container(value: Variant) -> Variant:
	if value is Array:
		var source: Array = value
		var made: Array
		if source.is_typed():
			made = Array([], source.get_typed_builtin(), source.get_typed_class_name(), source.get_typed_script())
		else:
			made = []
		made.resize(source.size())
		return made
	return {}


## Claim one immediate entry of a keep map: [copy, true] when this call owned the copy and
## must fill it, [copy, false] when it was already frozen (or owned) by another map.
func _freeze_claim_keep_item(item: Variant, path: String) -> Array:
	var kind := typeof(item)
	if kind == TYPE_OBJECT:
		_freeze_note_object(item, path)
		return [item, false]
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
		return [item, false]
	return _freeze_claim(item, _freeze_key(item), _empty_container(item))


## One immediate entry of a keep map, copied without walking under a record: its top-level
## object values are noted, its kept keys become live-reference markers, and every other
## value is a native deep copy.
func _freeze_keep_item(item: Variant, keep, path: String) -> Variant:
	var claim := _freeze_claim_keep_item(item, path)
	if claim[1]:
		_freeze_fill_claim(item, claim[0], keep, path)
	return claim[0]


## Fill a claimed keep-map entry in place: kept keys become live-reference markers, direct
## objects are noted, and everything else is a native deep copy (nothing under a record is
## walked, so an art entry costs one native copy, not a GDScript walk).
func _freeze_fill_claim(item: Variant, copy: Variant, keep, path: String) -> void:
	if item is Array:
		var source: Array = item
		var deep: Array = source.duplicate(true)
		for i in deep.size():
			copy[i] = deep[i]
		return
	var record: Dictionary = item
	for dict_key in record:
		var value = record[dict_key]
		if keep != null and (keep as Dictionary).has(dict_key):
			copy[dict_key] = _encode_ref(value, hash(path) ^ hash(dict_key))
			continue
		var value_kind := typeof(value)
		if value_kind == TYPE_OBJECT:
			_freeze_note_object(value, path)
			copy[dict_key] = value
		elif value_kind == TYPE_ARRAY or value_kind == TYPE_DICTIONARY:
			copy[dict_key] = value.duplicate(true)
		else:
			copy[dict_key] = value


## Re-link a native deep copy to the copies other fields already made: the deep copy alone
## gives each path its own container, so two fields that shared one (a board's child list and
## a robot's own item dictionary, say) would restore as two and a later write through one
## would diverge from the other. Walk the copy beside its live container, replacing a child
## another field froze with that copy and registering the rest; kept entries stay live
## references (opaque) and are not walked.
func _freeze_relink(source: Variant, copy: Variant, keep, path: String) -> void:
	if source is Array:
		var from: Array = source
		var to: Array = copy
		for i in from.size():
			var item = from[i]
			var kind := typeof(item)
			if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
				_freeze_relink_child(item, to, i, keep, path)
			elif kind == TYPE_OBJECT:
				_freeze_note_object(item, path)
		return
	var from: Dictionary = source
	var to: Dictionary = copy
	for dict_key in from:
		var item = from[dict_key]
		if keep != null and (keep as Dictionary).has(dict_key):
			to[dict_key] = _encode_ref(item, hash(path) ^ hash(dict_key))
			continue
		var kind := typeof(item)
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			_freeze_relink_child(item, to, dict_key, keep, path)
		elif kind == TYPE_OBJECT:
			_freeze_note_object(item, path)


## One container child of a native copy: the frozen copy another field already made, else the
## deep copy itself, registered before the walk so a cycle ends here.
func _freeze_relink_child(item: Variant, copy_parent, slot, keep, path: String) -> void:
	var copied = copy_parent[int(slot)] if copy_parent is Array else copy_parent[slot]
	if typeof(copied) != typeof(item):
		# (a kept entry was replaced by a marker: never walked, but stay safe)
		return
	var bucket_key := _freeze_key(item)
	var claim := _freeze_claim(item, bucket_key, copied)
	if copy_parent is Array:
		copy_parent[int(slot)] = claim[0]
	else:
		copy_parent[slot] = claim[0]
	if not claim[1]:
		return
	_freeze_relink(item, claim[0], keep, path)


## One immediate child of a shallow copy: the frozen copy another field already made, else a
## fresh freeze of the live child.
func _share_or_freeze_child(item: Variant, copy_parent, slot, keep, path: String) -> void:
	var kind := typeof(item)
	if kind == TYPE_OBJECT:
		_freeze_note_object(item, path)
		return
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
		return
	var found = _freeze_lookup(item, _freeze_key(item))
	if found != null:
		if copy_parent is Array:
			copy_parent[int(slot)] = found
		else:
			copy_parent[slot] = found
		return
	var frozen = _freeze_value(item, keep, path)
	if copy_parent is Array:
		copy_parent[int(slot)] = frozen
	else:
		copy_parent[slot] = frozen


## True when every immediate container child of `value` was already frozen, so a shallow
## copy of the container itself is enough (the maps of records are the common case).
func _children_known(value: Variant) -> bool:
	if value is Array:
		for item in value:
			var kind := typeof(item)
			if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
				if _freeze_lookup(item, _freeze_key(item)) == null:
					return false
		return true
	for dict_key in value:
		var item = (value as Dictionary)[dict_key]
		var kind := typeof(item)
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			if _freeze_lookup(item, _freeze_key(item)) == null:
				return false
	return true


## Replace a record Dictionary's kept keys with live references (opaque data is not copied).
func _apply_keep(source: Dictionary, copy: Dictionary, keep: Dictionary, path: String, index: int) -> void:
	for dict_key in keep:
		if source.has(dict_key):
			copy[dict_key] = _encode_ref(source[dict_key], hash(path) ^ index ^ hash(dict_key))


# ---------------------------------------------------------------------------------------
# Deferred capture: field schemas
# ---------------------------------------------------------------------------------------

## The script identity for the schema caches: two inner classes of one script share the
## class name and resource path, so an empty path falls back to the script instance.
static func _script_cache_key(object: Object) -> String:
	var script: Script = object.get_script() as Script
	if script == null:
		return ""
	if script.resource_path.is_empty():
		return "@" + str(script.get_instance_id())
	return script.resource_path


## Field descriptors `[name, usage, stamp, by_ref, read_only, cycle]` for a node's storage
## properties (the `script` pseudo-property and metadata are handled here). Cached per
## class, script, root-ness and the complete metadata name list, so the key covers every
## field: two different schemas never share it.
func _snapshot_node_props(node: Node, script_path: String, is_root: bool) -> Array:
	var meta_names := node.get_meta_list()
	var cache_key := "p|" + String(node.get_class()) + "|" + _script_cache_key(node) + "|" + str(is_root) + "|"
	for meta_name in meta_names:
		cache_key += String(meta_name) + "\u001f"
	var cached = _field_schemas.get(cache_key)
	if cached == null:
		var schema: Array = []
		var names: Array = []
		var node_class := String(node.get_class())
		var filtering := not _skip_props_config.is_empty() or (is_root and not _root_skip_props_config.is_empty())
		for property in _property_cache_for(node).props:
			var name := String(property.name)
			if name == "script" or name.begins_with("metadata/"):
				continue
			if filtering and _prop_skipped(node_class, name, is_root):
				continue
			schema.append([name, int(property.usage), "", false, false, false])
			names.append(name)
		for meta_name in meta_names:
			var name := "metadata/" + String(meta_name)
			if filtering and _prop_skipped(node_class, name, is_root):
				continue
			schema.append([name, PROPERTY_USAGE_STORAGE, "", false, false, false])
			names.append(name)
		cached = [schema, names]
		_field_schemas[cache_key] = cached
	var values: Array = []
	for name in (cached[1] as Array):
		values.append(node.get(name))
	return [cached[0], values]


## The same for a plain object: no metadata and no property filtering, as `_capture_object`.
func _snapshot_object_props(object: Object, script_path: String) -> Array:
	var cache_key := "o|" + String(object.get_class()) + "|" + _script_cache_key(object)
	var cached = _field_schemas.get(cache_key)
	if cached == null:
		var schema: Array = []
		var names: Array = []
		for property in _property_cache_for(object).props:
			var name := String(property.name)
			if name == "script":
				continue
			schema.append([name, int(property.usage), "", false, false, false])
			names.append(name)
		cached = [schema, names]
		_field_schemas[cache_key] = cached
	var values: Array = []
	for name in (cached[1] as Array):
		values.append(object.get(name))
	return [cached[0], values]


## A node's (or object's) script vars, with the config's skip/by-reference/frame-stamp rules.
func _snapshot_vars(object: Object, script_path: String) -> Array:
	var cache := _property_cache_for(object)
	var cache_key := "v|" + String(object.get_class()) + "|" + _script_cache_key(object)
	var cached = _field_schemas.get(cache_key)
	var stamp_names := {}
	if cached == null:
		var schema: Array = []
		var names: Array = []
		var frame_stamps: Array = _config.get("frame_stamps", {}).get(script_path, [])
		for property in cache.vars:
			var name := String(property.name)
			if _has_config_name("skip_vars", script_path, name) or _has_config_name("skip_vars", "*", name):
				continue
			var by_ref := _has_config_name("by_reference", script_path, name)
			var read_only: bool = (cache.getter_only as Dictionary).has(name)
			schema.append([name, int(property.usage), "", by_ref, read_only, false])
			names.append(name)
			if _name_in(frame_stamps, name):
				stamp_names[name] = true
		cached = [schema, names, stamp_names]
		_field_schemas[cache_key] = cached
	var names: Array = cached[1]
	var schema: Array = cached[0]
	var stamps: Dictionary = cached[2]
	var values: Array = []
	if stamps.is_empty():
		for name in names:
			values.append(object.get(name))
		return [schema, values]
	# A frame stamp stores an int value relative to the capture frame (a zero stays raw), so
	# this record needs its own descriptor array.
	var applied: Array = []
	for j in names.size():
		var name := String(names[j])
		var value = object.get(name)
		var stamp := ""
		if stamps.has(name) and typeof(value) == TYPE_INT:
			if int(value) > 0:
				value = int(value) - capture_frame
				stamp = "rel"
			else:
				stamp = "raw"
		var desc: Array = schema[j]
		applied.append([desc[0], desc[1], stamp, desc[3], desc[4], desc[5]])
		values.append(value)
	return [applied, values]


func _snapshot_shader(material: ShaderMaterial) -> Array:
	var schema: Array = []
	var names: Array = []
	var shader := material.shader
	if shader != null:
		for uniform in shader.get_shader_uniform_list():
			var name := str(uniform.get("name", ""))
			if name.is_empty():
				continue
			schema.append([name, 0, "", false, false, false])
			names.append(name)
	var values: Array = []
	for name in names:
		values.append(material.get_shader_parameter(name))
	return [schema, values]


func _snapshot_signals(object: Object) -> Array:
	var signals: Array = []
	for name in _signal_names_for(object):
		for connection in object.get_signal_connection_list(name):
			signals.append([name, connection.get("callable"), int(connection.get("flags", 0))])
	return signals


# ---------------------------------------------------------------------------------------
# Deferred capture: assembly
# ---------------------------------------------------------------------------------------

func _deferred_pack(index: int) -> void:
	var schemas = _frozen_schemas[index]
	var values = _frozen_values[index]
	var sections := [-1, null, -1, null, -1, null, -1, null]
	for section in 4:
		var schema = schemas[section]
		if schema == null or (schema as Array).is_empty():
			continue
		sections[section * 2] = _intern_schema(schema)
		sections[section * 2 + 1] = values[section]
	_sections.append(sections)


func _deferred_pack_statics() -> void:
	if _static_frozen_schema == null:
		_static_schema = -1
		_static_blob = null
		_static_scripts = []
		return
	_static_schema = _intern_schema(_static_frozen_schema)
	_static_blob = true


## Put every captured node and object back into its captured state.
func restore(stamp_base: int) -> Dictionary:
	_ensure_finished()
	var started := Time.get_ticks_usec()
	var missing: Array[String] = []
	var report: Dictionary = {"missing": missing, "detached": 0, "reparented": 0,
		"props_set": 0, "vars_set": 0, "signals_changed": 0, "msec": 0.0}
	var missing_seen := {}
	var skipped := {}
	var shared_state := {"chunks": {}}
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
	capture_frame = Engine.get_process_frames()
	_records = []
	_sections = []
	_refs = []
	_new_refs = []
	_chunks = null
	_chunk_step = LayerStore.new()
	_chunk_step.base = previous._chunks if previous != null else null
	_ref_slots = null
	_ref_step = LayerStore.new()
	_ref_step.base = previous._ref_slots if previous != null else null
	_chunk_buckets = {}
	_chunk_used = {}
	_container_count = 0
	_raw_used = 0
	_raw_sections = []
	_raw_statics = []
	_seen_node_by_id = {}
	_seen_object_by_id = {}
	_static_seen = {}
	_static_paths = {}
	_record_shared = []
	_ref_id_index = {}
	if previous != null:
		for i in previous._refs.size():
			var previous_ref = previous._refs[i]
			if typeof(previous_ref) == TYPE_OBJECT and is_instance_valid(previous_ref):
				_ref_id_index[previous_ref.get_instance_id()] = i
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
	_deferred = false
	_deferred_done = true
	_deferred_index = 0
	_frozen_schemas = []
	_frozen_values = []
	_frozen_section_count = 0
	_static_frozen_schema = null
	_static_frozen_values = []
	_frozen_static_count = 0
	_freeze_buckets = []
	_freeze_locks = []
	_freeze_objects = []
	_freeze_jobs = []
	_freeze_state = {}
	_freeze_lock = null
	_freeze_queue_lock = null
	_freeze_threads = []
	_freeze_workers = []
	_freeze_keep_top = false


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
	for name in _signal_names_for(object):
		for connection in object.get_signal_connection_list(name):
			signals.append([name, connection.get("callable"), int(connection.get("flags", 0))])


func _signal_names_for(object: Object) -> Array:
	var node_class := String(object.get_class())
	var script: Script = object.get_script() as Script
	var key := node_class
	if script != null:
		var script_key := script.resource_path
		if script_key.is_empty():
			script_key = "@" + str(script.get_instance_id())
		key = node_class + "|" + script_key
	var cached = _signal_name_cache.get(key)
	if cached != null:
		return cached
	var names: Array = []
	for signal_info in object.get_signal_list():
		var name := str(signal_info.get("name", ""))
		if not name.is_empty():
			names.append(name)
	_signal_name_cache[key] = names
	return names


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
	var static_names := _static_names(script, script_path)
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

	# Every record's sections are encoded once. Encoding a container walks only its own body:
	# nested containers are markers into the chunk store, so an unchanged one is one shared
	# blob and is never copied again. Objects a value reaches are captured here, so the loop
	# picks up the records they add; a script met that way can add statics, so statics are
	# encoded again until no new one appears.
	var static_count := -1
	while true:
		while _sections.size() < _records.size():
			var index := _sections.size()
			_sections.append(_encode_record_sections(index))
		if static_count == _raw_statics.size():
			break
		static_count = _raw_statics.size()
		_encode_statics()
	_share_with_previous()
	_finish_capture()


# ---------------------------------------------------------------------------------------
# Chunks
# ---------------------------------------------------------------------------------------

## A container's chunk key: the field's key, then one mix per dictionary key or Array
## index. It only has to stay stable between two captures of the same shape; a changed
## shape simply writes a new chunk. Two live containers that would share a key are salted
## apart, so one key always names one container.
static func _mix_key(base: int, part: int) -> int:
	var h := (base * 1000003 + part) & _RAW_MASK
	h = h ^ (h >> 29)
	return (h * 1000003 + 0x5bd1e995) & _RAW_MASK


func _field_key(record: Array, section_id: int, name: String) -> int:
	var h := _mix_key(hash(String(record[R_PATH])), section_id)
	return _mix_key(h, hash(name))


func _child_key(parent_key: int, part: int) -> int:
	return _mix_key(parent_key, _mix_key(part, 0x51ED270B))


func _chunk_key_for(value: Variant) -> int:
	var key := _hash_key(value)
	var bucket: Array = _chunk_buckets.get(key, [])
	for entry in bucket:
		if is_same(entry[0], value):
			return int(entry[1])
	return -1


func _use_chunk_key(value: Variant, wanted: int) -> int:
	var raw := wanted & _RAW_BIT
	var key := wanted & _RAW_MASK
	while _chunk_used.has(key | raw):
		key = _mix_key(key, 0x9E3779B1)
	key |= raw
	_chunk_used[key] = true
	var bucket_key := _hash_key(value)
	var bucket: Array = _chunk_buckets.get(bucket_key, [])
	bucket.append([value, key])
	_chunk_buckets[bucket_key] = bucket
	return key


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

func _encode_container(value: Variant, kept: Variant, path: String, wanted: int) -> Variant:
	_container_count += 1
	var existing := _chunk_key_for(value)
	if existing >= 0:
		return {_MARK_CHUNK: existing}
	var leaf := _leaf_kind(value, kept)
	var key := _use_chunk_key(value, (wanted | _RAW_BIT) if leaf == _LEAF_PLAIN else wanted)
	if leaf == _LEAF_PLAIN:
		# No refs and no nested containers: the body is the live value's own bytes, and an
		# unchanged one is one C++ serialise-and-compare.
		_store_blob(key, var_to_bytes(value))
		return {_MARK_CHUNK: key}
	# A leaf that holds refs caches a small change signature (kept entries reduced), bounded
	# per image, so an unchanged record costs one signature compare, not a field re-encode.
	# The signature only covers the refs themselves, so a matching one still reaches every
	# object: an object's own vars can change while its place in the container does not.
	var previous_raw = _chunk_step.fetch_raw(key)
	var live_raw = null
	if previous_raw is PackedByteArray and leaf == _LEAF_REFS:
		live_raw = _leaf_signature(value, kept)
		if live_raw == previous_raw:
			_reach_leaf_refs(value, kept, path)
			return {_MARK_CHUNK: key}
	var before := _container_count
	var body
	if typeof(value) == TYPE_ARRAY:
		body = _encode_array_container(value, kept, path, key)
	else:
		body = _encode_dict_container(value, kept, path, key)
	var new_body := _store_chunk(key, body, path)
	var is_leaf := _container_count == before
	if is_leaf and leaf == _LEAF_REFS and new_body:
		if live_raw == null:
			live_raw = _leaf_signature(value, kept)
		if (live_raw as PackedByteArray).size() <= _RAW_MAX \
				and _raw_used + (live_raw as PackedByteArray).size() <= _RAW_BUDGET:
			(_chunk_step.raws as Dictionary)[key] = live_raw
			_raw_used += (live_raw as PackedByteArray).size()
	elif previous_raw is PackedByteArray:
		(_chunk_step.raws as Dictionary)[key] = false
	return {_MARK_CHUNK: key}


## An unchanged leaf's objects are still part of this image: reach each, as encoding the
## body would. Kept entries are opaque and are never walked.
func _reach_leaf_refs(value: Variant, kept: Variant, path: String) -> void:
	if value is Array:
		for item in value:
			if typeof(item) == TYPE_OBJECT:
				_reach_object(item, path)
		return
	var source: Dictionary = value
	for key in source:
		if kept != null and (kept as Dictionary).has(key):
			continue
		var item = source[key]
		if typeof(item) == TYPE_OBJECT:
			_reach_object(item, path + "[" + str(key) + "]")


## A leaf's cheap change signature: its values with kept entries reduced to a sentinel, so
## a kept timeline (opaque, never walked) does not make the signature big.
func _leaf_signature(value: Variant, kept: Variant) -> PackedByteArray:
	if not value is Dictionary or kept == null:
		return var_to_bytes(value)
	var copy: Dictionary = value.duplicate()
	for key in kept:
		if copy.has(key):
			copy[key] = 0
	return var_to_bytes(copy)


## A container with no nested containers is a leaf. A leaf with no Object/Callable values
## can be stored as its own bytes; a leaf with object refs can be compared as raw bytes.
func _leaf_kind(value: Variant, kept: Variant) -> int:
	if value is Array:
		var source: Array = value
		if source.is_typed():
			var builtin := source.get_typed_builtin()
			if builtin != TYPE_ARRAY and builtin != TYPE_DICTIONARY and builtin != TYPE_OBJECT \
					and builtin != TYPE_CALLABLE and builtin != TYPE_SIGNAL and builtin != TYPE_RID:
				return _LEAF_PLAIN
		var refs := false
		for item in source:
			var kind := typeof(item)
			if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
				return _LEAF_NONE
			if kind == TYPE_OBJECT:
				refs = true
			elif kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
				return _LEAF_NONE
		return _LEAF_REFS if refs else _LEAF_PLAIN
	var source: Dictionary = value
	var refs := false
	for item in source:
		if kept != null and (kept as Dictionary).has(item):
			continue
		var kind := typeof(source[item])
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			return _LEAF_NONE
		if kind == TYPE_OBJECT:
			refs = true
		elif kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
			return _LEAF_NONE
	return _LEAF_REFS if refs else _LEAF_PLAIN


## Store `blob` under `key` unless the previous image already holds the same bytes.
## Returns true when the blob was new.
func _store_blob(key: int, blob: PackedByteArray) -> bool:
	var previous = _chunk_step.fetch(key)
	if previous is PackedByteArray and previous == blob:
		return false
	(_chunk_step.blobs as Dictionary)[key] = blob
	_added_bytes += blob.size() + 64
	return true


func _store_chunk(key: int, body: Variant, path: String = "") -> bool:
	return _store_blob(key, var_to_bytes(body))


func _slice_key(parent_key: int, index: int) -> int:
	return _mix_key(parent_key, 0x51CE0000 + index)


func _encode_value(value: Variant, kept: Variant, path: String, wanted: int) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_OBJECT:
		if value == null:
			return null
		_reach_object(value, path)
		return _encode_ref(value, wanted)
	if kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
		return _encode_ref(value, wanted)
	if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
		return _encode_container(value, kept, path, wanted)
	return value


func _encode_array_container(source: Array, kept: Variant, path: String, parent_key: int) -> Variant:
	if source.size() <= _SLICE:
		return _encode_array_body(source, kept, path, parent_key)
	var meta = null
	if source.is_typed():
		meta = [source.get_typed_builtin(), String(source.get_typed_class_name())]
		var script = source.get_typed_script()
		meta.append(_encode_ref(script, _child_key(parent_key, 0x5C71)) if script != null else null)
	var slice_keys := PackedInt64Array()
	var slice_index := 0
	var start := 0
	while start < source.size():
		var end := mini(start + _SLICE, source.size())
		var items: Array = []
		for i in range(start, end):
			items.append(_encode_value(source[i], kept, path,
				_child_key(parent_key, _mix_key(i, 0x51ED270B))))
		_store_chunk(_slice_key(parent_key, slice_index), items)
		slice_keys.append(_slice_key(parent_key, slice_index))
		slice_index += 1
		start = end
	var body := {_MARK_SLICES: slice_keys, _MARK_SLICE_KIND: "array", _MARK_SIZE: source.size()}
	if meta != null:
		body[_MARK_TYPED] = meta
	return body


func _encode_dict_container(source: Dictionary, kept: Variant, path: String, parent_key: int) -> Variant:
	if source.size() <= _SLICE:
		return _encode_dict_body(source, kept, path, parent_key)
	var slice_keys := PackedInt64Array()
	var slice: Dictionary = {}
	var slice_index := 0
	for key in source:
		var pair := _encode_dict_entry(key, source[key], kept, path, parent_key)
		slice[pair[0]] = pair[1]
		if slice.size() >= _SLICE:
			_store_chunk(_slice_key(parent_key, slice_index), slice)
			slice_keys.append(_slice_key(parent_key, slice_index))
			slice_index += 1
			slice = {}
	if not slice.is_empty():
		_store_chunk(_slice_key(parent_key, slice_index), slice)
		slice_keys.append(_slice_key(parent_key, slice_index))
	return {_MARK_SLICES: slice_keys, _MARK_SLICE_KIND: "dict", _MARK_SIZE: source.size()}


func _encode_array_body(source: Array, kept: Variant, path: String, parent_key: int) -> Variant:
	if source.is_typed():
		var meta: Array = [source.get_typed_builtin(), String(source.get_typed_class_name())]
		var script = source.get_typed_script()
		meta.append(_encode_ref(script, _child_key(parent_key, 0x5C71)) if script != null else null)
		var items: Array = []
		for i in source.size():
			items.append(_encode_value(source[i], kept, path,
				_child_key(parent_key, _mix_key(i, 0x51ED270B))))
		return {_MARK_TYPED: meta, _MARK_ITEMS: items}
	var out: Array = []
	for i in source.size():
		out.append(_encode_value(source[i], kept, path,
			_child_key(parent_key, _mix_key(i, 0x51ED270B))))
	return out


func _encode_dict_body(source: Dictionary, kept: Variant, path: String, parent_key: int) -> Dictionary:
	var out: Dictionary = {}
	for key in source:
		var pair := _encode_dict_entry(key, source[key], kept, path, parent_key)
		out[pair[0]] = pair[1]
	return out


## One dictionary entry as [encoded key, encoded value]. A container key stays a live
## reference and is never walked; a kept value is a live reference too.
func _encode_dict_entry(key: Variant, value: Variant, kept: Variant, path: String, parent_key: int) -> Array:
	var wanted := _child_key(parent_key, _mix_key(hash(key), 0x2545F491))
	var key_kind := typeof(key)
	var encoded_key
	if key_kind == TYPE_OBJECT and key == null:
		encoded_key = null
	elif key_kind == TYPE_OBJECT or key_kind == TYPE_CALLABLE or key_kind == TYPE_SIGNAL \
			or key_kind == TYPE_RID:
		encoded_key = _encode_ref(key, wanted)
	elif key_kind == TYPE_ARRAY or key_kind == TYPE_DICTIONARY:
		encoded_key = _encode_ref(key, wanted)
	else:
		encoded_key = key
	if kept != null and (kept as Dictionary).has(key):
		return [encoded_key, _encode_ref(value, wanted)]
	return [encoded_key, _encode_value(value, kept, path + "[" + str(key) + "]", wanted)]


func _encode_ref(value: Variant, hint: int) -> Variant:
	if value == null:
		return null
	return {_MARK_REF: _ref_index(value, hint)}


func _ref_index(value: Variant, hint: int) -> int:
	# The ref table is shared by the freeze threads, so a lookup-and-append is atomic: one
	# slot per object, and one slot per unchanged kept value, however the threads interleave.
	if _freeze_lock != null:
		_freeze_lock.lock()
	if typeof(value) == TYPE_OBJECT and is_instance_valid(value):
		var id: int = (value as Object).get_instance_id()
		if _ref_id_index.has(id):
			var known := int(_ref_id_index[id])
			if _freeze_lock != null:
				_freeze_lock.unlock()
			return known
		var index := _ref_base + _new_refs.size()
		_new_refs.append(value)
		_ref_id_index[id] = index
		if _freeze_lock != null:
			_freeze_lock.unlock()
		return index
	# A kept value's slot is its structural place, not its content: an unchanged value keeps
	# the same marker and a changed one takes a new slot, so a section blob is only rewritten
	# when its own stored bytes change.
	var found = _ref_step.fetch(hint)
	if found != null and _same_ref(_ref_value_at(int(found)), value):
		if _freeze_lock != null:
			_freeze_lock.unlock()
		return int(found)
	var index := _ref_base + _new_refs.size()
	_new_refs.append(value)
	(_ref_step.blobs as Dictionary)[hint] = index
	if _freeze_lock != null:
		_freeze_lock.unlock()
	return index


func _ref_value_at(index: int) -> Variant:
	if index < _ref_base:
		return _previous._refs[index]
	return _new_refs[index - _ref_base]


func _encode_record_sections(index: int) -> Array:
	var record: Array = _records[index]
	var raw: Array = _raw_sections[index]
	var prev_index := int(_prev_index_by_id.get(int(record[R_ID]), -1))
	var previous_entry = null
	if prev_index >= 0 and _previous != null and prev_index < _previous._sections.size():
		previous_entry = _previous._sections[prev_index]
	var sections: Array = [-1, null, -1, null, -1, null, -1, null]
	for section_id in 4:
		var fields = raw[section_id]
		if fields == null or (fields as Array).is_empty():
			continue
		var part: Array
		if section_id == 3:
			part = _encode_signals(fields, previous_entry)
		else:
			part = _encode_section(fields, section_id, record, previous_entry)
		sections[section_id * 2] = part[0]
		sections[section_id * 2 + 1] = part[1]
	if previous_entry != null and _section_entry_equal(sections, previous_entry):
		return previous_entry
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


## A section of plain scalars can be stored as the live values themselves, so an
## unchanged one is one var_to_bytes compare instead of a decoded field-by-field check.
func _raw_section_values(fields: Array) -> Variant:
	var values: Array = []
	for field in fields:
		if bool(field[4]):
			return null
		var kind := typeof(field[1])
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY or kind == TYPE_OBJECT \
				or kind == TYPE_CALLABLE or kind == TYPE_SIGNAL or kind == TYPE_RID:
			return null
		values.append(field[1])
	return values


## True when every field of a section holding no containers still equals the previous
## image, compared straight against the decoded bytes, so the section is not encoded again.
func _section_scalar_equal(fields: Array, section_id: int, record: Array, previous_entry: Array) -> bool:
	var slot := section_id * 2
	var schema_index := int(previous_entry[slot])
	if schema_index < 0 or previous_entry[slot + 1] == null:
		return false
	var previous_schema: Array = _previous._schema_table[schema_index]
	if previous_schema.size() != fields.size():
		return false
	for j in fields.size():
		var field: Array = fields[j]
		var desc: Array = previous_schema[j]
		if String(field[0]) != String(desc[0]) or int(field[2]) != int(desc[1]) \
				or String(field[3]) != String(desc[2]) or bool(field[4]) != bool(desc[3]) \
				or bool(field[5]) != bool(desc[4]):
			return false
		var kind := typeof(field[1])
		if not bool(field[4]) and kind != TYPE_OBJECT and kind != TYPE_CALLABLE \
				and kind != TYPE_SIGNAL and kind != TYPE_RID \
				and kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
			continue
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			return false
	var decoded = bytes_to_var(previous_entry[slot + 1])
	if not decoded is Array or (decoded as Array).size() != fields.size():
		return false
	for j in fields.size():
		var field: Array = fields[j]
		var kind := typeof(field[1])
		if kind == TYPE_ARRAY or kind == TYPE_DICTIONARY:
			return false
		if bool(field[4]) or kind == TYPE_OBJECT or kind == TYPE_CALLABLE \
				or kind == TYPE_SIGNAL or kind == TYPE_RID:
			if not _encoded_ref_same(field[1], (decoded as Array)[j]):
				return false
		elif typeof((decoded as Array)[j]) != kind or field[1] != (decoded as Array)[j]:
			return false
	# The section is unchanged, but a value it holds can still be an object the new image
	# must capture (a dropped RefCounted or a detached node): reach it as encoding would.
	var record_path := String(record[R_PATH])
	var script_path := String(record[R_SCRIPT])
	for field in fields:
		if bool(field[4]) or typeof(field[1]) != TYPE_OBJECT:
			continue
		_reach_object(field[1], _field_path(record_path, section_id, String(field[0])))
	return true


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


func _encode_section(fields: Array, section_id: int, record: Array, previous_entry) -> Array:
	var slot := section_id * 2
	var previous_blob = previous_entry[slot + 1] if previous_entry != null else null
	var raw_values = _raw_section_values(fields)
	var raw_blob = var_to_bytes(raw_values) if raw_values != null else null
	if previous_entry != null and previous_blob is PackedByteArray:
		if raw_blob != null:
			if raw_blob == previous_blob:
				_stat_values += fields.size()
				_stat_shared += fields.size()
				return [int(previous_entry[slot]), previous_blob]
		elif _section_scalar_equal(fields, section_id, record, previous_entry):
			_stat_values += fields.size()
			_stat_shared += fields.size()
			return [int(previous_entry[slot]), previous_blob]
	var schema: Array = []
	var encoded: Array = []
	var script_path := String(record[R_SCRIPT])
	var record_path := String(record[R_PATH])
	for field in fields:
		var name := String(field[0])
		var stamp := String(field[3])
		var by_ref := bool(field[4])
		var read_only := bool(field[5])
		var value_encoded
		if raw_values != null:
			value_encoded = field[1]
		elif by_ref:
			value_encoded = _encode_ref(field[1], _field_key(record, section_id, name))
		else:
			var keep: Array = _keep_keys(script_path, name) if section_id == 1 else []
			value_encoded = _encode_value(field[1], _kept_set(keep),
				_field_path(record_path, section_id, name), _field_key(record, section_id, name))
		schema.append([name, int(field[2]), stamp, by_ref, read_only, false])
		encoded.append(value_encoded)
	if raw_values != null:
		encoded = raw_values
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = raw_blob if raw_blob != null else var_to_bytes(encoded)
	var reused := false
	if previous_blob is PackedByteArray and previous_blob == blob:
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
	var previous_blob = previous_entry[S_SIGNALS + 1] if previous_entry != null else null
	var schema: Array = []
	var encoded: Array = []
	for i in fields.size():
		var connection = fields[i]
		schema.append([String(connection[0]), int(connection[2])])
		encoded.append(_encode_ref(connection[1], _mix_key(hash(String(connection[0])), i)))
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = var_to_bytes(encoded)
	var reused := false
	if previous_blob is PackedByteArray and previous_blob == blob:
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
	for static_entry in _raw_statics:
		var name := String(static_entry[2])
		var stamp := String(static_entry[6])
		var by_ref := bool(static_entry[7])
		var value_encoded
		if by_ref:
			value_encoded = _encode_ref(static_entry[4], _mix_key(hash(String(static_entry[3])), 0x1234567))
		else:
			value_encoded = _encode_value(static_entry[4], null, String(static_entry[3]),
				_mix_key(hash(String(static_entry[3])), 0x1234567))
		schema.append([String(static_entry[1]), name, int(static_entry[5]), stamp, by_ref,
			false, false])
		encoded.append(value_encoded)
		scripts.append(static_entry[0])
	var schema_index := _intern_schema(schema)
	var blob: PackedByteArray = var_to_bytes(encoded)
	if _previous != null and _previous._static_blob is PackedByteArray \
			and _previous._static_blob == blob:
		blob = _previous._static_blob
	else:
		_added_bytes += blob.size()
	_static_schema = schema_index
	_static_blob = blob
	_static_scripts = scripts
	_stat_values += _raw_statics.size()
	if _previous != null and _previous._static_blob is PackedByteArray and blob == _previous._static_blob:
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


func _same_ref(a: Variant, b: Variant) -> bool:
	var kind := typeof(a)
	if kind == TYPE_CALLABLE:
		return _same_callable(a, b)
	if kind == TYPE_OBJECT or kind == TYPE_ARRAY or kind == TYPE_DICTIONARY \
			or kind in _PACKED_TYPES:
		return is_same(a, b)
	return is_same(a, b) or a == b


## `Callable` equality, `is_same` and `hash` compare only the object and the method: every
## bind of one method equals every other bind, so a bound argument change would never make
## a stored ref stale. Compare the bound arguments too (recursively: an argument can be a
## Callable itself). Two callables that only share object and method are different values.
func _same_callable(a: Callable, b: Variant) -> bool:
	if typeof(b) != TYPE_CALLABLE:
		return false
	var other: Callable = b
	if not is_same(a.get_object(), other.get_object()):
		return false
	if a.get_method() != other.get_method():
		return false
	var left := a.get_bound_arguments()
	var right := other.get_bound_arguments()
	if left.size() != right.size():
		return false
	for i in left.size():
		if not _same_ref(left[i], right[i]):
			return false
	return true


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
	_chunks = _chunk_step
	_chunk_step = null
	_ref_slots = _ref_step
	_ref_step = null
	_chunk_buckets = {}
	_chunk_used = {}
	_previous = null
	_prev_index_by_id = {}
	_raw_sections = []
	_raw_statics = []
	_seen_node_by_id = {}
	_seen_object_by_id = {}
	_static_seen = {}
	_static_paths = {}
	_record_shared = []
	_ref_id_index = {}


# ---------------------------------------------------------------------------------------
# Decoding (restore, digest/diff, and the test probes)
# ---------------------------------------------------------------------------------------

func _decode_section(entry: Array, section_id: int, shared_state: Dictionary) -> Dictionary:
	var schema_index := int(entry[section_id])
	var blob = entry[section_id + 1]
	if schema_index < 0 or blob == null:
		return {"schema": [], "values": []}
	var schema: Array = _schema_table[schema_index]
	if _deferred:
		return {"schema": schema, "values": _materialize_frozen_values(blob, shared_state)}
	var encoded = bytes_to_var(blob)
	var ctx := {"chunks": shared_state.get("chunks", {})}
	var values: Array = []
	for value in encoded:
		values.append(_materialize_value(value, ctx))
	return {"schema": schema, "values": values}


func _decode_static(shared_state: Dictionary) -> Dictionary:
	if _static_schema < 0:
		return {"schema": [], "values": []}
	if _deferred:
		if _static_frozen_values.is_empty():
			return {"schema": [], "values": []}
		return {"schema": _schema_table[_static_schema],
			"values": _materialize_frozen_values(_static_frozen_values, shared_state)}
	if _static_blob == null:
		return {"schema": [], "values": []}
	var schema: Array = _schema_table[_static_schema]
	var encoded = bytes_to_var(_static_blob)
	var ctx := {"chunks": shared_state.get("chunks", {})}
	var values: Array = []
	for value in encoded:
		values.append(_materialize_value(value, ctx))
	return {"schema": schema, "values": values}


## Fresh copies of a frozen section's values, one per frozen container (aliasing and cycles
## rebuilt from the shared identity registry). The image's frozen values are never mutated.
func _materialize_frozen_values(values: Array, shared_state: Dictionary) -> Array:
	var cache = shared_state.get("frozen")
	if cache == null:
		cache = {}
		shared_state["frozen"] = cache
	var out: Array = []
	for value in values:
		out.append(_materialize_frozen(value, cache))
	return out


func _materialize_frozen(value: Variant, cache: Dictionary) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_DICTIONARY:
		var dict: Dictionary = value
		if dict.size() == 1 and dict.has(_MARK_REF):
			var ref_index := int(dict[_MARK_REF])
			return _refs[ref_index] if ref_index >= 0 and ref_index < _refs.size() else null
		if dict.size() == 1 and dict.has(_MARK_KEPT):
			return dict[_MARK_KEPT]
	if kind != TYPE_ARRAY and kind != TYPE_DICTIONARY:
		return value
	var found = _frozen_clone_lookup(value, cache)
	if found != null:
		return found
	if kind == TYPE_ARRAY:
		var source: Array = value
		var copy: Array
		if source.is_typed():
			copy = Array([], source.get_typed_builtin(), source.get_typed_class_name(), source.get_typed_script())
		else:
			copy = []
		_frozen_clone_register(source, copy, cache)
		for item in source:
			copy.append(_materialize_frozen(item, cache))
		return copy
	var source: Dictionary = value
	var copy: Dictionary = {}
	_frozen_clone_register(source, copy, cache)
	for key in source:
		copy[_materialize_frozen(key, cache)] = _materialize_frozen(source[key], cache)
	return copy


func _frozen_clone_lookup(value: Variant, cache: Dictionary):
	var bucket = cache.get(_freeze_key(value))
	if bucket == null:
		return null
	for entry in bucket:
		if is_same(entry[0], value):
			return entry[1]
	return null


func _frozen_clone_register(value: Variant, copy: Variant, cache: Dictionary) -> void:
	cache.get_or_add(_freeze_key(value), []).append([value, copy])


func _materialize_value(value: Variant, ctx: Dictionary) -> Variant:
	var kind := typeof(value)
	if kind == TYPE_DICTIONARY:
		var dict: Dictionary = value
		if dict.size() == 1 and dict.has(_MARK_CHUNK):
			return _materialize_chunk(int(dict[_MARK_CHUNK]), ctx)
		if dict.has(_MARK_REF):
			var ref_index := int(dict[_MARK_REF])
			return _refs[ref_index] if ref_index >= 0 and ref_index < _refs.size() else null
		if dict.has(_MARK_TYPED):
			var typed := _make_typed_empty(dict, ctx)
			for item in dict[_MARK_ITEMS]:
				typed.append(_materialize_value(item, ctx))
			return typed
		var out: Dictionary = {}
		for key in dict:
			var materialized_key: Variant = _materialize_value(key, ctx)
			out[materialized_key] = _materialize_value(dict[key], ctx)
		return out
	if kind == TYPE_ARRAY:
		var out: Array = []
		for item in value:
			out.append(_materialize_value(item, ctx))
		return out
	return value


## One chunk decoded once per call: the cache is registered before the body is filled, so
## a container that contains itself is rebuilt as one shared, self-containing value.
func _materialize_chunk(key: int, ctx: Dictionary) -> Variant:
	var chunks: Dictionary = ctx.chunks
	if chunks.has(key):
		return chunks[key]
	var blob = _chunks.fetch(key) if _chunks != null else null
	if blob == null:
		return null
	if key & _RAW_BIT:
		var plain = bytes_to_var(blob)
		chunks[key] = plain
		return plain
	var body = bytes_to_var(blob)
	if typeof(body) == TYPE_DICTIONARY and (body as Dictionary).has(_MARK_SLICES):
		return _materialize_sliced(key, body, ctx)
	if typeof(body) == TYPE_DICTIONARY and (body as Dictionary).has(_MARK_TYPED):
		var typed := _make_typed_empty(body, ctx)
		chunks[key] = typed
		for item in (body as Dictionary)[_MARK_ITEMS]:
			typed.append(_materialize_value(item, ctx))
		return typed
	if typeof(body) == TYPE_DICTIONARY:
		var out: Dictionary = {}
		chunks[key] = out
		for body_key in body:
			out[_materialize_value(body_key, ctx)] = _materialize_value((body as Dictionary)[body_key], ctx)
		return out
	var array: Array = []
	chunks[key] = array
	for item in body:
		array.append(_materialize_value(item, ctx))
	return array


func _materialize_sliced(key: int, body: Dictionary, ctx: Dictionary) -> Variant:
	var chunks: Dictionary = ctx.chunks
	var slice_keys: PackedInt64Array = body[_MARK_SLICES]
	if String(body[_MARK_SLICE_KIND]) == "dict":
		var out: Dictionary = {}
		chunks[key] = out
		for slice_key in slice_keys:
			var part = _decode_slice(slice_key)
			if part is Dictionary:
				for part_key in part:
					out[_materialize_value(part_key, ctx)] = _materialize_value((part as Dictionary)[part_key], ctx)
		return out
	var array: Array = []
	if body.has(_MARK_TYPED):
		array = _make_typed_empty(body, ctx)
	chunks[key] = array
	for slice_key in slice_keys:
		var part = _decode_slice(slice_key)
		if part is Array:
			for item in part:
				array.append(_materialize_value(item, ctx))
	return array


func _decode_slice(slice_key: int) -> Variant:
	if _chunks == null:
		return null
	var blob = _chunks.fetch(slice_key)
	return bytes_to_var(blob) if blob != null else null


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


## A script's variable names and usages, cached per path (the static_vars schema).
func _static_names(script: Script, script_path: String) -> Dictionary:
	var key := script_path
	if key.is_empty():
		key = "@" + str(script.get_instance_id())
	var cached = _static_name_cache.get(key)
	if cached != null:
		return cached
	var names := {}
	for property in script.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			names[String(property.name)] = int(property.usage)
	_static_name_cache[key] = names
	return names


func _property_cache_for(object: Object) -> Dictionary:
	var node_class := String(object.get_class())
	var script: Script = object.get_script() as Script
	var key := node_class
	if script != null:
		var script_key := script.resource_path
		if script_key.is_empty():
			script_key = "@" + str(script.get_instance_id())
		key = node_class + "|" + script_key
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


## Alias-table key: a cheap bucket hint, resolved exactly with is_same. It samples a few
## entries two levels down (a container contributes its size and a few children), so the
## buckets stay small without walking a whole value; a cyclic value is safe because the
## recursion stops and nothing is compared for equality here.
func _hash_key(value: Variant, kept: Variant = null) -> int:
	return _sample_hash(value, 0)


static func _sample_hash(value: Variant, depth: int) -> int:
	var kind := typeof(value)
	if kind == TYPE_ARRAY:
		var source: Array = value
		var size := source.size()
		var h := (17 + kind * 31) * 1000003 + size
		if depth < 2:
			for i in [0, size / 2, size - 1]:
				if i < 0 or i >= size:
					continue
				h = (h * 1000003 + _sample_hash(source[i], depth + 1)) & 0x7FFFFFFF
		return h
	if kind == TYPE_DICTIONARY:
		var source: Dictionary = value
		var h := (17 + kind * 31) * 1000003 + source.size()
		if depth < 2:
			var taken := 0
			for dict_key in source:
				h = (h * 1000003 + hash(dict_key)) & 0x7FFFFFFF
				h = (h * 1000003 + _sample_hash(source[dict_key], depth + 1)) & 0x7FFFFFFF
				taken += 1
				if taken >= 4:
					break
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
	_ensure_finished()
	var records := {}
	var order: Array = []
	var shared_state := {"chunks": {}}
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
			statics[key] = _token_static(decoded.values[j], desc)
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


## A static var's schema entry is [script_path, name, usage, stamp, by_ref, ...]: its stamp
## and by_ref slots are one place later than a member var's [name, usage, stamp, by_ref, ...].
func _token_static(value: Variant, desc: Array) -> String:
	if String(desc[3]) == "rel":
		return "stamp:past"
	if bool(desc[4]):
		return _token_kept(value)
	return _token(value)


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
		# A font file's glyph cache fills as text is drawn and never rewinds: the engine's
		# cache, not state (a rebuilt frame would differ only by the glyphs drawn since).
		if resource is FontFile and name.begins_with("cache/"):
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
	_ensure_finished()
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
	var shared_state := {"chunks": {}}
	view["props"] = _debug_entries(index, S_PROPS, shared_state)
	view["vars"] = _debug_entries(index, S_VARS, shared_state)
	view["params"] = _debug_entries(index, S_PARAMS, shared_state)
	return view


func _debug_entries(index: int, section_id: int, shared_state: Dictionary) -> Dictionary:
	_ensure_finished()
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
	_ensure_finished()
	if _deferred:
		return PackedByteArray()
	var positions := {"props": S_PROPS, "vars": S_VARS, "params": S_PARAMS, "signals": S_SIGNALS}
	if not positions.has(section):
		return null
	for i in _records.size():
		if _records[i][R_REF] == object:
			var blob = _sections[i][int(positions[section]) + 1]
			return blob if blob != null else PackedByteArray()
	return PackedByteArray()
