extends RefCounted
## Native support authority. Original rows keep their identities; scope and
## optimistic revisions are separate. Notifications follow confirmed COMMIT.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
signal event(recipients: Array,topic: String,payload: Dictionary)
var ticket_whisper: Callable
var database;var rooms;var social
var enabled := false
var clock: Callable = func():return int(Time.get_unix_time_from_system())
var kick_user: Callable
var groups
var next_automatic_check := 0
func _init(connection,authority,messenger,active := false):database = connection;rooms = authority;social = messenger;enabled = active
func now() -> int:return int(clock.call())
func automatic_due() -> bool:return enabled and now() >= next_automatic_check
func automatic() -> void:
	next_automatic_check = now()+1
	var due: Dictionary = await database.query("SELECT t.id,t.sender_id,t.reported_id FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id WHERE n.server_scope=%s AND n.auto_due>0 AND n.auto_due<=%d AND t.state=1 ORDER BY t.id LIMIT 16" % [Mysql.sql_text(rooms.scope),now()])
	if due.has("error"):return
	for entry in due.rows:
		if (await database.begin()).has("error"):return
		var ids: Array = [int(entry.sender_id),int(entry.reported_id)];ids.sort()
		for id in ids:await account(int(id),true)
		var found: Dictionary = await database.query("SELECT t.*,n.auto_due,c.action,c.auto_reply FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id JOIN support_cfh_topics c ON c.id=t.category WHERE t.id=%d AND n.server_scope=%s FOR UPDATE" % [int(entry.id),Mysql.sql_text(rooms.scope)])
		if found.has("error") or found.rows.is_empty():await database.rollback();continue
		var current: Dictionary = found.rows[0]
		if int(current.state) != 1 or int(current.auto_due) == 0 or int(current.auto_due) > now():await database.rollback();continue
		var success := true
		if str(current.action) == "auto_ignore" and int(current.sender_id) != int(current.reported_id):
			var ignored: Dictionary = await database.query("SELECT 1 FROM users_ignored WHERE user_id=%d AND target_id=%d LIMIT 1" % [int(current.sender_id),int(current.reported_id)])
			success = not ignored.has("error")
			if success and ignored.rows.is_empty():success = await write("INSERT INTO users_ignored(user_id,target_id) VALUES(%d,%d)" % [int(current.sender_id),int(current.reported_id)])
		if not success or not await write("UPDATE support_tickets SET state=0 WHERE id=%d" % int(current.id)) or not await write("UPDATE world_native_support SET revision=revision+1,close_reason=3,auto_due=0 WHERE ticket_id=%d" % int(current.id)) or not await audit(0,int(current.reported_id),int(current.id),"automatic.close"):
			await database.rollback();continue
		if (await database.commit()).has("error"):continue
		await changed(int(current.id),int(current.sender_id))
		var recipient: int = social.peer(int(current.sender_id))
		if recipient > 0:event.emit([recipient],"moderation.alert",{"message":str(current.auto_reply),"effect":"ALERT"})
