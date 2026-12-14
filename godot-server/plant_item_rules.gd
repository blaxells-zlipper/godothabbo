extends RefCounted
## Installed PetUseItemEvent plant branches, including its two fertilizer cycles.
const Plants = preload("res://monsterplant_rules.gd")
const Numeric = preload("res://pet_rules.gd")
var plants := Plants.new()
func use_item(name: String, row: Dictionary, original: Dictionary, stamp: int, context: Dictionary, choose: Callable, walking := false) -> Dictionary:
	var state := original.duplicate(true); var lower := name.to_lower(); var events: Array = []; var cycles: Array = []
	var result := {"consumed":false,"state":state,"events":events,"cycles":cycles,"breedable":str(row.mp_breedable),"gesture":""}
	if lower == "mnstr_revival" and plants.dead(state,stamp):
		state.mp_death_timestamp = Numeric.java_int(stamp+int(plants.data.time_to_live)); state.statuses.clear()
		result.consumed = true; result.gesture = "rev"; events.append({"kind":"plant_heal"})
	elif lower == "mnstr_fert" and not plants.grown(int(state.growth_stage)):
		state.created = Numeric.java_int(int(state.created)-int(plants.data.grow_time)); state.statuses.clear()
		var first := plants.cycle(state,walking,stamp,context,choose)
		state = first.state; cycles.append(first); events.append_array(first.events)
		# RoomUnit.setStatus ignores the null returned for grw0/grw8. In
		# particular, fertilizing a dead stage-zero plant still consumes it.
		if int(state.growth_stage) >= 1 and int(state.growth_stage) <= 7: state.statuses["GROW_"+str(int(state.growth_stage))] = ""
		state.statuses.erase("GESTURE")
		var second := plants.cycle(state,walking,stamp,context,choose)
		state = second.state; cycles.append(second); events.append_array(second.events)
		result.consumed = true; result.gesture = "spd"
	elif name.begins_with("mnstr_rebreed") and plants.grown(int(state.growth_stage)) and str(row.mp_breedable) != "1":
		var rarity := plants.rarity(row)
		if (lower == "mnstr_rebreed" and rarity <= 5) or (lower == "mnstr_rebreed_2" and rarity >= 6 and rarity <= 8) or (lower == "mnstr_rebreed_3" and rarity >= 9):
			result.consumed = true; result.breedable = "1"; result.gesture = "reb"; state.statuses.clear()
	result.state = state
	return result
