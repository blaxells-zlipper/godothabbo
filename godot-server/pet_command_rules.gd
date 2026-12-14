extends RefCounted
## Installed Pet.handleCommand/PetCommand.handle for the configured command
## surface. Decisions are staged on a copy and published only after SQL commit.
const Numeric = preload("res://pet_rules.gd")
const Cycle = preload("res://pet_cycle_rules.gd")
const TASKS := {0:"FREE",1:"SIT",2:"DOWN",3:"HERE",5:"PLAY_DEAD",11:""}
const NULL_ACTIONS := [18,19,20,21,22,23,31,32,33,34,37,40,41,42,44,45]
static func supported(id: int) -> bool: return TASKS.has(id) or id in NULL_ACTIONS
static func earned(row: Dictionary, state: Dictionary, command: Dictionary) -> Dictionary:
	var current := int(state.level)
	var experience := Numeric.java_int(int(row.experience)+int(command.reward_xp))
	var energy := Numeric.bounded_add(int(state.energy),Numeric.java_int(-int(command.cost_energy)),Numeric.max_energy(current))
	var happiness := Numeric.bounded_add(int(state.happiness),Numeric.java_int(-int(command.cost_happiness)),100)
	var advanced: bool = current < 20 and experience >= int(Numeric.EXPERIENCE[current-1])
	if advanced:
		experience = mini(experience,int(Numeric.EXPERIENCE[current-1])); happiness = Numeric.bounded_add(happiness,100,100)
	var level := current+1 if advanced else current
	return {"experience":experience,"energy":energy,"happiness":happiness,"level":level,"level_up":advanced,"experience_gained":int(command.reward_xp),"max_energy":Numeric.max_energy(level),"next_level":int(Numeric.EXPERIENCE[level-1]) if level < 20 else experience}
static func vocal(kind: String, events: Array) -> void: events.append({"kind":"vocal","type":kind})
static func evaluate(original: Dictionary, command: Dictionary, row: Dictionary, context: Dictionary, roll: int) -> Dictionary:
	var state := original.duplicate(true); var events: Array = []
	var result := {"state":state,"events":events,"rewarded":false,"disobeyed":false}
	state.idle_command_ticks = 0
	if state.task == "STAY": state.stay_started_at = 0; state.task = ""; state.can_walk = true
	if roll == 0:
		result.disobeyed = true; vocal("DISOBEY",events); return result
	var id := int(command.command_id)
	if not TASKS.has(id) or str(TASKS[id]) == str(state.task): return result
	# Installed PetCommand never assigns PetAction.petTask after apply. Preserve
	# this even when the action's intended name suggests a persistent task.
	if id in [1,2,5]: events.append({"kind":"stop"})
	var applied := false
	match id:
		0:
			state.task = ""; state.statuses.clear(); state.can_walk = true
			events.append({"kind":"stop"}); vocal("GENERIC_NEUTRAL",events); applied = true
		1:
			if not state.statuses.has("SIT"):
				state.statuses.SIT = str(float(context.height)-0.5)
				vocal("PLAYFUL" if int(state.happiness) > 75 else "GENERIC_NEUTRAL",events); applied = true
		2:
			state.statuses.LAY = str(float(context.height))
			vocal("PLAYFUL" if int(state.happiness) > 50 else "GENERIC_NEUTRAL",events)
			state.statuses.erase("MOVE"); state.statuses.erase("SIT"); applied = true
		3:
			events.append({"kind":"here","x":int(context.target[0]),"y":int(context.target[1])}); state.can_walk = true
			vocal("PLAYFUL" if int(state.happiness) > 75 else "GENERIC_NEUTRAL",events); state.statuses.erase("DEAD"); applied = true
		5:
			if str(state.task).is_empty():
				for key in state.statuses.keys():
					if key not in ["MOVE","SIT","LAY","GESTURE","RIP"]: state.statuses.erase(key)
			state.statuses.DEAD = str(float(context.height))
			vocal("PLAYFUL" if int(state.happiness) > 50 else "GENERIC_NEUTRAL",events)
			# The installed action removes DEAD after apply, including the status
			# it just set. Do not manufacture a different animation/task.
			for key in ["MOVE","LAY","DEAD"]: state.statuses.erase(key)
			applied = true
		11:
			vocal("PLAYFUL" if int(state.happiness) > 75 else "DISOBEY",events); applied = true
	if not applied: return result
	# RoomUnit.setStatus ignores null. The default gestureToSet is null.
	var stats := earned(row,state,command)
	state.energy = stats.energy; state.happiness = stats.happiness; state.level = stats.level
	if stats.level_up:
		vocal("LEVEL_UP",events); state.statuses.GESTURE = "exp"; state.gesture_timeout = int(context.now)
	result.rewarded = true; result.stats = stats
	return result
