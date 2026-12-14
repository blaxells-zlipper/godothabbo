extends RefCounted
## Serialized room mutation boundary shared by original special furniture.
## Plan against locked SQL, stage geometry, persist, then publish after COMMIT.
const Mysql = preload("res://mysql.gd")
const Inventory = preload("res://room_inventory.gd")
const Furniture = preload("res://room_furniture.gd")
const Receipts = preload("res://native_receipts.gd")
var authority
var database
var receipts
func _init(rooms):authority = rooms;database = rooms.database;receipts = Receipts.new(database)

func public_view(room_id: int,item: Dictionary) -> Dictionary:
	var view := Inventory.view(item)
	var football = authority.get("football")
	if football!=null and football.supported(str(item.interaction_type)):football.decorate(room_id,view)
	return view

static func merge_runtime_flags(value: Dictionary,cached: Dictionary) -> Dictionary:
	for key in cached:
		if str(key).begins_with("_native_") or key in ["object_data","group","graphic_available"]:value[key] = cached[key]
	return preload("res://room_transports.gd").preserve_state(value,cached)

func abort(room: Dictionary,error := "database_unavailable") -> Dictionary:
	await database.rollback();room.mutating = false;return {"error":error}

func apply(room_id: int,uid: int,peer: int,key: String,kind: String,identity: Dictionary,planner: Callable,guard: Callable = Callable()) -> Dictionary:
	var runtime = authority.runtime
	if not runtime.rooms.has(room_id):return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms[room_id]
	var member: Dictionary = runtime.membership.get(uid,{}).duplicate(true)
	if uid > 0 and (int(member.get("room",0)) != room_id or int(member.get("peer",-1)) != peer):return {"error":"room_session_required"}
	if uid > 0 and not Receipts.valid(key):return {"error":"invalid_operation_request"}
	if room.get("mutating",false):return {"error":"furniture_busy"}
	if not await authority.owns(room_id):return {"error":"room_authority_not_migrated"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	if uid > 0:
		var account: Dictionary = await authority.catalog.account(uid,true)
		if account.has("error"):return await abort(room,str(account.error))
		var found: Dictionary = await receipts.lookup(uid,key,kind,identity)
		if found.has("error"):return await abort(room,str(found.error))
		if found.has("receipt"):
			await database.rollback();room.mutating = false;return found.receipt
	var locked: Dictionary = await database.query("SELECT id,users,owner_id,guild_id FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	if locked.has("error"):return await abort(room)
	if locked.rows.size() != 1:return await abort(room,"room_not_found")
	if int(locked.rows[0].users) > 0:return await abort(room,"room_owned_by_legacy_service")
	if guard.is_valid():
		var authorized: Dictionary = await guard.call()
		if authorized.has("error"):return await abort(room,str(authorized.error))
	if uid > 0 and kind == "room.pyramid.toggle":
		var permissions: Dictionary = await database.query("SELECT p.acc_anyroomowner,(SELECT COUNT(*) FROM room_rights WHERE room_id=%d AND user_id=%d) AS rights FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % [room_id,uid,uid])
		if permissions.has("error"):return await abort(room)
		var shared := false
		if int(locked.rows[0].guild_id) > 0 and authority.groups != null and authority.groups.enabled:
			var rights: Dictionary = await authority.groups.rights(int(locked.rows[0].guild_id),uid)
			if rights.has("error"):return await abort(room,str(rights.error))
			shared = bool(rights.allowed)
		if permissions.rows.is_empty() or not (int(locked.rows[0].owner_id) == uid or str(permissions.rows[0].acc_anyroomowner) == "1" or int(permissions.rows[0].rights) > 0 or shared):return await abort(room,"room_rights_required")
	var rows: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id FOR UPDATE OF i" % [Inventory.COLUMNS,room_id])
	if rows.has("error"):return await abort(room)
	if not is_same(runtime.rooms.get(room_id),room) or (uid > 0 and runtime.membership.get(uid,{}) != member):return await abort(room,"room_session_required")
	var cached := {}
	for item in room.payload.get("furniture",[]):cached[int(item.id)] = item
	var items: Array = []
	for item in rows.rows:
		# Match room loading/inventory: reviewed unusable residues remain in SQL
		# without becoming an invisible physics obstacle or blocking every action.
		if not preload("res://furniture_resource_policy.gd").available(item):continue
		items.append(merge_runtime_flags(authority.decorate(item,false),cached.get(int(item.id),{})))
	var plan: Dictionary = planner.call(room,items)
	if plan.has("error"):return await abort(room,str(plan.error))
	var changes: Array = plan.get("changes",[])
	var wired_frame: Dictionary = {}
	if uid > 0 and plan.get("trigger_state",false) and authority.wired != null and authority.wired.enabled:
		wired_frame = authority.wired.runtime_host.capture(room_id,"STATE_CHANGED",room.actors[uid],{"triggerItemId":int(identity.get("itemId",0))})
	var staged: Array = items.duplicate(true)
	for changed in changes:
		var index := -1
		for n in staged.size():
			if int(staged[n].id) == int(changed.id):index = n;break
		if index < 0:return await abort(room,"furniture_not_found")
		staged[index] = changed
	var geometry = room.geometry.clone_layout()
	var built := Furniture.rebuild(geometry,staged)
	if built.has("error"):return await abort(room,str(built.error))
	for item in changes:
		if (await database.query("UPDATE items SET x=%d,y=%d,z=%.6f,rot=%d,extra_data=%s WHERE id=%d AND room_id=%d" % [int(item.x),int(item.y),float(item.z),int(item.rot),Mysql.sql_text(str(item.extra_data)),int(item.id),room_id])).has("error"):return await abort(room)
	var result: Dictionary = plan.get("result",{"backend":"godot","roomId":room_id,"changed":not changes.is_empty()}).duplicate(true)
	if uid > 0:
		var saved: Dictionary = await receipts.save(uid,key,kind,identity,result)
		if saved.has("error"):return await abort(room,str(saved.error))
	if not is_same(runtime.rooms.get(room_id),room) or (uid > 0 and runtime.membership.get(uid,{}) != member):return await abort(room,"room_session_required")
	var committed: Dictionary = await database.commit();room.mutating = false
	if committed.has("error"):
		authority.invalidate(room_id);return {"error":"database_commit_uncertain","request":key}
	if not is_same(runtime.rooms.get(room_id),room):return result
	var presented: Array = []
	for item in staged:presented.append(public_view(room_id,item))
	room.payload.furniture = presented;room.geometry = geometry;room.surfaces = built.surfaces
	if not wired_frame.is_empty():authority.wired.runtime_host.submit(wired_frame)
	for item in changes:
		runtime.emit_room(room_id,"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":false,"item":public_view(room_id,item)})
	if authority.wired != null and authority.wired.enabled:
		for item in changes:authority.wired.runtime_host.transfer(room_id,"rooms.move",item)
	runtime.index_pressure(room);runtime.refresh_occupancy(room)
	var affected: Array = []
	for item in items+changes:
		if changes.any(func(value):return int(value.id) == int(item.id)):
			for at in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
				if not affected.has(at):affected.append(at)
	authority.inventory.refresh_actors(room,affected)
	if plan.has("units"):
		var updates: Array = []
		for entry in plan.units:
			var actor: Dictionary = room.actors.get(int(entry.id),room.inhabitants.get(int(entry.id),{}))
			if actor.is_empty():continue
			var previous: Vector2i = actor.at
			actor.at = entry.at;actor.z = float(entry.z);actor.route.clear();actor.goal = entry.at;actor.moving = false
			updates.append(runtime.movement(actor,previous,true))
		runtime.refresh_occupancy(room)
		if not updates.is_empty():runtime.emit_room(room_id,"rooms.moved",{"units":updates,"stepSeconds":.4,"roller":true})
	if uid > 0 and plan.has("goal") and room.actors.has(uid):
		var actor: Dictionary = room.actors[uid];actor.goal = plan.goal
		var path = geometry.path(actor.at,plan.goal);actor.route = [] if path == null else path
	return result
