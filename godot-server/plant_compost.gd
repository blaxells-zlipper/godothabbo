extends "res://plant_items.gd"
const Mysql = preload("res://mysql.gd")
const Inventory = preload("res://room_inventory.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
func execute(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")): return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not companions.plants.available(room): return {"error":"pet_plant_authority_pending"}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var actor: Dictionary = room.inhabitants.get(Inhabitants.key(int(params.petId),true),{})
	if not actor.get("plant_managed",false): return {"error":"pet_plant_required"}
	if actor.get("pet_feed_pending",false): return {"error":"pet_interaction_pending"}
	var ready: Dictionary = await companions.plants.configure()
	if ready.has("error"): return ready
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items'")
	if storage.has("error") or storage.rows.size() != 1 or str(storage.rows[0].engine).to_lower() != "innodb": return {"error":"pet_compost_transaction_storage_required"}
	if not valid(uid,peer,member,room,actor): return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,room,actor,{})
	if result.has("error") or not valid(uid,peer,member,room,actor):
		await database.rollback(); room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var commit: Dictionary = await database.commit(); room.mutating = false
	if commit.has("error"): authority.invalidate(int(room.id)); return {"error":"database_commit_uncertain"}
	if not valid(uid,peer,member,room,actor):
		if is_same(authority.runtime.rooms.get(int(room.id)),room): authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	room.inhabitants.erase(int(actor.id)); authority.runtime.emit_room(int(room.id),"rooms.left",{"userId":int(actor.id)})
	if not result.item.is_empty():
		room.payload.furniture = result.items; room.geometry = result.geometry; room.surfaces = result.surfaces
		authority.runtime.index_pressure(room)
		authority.runtime.emit_room(int(room.id),"rooms.item",{"itemId":int(result.item.id),"ownerId":uid,"removed":false,"item":result.item})
		authority.inventory.refresh_actors(room,result.affected)
	authority.runtime.refresh_occupancy(room)
	companions.plants.publish(result.awards)
	return {"backend":"godot","petId":int(actor.view.entityId),"compostCreated":not result.item.is_empty(),"itemId":int(result.item.get("id",0))}
func mutate(uid: int, room: Dictionary, actor: Dictionary, _cached: Dictionary) -> Dictionary:
	var owners: Array = [uid]
	for other in room.inhabitants.values():
		if companions.simulation.active(room,other) and not owners.has(int(other.view.owner_id)): owners.append(int(other.view.owner_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)): return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(actor.view.entityId))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	if int(row.room_id) != int(room.id) or int(row.user_id) != int(actor.view.owner_id) or int(row.type) != 16: return {"error":"pet_not_in_room"}
	if int(row.user_id) != uid: return {"error":"pet_owner_required"}
	row = companions.simulation.overlay(row,actor)
	if not companions.plant_rules.dead(row,int(companions.simulation.clock_seconds.call())): return {"error":"pet_dead_required"}
	var stored: Dictionary = await companions.plants.save(row,actor)
	if stored.has("error"): return stored
	var item := {}; var items: Array = []; var geometry; var surfaces := {}; var affected: Array = []
	selected = await database.query("SELECT id FROM items_base WHERE BINARY item_name=BINARY 'mnstr_compost' ORDER BY id LIMIT 2")
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() > 1: return {"error":"pet_compost_definition_pending"}
	if not selected.rows.is_empty():
		# The old handler only puts the object in room memory. Commit the same
		# placement with its identity so a restart cannot lose or duplicate it.
		var base := int(selected.rows[0].id)
		selected = await database.query("INSERT INTO items(user_id,room_id,item_id,x,y,z,rot,extra_data,limited_data) VALUES(%d,%d,%d,%d,%d,%.17f,%d,'','0:0')" % [uid,int(room.id),base,actor.at.x,actor.at.y,float(actor.z),int(actor.direction)])
		if selected.has("error") or int(selected.get("insert_id",0)) <= 0: return {"error":"database_unavailable"}
		selected = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d" % [Inventory.COLUMNS,int(selected.insert_id)])
		if selected.has("error") or selected.rows.is_empty(): return {"error":"database_unavailable"}
		item = Inventory.view(selected.rows[0]); items = room.payload.furniture.duplicate(true); items.append(item)
		geometry = Geometry.new()
		if not geometry.parse(str(room.payload.heightmap),room.geometry.door,room.geometry.door_direction): return {"error":"room_model_missing"}
		for key in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]: geometry.set(key,room.geometry.get(key))
		var built := Furniture.rebuild(geometry,items)
		if built.has("error"): return built
		surfaces = built.surfaces; affected = Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
		for other in room.inhabitants.values():
			if int(other.id) == int(actor.id) or not companions.simulation.active(room,other) or not affected.has(other.at): continue
			var surface: Dictionary = surfaces.get(other.at,{})
			var height := float(geometry.tiles[other.at].stack) if surface.is_empty() else float(surface.z)+(0.0 if surface.sit else float(surface.height))
			selected = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(other.view.entityId))
			if selected.has("error"): return {"error":"database_unavailable"}
			if selected.rows.is_empty() or int(selected.rows[0].user_id) != int(other.view.owner_id) or int(selected.rows[0].room_id) != int(room.id): return {"error":"pet_changed_during_compost"}
			selected = await database.query("UPDATE users_pets SET z=%.17f WHERE id=%d AND room_id=%d" % [height,int(other.view.entityId),int(room.id)])
			if selected.has("error"): return {"error":"database_unavailable"}
	selected = await database.query("DELETE FROM users_pets WHERE id=%d AND user_id=%d AND room_id=%d" % [int(row.id),uid,int(room.id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	return {"item":item,"items":items,"geometry":geometry,"surfaces":surfaces,"affected":affected,"awards":stored.awards}
