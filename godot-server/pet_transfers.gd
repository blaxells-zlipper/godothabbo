extends RefCounted
## Staged companion transfers. Off by default until full pet AI is accepted.
const Mysql = preload("res://mysql.gd")
const Placement = preload("res://pet_placement.gd")
const Figure = preload("res://pet_figure.gd")
const Rules = preload("res://pet_rules.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
const CycleRules = preload("res://pet_cycle_rules.gd")
var authority
var database
var enabled := false
signal inventory_changed(uid: int, pet: Dictionary, removed: bool)
func _init(rooms): authority = rooms; database = rooms.database
func available(room: Dictionary) -> bool:
	return enabled and not room.is_empty()
static func inventory_view(row: Dictionary, placeable: bool) -> Dictionary:
	return {"id":int(row.id),"name":Figure.Plants.new().name(row) if int(row.type) == 16 else str(row.name),"owner_id":int(row.user_id),"owner_name":str(row.get("owner_name","")),"species":int(row.type),"palette":int(row.race),"color":str(row.color),"figure":Figure.build(row,str(row.get("saddle","0")) == "1"),"level":0 if int(row.type) == 16 else Rules.level(int(row.experience)),"mounted":false,"placeable":placeable and int(row.type) != 16 and int(row.get("pokemon_managed",0)) == 0}
static func actor(row: Dictionary, geometry, placed := false) -> Dictionary:
	var at := Vector2i(int(row.x),int(row.y)); var rotation := int(row.rot); var z := float(row.z)
	if not geometry.tiles.has(at): at = geometry.door; rotation = geometry.door_direction; z = 0
	var unit := Inhabitants.key(int(row.id),true)
	var result := {"id":unit,"unit_type":2,"name":str(row.name),"figure":Figure.build(row,str(row.get("saddle","0")) == "1"),"gender":"M","motto":"","at":at,"z":z,"direction":posmod(rotation,8),"route":[],"goal":at,"posture":"sit" if placed else "stand","placement_pose":placed,"moving":false,"pet_transfer_managed":true,"view":{"entityId":int(row.id),"owner_id":int(row.user_id),"owner_name":str(row.get("owner_name","")),"species":int(row.type),"saddle":int(row.type) == 15 and str(row.get("saddle","0")) == "1","riding":false}}
	result.pet_state = CycleRules.initial(row,Rules.java_int(int(Time.get_unix_time_from_system()))); result.pet_level = int(result.pet_state.level)
	if int(row.type) == 15:result.view.publicRide = str(row.get("ride","0")) == "1"
	if int(row.type) == 16:
		var plant = Figure.Plants.new()
		result.name = plant.name(row); result.plant_managed = true; result.pet_state = plant.initial(row,Rules.java_int(int(Time.get_unix_time_from_system())))
		result.view.plantStage = 0; result.view.plantDead = plant.dead(row,int(Time.get_unix_time_from_system()))
	return result
func prepare(id: int, geometry) -> Dictionary:
	var configuration: Dictionary = await authority.companions.simulation.configure()
	if configuration.has("error"): return configuration
	var bots: Dictionary = await database.query("SELECT COUNT(*) AS n FROM bots WHERE room_id=%d" % id)
	if bots.has("error"): return {"error":"database_unavailable"}
	if int(bots.rows[0].n) != 0 and not authority.companions.bots.enabled: return {"error":"room_companion_authority_pending"}
	var selected: Dictionary = await database.query("SELECT p.*,u.username AS owner_name,a.pet_type,EXISTS(SELECT 1 FROM world_pokemon_spawns s WHERE s.pet_id=p.id) AS pokemon_managed FROM users_pets p JOIN users u ON u.id=p.user_id LEFT JOIN pet_actions a ON a.pet_type=p.type WHERE p.room_id=%d ORDER BY p.id LIMIT 501" % id)
	if selected.has("error"): return {"error":"database_unavailable"}
	if not enabled and not selected.rows.is_empty(): return {"error":"room_companion_authority_pending"}
	if selected.rows.size() > 500: return {"error":"room_companion_limit"}
	var values := {}
	for row in selected.rows:
		if int(row.pokemon_managed) != 0:return {"error":"pet_managed_by_pokemon"}
		if row.pet_type == null: return {"error":"pet_lifecycle_authority_pending"}
		if int(row.type) == 16:
			if not authority.companions.plants.enabled: return {"error":"pet_lifecycle_authority_pending"}
			var ready: Dictionary = await authority.companions.plants.configure()
			if ready.has("error"): return ready
		var value := actor(row,geometry); values[int(value.id)] = value
	return {"actors":values}
func storage() -> Dictionary:
	var result: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users_pets','rooms','users')")
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.size() != 3: return {"error":"companion_transaction_storage_required"}
	for row in result.rows:
		if str(row.engine).to_lower() != "innodb": return {"error":"companion_transaction_storage_required"}
	return {}
func valid(uid: int, peer: int, member: Dictionary, room: Dictionary) -> bool:
	return authority.runtime.membership.get(uid,{}) == member and int(member.get("peer",-1)) == peer and is_same(authority.runtime.rooms.get(int(room.id)),room) and (not authority.peer_alive.is_valid() or authority.peer_alive.call(peer,uid))
func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not enabled: return {"error":"companion_action_authority_pending"}
	if not authority.valid_id(params.get("petId")): return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if member.is_empty() or int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not available(room): return {"error":"pet_room_authority_pending"}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var placing := method == "rooms.pets.place"
	if placing:
		for key in ["x","y"]:
			if not authority.catalog.integer(params.get(key)) or int(params[key]) < 0 or int(params[key]) > 32767: return {"error":"invalid_pet_tile"}
	var ready := await storage()
	if ready.has("error"): return ready
	var configuration: Dictionary = await authority.companions.simulation.configure()
	if configuration.has("error"): return configuration
	if not valid(uid,peer,member,room): return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,peer,member,room,placing,params)
	if result.has("error"):
		await database.rollback(); room.mutating = false; return result
	if not valid(uid,peer,member,room):
		await database.rollback(); room.mutating = false; return {"error":"room_session_required"}
	var committed: Dictionary = await database.commit(); room.mutating = false
	if committed.has("error"):
		authority.invalidate(int(room.id)); return {"error":"database_commit_uncertain"}
	if not valid(uid,peer,member,room):
		if is_same(authority.runtime.rooms.get(int(room.id)),room): authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	var row: Dictionary = result.row; var key := Inhabitants.key(int(row.id),true)
	if placing:
		var value := actor(row,room.geometry,true); room.inhabitants[key] = value
		authority.runtime.emit_room(int(room.id),"rooms.joined",{"unit":authority.runtime.actor_view(value)})
	else:
		authority.companions.riding.removed(room,room.inhabitants[key])
		room.inhabitants.erase(key); authority.runtime.emit_room(int(room.id),"rooms.left",{"userId":key})
	authority.runtime.refresh_occupancy(room)
	var item := inventory_view(row,available(room))
	if int(row.type) == 16: item.placeable = authority.companions.plants.available(room)
	inventory_changed.emit(int(row.user_id),item,placing)
	authority.companions.plants.publish(result.get("awards",[]))
	return {"backend":"godot","petId":int(row.id),"roomId":int(room.id),"removed":not placing,"pet":item,"warnings":result.get("warnings",[])}
