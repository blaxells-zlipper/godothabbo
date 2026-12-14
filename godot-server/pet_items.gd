extends RefCounted
## PetManager's original base-item compatibility lists. Room instances are
## selected from current furniture, so moved/picked-up items cannot be cached.
var database
var compatibility: Dictionary = {}
var loaded := false
var random := RandomNumberGenerator.new()
var choose: Callable
func _init(connection):
	database = connection; random.randomize()
	# Collections.shuffle uses a separate generator from Pet.cycle's RNG.
	choose = func(bound):return random.randi_range(0,bound-1)
func configure() -> Dictionary:
	if loaded: return {}
	var selected: Dictionary = await database.query("SELECT p.pet_id,p.item_id,b.interaction_type FROM pet_items p JOIN items_base b ON b.id=p.item_id")
	if selected.has("error"): return {"error":"database_unavailable"}
	compatibility.clear()
	for row in selected.rows:
		var kind := str(row.interaction_type); var species := int(row.pet_id)
		if kind not in ["nest","pet_food","pet_drink","pet_toy"]: continue
		if not compatibility.has(species): compatibility[species] = {}
		if not compatibility[species].has(kind): compatibility[species][kind] = {}
		compatibility[species][kind][int(row.item_id)] = true
	loaded = true
	return {}
func compatible(species: int, item: Dictionary) -> bool:
	var kind := str(item.get("interaction_type","")); var base := int(item.get("item_id",0))
	return compatibility.get(-1,{}).get(kind,{}).has(base) or compatibility.get(species,{}).get(kind,{}).has(base)
func candidates(room: Dictionary, species: int, kind: String) -> Array:
	if compatibility.get(-1,{}).get(kind,{}).is_empty() and compatibility.get(species,{}).get(kind,{}).is_empty(): return []
	return room.get("pet_items_by_kind",{}).get(kind,room.payload.get("furniture",[])).filter(func(item):return str(item.get("interaction_type","")) == kind and compatible(species,item))
func target(room: Dictionary, species: int, kind: String) -> Dictionary:
	var available := candidates(room,species,kind)
	return {} if available.is_empty() else available[int(choose.call(available.size()))]
static func nest(original: Dictionary, compatible_item: bool, ridden: bool, height: float) -> Dictionary:
	var state := original.duplicate(true)
	var accepted := compatible_item and not ridden and int(state.energy) <= 85
	if accepted:
		state.task = "NEST"; state.statuses.clear(); state.statuses.LAY = str(height)
	return {"accepted":accepted,"state":state}

static func toy(original: Dictionary, draw: int) -> Dictionary:
	var state := original.duplicate(true)
	if int(state.energy) <= 35: return {"accepted":false,"state":state}
	state.task = "PLAY"; state.statuses.clear(); state.statuses.PLAY = "0"
	return {"accepted":true,"state":state,"delay":2500+draw*500}
static func toy_finished(original: Dictionary, in_room := true) -> Dictionary:
	var state := original.duplicate(true)
	state.happiness = preload("res://pet_rules.gd").bounded_add(int(state.happiness),25,100)
	if in_room: state.statuses.erase("PLAY"); state.task = "FREE"
	return state

static func feeding_start(original: Dictionary, kind: String, compatible_item: bool) -> Dictionary:
	var state := original.duplicate(true)
	var accepted := compatible_item and ((kind == "pet_food" and int(state.hunger) >= 35) or (kind == "pet_drink" and int(state.thirst) >= 35))
	if accepted:
		state.task = "EAT"; state.statuses.clear(); state.statuses.EAT = "0"
		if kind == "pet_drink": state.thirst = preload("res://pet_rules.gd").bounded_add(int(state.thirst),-75,100)
	return {"accepted":accepted,"state":state}
static func food_finished(original: Dictionary) -> Dictionary:
	var state := original.duplicate(true)
	state.task = "FREE"; state.statuses.erase("EAT"); state.can_walk = true
	return state
static func drink_finished(original: Dictionary) -> Dictionary:
	var state := original.duplicate(true)
	state.task = "FREE"; state.statuses.erase("EAT")
	return state
static func bite(original: Dictionary, text: String, maximum: int, species: int) -> Dictionary:
	if not preload("res://room_furniture.gd").java_integer(text): return {"error":"invalid_pet_food_state"}
	var state := original.duplicate(true); var value := int(text)
	if int(state.hunger) >= 20 and value < maximum:
		state.hunger = preload("res://pet_rules.gd").bounded_add(int(state.hunger),-20,100); state.task = "EAT"; state.can_walk = false
		return {"state":state,"food_state":str(preload("res://pet_rules.gd").java_int(value+1)),"consumed":true,"removed":false,"award":"GnomeFeeding" if species == 26 else "LeprechaunFeeding" if species == 27 else "PetFeeding","amount":20}
	return {"state":food_finished(state),"food_state":text,"consumed":false,"removed":value == maximum,"amount":0}
