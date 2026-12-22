extends RefCounted
## AIControl.updatePerceptions: ring order, shared ray flags and parser quirks.
const WALKABLE := [&"floor", &"portal", &"belt", &"crocodile"]
const RAYS := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.UP]


## `attack_all`: Kill and Green Zone target every robot (`allAttactRobot = AbstractRobot`);
## Arcade and Pac-Man target humans only.
static func observe(state: Dictionary, id: StringName, shared_costs: Dictionary = {}, find_range: int = 6, attack_all := false) -> Dictionary:
	var result := {"bombs": [], "items": [], "coins": [], "boxes": [], "enemies": [], "free": [], "flags": [], "danger": {}, "costs": shared_costs}
	var flag: Variant = state.get("mode_state", {}).get("flag")
	var board: Dictionary = state.board
	var pickups: Dictionary = state.pickups
	var actors: Dictionary = state.actors
	var origin: Vector2i = actors[id].cell
	var enemies := {}
	for other in actors:
		var target: Dictionary = actors[other]
		if other != id and target.alive and target.protected_until <= state.tick:
			enemies[target.cell] = true
		if not attack_all: break
	# Index this observation only. Preserve occupancy order even for stacked bombs.
	var occupancy := {}
	for bomb in state.get("bomb_occupancy", state.bombs):
		var at: Vector2i = bomb.cell
		if not occupancy.has(at): occupancy[at] = []
		occupancy[at].append(bomb)
	var blocked := {}
	var crocodiles := {}
	for feature in state.get("features", []):
		if feature.kind == &"crocodile": crocodiles[feature.cell] = feature.danger
		elif feature.kind == &"toy_hand":
			for cell in feature.touched: blocked[cell] = true
	for cell in board:
		if not shared_costs.has(cell): shared_costs[cell] = 30 if board[cell] == &"portal" else 1
	var fire := {}
	for cell in state.fire:
		fire[cell] = true
		if board.has(cell): shared_costs[cell] = 1000
	var rays := [true, true, true, true]
	var swept := {}
	var no_bombs := []
	# AIControl.updatePerceptions scans descending x then y. The first square includes
	# the origin. Later squares add only their perimeter, excluding earlier blast rays.
	for radius in range(1, find_range + 1):
		for dx in range(radius, -radius - 1, -1):
			var stride := 1 if radius == 1 or absi(dx) == radius else 2 * radius
			for dy in range(radius, -radius - 1, -stride):
				var cell := origin + Vector2i(dx, dy)
				if not board.has(cell) or swept.has(cell): continue
				if fire.has(cell) or crocodiles.get(cell, false):
					result.danger[cell] = 0
					continue
				for bomb in occupancy.get(cell, no_bombs):
					var fuse: int = bomb.get("fuse", 72)
					var age: int = mini(fuse - 1, bomb.get("age", 0))
					var remaining: int = 0 if bomb.get("kind") == &"mine" else fuse - 2 - age
					result.bombs.append({"cell": cell, "remaining": remaining})
					result.danger[cell] = remaining
					shared_costs[cell] = age * 10
					if bomb.get("kind") == &"mine": continue
					for distance in range(1, bomb.power + 1):
						for ray in 4:
							var target: Vector2i = cell + RAYS[ray] * distance
							if not rays[ray] or not board.has(target): continue
							if board[target] in [&"solid", &"soft"]:
								rays[ray] = false
							else:
								if ray != 3 or remaining < 30: result.danger[target] = remaining
								shared_costs[target] = age * 10
								swept[target] = true
				if flag != null and cell == flag:
					result.flags.append(cell)
				elif pickups.get(cell) == &"coin":
					result.coins.append(cell)
				elif pickups.has(cell):
					if pickups[cell] not in [&"speed", &"landmine"]: result.items.append(cell)
				elif board[cell] == &"soft":
					result.boxes.append(cell)
				else:
					if enemies.has(cell): result.enemies.append(cell)
					if board[cell] in WALKABLE and not blocked.has(cell) and not occupancy.has(cell) and not crocodiles.has(cell):
						result.free.append(cell)
	# A later bomb can still cover an earlier free cell.
	var danger: Dictionary = result.danger
	if not danger.is_empty():
		result.free = result.free.filter(func(cell): return not danger.has(cell))
	return result


## Walkable and free of bombs; a toy-hand arm blocks its A* nodes while marked.
static func is_open(state: Dictionary, cell: Vector2i) -> bool:
	if state.board.get(cell) not in WALKABLE: return false
	for feature in state.get("features", []):
		if feature.kind == &"toy_hand" and cell in feature.touched: return false
	for bomb in state.get("bomb_occupancy", state.bombs):
		if bomb.cell == cell: return false
	return true


static func is_empty(state: Dictionary, cell: Vector2i) -> bool:
	return state.board.get(cell) == &"floor" and is_open(state, cell)
