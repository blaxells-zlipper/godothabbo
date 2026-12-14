extends RefCounted
## Consumable transaction wrapper; installed plant behavior is the default.
const Rules = preload("res://plant_item_rules.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
var policy := Rules.new()
var companions
var authority
var database
func _init(service):companions = service; authority = service.authority; database = service.database
func room_available(room: Dictionary) -> bool:return companions.plants.available(room)
func room_error() -> String:return "pet_plant_authority_pending"
func actor_available(actor: Dictionary) -> bool:return actor.get("plant_managed",false)
func actor_error() -> String:return "pet_plant_required"
func configure_item() -> Dictionary:return await companions.plants.configure()
func execute(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")) or not authority.valid_id(params.get("itemId")): return {"error":"invalid_pet_item"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not room_available(room): return {"error":room_error()}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var actor: Dictionary = room.inhabitants.get(Inhabitants.key(int(params.petId),true),{})
	if not actor_available(actor): return {"error":actor_error()}
	if actor.get("pet_feed_pending",false): return {"error":"pet_interaction_pending"}
	var item: Dictionary = authority.cached_item(room,int(params.itemId))
	if item.is_empty(): return {"error":"furniture_not_found"}
	var ready: Dictionary = await configure_item()
	if ready.has("error"): return ready
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items'")
	if storage.has("error") or storage.rows.size() != 1 or str(storage.rows[0].engine).to_lower() != "innodb": return {"error":"pet_item_transaction_storage_required"}
	if not valid(uid,peer,member,room,actor): return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,room,actor,item)
	if not result.has("error") and not result.has("consumed"): result = {"error":"pet_item_operation_failed"}
	if result.has("error") or not valid(uid,peer,member,room,actor):
		await database.rollback(); room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var commit: Dictionary = await database.commit(); room.mutating = false
	if commit.has("error"): authority.invalidate(int(room.id)); return {"error":"database_commit_uncertain"}
	if not valid(uid,peer,member,room,actor):
		if is_same(authority.runtime.rooms.get(int(room.id)),room): authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	if not result.consumed: return {"backend":"godot","consumed":false,"unchanged":true}
	return apply_change(room,actor,item,result)
func apply_change(room: Dictionary, actor: Dictionary, item: Dictionary, result: Dictionary) -> Dictionary:
	companions.births.apply_removal(room,int(item.id),result.removal)
	for cycle in result.policy.cycles: companions.simulation.apply_cycle(room,actor,cycle,result.context,Time.get_ticks_msec()/1000.0)
	actor.pet_state = result.policy.state; actor.pet_level = int(actor.pet_state.level); actor.can_walk = bool(actor.pet_state.can_walk)
	var previous := {"action":str(actor.view.get("petAction","")),"stage":int(actor.view.get("plantStage",0)),"dead":bool(actor.view.get("plantDead",false))}
	companions.plants.visual(room,actor,previous,result.stamp)
	actor.view.petGesture = str(result.policy.gesture)
	authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[authority.runtime.movement(actor,actor.at,bool(actor.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
	authority.runtime.emit_room(int(room.id),"rooms.pet_care",{"petId":int(actor.view.entityId),"stats":result.stats,"experienceGained":0,"levelUp":false,"itemId":int(item.id),"consumed":true})
	companions.plants.publish(result.awards)
	return {"backend":"godot","consumed":true,"petId":int(actor.view.entityId),"itemId":int(item.id),"stats":result.stats}
func valid(uid: int, peer: int, member: Dictionary, room: Dictionary, actor: Dictionary) -> bool:
	return companions.transfers.valid(uid,peer,member,room) and is_same(room.inhabitants.get(int(actor.id)),actor)
func mutate(uid: int, room: Dictionary, actor: Dictionary, cached: Dictionary) -> Dictionary:
	var removal: Dictionary = companions.simulation.feeding.stage_removal({"room":room,"item":int(cached.id)})
	if removal.has("error"): return removal
	var owners: Array = [uid]
	for owner in [int(actor.view.owner_id),int(cached.user_id)]:
		if not owners.has(owner): owners.append(owner)
	for height in removal._pet_heights.values():
		if not owners.has(int(height.owner)): owners.append(int(height.owner))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)): return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT i.*,b.item_name FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(cached.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"furniture_not_found"}
	var item: Dictionary = selected.rows[0]
	if int(item.room_id) != int(room.id) or int(item.user_id) != int(cached.user_id) or int(item.item_id) != int(cached.item_id) or str(item.item_name) != str(cached.item_name): return {"error":"pet_item_changed"}
	for key in ["x","y","rot","z"]:
		if float(item[key]) != float(cached[key]): return {"error":"pet_item_changed"}
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(actor.view.entityId))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	if int(row.room_id) != int(room.id) or int(row.user_id) != int(actor.view.owner_id) or int(row.type) != 16: return {"error":"pet_not_in_room"}
	row = companions.simulation.overlay(row,actor)
	var stamp := int(companions.simulation.clock_seconds.call()); var context: Dictionary = companions.simulation.context(room,actor)
	var change := policy.use_item(str(item.item_name),row,actor.pet_state,stamp,context,companions.simulation.choose,actor.at != actor.goal and bool(actor.pet_state.can_walk))
	if change.has("error"): return change
	if not change.consumed: return {"consumed":false}
	var staged_actor: Dictionary = actor.duplicate(true); staged_actor.pet_state = change.state
	for event in change.events:
		if event.kind == "plant_death": staged_actor.plant_death_owner_peer = int(companions.care.online_peer.call(int(row.user_id)))
	var saved: Dictionary = await companions.plants.save(row,staged_actor,change.state)
	if saved.has("error"): return saved
	var awards: Array = saved.awards
	if change.events.any(func(event):return event.kind == "plant_heal"):
		var healed: Dictionary = await companions.care.awards.progress(uid,"MonsterPlantHealer")
		if healed.has("error"): return healed
		if not healed.get("unchanged",false): awards.append(healed)
	var state: Dictionary = change.state
	selected = await database.query("UPDATE users_pets SET energy=%d,happiness=%d,hunger=%d,thirst=%d,mp_breedable='%s' WHERE id=%d AND room_id=%d" % [int(state.energy),int(state.happiness),int(state.hunger),int(state.thirst),str(change.breedable),int(row.id),int(room.id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	for height in removal._pet_heights.values():
		selected = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(height.id))
		if selected.has("error"): return {"error":"database_unavailable"}
		if selected.rows.is_empty() or int(selected.rows[0].user_id) != int(height.owner) or int(selected.rows[0].room_id) != int(room.id): return {"error":"pet_changed_during_item_use"}
		selected = await database.query("UPDATE users_pets SET z=%.17f WHERE id=%d AND room_id=%d" % [float(height.z),int(height.id),int(room.id)])
		if selected.has("error"): return {"error":"database_unavailable"}
	selected = await database.query("DELETE FROM items WHERE id=%d AND room_id=%d AND item_id=%d" % [int(item.id),int(room.id),int(item.item_id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	for key in ["created","mp_death_timestamp","mp_is_dead","energy","happiness","hunger","thirst"]: row[key] = state[key]
	row.mp_breedable = change.breedable
	var stats: Dictionary = companions.plant_rules.info(row,uid,stamp,int(state.growth_stage),int(state.level)); stats.erase("owner_name")
	stats.respect_unlimited = true; stats.can_respect = not companions.plant_rules.dead(row,stamp) and companions.plant_rules.may_scratch(row,stamp); stats.pet_level = int(state.level)
	return {"consumed":true,"policy":change,"removal":removal,"awards":awards,"stats":stats,"context":context,"stamp":stamp}
