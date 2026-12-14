extends RefCounted
## Trusted P06 movement authority. Saved box selections and leased runtime jobs
## supply all inputs. SQL, geometry and animation are committed as one boundary.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Inventory = preload("res://room_inventory.gd")
const Policy = preload("res://furniture_resource_policy.gd")
const Mutation = preload("res://p05_room_mutation.gd")
const Rules = preload("res://wired_movement_rules.gd")
const Codec = preload("res://wired_movement_codec.gd")
const KINDS := Codec.KINDS
const COLLISION_ONLY := ["wf_act_dont_chase","wf_act_dont_chase_top"]
const COOLDOWN_495 := ["wf_act_chase","wf_act_flee","wf_act_move_to_dir","wf_act_move_furni_to","wf_act_dont_chase","wf_act_dont_chase_top"]
const NORMAL_MOVE := ["wf_act_move_rotate","wf_act_chase","wf_act_flee","wf_act_move_to_dir"]
var host
var memory := {}
var pending: Array = []
var schema_ready := false
var rotations_column := false
func _init(runtime):host = runtime
static func cooldown(kind: String) -> int:return 495 if kind in COOLDOWN_495 else 50
static func requires_user(kind: String) -> bool:return kind=="wf_act_tp_furni_to_habbo"
static func key(room_id: int,item_id: int) -> String:return "%d:%d" % [room_id,item_id]
func cycle(room_id: int):
	for id in memory:
		if str(id).begins_with(str(room_id)+":"):memory[id].cooldowns = []
func configure(room_id: int,item_id: int,_configuration: Dictionary = {}):
	var id := key(room_id,item_id)
	if memory.has(id):memory[id].indexOffsets = {}
func remove(room_id: int,item_id: int):memory.erase(key(room_id,item_id))
func unload(room_id: int):
	for id in memory.keys():
		if str(id).begins_with(str(room_id)+":"):memory.erase(id)
	pending = pending.filter(func(task):return int(task.roomId)!=room_id)
func needs_work(now: int) -> bool:return pending.any(func(task):return now>=int(task.due))
func poll(now: int):
	for task in pending.duplicate():
		if now<int(task.due):continue
		pending.erase(task)
		var state: Dictionary = host.states.get(int(task.roomId),{})
		if state.is_empty() or int(state.generation)!=int(task.generation) or not is_same(host.rooms.runtime.rooms.get(int(task.roomId)),task.room):continue
		var room: Dictionary = task.room;var actor: Dictionary = room.actors.get(int(task.actor.id),room.inhabitants.get(int(task.actor.id),{}))
		if actor.is_empty() or not is_same(actor,task.actor):continue
		host.submit(host.capture(int(task.roomId),"COLLISION",actor,{"triggerItemId":int(task.itemId)}))
func prepare_schema() -> Dictionary:
	if schema_ready:return {}
	# Item.load in the installed core catches a missing optional rotations
	# column and retains four directions. Do not introduce a mandatory column.
	var result: Dictionary = await host.database.query("SELECT COLUMN_NAME AS name FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='items_base' AND COLUMN_NAME='rotations'")
	if result.has("error"):return {"error":"database_unavailable"}
	rotations_column = not result.rows.is_empty();schema_ready = true;return {}
func random_index(count: int) -> int:return host.stacks.random.randi_range(0,maxi(0,count-1))
func actor(job: Dictionary) -> Dictionary:return host.states[int(job.roomId)].units.get(int(job.actorId),{}).get("actor",{})
func state_for(job: Dictionary) -> Dictionary:return memory.get(key(int(job.roomId),int(job.itemId)),{}).duplicate(true)
func accept(job: Dictionary,frame: Dictionary,plan: Dictionary,now: int):
	memory[key(int(job.roomId),int(job.itemId))] = plan.memory
	var node: Dictionary = host.stacks.rooms.get(int(job.roomId),{}).get("nodes",{}).get(int(job.itemId),{})
	if not node.is_empty():node.configuration = plan.configuration.duplicate(true)
	var room: Dictionary = host.states[int(job.roomId)].room
	for notice in plan.collisions:
		var unit: Dictionary = room.actors.get(int(notice.actorId),room.inhabitants.get(int(notice.actorId),{}))
		if unit.is_empty():continue
		if int(notice.delay)<=0:host.submit(host.capture(int(room.id),"COLLISION",unit,{"triggerItemId":int(notice.itemId)}))
		else:pending.append({"roomId":int(room.id),"room":room,"generation":int(frame.generation),"actor":unit,"itemId":int(notice.itemId),"due":now+int(notice.delay)})