func mutate(uid: int, peer: int, member: Dictionary, cached: Dictionary, placing: bool, params: Dictionary) -> Dictionary:
	var account: Dictionary = await authority.catalog.account(uid,true)
	if account.has("error"): return account
	if not await authority.owns(int(cached.id)): return {"error":"room_authority_not_migrated"}
	var selected: Dictionary = await database.query("SELECT owner_id,users,allow_other_pets FROM rooms WHERE id=%d FOR UPDATE" % int(cached.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"room_not_found"}
	var room: Dictionary = selected.rows[0]
	if int(room.users) > 0: return {"error":"room_owned_by_legacy_service"}
	var permissions: Dictionary = await database.query("SELECT acc_anyroomowner,acc_placefurni,acc_unlimited_pets FROM permissions WHERE id=%d" % int(account.rank))
	if permissions.has("error"): return {"error":"database_unavailable"}
	var rights: Dictionary = permissions.rows[0] if not permissions.rows.is_empty() else {}
	var owner: bool = int(room.owner_id) == uid or str(rights.get("acc_anyroomowner","0")) == "1"
	var unlimited: bool = str(rights.get("acc_unlimited_pets","0")) == "1"
	selected = await database.query("SELECT p.*,COALESCE(u.username,'') AS owner_name FROM users_pets p LEFT JOIN users u ON u.id=p.user_id WHERE p.id=%d FOR UPDATE OF p" % int(params.petId))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	var pokemon: Dictionary = await database.query("SELECT 1 FROM world_pokemon_spawns WHERE pet_id=%d LIMIT 1" % int(row.id))
	if pokemon.has("error"):return {"error":"database_unavailable"}
	if not pokemon.rows.is_empty():return {"error":"pet_managed_by_pokemon"}
	if placing and not owner and str(room.allow_other_pets) != "1" and str(rights.get("acc_placefurni","0")) != "1": return {"error":"pet_room_permission_required","code":1}
	if int(row.type) == 16:
		if not authority.companions.plants.available(cached): return {"error":"pet_plant_authority_pending"}
		var ready: Dictionary = await authority.companions.plants.configure()
		if ready.has("error"): return ready
	var definition: Dictionary = await database.query("SELECT pet_type FROM pet_actions WHERE pet_type=%d LIMIT 1" % int(row.type))
	if definition.has("error"): return {"error":"database_unavailable"}
	if definition.rows.is_empty(): return {"error":"pet_definition_missing"}
	var unit := Inhabitants.key(int(row.id),true)
	var existing: Dictionary = cached.inhabitants.get(unit,{})
	if placing:
		if int(row.user_id) != uid or int(row.room_id) != 0: return {"error":"inventory_pet_required"}
		if not existing.is_empty(): return {"error":"pet_already_present"}
		var mounting: Dictionary = await database.query("SELECT mounted,mount_requested FROM world_rpg_identity WHERE user_id=%d AND horse_pet_id=%d FOR UPDATE" % [uid,int(row.id)])
		if mounting.has("error"): return {"error":"database_unavailable"}
		if not mounting.rows.is_empty() and (int(mounting.rows[0].mounted) != 0 or int(mounting.rows[0].mount_requested) != 0): return {"error":"pet_managed_by_mount"}
		for loaded in authority.runtime.rooms.values():
			if loaded.inhabitants.has(unit): return {"error":"pet_already_present"}
	else:
		if int(row.room_id) != int(cached.id) or existing.is_empty() or not existing.get("pet_transfer_managed",false) or existing.get("mount_managed",false): return {"error":"pet_not_in_room"}
		row = authority.companions.simulation.overlay(row,existing)
		# Correct the installed handler's pet-ID/user-ID comparison: return the
		# actual owner's pet, never grant rights through an accidental ID match.
		if not owner and int(row.user_id) != uid: return {"error":"pet_owner_required"}
		if int(row.user_id) != uid:
			var pet_owner: Dictionary = await database.query("SELECT online,disabled FROM users WHERE id=%d FOR UPDATE" % int(row.user_id))
			if pet_owner.has("error"): return {"error":"database_unavailable"}
			if pet_owner.rows.is_empty() or str(pet_owner.rows[0].disabled) != "0": return {"error":"pet_owner_account_unavailable"}
			if str(pet_owner.rows[0].online) != "0": return {"error":"account_owned_by_legacy_service"}
	var settings: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.pets.max.room','hotel.pets.max.inventory')")
	if settings.has("error"): return {"error":"database_unavailable"}
	var limits := {"hotel.pets.max.room":10,"hotel.pets.max.inventory":25}
	for entry in settings.rows: limits[str(entry.key)] = int(entry.value)
	var count: Dictionary = await database.query("SELECT COUNT(*) AS n FROM users_pets WHERE %s" % ("room_id=%d" % int(cached.id) if placing else "user_id=%d AND room_id=0" % uid))
	if count.has("error"): return {"error":"database_unavailable"}
	if not unlimited and int(count.rows[0].n) >= int(limits["hotel.pets.max.room" if placing else "hotel.pets.max.inventory"]): return {"error":"pet_room_full" if placing else "pet_inventory_full","code":2 if placing else 0}
	var warnings: Array = []
	if placing:
		var player: Dictionary = cached.actors[uid]
		var destination := Placement.choose(cached.geometry,player.at,int(player.direction),Vector2i(int(params.x),int(params.y)),owner)
		if destination.has("error"): return destination
		row.room_id = int(cached.id); row.x = destination.at.x; row.y = destination.at.y; row.z = destination.z; row.rot = destination.direction; warnings = destination.warnings
	else:
		# Pet.removeFromRoom clears RoomUnit before Pet.run persists it.
		row.room_id = 0; row.x = 0; row.y = 0; row.z = 0; row.rot = 0
	if not valid(uid,peer,member,cached): return {"error":"room_session_required"}
	var events: Array = []
	if not placing and existing.get("plant_managed",false):
		var plant_saved: Dictionary = await authority.companions.plants.save(row,existing)
		if plant_saved.has("error"): return plant_saved
		events = plant_saved.awards
	var saved: Dictionary = await database.query("UPDATE users_pets SET room_id=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND user_id=%d AND room_id=%d" % [int(row.room_id),int(row.x),int(row.y),float(row.z),int(row.rot),int(row.id),int(row.user_id),0 if placing else int(cached.id)])
	if saved.has("error"): return {"error":"database_unavailable"}
	if int(saved.get("affected",0)) != 1: return {"error":"pet_changed_during_transfer"}
	if not placing:
		saved = await database.query("UPDATE users_pets SET energy=%d,happiness=%d,hunger=%d,thirst=%d WHERE id=%d AND user_id=%d AND room_id=0" % [int(row.energy),int(row.happiness),int(row.hunger),int(row.thirst),int(row.id),int(row.user_id)])
		if saved.has("error"): return {"error":"database_unavailable"}
	return {"row":row,"warnings":warnings,"awards":events}
