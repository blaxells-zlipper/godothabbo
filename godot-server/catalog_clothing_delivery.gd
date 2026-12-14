extends RefCounted
## A clothing purchase first creates its physical furniture. Only the original
## placed-item redemption unlocks wardrobe sets and consumes that same item.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Inventory = preload("res://room_inventory.gd")
const Furniture = preload("res://room_furniture.gd")
const Integer = preload("res://clothing_validation.gd")
signal event(recipients: Array,topic: String,payload: Dictionary)
var database;var rooms;var social;var receipts
var enabled := false
func _init(connection,authority = null,messenger = null):database = connection;rooms = authority;social = messenger;receipts = Receipts.new(connection)
static func kind(base: Dictionary) -> String:return "clothing" if str(base.get("interaction_type",""))=="clothing" and str(base.get("type",""))=="s" else ""
static func set_ids(raw: String) -> Dictionary:
	var parts := Integer.java_split(raw,",");var result: Array = []
	if parts.is_empty():return {"error":"clothing_definition_invalid"}
	for token in parts:
		var parsed: Variant = Integer.integer(str(token))
		if parsed==null:return {"error":"clothing_definition_invalid"}
		result.append(int(parsed))
	return {"ids":result}
static func decorate(item: Dictionary) -> Dictionary:
	if kind(item)=="clothing":item._native_clothing = true;item.allow_walk = "0";item.object_data = {"type":2,"values":[""]}
	return item
func stage(uid: int,base_id: int,_offer: Dictionary,_now: int,context: Dictionary = {}) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,item_name,type,interaction_type FROM items_base WHERE id=%d" % base_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"catalog_reward_definition_missing"}
	if kind(found.rows[0]).is_empty():return {"handled":false}
	if not preload("res://furniture_resource_policy.gd").allowed_id(base_id):return {"error":"furniture_graphic_unavailable"}
	var serial: Dictionary = context.get("limited",{});var extra := str(context.get("extraData",""))
	var numbered := "0:0" if serial.is_empty() else "%d:%d" % [int(serial.total),int(serial.number)]
	var inserted: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data,limited_data) VALUES(%d,%d,0,%s,%s)" % [uid,base_id,Mysql.sql_text(extra),Mysql.sql_text(numbered)])
	return {"error":"database_unavailable"} if inserted.has("error") else {"items":[{"id":int(inserted.insert_id),"baseId":base_id}],"clothing":true}