func abort(error := "database_unavailable") -> Dictionary:
	await host.database.rollback();return {"executed":false,"error":error}
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if str(job.interaction) not in KINDS:return {"executed":false,"error":"wired_movement_kind_unknown"}
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room
	if room.get("mutating",false):return {"executed":false,"error":"furniture_busy"}
	if str(job.interaction) in COLLISION_ONLY:
		var plan := Rules.plan(str(job.interaction),job.configuration,room,room.payload.furniture,actor(job),state_for(job),random_index,frame.context)
		if plan.has("error"):return {"executed":false,"error":plan.error}
		if pending.size()+plan.collisions.size()>4096:return {"executed":false,"error":"wired_event_capacity"}
		if not host.valid(frame):return {"executed":false,"retired":true}
		accept(job,frame,plan,now);return {"executed":bool(plan.executed),"changed":0}
	var ready: Dictionary = await prepare_schema()
	if ready.has("error"):return {"executed":false,"error":ready.error}
	if not host.valid(frame):return {"executed":false,"retired":true}
	room.mutating = true
	var result: Dictionary = await transact(job,frame,room,now)
	room.mutating = false
	if str(result.get("error","")) in ["database_commit_uncertain","wired_furniture_changed"]:host.rooms.invalidate(int(job.roomId))
	return result
