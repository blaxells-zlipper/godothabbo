extends RefCounted
## Original BuildHeight, SetRotation and SetState modes are room-session
## state. Placement/movement still passes the ordinary owner/rights checks.
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["BuildHeightCommand","SetRotationCommand","SetStateCommand"]
var commands;var rooms;var database
var definitions: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/building-commands.json")).commands
func _init(owner):commands = owner;rooms = owner.rooms;database = owner.database
func options(uid: int,peer: int,room: int) -> Dictionary:
	if not commands.bank.current(uid,peer,room) or not rooms.runtime.rooms.has(room):return {}
	return rooms.runtime.rooms[room].actors[uid].get("building",{})
func execute(uid: int,peer: int,room: int,kind: String,args: PackedStringArray) -> Dictionary:
	var mode: String = {"BuildHeightCommand":"height","SetRotationCommand":"rotation","SetStateCommand":"state"}[kind]
	var prefix: String = {"BuildHeightCommand":"building.cmd_buildheight","SetRotationCommand":"building.cmd_setrotation","SetStateCommand":"setstate.cmd_setstate"}[kind]
	var value: Variant = null;var suffix := "not_specified";var fallback := "Especifica un valor para este modo de construcción."
	if args.size() == 2:
		if kind == "BuildHeightCommand":
			var selected: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('building.cmd_buildheight.min_height','building.cmd_buildheight.max_height')")
			if selected.has("error"):return {"error":"database_unavailable"}
			var limits := {"building.cmd_buildheight.min_height":-40,"building.cmd_buildheight.max_height":40}
			for row in selected.rows:
				if not Furniture.java_integer(str(row.value)):return {"error":"invalid_build_height_configuration"}
				limits[str(row.key)] = int(row.value)
			if limits.values().any(func(bound):return not is_finite(float(bound))) or int(limits["building.cmd_buildheight.min_height"]) > int(limits["building.cmd_buildheight.max_height"]):return {"error":"invalid_build_height_configuration"}
			if args[1].is_valid_float() and is_finite(float(args[1])) and float(args[1]) >= float(limits["building.cmd_buildheight.min_height"]) and float(args[1]) <= float(limits["building.cmd_buildheight.max_height"]):value = float(args[1])
			suffix = "invalid_height" if value == null else "changed"
		elif kind == "SetRotationCommand":
			# The legacy parser accidentally accepts -1 (also its parse-failure
			# sentinel). Native sprites/geometry require real even rotations.
			if Furniture.java_integer(args[1]) and int(args[1]) in [0,2,4,6]:value = int(args[1])
			suffix = "invalid_state" if value == null else "changed"
		else:
			var state := int(args[1]) if Furniture.java_integer(args[1]) else 0
			if state >= 0 and state <= 100:value = state
			suffix = "invalid_height" if value == null else "changed"
		fallback = "Valor de construcción actualizado: %s." % str(value) if value != null else "Ese valor está fuera del intervalo permitido."
	if not commands.bank.current(uid,peer,room):return {"error":"room_session_required"}
	var actor: Dictionary = rooms.runtime.rooms[room].actors[uid]
	var modes: Dictionary = actor.get("building",{}).duplicate()
	if args.size() != 2 and modes.has(mode):
		modes.erase(mode);suffix = "disabled";fallback = "Modo de construcción desactivado."
	elif value != null:modes[mode] = value
	var message: String = (await commands.bank.text(prefix+"."+suffix,fallback)).replace("%height%",str(value)).replace("%rotation%",str(value)).replace("%state%",str(value))
	if not commands.bank.current(uid,peer,room):return {"error":"room_session_required"}
	actor.building = modes
	commands.bank.whisper(uid,peer,room,message)
	return {"success":true,"handled":true,"building":modes.duplicate(),"message":message}
func prepare(uid: int,peer: int,room: int,item: Dictionary) -> Dictionary:
	var modes := options(uid,peer,room)
	if str(item.interaction_type) in ["default","multiheight"] and modes.has("state") and int(modes.state) <= int(item.interaction_modes_count)-1:item.extra_data = str(int(modes.state))
	return modes
