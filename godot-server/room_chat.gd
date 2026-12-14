extends RefCounted
## Chat authority for staged ordinary rooms, using the installed emulator rules.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_chat_rules.gd")
const Tents = preload("res://room_tents.gd")
signal event(recipients: Array, topic: String, payload: Dictionary)
var database
var rooms
var social
var moderation
var commands
var plugin_social
var shadow_bans
var level_activity: Callable
var level_chat_style: Callable
var counters: Dictionary = {}
var muted_counts: Dictionary = {}
var sessions: Dictionary = {}
var sequence := 0
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())

func _init(connection, authority, messenger) -> void:
	database = connection; rooms = authority; social = messenger
	rooms.pirate = preload("res://chat_pirate.gd").new(self)
	rooms.runtime.cycle.connect(tick)

func activate(uid: int, peer: int) -> void:
	if int(sessions.get(uid,0)) != peer:
		counters.erase(uid); muted_counts.erase(uid); social.last_chat.erase(uid)
	sessions[uid] = peer

func peer_closed(uid: int, peer: int) -> void:
	if int(sessions.get(uid,0)) != peer: return
	if plugin_social != null:plugin_social.peer_closed(uid,peer)
	sessions.erase(uid); counters.erase(uid); muted_counts.erase(uid); social.last_chat.erase(uid); rooms.chat_bubbles.selected.erase(uid)

func tick(room: int, odd: bool) -> void:
	if not odd: return
	for uid in rooms.runtime.rooms[room].actors:
		if int(counters.get(uid,0)) > 0: counters[uid] -= 1

func valid_session(uid: int, peer: int, room: int) -> bool:
	return rooms.runtime.membership.has(uid) and int(rooms.runtime.membership[uid].peer) == peer and int(rooms.runtime.membership[uid].room) == room and (not rooms.peer_alive.is_valid() or rooms.peer_alive.call(peer,uid))

