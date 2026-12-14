extends RefCounted
## Original guild identity, ranks, favorites and shared room permissions.
## SQL locks the room/group, validates a revision and publishes after COMMIT.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://group_rules.gd")
const Inventory = preload("res://room_inventory.gd")
signal event(recipients: Array,topic: String,payload: Dictionary)
var database
var rooms
var social
var enabled := false
var forums
var catalog
var storage_ready := false
var decoration_cache: Dictionary = {}
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())
func _init(connection,authority,messenger,allow := false):
	database = connection;rooms = authority;social = messenger;enabled = allow
	forums = preload("res://group_forums.gd").new(self)
func now() -> int:return int(unix_seconds.call())
func write(sql: String) -> bool:return not (await database.query(sql)).has("error")
func abort(error := "database_unavailable") -> Dictionary:await database.rollback();return {"error":error}
func storage() -> bool:
	if storage_ready:return true
	var result: Dictionary = await database.query("SELECT TABLE_NAME,ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('guilds','guilds_members','guilds_elements','guilds_forums_threads','guilds_forums_comments','guild_forum_views','world_native_groups')")
	storage_ready = not result.has("error") and result.rows.size() == 7 and result.rows.all(func(row):return str(row.ENGINE).to_lower() == "innodb")
	return storage_ready
