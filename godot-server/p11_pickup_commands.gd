extends RefCounted
## The original selection mode returns every placed instance of a base ID.
const Mysql = preload("res://mysql.gd")
const Items = preload("res://room_inventory.gd")
const Furniture = preload("res://room_furniture.gd")
const Resources = preload("res://furniture_resource_policy.gd")
const Water = preload("res://room_water.gd")
const Mode := "plugin_pickup_mode"
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var owner:
	get:return registry.commands
var database:
	get:return registry.database
var storage_verified := false

func _init(parent):registry_ref = weakref(parent)

func execute(f: Dictionary,_definition: Dictionary,_args: PackedStringArray,_request: String) -> Dictionary:
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	var active := not bool(f.actor.get(Mode,false))
	var line: String = await owner.p10.text("pickup.cmd_pickup.on" if active else "pickup.cmd_pickup.off","Modo de recogida activado. Haz doble clic en un mueble." if active else "Modo de recogida desactivado.")
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	f.actor[Mode] = active
	owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line,0)
	owner.event.emit([int(f.peer)],"commands.pickup_mode",{"roomId":int(f.roomId),"active":active})
	return {"handled":true,"success":true,"active":active}

func storage_ready() -> bool:
	if storage_verified:return true
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('items','rooms','room_rights','users','world_native_purchases','world_native_moderation_log')")
	if storage.has("error") or storage.rows.size()!=6:return false
	storage_verified = storage.rows.all(func(row):return str(row.engine).nocasecmp_to("InnoDB")==0)
	return storage_verified

func click(uid: int,peer: int,rid: int,item: Dictionary,params: Dictionary) -> Dictionary:
	var f: Dictionary = owner.p10.frame(uid,peer,rid)
	if f.has("error"):return f
	if not f.actor.get(Mode,false):return {}
	if item.is_empty():return {"error":"furniture_not_found"}
	if f.room.payload.get("world",false) or not f.room.payload.get("dungeonExit",{}).is_empty():return {"error":"outdoor_furniture_protected"}
	if not await storage_ready():return {"error":"native_pickup_transaction_storage_required"}
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	var definition := {}
	for row in registry.definitions:
		if row.get("native_plugin")=="Pickup" and row.get("class")=="PickupCommand":definition = row;break
	if definition.is_empty():return {"error":"native_pickup_command_unavailable"}
	var base := int(item.item_id)
	var expected: Array = f.room.payload.furniture.filter(func(value):return int(value.item_id)==base)
	if expected.is_empty():return {"error":"furniture_not_found"}
	var owners: Array = expected.map(func(value):return int(value.get("user_id",value.get("owner_id",0))))
	if owners.has(0):return {"error":"native_pickup_item_owner_unavailable"}
	var key: String = owner.p10.nonce(str(params.get("request","")))
	f.room.mutating = true
	var result := await transact(f,definition,key,int(item.id),base,expected,owners)
	f.room.mutating = false
	if result.get("error")=="database_commit_uncertain":owner.rooms.invalidate(rid)
	if result.has("error") or result.get("replayed",false):return result
	if result.has("staged"):
		publish(f.room,result.staged)
		result.erase("staged")
	return result

func transact(f: Dictionary,definition: Dictionary,key: String,selected: int,base: int,expected: Array,owners: Array) -> Dictionary:
	var uid := int(f.uid)
	var rid := int(f.roomId)
	var args := PackedStringArray(["pickup","room:"+str(rid),"item:"+str(selected)])
	var transaction = registry.transactions
	var stage: Dictionary = await transaction.begin(f,definition,args,key,owners)
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var permission := await room_rights(uid,rid)
	if permission.has("error"):return await owner.p10.abort(str(permission.error))
	var found: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND i.item_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [Items.COLUMNS,rid,base])
	if found.has("error"):return await owner.p10.abort()
	if found.rows.size()>5000:return await owner.p10.abort("room_streaming_pending")
	var by_id := {}
	for item in expected:by_id[int(item.id)] = item
	var removals: Array = []
	var affected: Array = []
	for row in found.rows:
		if not Resources.available(row):continue
		var live: Dictionary = by_id.get(int(row.id),{})
		if live.is_empty() or int(row.user_id)!=int(live.get("user_id",live.get("owner_id",0))):return await owner.p10.abort("native_command_state_changed")
		var item: Dictionary = owner.rooms.decorate(row,false)
		if not Furniture.supported(item) or str(item.type) not in ["s","i"] or int(item.guild_id)!=0 and (str(item.interaction_type) not in ["guild_furni","guild_forum","guild_gate"] or owner.rooms.groups==null or not owner.rooms.groups.enabled):return await owner.p10.abort("furniture_authority_not_migrated")
		var kind := str(item.interaction_type)
		if owner.rooms.companions.packages.accepts(item) and not owner.rooms.companions.packages.available(f.room):return await owner.p10.abort("pet_package_authority_pending")
		if kind=="monsterplant_seed":
			if not owner.rooms.companions.plants.available(f.room):return await owner.p10.abort("pet_plant_authority_pending")
			item = owner.rooms.inventory.initialized_seed(item,f.room)
		if kind=="pet_toy":item.extra_data = str(live.extra_data)
		if kind in ["dice","water_item"] or Furniture.pressure(item) or owner.rooms.transports.accepts(kind):item.extra_data = "0"
		item.room_id = 0
		if str(item.type)=="s":collect_cells(item,affected)
		removals.append({"former":live,"item":item})
	if removals.size()!=expected.size() or not by_id.has(selected):return await owner.p10.abort("native_command_state_changed")
	var remaining: Array = f.room.payload.furniture.filter(func(item):return not by_id.has(int(item.id))).duplicate(true)
	var geometry = f.room.geometry.clone_layout()
	var water: Array = Water.prepare(remaining,geometry)
	for item in water:collect_cells(item,affected)
	var built := Furniture.rebuild(geometry,remaining)
	if built.has("error"):return await owner.p10.abort(str(built.error))
	if not await store(rid,removals,water):return await owner.p10.abort()
	var result: Dictionary = await transaction.commit(f,definition,stage,key,uid,{"roomId":rid,"itemId":selected,"baseId":base,"removed":true,"count":removals.size()})
	if not result.has("error"):result.staged = {"removals":removals,"furniture":remaining,"geometry":geometry,"surfaces":built.surfaces,"affected":affected,"water":water}
	return result

