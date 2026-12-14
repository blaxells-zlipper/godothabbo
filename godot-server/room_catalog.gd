extends RefCounted
## Room metadata and transactional lifecycle. Runtime actors are changed only
## after a confirmed SQL commit by native_rooms.gd.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
var database
var protected_home: Callable
var protected_dungeon: Callable
var groups
var scope: String
var text = Text.new()
const STATES := ["open","locked","password","invisible"]

func _init(connection, server_scope := "main") -> void:
	database = connection; scope = server_scope

static func integer(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and float(value) >= -2147483648 and float(value) <= 2147483647

func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":error}

func account(uid: int, lock := false) -> Dictionary:
	var query: Dictionary = await database.query("SELECT u.id,u.username,u.rank,u.online,u.disabled,u.home_room,p.acc_anyroomowner FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d%s" % [uid," FOR UPDATE" if lock else ""])
	if query.has("error"): return {"error":"database_unavailable"}
	if query.rows.is_empty() or str(query.rows[0].disabled) != "0": return {"error":"account_unavailable"}
	if lock and str(query.rows[0].online) == "1": return {"error":"account_owned_by_legacy_service"}
	return query.rows[0]

func room(id: int, lock := false) -> Dictionary:
	var query: Dictionary = await database.query("SELECT * FROM rooms WHERE id=%d%s" % [id," FOR UPDATE" if lock else ""])
	if query.has("error"): return {"error":"database_unavailable"}
	return query.rows[0] if not query.rows.is_empty() else {"error":"room_not_found"}

func rules() -> Dictionary:
	var query: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('hotel.users.max.rooms','hotel.users.max.rooms.hc','hotel.room.tags.staff','hotel.wordfilter.enabled','hotel.wordfilter.normalise')")
	if query.has("error"): return {"error":"database_unavailable"}
	var result := {"hotel.users.max.rooms":"25","hotel.users.max.rooms.hc":"35","hotel.room.tags.staff":"staff;official;habbo","hotel.wordfilter.enabled":"1","hotel.wordfilter.normalise":"1"}
	for setting in query.rows: result[str(setting.key)] = str(setting.value)
	text.normalise = result["hotel.wordfilter.normalise"] == "1"; text.words = []
	if result["hotel.wordfilter.enabled"] == "1":
		query = await database.query("SELECT w.key,w.replacement FROM wordfilter w ORDER BY w.key")
		if query.has("error"): return {"error":"database_unavailable"}
		text.words = query.rows
	return result

func metadata(uid: int) -> Dictionary:
	var user := await account(uid)
	if user.has("error"): return user
	var config := await rules()
	if config.has("error"): return config
	var categories: Dictionary = await database.query("SELECT id,caption AS name,max_user_count AS capacity_limit FROM navigator_flatcats WHERE min_rank<=%d ORDER BY order_num,id" % int(user.rank))
	var models: Dictionary = await database.query("SELECT name,club_only FROM room_models WHERE name LIKE 'model_%%' AND LENGTH(heightmap)<=65536 ORDER BY name")
	var subscription: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,int(Time.get_unix_time_from_system())])
	var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM rooms WHERE owner_id=%d" % uid)
	if categories.has("error") or models.has("error") or subscription.has("error") or count.has("error"): return {"error":"database_unavailable"}
	return {"backend":"godot","categories":categories.rows,"models":models.rows,"count":int(count.rows[0].total),"limit":int(config["hotel.users.max.rooms.hc"] if not subscription.rows.is_empty() else config["hotel.users.max.rooms"])}

