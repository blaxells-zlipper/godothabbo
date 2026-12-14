extends RefCounted
## Original owned effects and FX boxes. No public effect-grant operation.
## A consumed physical box, permanent ownership and its receipt commit together.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Furniture = preload("res://room_furniture.gd")
var authority;var database;var receipts
var enabled := false
var sessions: Dictionary = {}
var removals: Array = []
var ready := false
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())
func _init(rooms):authority = rooms;database = rooms.database;receipts = Receipts.new(database)
func now() -> int:return int(clock_seconds.call())
static func integer(value: Variant) -> bool:return preload("res://room_catalog.gd").integer(value)
static func java_int(value: int) -> int:return (value+2147483648)%4294967296-2147483648
static func remaining_time(row: Dictionary,clock: int) -> int:
	return 2147483647 if int(row.duration) <= 0 else java_int(clock-int(row.activation_timestamp)+int(row.duration))
static func activate(row: Dictionary,clock: int) -> Dictionary:
	var value := row.duplicate(true)
	if int(value.duration) > 0:
		if int(value.total) > 0 and int(value.activation_timestamp) >= 0 and clock-int(value.activation_timestamp) >= int(value.duration):value.activation_timestamp = -1;value.total = int(value.total)-1
		if int(value.total) <= 0:return {"exhausted":true,"effect":value}
	value.activation_timestamp = clock
	return {"effect":value}
static func view(row: Dictionary,clock: int) -> Dictionary:
	var active := int(row.activation_timestamp) >= 0;var permanent := int(row.duration) <= 0
	return {"id":int(row.effect),"duration":2147483647 if permanent else int(row.duration),"remaining":0 if permanent or not active else remaining_time(row,clock),"quantity":0 if permanent else int(row.total)-(1 if active else 0),"permanent":permanent,"activated":active,"rankEffect":row.get("rankEffect",false)}
func storage() -> Dictionary:
	if ready:return {}
	var found: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.tables WHERE table_schema=DATABASE() AND table_name IN('users','rooms','items','users_effects','world_native_purchases')")
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != 5 or found.rows.any(func(row):return str(row.engine).to_lower() != "innodb"):return {"error":"effects_transaction_storage_required"}
	ready = true;return {}
