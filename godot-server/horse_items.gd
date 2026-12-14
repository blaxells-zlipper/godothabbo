extends "res://plant_items.gd"
const Mysql = preload("res://mysql.gd")
const Figure = preload("res://pet_figure.gd")
const Inventory = preload("res://room_inventory.gd")
var horse_policy = preload("res://horse_item_rules.gd").new()
var enabled := false
func room_available(room: Dictionary) -> bool:return enabled and companions.transfers.available(room)
func room_error() -> String:return "horse_item_authority_pending"
func actor_available(actor: Dictionary) -> bool:return actor.get("pet_transfer_managed",false) and int(actor.get("view",{}).get("species",0)) == 15 and not actor.get("mount_managed",false)
func actor_error() -> String:return "pet_unmounted_horse_required"
func configure_item() -> Dictionary:return await companions.care.storage()
func mutate(uid: int, room: Dictionary, actor: Dictionary, cached: Dictionary) -> Dictionary:
	var removal: Dictionary = companions.simulation.feeding.stage_removal({"room":room,"item":int(cached.id)})
	if removal.has("error"):return removal
	var owners: Array = [uid]
	for owner in [int(actor.view.owner_id),int(cached.user_id)]:
		if not owners.has(owner): owners.append(owner)
	for height in removal._pet_heights.values():
		if not owners.has(int(height.owner)): owners.append(int(height.owner))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"):return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)):return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT i.*,b.item_name FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(cached.id))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"error":"furniture_not_found"}
	var item: Dictionary = selected.rows[0]
	for key in ["user_id","item_id","x","y","z","rot"]:
		if float(item[key]) != float(cached[key]):return {"error":"pet_item_changed"}
	if int(item.room_id) != int(room.id) or str(item.item_name) != str(cached.item_name):return {"error":"pet_item_changed"}
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(actor.view.entityId))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	if int(row.room_id) != int(room.id) or int(row.user_id) != int(actor.view.owner_id) or int(row.type) != 15:return {"error":"pet_not_in_room"}
	row = companions.simulation.overlay(row,actor)
	var change: Dictionary = horse_policy.use_item(str(item.item_name),row,int(item.item_id))
	if change.has("error"):return change
	if not change.consumed:return {"consumed":false}
	row = change.row
	var remembered := 0 if row.get("saddle_item_id") == null else int(row.saddle_item_id)
	selected = await database.query("UPDATE users_pets SET race=%d,hair_style=%d,hair_color=%d,saddle='%s',saddle_item_id=%d,energy=%d,happiness=%d,hunger=%d,thirst=%d,x=%d,y=%d,z=%.17f,rot=%d WHERE id=%d AND room_id=%d" % [int(row.race),int(row.hair_style),int(row.hair_color),str(row.saddle),remembered,int(row.energy),int(row.happiness),int(row.hunger),int(row.thirst),actor.at.x,actor.at.y,float(actor.z),int(actor.direction),int(row.id),int(room.id)])
	if selected.has("error"):return {"error":"database_unavailable"}
	for height in removal._pet_heights.values():
		selected = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(height.id))
		if selected.has("error"):return {"error":"database_unavailable"}
		if selected.rows.is_empty() or int(selected.rows[0].user_id) != int(height.owner) or int(selected.rows[0].room_id) != int(room.id):return {"error":"pet_changed_during_item_use"}
		selected = await database.query("UPDATE users_pets SET z=%.17f WHERE id=%d AND room_id=%d" % [float(height.z),int(height.id),int(room.id)])
		if selected.has("error"):return {"error":"database_unavailable"}
	selected = await database.query("DELETE FROM items WHERE id=%d AND room_id=%d AND item_id=%d" % [int(item.id),int(room.id),int(item.item_id)])
	if selected.has("error"):return {"error":"database_unavailable"}
	return {"consumed":true,"row":row,"removal":removal}
func apply_change(room: Dictionary, actor: Dictionary, item: Dictionary, result: Dictionary) -> Dictionary:
	companions.births.apply_removal(room,int(item.id),result.removal)
	var stats := publish_figure(room,actor,result.row)
	return {"backend":"godot","consumed":true,"petId":int(actor.view.entityId),"itemId":int(item.id),"stats":stats}