func execute(uid: int, peer: int, params: Dictionary, command_fallback := false, internal_style := false, whisper_group: Array = []) -> Dictionary:
	if not rooms.runtime.membership.has(uid): return {"error":"room_session_required"}
	var room := int(rooms.runtime.membership[uid].room)
	if not valid_session(uid,peer,room): return {"error":"room_session_required"}
	if not params.get("message") is String or Text.java_length(params.message) > 4096: return {"error":"invalid_room_message"}
	var kind := str(params.get("kind","talk"))
	if kind not in ["talk","shout","whisper"]: return {"error":"invalid_chat_kind"}
	if kind == "whisper" and whisper_group.is_empty() and (not params.get("target") is String or Text.java_length(params.target) > 25): return {"error":"invalid_whisper_target"}
	var command_room: Dictionary = {}; var command_member: Dictionary = {}
	if kind != "whisper" and (rooms.companions.commands.candidate(rooms.runtime.rooms[room],str(params.message)) or rooms.wired != null and rooms.wired.enabled and rooms.wired.runtime_host.active(room)):
		command_room = rooms.runtime.rooms[room]; command_member = rooms.runtime.membership[uid].duplicate()
		if command_room.get("mutating",false): return {"error":"room_mutation_busy"}
		command_room.mutating = true
	var started: Dictionary = await database.begin()
	if started.has("error"):
		if not command_room.is_empty(): command_room.mutating = false
		return {"error":"database_unavailable"}
	var result: Dictionary = await prepare(uid,peer,room,kind,params,command_fallback,internal_style,whisper_group)
	var current: bool = command_room.is_empty() or (is_same(rooms.runtime.rooms.get(room),command_room) and rooms.runtime.membership.get(uid,{}) == command_member)
	if result.has("error") or not valid_session(uid,peer,room) or not current:
		await database.rollback()
		if not command_room.is_empty(): command_room.mutating = false
		return result if result.has("error") else {"error":"room_connection_closed"}
	var commit: Dictionary = await database.commit()
	if not command_room.is_empty(): command_room.mutating = false
	var pet_entries: Array = result.get("_pet_commands",[]); result.erase("_pet_commands")
	var report_id := int(result.get("_moderation_ticket",0));result.erase("_moderation_ticket")
	var command_line := str(result.get("_command_line",""));result.erase("_command_line")
	var command_text := str(result.get("_command_text",""));result.erase("_command_text")
	var wired_frame: Dictionary = result.get("_wired_frame",{});result.erase("_wired_frame")
	var wired_context: Dictionary = result.get("_wired_context",{});result.erase("_wired_context")
	var wired_consumed := bool(result.get("_wired_consumed",false));result.erase("_wired_consumed")
	var pirate := bool(result.get("_pirate",false));result.erase("_pirate")
	var shadowed := bool(result.get("_shadowed",false));result.erase("_shadowed")
	if commit.has("error"):
		if not pet_entries.is_empty(): rooms.invalidate(room)
		return {"error":"database_commit_uncertain"}
	if not valid_session(uid,peer,room) or (not command_room.is_empty() and not is_same(rooms.runtime.rooms.get(room),command_room)):
		if not pet_entries.is_empty(): rooms.invalidate(room)
		return {"error":"room_connection_closed"}
	if not pet_entries.is_empty(): rooms.companions.commands.publish(command_room,pet_entries)
	if report_id > 0 and moderation != null:await moderation.created(report_id,0)
	if not valid_session(uid,peer,room):return {"error":"room_connection_closed"}
	if pirate:
		counters[uid] = int(counters.get(uid,0))+1
		return rooms.pirate.start(uid,peer,rooms.runtime.rooms[room])
	# Room.talk wakes the speaker and stops typing, including an accepted
	# empty/flood-muted message. Publish only after this authority's commit.
	if not command_fallback:
		rooms.runtime.set_idle(rooms.runtime.rooms[room],rooms.runtime.rooms[room].actors[uid],false)
		rooms.runtime.emit_room(room,"rooms.typing",{"userId":uid,"typing":false})
	if not command_line.is_empty():
		var command_result: Dictionary = await commands.execute(uid,peer,command_line,str(params.get("request","")))
		# Original CommandHandler returns false for an unknown alias or denied
		# permission. Room.talk then evaluates ordinary Wired keywords/chat.
		# Native infrastructure errors and unported handlers remain explicit.
		if command_result.get("error","") in ["unknown_chat_command","command_permission_denied"] or not command_result.has("error") and not command_result.get("handled",false):
			return await execute(uid,peer,params,true)
		if not command_result.has("error") and command_result.get("handled",false) and rooms.wired != null and rooms.wired.enabled:
			var member: Dictionary = rooms.runtime.membership.get(uid,{})
			var destination := int(member.get("room",0))
			if int(member.get("peer",0)) == peer and rooms.runtime.rooms.has(destination):
				var frame: Dictionary = rooms.wired.runtime_host.capture(destination,"SAY_COMMAND",rooms.runtime.rooms[destination].actors[uid],{"text":command_text})
				if not frame.is_empty():
					var context: Dictionary = await rooms.wired.runtime_host.context_data(frame)
					if not context.has("error"):rooms.wired.runtime_host.dispatch_frame(frame,context)
		return command_result
	if not wired_frame.is_empty() and rooms.wired != null and rooms.wired.enabled:rooms.wired.runtime_host.dispatch_frame(wired_frame,wired_context)
	if int(result.get("_flood_times",0)) > 0:
		muted_counts[uid] = int(result._flood_times); counters[uid] = 0
	result.erase("_flood_times")
	if wired_consumed:
		private_wired_echo(uid,peer,room,str(result.message))
		result.backend = "godot";return result
	if result.get("delivered",false):
		var actor: Dictionary = rooms.runtime.rooms[room].actors[uid]
		var people: Array = []
		for entry in result.people:
			var id := int(entry.id)
			if not rooms.runtime.rooms[room].actors.has(id) or str(entry.disabled) != "0" or str(entry.online) != "0": continue
			var person: Dictionary = rooms.runtime.rooms[room].actors[id]
			people.append({"id":id,"x":person.at.x,"y":person.at.y,"ignored":int(entry.ignored) != 0,"rights":int(entry.has_rights) != 0 or id == int(result.owner) or str(entry.acc_anyroomowner) == "1","see_whispers":str(entry.acc_see_whispers) == "1","see_tent":str(entry.acc_see_tentchat) == "1","shadowed":int(entry.get("shadowed",0))!=0,"see_shadowed":str(entry.get("acc_see_shadowbans","0"))=="1"})
		var tent: Variant = Tents.at(rooms.runtime.rooms[room].get("tent_items",[]),actor.at)
		var routes := Rules.recipients({"id":uid,"x":actor.at.x,"y":actor.at.y,"no_limit":result.no_limit},people,kind,int(result.target),int(result.distance),tent,whisper_group)
		if shadowed:
			var recipients := shadow_routes(routes,people,uid,kind)
			routes = recipients
		sequence += 1
		var payload := {"roomId":room,"messageId":sequence,"userId":uid,"name":actor.name,"message":result.message,"kind":kind,"emotion":int(result.emotion),"bubble":int(result.get("bubble",0))}
		if not result.get("_name_style",{}).is_empty():payload.nameStyle = result._name_style
		deliver(routes.normal,room,payload)
		if not shadowed and level_activity.is_valid():level_activity.call(uid,peer,"talked",{"text":str(result.message),"humans":rooms.runtime.rooms[room].actors.size()})
		if not routes.get("shadow_staff",[]).is_empty():
			var scoped := payload.duplicate();scoped.kind = "whisper";scoped.message = "[Shadow] "+str(payload.message);scoped.staffCopy = true
			deliver(routes.shadow_staff,room,scoped)
		if not routes.staff.is_empty():
			var staff := payload.duplicate(); staff.message = "To "+str(result.target_name)+": "+str(result.message); staff["staffCopy"] = true
			deliver(routes.staff,room,staff)
		if not routes.tent_staff.is_empty():
			var staff := payload.duplicate(); staff.message = "["+str(result.tent_prefix)+"] "+str(result.message); staff.kind = "whisper"; staff.staffCopy = true; staff.tentCopy = true
			deliver(routes.tent_staff,room,staff)
		if kind in ["talk","shout"] and not shadowed:
			rooms.companions.bots.butlers.hear(rooms.runtime.rooms[room],uid,str(params.message),Time.get_ticks_msec()/1000.0)
			rooms.companions.bots.visitors.hear(rooms.runtime.rooms[room],str(result.message))
			if plugin_social != null:await plugin_social.notify_mentions(uid,peer,room,str(result.message))
	for key in ["people","owner","distance","target","target_name","no_limit","tent_prefix","_name_style"]: result.erase(key)
	result["backend"] = "godot"
	return result

