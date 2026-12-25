extends "res://scripts/simulation/modes/game_mode.gd"
## ArcadeMode: eliminate every AI; see runtime systems and modes-and-flow evidence.

const Fidelity = preload("res://scripts/fidelity.gd")

const DIFF_POINT := {&"easy": 1000, &"normal": 2000, &"hard": 3000}


func _init(difficulty_name: StringName = &"normal", stage: StringName = &"cinema") -> void:
	name = &"arcade"
	difficulty = difficulty_name
	stage_set = stage


func soft_chance() -> float:
	return 0.6


## Easy puts a ShieldProp on each human spawn (`ArcadeMode.mapLoadOver`).
func opening_pickups(human_spawn: Vector2i) -> Dictionary:
	return {human_spawn: &"shield"} if difficulty == &"easy" else {}


func timed_pickup_count(tick: int) -> int:
	# ArcadeMode.timePassed uses >45, so the first timed spawn is at 60 seconds.
	if tick > 45 * 35 and tick % (15 * 35) == 0:
		# Candy Factory gets one, Magic Library none (its spellbook drops items instead).
		return 1 if stage_set == &"candy_factory" else 0 if stage_set == &"magic_library" else 2
	return 0


func judge(round_state: RefCounted, judgment_ready: bool, tick: int) -> StringName:
	var human: Dictionary = round_state.human()
	var enemy_alive: bool = round_state.enemies().any(func(actor: Dictionary): return actor.alive)
	# ArcadeMode.end checks surviving humans before checking surviving AI.
	if judgment_ready and not human.alive:
		return &"lost"
	if judgment_ready and not enemy_alive:
		return &"won"
	if tick >= round_ticks():
		# Enemies remaining: TIME'S UP, settled as a win (original) or a loss (adapted).
		return &"lost" if not human.alive else &"won" if not enemy_alive else &"timeout"
	return &""


## `ArcadeMode.timeOut` completes the level too (the original profile).
func completes(outcome: StringName) -> bool:
	return outcome == &"won" or (outcome == &"timeout" and Fidelity.timeout_wins())


func settle(round_state: RefCounted, outcome: StringName, gameplay_end_tick: int) -> int:
	var human: Dictionary = round_state.human()
	breakdown = {"kills": human.kills * 300, "time": 0, "difficulty": 0}
	if completes(outcome):
		breakdown.time = remaining_seconds(gameplay_end_tick) * 10
		breakdown.difficulty = DIFF_POINT.get(difficulty, 2000)
	else:
		human.lives = maxi(0, human.lives - 1)
	return breakdown.kills + breakdown.time + breakdown.difficulty
