extends RefCounted
## Original command aliases and per-command permission keys. Implementations
## are registered explicitly. Room chat handles the original unknown/denied
## fallback; an unported implementation still returns an explicit error.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
signal event(recipients: Array,topic: String,payload: Dictionary)
var moderation;var database;var rooms;var social
var definitions: Array = [];var aliases: Dictionary = {}
var permission_columns: Dictionary = {}
var account_actions
var operators
var quick
var bank
var building
var room_options
var room_actors
var appearance
var p10
var plugins
var installed_definitions: Array = []
var current_core_definitions: Array = []
const CORE := ["AboutCommand","ArcturusCommand","CommandsCommand","CoordsCommand","SitCommand","StandCommand","StaffOnlineCommand","AlertCommand","RoomAlertCommand","HotelAlertCommand","StaffAlertCommand","MuteCommand","UnmuteCommand","WordQuizCommand"]
func _init(authority):
	moderation = authority;database = moderation.database;rooms = moderation.rooms;social = moderation.social
	account_actions = preload("res://command_accounts.gd").new(self)
	operators = preload("res://command_operators.gd").new(self)
	quick = preload("res://quick_polls.gd").new(moderation)
	bank = preload("res://bank_commands.gd").new(self)
	building = preload("res://building_commands.gd").new(self);rooms.building = building
	room_options = preload("res://room_option_commands.gd").new(self)
	room_actors = preload("res://command_room_actors.gd").new(self)
	appearance = preload("res://command_appearance.gd").new(self)
	p10 = preload("res://p10_commands.gd").new(self)
	var reference: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://data/command-definitions.json"))
	if not reference is Dictionary:return
	installed_definitions = reference.get("commands",[])
	current_core_definitions = installed_definitions.duplicate(true)
	plugins = preload("res://p11_plugin_registry.gd").new(self)
	p10.system_commands.feature_handlers.PluginsCommand = plugins.print_plugins
	p10.system_commands.reload_handlers.UpdatePluginsCommand = plugins.reload_plugins
	install_plugin_definitions(plugins.definitions)

func install_plugin_definitions(source: Array) -> void:
	definitions = current_core_definitions+source
	index_aliases(definitions)

func index_aliases(source: Array) -> void:
	var refreshed := {}
	for definition in source:
		for key in definition.aliases:
			if not str(key).is_empty():refreshed[str(key).to_lower()] = definition
	aliases = refreshed

func refresh_aliases() -> Dictionary:
	var source: Dictionary = await database.query("SELECT `key`,value FROM emulator_texts WHERE `key` LIKE 'commands.keys.%' ORDER BY `key`")
	if source.has("error"):return {"error":"database_unavailable"}
	var keys := {}
	for row in source.rows:keys[str(row.key)] = str(row.value)
	var refreshed := installed_definitions.duplicate(true)
	for definition in refreshed:
		var text_key := str(definition.get("alias_text_key",""))
		if not keys.has(text_key):continue
		var values := str(keys[text_key]).split(";",true)
		while values.size()>1 and values[-1].is_empty():values.remove_at(values.size()-1)
		definition.aliases = Array(values)
	current_core_definitions = refreshed
	install_plugin_definitions(plugins.definitions)
	return {"aliases":aliases.size()}
func permission(uid: int,room: int,definition: Dictionary) -> Dictionary:
	if definition.permission == null:return {"allowed":true}
	var key := str(definition.permission);var expression := RegEx.new();expression.compile("^(cmd_[a-z0-9_]+|acc_debug)$")
	if expression.search(key) == null:return {"error":"invalid_command_definition"}
	if permission_columns.is_empty():
		var schema: Dictionary = await database.query("SHOW COLUMNS FROM permissions")
		if schema.has("error"):return {"error":"database_unavailable"}
		for column in schema.rows:permission_columns[str(column.Field)] = true
	if not permission_columns.has(key):return {"allowed":false}
	var found: Dictionary = await database.query("SELECT p.`%s` AS setting,p.acc_placefurni,p.acc_anyroomowner,r.owner_id,EXISTS(SELECT 1 FROM room_rights x WHERE x.room_id=r.id AND x.user_id=u.id) AS rights FROM users u JOIN permissions p ON p.id=u.rank JOIN rooms r ON r.id=%d WHERE u.id=%d" % [key,room,uid])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"allowed":false}
	var role: Dictionary = found.rows[0];var rights := int(role.owner_id) == uid or int(role.rights) != 0 or str(role.acc_placefurni) == "1" or str(role.acc_anyroomowner) == "1"
	if not rights and rooms.groups != null and rooms.groups.enabled:
		var group: Dictionary = await database.query("SELECT guild_id FROM rooms WHERE id=%d" % room)
		if group.has("error"):return {"error":"database_unavailable"}
		if not group.rows.is_empty() and int(group.rows[0].guild_id) > 0:
			var shared: Dictionary = await rooms.groups.rights(int(group.rows[0].guild_id),uid)
			if shared.has("error"):return shared
			rights = shared.get("allowed",false)
	return {"allowed":str(role.setting) == "1" or str(role.setting) == "2" and rights,"rights":rights}
