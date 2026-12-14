extends RefCounted
## The editor changes the custom room model and keeps current furnishings and occupants in place.
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const Catalog = preload("res://room_catalog.gd")
const Inventory = preload("res://room_inventory.gd")
const LIMIT := 64
const CELLS := "0123456789abcdefghijklmnopqrstuvwxyz"

var authority
var database

func _init(rooms) -> void:
	authority = rooms
	database = rooms.database

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var id := int(member.room)
	if not Catalog.integer(params.get("roomId")) or int(params.roomId) != id:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(id,{})
	if room.is_empty() or int(room.payload.ownerId) != uid:return {"error":"room_owner_required"}
	if method == "rooms.floor.read":
		var metadata: Dictionary = await authority.catalog.room(id)
		if metadata.has("error"):return metadata
		if int(metadata.owner_id) != uid:return {"error":"room_owner_required"}
		return await read_model(metadata)
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	room.mutating = true
	var outcome := await save(room,uid,peer,params)
	room.mutating = false
	if outcome.get("error") == "database_commit_uncertain":authority.invalidate(id)
	return outcome

func read_model(metadata: Dictionary, lock := false) -> Dictionary:
	var custom := str(metadata.override_model) == "1"
	var table := "room_models_custom" if custom else "room_models"
	var clause := "id=%d" % int(metadata.id) if custom else "name="+Mysql.sql_text(str(metadata.model))
	var result: Dictionary = await database.query("SELECT door_x,door_y,door_dir,heightmap FROM %s WHERE %s LIMIT 1%s" % [table,clause," FOR UPDATE" if lock else ""])
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.is_empty():return {"error":"room_model_missing"}
	var stored: Dictionary = result.rows[0]
	var map := str(stored.heightmap).replace("\n","").rstrip("\r").replace(" ","0").to_lower()
	var door := [int(stored.door_x),int(stored.door_y)]
	var direction := int(stored.door_dir)
	if not valid_map(map,door,direction):return {"error":"floor_plan_unsupported"}
	return {"roomId":int(metadata.id),"heightmap":map,"door":door,"direction":direction,"version":JSON.stringify([map,door,direction]).sha256_text()}

static func valid_map(map: String, door: Variant, direction: Variant) -> bool:
	if map.length() > LIMIT*(LIMIT+1) or not Catalog.integer(direction) or int(direction) not in range(8):return false
	if not door is Array or door.size() != 2 or not door.all(Catalog.integer):return false
	var rows := map.split("\r")
	var width := rows[0].length()
	if rows.size() > LIMIT or width < 1 or width > LIMIT:return false
	for row in rows:
		if row.length() != width:return false
		for cell in row:
			if not CELLS.contains(cell):return false
	var at := Vector2i(int(door[0]),int(door[1]))
	return Rect2i(0,0,width,rows.size()).has_point(at) and rows[at.y][at.x] != "x"

