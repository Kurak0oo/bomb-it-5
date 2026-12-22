extends RefCounted
## RoadSearch: accumulated estimate prices, cardinal insertion order, strict ties.
const Perception = preload("res://scripts/simulation/ai_perception.gd")
const DIRECTIONS := [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]


## RoadSearch.findPath. Keep the three fields by cell instead of allocating a
## dictionary on every relaxation. Only unchecked nodes can still be waiting.
static func find(state: Dictionary, start: Vector2i, goal: Vector2i, costs: Dictionary) -> Dictionary:
	if start == goal: return {"cost": -2, "path": [start]}
	var waiting: Array[Vector2i] = [start]
	var parents := {start: start}
	var estimates := {start: 0}
	var lengths := {start: 0}
	var checked := {}
	while not waiting.is_empty():
		var first := 0
		var lowest: int = estimates[waiting[0]]
		for index in range(1, waiting.size()):
			var price: int = estimates[waiting[index]]
			if price < lowest:
				first = index
				lowest = price
		var current: Vector2i = waiting.pop_at(first)
		checked[current] = true
		var length: int = lengths[current]
		for direction in DIRECTIONS:
			var next: Vector2i = current + direction
			if checked.has(next): continue
			var known := estimates.has(next)
			if not known and not Perception.is_open(state, next): continue
			if next == goal:
				var path: Array[Vector2i] = [next]
				var cost := 0
				next = current
				while next != start:
					cost += estimates[next]
					path.push_front(next)
					next = parents[next]
				path.push_front(start)
				return {"cost": cost, "path": path}
			var estimate: int = (length + absi(next.x - goal.x) + absi(next.y - goal.y)) * costs.get(next, 1)
			if not known or estimate < estimates[next]:
				if not known: waiting.append(next)
				parents[next] = current
				estimates[next] = estimate
				lengths[next] = length + 1
	return {"cost": -1, "path": []}
