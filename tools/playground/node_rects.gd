extends RefCounted
## Where a generated scene's node draws on the stage, for the playground's inspector and diff
## panel. Preload this script; it has no `class_name`.
##
## A node carrying `swf_path` is measured by its own texture (Sprite2D, AnimatedSprite2D),
## its rect (Control), or, for a plain Node2D layout node, the union of the art it owns: its
## descendants until the next node with its own `swf_path`, which is measured on its own.
## Rects are in the stage viewport's coordinates (700×510 stage units).


## The visible nodes under `parent` that carry `swf_path` (art nodes, `swf_art`, skipped), in
## tree order: later entries draw later.
static func collect(parent: Node, out: Array[CanvasItem]) -> void:
	for child in parent.get_children():
		if child is CanvasItem:
			var item := child as CanvasItem
			if item.has_meta("swf_path") and not item.has_meta("swf_art") and item.is_visible_in_tree():
				out.append(item)
		collect(child, out)


## The first node under `parent` whose `swf_path` is `path`, preferring a visible one; or null.
static func find(parent: Node, path: String) -> CanvasItem:
	var hidden: CanvasItem = null
	var stack: Array[Node] = [parent]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
			if child is CanvasItem and child.has_meta("swf_path") and String(child.get_meta("swf_path")) == path:
				if (child as CanvasItem).is_visible_in_tree():
					return child
				if hidden == null:
					hidden = child
	return hidden


static func rect_of(item: CanvasItem) -> Rect2:
	if item is Sprite2D:
		var sprite := item as Sprite2D
		if sprite.texture == null:
			return Rect2()
		return sprite.get_global_transform() * sprite.get_rect()
	if item is AnimatedSprite2D:
		var animated := item as AnimatedSprite2D
		if animated.sprite_frames == null or animated.sprite_frames.get_frame_count(animated.animation) <= 0:
			return Rect2()
		var texture := animated.sprite_frames.get_frame_texture(animated.animation, animated.frame)
		if texture == null:
			return Rect2()
		var local := Rect2(Vector2.ZERO, texture.get_size())
		if animated.centered:
			local.position -= texture.get_size() * 0.5
		local.position += animated.offset
		return animated.get_global_transform() * local
	if item is Control:
		return (item as Control).get_global_rect()
	return owned_art_rect(item)


## The union of the art drawn by `item` itself (its descendants until a node that belongs to
## a child layout node, which is measured on its own).
static func owned_art_rect(item: CanvasItem) -> Rect2:
	var rect := Rect2()
	var found := false
	for child in item.get_children():
		if not child is CanvasItem:
			continue
		var art := child as CanvasItem
		if art.has_meta("swf_path"):
			continue
		var child_rect := _subtree_art_rect(art)
		if not child_rect.has_area():
			continue
		rect = child_rect if not found else rect.merge(child_rect)
		found = true
	return rect


static func _subtree_art_rect(item: CanvasItem) -> Rect2:
	if item.has_meta("swf_art"):
		if item is Sprite2D or item is AnimatedSprite2D or item is Control:
			return rect_of(item)
	var rect := Rect2()
	var found := false
	for child in item.get_children():
		if not child is CanvasItem:
			continue
		var art := child as CanvasItem
		if art.has_meta("swf_path"):
			continue
		var child_rect := _subtree_art_rect(art)
		if not child_rect.has_area():
			continue
		rect = child_rect if not found else rect.merge(child_rect)
		found = true
	return rect


## Flash matrix [a, b, c, d, tx, ty] -> {x, y, sx, sy, rotation (degrees)}, as
## tools/compare/nodes.py `decompose` reads it.
static func decompose(matrix: Array) -> Dictionary:
	var a := float(matrix[0])
	var b := float(matrix[1])
	var c := float(matrix[2])
	var d := float(matrix[3])
	var sx := Vector2(a, b).length()
	var sy := Vector2(c, d).length() * signf(a * d - b * c)
	return {"x": float(matrix[4]), "y": float(matrix[5]), "sx": sx, "sy": sy,
		"rotation": rad_to_deg(atan2(b, a))}
