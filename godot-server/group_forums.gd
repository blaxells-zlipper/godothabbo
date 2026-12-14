extends RefCounted
## Original forum tables, settings, 20-thread/comment pages and moderation
## states. Parent group locks serialize permissions, counts and deletion.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://group_rules.gd")
const Text = preload("res://room_text.gd")
var groups
var database
func _init(authority):groups = authority;database = groups.database
func context(uid: int,id: int,lock := false) -> Dictionary:
	var current: Dictionary = await groups.group(id,lock);var user: Dictionary = await groups.account(uid,lock)
	if current.has("error"):return current
	if user.has("error"):return user
	if str(current.forum) != "1":return {"error":"group_forum_not_enabled"}
	var rank: int = await groups.rank(id,uid)
	if rank == -2:return {"error":"ambiguous_group_membership"}
	var staff := str(user.acc_modtool_ticket_q) == "1";var owner := uid == int(current.user_id)
	if not Rules.forum_allowed(str(current.read_forum),rank,owner,staff):return {"error":"forum_read_denied"}
	return {"group":current,"rank":rank,"owner":owner,"staff":staff,"admin":Rules.admin(rank)}
static func visible(state: int,ctx: Dictionary) -> bool:
	return state < 10 or ctx.staff or state == 20 and ctx.admin
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if method == "groups.forum.list":return await listing(uid,params)
	var id := int(params.groupId)
	if method in ["groups.forum.settings","groups.forum.post","groups.forum.thread.update","groups.forum.thread.moderate","groups.forum.comment.moderate"]:return await mutate(uid,peer,method,params)
	var ctx := await context(uid,id)
	if ctx.has("error"):return ctx
	if method == "groups.forum.data":
		if (await database.begin()).has("error"):return {"error":"database_unavailable"}
		ctx = await context(uid,id,true)
		if ctx.has("error"):return await groups.abort(str(ctx.error))
		var viewed: Dictionary = await database.query("SELECT id FROM guild_forum_views WHERE user_id=%d AND guild_id=%d AND timestamp>%d LIMIT 1" % [uid,id,groups.now()-604800])
		if viewed.has("error"):return await groups.abort()
		if viewed.rows.is_empty() and not await groups.write("INSERT INTO guild_forum_views(user_id,guild_id,timestamp) VALUES(%d,%d,%d)" % [uid,id,groups.now()]):return await groups.abort()
		if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
		return {"backend":"godot","group":ctx.group,"canPostThreads":Rules.forum_allowed(str(ctx.group.post_threads),ctx.rank,ctx.owner,ctx.staff),"canPostMessages":Rules.forum_allowed(str(ctx.group.post_messages),ctx.rank,ctx.owner,ctx.staff),"canModerate":Rules.forum_allowed(str(ctx.group.mod_forum),ctx.rank,ctx.owner,ctx.staff)}
	var offset: Variant = params.get("offset",0)
	if not Rules.integer(offset) or int(offset) < 0 or int(offset) > 1000000:return {"error":"invalid_forum_page"}
	if method == "groups.forum.threads":
		var result: Dictionary = await database.query("SELECT t.id,t.opener_id,t.subject,t.posts_count,t.created_at,t.updated_at,t.state,t.pinned,t.locked,t.admin_id,u.username FROM guilds_forums_threads t LEFT JOIN users u ON u.id=t.opener_id WHERE t.guild_id=%d ORDER BY t.pinned DESC,t.updated_at DESC,t.id DESC LIMIT %d,20" % [id,int(offset)])
		if result.has("error"):return {"error":"database_unavailable"}
		for thread in result.rows:
			if not visible(int(thread.state),ctx):thread.subject = "";thread.hidden = true
		return {"backend":"godot","threads":result.rows,"offset":int(offset)}
	if method == "groups.forum.comments":
		if not Rules.integer(params.get("threadId")):return {"error":"invalid_forum_thread"}
		var thread := await thread_row(id,int(params.threadId))
		if thread.has("error"):return thread
		if not visible(int(thread.state),ctx):return {"error":"forum_thread_hidden"}
		var result: Dictionary = await database.query("SELECT c.id,c.thread_id,c.user_id,c.message,c.created_at,c.state,c.admin_id,u.username FROM guilds_forums_comments c LEFT JOIN users u ON u.id=c.user_id WHERE c.thread_id=%d ORDER BY c.id LIMIT %d,20" % [int(params.threadId),int(offset)])
		if result.has("error"):return {"error":"database_unavailable"}
		for comment in result.rows:
			if not visible(int(comment.state),ctx):comment.message = "";comment.hidden = true
		return {"backend":"godot","thread":thread,"comments":result.rows,"offset":int(offset)}
	return {"error":"unknown_forum_method"}