func abort(code := "database_unavailable") -> Dictionary:await database.rollback();return {"error":code}
func write(sql: String) -> bool:return not (await database.query(sql)).has("error")
func account(uid: int,lock := false,include_permissions := true) -> Dictionary:
	var columns := "p.acc_supporttool,p.acc_ambassador,p.acc_unkickable,p.acc_modtool_ticket_q,p.acc_modtool_user_logs,p.acc_modtool_user_alert,p.acc_modtool_user_kick,p.acc_modtool_user_ban,p.acc_modtool_room_info,p.acc_modtool_room_logs,p.acc_helper_use_guide_tool,p.acc_helper_give_guide_tours,p.acc_helper_judge_chat_reviews," if include_permissions else ""
	var permission_join := " LEFT JOIN permissions p ON p.id=u.rank" if include_permissions else ""
	var found: Dictionary = await database.query("SELECT %su.id AS uid,u.username,u.rank,u.online,u.disabled,u.ip_current,u.machine_id FROM users u%s WHERE u.id=%d%s" % [columns,permission_join,uid," FOR UPDATE OF u" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or str(found.rows[0].disabled) != "0":return {"error":"account_unavailable"}
	if str(found.rows[0].online) != "0":return {"error":"account_owned_by_legacy_service"}
	return found.rows[0]
static func staff(user: Dictionary) -> bool:return str(user.get("acc_supporttool","0")) == "1"
static func valid_text(value: Variant,limit: int) -> bool:return value is String and not value.strip_edges().is_empty() and Text.java_length(value) <= limit and not value.to_utf8_buffer().has(0)
func audit(uid: int,target: int,ticket: int,action: String,reason := "") -> bool:
	return await write("INSERT INTO world_native_moderation_log(server_scope,actor_id,target_id,ticket_id,action,reason,created_at) VALUES(%s,%d,%d,%d,%s,%s,%d)" % [Mysql.sql_text(rooms.scope),uid,target,ticket,Mysql.sql_text(action),Mysql.sql_text(reason),now()])
func stage_filter_report(uid: int,message: String) -> Dictionary:
	if not enabled:return {"error":"moderation_report_pending"}
	var inserted: Dictionary = await database.query("INSERT INTO support_tickets(state,type,timestamp,sender_id,reported_id,room_id,mod_id,issue,category,group_id,thread_id,comment_id,photo_item_id) VALUES(1,3,%d,0,%d,0,0,%s,1,-1,-1,-1,-1)" % [now(),uid,Mysql.sql_text(Text.java_cut(message,500))])
	if inserted.has("error"):return {"error":"database_unavailable"}
	var id := int(inserted.insert_id)
	if not await write("INSERT INTO world_native_support(ticket_id,server_scope) VALUES(%d,%s)" % [id,Mysql.sql_text(rooms.scope)]) or not await audit(0,uid,id,"wordfilter.report",Text.java_cut(message,500)):return {"error":"database_unavailable"}
	var settings: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.wordfilter.automute'")
	if settings.has("error"):return {"error":"database_unavailable"}
	var duration := 0 if settings.rows.is_empty() else maxi(0,int(settings.rows[0].value))
	var muted := await stage_filter_mute(uid,duration)
	return muted if muted.has("error") else {"ticketId":id,"muted":duration > 0}
func stage_filter_mute(uid: int,duration: int) -> Dictionary:
	if not enabled:return {"error":"moderation_side_effect_pending"}
	if duration <= 0:return {"unchanged":true}
	var settings: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if settings.has("error") or settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
	return {"success":true} if await write("UPDATE users_settings SET mute_end_timestamp=%d WHERE user_id=%d" % [mini(2147483647,now()+duration),uid]) else {"error":"database_unavailable"}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_moderation_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_moderation_session_required"}
	var user := await account(uid)
	if user.has("error"):return user
	if method == "moderation.status":return {"backend":"godot","staff":staff(user),"ambassador":str(user.get("acc_ambassador","0")) == "1"}
	if method == "moderation.topics":
		var topics: Dictionary = await database.query("SELECT id,category_id,name_external,action,auto_reply FROM support_cfh_topics ORDER BY category_id,id")
		var categories: Dictionary = await database.query("SELECT id,name_external FROM support_cfh_categories ORDER BY id")
		return {"error":"database_unavailable"} if topics.has("error") or categories.has("error") else {"backend":"godot","topics":topics.rows,"categories":categories.rows}
	if method == "moderation.report":return await report(uid,peer,params)
	if method == "moderation.sanctions.mine":return await sanctions(uid)
	if method == "moderation.tickets.mine":return await tickets(uid,false)
	if method in ["moderation.ambassador.alert","moderation.ambassador.visit"]:return await ambassador(uid,peer,user,method,params)
	if not staff(user):return {"error":"moderator_required"}
	if method == "moderation.tickets":return await tickets(uid,true)
	if method in ["moderation.ticket.pick","moderation.ticket.release","moderation.ticket.close","moderation.ticket.topic","moderation.ticket.default"]:return await ticket_change(uid,peer,method,params)
	if method == "moderation.room.alert":return await room_alert(uid,peer,params)
	if method == "moderation.user":return await user_info(params)
	if method == "moderation.logs":return await logs(params)
	if method == "moderation.ticket.logs":return await ticket_logs(params)
	if method == "moderation.room":return await room_info(params)
	if method == "moderation.visits":return await visits(params)
	if method == "moderation.room.action":return await room_action(uid,peer,params)
	if method in ["moderation.alert","moderation.kick","moderation.warn","moderation.sanction","moderation.unban"]:return await action(uid,peer,method,params)
	return {"error":"unknown_moderation_method"}
func ambassador(uid: int,peer: int,user: Dictionary,method: String,params: Dictionary) -> Dictionary:
	if str(user.get("acc_ambassador","0")) != "1":return {"error":"ambassador_required"}
	if method == "moderation.ambassador.visit":
		if not valid_text(params.get("username"),25):return {"error":"invalid_moderation_target"}
		var found: Dictionary = await database.query("SELECT id FROM users WHERE username=%s LIMIT 1" % Mysql.sql_text(params.username))
		if found.has("error"):return {"error":"database_unavailable"}
		if found.rows.is_empty() or social.peer(int(found.rows[0].id)) <= 0:return {"error":"moderation_target_offline"}
		var room := int(rooms.runtime.membership.get(int(found.rows[0].id),{}).get("room",0))
		return {"backend":"godot","roomId":room} if room > 0 else {"error":"moderation_target_not_in_room"}
	if not Rules.integer(params.get("userId")):return {"error":"invalid_moderation_target"}
	var target := int(params.userId);var room := int(rooms.runtime.membership.get(uid,{}).get("room",0))
	if room <= 0 or not rooms.runtime.rooms.get(room,{}).get("actors",{}).has(target):return {"error":"reported_user_not_in_room"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var current := await account(uid,true)
	if current.has("error") or str(current.get("acc_ambassador","0")) != "1":return await abort("ambassador_required")
	if not await audit(uid,target,0,method) or social.peer(uid) != peer:return await abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var receiver: int = social.peer(target)
	if receiver > 0:event.emit([receiver],"moderation.alert",{"message":"Un embajador te recuerda respetar las normas de convivencia del hotel.","effect":"AMBASSADOR"})
	return {"backend":"godot","success":true}
func sanctions(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,sanction_level,probation_timestamp,reason,trade_locked_until,is_muted,mute_duration FROM sanctions WHERE habbo_id=%d ORDER BY id DESC LIMIT 50" % uid)
	return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","sanctions":found.rows}
func tickets(uid: int,all_users: bool) -> Dictionary:
	var found: Dictionary = await database.query("SELECT t.*,n.revision,n.close_reason FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id WHERE n.server_scope=%s AND %s ORDER BY t.id DESC LIMIT 100" % [Mysql.sql_text(rooms.scope),"t.state<>0" if all_users else "t.sender_id=%d" % uid])
	if found.has("error"):return {"error":"database_unavailable"}
	var ids: Array[String] = []
	for entry in found.rows:
		for key in ["sender_id","reported_id","mod_id"]:
			var id := str(int(entry[key]))
			if not ids.has(id):ids.append(id)
	if not ids.is_empty():
		var users: Dictionary = await database.query("SELECT id,username FROM users WHERE id IN (%s)" % ",".join(ids))
		if users.has("error"):return {"error":"database_unavailable"}
		var names := {}
		for user in users.rows:names[int(user.id)] = str(user.username)
		for entry in found.rows:
			for key in {"senderName":"sender_id","reportedName":"reported_id","moderatorName":"mod_id"}:entry[key] = str(names.get(int(entry[{"senderName":"sender_id","reportedName":"reported_id","moderatorName":"mod_id"}[key]]),""))
	return {"backend":"godot","tickets":found.rows}
func report(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not valid_text(params.get("message"),500) or not Rules.integer(params.get("topicId")):return {"error":"invalid_report"}
	var kind := str(params.get("kind","user"));var room := int(rooms.runtime.membership.get(uid,{}).get("room",0));var target: Variant = params.get("userId",0)
	if kind not in ["user","room","private","thread","comment","photo"] or not Rules.integer(target) or int(target) < 0:return {"error":"invalid_report"}
	if kind in ["user","room","photo"] and room <= 0:return {"error":"report_room_session_required"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	var mute: Dictionary = await database.query("SELECT mute_end_timestamp FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if mute.has("error") or mute.rows.size() != 1:return await abort("account_settings_unavailable")
	if int(mute.rows[0].mute_end_timestamp) > now():return await abort("account_muted")
	var topic: Dictionary = await database.query("SELECT id,action,auto_reply FROM support_cfh_topics WHERE id=%d" % int(params.topicId))
	if topic.has("error"):return await abort()
	if topic.rows.is_empty():return await abort("invalid_report_topic")
	var existing: Dictionary = await database.query("SELECT id,state FROM support_tickets WHERE sender_id=%d AND state IN (1,2) ORDER BY id LIMIT 1 FOR UPDATE" % uid)
	if existing.has("error"):return await abort()
	if not existing.rows.is_empty():await database.rollback();return {"backend":"godot","existing":true,"ticketId":int(existing.rows[0].id)}
	var report_type := 1;var group_id := -1;var thread_id := -1;var comment_id := -1;var photo_id := -1
	if kind == "room":
		var owner: Dictionary = await database.query("SELECT owner_id FROM rooms WHERE id=%d" % room)
		if owner.has("error") or owner.rows.is_empty():return await abort("report_room_not_found")
		target = int(owner.rows[0].owner_id);report_type = 7
	elif kind == "user":
		if int(target) == uid or not rooms.runtime.rooms.get(room,{}).get("actors",{}).has(int(target)):return await abort("reported_user_not_in_room")
	elif kind == "private":
		if int(target) <= 0 or int(target) == uid:return await abort("invalid_moderation_target")
		var messages: Dictionary = await database.query("SELECT id FROM chatlogs_private WHERE (user_from_id=%d AND user_to_id=%d) OR (user_from_id=%d AND user_to_id=%d) ORDER BY timestamp DESC LIMIT 1" % [uid,int(target),int(target),uid])
		if messages.has("error"):return await abort()
		if messages.rows.is_empty():return await abort("report_conversation_not_found")
		room = 0;report_type = 6
	elif kind in ["thread","comment"]:
		if not Rules.integer(params.get("groupId")) or not Rules.integer(params.get("threadId")) or groups == null:return await abort("invalid_report_forum")
		group_id = int(params.groupId);thread_id = int(params.threadId)
		var access: Dictionary = await groups.forums.context(uid,group_id)
		if access.has("error"):return await abort(str(access.error))
		var thread: Dictionary = await groups.forums.thread_row(group_id,thread_id)
		if thread.has("error") or not groups.forums.visible(int(thread.get("state",20)),access):return await abort("report_thread_not_found")
		target = int(thread.opener_id);room = 0;report_type = 11
		if kind == "comment":
			if not Rules.integer(params.get("commentId")):return await abort("invalid_report_comment")
			comment_id = int(params.commentId)
			var comment: Dictionary = await database.query("SELECT user_id,state FROM guilds_forums_comments WHERE id=%d AND thread_id=%d" % [comment_id,thread_id])
			if comment.has("error"):return await abort()
			if comment.rows.is_empty() or not groups.forums.visible(int(comment.rows[0].state),access):return await abort("report_comment_not_found")
			target = int(comment.rows[0].user_id)
	elif kind == "photo":
		if not Rules.integer(params.get("itemId")):return await abort("invalid_report_photo")
		photo_id = int(params.itemId)
		var item: Dictionary = await database.query("SELECT i.user_id FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d AND b.interaction_type='external_image'" % [photo_id,room])
		if item.has("error"):return await abort()
		if item.rows.is_empty():return await abort("report_photo_not_found")
		target = int(item.rows[0].user_id);report_type = 14
	var reported := await account(int(target),true)
	if reported.has("error"):return await abort(str(reported.error))
	var inserted: Dictionary = await database.query("INSERT INTO support_tickets(state,type,timestamp,sender_id,reported_id,room_id,mod_id,issue,category,group_id,thread_id,comment_id,photo_item_id) VALUES(1,%d,%d,%d,%d,%d,0,%s,%d,%d,%d,%d,%d)" % [report_type,now(),uid,int(target),room,Mysql.sql_text(params.message),int(params.topicId),group_id,thread_id,comment_id,photo_id])
	if inserted.has("error"):return await abort()
	var id := int(inserted.insert_id);var auto_due := now()+30 if str(topic.rows[0].action) != "mods" else 0
	if not await write("INSERT INTO world_native_support(ticket_id,server_scope,auto_due) VALUES(%d,%s,%d)" % [id,Mysql.sql_text(rooms.scope),auto_due]) or not await write("UPDATE users_settings SET cfh_send=cfh_send+1 WHERE user_id=%d" % uid) or not await audit(uid,int(target),id,"report",params.message):return await abort()
	if social.peer(uid) != peer:return await abort("native_moderation_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	await created(id,uid,str(user.username))
	return {"backend":"godot","created":true,"ticketId":id,"revision":0,"reply":str(topic.rows[0].auto_reply)}
func ticket_change(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("ticketId")) or not Rules.integer(params.get("revision")):return {"error":"invalid_support_ticket"}
	var target := 0;var target_user := {}
	if method == "moderation.ticket.default":
		var preview: Dictionary = await database.query("SELECT t.reported_id FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id WHERE t.id=%d AND n.server_scope=%s" % [int(params.ticketId),Mysql.sql_text(rooms.scope)])
		if preview.has("error"):return {"error":"database_unavailable"}
		if preview.rows.is_empty():return {"error":"support_ticket_not_found"}
		target = int(preview.rows[0].reported_id)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	if target > 0:
		var ids: Array = [uid]
		if target != uid:ids.append(target)
		ids.sort()
		for account_id in ids:
			var locked := await account(int(account_id),true)
			if locked.has("error"):return await abort(str(locked.error))
			if int(account_id) == target:target_user = locked
	var user := await account(uid,true)
	if user.has("error") or not staff(user):return await abort("moderator_required")
	var found: Dictionary = await database.query("SELECT t.*,n.revision,n.server_scope FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id WHERE t.id=%d FOR UPDATE" % int(params.ticketId))
	if found.has("error"):return await abort()
	if found.rows.is_empty() or str(found.rows[0].server_scope) != rooms.scope:return await abort("support_ticket_not_found")
	var current: Dictionary = found.rows[0];var id := int(current.id)
	if int(current.revision) != int(params.revision):return await abort("support_revision_conflict")
	if int(current.state) == 0:return await abort("support_ticket_closed")
	var sql := "";var close_reason := 0;var punishment := {}
	match method:
		"moderation.ticket.pick":
			if int(current.state) == 2:return await abort("support_ticket_already_picked")
			sql = "UPDATE support_tickets SET state=2,mod_id=%d WHERE id=%d" % [uid,id]
		"moderation.ticket.release":
			if int(current.mod_id) != uid:return await abort("support_ticket_owner_required")
			sql = "UPDATE support_tickets SET state=1,mod_id=0 WHERE id=%d" % id
		"moderation.ticket.close":
			if int(current.mod_id) != uid:return await abort("support_ticket_owner_required")
			if not Rules.integer(params.get("outcome")) or int(params.outcome) not in [1,2,3]:return await abort("invalid_ticket_outcome")
			close_reason = int(params.outcome);sql = "UPDATE support_tickets SET state=0 WHERE id=%d" % id
		"moderation.ticket.topic":
			if not Rules.integer(params.get("topicId")):return await abort("invalid_report_topic")
			var topic: Dictionary = await database.query("SELECT id FROM support_cfh_topics WHERE id=%d" % int(params.topicId))
			if topic.has("error") or topic.rows.is_empty():return await abort("invalid_report_topic")
			sql = "UPDATE support_tickets SET category=%d WHERE id=%d" % [int(params.topicId),id]
		"moderation.ticket.default":
			if int(current.mod_id) != uid:return await abort("support_ticket_owner_required")
			if target != int(current.reported_id) or target_user.is_empty():return await abort("support_revision_conflict")
			if int(user.rank) < int(target_user.rank):return await abort("moderation_rank_protected")
			var topic: Variant = params.get("topicId",int(current.category))
			if not Rules.integer(topic):return await abort("invalid_report_topic")
			punishment = await preload("res://moderation_sanctions.gd").new(self).preset(uid,target,target_user,int(topic))
			if punishment.has("error"):return await abort(str(punishment.error))
			close_reason = 3;sql = "UPDATE support_tickets SET state=0,category=%d WHERE id=%d" % [int(topic),id]
	if not await write(sql) or not await write("UPDATE world_native_support SET revision=revision+1,close_reason=%d,auto_due=0 WHERE ticket_id=%d" % [close_reason,id]) or not await audit(uid,int(current.reported_id),id,method):return await abort()
	if social.peer(uid) != peer:return await abort("native_moderation_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if punishment.get("disconnect",false) and social.peer(target) > 0:event.emit([social.peer(target)],"moderation.disconnect",{"reason":"account_banned"})
	await changed(id,int(current.sender_id));return {"backend":"godot","success":true,"ticketId":id,"revision":int(current.revision)+1}
func room_alert(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not valid_text(params.get("message"),500):return {"error":"invalid_moderation_action"}
	var room := int(rooms.runtime.membership.get(uid,{}).get("room",0))
	if room <= 0:return {"error":"room_session_required"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error") or not staff(user):return await abort("moderator_required")
	if not await audit(uid,0,0,"moderation.room.alert",params.message):return await abort()
	if social.peer(uid) != peer:return await abort("native_moderation_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	rooms.runtime.emit_room(room,"moderation.alert",{"message":params.message,"effect":"ALERT"});return {"backend":"godot","success":true}
func changed(id: int,sender: int) -> void:
	var recipients: Array = []
	for uid in social.sessions:
		var user := await account(int(uid))
		if int(uid) == sender or staff(user):recipients.append(social.peer(int(uid)))
	if not recipients.is_empty():event.emit(recipients,"moderation.changed",{"ticketId":id})
func created(id: int,sender: int,name: String = "") -> void:
	await changed(id,sender)
	if not ticket_whisper.is_valid():return
	var present: PackedStringArray = []
	for uid in rooms.runtime.membership:
		if int(uid)>0 and social.peer(int(uid))>0:present.append(str(int(uid)))
	if present.is_empty():return
	var eligible: Dictionary = await database.query("SELECT u.id FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id IN (%s) AND u.disabled='0' AND u.online='0' AND p.acc_ticket_alert='1' ORDER BY u.id" % ",".join(present))
	if eligible.has("error") or eligible.rows.is_empty():return
	if name.is_empty() and sender>0:
		var source := await account(sender,false,false)
		name = str(source.get("username",""))
	var copy: Dictionary = await database.query("SELECT value FROM emulator_texts WHERE `key`='ticketalert.message' LIMIT 1")
	if copy.has("error"):return
	var description := str(copy.rows[0].value) if not copy.rows.is_empty() else "El jugador %username% necesita ayuda. Revisa los reportes."
	var message := description.replace("%username%",name if not name.is_empty() else "Auto-Mod")
	for row in eligible.rows:
		var uid := int(row.id);var member: Dictionary = rooms.runtime.membership.get(uid,{})
		var peer: int = social.peer(uid)
		if peer>0 and int(member.get("peer",0))==peer:ticket_whisper.call(uid,peer,int(member.room),message,34)
func user_info(params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("userId")):return {"error":"invalid_moderation_target"}
	var found: Dictionary = await database.query("SELECT u.id,u.username,u.rank,u.look,u.motto,u.account_created,u.last_online,CASE WHEN p.acc_hide_mail='1' THEN '' ELSE u.mail END AS mail,p.rank_name,COALESCE(s.cfh_send,0) AS reports,COALESCE(s.cfh_abusive,0) AS abusive,COALESCE(s.cfh_warnings,0) AS warnings,COALESCE(s.tradelock_amount,0) AS tradeLocks,(SELECT COUNT(*) FROM bans b WHERE b.user_id=u.id) AS bans FROM users u LEFT JOIN users_settings s ON s.user_id=u.id LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d ORDER BY s.id LIMIT 1" % int(params.userId))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"account_unavailable"}
	var user: Dictionary = found.rows[0];user.online = social.peer(int(user.id)) > 0;user.accountMinutes = maxi(0,(now()-int(user.account_created))/60);user.offlineMinutes = 0 if user.online else maxi(0,(now()-int(user.last_online))/60)
	var punishments := await sanctions(int(params.userId))
	if punishments.has("error"):return punishments
	var bans: Dictionary = await database.query("SELECT b.id,b.type,b.timestamp,b.ban_expire,b.ban_reason,EXISTS(SELECT 1 FROM world_native_ban_revocations r WHERE r.ban_id=b.id) AS revoked FROM bans b WHERE b.user_id=%d ORDER BY b.id DESC LIMIT 50" % int(params.userId))
	return {"error":"database_unavailable"} if bans.has("error") else {"backend":"godot","user":user,"sanctions":punishments.sanctions,"bans":bans.rows}
func room_info(params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("roomId")):return {"error":"invalid_moderation_room"}
	var found: Dictionary = await database.query("SELECT id,name,description,owner_id,owner_name,tags,state FROM rooms WHERE id=%d" % int(params.roomId))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"room_not_found"}
	var info: Dictionary = found.rows[0];var actors: Dictionary = rooms.runtime.rooms.get(int(info.id),{}).get("actors",{})
	info.users = actors.size();info.ownerInRoom = actors.has(int(info.owner_id));return {"backend":"godot","room":info}
func visits(params: Dictionary) -> Dictionary:
	var user: Variant = params.get("userId",0);var room: Variant = params.get("roomId",0)
	if not Rules.integer(user) or not Rules.integer(room) or int(user) < 0 or int(room) < 0 or int(user) == 0 and int(room) == 0:return {"error":"invalid_visit_scope"}
	var clauses: Array[String] = []
	if int(user) > 0:clauses.append("v.user_id=%d" % int(user))
	if int(room) > 0:clauses.append("v.room_id=%d" % int(room))
	var found: Dictionary = await database.query("SELECT v.user_id,v.room_id,v.timestamp,v.exit_timestamp,u.username,r.name FROM room_enter_log v JOIN users u ON u.id=v.user_id JOIN rooms r ON r.id=v.room_id WHERE %s ORDER BY v.timestamp DESC LIMIT 50" % " AND ".join(clauses))
	return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","visits":found.rows}
func ticket_logs(params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("ticketId")):return {"error":"invalid_support_ticket"}
	var found: Dictionary = await database.query("SELECT t.* FROM support_tickets t JOIN world_native_support n ON n.ticket_id=t.id WHERE t.id=%d AND n.server_scope=%s" % [int(params.ticketId),Mysql.sql_text(rooms.scope)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"support_ticket_not_found"}
	var ticket: Dictionary = found.rows[0]
	if int(ticket.type) == 6:
		var private_log: Dictionary = await database.query("SELECT user_from_id,user_to_id,message,timestamp FROM chatlogs_private WHERE (user_from_id=%d AND user_to_id=%d) OR (user_from_id=%d AND user_to_id=%d) ORDER BY timestamp DESC LIMIT 50" % [int(ticket.sender_id),int(ticket.reported_id),int(ticket.reported_id),int(ticket.sender_id)])
		return {"error":"database_unavailable"} if private_log.has("error") else {"backend":"godot","logs":private_log.rows,"kind":"private"}
	if int(ticket.type) == 11:
		var comments: Dictionary = await database.query("SELECT c.id,c.thread_id,c.user_id,c.message,c.created_at,c.state,u.username FROM guilds_forums_comments c JOIN guilds_forums_threads t ON t.id=c.thread_id LEFT JOIN users u ON u.id=c.user_id WHERE t.guild_id=%d AND t.id=%d ORDER BY c.id LIMIT 150" % [int(ticket.group_id),int(ticket.thread_id)])
		if comments.has("error"):return {"error":"database_unavailable"}
		for comment in comments.rows:comment.reported = int(comment.id) == int(ticket.comment_id)
		return {"backend":"godot","logs":comments.rows,"kind":"forum"}
	if int(ticket.room_id) > 0:return await logs({"roomId":int(ticket.room_id)})
	var combined: Dictionary = await database.query("SELECT c.room_id,c.user_from_id,c.user_to_id,c.message,c.timestamp,u.username FROM chatlogs_room c JOIN users u ON u.id=c.user_from_id WHERE c.user_from_id IN (%d,%d) ORDER BY c.timestamp DESC LIMIT 300" % [int(ticket.sender_id),int(ticket.reported_id)])
	return {"error":"database_unavailable"} if combined.has("error") else {"backend":"godot","logs":combined.rows,"kind":"room"}
func room_action(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("roomId")):return {"error":"invalid_moderation_room"}
	for flag in ["lockDoor","changeTitle","kickUsers"]:
		if not params.get(flag) is bool:return {"error":"invalid_moderation_room_action"}
	var id := int(params.roomId)
	if not await rooms.owns(id):return {"error":"room_authority_not_migrated"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error") or not staff(user):return await abort("moderator_required")
	var current: Dictionary = await database.query("SELECT id,name,state,owner_id,allow_hidewall,users FROM rooms WHERE id=%d FOR UPDATE" % id)
	if current.has("error"):return await abort()
	if current.rows.is_empty():return await abort("room_not_found")
	if int(current.rows[0].users) > 0:return await abort("room_owned_by_legacy_service")
	var name := str(current.rows[0].name);var state := str(current.rows[0].state)
	if params.changeTitle:
		var text: Dictionary = await database.query("SELECT `value` FROM emulator_texts WHERE `key`='hotel.room.inappropriate.title'")
		if text.has("error") or text.rows.is_empty():return await abort("moderation_title_unavailable")
		name = str(text.rows[0].value)
	if params.lockDoor:state = "locked"
	if not await write("UPDATE rooms SET name=%s,state=%s WHERE id=%d" % [Mysql.sql_text(name),Mysql.sql_text(state),id]) or not await audit(uid,0,0,"moderation.room.action",str(id)):return await abort()
	if social.peer(uid) != peer:return await abort("native_moderation_session_required")
	if (await database.commit()).has("error"):rooms.invalidate(id);return {"error":"database_commit_uncertain"}
	if rooms.runtime.rooms.has(id):
		rooms.runtime.rooms[id].payload.name = name
		rooms.runtime.emit_room(id,"rooms.settings",{"options":{"name":name,"hide_walls":str(current.rows[0].allow_hidewall) == "1"}})
		if params.kickUsers and kick_user.is_valid():
			for target in rooms.runtime.rooms[id].actors.keys():
				var person := await account(int(target))
				if person.has("error") or int(target) == int(current.rows[0].owner_id) or staff(person) or str(person.get("acc_unkickable","0")) == "1":continue
				await kick_user.call(int(target))
	return {"backend":"godot","success":true,"name":name,"state":state}
func logs(params: Dictionary) -> Dictionary:
	var user: Variant = params.get("userId",0);var room: Variant = params.get("roomId",0)
	if not Rules.integer(user) or not Rules.integer(room) or int(user) < 0 or int(room) < 0 or int(user) == 0 and int(room) == 0:return {"error":"invalid_chatlog_scope"}
	var clauses: Array[String] = []
	if int(user) > 0:clauses.append("c.user_from_id=%d" % int(user))
	if int(room) > 0:clauses.append("c.room_id=%d" % int(room))
	var found: Dictionary = await database.query("SELECT c.room_id,c.user_from_id,c.user_to_id,c.message,c.timestamp,u.username FROM chatlogs_room c JOIN users u ON u.id=c.user_from_id WHERE %s ORDER BY c.timestamp DESC LIMIT 150" % " AND ".join(clauses))
	return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","logs":found.rows}
func action(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("userId")) or int(params.userId) <= 0 or not valid_text(params.get("message"),200):return {"error":"invalid_moderation_action"}
	var target := int(params.userId)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	# Account locks use a stable order, including self-targets.
	var users := {};var ids: Array = [uid]
	if target != uid:ids.append(target)
	ids.sort()
	for id in ids:
		var row := await account(int(id),true)
		if row.has("error"):return await abort(str(row.error))
		users[int(id)] = row
	if not staff(users[uid]):return await abort("moderator_required")
	if int(users[uid].rank) < int(users[target].rank):return await abort("moderation_rank_protected")
	var disconnect := false;var kick := method == "moderation.kick";var sanction_id := 0;var effect := "ALERT"
	if kick and str(users[target].get("acc_unkickable","0")) == "1":return await abort("moderation_unkickable")
	if method == "moderation.unban":
		if not Rules.integer(params.get("banId")) or int(params.banId) <= 0:return await abort("explicit_ban_identity_required")
		var ban: Dictionary = await database.query("SELECT id,user_id FROM bans WHERE id=%d FOR UPDATE" % int(params.banId))
		if ban.has("error"):return await abort()
		if ban.rows.is_empty() or int(ban.rows[0].user_id) != target:return await abort("ban_identity_mismatch")
		if not await write("INSERT INTO world_native_ban_revocations(ban_id,actor_id,server_scope,created_at) VALUES(%d,%d,%s,%d) ON DUPLICATE KEY UPDATE ban_id=VALUES(ban_id)" % [int(params.banId),uid,Mysql.sql_text(rooms.scope),now()]) or not await write("UPDATE bans SET ban_expire=%d WHERE id=%d" % [now(),int(params.banId)]):return await abort()
	if method == "moderation.sanction":
		var staged: Dictionary = await preload("res://moderation_sanctions.gd").new(self).stage(uid,target,users[target],params)
		if staged.has("error"):return await abort(str(staged.error))
		effect = str(staged.effect);sanction_id = int(staged.sanctionId);disconnect = bool(staged.disconnect)
	if not await audit(uid,target,0,method,params.message):return await abort()
	if social.peer(uid) != peer:return await abort("native_moderation_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var recipient: int = social.peer(target)
	if recipient > 0:event.emit([recipient],"moderation.alert",{"message":params.message,"effect":effect})
	if kick and kick_user.is_valid():await kick_user.call(target)
	if disconnect and recipient > 0:event.emit([recipient],"moderation.disconnect",{"reason":"account_banned"})
	return {"backend":"godot","success":true,"sanctionId":sanction_id,"effect":effect}