func execute(uid: int,peer: int,line: String,request := "") -> Dictionary:
	if not moderation.enabled:return {"error":"chat_command_authority_pending"}
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if social.peer(uid) != peer or int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	if not line.begins_with(":") or Text.java_length(line) > 500 or line.to_utf8_buffer().has(0):return {"error":"invalid_command_line"}
	var args: PackedStringArray = line.substr(1).split(" ",true)
	while not args.is_empty() and args[-1].is_empty():args.remove_at(args.size()-1)
	if not args.is_empty():await plugins.bootstrap()
	if args.is_empty() or not aliases.has(args[0].to_lower()):return {"error":"unknown_chat_command"}
	var definition: Dictionary = aliases[args[0].to_lower()];var kind := str(definition["class"]);var room := int(member.room)
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	var allowed := await permission(uid,room,definition)
	if allowed.has("error"):return allowed
	if not allowed.get("allowed",false):return {"error":"command_permission_denied"}
	var muted: Dictionary = await database.query("SELECT mute_end_timestamp FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2" % uid)
	if muted.has("error") or muted.rows.size() != 1:return {"error":"account_settings_unavailable"}
	if int(muted.rows[0].mute_end_timestamp) > moderation.now():return {"error":"account_muted"}
	if not definition.has("native_plugin") and not implemented(kind):return {"error":"chat_command_authority_pending","command":kind}
	var result: Dictionary
	if definition.has("native_plugin"):result = await plugins.execute(definition,uid,peer,room,args,request)
	elif kind in bank.KINDS:result = await bank.execute(uid,peer,room,kind,args,request)
	elif kind in building.KINDS:result = await building.execute(uid,peer,room,kind,args)
	elif kind in room_options.KINDS:result = await room_options.execute(uid,peer,room,kind,args)
	elif kind in room_actors.KINDS:result = await room_actors.execute(uid,peer,room,kind,args)
	elif kind in appearance.KINDS:result = await appearance.execute(uid,peer,room,kind,args)
	elif kind in account_actions.KINDS:result = await account_actions.execute(uid,peer,room,user,kind,args)
	elif kind in operators.KINDS:result = await operators.execute(uid,peer,room,user,kind,args)
	elif kind in p10.KINDS:result = await p10.execute(uid,peer,room,kind,args,request)
	else:result = await core(uid,peer,room,user,kind,args)
	if result.has("error"):return result
	result.backend = "godot";result.command = kind;result.delivered = false;result.handled = result.get("handled",true)
	return result