func create(uid: int, params: Dictionary) -> Dictionary:
	for field in ["name","description","model"]:
		if not params.get(field) is String: return {"error":"invalid_room_details"}
	for field in ["capacity","category","trade"]:
		if not integer(params.get(field)): return {"error":"invalid_room_details"}
	if int(params.capacity) > 250 or int(params.trade) > 2 or Text.java_length(Text.java_trim(params.name)) < 3 or Text.java_length(params.name) > 25 or Text.java_length(params.description) > 128: return {"error":"invalid_room_details"}
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"): return await abort(str(user.error))
	var config := await rules()
	if config.has("error"): return await abort()
	if text.filter(params.name) != params.name or text.filter(params.description) != params.description: return await abort("room_text_rejected")
	var model: Dictionary = await database.query("SELECT 1 FROM room_models WHERE name=%s LIMIT 1" % Mysql.sql_text(params.model))
	var category: Dictionary = await database.query("SELECT 1 FROM navigator_flatcats WHERE id=%d AND min_rank<=%d LIMIT 1" % [int(params.category),int(user.rank)])
	if model.has("error") or category.has("error"): return await abort()
	if model.rows.is_empty() or category.rows.is_empty(): return await abort("invalid_room_model_or_category")
	var meta := await metadata(uid)
	if meta.has("error"): return await abort()
	if int(meta.count) >= int(meta.limit): return await abort("room_limit_reached")
	var inserted: Dictionary = await database.query("INSERT INTO rooms(owner_id,owner_name,name,description,model,users_max,category,trade_mode) VALUES(%d,%s,%s,%s,%s,%d,%d,%d)" % [uid,Mysql.sql_text(user.username),Mysql.sql_text(params.name),Mysql.sql_text(params.description),Mysql.sql_text(params.model),int(params.capacity),int(params.category),int(params.trade)])
	if inserted.has("error"): return await abort()
	var id := int(inserted.insert_id)
	var registered: Dictionary = await database.query("INSERT INTO world_native_rooms(room_id,created_by,server_scope) VALUES(%d,%d,%s)" % [id,uid,Mysql.sql_text(scope)])
	if registered.has("error"): return await abort()
	var committed: Dictionary = await database.commit()
	return {"error":"database_commit_uncertain","roomId":id} if committed.has("error") else {"backend":"godot","roomId":id,"name":params.name,"created":true}

func settings(uid: int, id: int) -> Dictionary:
	var user := await account(uid); var current := await room(id)
	if user.has("error"): return user
	if current.has("error"): return current
	if int(current.owner_id) != uid and str(user.acc_anyroomowner) != "1": return {"error":"room_owner_required"}
	var category: Dictionary = await database.query("SELECT max_user_count FROM navigator_flatcats WHERE id=%d LIMIT 1" % int(current.category))
	if category.has("error"): return {"error":"database_unavailable"}
	var tags: Array = []
	for tag in str(current.tags).split(";",false): tags.append(tag)
	return {"backend":"godot","id":id,"name":current.name,"description":current.description,"door":STATES.find(str(current.state)),"hasPassword":not str(current.password).is_empty(),"capacity":int(current.users_max),"capacity_limit":int(category.rows[0].max_user_count) if not category.rows.is_empty() else 250,"category":int(current.category),"tags":tags,"trade":int(current.trade_mode),"pets":str(current.allow_other_pets) == "1","food":str(current.allow_other_pets_eat) == "1","walkthrough":str(current.allow_walkthrough) == "1","hide_walls":str(current.allow_hidewall) == "1","wall_thickness":int(current.thickness_wall),"floor_thickness":int(current.thickness_floor),"moderation":[int(current.who_can_mute),int(current.who_can_kick),int(current.who_can_ban)],"chat":[int(current.chat_mode),int(current.chat_weight),int(current.chat_speed),int(current.chat_hearing_distance),int(current.chat_protection)]}

