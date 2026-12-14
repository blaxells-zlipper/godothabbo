extends RefCounted
## Original core registry plus the actual dynamic SQL bubbles. Player-supplied
## style IDs never bypass original banned IDs or per-bubble permissions.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_furniture.gd")
var rooms;var database;var definitions := {};var configured := false;var permission_keys: Array[String] = []
var selected := {}
var plugin_definitions: Array = JSON.parse_string(FileAccess.get_file_as_string("res://data/custom-chat-commands.json")).commands
func _init(authority):rooms = authority;database = rooms.database
func configure() -> Dictionary:
	if configured:return {}
	var result: Dictionary = await database.query("SELECT type,name,permission,overridable,triggers_talking_furniture FROM chat_bubbles ORDER BY type")
	if result.has("error"):return {"error":"database_unavailable"}
	var reference: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/chat-bubble-core.json"));var staged := {}
	for row in reference.core:staged[int(row.type)] = row.duplicate(true)
	for row in result.rows:
		var entry: Dictionary = row.duplicate(true)
		entry.type = int(row.type);entry.overridable = str(row.overridable) == "1";entry.triggers_talking_furniture = str(row.triggers_talking_furniture) == "1"
		staged[int(row.type)] = entry
	var schema: Dictionary = await database.query("SELECT COLUMN_NAME AS name FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='permissions'")
	if schema.has("error"):return {"error":"database_unavailable"}
	var valid := {};var expression := RegEx.new();expression.compile("^acc_[a-z0-9_]+$")
	for row in schema.rows:valid[str(row.name)] = true
	var names: Array[String] = ["acc_anychatcolor"]
	for entry in staged.values():
		var permission := str(entry.get("permission",""))
		if expression.search(permission) != null and valid.has(permission) and not names.has(permission):names.append(permission)
	permission_keys = names;definitions = staged;configured = true;return {}
func get_style(id: int) -> Dictionary:return definitions.get(id,definitions.get(0,{}))
func access(uid: int) -> Dictionary:
	var loaded := await configure()
	if loaded.has("error"):return loaded
	var users: Dictionary = await database.query("SELECT s.id AS settings_id,s.chat_color,%s FROM users u JOIN users_settings s ON s.user_id=u.id LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d ORDER BY s.id LIMIT 2" % [",".join(permission_keys.map(func(key):return "p.`"+str(key)+"`")),uid])
	var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='commands.cmd_chatcolor.banned_numbers'")
	if users.has("error") or settings.has("error"):return {"error":"database_unavailable"}
	if users.rows.size() != 1:return {"error":"account_settings_unavailable"}
	var banned := {};var raw := "" if settings.rows.is_empty() else str(settings.rows[0].value)
	for token in raw.split(";",false):
		if Rules.java_integer(token):banned[int(token)] = true
	var rights := {"user":users.rows[0],"banned":banned}
	selected[uid] = allowed_style(int(users.rows[0].chat_color),rights)
	return rights
func allowed_style(id: int,rights: Dictionary) -> int:
	var entry := get_style(id);id = int(entry.get("type",0))
	if str(rights.user.get("acc_anychatcolor","0")) != "1" and rights.banned.has(id):return 0
	var permission := str(entry.get("permission",""))
	if not permission.is_empty() and str(rights.user.get(permission,"0")) != "1":return 0
	return id
func selection(uid: int,requested: Variant = null) -> Dictionary:
	if requested != null and (not requested is int and not requested is float or not is_finite(float(requested)) or float(requested) != floorf(float(requested)) or float(requested)<-2147483648 or float(requested)>2147483647):return {"error":"invalid_chat_bubble"}
	var rights := await access(uid)
	if rights.has("error"):return rights
	return {"bubble":allowed_style(int(rights.user.chat_color) if requested == null else int(requested),rights)}