func publish_figure(room: Dictionary, actor: Dictionary, row: Dictionary) -> Dictionary:
	actor.figure = Figure.build(row,str(row.saddle) == "1"); actor.view.saddle = str(row.saddle) == "1"
	var stats := {"figure":str(actor.figure),"saddle":bool(actor.view.saddle),"race":int(row.race),"hair_style":int(row.hair_style),"hair_color":int(row.hair_color)}
	stats.physical_saddle = bool(actor.view.saddle)
	authority.runtime.emit_room(int(room.id),"rooms.figure",{"userId":int(actor.id),"figure":str(actor.figure)})
	authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[authority.runtime.movement(actor,actor.at,bool(actor.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
	authority.runtime.emit_room(int(room.id),"rooms.pet_care",{"petId":int(actor.view.entityId),"stats":stats,"experienceGained":0,"levelUp":false})
	return stats
func remove_saddle(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("petId")):return {"error":"invalid_pet"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not room_available(room):return {"error":room_error()}
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	var actor: Dictionary = room.inhabitants.get(Inhabitants.key(int(params.petId),true),{})
	if not actor_available(actor):return {"error":actor_error()}
	if actor.get("pet_feed_pending",false):return {"error":"pet_interaction_pending"}
	var ready: Dictionary = await configure_item()
	if ready.has("error"):return ready
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items'")
	if storage.has("error") or storage.rows.size() != 1 or str(storage.rows[0].engine).to_lower() != "innodb":return {"error":"pet_item_transaction_storage_required"}
	if not valid(uid,peer,member,room,actor):return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var result := await unseat(uid,room,actor)
	if not result.has("error") and not result.has("changed"):result = {"error":"pet_item_operation_failed"}
	if result.has("error") or not valid(uid,peer,member,room,actor):
		await database.rollback();room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var commit: Dictionary = await database.commit();room.mutating = false
	if commit.has("error"):authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not valid(uid,peer,member,room,actor):
		if is_same(authority.runtime.rooms.get(int(room.id)),room):authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	if not result.changed:return {"backend":"godot","unchanged":true}
	var stats := publish_figure(room,actor,result.row)
	authority.runtime.emit_to(int(room.id),peer,"rooms.inventory_award",{"items":[result.item]})
	return {"backend":"godot","changed":true,"stats":stats,"itemId":int(result.item.id)}
func unseat(uid: int, room: Dictionary, actor: Dictionary) -> Dictionary:
	if int(actor.view.owner_id) != uid:return {"error":"pet_owner_required"}
	var account: Dictionary = await authority.catalog.account(uid,true)
	if account.has("error"):return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)):return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(actor.view.entityId))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"error":"pet_not_found"}
	var row: Dictionary = selected.rows[0]
	if int(row.room_id) != int(room.id) or int(row.user_id) != uid or int(row.type) != 15:return {"error":"pet_not_in_room"}
	if str(row.saddle) != "1":return {"changed":false}
	var base := 0 if row.get("saddle_item_id") == null else int(row.saddle_item_id)
	if base == 0:
		selected = await database.query("SELECT id FROM items_base WHERE item_name LIKE 'horse_saddle%' LIMIT 1")
		if selected.has("error"):return {"error":"database_unavailable"}
		if selected.rows.is_empty():return {"changed":false}
		base = int(selected.rows[0].id)
	selected = await database.query("SELECT id,interaction_type FROM items_base WHERE id=%d" % base)
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"changed":false}
	var extra := preload("res://pet_seed_rules.gd").seed_text("",companions.births.choose) if str(selected.rows[0].interaction_type) == "monsterplant_seed" else ""
	selected = await database.query("UPDATE users_pets SET saddle='0' WHERE id=%d AND room_id=%d" % [int(row.id),int(room.id)])
	if selected.has("error"):return {"error":"database_unavailable"}
	selected = await database.query("INSERT INTO items(user_id,room_id,item_id,extra_data,limited_data) VALUES(%d,0,%d,%s,'0:0')" % [uid,base,Mysql.sql_text(extra)])
	if selected.has("error") or int(selected.get("insert_id",0)) <= 0:return {"error":"database_unavailable"}
	selected = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d" % [Inventory.COLUMNS,int(selected.insert_id)])
	if selected.has("error") or selected.rows.is_empty():return {"error":"database_unavailable"}
	row.saddle = "0"
	return {"changed":true,"row":row,"item":Inventory.view(selected.rows[0],true)}
