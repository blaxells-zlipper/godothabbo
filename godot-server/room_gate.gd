extends RefCounted
## Original rights-gated furniture, with occupied footprint protection and
## authoritative path geometry changed only after SQL confirms the state.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
var authority
func _init(rooms):authority = rooms
static func occupied(room: Dictionary,item: Dictionary) -> bool:
	var cells := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	return room.actors.values().any(func(actor):return cells.has(actor.at))
func abort(room: Dictionary,error: String) -> Dictionary:
	await authority.database.rollback();room.mutating = false;return {"error":error}
func use(uid: int,peer: int,room: Dictionary,row: Dictionary) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",0)) != peer or int(member.get("room",0)) != int(room.id):return await abort(room,"room_session_required")
	var items: Array = room.payload.furniture.duplicate(true);var item := {}
	for value in items:
		if int(value.id) == int(row.id):item = value;break
	if item.is_empty():return await abort(room,"furniture_not_found")
	for field in ["x","y","rot","item_id"]:
		if int(item.get(field,0)) != int(row[field]):return await abort(room,"furniture_changed")
	if occupied(room,item):
		await authority.database.rollback();return {"backend":"godot","itemId":int(item.id),"unchanged":true,"state":str(item.extra_data)}
	var state := str(row.extra_data);state = "0" if state.is_empty() else state
	if not Furniture.java_integer(state):return await abort(room,"invalid_furniture_state")
	item.extra_data = str((int(state)+1)%2)
	var geometry := Geometry.new()
	if not geometry.parse(str(room.payload.heightmap),room.geometry.door,room.geometry.door_direction):return await abort(room,"room_model_missing")
	for setting in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]:geometry.set(setting,room.geometry.get(setting))
	var built := Furniture.rebuild(geometry,items)
	if built.has("error"):return await abort(room,str(built.error))
	room.mutating = true
	var frame: Dictionary = authority.wired_state_frame(uid,int(room.id),int(item.id))
	if (await authority.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(item.extra_data)),int(item.id),int(room.id)])).has("error"):return await abort(room,"database_unavailable")
	if authority.runtime.membership.get(uid,{}) != member or not is_same(authority.runtime.rooms.get(int(room.id)),room):return await abort(room,"room_session_required")
	var committed: Dictionary = await authority.database.commit();room.mutating = false
	if committed.has("error"):
		authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not is_same(authority.runtime.rooms.get(int(room.id)),room):return {"error":"room_connection_closed"}
	room.payload.furniture = items;room.geometry = geometry;room.surfaces = built.surfaces
	authority.runtime.index_pressure(room);authority.runtime.refresh_occupancy(room)
	authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":str(item.extra_data)})
	if authority.wired != null and authority.wired.enabled:authority.wired.runtime_host.submit(frame)
	return {"backend":"godot","itemId":int(item.id),"state":str(item.extra_data)}
