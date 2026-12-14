extends RefCounted
## Original MatchFurni restores state before attempting movement. Failed fits
## leave that independent state change intact; SQL failure rolls back the job.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
const Reset = preload("res://wired_reset_policy.gd")
const Inventory = preload("res://room_inventory.gd")
const KINDS := ["wf_act_match_to_sshot","wf_act_plus_match_furni_state","wf_act_match_to_sshot_height"]
var host
func _init(runtime):host = runtime
func abort(error := "database_unavailable") -> Dictionary:
	await host.database.rollback();return {"executed":false,"error":error}
static func short_value(value: int) -> int:return wrapi(value,-32768,32768)
static func geometry_for(room: Dictionary,items: Array) -> Dictionary:
	var geometry := Geometry.new()
	if not geometry.parse(str(room.payload.heightmap),room.geometry.door,room.geometry.door_direction):return {"error":"room_model_missing"}
	for key in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]:geometry.set(key,room.geometry.get(key))
	var result := Furniture.rebuild(geometry,items)
	if result.has("error"):return result
	for actor in room.actors.values()+room.inhabitants.values():
		if geometry.tiles.has(actor.at):geometry.tiles[actor.at].units += 1
	result.geometry = geometry;return result
static func fits(geometry,items: Array,item: Dictionary,at: Vector2i,rotation: int,units: bool,under: bool) -> bool:
	var cells := Furniture.cells(item,at,rotation)
	if cells.is_empty():return false
	for cell in cells:
		var tile: Dictionary = geometry.tiles.get(cell,{})
		if tile.is_empty() or int(tile.state) == Geometry.State.INVALID:return false
		if units and int(tile.units)>0 and not (under and (str(item.allow_walk) == "1" or str(item.allow_sit) == "1" or str(item.allow_lay) == "1")):return false
		var top := Furniture.top(items,cell,int(item.id))
		if not top.is_empty() and str(top.allow_stack) != "1" and not bool(tile.allow_stack):return false
	return true
func execute(job: Dictionary,frame: Dictionary) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room
	if room.get("mutating",false):return {"executed":false,"error":"furniture_busy"}
	room.mutating = true
	var result: Dictionary = await restore(job,frame,room)
	room.mutating = false
	if str(result.get("error","")) in ["database_commit_uncertain","wired_furniture_changed"]:host.rooms.invalidate(int(room.id))
	return result
