extends SceneTree
## HC5: derive tools/history/skip_props.json, the set of node storage properties a keyframe
## may read once and reuse, from measured evidence plus the project's own write sites.
##
## A property may be skipped only when all of these hold:
##  1. Measured: the HC5 profile saw it read at least MIN_READS times in the budget check's
##     round and never saw its value change on any node (skip_reads.json, produced by
##     `.scratch/hc5/profile.gd` and copied next to this script).
##  2. Not written by project code: no assignment (`.name =`, compound assignment), `set(`/
##     `set_deferred(`/`set_indexed(`, tween_property or animation/NodePath track under
##     scripts/ or tools/ names it (see _scan_writes).
##  3. Not engine-driven for its class: the property is not part of a transform, a Control's
##     layout/focus, a class's own animated/simulated state (see _engine_driven), not set by
##     a helper (`add_theme_*_override`, `set_owner`), not metadata and not an editor-only
##     `_` property.
##  4. Immutable value type: containers, objects, RIDs, callables and signals are excluded,
##     because reusing a reference could alias a value the game mutates later.
##
## The evidence must be captured with reuse OFF (`HC5_NOREUSE=1` in .scratch/hc5/profile.gd):
## a reuse-enabled probe would compare cached values with themselves and never see a change.
##
## Run (after copying the profile):
##   HC5_NOREUSE=1 godot ... --script res://.scratch/hc5/profile.gd
##   cp .scratch/hc5/reads.json tools/history/skip_reads.json
##   HOME=$PWD/.scratch/godot-home godot --headless --path . \
##     --script res://tools/history/generate_skip_props.gd

const EVIDENCE_PATH := "res://tools/history/skip_reads.json"
const OUTPUT_PATH := "res://tools/history/skip_props.json"
const SCAN_DIRS := ["res://scripts", "res://tools"]
const SCAN_EXTENSIONS := [".gd", ".tscn", ".tres"]
const MIN_READS := 10

## Value types that are copied, never aliased: safe to keep one copy per node.
const ALLOWED_TYPES := {
	"bool": true, "int": true, "float": true, "String": true, "StringName": true,
	"NodePath": true, "Vector2": true, "Vector2i": true, "Rect2": true, "Rect2i": true,
	"Vector3": true, "Vector3i": true, "Vector4": true, "Vector4i": true,
	"Color": true, "Transform2D": true, "Transform3D": true, "Basis": true,
	"Quaternion": true, "Plane": true, "AABB": true, "Projection": true,
}

## A node's transform: the engine writes these as nodes move, rotate, scale or are sized
## (a Node2D under a moved parent, a Control under a container).
const TRANSFORM_PROPS := [
	"position", "global_position", "rotation", "rotation_degrees", "global_rotation",
	"global_rotation_degrees", "scale", "global_scale", "skew", "global_skew",
	"transform", "global_transform", "top_level",
]

## A Control's layout: containers and anchors set these (the brief's "size/position under
## containers"), and focus is moved by the GUI system.
const CONTROL_PROPS := [
	"size", "custom_minimum_size", "pivot_offset", "anchor_left", "anchor_top",
	"anchor_right", "anchor_bottom", "anchors_preset", "offset_left", "offset_top",
	"offset_right", "offset_bottom", "layout_mode", "layout_direction",
	"grow_horizontal", "grow_vertical", "size_flags_horizontal", "size_flags_vertical",
	"size_flags_stretch_ratio", "focus_mode", "focus_behavior_recursive",
	"focus_neighbor_left", "focus_neighbor_right", "focus_neighbor_top",
	"focus_neighbor_bottom", "focus_next", "focus_previous", "mouse_filter",
	"mouse_default_cursor_shape", "mouse_behavior_recursive",
	"mouse_force_pass_scroll_events",
]

## Drawing state a parent or the renderer can change without a property assignment:
## `show()`/`hide()` change `visible` through a helper method (3 call sites), which the write
## scan cannot see. The other CanvasItem drawing properties are safe to reuse when no script
## assignment names them.
const CANVAS_PROPS := ["visible"]