func save(uid: int, id: int, params: Dictionary) -> Dictionary:
	if not params.get("options") is Dictionary or not params.get("password","") is String: return {"error":"invalid_room_details"}
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true); var current := await room(id,true)
	if user.has("error"): return await abort(str(user.error))
	if current.has("error"): return await abort(str(current.error))
	if int(current.owner_id) != uid and str(user.acc_anyroomowner) != "1": return await abort("room_owner_required")
	if int(current.users) > 0: return await abort("room_owned_by_legacy_service")
	if int(current.guild_id) > 0 and (groups == null or not groups.enabled): return await abort("room_guild_authority_pending")
	var data: Dictionary = params.options
	for field in ["name","description"]:
		if not data.get(field) is String: return await abort("invalid_room_details")
	for field in ["door","capacity","category","trade","wall_thickness","floor_thickness"]:
		if not integer(data.get(field)): return await abort("invalid_room_details")
	for field in ["pets","food","walkthrough","hide_walls"]:
		if not data.get(field) is bool: return await abort("invalid_room_details")
	for pair in [["moderation",3],["chat",5]]:
		if not data.get(pair[0]) is Array or data[pair[0]].size() != int(pair[1]) or not data[pair[0]].all(integer): return await abort("invalid_room_details")
	if not data.get("tags") is Array or not data.tags.all(func(tag):return tag is String): return await abort("invalid_room_tags")
	if Text.java_trim(data.name).is_empty() or Text.java_length(data.name) > 60 or Text.java_length(data.description) > 255 or int(data.door) < 0: return await abort("invalid_room_details")
	var config := await rules()
	if config.has("error"): return await abort()
	if text.filter(data.name) != data.name or text.filter(data.description) != data.description: return await abort("room_text_rejected")
	var password: String = params.get("password","")
	var state: String = STATES[int(data.door)%4]
	if state == "password" and password.is_empty() and str(current.password).is_empty(): return await abort("room_password_required")
	var tags: Array[String] = []
	for tag in data.tags.slice(0,2):
		if Text.java_length(tag) > 15: return await abort("invalid_room_tags")
		if not tags.has(tag): tags.append(tag)
	var tag_text := "" if tags.is_empty() else ";".join(tags)+";"
	if text.filter(tag_text) != tag_text: return await abort("room_text_rejected")
	if not tag_text.is_empty():
		for restricted in str(config["hotel.room.tags.staff"]).split(";",true):
			if tag_text.contains(restricted): return await abort("room_staff_tags_forbidden")
	var category: Dictionary = await database.query("SELECT 1 FROM navigator_flatcats WHERE id=%d AND min_rank<=%d LIMIT 1" % [int(data.category),int(user.rank)])
	if category.has("error"): return await abort()
	var values := {"name":Text.java_cut(data.name,50),"description":Text.java_cut(data.description,250),"password":str(current.password) if password.is_empty() else Text.java_cut(password,20),"state":state,"users_max":int(data.capacity),"category":int(current.category) if category.rows.is_empty() else int(data.category),"tags":tag_text,"trade_mode":int(data.trade),"allow_other_pets":"1" if data.pets else "0","allow_other_pets_eat":"1" if data.food else "0","allow_walkthrough":"1" if data.walkthrough else "0","allow_hidewall":"1" if data.hide_walls else "0","thickness_wall":int(data.wall_thickness),"thickness_floor":int(data.floor_thickness),"who_can_mute":int(data.moderation[0]),"who_can_kick":int(data.moderation[1]),"who_can_ban":int(data.moderation[2]),"chat_mode":int(data.chat[0]),"chat_weight":int(data.chat[1]),"chat_speed":int(data.chat[2]),"chat_hearing_distance":int(data.chat[3]) if int(data.chat[3]) == -2147483648 else absi(int(data.chat[3])),"chat_protection":int(data.chat[4])}
	var assignments: Array[String] = []
	for column in values: assignments.append(column+"="+(str(values[column]) if values[column] is int else Mysql.sql_text(values[column])))
	var saved: Dictionary = await database.query("UPDATE rooms SET %s WHERE id=%d" % [",".join(assignments),id])
	if saved.has("error"): return await abort()
	# Read the persisted representation while the transaction still owns its
	# locks. A failed response read must roll back, never conceal a known commit.
	var confirmed: Dictionary = await settings(uid,id)
	if confirmed.has("error"): return await abort(str(confirmed.error))
	var committed: Dictionary = await database.commit()
	if committed.has("error"): return {"error":"database_commit_uncertain","roomId":id}
	return confirmed