func owned(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT c.id,c.name,c.setid FROM users_clothing u JOIN catalog_clothing c ON c.id=u.clothing_id WHERE u.user_id=%d ORDER BY c.id" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	var ids: Array = [];var sets: Array = [];var names: Array = []
	for row in found.rows:
		if ids.has(int(row.id)):continue
		ids.append(int(row.id));names.append(str(row.name))
		var parsed := set_ids(str(row.setid))
		if parsed.has("error"):return parsed
		sets.append_array(parsed.ids)
	return {"userId":uid,"clothingIds":ids,"setIds":sets,"names":names}
func session(uid: int,peer: int) -> bool:return social!=null and peer>0 and social.peer(uid)==peer
func current(frame: Dictionary) -> bool:
	return session(int(frame.uid),int(frame.peer)) and is_same(rooms.runtime.rooms.get(int(frame.room.id)),frame.room) and is_same(frame.room.actors.get(int(frame.uid)),frame.actor) and rooms.runtime.membership.get(int(frame.uid),{})==frame.member
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled or rooms==null:return {"error":"native_clothing_not_enabled"}
	if not session(uid,peer):return {"error":"native_clothing_session_required"}
	if method=="economy.clothing.owned":
		var account: Dictionary = await rooms.catalog.account(uid)
		if account.has("error"):return account
		return await owned(uid)
	if method!="economy.clothing.redeem":return {"error":"unknown_clothing_method"}
	if not Receipts.valid(params.get("request")) or not rooms.valid_id(params.get("itemId")):return {"error":"invalid_clothing_request"}
	var identity := {"itemId":int(params.itemId)};var key := str(params.request)
	var previous: Dictionary = await receipts.lookup(uid,key,"clothing-redeem",identity)
	if previous.has("error"):return previous
	if previous.has("receipt"):return previous.receipt
	var member: Dictionary = rooms.runtime.membership.get(uid,{}).duplicate(true)
	var room: Dictionary = rooms.runtime.rooms.get(int(member.get("room",0)),{})
	if room.is_empty() or int(member.get("peer",0))!=peer:return {"error":"room_session_required"}
	if room.get("mutating",false):return {"error":"furniture_busy"}
	var frame := {"room":room,"uid":uid,"peer":peer,"member":member,"actor":room.actors.get(uid,{})}
	room.mutating = true;var result := await redeem(frame,key,identity);room.mutating = false;return result
func abort(error: String) -> Dictionary:
	await database.rollback();return {"error":error}
func redeem(frame: Dictionary,key: String,identity: Dictionary) -> Dictionary:
	var engine: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('items','users_clothing','users','rooms','world_native_purchases')")
	if engine.has("error") or engine.rows.size()!=5 or engine.rows.any(func(row):return str(row.engine).to_lower()!="innodb"):return {"error":"database_unavailable","reason":"clothing_transaction_storage_required"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var uid := int(frame.uid);var room: Dictionary = frame.room;var id := int(identity.itemId)
	var account: Dictionary = await rooms.catalog.account(uid,true)
	if account.has("error"):return await abort(str(account.error))
	var previous: Dictionary = await receipts.lookup(uid,key,"clothing-redeem",identity)
	if previous.has("error"):return await abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var meta: Dictionary = await database.query("SELECT owner_id,guild_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if meta.has("error"):return await abort("database_unavailable")
	if meta.rows.is_empty():return await abort("room_not_found")
	if int(meta.rows[0].users)>0:return await abort("room_owned_by_legacy_service")
	var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1" % [int(room.id),uid])
	if rights.has("error"):return await abort("database_unavailable")
	var shared := false
	if int(meta.rows[0].guild_id)>0 and rooms.groups!=null and rooms.groups.enabled:
		var group: Dictionary = await rooms.groups.rights(int(meta.rows[0].guild_id),uid)
		if group.has("error"):return await abort(str(group.error))
		shared = bool(group.allowed)
	if int(meta.rows[0].owner_id)!=uid and str(account.acc_anyroomowner)!="1" and rights.rows.is_empty() and not shared:return await abort("room_rights_required")
	var selected: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [Inventory.COLUMNS,id,int(room.id)])
	if selected.has("error"):return await abort("database_unavailable")
	if selected.rows.is_empty():return await abort("clothing_not_in_room")
	var item: Dictionary = selected.rows[0];var cached: Dictionary = rooms.cached_item(room,id)
	if int(item.user_id)!=uid:return await abort("clothing_item_not_owned")
	if kind(item)!="clothing":return await abort("clothing_item_required")
	if cached.is_empty() or int(cached.item_id)!=int(item.item_id) or int(cached.user_id)!=uid or int(cached.x)!=int(item.x) or int(cached.y)!=int(item.y) or int(cached.rot)!=int(item.rot) or absf(float(cached.z)-float(item.z))>0.000001:return await abort("room_furniture_changed")
	var definition: Dictionary = await database.query("SELECT id,name,setid FROM catalog_clothing WHERE LOWER(name)=%s ORDER BY id LIMIT 2" % Mysql.sql_text(str(item.item_name).to_lower()))
	if definition.has("error"):return await abort("database_unavailable")
	if definition.rows.is_empty():return await abort("clothing_definition_missing")
	if definition.rows.size()!=1:return await abort("clothing_definition_ambiguous")
	var cloth: Dictionary = definition.rows[0]
	if set_ids(str(cloth.setid)).has("error"):return await abort("clothing_definition_invalid")
	var already: Dictionary = await database.query("SELECT clothing_id FROM users_clothing WHERE user_id=%d AND clothing_id=%d FOR UPDATE" % [uid,int(cloth.id)])
	if already.has("error"):return await abort("database_unavailable")
	if not already.rows.is_empty():return await abort("clothing_already_owned")
	if (await database.query("INSERT INTO users_clothing(user_id,clothing_id) VALUES(%d,%d)" % [uid,int(cloth.id)])).has("error"):return await abort("database_unavailable")
	var removed: Dictionary = await database.query("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=%d" % [id,uid,int(room.id)])
	if removed.has("error") or int(removed.affected)!=1:return await abort("clothing_not_in_room")
	var wardrobe := await owned(uid)
	if wardrobe.has("error"):return await abort(str(wardrobe.error))
	var result := {"success":true,"redeemed":true,"itemId":id,"clothingId":int(cloth.id),"owned":wardrobe,"setIds":wardrobe.setIds,"names":wardrobe.names}
	var saved: Dictionary = await receipts.save(uid,key,"clothing-redeem",identity,result)
	if saved.has("error"):return await abort(str(saved.error))
	if not current(frame):return await abort("native_clothing_session_required")
	if (await database.commit()).has("error"):rooms.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if current(frame):event.emit([int(frame.peer)],"clothing.changed",result)
	if is_same(rooms.runtime.rooms.get(int(room.id)),room):remove_projection(room,item)
	return result
func remove_projection(room: Dictionary,item: Dictionary):
	var affected: Array = Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	var remaining: Array = room.payload.furniture.filter(func(value):return int(value.id)!=int(item.id))
	var geometry = room.geometry.clone_layout();var rebuilt := Furniture.rebuild(geometry,remaining)
	if rebuilt.has("error"):rooms.invalidate(int(room.id));return
	room.payload.furniture = remaining;room.geometry = geometry;room.surfaces = rebuilt.surfaces
	rooms.runtime.index_pressure(room);rooms.runtime.refresh_occupancy(room)
	rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":int(item.id),"removed":true})
	rooms.runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true);rooms.inventory.refresh_actors(room,affected)
