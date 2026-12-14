extends RefCounted
## Opt-in plant lifecycle. All persistent MP fields and death awards participate
## in the caller's existing users/room/pet transaction; no second SQL authority.
var companions
var authority
var database
var rules
var enabled := false
var ready := false
func _init(service):
	companions = service; authority = service.authority; database = service.database; rules = service.plant_rules
func available(room: Dictionary) -> bool:
	return enabled and companions.transfers.available(room)
func configure() -> Dictionary:
	if not enabled: return {"error":"pet_plant_authority_pending"}
	if ready: return {}
	var storage: Dictionary = await companions.care.storage()
	if storage.has("error"): return storage
	ready = true; return {}
func cycle(room: Dictionary, actor: Dictionary, walking: bool, stamp: int, context: Dictionary, choose: Callable) -> Dictionary:
	var result: Dictionary = rules.cycle(actor.pet_state,walking,stamp,context,choose)
	var effects: Array = []
	for effect in result.events:
		if effect.kind == "plant_death": actor.plant_death_owner_peer = int(companions.care.online_peer.call(int(actor.view.owner_id)))
		else: effects.append(effect)
	result.events = effects; return result
func visual(room: Dictionary, actor: Dictionary, previous: Dictionary, stamp: int) -> void:
	var state: Dictionary = actor.pet_state; var action := ""
	if state.statuses.has("RIP"): action = "rip"
	else:
		for stage in range(1,8):
			if state.statuses.has("GROW_"+str(stage)): action = "grw"+str(stage); break
	actor.view.petAction = action; actor.view.plantStage = int(state.growth_stage)
	actor.view.plantDead = rules.dead(state,stamp)
	if previous != {"action":action,"stage":int(state.growth_stage),"dead":rules.dead(state,stamp)}:
		actor.pet_visual_dirty = true
		authority.runtime.emit_room(int(room.id),"rooms.pet_plant_status",{"petId":int(actor.view.entityId),"stats":{"level":int(state.growth_stage),"growth_stage":int(state.growth_stage),"dead":rules.dead(state,stamp),"energy":rules.energy(state,stamp),"remaining_life":rules.remaining_life(state,stamp),"remaining_growth":rules.remaining_growth(state,int(state.growth_stage),stamp),"can_respect":not rules.dead(state,stamp) and rules.may_scratch(state,stamp)}})
func overlay(row: Dictionary, actor: Dictionary) -> Dictionary:
	var value := row.duplicate(); value._stored_mp_is_dead = int(row.mp_is_dead)
	for key in ["created","mp_death_timestamp","mp_is_dead"]: value[key] = int(actor.pet_state[key])
	return value
func save(row: Dictionary, actor: Dictionary, state: Dictionary = {}) -> Dictionary:
	if state.is_empty(): state = actor.pet_state
	var events: Array = []
	if int(row.get("_stored_mp_is_dead",row.mp_is_dead)) == 0 and int(state.mp_is_dead) == 1 and int(actor.get("plant_death_owner_peer",0)) > 0:
		var award: Dictionary = await companions.care.awards.progress(int(row.user_id),"MonsterPlantGardenOfDeath")
		if award.has("error"): return award
		if not award.get("unchanged",false): events.append(award)
	var saved: Dictionary = await database.query("UPDATE users_pets SET created=%d,mp_death_timestamp=%d,mp_is_dead=%d WHERE id=%d AND user_id=%d" % [int(state.created),int(state.mp_death_timestamp),int(state.mp_is_dead),int(row.id),int(row.user_id)])
	return {"error":"database_unavailable"} if saved.has("error") else {"awards":events}
func publish(events: Array) -> void:
	for award in events: companions.care.awarded.emit(int(award.userId),award)
func scratch(entry: Dictionary, row: Dictionary, remaining: int) -> Dictionary:
	if not available(entry.room) or not entry.pet.get("plant_managed",false): return {"error":"pet_plant_authority_pending"}
	var stamp := int(companions.simulation.clock_seconds.call())
	var care: Dictionary = rules.scratch(row,stamp,int(entry.pet.pet_level)); var state: Dictionary = entry.pet.pet_state.duplicate(true)
	state.mp_death_timestamp = int(care.death)
	var staged := await save(row,entry.pet,state)
	if staged.has("error"): return staged
	var events: Array = staged.awards
	var level_up := bool(care.applied) and int(care.level) > int(entry.pet.pet_level)
	if care.applied:
		var treated: Dictionary = await companions.care.awards.progress(int(entry.uid),"MonsterPlantTreater",5)
		if treated.has("error"): return treated
		if not treated.get("unchanged",false): events.append(treated)
		if level_up and int(companions.care.online_peer.call(int(row.user_id))) > 0:
			var raised: Dictionary = await companions.care.awards.progress(int(row.user_id),"PetLevelUp")
			if raised.has("error"): return raised
			if not raised.get("unchanged",false): events.append(raised)
	var saved: Dictionary = await database.query("UPDATE users_pets SET experience=%d,happiness=%d,respect=%d,energy=%d,hunger=%d,thirst=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND room_id=%d" % [int(care.experience),int(care.happiness),int(care.respect),int(row.energy),int(row.hunger),int(row.thirst),entry.pet.at.x,entry.pet.at.y,float(entry.pet.z),int(entry.pet.direction),int(row.id),int(entry.room.id)])
	if saved.has("error"): return {"error":"database_unavailable"}
	row.experience = int(care.experience); row.happiness = int(care.happiness); row.mp_death_timestamp = int(care.death)
	var info: Dictionary = rules.info(row,int(entry.uid),stamp,int(state.growth_stage),int(care.level))
	# The locked pet row has no joined account name. Keep each inspector's
	# existing identity instead of broadcasting an empty owner label.
	info.erase("owner_name")
	info.pet_level = int(care.level); info.level_up = level_up; info.mp_death_timestamp = int(care.death); info.can_respect = rules.may_scratch(row,stamp); info.respect_unlimited = true
	return {"backend":"godot","petId":int(row.id),"level":int(care.level),"stats":info,"level_up":level_up,"experience_gained":10 if care.applied else 0,"remaining":remaining,"awards":events,"plant":true}