func delete(uid: int, id: int, companion_removal: Callable = Callable(), lock_owners: Array = [], current_session: Callable = Callable()) -> Dictionary:
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	for owner in lock_owners:
		var locked: Dictionary = await account(int(owner),true)
		if locked.has("error"):return await abort(str(locked.error))
	var user := await account(uid,true); var current := await room(id,true)
	if user.has("error"): return await abort(str(user.error))
	if current.has("error"): return await abort(str(current.error))
	if int(current.owner_id) != uid and str(user.acc_anyroomowner) != "1": return await abort("room_owner_required")
	if int(user.home_room) == id: return await abort("home_room_cannot_be_deleted")
	if protected_home.is_valid():
		var home: Dictionary = await protected_home.call(id)
		if home.has("error"): return await abort(str(home.error))
		if not home.is_empty(): return await abort("home_room_cannot_be_deleted")
	if protected_dungeon.is_valid():
		var dungeon: Dictionary = await protected_dungeon.call(id)
		if dungeon.has("error"): return await abort(str(dungeon.error))
		if not dungeon.is_empty(): return await abort("dungeon_cannot_be_deleted")
	if int(current.users) > 0: return await abort("room_owned_by_legacy_service")
	if int(current.guild_id) > 0:
		if groups == null or not groups.enabled:return await abort("room_guild_authority_pending")
		var guild: Dictionary = await groups.group(int(current.guild_id),true)
		if guild.has("error"):return await abort(str(guild.error))
		var deleted: Dictionary = await groups.delete_rows(int(current.guild_id),id)
		if deleted.has("error"):return await abort(str(deleted.error))
	var companions: Dictionary = await database.query("SELECT (SELECT COUNT(*) FROM bots WHERE room_id=%d)+(SELECT COUNT(*) FROM users_pets WHERE room_id=%d) AS count" % [id,id])
	var furniture: Dictionary = await database.query("SELECT id,user_id FROM items WHERE room_id=%d LIMIT 5001 FOR UPDATE" % id)
	if companions.has("error") or furniture.has("error"): return await abort()
	if int(companions.rows[0].count) > 0 and not companion_removal.is_valid(): return await abort("room_companion_authority_pending")
	if furniture.rows.size() > 5000: return await abort("room_streaming_pending")
	var returned_companions := {}
	if companion_removal.is_valid():
		returned_companions = await companion_removal.call()
		if not returned_companions.has("error") and not returned_companions.has("pets"):returned_companions = {"error":"room_companion_removal_failed"}
		if returned_companions.has("error"):return await abort(str(returned_companions.error))
	# Preserve owner and item data; the original plate resets on pickup.
	var returned: Dictionary = await database.query("UPDATE items SET room_id=0,extra_data=IF(item_id IN (SELECT id FROM items_base WHERE interaction_type IN ('pressureplate','dice')),'0',extra_data) WHERE room_id=%d" % id)
	if returned.has("error"): return await abort()
	for table in ["room_models_custom","room_rights","room_votes","room_wordfilter","world_native_rooms"]:
		var column := "id" if table == "room_models_custom" else "room_id"
		var removed: Dictionary = await database.query("DELETE FROM %s WHERE %s=%d" % [table,column,id])
		if removed.has("error"): return await abort()
	var removed: Dictionary = await database.query("DELETE FROM rooms WHERE id=%d" % id)
	if removed.has("error"): return await abort()
	if current_session.is_valid() and not current_session.call():return await abort("room_connection_closed")
	var committed: Dictionary = await database.commit()
	if committed.has("error"):return {"error":"database_commit_uncertain","roomId":id}
	var result := {"backend":"godot","deleted":true,"roomId":id,"returned":furniture.rows,"removedGroupId":int(current.guild_id)}
	if companion_removal.is_valid():result._returns = returned_companions
	return result