func account(uid: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT u.id,u.gender,u.online,u.disabled,p.room_effect FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d%s" % [uid," FOR UPDATE OF u" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or str(found.rows[0].disabled) != "0":return {"error":"account_unavailable"}
	if str(found.rows[0].online) != "0":return {"error":"account_owned_by_legacy_service"}
	return found.rows[0]
func prepare_user(uid: int,peer: int) -> Dictionary:
	if not enabled:return {}
	if int(sessions.get(uid,{}).get("peer",0)) == peer:return {}
	var user := await account(uid)
	if user.has("error"):return user
	sessions[uid] = {"peer":peer,"selected":int(user.get("room_effect",0)),"rankEffect":int(user.get("room_effect",0))}
	return {}
func entered(room: Dictionary,actor: Dictionary) -> void:
	if not enabled or int(actor.get("unit_type",1)) != 1:return
	var state: Dictionary = sessions.get(int(actor.id),{})
	if int(state.get("peer",0)) != int(actor.peer) or int(state.get("selected",0)) == 0:return
	actor.view = actor.get("view",{});actor.view.effect = int(actor.get("native_class_effect",state.selected))
func peer_closed(uid: int,peer: int) -> void:
	if int(sessions.get(uid,{}).get("peer",0)) == peer:sessions.erase(uid)
func context(uid: int,peer: int) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if room.is_empty() or not room.actors.has(uid):return {}
	return {"uid":uid,"peer":peer,"member":member.duplicate(),"room":room,"actor":room.actors[uid]}
func current(entry: Dictionary) -> bool:
	return authority.runtime.membership.get(int(entry.uid),{}) == entry.member and is_same(authority.runtime.rooms.get(int(entry.member.room)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func owned(uid: int,rank_effect: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT effect,duration,activation_timestamp,total FROM users_effects WHERE user_id=%d ORDER BY effect LIMIT 2001%s" % [uid," FOR UPDATE" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 2000:return {"error":"effects_inventory_limit"}
	var effects := {}
	for row in found.rows:
		if effects.has(int(row.effect)):return {"error":"effect_inventory_ambiguous"}
		effects[int(row.effect)] = row
	if rank_effect > 0:effects[rank_effect] = {"effect":rank_effect,"duration":0,"activation_timestamp":now(),"total":1,"rankEffect":true}
	return {"effects":effects}
func give(entry: Dictionary,row: Dictionary) -> void:
	authority.walk_effects.give(entry.room,entry.actor,int(row.effect))
	if int(row.duration) > 0:entry.actor.effect_due = now()+remaining_time(row,now())
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_effect_inventory_not_enabled"}
	var entry := context(uid,peer)
	if entry.is_empty():return {"error":"room_session_required"}
	if method == "effects.box":
		if not integer(params.get("itemId")) or int(params.itemId) <= 0:return {"error":"invalid_furniture"}
		return await open_box(uid,peer,int(params.itemId))
	if method not in ["effects.inventory","effects.activate","effects.enable"]:return {"error":"unknown_method"}
	if method != "effects.inventory" and not integer(params.get("effectId")):return {"error":"invalid_effect"}
	var setup := await prepare_user(uid,peer)
	if setup.has("error"):return setup
	var safe := await storage()
	if safe.has("error"):return safe
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	var selected := await owned(uid,int(user.get("room_effect",0)),true)
	if selected.has("error"):return await abort(str(selected.error))
	var effects: Dictionary = selected.effects;var value := 0;var updated := {};var exhausted := false
	if method != "effects.inventory":
		value = int(params.effectId)
		if value > 0 or method == "effects.activate":
			if not effects.has(value):return await abort("effect_not_owned")
			updated = effects[value]
			if method == "effects.activate" or int(updated.activation_timestamp) < 0 or int(updated.duration) > 0 and now()-int(updated.activation_timestamp) >= int(updated.duration):
				var activated := activate(updated,now());updated = activated.effect;exhausted = activated.get("exhausted",false)
				if not updated.get("rankEffect",false):
					if (await database.query("UPDATE users_effects SET activation_timestamp=%d,total=%d WHERE user_id=%d AND effect=%d" % [int(updated.activation_timestamp),int(updated.total),uid,value])).has("error"):return await abort()
				effects[value] = updated
	if not current(entry):return await abort("room_session_required")
	if (await database.commit()).has("error"):
		if method != "effects.inventory":authority.invalidate(int(entry.member.room))
		return {"error":"database_unavailable" if method == "effects.inventory" else "database_commit_uncertain"}
	if not current(entry):return {"error":"room_session_required"}
	if exhausted:
		if int(sessions[uid].selected) == value:sessions[uid].selected = 0
		return {"error":"effect_expired","id":value}
	if method == "effects.enable":
		sessions[uid].selected = maxi(0,value)
		if value > 0:give(entry,updated)
		else:authority.walk_effects.give(entry.room,entry.actor,0)
	return {"backend":"godot","effects":effects.values().map(func(row):return view(row,now())),"selected":int(sessions[uid].selected)}
func box_key(id: int) -> String:return "native-effects-box-"+str(id)
func open_box(uid: int,peer: int,id: int) -> Dictionary:
	var entry := context(uid,peer)
	if not enabled or entry.is_empty():return {"error":"room_session_required"}
	if entry.room.get("mutating",false):return {"error":"room_mutation_busy"}
	var safe := await storage()
	if safe.has("error"):return safe
	var prepared := await prepare_user(uid,peer)
	if prepared.has("error"):return prepared
	entry.room.mutating = true
	var result := await consume(entry,id)
	entry.room.mutating = false
	return result
func consume(entry: Dictionary,id: int) -> Dictionary:
	var uid := int(entry.uid);var rid := int(entry.room.id)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	var recovery: Dictionary = await receipts.lookup(uid,box_key(id),"effects.box",{"itemId":id})
	if recovery.has("error"):return await abort(str(recovery.error))
	if recovery.has("receipt"):
		var confirmed: Dictionary = await database.query("SELECT effect,duration FROM users_effects WHERE user_id=%d AND effect=%d" % [uid,int(recovery.receipt.effect)])
		if confirmed.has("error"):return await abort()
		await database.rollback()
		if current(entry) and not confirmed.rows.is_empty() and int(confirmed.rows[0].duration) <= 0:
			sessions[uid].selected = int(recovery.receipt.effect);give(entry,confirmed.rows[0])
		return recovery.receipt
	var room: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % rid)
	if room.has("error"):return await abort()
	if room.rows.is_empty() or int(room.rows[0].users) != 0:return await abort("room_owned_by_legacy_service")
	var found: Dictionary = await database.query("SELECT i.id,i.user_id,i.item_id,i.extra_data,b.interaction_type,b.effect_id_male,b.effect_id_female FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [id,rid])
	if found.has("error"):return await abort()
	if found.rows.is_empty():return await abort("furniture_not_found")
	var item: Dictionary = found.rows[0]
	if str(item.interaction_type) != "fx_box":return await abort("effect_box_required")
	if not preload("res://furniture_resource_policy.gd").allowed_id(int(item.item_id)):return await abort("furniture_graphic_unavailable")
	if int(item.user_id) != uid:await database.rollback();return {"unchanged":true,"reason":"effect_box_owner_required"}
	var effect := int(item.effect_id_female if str(user.gender) == "F" else item.effect_id_male)
	if str(item.extra_data) == "1" or effect <= 0:await database.rollback();return {"unchanged":true}
	var existing: Dictionary = await database.query("SELECT effect FROM users_effects WHERE user_id=%d AND effect=%d" % [uid,effect])
	if existing.has("error"):return await abort()
	if not existing.rows.is_empty() or int(user.get("room_effect",0)) == effect:await database.rollback();return {"unchanged":true,"reason":"effect_box_already_owned","effect":effect}
	var original: Dictionary = authority.cached_item(entry.room,id)
	if original.is_empty():return await abort("furniture_not_found")
	var affected: Array = Furniture.cells(original,Vector2i(int(original.x),int(original.y)),int(original.rot))
	var items: Array = entry.room.payload.get("furniture",[]).filter(func(value):return int(value.id) != id)
	var geometry = preload("res://room_geometry.gd").new()
	if not geometry.parse(str(entry.room.payload.heightmap),entry.room.geometry.door,entry.room.geometry.door_direction):return await abort("room_model_missing")
	geometry.diagonal = entry.room.geometry.diagonal;geometry.walkthrough = entry.room.geometry.walkthrough;geometry.max_step = entry.room.geometry.max_step;geometry.allow_falling = entry.room.geometry.allow_falling;geometry.max_path_ms = entry.room.geometry.max_path_ms
	var built = Furniture.rebuild(geometry,items)
	if built.has("error"):return await abort(str(built.error))
	var created: Dictionary = await database.query("INSERT INTO users_effects(user_id,effect,duration,activation_timestamp,total) VALUES(%d,%d,0,%d,1)" % [uid,effect,now()])
	if created.has("error"):return await abort()
	if (await database.query("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=%d" % [id,uid,rid])).has("error"):return await abort()
	var receipt := {"success":true,"itemId":id,"baseId":int(item.item_id),"roomId":rid,"effect":effect,"permanent":true,"removed":true}
	if (await receipts.save(uid,box_key(id),"effects.box",{"itemId":id},receipt)).has("error"):return await abort()
	if not current(entry):return await abort("room_session_required")
	if (await database.commit()).has("error"):authority.invalidate(rid);return {"error":"database_commit_uncertain"}
	if not is_same(authority.runtime.rooms.get(rid),entry.room):
		if authority.runtime.rooms.has(rid):authority.invalidate(rid)
		receipt.refreshRequired = true;return receipt
	entry.room.payload.furniture = items;entry.room.geometry = geometry;entry.room.surfaces = built.surfaces
	if authority.wired != null and authority.wired.enabled:authority.wired.runtime_host.transfer(rid,"rooms.pickup",item)
	authority.runtime.index_pressure(entry.room);authority.runtime.refresh_occupancy(entry.room)
	authority.inventory.refresh_actors(entry.room,affected)
	if current(entry):sessions[uid].selected = effect;give(entry,{"effect":effect,"duration":0})
	authority.runtime.emit_room(rid,"rooms.furniture",{"itemId":id,"state":"1"})
	removals.append({"room":entry.room,"id":id,"owner":uid,"due":Time.get_ticks_msec()+500})
	return receipt
func poll(milliseconds: int) -> void:
	if not enabled:return
	for task in removals.duplicate():
		if milliseconds < int(task.due):continue
		removals.erase(task)
		if is_same(authority.runtime.rooms.get(int(task.room.id)),task.room):authority.runtime.emit_room(int(task.room.id),"rooms.item",{"itemId":int(task.id),"ownerId":int(task.owner),"removed":true})
func expire(id: int,_odd: bool) -> void:
	if not authority.runtime.rooms.has(id):return
	var room: Dictionary = authority.runtime.rooms[id]
	for actor in room.actors.values()+room.inhabitants.values():
		if actor.has("effect_due") and now() > int(actor.effect_due):authority.walk_effects.give(room,actor,0)
