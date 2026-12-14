extends RefCounted
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://plant_breeding_rules.gd")
const Inventory = preload("res://room_inventory.gd")
const Seed = preload("res://pet_seed_rules.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
var companions
var authority
var database
var policy := Rules.new()
func _init(service):companions = service; authority = service.authority; database = service.database
func execute(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")) or not authority.valid_id(params.get("partnerId")): return {"error":"invalid_pet_pair"}
	if int(params.petId) == int(params.partnerId): return {"backend":"godot","unchanged":true}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not companions.plants.available(room): return {"error":"pet_plant_authority_pending"}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var actors: Array = []
	for id in [int(params.petId),int(params.partnerId)]:
		var actor: Dictionary = room.inhabitants.get(Inhabitants.key(id,true),{})
		if not actor.get("plant_managed",false): return {"error":"pet_plant_required"}
		if actor.get("pet_feed_pending",false): return {"error":"pet_interaction_pending"}
		actors.append(actor)
	var ready: Dictionary = await companions.plants.configure()
	if ready.has("error"): return ready
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items'")
	if storage.has("error") or storage.rows.size() != 1 or str(storage.rows[0].engine).to_lower() != "innodb": return {"error":"pet_breeding_transaction_storage_required"}
	if not valid(uid,peer,member,room,actors): return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,room,actors)
	if result.has("error") or not valid(uid,peer,member,room,actors):
		await database.rollback(); room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var commit: Dictionary = await database.commit(); room.mutating = false
	if commit.has("error"): authority.invalidate(int(room.id)); return {"error":"database_commit_uncertain"}
	if not valid(uid,peer,member,room,actors):
		if is_same(authority.runtime.rooms.get(int(room.id)),room): authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	if not result.changed: return {"backend":"godot","unchanged":true}
	for actor in actors:
		actor.pet_state.statuses.erase("GESTURE"); actor.view.petGesture = "reb"
		authority.runtime.emit_room(int(room.id),"rooms.pet_care",{"petId":int(actor.view.entityId),"stats":{"breedable":false,"public_breeding":false},"experienceGained":0,"levelUp":false})
	authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":actors.map(func(actor):return authority.runtime.movement(actor,actor.at,bool(actor.moving))),"stepSeconds":authority.runtime.STEP_SECONDS})
	for gift in result.gifts:
		var owner: Dictionary = room.actors.get(int(gift.user_id),{})
		if not owner.is_empty(): authority.runtime.emit_to(int(room.id),int(owner.peer),"rooms.inventory_award",{"items":[gift]})
	companions.plants.publish(result.awards)
	return {"backend":"godot","changed":true,"rare":result.rare,"gifts":result.gifts.size()}
func valid(uid: int, peer: int, member: Dictionary, room: Dictionary, actors: Array) -> bool:
	return companions.transfers.valid(uid,peer,member,room) and actors.all(func(actor):return is_same(room.inhabitants.get(int(actor.id)),actor))
func mutate(uid: int, room: Dictionary, actors: Array) -> Dictionary:
	var owners: Array = [uid]
	for actor in actors:
		if not owners.has(int(actor.view.owner_id)): owners.append(int(actor.view.owner_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)): return {"error":"room_authority_not_migrated"}
	var ids: Array = actors.map(func(actor):return int(actor.view.entityId)); ids.sort()
	selected = await database.query("SELECT * FROM users_pets WHERE id IN (%d,%d) ORDER BY id FOR UPDATE" % [ids[0],ids[1]])
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() != 2: return {"error":"pet_not_in_room"}
	var rows: Array = []
	for actor in actors:
		var matches: Array = selected.rows.filter(func(row):return int(row.id) == int(actor.view.entityId))
		if matches.is_empty() or int(matches[0].room_id) != int(room.id) or int(matches[0].user_id) != int(actor.view.owner_id) or int(matches[0].type) != 16: return {"error":"pet_not_in_room"}
		rows.append(companions.simulation.overlay(matches[0],actor))
	var result := policy.breed(rows[0],rows[1],companions.births.choose)
	if not result.changed: return {"changed":false}
	var awards: Array = []; var gifts: Array = []
	for index in actors.size():
		var staged: Dictionary = await companions.plants.save(rows[index],actors[index])
		if staged.has("error"): return staged
		awards.append_array(staged.awards)
	selected = await database.query("UPDATE users_pets SET mp_breedable='0',mp_allow_breed='0' WHERE id IN (%d,%d) AND room_id=%d" % [ids[0],ids[1],int(room.id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	var key := "monsterplant.seed_rare.item_id" if result.rare else "monsterplant.seed.item_id"
	selected = await database.query("SELECT value FROM emulator_settings WHERE `key`=%s LIMIT 1" % Mysql.sql_text(key))
	if selected.has("error"): return {"error":"database_unavailable"}
	var base := 0 if selected.rows.is_empty() else int(selected.rows[0].value)
	selected = await database.query("SELECT id,interaction_type FROM items_base WHERE id=%d LIMIT 1" % base)
	if selected.has("error"): return {"error":"database_unavailable"}
	# Preserve the configured Item lookup, even if it points at a non-seed.
	# A missing base consumes breeding flags and grants no gifts, as installed.
	if not selected.rows.is_empty():
		var kind := str(selected.rows[0].interaction_type); var recipients: Array = []
		for row in rows:
			var owner := int(row.user_id)
			if not recipients.has(owner) and room.actors.has(owner): recipients.append(owner)
		for owner in recipients:
			var award: Dictionary = await companions.care.awards.progress(owner,"MonsterPlantBreeder",5)
			if award.has("error"): return award
			if not award.get("unchanged",false): awards.append(award)
			var text := Seed.seed_text("",companions.births.choose) if kind == "monsterplant_seed" else ""
			selected = await database.query("INSERT INTO items(user_id,room_id,item_id,extra_data,limited_data) VALUES(%d,0,%d,%s,'0:0')" % [owner,base,Mysql.sql_text(text)])
			if selected.has("error") or int(selected.get("insert_id",0)) <= 0: return {"error":"database_unavailable"}
			selected = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d" % [Inventory.COLUMNS,int(selected.insert_id)])
			if selected.has("error") or selected.rows.is_empty(): return {"error":"database_unavailable"}
			gifts.append(Inventory.view(selected.rows[0],true))
	return {"changed":true,"rare":result.rare,"awards":awards,"gifts":gifts}