## Per-class state the engine simulates, animates or scrolls. Applies to the class and its
## subclasses (see _engine_driven).
const CLASS_PROPS := {
	"Sprite2D": ["texture", "frame", "frame_coords"],
	"AnimatedSprite2D": ["sprite_frames", "animation", "frame", "playing", "autoplay", "speed_scale"],
	"Label": ["text", "text_direction", "language", "tab_stops", "visible_characters",
		"visible_ratio", "lines_skipped", "max_lines_visible", "uppercase", "ellipsis_char"],
	"RichTextLabel": ["text", "bbcode_enabled", "scroll_active", "scroll_following",
		"visible_characters", "visible_ratio"],
	"Range": ["value", "ratio", "min_value", "max_value", "allow_greater", "allow_lesser"],
	"ProgressBar": ["value", "max_value", "ratio", "show_percentage"],
	"TextureProgressBar": ["value", "max_value", "ratio", "texture_progress", "texture_under",
		"texture_over", "progress_offset", "texture_progress_offset"],
	"BaseButton": ["button_pressed", "disabled", "toggle_mode", "button_mask", "action_mode"],
	"Timer": ["time_left", "wait_time", "one_shot", "autostart", "paused"],
	"ScrollContainer": ["scroll_horizontal", "scroll_vertical", "scroll_horizontal_custom_step",
		"scroll_vertical_custom_step", "follow_focus"],
	"TabContainer": ["current_tab", "tab_alignment", "clip_tabs"],
	"TabBar": ["current_tab", "tab_count"],
	"ItemList": ["current", "item_count"],
	"OptionButton": ["selected", "item_count"],
	"AudioStreamPlayer": ["playing", "stream_paused", "stream", "autoplay"],
	"AudioStreamPlayer2D": ["playing", "stream_paused", "stream", "autoplay"],
	"CPUParticles2D": ["emitting", "amount", "lifetime", "explosiveness", "randomness",
		"speed_scale", "preprocess"],
	"GPUParticles2D": ["emitting", "amount", "lifetime", "explosiveness", "randomness",
		"speed_scale", "preprocess"],
	"TileMapLayer": ["tile_set", "tile_map_data"],
	"Camera2D": ["zoom", "offset", "drag_horizontal_enabled", "drag_vertical_enabled",
		"position_smoothing_enabled", "rotation_smoothing_enabled"],
	"AnimationPlayer": ["current_animation", "assigned_animation", "playback_default_blend_time",
		"speed_scale"],
	"LineEdit": ["text", "caret_column", "caret_blink", "scroll_offset", "selecting"],
	"TextEdit": ["text", "scroll_vertical", "scroll_horizontal", "caret_line", "caret_column"],
}

var _writes: Dictionary = {}


func _initialize() -> void:
	var evidence := _load_json(EVIDENCE_PATH)
	if evidence.is_empty():
		printerr("HC5: no evidence at " + EVIDENCE_PATH)
		quit(1)
		return
	_scan_writes()
	var classes: Dictionary = {}
	var skipped := 0
	var class_names: Array = []
	for key in evidence:
		var split := String(key).split("|", false, 1)
		if split.size() == 2 and not class_names.has(split[0]):
			class_names.append(split[0])
	class_names.sort()
	for cls in class_names:
		if not ClassDB.class_exists(cls) or not ClassDB.is_parent_class(cls, "Node"):
			continue
		var props: Array = []
		for property in ClassDB.class_get_property_list(cls):
			if not (int(property.usage) & PROPERTY_USAGE_STORAGE):
				continue
			var name := String(property.name)
			if not _skippable(cls, name, evidence):
				continue
			props.append(name)
		if not props.is_empty():
			props.sort()
			classes[cls] = props
			skipped += props.size()
	var output := {
		"version": 1,
		"generator": "tools/history/generate_skip_props.gd",
		"evidence": EVIDENCE_PATH,
		"rules": [
			"measured: read >= %d times and never changed in the HC5 budget round" % MIN_READS,
			"not written by scripts/ or tools/ assignments, set/set_deferred/set_indexed, tweens or NodePath tracks",
			"not engine-driven: transforms, Control layout/focus, class-simulated state, helper setters, metadata, editor-only",
			"immutable value type only (no containers, objects, RIDs, callables or signals)",
		],
		"classes": classes,
		"skipped_properties": skipped,
	}
	var file := FileAccess.open(OUTPUT_PATH, FileAccess.WRITE)
	if file == null:
		printerr("HC5: cannot write " + OUTPUT_PATH)
		quit(1)
		return
	file.store_string(JSON.stringify(output, "\t"))
	file.close()
	print("HC5: wrote %s: %d classes, %d properties, %d write names scanned" %
		[OUTPUT_PATH, classes.size(), skipped, _writes.size()])
	quit(0)


