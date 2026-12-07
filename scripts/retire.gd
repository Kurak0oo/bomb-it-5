class_name Retire
## Where the app lets go of a node it made (a screen that closed, a bomb that went, a sound
## that ended). In the game a retired node is freed: `node` is `queue_free` and `node_now` is
## `free`. The dev playground's history sets `keep` instead: the node is taken out of the tree
## (at the same point in the frame the deletion would have happened, for `node`) and kept, so a
## keyframe that still shows it can put the very same node back (tools/history/state_image.gd).

## Set by the playground while it records history: called with each retired node.
static var keep: Callable


## `queue_free`, or kept by the history.
static func node(n: Node) -> void:
	if not is_instance_valid(n): return
	if keep.is_valid(): keep.call(n, false)
	else: n.queue_free()


## `free`, or kept by the history.
static func node_now(n: Node) -> void:
	if not is_instance_valid(n): return
	if keep.is_valid(): keep.call(n, true)
	else: n.free()