func save(room: Dictionary, uid: int, peer: int, params: Dictionary) -> Dictionary:
	var map: Variant = params.get("heightmap")
	var door: Variant = params.get("door")
	var direction: Variant = params.get("direction")
	if not map is String or not valid_map(map,door,direction) or not params.get("version") is String:return {"error":"invalid_floor_plan"}
	var tables: Dictionary = await database.query("SELECT COUNT(*) AS total FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND ENGINE='InnoDB' AND TABLE_NAME IN ('rooms','room_models_custom')")
	if tables.has("error") or int(tables.rows[0].total) != 2:return {"error":"floor_storage_unavailable"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var id := int(room.id)
	var metadata: Dictionary = await authority.catalog.room(id,true)
	if metadata.has("error"):return await authority.catalog.abort(str(metadata.error))
	if int(metadata.owner_id) != uid:return await authority.catalog.abort("room_owner_required")
	if int(metadata.users) != 0:return await authority.catalog.abort("room_owned_by_legacy_service")
	var current := await read_model(metadata,true)
	if current.has("error"):return await authority.catalog.abort(str(current.error))
	if current.version != params.version:return await authority.catalog.abort("floor_plan_changed")
	var entrance := Vector2i(int(door[0]),int(door[1]))
	var geometry := Geometry.new()
	if not geometry.parse(map,entrance,int(direction)):return await authority.catalog.abort("invalid_floor_plan")
	for property in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]:
		geometry.set(property,room.geometry.get(property))
	var problem := await validate_items(room,geometry)
	if not problem.is_empty():return await authority.catalog.abort(problem)
	for actor in room.actors.values()+room.inhabitants.values():
		if not same_tile(room.geometry,geometry,actor.at):return await authority.catalog.abort("floor_occupied")
	var rebuilt := Furniture.rebuild(geometry,room.payload.furniture)
	if rebuilt.has("error"):return await authority.catalog.abort(str(rebuilt.error))
	if (entrance != room.geometry.door or int(direction) != room.geometry.door_direction):
		var front: Vector2i = entrance+Geometry.DIRECTIONS[int(direction)]
		if rebuilt.surfaces.has(entrance) or not geometry.tiles.has(front) or int(geometry.tiles[front].state) != Geometry.State.OPEN or geometry.tiles[entrance].z != geometry.tiles[front].z:
			return await authority.catalog.abort("invalid_floor_entrance")
	var saved: Dictionary = await database.query("INSERT INTO room_models_custom(id,name,door_x,door_y,door_dir,heightmap) VALUES(%d,'custom_%d',%d,%d,%d,%s) ON DUPLICATE KEY UPDATE door_x=VALUES(door_x),door_y=VALUES(door_y),door_dir=VALUES(door_dir),heightmap=VALUES(heightmap)" % [id,id,entrance.x,entrance.y,int(direction),Mysql.sql_text(map)])
	if saved.has("error"):return await authority.catalog.abort()
	if (await database.query("UPDATE rooms SET override_model='1' WHERE id=%d" % id)).has("error"):return await authority.catalog.abort()
	if authority.peer_alive.is_valid() and not authority.peer_alive.call(peer,uid):return await authority.catalog.abort("room_connection_closed")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	room.geometry = geometry
	room.surfaces = rebuilt.surfaces
	room.payload.heightmap = map
	room.payload.door = [entrance.x,entrance.y]
	room.occupied.clear()
	for actor in room.actors.values()+room.inhabitants.values():
		actor.route.clear()
		actor.goal = actor.at
	authority.runtime.refresh_occupancy(room)
	authority.runtime.emit_room(id,"rooms.floor",{"heightmap":map,"door":room.payload.door})
	return {"saved":true,"roomId":id,"heightmap":map,"door":[entrance.x,entrance.y],"direction":int(direction),"version":JSON.stringify([map,[entrance.x,entrance.y],int(direction)]).sha256_text()}

func validate_items(room: Dictionary, geometry) -> String:
	# Include hidden and unavailable furniture, not just the objects the viewer can draw.
	var result: Dictionary = await database.query("SELECT i.x,i.y,i.rot,i.wall_pos,b.width,b.length,b.type FROM items i LEFT JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d FOR UPDATE" % int(room.id))
	if result.has("error"):return "database_unavailable"
	for item in result.rows:
		if str(item.type) == "s":
			var area := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
			if area.is_empty():return "floor_furniture_conflict"
			for at in area:
				if not same_tile(room.geometry,geometry,at):return "floor_furniture_conflict"
		elif str(item.type) == "i" and Inventory.valid_wall(item.wall_pos):
			var corner: PackedStringArray = str(item.wall_pos).get_slice(" ",0).trim_prefix(":w=").split(",")
			var at := Vector2i(int(corner[0]),int(corner[1]))
			for offset in [Vector2i.ZERO,Vector2i.LEFT,Vector2i.UP]:
				if not same_tile(room.geometry,geometry,at+offset):return "floor_furniture_conflict"
		else:return "floor_furniture_conflict"
	return ""

static func same_tile(previous, next, at: Vector2i) -> bool:
	var before: Dictionary = previous.tiles.get(at,{})
	var after: Dictionary = next.tiles.get(at,{})
	var before_floor := not before.is_empty() and int(before.state) != Geometry.State.INVALID
	var after_floor := not after.is_empty() and int(after.state) != Geometry.State.INVALID
	return before_floor == after_floor and (not before_floor or int(before.z) == int(after.z))
