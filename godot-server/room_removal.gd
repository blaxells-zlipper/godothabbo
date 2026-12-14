extends RefCounted
## Whole-room deletion returns all original owners' companions/items in the
## catalog transaction. No runtime removal or inventory award precedes COMMIT.
const Inventory = preload("res://room_inventory.gd")
const Transfers = preload("res://pet_transfers.gd")
const Furniture = preload("res://room_furniture.gd")
const Mysql = preload("res://mysql.gd")
signal inventory_returned(uid: int, topic: String, payload: Dictionary)
var authority
var database
var enabled := false
var before_delete: Callable
func _init(rooms):authority = rooms;database = rooms.database
func session(uid: int, peer: int) -> bool:return not authority.peer_alive.is_valid() or authority.peer_alive.call(peer,uid)
func storage() -> Dictionary:
	var result: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','rooms','users_pets','bots','items','room_models_custom','room_rights','room_votes','room_wordfilter','world_native_rooms')")
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.size() != 10 or result.rows.any(func(row):return str(row.engine).to_lower() != "innodb"):return {"error":"room_deletion_transaction_storage_required"}
	return {}
func execute(uid: int, peer: int, id: int) -> Dictionary:
	if not enabled:return {"error":"room_companion_authority_pending"}
	var ready := await storage()
	if ready.has("error"):return ready
	var user: Dictionary = await authority.catalog.account(uid)
	var original: Dictionary = await authority.catalog.room(id)
	if user.has("error"):return user
	if original.has("error"):return original
	if int(original.owner_id) != uid and str(user.acc_anyroomowner) != "1":return {"error":"room_owner_required"}
	if int(user.home_room) == id:return {"error":"home_room_cannot_be_deleted"}
	if int(original.guild_id) > 0 and (authority.groups == null or not authority.groups.enabled):return {"error":"room_guild_authority_pending"}
	if not authority.runtime.rooms.has(id):
		var loaded: Dictionary = await authority.load_room(original)
		if loaded.has("error"):return loaded
	var room: Dictionary = authority.runtime.rooms.get(id,{})
	if room.is_empty():return {"error":"room_not_loaded"}
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	if not room.payload.get("dungeonExit",{}).is_empty():return {"error":"dungeon_cannot_be_deleted"}
	if before_delete.is_valid() and before_delete.call(uid,room):return {"error":"room_deletion_cancelled"}
	for actor in room.inhabitants.values():
		if actor.get("mount_managed",false) or (not actor.get("pet_transfer_managed",false) and not actor.get("bot_managed",false)):return {"error":"room_companion_authority_pending"}
		if actor.get("pet_feed_pending",false):return {"error":"pet_interaction_pending"}
	if authority.signs.pending.values().any(func(entry):return is_same(entry.room,room)):return {"error":"vote_recovery_pending"}
	var owners: Array = [uid,int(original.owner_id)]
	for actor in room.inhabitants.values():owners.append(int(actor.view.owner_id))
	for item in room.payload.get("furniture",[]):owners.append(int(item.get("user_id",item.get("owner_id",0))))
	var unique: Array = []
	for owner in owners:
		if not unique.has(owner):unique.append(owner)
	unique.sort()
	if not session(uid,peer):return {"error":"room_connection_closed"}
	room.mutating = true
	var remove_companions := func():return await stage(room)
	var still_current := func():return session(uid,peer) and is_same(authority.runtime.rooms.get(id),room)
	var result: Dictionary = await authority.catalog.delete(uid,id,remove_companions,unique,still_current)
	if result.has("error"):room.mutating = false
	# The caller closes participants/cache before delivering global inventories.
	return result
func stage(room: Dictionary) -> Dictionary:
	var id := int(room.id)
	var selected: Dictionary = await database.query("SELECT (SELECT COUNT(*) FROM users_pets WHERE room_id=%d)+(SELECT COUNT(*) FROM bots WHERE room_id=%d) AS n,(SELECT COUNT(*) FROM items WHERE room_id=%d) AS furniture_count" % [id,id,id])
	if selected.has("error"):return {"error":"database_unavailable"}
	if int(selected.rows[0].n) != room.inhabitants.size():return {"error":"room_companions_changed"}
	var furniture_count := int(selected.rows[0].furniture_count)
	selected = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [Inventory.COLUMNS,id])
	if selected.has("error"):return {"error":"database_unavailable"}
	var items: Array = selected.rows
	if items.size() != furniture_count or items.size() != room.payload.get("furniture",[]).size():return {"error":"room_furniture_changed"}
	var furniture: Array = []
	for item in items:
		var cached: Dictionary = authority.cached_item(room,int(item.id))
		if cached.is_empty() or int(cached.get("user_id",cached.get("owner_id",0))) != int(item.user_id) or int(cached.item_id) != int(item.item_id) or str(cached.interaction_type) != str(item.interaction_type) or not Furniture.supported(item):return {"error":"room_furniture_changed"}
		if str(item.interaction_type) == "monsterplant_seed" and str(item.extra_data).is_empty():
			item.extra_data = str(cached.extra_data)
			var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(item.extra_data)),int(item.id),id])
			if saved.has("error"):return {"error":"database_unavailable"}
		if str(item.interaction_type) in ["pressureplate","dice"]:item.extra_data = "0"
		item.room_id = 0;furniture.append(Inventory.view(item,true))
	var returned: Dictionary = await authority.lifecycle.save(room,false)
	if returned.has("error"):return returned
	selected = await database.query("SELECT b.*,u.username AS owner_name FROM bots b JOIN users u ON u.id=b.user_id WHERE b.room_id=%d ORDER BY b.id FOR UPDATE OF b" % id)
	if selected.has("error"):return {"error":"database_unavailable"}
	var bots: Array = []
	for row in selected.rows:
		var key := preload("res://room_actor_identity.gd").key(int(row.id),false)
		var actor: Dictionary = room.inhabitants.get(key,{})
		if not actor.get("bot_managed",false) or int(actor.view.owner_id) != int(row.user_id) or str(row.type) not in ["generic","bartender"]:return {"error":"room_companions_changed"}
		var saved: Dictionary = await database.query("UPDATE bots SET room_id=0,dance=0 WHERE id=%d AND room_id=%d" % [int(row.id),id])
		if saved.has("error"):return {"error":"database_unavailable"}
		row.room_id = 0;row.dance = 0;bots.append(row)
	return {"pets":returned.returned,"bots":bots,"items":furniture,"awards":returned.awards}
func publish(result: Dictionary) -> void:
	if not result.has("_returns"):return
	var returned: Dictionary = result._returns;result.erase("_returns")
	var service = authority.companions
	for row in returned.pets:
		var pet := Transfers.inventory_view(row,true)
		if int(row.type) == 16:pet.placeable = service.plants.enabled
		service.transfers.inventory_changed.emit(int(row.user_id),pet,false)
	for row in returned.bots:
		inventory_returned.emit(int(row.user_id),"companions.bot_inventory",{"userId":int(row.user_id),"bot":service.bots.inventory_view(row,true),"removed":false})
	var owners := {}
	for item in returned.items:
		var owner := int(item.user_id)
		if not owners.has(owner):owners[owner] = []
		owners[owner].append(item)
	for owner in owners:
		var items: Array = owners[owner]
		for offset in range(0,items.size(),100):inventory_returned.emit(int(owner),"inventory.returned",{"userId":int(owner),"items":items.slice(offset,mini(offset+100,items.size()))})
	service.plants.publish(returned.awards)