static func shadow_routes(routes: Dictionary,people: Array,uid: int,kind: String) -> Dictionary:
	var selected := {"normal":[],"staff":[],"tent_staff":[],"shadow_staff":[]}
	for person in people:
		var id := int(person.id)
		if routes.normal.has(id):
			if id==uid or person.shadowed:selected.normal.append(id)
			elif person.see_shadowed and kind!="whisper":selected.shadow_staff.append(id)
			elif person.see_shadowed and person.see_whispers:selected.staff.append(id)
		elif routes.staff.has(id) and person.see_shadowed:selected.staff.append(id)
		elif routes.tent_staff.has(id) and person.see_shadowed:selected.tent_staff.append(id)
	return selected

func private_wired_echo(uid: int,peer: int,room: int,message: String,bubble := 0) -> void:
	if not valid_session(uid,peer,room):return
	var selected := int(rooms.chat_bubbles.selected.get(uid,0))
	if selected != 0 and rooms.chat_bubbles.get_style(bubble).get("overridable",true):bubble = selected
	sequence += 1
	event.emit([peer],"chat.message",{"roomId":room,"messageId":sequence,"userId":uid,"name":str(rooms.runtime.rooms[room].actors[uid].name),"message":message,"kind":"whisper","emotion":0,"bubble":bubble})

func deliver(ids: Array, room: int, payload: Dictionary) -> void:
	var peers: Array = []
	for uid in ids:
		if not rooms.runtime.rooms[room].actors.has(uid): continue
		var peer := int(rooms.runtime.rooms[room].actors[uid].peer)
		if valid_session(int(uid),peer,room): peers.append(peer)
	if not peers.is_empty(): event.emit(peers,"chat.message",payload)

