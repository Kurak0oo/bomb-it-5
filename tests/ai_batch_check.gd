extends SceneTree
## AIControl.updatePerceptions and RoadSearch.findPath, including the asymmetric
## upward ray and ordered ties (docs/evidence/edition-5-ai-runtime-probes.md).
const AI = preload("res://scripts/simulation/ai_controller.gd")
const Perception = AI.Perception
const Search = AI.Search
const Simulation = preload("res://scripts/simulation/bomb_simulation.gd")
var failures := 0


class CountedBomb:
	var reads := 0
	var cell: Vector2i:
		get:
			reads += 1
			return Vector2i(5, 4)


func _initialize() -> void:
	var board := {}
	for x in range(-4, 5):
		for y in range(-4, 5):
			board[Vector2i(x, y)] = &"floor"
	var roster: Array[StringName] = [&"human", &"ai"]
	var actors := {&"human": {"cell": Vector2i(3, 1)}, &"ai": {"cell": Vector2i.ZERO}}
	var round = Simulation.new(roster, actors, board)
	var state: Dictionary = round.snapshot()
	var bomb := CountedBomb.new()
	state.bomb_occupancy = [bomb, {"cell": Vector2i(4, 4), "power": 1, "age": 40}]
	var seen := Perception.observe(state, &"ai", {}, 4)
	_expect(seen.bombs == [{"cell": Vector2i(4, 4), "remaining": 30}], "outer ring bomb")
	_expect(bomb.reads == 1, "redundant occupancy reads %d" % bomb.reads)
	_expect(seen.free.slice(0, 5) == [Vector2i.ONE, Vector2i.RIGHT, Vector2i(1, -1), Vector2i.DOWN, Vector2i.ZERO], "scan order including origin")
	_expect(not seen.danger.has(Vector2i(4, 3)) and seen.costs[Vector2i(4, 3)] == 400, "upward ray at 30")
	state.bomb_occupancy[1].age += 1
	_expect(Perception.observe(state, &"ai", {}, 4).danger.get(Vector2i(4, 3)) == 29, "same tick bomb age")
	_paths(state)
	_isolation(round.snapshot())
	print("%s ai batch" % ("PASS" if failures == 0 else "FAIL"))
	quit(int(failures > 0))


func _paths(state: Dictionary) -> void:
	var start := Vector2i.ZERO
	var goal := Vector2i.ONE
	var first := Search.find(state, start, goal, {})
	_expect(first.path == [start, Vector2i.DOWN, goal] and first.cost == 1, "strict insertion tie")
	first.path.clear()
	state.features = [{"kind": &"toy_hand", "touched": [Vector2i.DOWN]}]
	_expect(Search.find(state, start, goal, {}).path == [start, Vector2i.RIGHT, goal], "arm appeared")
	state.board[goal] = &"soft"
	_expect(Search.find(state, start, goal, {}).cost == -1, "goal blocked")
	state.board[goal] = &"floor"
	state.features.clear()
	state.bomb_occupancy = [{"cell": Vector2i.DOWN, "power": 1}]
	_expect(Search.find(state, start, goal, {}).path == [start, Vector2i.RIGHT, goal], "new bomb")
	state.bomb_occupancy.clear()
	_expect(Search.find(state, start, goal, {}).path == [start, Vector2i.DOWN, goal], "same tick reopened")


func _isolation(state: Dictionary) -> void:
	var ai := AI.new()
	ai.keep_observations = true
	ai.command(state, &"ai")
	state.tick += 1
	state.bomb_occupancy = [{"cell": Vector2i(2, 2), "power": 1, "age": 41}]
	var before := state.duplicate(true)
	var output := ai.command(state, &"ai")
	var saved: Dictionary = ai._memory.duplicate(true)
	var view: Dictionary = output.observation.perception
	view.bombs[0].remaining = -99
	view.costs.clear()
	view.danger.clear()
	view.free.clear()
	output.observation.route.append(Vector2i.ZERO)
	_expect(before == state and saved == ai._memory, "caller owns observation and route")
	var previous := output.duplicate(true)
	state.bomb_occupancy.clear()
	state.fire = [Vector2i.RIGHT]
	var fresh: Dictionary = ai.command(state, &"ai").observation.perception
	_expect(fresh.bombs.is_empty() and fresh.costs[Vector2i.RIGHT] == 1000, "same tick changed snapshot")
	# The controller records previous fire on the first command of a tick.
	state.tick += 1
	ai.command(state, &"ai")
	state.tick += 1
	state.fire.clear()
	ai.command(state, &"ai")
	_expect(fresh.costs[Vector2i.RIGHT] == 1000 and ai._node_costs[Vector2i.RIGHT] == 1 and previous == output, "prior outputs remain isolated")


func _expect(ok: bool, label: String) -> void:
	if ok: return
	failures += 1
	printerr("FAIL: ", label)
