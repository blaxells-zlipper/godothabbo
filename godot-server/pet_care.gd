extends RefCounted
## Native scratch approach and atomic pet/stat/achievement persistence.
const Rules = preload("res://pet_rules.gd")
const Awards = preload("res://pet_awards.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
const HandItems = preload("res://room_handitems.gd")
var companions
var authority
var database
var awards
var pending: Array = []
var online_peer: Callable
var pokemon_authority
signal awarded(uid: int, award: Dictionary)
func _init(service):
	companions = service; authority = service.authority; database = service.database; awards = Awards.new(database)
	online_peer = func(uid):return int(authority.runtime.membership.get(uid,{}).get("peer",0))
func available(room: Dictionary, actor: Dictionary) -> bool:
	return is_pokemon(room,actor) or (companions.transfers.available(room) and actor.get("pet_transfer_managed",false) and not actor.get("mount_managed",false) and (not actor.get("plant_managed",false) or companions.plants.available(room)))
func is_pokemon(room: Dictionary, actor: Dictionary) -> bool:
	return pokemon_authority != null and pokemon_authority.care_available(room,actor)
func valid(entry: Dictionary) -> bool:
	return companions.transfers.valid(int(entry.uid),int(entry.peer),entry.member,entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor) and is_same(entry.room.inhabitants.get(int(entry.pet.id)),entry.pet)
func request(uid: int, peer: int, params: Dictionary, now: int) -> Dictionary:
	if not authority.valid_id(params.get("petId")): return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	var pet: Dictionary = room.get("inhabitants",{}).get(Inhabitants.key(int(params.petId),true),{})
	if not available(room,pet): return {"error":"pet_care_authority_pending"}
	if pet.get("pet_feed_pending",false): return {"error":"pet_interaction_pending"}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	if pending.any(func(entry):return int(entry.uid) == uid): return {"error":"pet_care_pending"}
	if is_pokemon(room,pet):
		var configured: Dictionary = await pokemon_authority.prepare_care(pet)
		if configured.has("error"):return configured
	var account: Dictionary = await authority.catalog.account(uid)
	if account.has("error"): return account
	var stats: Dictionary = await database.query("SELECT daily_pet_respect_points FROM users_settings WHERE user_id=%d" % uid)
	if stats.has("error") or stats.rows.is_empty(): return {"error":"database_unavailable"}
	if int(stats.rows[0].daily_pet_respect_points) <= 0 and not pet.get("plant_managed",false): return {"error":"pet_respect_exhausted"}
	var entry := {"uid":uid,"peer":peer,"member":member,"room":room,"actor":room.actors[uid],"pet":pet,"due":now}
	if not valid(entry): return {"error":"room_session_required"}
	authority.runtime.refresh_occupancy(room)
	var goal: Variant = HandItems.adjacent(room,entry.actor,pet.at)
	if goal == null: return {"backend":"godot","unchanged":true}
	entry.goal = goal
	# ScratchPetEvent passes the same completion for success and failure. Even
	# an interrupted/unreachable route applies care while the session and pet
	# still belong to this room; stale peers/room generations are rejected.
	authority.runtime.walk(uid,peer,{"x":goal.x,"y":goal.y})
	pending.append(entry)
	return {"backend":"godot","pending":true,"petId":int(params.petId)}
func next(now: int) -> Dictionary:
	for index in range(pending.size()-1,-1,-1):
		var entry: Dictionary = pending[index]
		if not valid(entry): pending.remove_at(index); continue
		if entry.pet.get("pet_feed_pending",false): continue
		if entry.room.get("mutating",false) or now < int(entry.due): continue
		if entry.actor.at == entry.goal or entry.actor.goal != entry.goal or (entry.actor.route.is_empty() and not entry.actor.moving): return entry
		entry.due = now+250
	return {}
func needs_work(now: int) -> bool: return not next(now).is_empty()
func step(now: int) -> Dictionary:
	var entry := next(now)
	if entry.is_empty(): return {}
	pending.erase(entry)
	var ready: Dictionary = await storage()
	if ready.has("error"): return failed(entry,ready)
	if not valid(entry): return {"error":"room_session_required"}
	entry.room.mutating = true
	if (await database.begin()).has("error"): entry.room.mutating = false; return failed(entry,{"error":"database_unavailable"})
	var result := await mutate(entry)
	if result.has("error") or not valid(entry):
		await database.rollback(); entry.room.mutating = false
		return failed(entry,result if result.has("error") else {"error":"room_session_required"})
	var commit: Dictionary = await database.commit(); entry.room.mutating = false
	if commit.has("error"):
		if result.get("pokemon",false):
			pokemon_authority.retire(int(result.petId))
			return {"error":"database_commit_uncertain"}
		authority.invalidate(int(entry.room.id)); return {"error":"database_commit_uncertain"}
	if not valid(entry):
		if result.get("pokemon",false):
			pokemon_authority.retire(int(result.petId))
			return {"error":"room_session_required"}
		if is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room): authority.invalidate(int(entry.room.id))
		return {"error":"room_session_required"}
	entry.pet.pet_level = int(result.level)
	if result.get("pokemon",false):pokemon_authority.cared(entry.room,entry.pet,result.stats)
	if result.get("plant",false): entry.pet.pet_state.mp_death_timestamp = int(result.stats.mp_death_timestamp)
	companions.simulation.cared(entry.room,entry.pet,result.stats,int(companions.simulation.clock_seconds.call()))
	authority.runtime.emit_room(int(entry.room.id),"rooms.pet_care",{"petId":int(result.petId),"stats":result.stats,"experienceGained":int(result.get("experience_gained",10)),"levelUp":result.level_up})
	authority.runtime.emit_to(int(entry.room.id),int(entry.peer),"rooms.pet_respect_balance",{"remaining":int(result.remaining)})
	for award in result.awards: awarded.emit(int(award.userId),award)
	return result