func account(uid: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT u.id,u.username,u.rank,u.credits,u.online,u.disabled,p.acc_guild_admin,p.acc_infinite_credits,p.acc_modtool_ticket_q FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d%s" % [uid," FOR UPDATE OF u" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or str(found.rows[0].disabled) != "0":return {"error":"account_unavailable"}
	if str(found.rows[0].online) != "0":return {"error":"account_owned_by_legacy_service"}
	return found.rows[0]
func group(id: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT g.*,COALESCE(n.revision,0) AS revision,n.server_scope FROM guilds g LEFT JOIN world_native_groups n ON n.group_id=g.id WHERE g.id=%d%s" % [id," FOR UPDATE OF g" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	return {"error":"group_not_found"} if found.rows.is_empty() else found.rows[0]
func rank(id: int,uid: int,lock := false) -> int:
	var found: Dictionary = await database.query("SELECT level_id FROM guilds_members WHERE guild_id=%d AND user_id=%d ORDER BY id LIMIT 2%s" % [id,uid," FOR UPDATE" if lock else ""])
	if found.has("error") or found.rows.size() > 1:return -2
	return -1 if found.rows.is_empty() else int(found.rows[0].level_id)
func rights(id: int,uid: int) -> Dictionary:
	if id <= 0:return {"allowed":false}
	if not enabled:return {"error":"room_group_authority_pending"}
	var current := await group(id)
	if current.has("error"):return current
	var level := await rank(id,uid)
	if level == -2:return {"error":"ambiguous_group_membership"}
	return {"allowed":Rules.room_rights(level,str(current.rights) == "1"),"rank":level}
func info(uid: int,id: int) -> Dictionary:
	var current := await group(id)
	if current.has("error"):return current
	var level := await rank(id,uid);var user := await account(uid)
	if level == -2:return {"error":"ambiguous_group_membership"}
	if user.has("error"):return user
	var counts: Dictionary = await database.query("SELECT SUM(level_id<3) AS members,SUM(level_id=3) AS requests FROM guilds_members WHERE guild_id=%d" % id)
	if counts.has("error"):return {"error":"database_unavailable"}
	current.erase("server_scope");current.members = int(counts.rows[0].members);current.requests = int(counts.rows[0].requests);current.myRank = level
	current.canManage = int(current.user_id) == uid or str(user.acc_guild_admin) == "1";current.canAccept = Rules.admin(level) or str(user.acc_guild_admin) == "1"
	return {"backend":"godot","group":current}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_groups_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_group_session_required"}
	if not await storage():return {"error":"group_storage_pending"}
	var user := await account(uid)
	if user.has("error"):return user
	if method == "groups.parts":
		var parts: Dictionary = await database.query("SELECT id,firstvalue,secondvalue,type,enabled FROM guilds_elements ORDER BY type,id")
		return parts if parts.has("error") else {"backend":"godot","parts":parts.rows}
	if method == "groups.list":return await listing(uid,params)
	if method == "groups.forum.list":return await forums.execute(uid,peer,method,params)
	if method == "groups.user-badges":
		if not Rules.integer(params.get("userId")) or int(params.userId) <= 0:return {"error":"invalid_group_member"}
		var result: Dictionary = await database.query("SELECT g.id,g.name,g.badge FROM guilds g JOIN guilds_members m ON m.guild_id=g.id WHERE m.user_id=%d AND m.level_id<3 ORDER BY m.member_since,g.id LIMIT 100" % int(params.userId))
		return {"error":"database_unavailable"} if result.has("error") else {"backend":"godot","groups":result.rows}
	if method == "groups.furniture.widget":return await furniture_widget(uid,peer,params)
	if method == "groups.rooms":
		var found: Dictionary = await database.query("SELECT id,name FROM rooms WHERE owner_id=%d AND guild_id=0 AND users=0 ORDER BY id LIMIT 101" % uid)
		if found.has("error"):return {"error":"database_unavailable"}
		var allowed: Array = []
		for room in found.rows:
			if await rooms.owns(int(room.id)):allowed.append(room)
		var price: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='catalog.guild.price'")
		return {"error":"database_unavailable"} if price.has("error") else {"backend":"godot","rooms":allowed,"price":int(price.rows[0].value) if not price.rows.is_empty() else 10}
	if method == "groups.create":return await create(uid,peer,params)
	if not Rules.integer(params.get("groupId")) or int(params.groupId) <= 0:return {"error":"invalid_group"}
	var id := int(params.groupId)
	if method == "groups.info":return await info(uid,id)
	if method == "groups.furniture.offers":
		var result: Dictionary = await database.query("SELECT ci.id,ci.page_id AS pageId,ci.catalog_name AS name,ci.cost_credits AS credits,ci.cost_points AS points,ci.points_type AS pointsType FROM catalog_items ci JOIN items_base b ON b.id=ci.item_ids JOIN catalog_pages p ON p.id=ci.page_id WHERE b.interaction_type IN ('guild_furni','guild_forum') AND p.enabled='1' AND p.visible='1' AND p.min_rank<=%d AND p.page_layout IN ('guild_furni','guild_forum') AND ci.amount=1 AND ci.limited_stack=0 ORDER BY ci.id LIMIT 100" % int(user.get("rank",1)))
		return {"error":"database_unavailable"} if result.has("error") else {"backend":"godot","offers":result.rows}
	if method == "groups.members":return await members(uid,id,params)
	if method == "groups.remove.preview":return await preview_remove(uid,id,params)
	if method.begins_with("groups.forum."):return await forums.execute(uid,peer,method,params)
	return await mutate(uid,peer,method,params)
func furniture_widget(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("itemId")):return {"error":"invalid_furniture"}
	var result: Dictionary = await database.query("SELECT i.guild_id,i.room_id,i.user_id,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d" % int(params.itemId))
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.is_empty():return {"error":"furniture_not_found"}
	var item: Dictionary = result.rows[0];var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if not (int(item.room_id) == 0 and int(item.user_id) == uid) and (int(member.get("room",0)) != int(item.room_id) or int(member.get("peer",0)) != peer):return {"error":"room_session_required"}
	if str(item.interaction_type) not in ["guild_furni","guild_forum","guild_gate"] or int(item.guild_id) <= 0:return {"error":"group_furniture_required"}
	return await info(uid,int(item.guild_id))
func listing(uid: int,params: Dictionary) -> Dictionary:
	var mode := str(params.get("mode","mine"));var where := ""
	if mode == "mine":where = " WHERE g.id IN (SELECT guild_id FROM guilds_members WHERE user_id=%d AND level_id<=2)" % uid
	elif mode != "all":return {"error":"invalid_group_list"}
	var result: Dictionary = await database.query("SELECT g.id,g.name,g.description,g.room_id,g.user_id,g.badge,g.state,g.forum FROM guilds g%s ORDER BY g.id DESC LIMIT %d" % [where,100 if mode == "mine" else 20])
	return {"error":"database_unavailable"} if result.has("error") else {"backend":"godot","groups":result.rows}
func members(uid: int,id: int,params: Dictionary) -> Dictionary:
	var current := await info(uid,id)
	if current.has("error"):return current
	var page: Variant = params.get("page",0);var mode: Variant = params.get("mode",0);var search: Variant = params.get("search","")
	if not Rules.integer(page) or int(page) < 0 or int(page) > 100000 or not Rules.integer(mode) or int(mode) not in [0,1,2] or not search is String or search.length() > 25:return {"error":"invalid_group_members_page"}
	if int(mode) == 2 and not current.group.canAccept:return {"error":"group_admin_required"}
	var level: String = ["m.level_id<=2","m.level_id<=1","m.level_id=3"][int(mode)]
	var where := "m.guild_id=%d AND %s AND u.username LIKE %s" % [id,level,Mysql.sql_text("%"+search+"%")]
	var found: Dictionary = await database.query("SELECT m.user_id,m.level_id,m.member_since,u.username,u.look FROM guilds_members m JOIN users u ON u.id=m.user_id WHERE %s ORDER BY m.level_id,m.member_since,m.id LIMIT %d,14" % [where,int(page)*14])
	var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM guilds_members m JOIN users u ON u.id=m.user_id WHERE "+where)
	if found.has("error") or count.has("error"):return {"error":"database_unavailable"}
	return {"backend":"godot","members":found.rows,"total":int(count.rows[0].total),"page":int(page),"group":current.group}
func badge(params: Dictionary) -> Dictionary:
	var parts: Dictionary = await database.query("SELECT id,type FROM guilds_elements")
	return {"error":"database_unavailable"} if parts.has("error") else Rules.badge(params.get("parts"),parts.rows)
func valid_colors(params: Dictionary) -> bool:
	for field in ["colorOne","colorTwo"]:
		if not Rules.integer(params.get(field)):return false
	var known: Dictionary = await database.query("SELECT id,type FROM guilds_elements WHERE (type='symbol_color' AND id=%d) OR (type='background_color' AND id=%d)" % [int(params.colorOne),int(params.colorTwo)])
	return not known.has("error") and known.rows.size() == 2
func create(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not Rules.valid_text(params.get("name"),params.get("description")) or not Rules.integer(params.get("roomId")) or not await valid_colors(params):return {"error":"invalid_group_details"}
	var code := await badge(params)
	if code.has("error"):return code
	var id := int(params.roomId)
	if not await rooms.owns(id):return {"error":"room_authority_not_migrated"}
	var cached: Dictionary = rooms.runtime.rooms.get(id,{})
	if cached.get("mutating",false):return {"error":"room_mutation_busy"}
	if not cached.is_empty():cached.mutating = true
	var result := await create_locked(uid,peer,params,code.code)
	if not cached.is_empty():cached.mutating = false
	if result.get("error") == "database_commit_uncertain":rooms.invalidate(id)
	if not result.has("error"):await publish(int(result.groupId),id,uid)
	return result
func create_locked(uid: int,peer: int,params: Dictionary,code: String) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user := await account(uid,true);var room: Dictionary = await rooms.catalog.room(int(params.roomId),true)
	if user.has("error"):return await abort(str(user.error))
	if room.has("error"):return await abort(str(room.error))
	if int(room.owner_id) != uid:return await abort("room_owner_required")
	if int(room.users) != 0:return await abort("room_owned_by_legacy_service")
	if int(room.guild_id) != 0:return await abort("room_already_has_group")
	var settings: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('catalog.guild.price','catalog.guild.hc_required')")
	if settings.has("error"):return await abort()
	var price := 10;var club := true
	for row in settings.rows:
		if row.key == "catalog.guild.price":price = int(row.value)
		else:club = str(row.value) == "1"
	if club:
		var subscription: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND active=1 AND UPPER(subscription_type)='HABBO_CLUB' AND timestamp_start+duration>%d LIMIT 1" % [uid,now()])
		if subscription.has("error"):return await abort()
		if subscription.rows.is_empty():return await abort("group_club_required")
	if price < 0:return await abort("invalid_group_price")
	if str(user.acc_infinite_credits) != "1" and int(user.credits) < price:return await abort("group_insufficient_credits")
	var rules: Dictionary = await rooms.catalog.rules()
	if rules.has("error"):return await abort()
	var name: String = rooms.catalog.text.filter(params.name);var description: String = rooms.catalog.text.filter(params.description)
	var created: Dictionary = await database.query("INSERT INTO guilds(user_id,name,description,room_id,color_one,color_two,badge,date_created) VALUES(%d,%s,%s,%d,%d,%d,%s,%d)" % [uid,Mysql.sql_text(name),Mysql.sql_text(description),int(room.id),int(params.colorOne),int(params.colorTwo),Mysql.sql_text(code),now()])
	if created.has("error"):return await abort()
	var id := int(created.insert_id)
	for sql in ["INSERT INTO guilds_members(guild_id,user_id,level_id,member_since) VALUES(%d,%d,0,%d)" % [id,uid,now()],"INSERT INTO world_native_groups(group_id,server_scope,revision) VALUES(%d,%s,0)" % [id,Mysql.sql_text(rooms.scope)],"UPDATE rooms SET guild_id=%d WHERE id=%d" % [id,int(room.id)],"DELETE FROM room_rights WHERE room_id=%d" % int(room.id)]:
		if not await write(sql):return await abort()
	if str(user.acc_infinite_credits) != "1" and not await write("UPDATE users SET credits=credits-%d WHERE id=%d" % [price,uid]):return await abort()
	if social.peer(uid) != peer:return await abort("native_group_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"backend":"godot","groupId":id,"created":true,"revision":0}
func preview_remove(uid: int,id: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("userId")):return {"error":"invalid_group_member"}
	var current := await info(uid,id)
	if current.has("error"):return current
	if int(params.userId) != uid and not current.group.canAccept:return {"error":"group_admin_required"}
	var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM items WHERE room_id=%d AND user_id=%d" % [int(current.group.room_id),int(params.userId)])
	return {"error":"database_unavailable"} if count.has("error") else {"backend":"godot","userId":int(params.userId),"furnitureCount":int(count.rows[0].total)}
func mutate(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var current := await group(int(params.groupId))
	if current.has("error"):return current
	var room_id := int(current.room_id)
	if not await rooms.owns(room_id):return {"error":"room_authority_not_migrated"}
	var cached: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if cached.get("mutating",false):return {"error":"room_mutation_busy"}
	if not cached.is_empty():cached.mutating = true
	var result := await mutate_locked(uid,peer,method,params,current,cached)
	if not cached.is_empty():cached.mutating = false
	if result.get("error") == "database_commit_uncertain":
		decoration_cache.erase(int(params.groupId))
		var affected: Array = [room_id]
		for live in rooms.runtime.rooms.values():
			if live.payload.get("furniture",[]).any(func(item):return int(item.get("guild_id",0)) == int(params.groupId)) and not affected.has(int(live.id)):affected.append(int(live.id))
		for live_id in affected:rooms.invalidate(int(live_id))
	if not result.has("error"):
		if result.has("_returns"):publish_returns(cached,result._returns);result.erase("_returns")
		await publish(int(params.groupId),room_id,uid,int(params.get("userId",uid)))
	return result
func mutate_locked(uid: int,peer: int,method: String,params: Dictionary,original: Dictionary,cached: Dictionary) -> Dictionary:
	var methods := ["groups.join","groups.accept","groups.decline","groups.remove","groups.admin.set","groups.admin.remove","groups.favorite.set","groups.favorite.remove","groups.text","groups.settings","groups.badge","groups.colors","groups.delete"]
	if method not in methods:return {"error":"unknown_group_method"}
	var target := uid
	if method in ["groups.accept","groups.decline","groups.remove","groups.admin.set","groups.admin.remove"]:
		if not Rules.integer(params.get("userId")) or int(params.userId) <= 0:return {"error":"invalid_group_member"}
		target = int(params.userId)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid,int(original.user_id),target];ids.sort();var seen := {};var user := {}
	for owner in ids:
		if seen.has(owner):continue
		seen[owner] = true;var locked := await account(int(owner),true)
		if locked.has("error"):return await abort(str(locked.error))
		if int(owner) == uid:user = locked
	var room: Dictionary = await rooms.catalog.room(int(original.room_id),true)
	if room.has("error"):return await abort(str(room.error))
	if int(room.users) != 0:return await abort("room_owned_by_legacy_service")
	var current := await group(int(original.id),true)
	if current.has("error"):return await abort(str(current.error))
	if int(room.guild_id) != int(current.id):return await abort("group_room_changed")
	if current.server_scope != null and str(current.server_scope) != rooms.scope:return await abort("group_authority_not_migrated")
	var level := await rank(int(current.id),uid);var target_level := await rank(int(current.id),target)
	if level == -2 or target_level == -2:return await abort("ambiguous_group_membership")
	var owner := int(current.user_id) == uid or str(user.acc_guild_admin) == "1";var admin := Rules.admin(level) or str(user.acc_guild_admin) == "1"
	if method in ["groups.text","groups.settings","groups.badge","groups.colors","groups.delete","groups.admin.set","groups.admin.remove"] and not owner:return await abort("group_owner_required")
	if method in ["groups.accept","groups.decline","groups.remove"] and not admin and not (target == uid and method in ["groups.decline","groups.remove"]):return await abort("group_admin_required")
	if method not in ["groups.join","groups.favorite.set","groups.favorite.remove"] and (not Rules.integer(params.get("revision")) or int(params.revision) != int(current.revision)):return await abort("group_revision_conflict")
	var returned := {}
	match method:
		"groups.join":
			if level >= 0:await database.rollback();return await info(uid,int(current.id))
			if int(current.state) in [2,4]:return await abort("group_closed")
			var joined: Dictionary = await database.query("SELECT COUNT(*) AS total FROM guilds_members WHERE user_id=%d" % uid)
			var counts: Dictionary = await database.query("SELECT SUM(level_id<3) AS members,SUM(level_id=3) AS pending FROM guilds_members WHERE guild_id=%d" % int(current.id))
			if counts.has("error") or joined.has("error"):return await abort()
			if int(joined.rows[0].total) >= 100:return await abort("group_membership_limit")
			if int(counts.rows[0].members) >= 50000:return await abort("group_full")
			if int(current.state) == 1 and int(counts.rows[0].pending) >= 100:return await abort("group_requests_full")
			if not await write("INSERT INTO guilds_members(guild_id,user_id,level_id,member_since) VALUES(%d,%d,%d,%d)" % [int(current.id),uid,3 if int(current.state) == 1 else 2,now()]):return await abort()
		"groups.accept":
			if target_level != 3:return await abort("group_request_required")
			var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM guilds_members WHERE guild_id=%d AND level_id<3" % int(current.id))
			if count.has("error"):return await abort()
			if int(count.rows[0].total) >= 50000:return await abort("group_full")
			if not await write("UPDATE guilds_members SET level_id=2,member_since=%d WHERE guild_id=%d AND user_id=%d AND level_id=3" % [now(),int(current.id),target]):return await abort()
		"groups.decline","groups.remove":
			if target == int(current.user_id):return await abort("group_owner_cannot_leave")
			if target_level < 0 or method == "groups.decline" and target_level != 3:return await abort("group_member_not_found")
			if method == "groups.remove":
				returned = await stage_returns(cached,room,target,peer)
				if returned.has("error"):return await abort(str(returned.error))
			if not await write("DELETE FROM guilds_members WHERE guild_id=%d AND user_id=%d" % [int(current.id),target]) or not await write("UPDATE users_settings SET guild_id=0 WHERE user_id=%d AND guild_id=%d" % [target,int(current.id)]):return await abort()
		"groups.admin.set","groups.admin.remove":
			if target == int(current.user_id):return await abort("group_owner_rank_protected")
			if not Rules.member(target_level):return await abort("group_member_not_found")
			if not await write("UPDATE guilds_members SET level_id=%d WHERE guild_id=%d AND user_id=%d" % [1 if method == "groups.admin.set" else 2,int(current.id),target]):return await abort()
		"groups.favorite.set","groups.favorite.remove":
			if method == "groups.favorite.set" and not Rules.member(level):return await abort("group_member_required")
			var settings: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
			if settings.has("error"):return await abort()
			if settings.rows.size() > 1:return await abort("ambiguous_account_settings")
			if settings.rows.is_empty() and not await write("INSERT INTO users_settings(user_id) VALUES(%d)" % uid):return await abort()
			if not await write("UPDATE users_settings SET guild_id=%d WHERE user_id=%d" % [int(current.id) if method == "groups.favorite.set" else 0,uid]):return await abort()
		"groups.text":
			if not Rules.valid_text(params.get("name"),params.get("description")):return await abort("invalid_group_details")
			if (await rooms.catalog.rules()).has("error"):return await abort()
			if not await write("UPDATE guilds SET name=%s,description=%s WHERE id=%d" % [Mysql.sql_text(rooms.catalog.text.filter(params.name)),Mysql.sql_text(rooms.catalog.text.filter(params.description)),int(current.id)]):return await abort()
		"groups.settings":
			if not Rules.integer(params.get("state")) or int(params.state) not in [0,1,2,3,4] or not params.get("sharedRights") is bool:return await abort("invalid_group_settings")
			if not await write("UPDATE guilds SET state=%d,rights=%s WHERE id=%d" % [int(params.state),Mysql.sql_text("1" if params.sharedRights else "0"),int(current.id)]):return await abort()
		"groups.badge":
			var code := await badge(params)
			if code.has("error"):return await abort(str(code.error))
			if not await write("UPDATE guilds SET badge=%s WHERE id=%d" % [Mysql.sql_text(code.code),int(current.id)]):return await abort()
		"groups.colors":
			if not await valid_colors(params):return await abort("invalid_group_colors")
			if not await write("UPDATE guilds SET color_one=%d,color_two=%d WHERE id=%d" % [int(params.colorOne),int(params.colorTwo),int(current.id)]):return await abort()
		"groups.delete":
			var deleted := await delete_rows(int(current.id),int(room.id))
			if deleted.has("error"):return await abort(str(deleted.error))
	if method != "groups.delete":
		if not await write("INSERT INTO world_native_groups(group_id,server_scope,revision) VALUES(%d,%s,%d) ON DUPLICATE KEY UPDATE revision=revision+1" % [int(current.id),Mysql.sql_text(rooms.scope),int(current.revision)+1]):return await abort()
	if social.peer(uid) != peer:return await abort("native_group_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var result := {"backend":"godot","success":true,"groupId":int(current.id),"revision":int(current.revision)+1,"deleted":method == "groups.delete"}
	if not returned.is_empty():result._returns = returned
	return result
func delete_rows(id: int,room_id: int) -> Dictionary:
	decoration_cache.erase(id)
	for sql in ["UPDATE users_settings SET guild_id=0 WHERE guild_id=%d" % id,"DELETE c FROM guilds_forums_comments c JOIN guilds_forums_threads t ON t.id=c.thread_id WHERE t.guild_id=%d" % id,"DELETE FROM guilds_forums_threads WHERE guild_id=%d" % id,"DELETE FROM guild_forum_views WHERE guild_id=%d" % id,"DELETE FROM guilds_members WHERE guild_id=%d" % id,"DELETE FROM world_native_groups WHERE group_id=%d" % id,"UPDATE rooms SET guild_id=0 WHERE id=%d AND guild_id=%d" % [room_id,id],"DELETE FROM guilds WHERE id=%d" % id]:
		if not await write(sql):return {"error":"database_unavailable"}
	return {}
func stage_returns(cached: Dictionary,room: Dictionary,target: int,peer: int) -> Dictionary:
	var owned: Dictionary = await database.query("SELECT id FROM items WHERE room_id=%d AND user_id=%d ORDER BY id FOR UPDATE" % [int(room.id),target])
	if owned.has("error"):return {"error":"database_unavailable"}
	if owned.rows.is_empty():return {}
	if cached.is_empty():return {"error":"group_room_load_required"}
	var working := cached.duplicate();working.payload = cached.payload.duplicate();var affected: Array = [];var removed: Array = []
	for item in owned.rows:
		var staged: Dictionary = await rooms.inventory.mutate(int(room.owner_id),peer,"rooms.pickup",{"itemId":int(item.id)},int(room.id),working,true)
		if staged.has("error"):return staged
		working.payload.furniture = staged.items;working.geometry = staged.geometry;working.surfaces = staged.surfaces;affected.append_array(staged.affected);removed.append(staged.item)
	return {"items":working.payload.furniture,"geometry":working.geometry,"surfaces":working.surfaces,"affected":affected,"removed":removed,"owner":target}
func publish_returns(cached: Dictionary,staged: Dictionary) -> void:
	if cached.is_empty():return
	cached.payload.furniture = staged.items;cached.geometry = staged.geometry;cached.surfaces = staged.surfaces;rooms.runtime.index_pressure(cached);rooms.runtime.refresh_occupancy(cached)
	for item in staged.removed:rooms.runtime.emit_room(int(cached.id),"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":true})
	rooms.inventory.refresh_actors(cached,staged.affected)
	var recipient: int = social.peer(int(staged.owner))
	if recipient > 0:event.emit([recipient],"groups.inventory",{"returned":staged.removed.size()})
func publish(id: int,room_id: int,uid: int,target := 0) -> void:
	decoration_cache.erase(id)
	var recipients: Array = []
	# Only public metadata is broadcast; private requests and forum messages
	# are fetched again under each recipient's current permissions.
	for owner in social.sessions:
		var online: int = social.peer(int(owner))
		if online > 0 and not recipients.has(online):recipients.append(online)
	for owner in [uid,target]:
		var peer: int = social.peer(int(owner))
		if peer > 0 and not recipients.has(peer):recipients.append(peer)
	if rooms.runtime.rooms.has(room_id):
		for actor in rooms.runtime.rooms[room_id].actors.values():
			if not recipients.has(int(actor.peer)):recipients.append(int(actor.peer))
	var current := await group(id)
	if current.has("error") and current.error != "group_not_found":return
	var value := {"groupId":id,"roomId":room_id,"deleted":current.get("error") == "group_not_found","revision":int(current.get("revision",0))}
	if not current.has("error"):value.badge = str(current.badge);value.name = str(current.name)
	for live in rooms.runtime.rooms.values():
		for item in live.payload.get("furniture",[]):
			if int(item.get("guild_id",0)) != id:continue
			var updated := await decorate(item)
			if updated.has("error"):continue
			item.erase("object_data");item.merge(updated,true)
			rooms.runtime.emit_room(int(live.id),"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":false,"item":item})
	event.emit(recipients,"groups.changed",value)
func decorate(item: Dictionary) -> Dictionary:
	var result := item.duplicate();var id := int(item.get("guild_id",0))
	if id <= 0 or str(item.interaction_type) not in ["guild_furni","guild_forum"]:return result
	if not decoration_cache.has(id):
		var selected: Dictionary = await database.query("SELECT g.badge,a.firstvalue AS primaryColor,b.firstvalue AS secondaryColor FROM guilds g LEFT JOIN guilds_elements a ON a.type='symbol_color' AND a.id=g.color_one LEFT JOIN guilds_elements b ON b.type='background_color' AND b.id=g.color_two WHERE g.id=%d" % id)
		if selected.has("error"):return {"error":"database_unavailable"}
		decoration_cache[id] = {} if selected.rows.is_empty() else selected.rows[0]
	var data: Dictionary = decoration_cache[id]
	result.erase("object_data")
	if not data.is_empty():result.object_data = {"type":2,"values":[str(item.extra_data),str(id),str(data.badge),str(data.get("primaryColor","eeeeee")),str(data.get("secondaryColor","4b4b4b"))]}
	return result