func restore(job: Dictionary,frame: Dictionary,room: Dictionary) -> Dictionary:
	var configuration: Dictionary = job.configuration;var ids: Array[String] = []
	for setting in configuration.get("settings",[]):
		if not ids.has(str(int(setting.item_id))):ids.append(str(int(setting.item_id)))
	if ids.is_empty():return {"executed":true,"changed":0}
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var ownership: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if ownership.has("error"):return await abort()
	if ownership.rows.is_empty() or int(ownership.rows[0].users)>0:return await abort("room_owned_by_legacy_service")
	var options: Dictionary = await host.database.query("SELECT value FROM emulator_settings WHERE `key`='wired.place.under'")
	var rows: Dictionary = await host.database.query("SELECT i.id,i.item_id,i.user_id,i.x,i.y,i.z,i.rot,i.extra_data,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND i.id IN (%s) ORDER BY i.id FOR UPDATE OF i" % [int(room.id),",".join(ids)])
	if options.has("error") or rows.has("error"):return await abort()
	var under: bool = not options.rows.is_empty() and str(options.rows[0].value) == "1"
	var items: Array = room.payload.furniture.duplicate(true);var index := {};var persisted := {}
	for item in items:item.room_id = int(room.id);index[int(item.id)] = item
	for row in rows.rows:
		var item: Dictionary = index.get(int(row.id),{})
		if item.is_empty():return await abort("wired_furniture_changed")
		for field in ["item_id","user_id","x","y","rot"]:
			if int(item.get(field,0)) != int(row[field]):return await abort("wired_furniture_changed")
		if not is_equal_approx(float(item.z),float(row.z)) or str(item.interaction_type) != str(row.interaction_type):return await abort("wired_furniture_changed")
		persisted[int(row.id)] = row
	var built := geometry_for(room,items)
	if built.has("error"):return await abort(str(built.error))
	var changes := {};var affected: Array[Vector2i] = [];var remaining: Array = []
	for setting in configuration.get("settings",[]):
		var id := int(setting.item_id)
		if not persisted.has(id):continue
		remaining.append(setting)
		var item: Dictionary = index[id];var former: Dictionary = item.duplicate(true);var restored := false;var moved := false;var slide := false
		if bool(configuration.state) and Reset.allowed(str(item.interaction_type)) and str(setting.state) != " " and str(item.extra_data) != str(setting.state):
			item.extra_data = str(setting.state);restored = true
			built = geometry_for(room,items)
			if built.has("error"):return await abort(str(built.error))
		var original_at := Vector2i(int(item.x),int(item.y));var original_rotation := int(item.rot)
		var destination := Vector2i(short_value(int(setting.x)),short_value(int(setting.y))) if bool(configuration.position) else original_at
		var rotation := int(setting.rotation) if bool(configuration.direction) else original_rotation
		var height: Variant = setting.get("z") if bool(configuration.position) and str(job.interaction)!="wf_act_match_to_sshot" else null
		if (bool(configuration.position) or bool(configuration.direction)) and rotation>=0 and rotation<=7 and (destination != original_at or rotation != original_rotation or height!=null and not is_equal_approx(float(item.z),float(height))) and fits(built.geometry,items,item,destination,rotation,bool(configuration.position),under):
			var offset: Variant = float(height)-float(built.geometry.tiles[destination].z) if height!=null else null
			var planned := Furniture.placement(built.geometry,items,item,destination,rotation,under,true,40.0,offset)
			if not planned.has("error"):
				for field in ["x","y","z","rot"]:item[field] = planned[field]
				var rebuilt := geometry_for(room,items)
				if rebuilt.has("error"):return await abort(str(rebuilt.error))
				built = rebuilt;moved = true;slide = bool(configuration.position) and (not bool(configuration.direction) or original_rotation == rotation)
		if not restored and not moved:continue
		changes[id] = {"former":former,"item":item,"state":restored,"moved":moved,"slide":slide}
		for candidate in [former,item]:
			for cell in Furniture.cells(candidate,Vector2i(int(candidate.x),int(candidate.y)),int(candidate.rot)):
				if not affected.has(cell):affected.append(cell)
	var water_changes: Array = preload("res://room_water.gd").prepare(items,built.geometry)
	for item in water_changes:
		var id := int(item.id)
		if not changes.has(id):changes[id] = {"former":host.rooms.cached_item(room,id).duplicate(true),"item":item,"state":true,"moved":false,"slide":false}
		for cell in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
			if not affected.has(cell):affected.append(cell)
	built = geometry_for(room,items)
	if built.has("error"):return await abort(str(built.error))
	for change in changes.values():
		var item: Dictionary = change.item
		var saved: Dictionary = await host.database.query("UPDATE items SET x=%d,y=%d,z=%.6f,rot=%d,extra_data=%s WHERE id=%d AND room_id=%d" % [int(item.x),int(item.y),float(item.z),int(item.rot),Mysql.sql_text(str(item.extra_data)),int(item.id),int(room.id)])
		if saved.has("error"):return await abort()
	if not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):return {"executed":false,"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"executed":false,"error":"wired_furniture_changed"}
	room.payload.furniture = items;room.geometry = built.geometry;room.surfaces = built.surfaces
	host.rooms.runtime.index_pressure(room);host.rooms.runtime.refresh_occupancy(room)
	var node: Dictionary = host.stacks.rooms[int(room.id)].nodes.get(int(job.itemId),{})
	if not node.is_empty():node.configuration.settings = remaining
	for change in changes.values():
		var item: Dictionary = change.item;var id := int(item.id)
		if change.moved:
			host.rooms.walk_effects.item_changed(room,change.former,item);host.transfer(int(room.id),"rooms.move",item)
		if change.slide:
			var former: Dictionary = change.former
			host.rooms.runtime.emit_room(int(room.id),"rooms.furniture_roll",{"itemId":id,"item":Inventory.view(item),"from":[int(former.x),int(former.y),float(former.z)],"milliseconds":500})
		elif change.moved:host.rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":id,"ownerId":int(item.user_id),"removed":false,"item":Inventory.view(item)})
		else:host.rooms.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":id,"state":str(item.extra_data)})
	host.rooms.inventory.refresh_actors(room,affected)
	return {"executed":true,"changed":changes.size()}