func thread_row(id: int,thread: int,lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT id,guild_id,opener_id,subject,posts_count,created_at,updated_at,state,pinned,locked,admin_id FROM guilds_forums_threads WHERE id=%d AND guild_id=%d%s" % [thread,id," FOR UPDATE" if lock else ""])
	if result.has("error"):return {"error":"database_unavailable"}
	return {"error":"forum_thread_not_found"} if result.rows.is_empty() else result.rows[0]
func listing(uid: int,params: Dictionary) -> Dictionary:
	var mode: Variant = params.get("mode",0);var offset: Variant = params.get("offset",0)
	if not Rules.integer(mode) or int(mode) not in [0,1,2] or not Rules.integer(offset) or int(offset) < 0 or int(offset) > 100:return {"error":"invalid_forum_page"}
	var query := ""
	match int(mode):
		0:query = "SELECT g.id,g.name,g.badge,SUM(t.posts_count) AS amount FROM guilds g JOIN guilds_forums_threads t ON t.guild_id=g.id WHERE g.forum='1' AND g.read_forum='EVERYONE' AND t.created_at>%d GROUP BY g.id ORDER BY amount DESC,g.id LIMIT 100" % (groups.now()-604800)
		1:query = "SELECT g.id,g.name,g.badge,COUNT(v.id) AS amount FROM guilds g JOIN guild_forum_views v ON v.guild_id=g.id WHERE g.forum='1' AND g.read_forum='EVERYONE' AND v.timestamp>%d GROUP BY g.id ORDER BY amount,g.id LIMIT 100" % (groups.now()-604800)
		2:query = "SELECT g.id,g.name,g.badge FROM guilds g JOIN guilds_members m ON m.guild_id=g.id WHERE g.forum='1' AND m.user_id=%d AND m.level_id<3 ORDER BY m.member_since,g.id LIMIT 100" % uid
	var result: Dictionary = await database.query(query)
	return {"error":"database_unavailable"} if result.has("error") else {"backend":"godot","forums":result.rows.slice(int(offset),mini(int(offset)+20,result.rows.size())),"total":result.rows.size(),"mode":int(mode),"offset":int(offset)}
func mutate(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var id := int(params.groupId);var current: Dictionary = await groups.group(id)
	if current.has("error"):return current
	if not await groups.rooms.owns(int(current.room_id)):return {"error":"room_authority_not_migrated"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	# Every mutation takes the same account -> room -> group lock order.
	var user: Dictionary = await groups.account(uid,true)
	if user.has("error"):return await groups.abort(str(user.error))
	var room: Dictionary = await groups.rooms.catalog.room(int(current.room_id),true)
	if room.has("error"):return await groups.abort(str(room.error))
	if int(room.users) != 0:return await groups.abort("room_owned_by_legacy_service")
	var ctx := await context(uid,id,true)
	if ctx.has("error"):return await groups.abort(str(ctx.error))
	if int(room.guild_id) != id:return await groups.abort("group_room_changed")
	if ctx.group.server_scope != null and str(ctx.group.server_scope) != groups.rooms.scope:return await groups.abort("group_authority_not_migrated")
	if not Rules.integer(params.get("revision")) or int(params.revision) != int(ctx.group.revision):return await groups.abort("group_revision_conflict")
	var thread_id := 0;var comment_id := 0
	if method == "groups.forum.settings":
		if not ctx.owner:return await groups.abort("group_owner_required")
		var choices := {"read":"read_forum","messages":"post_messages","threads":"post_threads","moderation":"mod_forum"};var assignments: Array[String] = []
		for key in choices:
			var value: Variant = params.get(key)
			if not value is String or value not in (["ADMINS","OWNER"] if key == "moderation" else ["EVERYONE","MEMBERS","ADMINS","OWNER"]) or key == "read" and value == "OWNER":return await groups.abort("invalid_forum_settings")
			assignments.append(str(choices[key])+"="+Mysql.sql_text(value))
		if not await groups.write("UPDATE guilds SET %s WHERE id=%d" % [",".join(assignments),id]):return await groups.abort()
	else:
		if not Rules.integer(params.get("threadId")) or int(params.threadId) < 0:return await groups.abort("invalid_forum_thread")
		thread_id = int(params.threadId);var thread := {}
		if thread_id > 0:
			thread = await thread_row(id,thread_id,true)
			if thread.has("error"):return await groups.abort(str(thread.error))
		if method == "groups.forum.post":
			if not params.get("message") is String or Text.java_length(params.message) < 10 or Text.java_length(params.message) > 4000:return await groups.abort("invalid_forum_message")
			if thread_id == 0 and (not params.get("subject") is String or Text.java_length(params.subject) < 10 or Text.java_length(params.subject) > 120):return await groups.abort("invalid_forum_subject")
			if not Rules.forum_allowed(str(ctx.group.post_threads if thread_id == 0 else ctx.group.post_messages),ctx.rank,ctx.owner,ctx.staff):return await groups.abort("forum_post_denied")
			if thread_id > 0 and (not visible(int(thread.state),ctx) or (int(thread.locked) == 1 and not ctx.admin and not ctx.staff)):return await groups.abort("forum_thread_locked")
			if (await groups.rooms.catalog.rules()).has("error"):return await groups.abort()
			var message: String = groups.rooms.catalog.text.filter(params.message)
			if thread_id == 0:
				var created: Dictionary = await database.query("INSERT INTO guilds_forums_threads(guild_id,opener_id,subject,created_at,updated_at) VALUES(%d,%d,%s,%d,%d)" % [id,uid,Mysql.sql_text(groups.rooms.catalog.text.filter(params.subject)),groups.now(),groups.now()])
				if created.has("error"):return await groups.abort()
				thread_id = int(created.insert_id)
			var posted: Dictionary = await database.query("INSERT INTO guilds_forums_comments(thread_id,user_id,message,created_at) VALUES(%d,%d,%s,%d)" % [thread_id,uid,Mysql.sql_text(message),groups.now()])
			if posted.has("error"):return await groups.abort()
			comment_id = int(posted.insert_id)
			if not await groups.write("UPDATE guilds_forums_threads SET posts_count=posts_count+1,updated_at=%d WHERE id=%d" % [groups.now(),thread_id]):return await groups.abort()
			var stats: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
			if stats.has("error") or stats.rows.size() > 1:return await groups.abort("ambiguous_account_settings")
			if stats.rows.is_empty() and not await groups.write("INSERT INTO users_settings(user_id) VALUES(%d)" % uid):return await groups.abort()
			if not await groups.write("UPDATE users_settings SET forums_post_count=COALESCE(forums_post_count,0)+1 WHERE user_id=%d" % uid):return await groups.abort()
		elif method in ["groups.forum.thread.update","groups.forum.thread.moderate","groups.forum.comment.moderate"]:
			if thread_id == 0:return await groups.abort("invalid_forum_thread")
			if not Rules.forum_allowed(str(ctx.group.mod_forum),ctx.rank,ctx.owner,ctx.staff):return await groups.abort("forum_moderator_required")
			if method == "groups.forum.thread.update":
				if not params.get("pinned") is bool or not params.get("locked") is bool:return await groups.abort("invalid_forum_settings")
				if not await groups.write("UPDATE guilds_forums_threads SET pinned=%d,locked=%d,admin_id=%d WHERE id=%d" % [int(params.pinned),int(params.locked),uid,thread_id]):return await groups.abort()
			else:
				if not Rules.integer(params.get("state")) or int(params.state) not in [0,1,10,20]:return await groups.abort("invalid_forum_state")
				if (int(params.state) == 10 or int(thread.state) == 10) and not ctx.staff:return await groups.abort("forum_staff_required")
				if method == "groups.forum.thread.moderate":
					if not await groups.write("UPDATE guilds_forums_threads SET state=%d,admin_id=%d WHERE id=%d" % [int(params.state),uid,thread_id]):return await groups.abort()
				else:
					if not Rules.integer(params.get("commentId")):return await groups.abort("invalid_forum_comment")
					comment_id = int(params.commentId)
					var comment: Dictionary = await database.query("SELECT state FROM guilds_forums_comments WHERE id=%d AND thread_id=%d FOR UPDATE" % [comment_id,thread_id])
					if comment.has("error"):return await groups.abort()
					if comment.rows.is_empty():return await groups.abort("forum_comment_not_found")
					if int(comment.rows[0].state) == 10 and not ctx.staff:return await groups.abort("forum_staff_required")
					if not await groups.write("UPDATE guilds_forums_comments SET state=%d,admin_id=%d WHERE id=%d AND thread_id=%d" % [int(params.state),uid,comment_id,thread_id]):return await groups.abort()
		else:return await groups.abort("unknown_forum_method")
	if not await groups.write("INSERT INTO world_native_groups(group_id,server_scope,revision) VALUES(%d,%s,%d) ON DUPLICATE KEY UPDATE revision=revision+1" % [id,Mysql.sql_text(groups.rooms.scope),int(ctx.group.revision)+1]):return await groups.abort()
	if groups.social.peer(uid) != peer:return await groups.abort("native_group_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	await groups.publish(id,int(current.room_id),uid)
	return {"backend":"godot","success":true,"groupId":id,"threadId":thread_id,"commentId":comment_id,"revision":int(ctx.group.revision)+1}