func plan_command(uid: int,args: PackedStringArray) -> Dictionary:
	var rights := await access(uid)
	if rights.has("error"):return rights
	var id := 0
	if args.size()>=2:
		if not Rules.java_integer(args[1]) or int(args[1])<0:return {"notice":"commands.error.cmd_chatcolor.numbers","unchanged":true}
		id = int(args[1])
		if id>definitions.size():id = 0
		if str(rights.user.get("acc_anychatcolor","0")) != "1" and rights.banned.has(id):return {"notice":"commands.error.cmd_chatcolor.banned","unchanged":true}
		id = int(get_style(id).type)
	return {"bubble":id,"settings_id":int(rights.user.settings_id),"notice":"commands.succes.cmd_chatcolor.reset" if args.size()<2 else "commands.succes.cmd_chatcolor.set","name":str(get_style(id).name).replace("_"," ").to_lower(),"effective":allowed_style(id,rights)}
func plan_plugin(uid: int,kind: String) -> Dictionary:
	var rights := await access(uid)
	if rights.has("error"):return rights
	var name := "in" if kind == "InCommand" else "off"
	var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`=%s" % Mysql.sql_text("chats.cmd_"+name+".chat_id"))
	if settings.has("error"):return {"error":"database_unavailable"}
	var id := 0 if settings.rows.is_empty() else int(settings.rows[0].value)
	return {"bubble":int(get_style(id).type),"settings_id":int(rights.user.settings_id),"notice":"chats.cmd_"+name+".success","name":str(get_style(id).name).replace("_"," ").to_lower(),"effective":allowed_style(id,rights)}
func current(uid: int,peer: int,member: Dictionary,room: Dictionary,actor: Dictionary) -> bool:
	return rooms.runtime.membership.get(uid,{}) == member and int(member.get("peer",0)) == peer and is_same(rooms.runtime.rooms.get(int(member.get("room",0))),room) and is_same(room.actors.get(uid),actor) and (not rooms.peer_alive.is_valid() or rooms.peer_alive.call(peer,uid))
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = rooms.runtime.rooms.get(int(member.room),{});var actor: Dictionary = room.get("actors",{}).get(uid,{})
	if actor.is_empty() or not current(uid,peer,member,room,actor):return {"error":"room_session_required"}
	if method == "rooms.chat.styles":
		var rights := await access(uid)
		if rights.has("error"):return rights
		if not current(uid,peer,member,room,actor):return {"error":"room_session_required"}
		var entries: Array = [];var ids: Array = definitions.keys();ids.sort()
		for id in ids:
			if allowed_style(int(id),rights) == int(id):entries.append({"id":int(id),"name":str(definitions[id].name)})
		return {"backend":"godot","styles":entries,"selected":allowed_style(int(rights.user.chat_color),rights)}
	if method != "rooms.chat.style":return {"error":"unknown_chat_style_method"}
	if not preload("res://room_catalog.gd").integer(params.get("style")) or int(params.style)<-2147483648 or int(params.style)>2147483647:return {"error":"invalid_chat_bubble"}
	if room.get("mutating",false):return {"error":"room_mutation_busy"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var account: Dictionary = await rooms.catalog.account(uid,true)
	if account.has("error"):return await abort(room,str(account.error))
	var physical: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(member.room))
	var preferences: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if physical.has("error") or preferences.has("error"):return await abort(room)
	if physical.rows.is_empty() or int(physical.rows[0].users)>0:return await abort(room,"room_owned_by_legacy_service")
	if preferences.rows.size() != 1:return await abort(room,"account_settings_unavailable")
	var rights := await access(uid)
	if rights.has("error"):return await abort(room,str(rights.error))
	var id := int(params.style)
	if not definitions.has(id) or allowed_style(id,rights) != id:return await abort(room,"chat_style_unavailable")
	if (await database.query("UPDATE users_settings SET chat_color=%d WHERE id=%d AND user_id=%d" % [id,int(preferences.rows[0].id),uid])).has("error"):return await abort(room)
	if not current(uid,peer,member,room,actor):return await abort(room,"room_session_required")
	var committed: Dictionary = await database.commit();room.mutating = false
	if committed.has("error"):rooms.invalidate(int(member.room));return {"error":"database_commit_uncertain"}
	if not current(uid,peer,member,room,actor):return {"error":"room_connection_closed"}
	selected[uid] = id
	return {"backend":"godot","saved":true,"selected":id}
func abort(room: Dictionary,code := "database_unavailable") -> Dictionary:
	await database.rollback();room.mutating = false;return {"error":code}