func _skippable(cls: String, name: String, evidence: Dictionary) -> bool:
	if name == "script" or name.begins_with("metadata/"):
		return false
	if name.begins_with("theme_override_") or name.begins_with("accessibility_"):
		return false
	# Set through helper methods rather than a property assignment.
	if name == "owner":
		return false
	var stat = evidence.get(cls + "|" + name)
	if stat == null or int(stat.get("reads", 0)) < MIN_READS or bool(stat.get("changed", true)):
		return false
	var types: Dictionary = stat.get("types", {})
	if types.is_empty():
		return false
	for type_name in types:
		if not ALLOWED_TYPES.has(String(type_name)):
			return false
	if _writes.has(name):
		return false
	return not _engine_driven(cls, name)


func _engine_driven(cls: String, name: String) -> bool:
	if name in TRANSFORM_PROPS and ClassDB.is_parent_class(cls, "CanvasItem"):
		return true
	if name in CONTROL_PROPS and ClassDB.is_parent_class(cls, "Control"):
		return true
	if name in CANVAS_PROPS and ClassDB.is_parent_class(cls, "CanvasItem"):
		return true
	for base in CLASS_PROPS:
		if ClassDB.is_parent_class(cls, base) and name in CLASS_PROPS[base]:
			return true
	return false


## Every property name written anywhere under scripts/ or tools/: `.name =` (and compound
## assignments, with or without an index), `set("name"`, `set_deferred("name"`,
## `set_indexed("name")`, `tween_property(..., "name")`, Animation/NodePath tracks and .tscn
## node property lines.
func _scan_writes() -> void:
	var assign := RegEx.new()
	assign.compile("\\.([A-Za-z_][A-Za-z0-9_]*)\\s*(?:\\[[^\\]\\n]*\\])?\\s*(?:\\+=|-=|\\*=|/=|%=|\\|=|&=|\\^=|=)(?!=)")
	var setter := RegEx.new()
	setter.compile("(?:^|[^A-Za-z0-9_])(?:set|set_deferred|set_indexed)\\s*\\(\\s*(?:&)?\"([^\"]+)\"")
	var tween := RegEx.new()
	tween.compile("tween_property\\s*\\([^,\\n]+,\\s*(?:NodePath\\s*\\(\\s*)?(?:&)?\"([^\"]+)\"")
	var track := RegEx.new()
	track.compile("(?:tracks/[0-9]+/path|path)\\s*=\\s*NodePath\\(\\s*\"([^\"]+)\"")
	var scene_prop := RegEx.new()
	scene_prop.compile("(?m)^[ \\t]*([A-Za-z_][A-Za-z0-9_]*)[ \\t]*=(?!=)")
	for root in SCAN_DIRS:
		_scan_dir(root, assign, setter, tween, track, scene_prop)


func _scan_dir(path: String, assign: RegEx, setter: RegEx, tween: RegEx, track: RegEx, scene_prop: RegEx) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while not entry.is_empty():
		if entry.begins_with("."):
			entry = dir.get_next()
			continue
		var full := path.path_join(entry)
		if dir.current_is_dir():
			_scan_dir(full, assign, setter, tween, track, scene_prop)
		else:
			var extension := ("." + entry.get_extension()).to_lower()
			if SCAN_EXTENSIONS.has(extension) and not full.ends_with("skip_props.json"):
				_scan_text(FileAccess.get_file_as_string(full), extension, assign, setter, tween, track, scene_prop)
		entry = dir.get_next()
	dir.list_dir_end()


func _scan_text(text: String, extension: String, assign: RegEx, setter: RegEx, tween: RegEx, track: RegEx, scene_prop: RegEx) -> void:
	for match in assign.search_all(text):
		_write(match.get_string(1))
	for match in setter.search_all(text):
		_write_track(match.get_string(1))
	for match in tween.search_all(text):
		_write_track(match.get_string(1))
	if extension == ".tscn" or extension == ".tres":
		for match in track.search_all(text):
			_write_track(match.get_string(1))
		for match in scene_prop.search_all(text):
			_write(match.get_string(1))


## A track path is "Node:property" or "Node:property:sub"; the property is the last segment.
func _write_track(path: String) -> void:
	_write(path.get_slice(":", path.get_slice_count(":") - 1))


func _write(name: String) -> void:
	if not name.is_empty():
		_writes[name] = true


func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}
