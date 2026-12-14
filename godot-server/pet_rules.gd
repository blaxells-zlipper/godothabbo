extends RefCounted
## Installed PetManager and PetInformationComposer numeric rules.
const EXPERIENCE := [100,200,400,600,900,1300,1800,2400,3200,4300,5700,7600,10100,13300,17500,23000,30200,39600,51900]
static func java_int(value: int) -> int:
	var result := value&0xffffffff
	return result-4294967296 if result >= 2147483648 else result
static func level(experience: int) -> int:
	for index in range(EXPERIENCE.size()):
		if int(EXPERIENCE[index]) > experience: return index+1
	return EXPERIENCE.size()+1
static func max_energy(value: int) -> int: return java_int(100*value)
static func bounded_add(value: int, amount: int, maximum: int) -> int: return clampi(java_int(value+amount),0,maximum)
static func scratched(row: Dictionary, current_level := 0) -> Dictionary:
	# Pet.addExperience advances once and discards overflow past that level's
	# threshold. It does not carry the extra XP into the next level.
	var previous := level(int(row.experience)) if current_level <= 0 else current_level
	var experience := java_int(int(row.experience)+10)
	var happiness := bounded_add(int(row.happiness),10,100)
	var advanced: bool = previous < 20 and experience >= int(EXPERIENCE[previous-1])
	if advanced:
		experience = mini(experience,int(EXPERIENCE[previous-1])); happiness = bounded_add(happiness,100,100)
	var current := previous+1 if advanced else previous
	return {"experience":experience,"happiness":happiness,"respect":java_int(int(row.respect)+1),"level":current,"level_up":advanced,"experience_gained":10,"next_level":int(EXPERIENCE[current-1]) if current < 20 else experience,"max_energy":max_energy(current)}
static func age(created: int, now: int) -> int: return int(float(java_int(now-created))/86400.0)+1
static func info(row: Dictionary, viewer: int, now: int, rider := 0, saddle_override: Variant = null, current_level := 0) -> Dictionary:
	if int(row.type) == 16: return {"error":"pet_plant_authority_pending"}
	var current := level(int(row.experience)) if current_level <= 0 else current_level
	var has_saddle: bool = str(row.get("saddle","0")) == "1" if saddle_override == null else bool(saddle_override)
	var rideable: bool = int(row.type) == 15
	return {"id":int(row.id),"name":str(row.name),"species":int(row.type),"owner_id":int(row.user_id),"owner_name":str(row.get("owner_name","")),"level":current,"max_level":20,"experience":int(row.experience),"next_level":int(EXPERIENCE[current-1]) if current <= EXPERIENCE.size() else int(row.experience),"energy":int(row.energy),"max_energy":max_energy(current),"happiness":int(row.happiness),"max_happiness":100,"respect":int(row.respect),"age":age(int(row.created),now),"rarity":0,"saddle":rideable and has_saddle and (rider == 0 or int(row.user_id) == viewer),"rider":rideable and rider != 0 and rider == viewer,"skills":[],"public_riding":1 if rideable and str(row.get("ride","0")) == "1" else 0,"breedable":false,"grown":true,"dead":false,"unknown_rarity":0,"max_life":259200,"remaining_life":0,"remaining_growth":0,"public_breeding":false}
static func training(row: Dictionary, definitions: Array, current_level := 0) -> Dictionary:
	# Java Collections.sort is stable; Godot sort_custom is not. Preserve the
	# source order explicitly when two commands require the same level.
	var order: Array = range(definitions.size())
	order.sort_custom(func(left,right):
		var a := int(definitions[left].required_level); var b := int(definitions[right].required_level)
		return a < b if a != b else left < right)
	var commands: Array = order.map(func(index):return definitions[index].duplicate(true))
	var all: Array = []; var enabled: Array = []
	var current := level(int(row.experience)) if current_level <= 0 else current_level
	for command in commands:
		all.append(int(command.command_id))
		if current >= int(command.required_level): enabled.append(int(command.command_id))
	return {"id":int(row.id),"all":all,"enabled":enabled,"commands":commands}
