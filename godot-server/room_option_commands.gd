extends RefCounted
## Original CloseRoom/OpenRoom/Walls commands. Effective command permissions
## include permission-two room rights; these do not grant ownership of a room.
const KINDS := ["CloseRoomCommand","OpenRoomCommand","WallsCommand","SetMaxCommand"]
var commands;var database;var rooms;var moderation
var definitions: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/room-option-commands.json")).commands
func _init(owner):commands = owner;database = owner.database;rooms = owner.rooms;moderation = owner.moderation
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func execute(uid: int,peer: int,room_id: int,kind: String,args := PackedStringArray()) -> Dictionary:
	var cached: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if cached.is_empty() or cached.get("mutating",false):return {"error":"room_mutation_busy"}
	var capacity := 0
	if kind == "SetMaxCommand":
		if args.size()>=2:
			if not preload("res://room_furniture.gd").java_integer(args[1]):return {"success":false,"handled":false}
			capacity = int(args[1])
		if capacity<1 or capacity>=9999:
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.error.cmd_setmax.forgot_number" if args.size()<2 else "commands.error.cmd_setmax.invalid_number","Indica un aforo entre 1 y 9998."),1)
			return {"success":true,"unchanged":true}
	var text_key: String = {"CloseRoomCommand":"closeroom.cmd_closeroom.success","OpenRoomCommand":"closeroom.cmd_openroom.success","WallsCommand":"walls.cmd_walls.success","SetMaxCommand":"commands.success.cmd_setmax"}[kind]
	var message: String = await commands.bank.text(text_key,"Configuración de sala actualizada.")
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	var found: Dictionary = await database.query("SELECT owner_id,users,state,name,users_max,allow_hidewall,thickness_wall,thickness_floor FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	if found.has("error"):return await abort()
	if found.rows.is_empty():return await abort("room_not_found")
	var original: Dictionary = found.rows[0]
	if int(original.users) > 0:return await abort("room_owned_by_legacy_service")
	var definition: Dictionary = commands.definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await commands.permission(uid,room_id,definition)
	if allowed.has("error"):return await abort(str(allowed.error))
	if not allowed.get("allowed",false):return await abort("command_permission_denied")
	var wall: bool = str(original.allow_hidewall) != "1" if kind == "WallsCommand" else str(original.allow_hidewall) == "1"
	var state := "locked" if kind == "CloseRoomCommand" else "open" if kind == "OpenRoomCommand" else str(original.state)
	var statement := "allow_hidewall='%d'" % (1 if wall else 0) if kind == "WallsCommand" else "state="+preload("res://mysql.gd").sql_text(state)
	if kind == "SetMaxCommand":statement = "users_max=%d" % capacity
	if (await database.query("UPDATE rooms SET %s WHERE id=%d" % [statement,room_id])).has("error"):return await abort()
	if not await moderation.audit(uid,0,0,"command."+kind,str(room_id)):return await abort()
	if not commands.bank.current(uid,peer,room_id) or not is_same(rooms.runtime.rooms.get(room_id),cached):return await abort("room_session_required")
	if (await database.commit()).has("error"):
		rooms.invalidate(room_id);return {"error":"database_commit_uncertain"}
	if not commands.bank.current(uid,peer,room_id) or not is_same(rooms.runtime.rooms.get(room_id),cached):return {"error":"room_connection_closed"}
	var options := {"id":room_id,"name":str(original.name),"door":preload("res://room_catalog.gd").STATES.find(state),"hide_walls":wall,"wall_thickness":int(original.thickness_wall),"floor_thickness":int(original.thickness_floor)}
	options.capacity = capacity if kind == "SetMaxCommand" else int(original.users_max)
	cached.payload.hideWalls = wall
	rooms.runtime.emit_room(room_id,"rooms.settings",{"options":options})
	commands.bank.whisper(uid,peer,room_id,message.replace("%value%",str(capacity)),1 if kind == "SetMaxCommand" else 0)
	return {"success":true,"handled":true,"options":options}
