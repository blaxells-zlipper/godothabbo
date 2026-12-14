extends RefCounted
## Room moderation keeps ephemeral controls in the authoritative runtime;
## persistent filter/role reads and all audit writes share the command commit.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const KINDS := ["RoomMuteCommand","RoomKickCommand","SoftKickCommand","FreezeCommand","FilterWordCommand","UpdateWordFilterCommand","UpdatePermissionsCommand","UserInfoCommand","HotelAlertLinkCommand"]
var commands;var moderation;var database;var rooms;var social
func _init(owner):commands = owner;moderation = owner.moderation;database = owner.database;rooms = owner.rooms;social = owner.social
func execute(uid: int,peer: int,room_id: int,_issuer: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	var room: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if room.is_empty():return {"error":"room_session_required"}
	var target := 0
	if kind in ["SoftKickCommand","FreezeCommand","UserInfoCommand"]:
		if args.size() != 2:return {"error":"command_target_required"}
		var user: Dictionary = await commands.find_user(args[1])
		if user.has("error"):return user
		target = int(user.id)
		if kind != "UserInfoCommand" and not room.actors.has(target):return {"error":"command_target_not_in_room"}
		if kind == "SoftKickCommand" and target == uid:return {"error":"command_cannot_kick_self"}
	var ids: Array = [uid]
	if kind == "RoomKickCommand":
		for id in room.actors:
			if not ids.has(int(id)):ids.append(int(id))
	elif target > 0 and target != uid:ids.append(target)
	ids.sort()
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var accounts := {}
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await moderation.abort(str(account.error))
		accounts[int(id)] = account
	var definition: Dictionary = commands.definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await commands.permission(uid,room_id,definition)
	if allowed.has("error"):return await moderation.abort(str(allowed.error))
	if not allowed.get("allowed",false):return await moderation.abort("command_permission_denied")
	var output := "";var targets: Array = [];var result := {"success":true};var url := ""
	if kind == "FilterWordCommand":
		if args.size() < 2 or args[1].is_empty() or Text.java_length(args[1]) > 256:return await moderation.abort("invalid_filter_word")
		var replacement := args[2] if args.size() == 3 else "bobba"
		if Text.java_length(replacement) > 16:return await moderation.abort("invalid_filter_replacement")
		var exists: Dictionary = await database.query("SELECT `key` FROM wordfilter WHERE `key`=%s FOR UPDATE" % Mysql.sql_text(args[1]))
		if exists.has("error"):return await moderation.abort()
		if not exists.rows.is_empty():return await moderation.abort("filter_word_already_exists")
		if not await moderation.write("INSERT INTO wordfilter(`key`,replacement) VALUES(%s,%s)" % [Mysql.sql_text(args[1]),Mysql.sql_text(replacement)]):return await moderation.abort()
		output = "Palabra añadida al filtro: "+args[1]
	elif kind in ["UpdateWordFilterCommand","UpdatePermissionsCommand"]:
		var loaded: Dictionary = await database.query("SELECT `key`,replacement,report,hide,mute FROM wordfilter" if kind == "UpdateWordFilterCommand" else "SELECT id,rank_name FROM permissions")
		if loaded.has("error"):return await moderation.abort()
		result.loaded = loaded.rows.size();output = "Filtro actualizado." if kind == "UpdateWordFilterCommand" else "Permisos actualizados."
	elif kind == "UserInfoCommand":
		var info: Dictionary = await preload("res://staff_information.gd").new(commands).load_user(target)
		if info.has("error"):return await moderation.abort(str(info.error))
		output = str(info.message)
	elif kind == "HotelAlertLinkCommand":
		if args.size() < 3:return await moderation.abort("command_link_and_message_required")
		url = args[1]
		if (not url.begins_with("https://") and not url.begins_with("http://")) or url.contains("\n") or url.contains("\r"):return await moderation.abort("invalid_command_link")
		output = " ".join(args.slice(2))+" \n-"+str(accounts[uid].username)
	elif kind in ["RoomKickCommand","SoftKickCommand"]:
		var original: Dictionary = await database.query("SELECT owner_id FROM rooms WHERE id=%d" % room_id)
		if original.has("error") or original.rows.is_empty():return await moderation.abort("room_not_found")
		for id in accounts:
			if kind == "SoftKickCommand" and int(id) != target:continue
			if not room.actors.has(int(id)) or int(id) == int(original.rows[0].owner_id) or moderation.staff(accounts[id]) or str(accounts[id].get("acc_unkickable","0")) == "1":continue
			targets.append(int(id))
		if kind == "RoomKickCommand" and args.size() > 1:output = " ".join(args.slice(1))+" \n-"+str(accounts[uid].username)
	if not await moderation.audit(uid,target,0,"command."+kind,Text.java_cut(" ".join(args),500)):return await moderation.abort()
	if social.peer(uid) != peer or int(rooms.runtime.membership.get(uid,{}).get("room",0)) != room_id or not is_same(rooms.runtime.rooms.get(room_id),room):return await moderation.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if kind == "UpdatePermissionsCommand":commands.permission_columns.clear()
	if kind == "RoomMuteCommand":
		room.chat_muted = not room.get("chat_muted",false);result.muted = room.chat_muted;output = "Sala silenciada." if room.chat_muted else "Silencio de sala retirado."
	if kind == "FreezeCommand":
		if not room.actors.has(target):return {"error":"command_target_not_in_room"}
		var actor: Dictionary = room.actors[target];actor.can_walk = not actor.get("can_walk",true);result.frozen = not actor.can_walk
		if not actor.can_walk:actor.route.clear();actor.goal = actor.at;actor.moving = false;rooms.runtime.emit_room(room_id,"rooms.moved",{"units":[rooms.runtime.movement(actor,actor.at,false)],"stepSeconds":rooms.runtime.STEP_SECONDS})
		commands.notice(int(actor.peer),"Un miembro del equipo ha detenido tu movimiento." if result.frozen else "Puedes volver a caminar.")
	if kind == "HotelAlertLinkCommand":
		var peers: Array = []
		for id in social.sessions:
			if social.peer(int(id)) > 0:peers.append(social.peer(int(id)))
		if not peers.is_empty():commands.event.emit(peers,"commands.notice",{"message":output,"url":url})
	elif not output.is_empty():
		if kind == "RoomKickCommand":
			for actor in room.actors.values():commands.notice(int(actor.peer),output)
		else:commands.notice(peer,output)
	for id in targets:
		if moderation.kick_user.is_valid():await moderation.kick_user.call(int(id))
	return result
