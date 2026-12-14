extends RefCounted
## One-use furniture and the newborn identity commit together. Item-ID locking
## makes retries safe without a second pet store or a Java/PHP gameplay route.
const Mysql = preload("res://mysql.gd")
const Seed = preload("res://pet_seed_rules.gd")
const Transfers = preload("res://pet_transfers.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
var companions
var authority
var database
var policy := Seed.new()
var random := RandomNumberGenerator.new()
var choose: Callable
var uniform: Callable
func _init(service):
	companions = service; authority = service.authority; database = service.database; random.randomize()
	choose = func(bound):return random.randi_range(0,bound-1)
	uniform = func():return random.randf()
func initialize(item: Dictionary) -> Dictionary:
	var value := item.duplicate(true)
	if str(value.interaction_type) == "monsterplant_seed":
		value.extra_data = Seed.seed_text(str(value.extra_data),choose); value.allow_walk = "0"
		value.object_data = {"type":1,"values":{"rarity":str(value.extra_data)}}
	return value
func seed(uid: int, peer: int, params: Dictionary) -> Dictionary:
	return await execute_birth(uid,peer,params)
func available(room: Dictionary) -> bool: return companions.plants.available(room)
func availability_error() -> String: return "pet_plant_authority_pending"
func accepts(item: Dictionary) -> bool: return str(item.get("interaction_type","")) == "monsterplant_seed"
func configure_birth() -> Dictionary: return await companions.plants.configure()
func save_birth(_uid: int, _params: Dictionary, _result: Dictionary) -> Dictionary:return {}
func execute_birth(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("itemId")): return {"error":"invalid_furniture"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if not available(room): return {"error":availability_error()}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var item := int(params.itemId)
	var cached: Dictionary = authority.cached_item(room,item)
	if cached.is_empty() or not accepts(cached): return {"error":"pet_birth_item_required"}
	var ready: Dictionary = await configure_birth()
	if ready.has("error"): return ready
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items'")
	if storage.has("error") or storage.rows.size() != 1 or str(storage.rows[0].engine).to_lower() != "innodb": return {"error":"pet_birth_transaction_storage_required"}
	if not companions.transfers.valid(uid,peer,member,room): return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await hatch(uid,room,cached,params)
	if not result.has("error") and not result.has("row"): result = {"error":"pet_birth_operation_failed"}
	var response := {}
	if not result.has("error"):
		response = {"backend":"godot","itemId":item,"petId":int(result.row.id),"consumed":true}
		var saved := await save_birth(uid,params,response)
		if saved.has("error"):result = saved
	if result.has("error") or not companions.transfers.valid(uid,peer,member,room):
		await database.rollback(); room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var committed: Dictionary = await database.commit(); room.mutating = false
	if committed.has("error"):
		authority.invalidate(int(room.id)); return {"error":"database_commit_uncertain"}
	if not companions.transfers.valid(uid,peer,member,room):
		if is_same(authority.runtime.rooms.get(int(room.id)),room): authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	apply_removal(room,item,result.removal)
	var actor := Transfers.actor(result.row,room.geometry); room.inhabitants[int(actor.id)] = actor
	# ToggleFloorItemEvent performs the first full plant cycle immediately.
	if int(result.row.type) == 16:
		companions.simulation.cycle(room,actor,Time.get_ticks_msec()/1000.0)
		companions.simulation.mark(room,Time.get_ticks_msec()/1000.0)
	authority.runtime.emit_room(int(room.id),"rooms.joined",{"unit":authority.runtime.actor_view(actor)})
	authority.runtime.refresh_occupancy(room)
	return response
func hatch(uid: int, room: Dictionary, cached: Dictionary, params: Dictionary = {}) -> Dictionary:
	# ToggleFloorItemEvent has no furniture-owner or room-rights restriction.
	# Keep same-room visitor use, while locking every affected native account.
	var owners: Array = [uid]
	for owner in [int(cached.user_id)]:
		if not owners.has(owner): owners.append(owner)
	var removal: Dictionary = companions.simulation.feeding.stage_removal({"room":room,"item":int(cached.id)})
	if removal.has("error"): return removal
	for height in removal._pet_heights.values():
		if not owners.has(int(height.owner)): owners.append(int(height.owner))
	owners.sort()
	var account := {}
	for owner in owners:
		var locked: Dictionary = await authority.catalog.account(owner,true)
		if locked.has("error"): return locked
		if owner == uid: account = locked
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)): return {"error":"room_authority_not_migrated"}
	selected = await database.query("SELECT i.*,b.item_name,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(cached.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"furniture_not_found"}
	var item: Dictionary = selected.rows[0]
	for key in ["user_id","room_id","item_id","x","y","rot"]:
		if int(item[key]) != int(cached.get(key,room.id if key == "room_id" else -1)): return {"error":"pet_seed_changed"}
	if float(item.z) != float(cached.z) or not accepts(item) or str(item.interaction_type) != str(cached.interaction_type) or str(item.item_name) != str(cached.item_name): return {"error":"pet_seed_changed"}
	var row: Dictionary = await newborn(uid,item,cached,params)
	if row.has("error"): return row
	row.room_id = int(room.id); row.owner_name = str(account.username); row.x = int(item.x); row.y = int(item.y); row.z = float(item.z); row.rot = 0
	# Room.placePet creates a NORTH-facing unit; its rot argument is unused.
	var fields: Array[String] = []; var values: Array[String] = []
	for key in row:
		if key == "owner_name": continue
		fields.append("`"+str(key)+"`"); values.append(Mysql.sql_text(str(row[key])) if row[key] is String else "%.17f" % float(row[key]) if row[key] is float else str(int(row[key])))
	selected = await database.query("INSERT INTO users_pets(%s) VALUES(%s)" % [",".join(fields),",".join(values)])
	if selected.has("error") or int(selected.get("insert_id",0)) <= 0: return {"error":"database_unavailable"}
	row.id = int(selected.insert_id)
	for height in removal._pet_heights.values():
		selected = await database.query("SELECT user_id,room_id FROM users_pets WHERE id=%d FOR UPDATE" % int(height.id))
		if selected.has("error"): return {"error":"database_unavailable"}
		if selected.rows.is_empty() or int(selected.rows[0].user_id) != int(height.owner) or int(selected.rows[0].room_id) != int(room.id): return {"error":"pet_changed_during_birth"}
		selected = await database.query("UPDATE users_pets SET z=%.17f WHERE id=%d AND room_id=%d" % [float(height.z),int(height.id),int(room.id)])
		if selected.has("error"): return {"error":"database_unavailable"}
	selected = await database.query("DELETE FROM items WHERE id=%d AND room_id=%d AND item_id=%d" % [int(item.id),int(room.id),int(item.item_id)])
	if selected.has("error"): return {"error":"database_unavailable"}
	return {"row":row,"removal":removal}
func newborn(uid: int, item: Dictionary, cached: Dictionary, _params: Dictionary) -> Dictionary:
	var text := str(item.extra_data)
	if text.is_empty(): text = str(cached.extra_data)
	var minimum := Seed.minimum(text,str(item.item_name).contains("rare"),choose)
	if minimum.has("error"): return minimum
	return policy.newborn(uid,int(companions.simulation.clock_seconds.call()),int(minimum.minimum),str(item.item_name).contains("rare"),uniform,choose)
func apply_removal(room: Dictionary, item: int, removal: Dictionary) -> void:
	room.payload.furniture = removal._items; room.geometry = removal._geometry; room.surfaces = removal._surfaces
	authority.runtime.index_pressure(room)
	authority.runtime.emit_room(int(room.id),"rooms.item",{"itemId":item,"ownerId":int(removal._item_owner),"removed":true,"consumed":true})
	authority.inventory.refresh_actors(room,removal._affected)