func locked_items(room: Dictionary) -> Dictionary:
	var rotation := "b.rotations" if rotations_column else "4"
	var found: Dictionary = await host.database.query("SELECT %s,%s AS native_rotations FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [Inventory.COLUMNS,rotation,int(room.id)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>5000:return {"error":"room_streaming_pending"}
	var items: Array = []
	for row in found.rows:
		if not Policy.available(row):continue
		var cached: Dictionary = host.rooms.cached_item(room,int(row.id))
		if cached.is_empty():return {"error":"wired_furniture_changed"}
		for field in ["item_id","user_id","x","y","rot"]:
			if int(row[field])!=int(cached.get(field,0)):return {"error":"wired_furniture_changed"}
		if not is_equal_approx(float(row.z),float(cached.z)) or str(row.interaction_type)!=str(cached.interaction_type):return {"error":"wired_furniture_changed"}
		var value: Dictionary = Mutation.merge_runtime_flags(host.rooms.decorate(row,false),cached)
		if str(value.interaction_type).begins_with("wf_"):value.extra_data = str(cached.extra_data)
		if str(value.interaction_type)=="monsterplant_seed":value = host.rooms.inventory.initialized_seed(value,room)
		if str(value.interaction_type)=="pet_toy":
			var live: Dictionary = room.get("pet_item_instances",{}).get(int(value.id),{})
			if not live.is_empty():value.extra_data = str(live.extra_data)
		items.append(value)
	return {"items":items}
func transact(job: Dictionary,frame: Dictionary,room: Dictionary,now: int) -> Dictionary:
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var ownership: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if ownership.has("error"):return await abort()
	if ownership.rows.size()!=1 or int(ownership.rows[0].users)>0:return await abort("room_owned_by_legacy_service")
	var options: Dictionary = await host.database.query("SELECT value FROM emulator_settings WHERE `key`='wired.place.under'")
	if options.has("error"):return await abort()
	var under: bool = not options.rows.is_empty() and str(options.rows[0].value) in ["1","true"]
	var locked: Dictionary = await locked_items(room)
	if locked.has("error"):return await abort(str(locked.error))
	if not host.valid(frame):return await abort("room_session_required")
	var plan := Rules.plan(str(job.interaction),job.configuration,room,locked.items,actor(job),state_for(job),random_index,frame.context,under)
	if plan.has("error"):return await abort(str(plan.error))
	if pending.size()+plan.collisions.size()>4096:return await abort("wired_event_capacity")
	if plan.changes.is_empty():
		await host.database.rollback()
		if not host.valid(frame):return {"executed":false,"retired":true}
		accept(job,frame,plan,now);return {"executed":bool(plan.executed),"changed":0}
	var changes := {}
	for change in plan.changes:
		var item: Dictionary = change.item;changes[int(item.id)] = change
		if host.rooms.transports.accepts(str(item.interaction_type)) or str(item.interaction_type)=="roller" or Furniture.pressure(item):item.extra_data = "0"
		if str(item.interaction_type)=="pet_toy":
			var old_cells := Furniture.cells(change.former,Rules.at(change.former),int(change.former.rot));var new_cells := Furniture.cells(item,Rules.at(item),int(item.rot))
			if room.inhabitants.values().any(func(unit):return unit.get("pet_transfer_managed",false) and old_cells.has(unit.at) and not new_cells.has(unit.at)):item.extra_data = "0"
	var built := Rules.build(room,plan.items)
	if built.has("error"):return await abort(str(built.error))
	for item in preload("res://room_water.gd").prepare(plan.items,built.geometry):
		if not changes.has(int(item.id)):changes[int(item.id)] = {"former":host.rooms.cached_item(room,int(item.id)).duplicate(true),"item":item,"slide":false,"stateOnly":true}
	built = Rules.build(room,plan.items)
	if built.has("error"):return await abort(str(built.error))
	for change in changes.values():
		var item: Dictionary = change.item
		var saved: Dictionary = await host.database.query("UPDATE items SET x=%d,y=%d,z=%.6f,rot=%d,extra_data=%s WHERE id=%d AND room_id=%d" % [int(item.x),int(item.y),float(item.z),int(item.rot),Mysql.sql_text(str(item.extra_data)),int(item.id),int(room.id)])
		if saved.has("error"):return await abort()
	if not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):return {"executed":false,"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"executed":false,"error":"wired_furniture_changed"}
	project(room,job,plan,built,changes.values(),under)
	accept(job,frame,plan,now)
	return {"executed":bool(plan.executed),"changed":changes.size()}
func project(room: Dictionary,job: Dictionary,plan: Dictionary,built: Dictionary,changes: Array,under: bool):
	var projection := Mutation.new(host.rooms);var presented: Array = []
	for item in plan.items:presented.append(projection.public_view(int(room.id),item))
	room.payload.furniture = presented;room.geometry = built.geometry;room.surfaces = built.surfaces
	var affected: Array = []
	for change in changes:
		var item: Dictionary = change.item
		for value in [change.former,item]:
			for cell in Furniture.cells(value,Rules.at(value),int(value.rot)):
				if not affected.has(cell):affected.append(cell)
		if change.get("stateOnly",false):continue
		host.rooms.walk_effects.item_changed(room,change.former,item);host.transfer(int(room.id),"rooms.move",item)
		for uid in host.rooms.transports.jobs.keys():
			var transport: Dictionary = host.rooms.transports.jobs[uid]
			if int(transport.room)==int(room.id) and int(transport.item)==int(item.id):host.rooms.transports.cancel(int(uid))
	# Football onMove may reset its transient score/job. Reapply public values
	# after callbacks without ever putting raw gift contents into the payload.
	presented.clear()
	for item in plan.items:presented.append(projection.public_view(int(room.id),item))
	room.payload.furniture = presented
	host.rooms.runtime.index_pressure(room);host.rooms.runtime.refresh_occupancy(room)
	for change in changes:
		var item: Dictionary = change.item;var view := projection.public_view(int(room.id),item)
		if change.get("stateOnly",false):host.rooms.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":str(item.extra_data)})
		elif bool(change.slide):
			host.rooms.runtime.emit_room(int(room.id),"rooms.furniture_roll",{"itemId":int(item.id),"item":view,"from":[int(change.former.x),int(change.former.y),float(change.former.z)],"milliseconds":500})
		else:host.rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":false,"item":view})
	host.rooms.runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true);host.rooms.inventory.refresh_actors(room,affected)
	if under and str(job.interaction) in NORMAL_MOVE:
		for change in changes:
			if change.get("stateOnly",false):continue
			var cells := Furniture.cells(change.item,Rules.at(change.item),int(change.item.rot))
			for unit in room.actors.values():
				if cells.has(unit.at):host.rooms.runtime.furniture_crossing.emit(room,unit,int(change.item.id),true)