func implemented(kind: String) -> bool:return kind in CORE or kind in account_actions.KINDS or kind in operators.KINDS or kind in bank.KINDS or kind in building.KINDS or kind in room_options.KINDS or kind in room_actors.KINDS or kind in appearance.KINDS or kind in p10.KINDS
func notice(peer: int,text: String):event.emit([peer],"commands.notice",{"message":text})
func core(uid: int,peer: int,room: int,user: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	if kind == "WordQuizCommand":
		var prepared: Dictionary = quick.plan(args)
		if prepared.has("error"):return prepared
		if quick.view(rooms.runtime.rooms[room],uid).active:return {"error":"quick_poll_already_active"}
		if (await database.begin()).has("error"):return {"error":"database_unavailable"}
		if not await moderation.audit(uid,0,0,"command."+kind,str(prepared.question)):return await moderation.abort()
		if social.peer(uid) != peer:return await moderation.abort("native_command_session_required")
		if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
		return quick.start(uid,peer,prepared)
	if kind in ["AboutCommand","ArcturusCommand"]:
		notice(peer,"Hitty · Godot\nJugadores conectados: %d" % social.sessions.size());return {"success":true}
	if kind == "CommandsCommand":
		var listed: Array[String] = []
		for definition in definitions:
			if implemented(str(definition["class"])) and (await permission(uid,room,definition)).get("allowed",false):listed.append(":"+str(definition.aliases[0]))
		listed.sort();notice(peer,"Comandos disponibles:\n"+"\n".join(listed));return {"success":true}
	if kind in ["SitCommand","StandCommand"]:return await rooms.actions.execute(uid,peer,"rooms.posture",{"posture":"sit" if kind == "SitCommand" else "stand"})
	if kind == "CoordsCommand":
		var actor: Dictionary = rooms.runtime.rooms[room].actors[uid];var at: Vector2i = actor.at
		if args.size() > 1:
			if args.size() < 3 or not args[1].is_valid_int() or not args[2].is_valid_int():return {"error":"invalid_command_coordinates"}
			at = Vector2i(int(args[1]),int(args[2]))
		if not rooms.runtime.rooms[room].geometry.tiles.has(at):return {"error":"command_tile_not_found"}
		var tile = rooms.runtime.rooms[room].geometry.tiles[at];notice(peer,"x: %d\ny: %d\nz: %s\nDirección: %d" % [at.x,at.y,str(tile.z),int(actor.direction)]);return {"success":true}
	if kind == "StaffOnlineCommand":
		var setting: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='commands.cmd_staffonline.min_rank'")
		if setting.has("error"):return {"error":"database_unavailable"}
		var minimum := 2 if setting.rows.is_empty() else int(setting.rows[0].value)
		if args.size() > 1:
			if not args[1].is_valid_int() or int(args[1]) <= 0:return {"error":"invalid_command_rank"}
			minimum = int(args[1])
		var listed: Array[String] = [];var ids: Array = social.sessions.keys();ids.sort()
		for id in ids:
			var person: Dictionary = await moderation.account(int(id))
			if not person.has("error") and int(person.rank) >= minimum:listed.append(str(person.username))
		notice(peer,"Equipo conectado:\n"+"\n".join(listed));return {"success":true}
	if kind in ["MuteCommand","UnmuteCommand"]:return await mute_command(uid,peer,kind,args)
	var recipients: Array = [];var message := " ".join(args.slice(1))+" "
	if kind == "AlertCommand":
		if args.size() < 3:return {"error":"command_target_and_message_required"}
		var target: Dictionary = await find_user(args[1])
		if target.has("error"):return target
		var receiver: int = social.peer(int(target.id))
		if receiver <= 0:return {"error":"command_target_offline"}
		recipients.append(receiver);message = " ".join(args.slice(2))+" \r\n    -"+str(user.username)
	elif args.size() < 2:return {"error":"command_message_required"}
	elif kind == "RoomAlertCommand":
		for actor in rooms.runtime.rooms[room].actors.values():recipients.append(int(actor.peer))
	else:
		for id in social.sessions:
			var settings: Dictionary = await database.query("SELECT s.block_alerts,p.acc_staff_chat FROM users u JOIN permissions p ON p.id=u.rank LEFT JOIN users_settings s ON s.user_id=u.id WHERE u.id=%d ORDER BY s.id LIMIT 1" % int(id))
			if settings.has("error"):return {"error":"database_unavailable"}
			if settings.rows.is_empty():continue
			if kind == "HotelAlertCommand" and str(settings.rows[0].block_alerts) == "1":continue
			if kind == "StaffAlertCommand" and str(settings.rows[0].acc_staff_chat) != "1":continue
			recipients.append(social.peer(int(id)))
		message += "\r\n-"+str(user.username)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	if not await moderation.audit(uid,0,0,"command."+kind,Text.java_cut(message,500)):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if not recipients.is_empty():event.emit(recipients,"commands.notice",{"message":message})
	return {"success":true}
func find_user(name: String) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,username,`rank`,online,disabled FROM users WHERE username=%s ORDER BY id LIMIT 2" % Mysql.sql_text(name))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != 1 or str(found.rows[0].disabled) != "0" or str(found.rows[0].online) != "0":return {"error":"command_target_not_found"}
	return found.rows[0]
func mute_command(uid: int,peer: int,kind: String,args: PackedStringArray) -> Dictionary:
	if args.size() < 2:return {"error":"command_target_required"}
	var target := await find_user(args[1])
	if target.has("error"):return target
	if social.peer(int(target.id)) <= 0:return {"error":"command_target_offline"}
	if kind == "MuteCommand" and int(target.id) == uid:return {"error":"command_cannot_mute_self"}
	var duration := 2147483647
	if kind == "MuteCommand" and args.size() == 3:
		if not args[2].is_valid_int() or int(args[2]) <= 0:return {"error":"invalid_command_duration"}
		duration = mini(2147483647,int(args[2]))
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid,int(target.id)];ids.sort()
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await moderation.abort(str(account.error))
	var definition: Dictionary = definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await permission(uid,int(rooms.runtime.membership.get(uid,{}).get("room",0)),definition)
	if allowed.has("error"):return await moderation.abort(str(allowed.error))
	if not allowed.get("allowed",false):return await moderation.abort("command_permission_denied")
	var settings: Dictionary = await database.query("SELECT id,mute_end_timestamp FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % int(target.id))
	if settings.has("error") or settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
	if kind == "UnmuteCommand" and int(settings.rows[0].mute_end_timestamp) <= moderation.now():return await moderation.abort("command_target_not_muted")
	var deadline := mini(2147483647,moderation.now()+duration) if kind == "MuteCommand" else 0
	if not await moderation.write("UPDATE users_settings SET mute_end_timestamp=%d WHERE user_id=%d" % [deadline,int(target.id)]) or not await moderation.audit(uid,int(target.id),0,"command."+kind," ".join(args)):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"success":true,"until":deadline,"userId":int(target.id)}