func prepare(uid: int, peer: int, room: int, kind: String, params: Dictionary, command_fallback := false, internal_style := false, whisper_group: Array = []) -> Dictionary:
	var account: Dictionary = await social.accounts([uid],true)
	if account.has("error"): return account
	var error: String = social.account_error(account.rows,uid)
	if not error.is_empty(): return {"error":error}
	var user: Dictionary = account.rows[0]; var stamp := int(clock_seconds.call())
	if int(user.mute_end_timestamp) > stamp: return {"error":"account_muted","seconds":int(user.mute_end_timestamp)-stamp}
	var selected: Dictionary = await rooms.chat_bubbles.selection(uid,null if internal_style else params.get("bubble"))
	if selected.has("error"):return selected
	if internal_style and int(selected.bubble) == 0:
		selected = await rooms.chat_bubbles.selection(uid,params.get("bubble"))
		if selected.has("error"):return selected
	var metadata: Dictionary = await database.query("SELECT r.owner_id,r.guild_id,r.users,r.chat_hearing_distance,r.chat_protection FROM rooms r WHERE r.id=%d FOR UPDATE" % room)
	if metadata.has("error"): return {"error":"database_unavailable"}
	if metadata.rows.is_empty(): return {"error":"room_not_found"}
	var info: Dictionary = metadata.rows[0]
	if int(info.users) != 0: return {"error":"room_owned_by_legacy_service"}
	var group_rights := false
	if int(info.guild_id) != 0:
		if rooms.groups == null or not rooms.groups.enabled:return {"error":"room_group_chat_pending"}
		var shared: Dictionary = await rooms.groups.rights(int(info.guild_id),uid)
		if shared.has("error"):return shared
		group_rights = bool(shared.allowed)
	var settings: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('save.room.chats','hotel.chat.max.length','room.chat.delay','flood.with.rights','hotel.flood.mute.time','hotel.wordfilter.enabled','hotel.wordfilter.rooms','hotel.wordfilter.normalise','easter_eggs.enabled')")
	var permission: Dictionary = await database.query("SELECT acc_anyroomowner,acc_chat_no_flood,acc_chat_no_limit,acc_chat_no_filter,acc_nomute FROM permissions WHERE id=%d" % int(user.rank))
	var right: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1" % [room,uid])
	var subscription: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,stamp])
	if settings.has("error") or permission.has("error") or right.has("error") or subscription.has("error"): return {"error":"database_unavailable"}
	var config := {"save.room.chats":"0","hotel.chat.max.length":"100","room.chat.delay":"0","flood.with.rights":"0","hotel.flood.mute.time":"30","hotel.wordfilter.enabled":"1","hotel.wordfilter.rooms":"1","hotel.wordfilter.normalise":"1","easter_eggs.enabled":"0"}
	for setting in settings.rows: config[str(setting.key)] = str(setting.value)
	var role: Dictionary = permission.rows[0] if not permission.rows.is_empty() else {}
	var local_mutes: Dictionary = rooms.runtime.rooms[room].get("wiredRoomMutes",{})
	if int(local_mutes.get(uid,0)) > stamp and not group_rights and int(info.owner_id) != uid and str(role.get("acc_anyroomowner","0")) != "1" and right.rows.is_empty():return {"error":"room_muted"}
	if rooms.runtime.rooms[room].get("chat_muted",false) and not group_rights and int(info.owner_id) != uid and str(role.get("acc_anyroomowner","0")) != "1" and right.rows.is_empty() and str(role.get("acc_nomute","0")) != "1":return {"error":"room_muted"}
	var target := 0; var target_name := ""
	if kind == "whisper" and not whisper_group.is_empty():
		target_name = "Group Whisper"
	elif kind == "whisper":
		for actor in rooms.runtime.rooms[room].actors.values():
			if str(actor.name).nocasecmp_to(str(params.target)) == 0: target = int(actor.id); target_name = str(actor.name); break
		if target == 0: return {"error":"whisper_target_not_in_room"}
	var words: Dictionary = await database.query("SELECT w.key,w.replacement,w.report,w.hide FROM wordfilter w ORDER BY w.key")
	var local: Dictionary = await database.query("SELECT word FROM room_wordfilter WHERE room_id=%d ORDER BY word" % room)
	if words.has("error") or local.has("error"): return {"error":"database_unavailable"}
	var bypass: bool = config["hotel.wordfilter.enabled"] != "1" or config["hotel.wordfilter.rooms"] != "1" or str(role.get("acc_chat_no_filter","0")) == "1"
	var filtered := Rules.filtered(str(params.message),words.rows,config["hotel.wordfilter.normalise"] == "1",not subscription.rows.is_empty(),bypass)
	if filtered.get("error") == "moderation_report_pending" and moderation != null and moderation.enabled:
		var report: Dictionary = await moderation.stage_filter_report(uid,str(params.message))
		if report.has("error"):return report
		if config["save.room.chats"] == "1":
			if Text.java_length(str(params.message)) > 255:return {"error":"room_message_storage_limit"}
			var report_log: Dictionary = await database.query("INSERT INTO chatlogs_room(room_id,user_from_id,user_to_id,message,timestamp) VALUES(%d,%d,%d,%s,%d)" % [room,uid,target,Mysql.sql_text(str(params.message)),stamp])
			if report_log.has("error"):return {"error":"database_unavailable"}
		return {"delivered":false,"hidden":true,"muted":report.get("muted",false),"_moderation_ticket":int(report.ticketId)}
	if filtered.has("error"): return filtered
	var message := str(filtered.text)
	if Text.java_length(message) > int(config["hotel.chat.max.length"]): return {"error":"room_message_too_long"}
	if config["save.room.chats"] == "1" and Text.java_length(str(params.message)) > 255: return {"error":"room_message_storage_limit"}
	var now := int(social.clock_millis.call())
	if not command_fallback:
		if config["room.chat.delay"] == "1" and social.last_chat.has(uid) and now-int(social.last_chat[uid]) < 750:return {"error":"room_message_rate_limited"}
		social.last_chat[uid] = now
	if not command_fallback and kind != "whisper" and str(params.message).begins_with(":") and str(params.message).length() > 1 and str(params.message)[1].to_lower() in "abcdefghijklmnopqrstuvwxyz":
		if commands != null and moderation != null and moderation.enabled:
			var command_text := message if str(role.get("acc_chat_no_filter","0")) == "1" else Rules.room_filter(message,local.rows.map(func(row):return str(row.word)))
			return {"delivered":false,"_command_line":str(params.message),"_command_text":command_text}
		return {"error":"chat_command_authority_pending"}
	if config["easter_eggs.enabled"] == "1" and message.to_lower() == "i am a pirate":
		if config["save.room.chats"] == "1":
			var logged: Dictionary = await database.query("INSERT INTO chatlogs_room(room_id,user_from_id,user_to_id,message,timestamp) VALUES(%d,%d,%d,%s,%d)" % [room,uid,target,Mysql.sql_text(str(params.message)),stamp])
			if logged.has("error"):return {"error":"database_unavailable"}
		return {"delivered":false,"_pirate":true}
	var has_rights: bool = int(info.owner_id) == uid or str(role.get("acc_anyroomowner","0")) == "1" or not right.rows.is_empty() or group_rights
	if str(role.get("acc_chat_no_filter","0")) != "1": message = Rules.room_filter(message,local.rows.map(func(row):return str(row.word)))
	var shadowed := false
	if shadow_bans!=null:
		var status: Dictionary = await shadow_bans.status(uid)
		if status.has("error"):return status
		shadowed = bool(status.active)
	var pet_entries: Array = []
	if not shadowed and kind != "whisper" and not message.is_empty() and rooms.companions.commands.candidate(rooms.runtime.rooms[room],str(params.message)):
		var commands: Dictionary = await rooms.companions.commands.stage(rooms.runtime.rooms[room],uid,str(params.message))
		if commands.has("error"): return commands
		pet_entries = commands.entries
	var wired_frame: Dictionary = {};var wired_context: Dictionary = {};var wired_consumed := false
	if not shadowed and kind != "whisper" and not message.is_empty() and rooms.wired != null and rooms.wired.enabled:
		wired_frame = rooms.wired.runtime_host.capture(room,"SAY_SOMETHING",rooms.runtime.rooms[room].actors[uid],{"text":message})
		if not wired_frame.is_empty():
			wired_context = await rooms.wired.runtime_host.context_data(wired_frame)
			if wired_context.has("error"):return wired_context
			var preview: Dictionary = rooms.wired.runtime_host.preview(wired_frame,wired_context)
			if preview.has("error"):return preview
			wired_consumed = bool(preview.matched)
	var flood := false
	var flood_times := 0
	if not wired_consumed and not message.is_empty() and str(role.get("acc_chat_no_flood","0")) != "1":
		counters[uid] = int(counters.get(uid,0))+1
		var threshold := 3+int(info.chat_protection)
		if int(info.chat_protection) in [0,1,2] and int(counters[uid]) > threshold and (config["flood.with.rights"] == "1" or not has_rights):
			var times := int(muted_counts.get(uid,0))+1
			var duration := Rules.flood_duration(int(config["hotel.flood.mute.time"]),times)
			if duration <= 0 or duration > 2147483647-stamp: return {"error":"invalid_flood_configuration"}
			var mute: Dictionary = await database.query("UPDATE users_settings SET mute_end_timestamp=%d WHERE user_id=%d" % [stamp+duration,uid])
			if mute.has("error"): return {"error":"database_unavailable"}
			flood_times = times; flood = true
	var log: Dictionary = {}
	if config["save.room.chats"] == "1":
		log = await database.query("INSERT INTO chatlogs_room(room_id,user_from_id,user_to_id,message,timestamp) VALUES(%d,%d,%d,%s,%d)" % [room,uid,target,Mysql.sql_text(str(params.message)),stamp])
		if log.has("error"): return {"error":"database_unavailable"}
	if wired_consumed:return {"delivered":true,"message":message,"_wired_consumed":true,"_wired_frame":wired_frame,"_wired_context":wired_context,"_pet_commands":pet_entries}
	if message.is_empty() or flood: return {"delivered":false,"hidden":bool(filtered.hidden),"muted":flood,"_flood_times":flood_times,"_pet_commands":pet_entries,"_wired_frame":wired_frame,"_wired_context":wired_context}
	if not valid_session(uid,peer,room): return {"error":"room_connection_closed"}
	var ids: Array[String] = []
	for id in rooms.runtime.rooms[room].actors: ids.append(str(int(id)))
	var shadow_columns := ",p.acc_see_shadowbans,(%s) AS shadowed" % preload("res://p16_shadow_bans.gd").expression() if shadowed else ""
	var shadow_join := " LEFT JOIN users_settings s ON s.user_id=u.id" if shadowed else ""
	var people: Dictionary = await database.query("SELECT u.id,u.disabled,u.online,p.acc_anyroomowner,p.acc_see_whispers,p.acc_see_tentchat,EXISTS(SELECT 1 FROM room_rights rr WHERE rr.room_id=%d AND rr.user_id=u.id) AS has_rights,EXISTS(SELECT 1 FROM users_ignored ig WHERE ig.user_id=u.id AND ig.target_id=%d) AS ignored%s FROM users u LEFT JOIN permissions p ON p.id=u.rank%s WHERE u.id IN (%s) ORDER BY u.id" % [room,uid,shadow_columns,shadow_join,",".join(ids)])
	if people.has("error"): return {"error":"database_unavailable"}
	if int(info.guild_id) > 0:
		for person in people.rows:
			var shared: Dictionary = await rooms.groups.rights(int(info.guild_id),int(person.id))
			if shared.has("error"):return shared
			if shared.allowed:person.has_rights = 1
	var tent_prefix := "hotel.room.tent.prefix"
	if people.rows.any(func(person):return str(person.acc_see_tentchat) == "1"):
		var text: Dictionary = await database.query("SELECT value FROM emulator_texts WHERE `key`='hotel.room.tent.prefix' LIMIT 1")
		if text.has("error"): return {"error":"database_unavailable"}
		if not text.rows.is_empty(): tent_prefix = str(text.rows[0].value)
	var formatted: Dictionary = await level_chat_style.call(uid,peer) if level_chat_style.is_valid() else {}
	return {"delivered":true,"message":Rules.trim_end(message),"emotion":Rules.emotion(str(params.message)),"bubble":int(selected.bubble),"people":people.rows,"owner":int(info.owner_id),"target":target,"target_name":target_name,"distance":int(info.chat_hearing_distance),"no_limit":str(role.get("acc_chat_no_limit","0")) == "1","tent_prefix":tent_prefix,"_pet_commands":pet_entries,"_wired_frame":wired_frame,"_wired_context":wired_context,"_name_style":formatted,"_shadowed":shadowed}