func failed(entry: Dictionary, result: Dictionary) -> Dictionary:
	if valid(entry): authority.runtime.emit_to(int(entry.room.id),int(entry.peer),"rooms.pet_care_failed",{"error":str(result.error),"petId":int(entry.pet.view.entityId)})
	return result
func storage() -> Dictionary:
	var selected: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','rooms','users_pets','users_settings','users_achievements','users_badges','users_currency')")
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() != 7: return {"error":"pet_care_transaction_storage_required"}
	for row in selected.rows:
		if str(row.engine).to_lower() != "innodb": return {"error":"pet_care_transaction_storage_required"}
	return {}
func mutate(entry: Dictionary) -> Dictionary:
	var owner := int(entry.pet.view.owner_id)
	var users: Array = [int(entry.uid)]
	if owner != int(entry.uid): users.append(owner)
	users.sort()
	for uid in users:
		var account: Dictionary = await authority.catalog.account(uid,true)
		if account.has("error"): return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(entry.room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(entry.room.id)): return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(entry.pet.view.entityId))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	var pokemon := is_pokemon(entry.room,entry.pet)
	if int(row.room_id) != (0 if pokemon else int(entry.room.id)) or int(row.user_id) != owner or (pokemon and int(row.type) != int(entry.pet.view.species)): return {"error":"pet_not_in_room"}
	row = companions.simulation.overlay(row,entry.pet)
	selected = await database.query("SELECT daily_pet_respect_points FROM users_settings WHERE user_id=%d FOR UPDATE" % int(entry.uid))
	if selected.has("error") or selected.rows.is_empty(): return {"error":"database_unavailable"}
	var remaining := int(selected.rows[0].daily_pet_respect_points)
	if int(row.type) == 16: return await companions.plants.scratch(entry,row,remaining)
	if remaining <= 0: return {"error":"pet_respect_exhausted"}
	var stats := Rules.scratched(row,int(entry.pet.get("pet_level",0)))
	for field in ["energy","hunger","thirst"]: stats[field] = int(row[field])
	var saved := {}
	if not pokemon:
		saved = await database.query("UPDATE users_pets SET experience=%d,happiness=%d,respect=%d,energy=%d,hunger=%d,thirst=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND room_id=%d" % [int(stats.experience),int(stats.happiness),int(stats.respect),int(row.energy),int(row.hunger),int(row.thirst),int(entry.pet.at.x),int(entry.pet.at.y),float(entry.pet.z),int(entry.pet.direction),int(row.id),int(entry.room.id)])
		if saved.has("error"): return {"error":"database_unavailable"}
	saved = await database.query("UPDATE users_settings SET daily_pet_respect_points=%d WHERE user_id=%d" % [remaining-1,int(entry.uid)])
	if saved.has("error"): return {"error":"database_unavailable"}
	var events: Array = []
	# Pet.scratched only advances the receiver/level owner if loaded online.
	var sequence: Array = []
	if stats.level_up and int(online_peer.call(owner)) > 0: sequence.append([owner,"PetLevelUp"])
	sequence.append([int(entry.uid),"PetRespectGiver"])
	if int(online_peer.call(owner)) > 0: sequence.append([owner,"PetRespectReceiver"])
	for action in sequence:
		var award: Dictionary = await awards.progress(int(action[0]),str(action[1]))
		if award.has("error"): return award
		if not award.get("unchanged",false): events.append(award)
	return {"backend":"godot","petId":int(row.id),"level":int(stats.level),"stats":stats,"level_up":bool(stats.level_up),"remaining":remaining-1,"awards":events,"pokemon":pokemon}
