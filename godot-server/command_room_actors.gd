extends RefCounted
## Original commands operate on current authenticated room actors. Effects
## publish only after fresh permission/room locks and a committed audit.
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["HandItemCommand","FastwalkCommand","DiagonalCommand","SitDownCommand","HideWiredCommand","RoomEffectCommand","RoomItemCommand","RoomDanceCommand","EnableCommand","MoonwalkCommand","MuteBotsCommand","MutePetsCommand","FreezeBotsCommand","ChatTypeCommand","InCommand","OffCommand","UpdateChatBubblesCommand"]
var commands;var database;var rooms;var moderation;var social
func _init(owner):commands = owner;database = owner.database;rooms = owner.rooms;moderation = owner.moderation;social = owner.social
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func execute(uid: int,peer: int,room_id: int,kind: String,args: PackedStringArray) -> Dictionary:
	var room: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if room.is_empty() or room.get("mutating",false):return {"error":"room_mutation_busy"}
	var actor: Dictionary = room.actors[uid];var target: Dictionary = actor
	var value := 0;var validation := "";var ignored := false;var ignore_column := "";var allow_bots := true;var bubble_plan := {};var replacement_bubbles
	if kind in ["RoomEffectCommand","RoomItemCommand","RoomDanceCommand"]:
		match kind:
			"RoomEffectCommand":
				if args.size() < 2:validation = "commands.error.cmd_roomeffect.no_effect"
				elif not Furniture.java_integer(args[1]):validation = "commands.error.cmd_roomeffect.numbers_only"
				elif int(args[1]) < 0:validation = "commands.error.cmd_roomeffect.positive"
			"RoomItemCommand":
				if args.size() >= 2 and not Furniture.java_integer(args[1]):validation = "commands.error.cmd_roomitem.no_item"
				elif args.size() >= 2 and int(args[1]) < 0:validation = "commands.error.cmd_roomitem.positive"
			"RoomDanceCommand":
				if args.size() != 2:validation = "commands.error.cmd_danceall.no_dance"
				elif not Furniture.java_integer(args[1]):validation = "commands.error.cmd_danceall.invalid_dance"
				elif int(args[1]) < 0 or int(args[1]) > 4:validation = "commands.error.cmd_danceall.outside_bounds"
		if not validation.is_empty():
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text(validation,"Indica un número válido para este comando."));return {"success":true,"unchanged":true}
		if args.size() >= 2:value = int(args[1])
	if kind == "EnableCommand":
		if args.size() < 2:return {"success":true,"unchanged":true}
		if not Furniture.java_integer(args[1]):return {"success":false,"handled":false}
		value = int(args[1])
		if args.size() == 3:
			target = {}
			for candidate in room.actors.values():
				if str(candidate.name).nocasecmp_to(args[2]) == 0:target = candidate;break
			if target.is_empty():return {"success":true,"unchanged":true}
		if target.get("mount_managed",false):return {"success":true,"unchanged":true}
	if kind == "HandItemCommand" and (args.size() != 2 or not Furniture.java_integer(args[1])):return {"success":true,"unchanged":true}
	if kind == "FastwalkCommand":
		if actor.get("mount_managed",false):return {"success":true,"unchanged":true}
		if args.size() >= 2:
			target = {}
			for candidate in room.actors.values():
				if str(candidate.name).nocasecmp_to(args[1]) == 0:target = candidate;break
			if target.is_empty():return {"success":false,"handled":false}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var lock_ids: Array = [uid];var accounts := {}
	if kind == "EnableCommand" and int(target.id) != uid:lock_ids.append(int(target.id));lock_ids.sort()
	for id in lock_ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await abort(str(account.error))
		accounts[int(id)] = account
	var found: Dictionary = await database.query("SELECT owner_id,users,hidewired FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	if found.has("error"):return await abort()
	if found.rows.is_empty():return await abort("room_not_found")
	if int(found.rows[0].users) > 0:return await abort("room_owned_by_legacy_service")
	var definition: Dictionary = commands.definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await commands.permission(uid,room_id,definition)
	if allowed.has("error"):return await abort(str(allowed.error))
	if not allowed.get("allowed",false):return await abort("command_permission_denied")
	if kind == "EnableCommand":
		if int(target.id) != uid:
			var others: Dictionary = await database.query("SELECT p.acc_enable_others FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
			if others.has("error"):return await abort()
			if others.rows.is_empty() or str(others.rows[0].acc_enable_others) != "1":await database.rollback();return {"success":true,"unchanged":true}
		var special: Dictionary = await database.query("SELECT min_rank FROM special_enables WHERE effect_id=%d" % value)
		if special.has("error"):return await abort()
		if not special.rows.is_empty() and int(special.rows[0].min_rank) > int(accounts[int(target.id)].rank):
			await database.rollback();commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.error.cmd_enable.not_allowed","Ese efecto no está permitido para el rango del jugador."));return {"success":true,"unchanged":true}
	if kind == "MoonwalkCommand":
		var club: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,moderation.now()])
		if club.has("error"):return await abort()
		if club.rows.is_empty():await database.rollback();return {"success":false,"handled":false}
		value = 0 if rooms.walk_effects.effect(actor) == 136 else 136
	if kind == "DiagonalCommand" and not allowed.get("rights",false):await database.rollback();return {"success":false,"handled":false}
	if kind == "HideWiredCommand" and int(found.rows[0].owner_id) != uid:
		await database.rollback();commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.errors.cmd_hidewired.permission","Solo el dueño puede ocultar los Wired."));return {"success":true,"unchanged":true}
	if kind == "FreezeBotsCommand":
		var role: Dictionary = await database.query("SELECT p.acc_anyroomowner FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
		if role.has("error"):return await abort()
		if int(found.rows[0].owner_id) != uid and (role.rows.is_empty() or str(role.rows[0].acc_anyroomowner) != "1"):
			await database.rollback();commands.bank.whisper(uid,peer,room_id,await commands.bank.text("generic.cannot_do_that","Solo el dueño puede detener a los bots de esta sala."));return {"success":true,"unchanged":true}
		allow_bots = not room.payload.get("allowBotsWalk",true)
	if kind in ["MuteBotsCommand","MutePetsCommand"]:
		ignore_column = "ignore_bots" if kind == "MuteBotsCommand" else "ignore_pets"
		var preferences: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
		if preferences.has("error"):return await abort()
		if preferences.rows.size() != 1:return await abort("account_settings_unavailable")
		ignored = not actor.get(ignore_column,false)
		if (await database.query("UPDATE users_settings SET %s='%d' WHERE user_id=%d AND id=%d" % [ignore_column,int(ignored),uid,int(preferences.rows[0].id)])).has("error"):return await abort()
	if kind in ["ChatTypeCommand","InCommand","OffCommand"]:
		bubble_plan = await rooms.chat_bubbles.plan_command(uid,args) if kind == "ChatTypeCommand" else await rooms.chat_bubbles.plan_plugin(uid,kind)
		if bubble_plan.has("error"):return await abort(str(bubble_plan.error))
		if bubble_plan.get("unchanged",false):
			await database.rollback();commands.bank.whisper(uid,peer,room_id,await commands.bank.text(str(bubble_plan.notice),"Ese estilo no está disponible."));return {"success":true,"unchanged":true}
		if (await database.query("UPDATE users_settings SET chat_color=%d WHERE id=%d AND user_id=%d" % [int(bubble_plan.bubble),int(bubble_plan.settings_id),uid])).has("error"):return await abort()
	if kind == "UpdateChatBubblesCommand":
		replacement_bubbles = preload("res://chat_bubbles.gd").new(rooms)
		var reload: Dictionary = await replacement_bubbles.configure()
		if reload.has("error"):return await abort(str(reload.error))
	var hidden := str(found.rows[0].hidewired) != "1"
	var diagonal: bool = not room.geometry.diagonal
	if kind == "DiagonalCommand" and (await database.query("UPDATE rooms SET move_diagonally='%d' WHERE id=%d" % [1 if diagonal else 0,room_id])).has("error"):return await abort()
	if kind == "HideWiredCommand" and (await database.query("UPDATE rooms SET hidewired='%d' WHERE id=%d" % [1 if hidden else 0,room_id])).has("error"):return await abort()
	if not await moderation.audit(uid,int(target.id),0,"command."+kind," ".join(args)):return await abort()
	if not commands.bank.current(uid,peer,room_id) or not is_same(rooms.runtime.rooms.get(room_id),room) or not is_same(room.actors.get(int(target.id)),target):return await abort("room_session_required")
	if (await database.commit()).has("error"):
		if kind in ["HideWiredCommand","DiagonalCommand","MuteBotsCommand","MutePetsCommand","ChatTypeCommand","InCommand","OffCommand"]:rooms.invalidate(room_id)
		return {"error":"database_commit_uncertain"}
	if not is_same(rooms.runtime.rooms.get(room_id),room):return {"error":"room_connection_closed"}
	if kind not in ["HideWiredCommand","DiagonalCommand"] and (not is_same(room.actors.get(uid),actor) or not is_same(room.actors.get(int(target.id)),target)):return {"error":"room_connection_closed"}
	var result := {"success":true}
	match kind:
		"UpdateChatBubblesCommand":
			rooms.chat_bubbles.definitions = replacement_bubbles.definitions
			rooms.chat_bubbles.permission_keys = replacement_bubbles.permission_keys;rooms.chat_bubbles.configured = true
			result.reloaded = true;result.styles = rooms.chat_bubbles.definitions.size()
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.success.cmd_update_chat_bubbles","Estilos de chat actualizados."))
		"ChatTypeCommand","InCommand","OffCommand":
			result.bubble = int(bubble_plan.bubble)
			rooms.chat_bubbles.selected[uid] = int(bubble_plan.effective)
			commands.bank.whisper(uid,peer,room_id,(await commands.bank.text(str(bubble_plan.notice),"Estilo de chat actualizado: %chat%.")).replace("%chat%",str(bubble_plan.name)),1 if kind == "ChatTypeCommand" else 0)
		"MuteBotsCommand","MutePetsCommand":
			actor[ignore_column] = ignored;result["ignoreBots" if kind == "MuteBotsCommand" else "ignorePets"] = ignored
			var type := "bots" if kind == "MuteBotsCommand" else "pets"
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.succes.cmd_mute_"+type+(".ignored" if ignored else ".unignored"),"Mensajes ocultos." if ignored else "Mensajes visibles."))
		"FreezeBotsCommand":
			room.payload.allowBotsWalk = allow_bots;result.allowBotsWalk = allow_bots
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.succes.cmd_freeze_bots."+("unfrozen" if allow_bots else "frozen"),"Los bots pueden pasear." if allow_bots else "Los bots dejan de iniciar nuevos paseos."))
		"EnableCommand","MoonwalkCommand":
			rooms.walk_effects.give(room,target,value);result.effect = value;result.userId = int(target.id)
		"RoomEffectCommand":
			for person in room.actors.values():rooms.walk_effects.give(room,person,value)
			result.effect = value
		"RoomItemCommand":
			for person in room.actors.values():rooms.handitems.set_item(room,person,value,Time.get_ticks_msec()/1000.0)
			result.handItem = value
			commands.bank.whisper(uid,peer,room_id,(await commands.bank.text("commands.succes.cmd_roomitem.given" if value > 0 else "commands.succes.cmd_roomitem.removed","Objeto de mano actualizado para la sala.")).replace("%item%",str(value)))
		"RoomDanceCommand":
			for person in room.actors.values():
				person.dance = value;rooms.runtime.emit_room(room_id,"rooms.dance",{"userId":int(person.id),"dance":value})
			result.dance = value
		"HandItemCommand":
			rooms.handitems.set_item(room,actor,int(args[1]),Time.get_ticks_msec()/1000.0);result.handItem = int(args[1])
		"FastwalkCommand":
			# Both the command and FastWalk Wired modify the same original flag.
			target.wired_fast_walk = not target.get("wired_fast_walk",false);result.fastWalk = target.wired_fast_walk;result.userId = int(target.id)
		"DiagonalCommand":
			room.geometry.diagonal = diagonal;result.diagonal = diagonal
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.succes.cmd_diagonal."+("enabled" if room.geometry.diagonal else "disabled"),"Movimiento diagonal activado." if room.geometry.diagonal else "Movimiento diagonal desactivado."))
		"SitDownCommand":
			for person in room.actors.values():
				if person.posture == "sit" and person.route.is_empty():continue
				rooms.actions.posture(room,person,{"posture":"sit"})
		"HideWiredCommand":
			rooms.runtime.set_wired_hidden(room,hidden)
			if rooms.wired != null and rooms.wired.runtime_host.stacks.rooms.has(room_id):rooms.wired.runtime_host.stacks.rooms[room_id].hidden = hidden
			result.hidden = hidden
			commands.bank.whisper(uid,peer,room_id,await commands.bank.text("commands.succes.cmd_hidewired."+("hidden" if hidden else "shown"),"Wired ocultos." if hidden else "Wired visibles."))
	return result