func room_rights(uid: int,rid: int) -> Dictionary:
	var locked: Dictionary = await database.query("SELECT owner_id,users,guild_id FROM rooms WHERE id=%d FOR UPDATE" % rid)
	if locked.has("error"):return {"error":"database_unavailable"}
	if locked.rows.is_empty():return {"error":"room_not_found"}
	var room: Dictionary = locked.rows[0]
	if int(room.users)>0:return {"error":"room_owned_by_legacy_service"}
	if int(room.owner_id)==uid:return {}
	var roles: Dictionary = await database.query("SELECT p.acc_anyroomowner,EXISTS(SELECT 1 FROM room_rights rr WHERE rr.room_id=%d AND rr.user_id=u.id) AS room_rights FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % [rid,uid])
	if roles.has("error"):return {"error":"database_unavailable"}
	if not roles.rows.is_empty() and (int(roles.rows[0].room_rights)!=0 or str(roles.rows[0].acc_anyroomowner)=="1"):return {}
	if int(room.guild_id)>0 and owner.rooms.groups!=null and owner.rooms.groups.enabled:
		var shared: Dictionary = await owner.rooms.groups.rights(int(room.guild_id),uid)
		if shared.has("error"):return shared
		if shared.get("allowed",false):return {}
	return {"error":"room_rights_required"}

static func collect_cells(item: Dictionary,affected: Array) -> void:
	for cell in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
		if not affected.has(cell):affected.append(cell)

func store(rid: int,removals: Array,water: Array) -> bool:
	var wired = owner.rooms.wired
	for offset in range(0,removals.size(),100):
		var ids: Array[String] = []
		var values: Array[String] = []
		var reset_wired: Array[String] = []
		for change in removals.slice(offset,offset+100):
			var item: Dictionary = change.item
			ids.append(str(item.id))
			values.append("WHEN %d THEN %s" % [int(item.id),Mysql.sql_text(str(item.extra_data))])
			if wired!=null and wired.enabled and wired.codec.definitions.has(str(item.interaction_type)):reset_wired.append(str(item.id))
		var resets := "" if reset_wired.is_empty() else ",wired_data=IF(id IN (%s),'',wired_data)" % ",".join(reset_wired)
		var stored: Dictionary = await database.query("UPDATE items SET room_id=0,extra_data=CASE id %s ELSE extra_data END%s WHERE room_id=%d AND id IN (%s)" % [" ".join(values),resets,rid,",".join(ids)])
		if stored.has("error") or int(stored.get("affected",0))!=ids.size():return false
	for item in water:
		if (await database.query("UPDATE items SET extra_data=%s WHERE room_id=%d AND id=%d" % [Mysql.sql_text(str(item.extra_data)),rid,int(item.id)])).has("error"):return false
	return true

func publish(room: Dictionary,staged: Dictionary) -> void:
	var rooms = owner.rooms
	var runtime = rooms.runtime
	var rid := int(room.id)
	var owners := {}
	if is_same(runtime.rooms.get(rid),room):
		room.payload.furniture = staged.furniture
		room.geometry = staged.geometry
		room.surfaces = staged.surfaces
	for change in staged.removals:
		var item: Dictionary = change.item
		var uid := int(item.user_id)
		if not owners.has(uid):owners[uid] = []
		owners[uid].append(Items.view(item,true))
		if not is_same(runtime.rooms.get(rid),room):continue
		rooms.walk_effects.item_changed(room,change.former,item)
		if rooms.wired!=null and rooms.wired.enabled:rooms.wired.runtime_host.transfer(rid,"rooms.pickup",item)
		runtime.emit_room(rid,"rooms.item",{"itemId":int(item.id),"ownerId":uid,"removed":true})
	if is_same(runtime.rooms.get(rid),room):
		for item in staged.water:runtime.emit_room(rid,"rooms.furniture",{"itemId":int(item.id),"state":str(item.extra_data)})
		runtime.index_pressure(room)
		runtime.refresh_occupancy(room)
		runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true)
		rooms.inventory.refresh_actors(room,staged.affected)
	for uid in owners:
		var items: Array = owners[uid]
		for offset in range(0,items.size(),100):rooms.removal.inventory_returned.emit(int(uid),"inventory.returned",{"userId":int(uid),"items":items.slice(offset,offset+100)})
