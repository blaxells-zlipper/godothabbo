extends RefCounted
## Installed Monsterplant numeric policy. The room service opts into plant
## authority independently; the normal gameplay configuration remains disabled.
const Numeric = preload("res://pet_rules.gd")
const Cycle = preload("res://pet_cycle_rules.gd")
var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/monsterplant-rules.json"))
func name(row: Dictionary) -> String:
	var color: Dictionary = data.colors.get(str(int(row.mp_color)),{})
	var body: Dictionary = data.bodies.get(str(int(row.mp_type)),{})
	return str(color.get("name","Unknownis"))+(" "+str(body.name) if not body.is_empty() else "")
func rarity(row: Dictionary) -> int:
	var color: Dictionary = data.colors.get(str(int(row.mp_color)),{})
	var body: Dictionary = data.bodies.get(str(int(row.mp_type)),{})
	return 0 if color.is_empty() or body.is_empty() else int(color.rarity)+int(body.rarity)
static func look(row: Dictionary) -> String:
	return "16 0 FFFFFF 5 0 -1 10 1 %d %d 2 %d %d 3 %d %d 4 %d %d" % [int(row.mp_type),int(row.mp_color),int(row.mp_mouth),int(row.mp_mouth_color),int(row.mp_nose),int(row.mp_nose_color),int(row.mp_eyes),int(row.mp_eyes_color)]
static func dead(row: Dictionary, now: int) -> bool:
	return now >= int(row.mp_death_timestamp)
static func remaining_life(row: Dictionary, now: int) -> int:
	return maxi(0,Numeric.java_int(int(row.mp_death_timestamp)-now))
func remaining_growth(row: Dictionary, growth: int, now: int) -> int:
	return 0 if growth == 7 else maxi(0,Numeric.java_int(int(data.grow_time)-Numeric.java_int(now-int(row.created))))
static func energy(row: Dictionary, now: int) -> int:
	return 100 if dead(row,now) else Numeric.java_int(int(row.mp_death_timestamp)-now)
static func grown(growth: int) -> bool: return growth == 7
static func breedable(row: Dictionary, growth: int, now: int) -> bool:
	return grown(growth) and str(row.mp_breedable) == "1" and not dead(row,now)
func info(row: Dictionary, viewer: int, now: int, growth: int, current_level := 0) -> Dictionary:
	var base := row.duplicate(true); base.type = 1
	var result := Numeric.info(base,viewer,now,0,false,current_level)
	result.merge({"name":name(row),"species":16,"level":growth,"max_level":7,"energy":energy(row,now),"max_energy":int(data.time_to_live),"rarity":rarity(row),"breedable":str(row.mp_breedable) == "1","grown":not grown(growth),"dead":dead(row,now),"unknown_rarity":rarity(row),"max_life":int(data.time_to_live),"remaining_life":remaining_life(row,now),"remaining_growth":remaining_growth(row,growth,now),"public_breeding":str(row.mp_allow_breed) == "1"},true)
	# Packet's boolean is !isFullyGrown; level remains the growth stage while
	# its next-XP threshold uses the hidden ordinary pet level. Preserve both.
	return result
func may_scratch(row: Dictionary, now: int) -> bool:
	var values := PackedFloat32Array([energy(row,now),int(data.time_to_live)])
	var quotient := PackedFloat32Array([float(values[0])/float(values[1])])
	return float(quotient[0]) < 0.98
func scratch(row: Dictionary, now: int, current_level := 0) -> Dictionary:
	if not may_scratch(row,now): return {"applied":false,"experience":int(row.experience),"level":Numeric.level(int(row.experience)) if current_level <= 0 else current_level,"happiness":int(row.happiness),"respect":int(row.respect),"death":int(row.mp_death_timestamp)}
	var result := Numeric.scratched(row,current_level)
	return {"applied":true,"experience":int(result.experience),"level":int(result.level),"happiness":int(result.happiness),"respect":int(row.respect),"death":Numeric.java_int(now+int(data.time_to_live))}
func initial(row: Dictionary, now: int) -> Dictionary:
	var state := Cycle.initial(row,now)
	state.created = int(row.created); state.mp_death_timestamp = int(row.mp_death_timestamp); state.mp_is_dead = int(row.get("mp_is_dead",0)); state.growth_stage = 0
	return state
func cycle(original: Dictionary, walking: bool, now: int, context: Dictionary, choose: Callable) -> Dictionary:
	var state := original.duplicate(true); var events: Array = []
	if dead(state,now):
		state.statuses.erase("GESTURE")
		if int(state.mp_is_dead) == 0: events.append({"kind":"plant_death"}); state.mp_is_dead = 1
		state.statuses.clear(); state.statuses.RIP = ""
	else:
		var difference := Numeric.java_int(now-int(state.created)+1)
		if difference >= int(data.grow_time):
			state.growth_stage = 7
			if state.statuses.has("GROW"): state.statuses.clear()
		else:
			var growth := int(ceil(float(difference)/(float(data.grow_time)/7.0)))
			if growth > int(state.growth_stage):
				state.growth_stage = growth; state.statuses.clear()
				if growth >= 1 and growth <= 7: state.statuses["GROW_"+str(growth)] = ""
		if int(choose.call(1000)) < 10: Cycle.gesture(state,now,context,events,choose)
	var common_context := context.duplicate(true); common_context.pet_can_walk = false
	var result := Cycle.cycle(state,walking,now,common_context,choose)
	events.append_array(result.events); result.events = events
	return result
