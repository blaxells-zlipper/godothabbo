extends RefCounted
## Original transient play timers; completion atomically saves live happiness
## and resets the same item. A receipt resolves a lost COMMIT without replay.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://pet_items.gd")
const Numeric = preload("res://pet_rules.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
const Furniture = preload("res://room_furniture.gd")
var companions
var simulation
var authority
var database
var pending: Array = []
var configured := false
var cleanup_due := 0
var monotonic: Callable = func():return Time.get_ticks_msec()
func _init(service, driver):
	companions = service; simulation = driver; authority = service.authority; database = service.database
	authority.runtime.pet_leaving.connect(leaving)
func configure() -> Dictionary:
	if configured: return {}
	var selected: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('world_native_pet_item_ops','items','users','rooms','users_pets')")
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() != 5 or selected.rows.any(func(row):return str(row.engine).to_lower() != "innodb"): return {"error":"pet_item_transaction_storage_required"}
	configured = true
	return {}
func enter(room: Dictionary, actor: Dictionary, item: Dictionary) -> void:
	if int(actor.pet_state.energy) <= 35: return
	var result := Rules.toy(actor.pet_state,int(simulation.choose.call(20)))
	actor.pet_state = result.state
	simulation.set_goal(room,actor,Vector2i(int(item.x),int(item.y)))
	actor.direction = int(item.rot); actor.head_direction = actor.direction; actor.pet_visual_dirty = true
	actor.view.petAction = "pla"
	pending.append({"key":Crypto.new().generate_random_bytes(16).hex_encode(),"pet":int(actor.view.entityId),"owner":int(actor.view.owner_id),"item":int(item.id),"base":int(item.item_id),"due":int(monotonic.call())+int(result.delay)})
	publish(room,item,"1",true)
func publish(room: Dictionary, item: Dictionary, state: String, force := false) -> void:
	var changed := str(item.extra_data) != state; item.extra_data = state
	if changed or force: authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":state})
func leaving(room: Dictionary, actor: Dictionary, item: Dictionary) -> void:
	if str(item.get("interaction_type","")) == "pet_toy" and simulation.active(room,actor): publish(room,item,"0",true)
func next(now: int) -> Dictionary:
	for entry in pending:
		if int(entry.due) <= now: return entry
	return {}
func needs_work(now: int) -> bool: return not next(now).is_empty() or (configured and now >= cleanup_due)
func locate(pet: int, owner: int) -> Dictionary:
	for room in authority.runtime.rooms.values():
		var actor: Dictionary = room.inhabitants.get(Inhabitants.key(pet,true),{})
		if not actor.is_empty() and int(actor.view.owner_id) == owner: return {"room":room,"actor":actor}
	return {}
func step(now: int) -> Dictionary:
	var entry := next(now)
	if entry.is_empty():
		if not configured or now < cleanup_due: return {}
		var pruned: Dictionary = await database.query("DELETE FROM world_native_pet_item_ops WHERE server_scope=%s AND created_at<%d LIMIT 256" % [Mysql.sql_text(authority.scope),maxi(0,int(Time.get_unix_time_from_system())-86400)])
		cleanup_due = now+(1000 if pruned.has("error") or int(pruned.get("affected",0)) >= 256 else 600000)
		return {"error":"database_unavailable"} if pruned.has("error") else {"backend":"godot","pruned":true}
	var frozen: Array = []
	var live := locate(int(entry.pet),int(entry.owner))
	if not live.is_empty() and live.actor.get("pet_feed_pending",false): entry.due = now+50; return {"error":"pet_interaction_pending"}
	for room in authority.runtime.rooms.values():
		if (not live.is_empty() and is_same(room,live.room)) or room.get("pet_item_instances",{}).has(int(entry.item)):
			if room.get("mutating",false): entry.due = now+50; return {"error":"room_mutation_busy"}
			frozen.append(room)
	for room in frozen: room.mutating = true
	var result: Dictionary
	if (await database.begin()).has("error"): result = {"error":"database_unavailable"}
	else:
		result = await mutate(entry)
		if result.has("error"): await database.rollback()
		else:
			var committed: Dictionary = await database.commit()
			if committed.has("error"): result = {"error":"database_commit_uncertain"}
	for room in frozen: room.mutating = false
	if result.has("error"):
		entry.due = now+1000
		if result.error == "database_commit_uncertain":
			for room in frozen: authority.invalidate(int(room.id))
		return result
	pending.erase(entry)
	if not result.get("replayed",false): apply(entry,result)
	return result
func mutate(entry: Dictionary) -> Dictionary:
	var selected: Dictionary = await database.query("SELECT result FROM world_native_pet_item_ops WHERE operation_key=%s AND server_scope=%s FOR UPDATE" % [Mysql.sql_text(entry.key),Mysql.sql_text(authority.scope)])
	if selected.has("error"): return {"error":"database_unavailable"}
	if not selected.rows.is_empty(): return {"backend":"godot","replayed":true}
	selected = await database.query("SELECT user_id,room_id,item_id FROM items WHERE id=%d" % int(entry.item))
	if selected.has("error"): return {"error":"database_unavailable"}
	var item: Dictionary = {} if selected.rows.is_empty() else selected.rows[0]
	var owners: Array = [int(entry.owner)]
	if not item.is_empty() and not owners.has(int(item.user_id)): owners.append(int(item.user_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	selected = await database.query("SELECT * FROM users_pets WHERE id=%d FOR UPDATE" % int(entry.pet))
	if selected.has("error"): return {"error":"database_unavailable"}
	var pet: Dictionary = {} if selected.rows.is_empty() else selected.rows[0]
	selected = await database.query("SELECT user_id,room_id,item_id FROM items WHERE id=%d FOR UPDATE" % int(entry.item))
	if selected.has("error"): return {"error":"database_unavailable"}
	var current: Dictionary = {} if selected.rows.is_empty() else selected.rows[0]
	if current != item: return {"error":"pet_item_changed_during_callback"}
	var room_ids: Array = []
	if not item.is_empty() and int(item.room_id) > 0: room_ids.append(int(item.room_id))
	if not pet.is_empty() and int(pet.room_id) > 0 and not room_ids.has(int(pet.room_id)): room_ids.append(int(pet.room_id))
	room_ids.sort()
	for id in room_ids:
		selected = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(id))
		if selected.has("error"): return {"error":"database_unavailable"}
		if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(id)): return {"error":"room_authority_not_migrated"}
	var result := {"backend":"godot","petId":int(entry.pet),"itemId":int(entry.item),"stats":{},"itemRoom":0,"petRoom":0}
	if not pet.is_empty() and int(pet.user_id) == int(entry.owner):
		var live := locate(int(entry.pet),int(entry.owner))
		if not live.is_empty():
			if not simulation.active(live.room,live.actor) or int(live.room.id) != int(pet.room_id): return {"error":"pet_changed_during_callback"}
			pet = simulation.overlay(pet,live.actor)
		pet.happiness = Numeric.bounded_add(int(pet.happiness),25,100)
		selected = await database.query("UPDATE users_pets SET happiness=%d,energy=%d,hunger=%d,thirst=%d WHERE id=%d AND user_id=%d" % [int(pet.happiness),int(pet.energy),int(pet.hunger),int(pet.thirst),int(entry.pet),int(entry.owner)])
		if selected.has("error"): return {"error":"database_unavailable"}
		result.stats = {"happiness":int(pet.happiness),"energy":int(pet.energy),"hunger":int(pet.hunger),"thirst":int(pet.thirst)}; result.petRoom = int(pet.room_id)
	if not item.is_empty() and int(item.item_id) == int(entry.base):
		selected = await database.query("UPDATE items SET extra_data='0' WHERE id=%d AND item_id=%d" % [int(entry.item),int(entry.base)])
		if selected.has("error"): return {"error":"database_unavailable"}
		result.itemRoom = int(item.room_id)
	selected = await database.query("INSERT INTO world_native_pet_item_ops(operation_key,server_scope,kind,pet_id,item_id,user_id,result,created_at) VALUES(%s,%s,'toy',%d,%d,%d,%s,%d)" % [Mysql.sql_text(entry.key),Mysql.sql_text(authority.scope),int(entry.pet),int(entry.item),int(entry.owner),Mysql.sql_text(JSON.stringify(result)),int(Time.get_unix_time_from_system())])
	return {"error":"database_unavailable"} if selected.has("error") else result
func apply(entry: Dictionary, result: Dictionary) -> void:
	var live := locate(int(entry.pet),int(entry.owner))
	if not live.is_empty() and int(live.room.id) == int(result.petRoom) and not result.stats.is_empty():
		live.actor.pet_state = Rules.toy_finished(live.actor.pet_state)
		live.actor.pet_state.happiness = int(result.stats.happiness)
		live.actor.view.petAction = "eat" if live.actor.pet_state.statuses.has("EAT") else ""
		authority.runtime.emit_room(int(live.room.id),"rooms.moved",{"units":[authority.runtime.movement(live.actor,live.actor.at,bool(live.actor.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
		authority.runtime.emit_room(int(live.room.id),"rooms.pet_care",{"petId":int(entry.pet),"stats":result.stats,"experienceGained":0,"levelUp":false})
	if int(result.itemRoom) > 0:
		var room: Dictionary = authority.runtime.rooms.get(int(result.itemRoom),{})
		if not room.is_empty():
			var item: Dictionary = authority.cached_item(room,int(entry.item))
			if not item.is_empty() and int(item.item_id) == int(entry.base): publish(room,item,"0",true)
