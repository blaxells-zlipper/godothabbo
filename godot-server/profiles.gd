extends RefCounted
## Public profiles and own persistent settings. Client-supplied identity is
## never a write target. The caller serializes SQL through the normal server.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
const BOOLEANS := {"blockRoomInvites":"block_roominvites","oldChat":"old_chat","blockCameraFollow":"block_camera_follow","ignoreBots":"ignore_bots","ignorePets":"ignore_pets"}
const VOLUMES := {"system":"volume_system","furniture":"volume_furni","music":"volume_trax"}
var progression;var database;var moderation;var social;var rooms
var names: Dictionary = {}
var wardrobe
var nux
var levels
func _init(authority):
	progression = authority;database = authority.database;moderation = authority.moderation;social = authority.social;rooms = authority.rooms
	wardrobe = preload("res://profile_wardrobe.gd").new(self)
	nux = preload("res://profile_nux.gd").new(self)
	levels = preload("res://profile_levels.gd").new(self)
func peer_closed(_uid: int,peer: int):names.erase(peer);progression.safety_quiz.peer_closed(peer);nux.peer_closed(peer)
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not progression.enabled:return {"error":"native_profiles_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_profile_session_required"}
	var caller: Dictionary = await moderation.account(uid)
	if caller.has("error"):return caller
	if method == "profile.data":return await data(uid,params)
	if method == "profile.friends":return await friends(params)
	if method == "profile.badges":return await badges(uid,params)
	if method == "profile.preferences":return await preferences(uid)
	if method in ["profile.level.state","profile.level.save","profile.level.pass.buy"]:return await levels.execute(uid,peer,method,params)
	if method in ["profile.safety_quiz.start","profile.safety_quiz.submit"]:return await progression.execute(uid,peer,method,params)
	if method in ["profile.nux.state","profile.nux.start","profile.nux.advance","profile.nux.claim","profile.nux.finish"]:
		return await nux.execute(uid,peer,method,params)
	if method == "profile.wardrobe":
		var found: Dictionary = await database.query("SELECT id,slot_id,look,gender FROM users_wardrobe WHERE user_id=%d ORDER BY slot_id,id" % uid)
		return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","looks":found.rows}
	if method not in ["profile.badges.wear","profile.motto","profile.preferences.save","profile.wardrobe.save","profile.wardrobe.apply","profile.name.check","profile.name.confirm"]:return {"error":"unknown_profile_method"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	caller = await moderation.account(uid,true)
	if caller.has("error"):return await moderation.abort(str(caller.error))
	var settings: Dictionary = await database.query("SELECT id,allow_name_change FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if settings.has("error") or settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
	var result: Dictionary
	match method:
		"profile.badges.wear":result = await wear(uid,params)
		"profile.motto":result = await motto(uid,params)
		"profile.preferences.save":result = await save_preferences(uid,params)
		"profile.wardrobe.save":result = await save_wardrobe(uid,params)
		"profile.wardrobe.apply":result = await wardrobe.apply(uid,params)
		_:result = await rename(uid,peer,caller,method,params,str(settings.rows[0].allow_name_change) == "1")
	if result.has("error"):return await moderation.abort(str(result.error))
	if social.peer(uid) != peer:return await moderation.abort("native_profile_session_required")
	if (await database.commit()).has("error"):
		names.erase(peer)
		if result.has("motto") or result.get("renamed",false) or result.get("applied",false):
			var member: Dictionary = rooms.runtime.membership.get(uid,{})
			var invalidated: Array = []
			if not member.is_empty():invalidated.append(int(member.room))
			if result.get("renamed",false):
				for room in rooms.runtime.rooms.values():
					if int(room.payload.get("ownerId",0)) == uid and not invalidated.has(int(room.id)):invalidated.append(int(room.id))
			for id in invalidated:rooms.invalidate(int(id))
		return {"error":"database_commit_uncertain"}
	if method == "profile.name.check" and result.get("available",false):names[peer] = {"uid":uid,"value":str(params.name),"expires":moderation.now()+300}
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if method == "profile.preferences.save" and not member.is_empty():
		var actor: Dictionary = rooms.runtime.rooms[int(member.room)].actors[uid]
		for key in ["ignoreBots","ignorePets"]:
			if params.preferences.has(key):actor[BOOLEANS[key]] = bool(params.preferences[key])
	if result.has("motto"):
		if not member.is_empty():
			var actor: Dictionary = rooms.runtime.rooms[int(member.room)].actors[uid]
			actor.motto = str(result.motto)
			rooms.runtime.emit_room(int(member.room),"rooms.profile",{"userId":uid,"name":str(actor.name),"motto":str(actor.motto)})
	if result.get("renamed",false):publish_name(uid,peer,str(result.name))
	if result.has("awards"):await progression.publish(uid,result.awards)
	if result.get("applied",false):
		member = rooms.runtime.membership.get(uid,{})
		var unit: Dictionary = rooms.runtime.rooms.get(int(member.get("room",0)),{}).get("actors",{}).get(uid,{})
		if int(member.get("peer",0))==peer and not unit.is_empty():
			unit.figure = str(result.figure);unit.gender = str(result.gender)
			if not unit.has("pet_appearance"):rooms.runtime.emit_room(int(member.room),"rooms.figure",{"userId":uid,"figure":str(result.figure),"gender":str(result.gender)})
		if social.peer(uid)==peer:progression.event.emit([peer],"profile.look",{"userId":uid,"figure":str(result.figure),"gender":str(result.gender)})
		social.notify_users(social.followers.get(uid,{}).keys())
	if method == "profile.badges.wear":
		var worn: Dictionary = await progression.worn(uid)
		if worn.has("error"):return worn
		result.badges = worn.badges
		if not member.is_empty():rooms.runtime.emit_room(int(member.room),"profile.badges",{"userId":uid,"badges":worn.badges})
	result.backend = "godot";return result
func data(viewer: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("userId")) or int(params.userId) <= 0:return {"error":"invalid_profile_user"}
	var uid := int(params.userId)
	var found: Dictionary = await database.query("SELECT u.id,u.username,u.look,u.gender,u.motto,u.account_created,u.last_online,COALESCE(s.achievement_score,0) AS achievement_score,COALESCE(s.respects_received,0) AS respects_received,COALESCE(s.guild_id,0) AS guild_id,EXISTS(SELECT 1 FROM messenger_friendrequests q WHERE q.user_from_id=%d AND q.user_to_id=u.id) AS requested FROM users u LEFT JOIN users_settings s ON s.user_id=u.id WHERE u.id=%d AND u.disabled='0' ORDER BY s.id LIMIT 1" % [viewer,uid])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"profile_not_found"}
	var links: Dictionary = await database.query("SELECT user_one_id,COUNT(*) AS friends,MAX(user_two_id=%d) AS linked FROM messenger_friendships WHERE user_one_id IN(%d,%d) GROUP BY user_one_id" % [uid,viewer,uid])
	if links.has("error"):return {"error":"database_unavailable"}
	var groups: Dictionary = await database.query("SELECT g.id,g.name,g.badge,g.color_one,g.color_two,g.user_id FROM guilds g JOIN guilds_members m ON m.guild_id=g.id WHERE m.user_id=%d AND m.level_id<3 ORDER BY g.id" % uid)
	if groups.has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = found.rows[0];user.online = social.peer(uid) > 0;user.offlineSeconds = maxi(0,moderation.now()-int(user.last_online));user.groups = groups.rows;user.friend = 0;user.friends = 0
	if rooms.football.enabled and rooms.football.uniforms.looks.has(uid):user.look = str(rooms.football.uniforms.looks[uid].actor.figure)
	for entry in links.rows:
		if int(entry.user_one_id) == viewer:user.friend = int(entry.linked)
		if int(entry.user_one_id) == uid:user.friends = int(entry.friends)
	return {"backend":"godot","profile":user}
func friends(params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("userId")) or int(params.userId) <= 0:return {"error":"invalid_profile_user"}
	var found: Dictionary = await database.query("SELECT f.relation,u.id,u.username,u.look,u.motto FROM messenger_friendships f JOIN users u ON u.id=f.user_two_id WHERE f.user_one_id=%d AND f.relation BETWEEN 1 AND 3 AND u.disabled='0' ORDER BY f.relation,u.id LIMIT 5001" % int(params.userId))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 5000:return {"error":"profile_relations_streaming_required"}
	var selected: Array = []
	for relation in [1,2,3]:
		var group: Array = found.rows.filter(func(row):return int(row.relation) == relation)
		if group.is_empty():continue
		var entry: Dictionary = group.pick_random().duplicate();entry.count = group.size();selected.append(entry)
	return {"backend":"godot","friends":selected}
func badges(uid: int,params: Dictionary) -> Dictionary:
	var target: Variant = params.get("userId",uid)
	if not Rules.integer(target) or int(target) <= 0:return {"error":"invalid_profile_user"}
	if int(target) != uid:return await progression.worn(int(target))
	var found: Dictionary = await database.query("SELECT id,badge_code,slot_id FROM users_badges WHERE user_id=%d ORDER BY id LIMIT 5001" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 5000:return {"error":"badge_streaming_required"}
	return {"backend":"godot","badges":found.rows}
func preferences(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT volume_system,volume_furni,volume_trax,old_chat,block_roominvites,block_camera_follow,ui_flags,chat_color,ignore_bots,ignore_pets FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2" % uid)
	if found.has("error") or found.rows.size() != 1:return {"error":"account_settings_unavailable"}
	return {"backend":"godot","preferences":found.rows[0]}
func save_preferences(uid: int,params: Dictionary) -> Dictionary:
	if not params.get("preferences") is Dictionary or params.preferences.size() > 9:return {"error":"invalid_profile_preferences"}
	var values: Dictionary = params.preferences;var assignments: Array[String] = []
	for key in values:
		if BOOLEANS.has(key):
			if not values[key] is bool:return {"error":"invalid_profile_preferences"}
			assignments.append("`%s`=%s" % [BOOLEANS[key],Mysql.sql_text("1" if values[key] else "0")])
		elif VOLUMES.has(key):
			if not Rules.integer(values[key]) or int(values[key]) < 0 or int(values[key]) > 100:return {"error":"invalid_profile_volume"}
			assignments.append("`%s`=%d" % [VOLUMES[key],int(values[key])])
		elif key == "uiFlags":
			if not Rules.integer(values[key]):return {"error":"invalid_profile_preferences"}
			assignments.append("ui_flags=%d" % int(values[key]))
		else:return {"error":"invalid_profile_preference_key"}
	if not assignments.is_empty() and not await moderation.write("UPDATE users_settings SET %s WHERE user_id=%d" % [",".join(assignments),uid]):return {"error":"database_unavailable"}
	return {"success":true}
func filtered(uid: int,value: String) -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('hotel.wordfilter.enabled','hotel.wordfilter.normalise')")
	if found.has("error"):return {"error":"database_unavailable"}
	var config := {"hotel.wordfilter.enabled":"1","hotel.wordfilter.normalise":"1"}
	for row in found.rows:config[str(row.key)] = str(row.value)
	if config["hotel.wordfilter.enabled"] != "1":return {"text":value}
	var words: Dictionary = await database.query("SELECT `key`,replacement,mute FROM wordfilter ORDER BY `key`")
	if words.has("error"):return {"error":"database_unavailable"}
	var filter := Text.new();filter.words = words.rows;filter.normalise = config["hotel.wordfilter.normalise"] == "1"
	var compared := filter.normalized(value) if filter.normalise else value
	for word in words.rows:
		if int(word.mute) > 0 and compared.to_lower().contains(str(word.key).to_lower()):
			var muted: Dictionary = await moderation.stage_filter_mute(uid,int(word.mute))
			if muted.has("error"):return muted
	return {"text":filter.filter(value)}
func motto(uid: int,params: Dictionary) -> Dictionary:
	if not params.get("motto") is String or Text.java_length(params.motto) > 4096 or params.motto.to_utf8_buffer().has(0):return {"error":"invalid_profile_motto"}
	var filtered_text := await filtered(uid,params.motto)
	if filtered_text.has("error"):return filtered_text
	var setting: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='motto.max_length'")
	if setting.has("error"):return {"error":"database_unavailable"}
	var limit := 38 if setting.rows.is_empty() else int(setting.rows[0].value);var result := {"success":true,"unchanged":true}
	if Text.java_length(str(filtered_text.text)) <= mini(127,limit):
		if not await moderation.write("UPDATE users SET motto=%s WHERE id=%d" % [Mysql.sql_text(filtered_text.text),uid]):return {"error":"database_unavailable"}
		result.motto = str(filtered_text.text);result.unchanged = false
	var award: Dictionary = await progression.awards.progress(uid,"Motto")
	if award.has("error"):return award
	result.awards = [award];return result
func wear(uid: int,params: Dictionary) -> Dictionary:
	if not params.get("badges") is Array or params.badges.size() > 5:return {"error":"invalid_badge_selection"}
	var selected: Array = [];var slots: Array = [];var ids: Array = []
	for entry in params.badges:
		if not entry is Dictionary or not Rules.integer(entry.get("slot")) or int(entry.slot) < 1 or int(entry.slot) > 5 or not entry.get("code") is String or Text.java_length(entry.code) > 32:return {"error":"invalid_badge_selection"}
		var found: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s ORDER BY id LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(str(entry.code).to_lower())])
		if found.has("error"):return {"error":"database_unavailable"}
		if found.rows.is_empty() or slots.has(int(entry.slot)) or ids.has(int(found.rows[0].id)):continue
		slots.append(int(entry.slot));ids.append(int(found.rows[0].id));selected.append({"id":int(found.rows[0].id),"slot":int(entry.slot)})
	if not await moderation.write("UPDATE users_badges SET slot_id=0 WHERE user_id=%d" % uid):return {"error":"database_unavailable"}
	for entry in selected:
		if not await moderation.write("UPDATE users_badges SET slot_id=%d WHERE id=%d AND user_id=%d" % [int(entry.slot),int(entry.id),uid]):return {"error":"database_unavailable"}
	return {"success":true}
func save_wardrobe(uid: int,params: Dictionary) -> Dictionary:
	if params.get("useCurrent",false)==true:
		var current: Dictionary = await database.query("SELECT look,gender FROM users WHERE id=%d" % uid)
		if current.has("error") or current.rows.is_empty():return {"error":"database_unavailable"}
		params = {"slot":params.get("slot"),"look":str(current.rows[0].look),"gender":str(current.rows[0].gender).to_upper()}
	if not Rules.integer(params.get("slot")) or int(params.slot) < 0 or int(params.slot) > 100 or not params.get("look") is String or Text.java_length(params.look) > 256 or params.look.to_utf8_buffer().has(0) or str(params.get("gender","")) not in ["M","F"]:return {"error":"invalid_wardrobe_look"}
	var found: Dictionary = await database.query("SELECT id FROM users_wardrobe WHERE user_id=%d AND slot_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % [uid,int(params.slot)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 1:return {"error":"ambiguous_wardrobe_slot"}
	var sql := "INSERT INTO users_wardrobe(user_id,slot_id,look,gender) VALUES(%d,%d,%s,%s)" % [uid,int(params.slot),Mysql.sql_text(params.look),Mysql.sql_text(params.gender)] if found.rows.is_empty() else "UPDATE users_wardrobe SET look=%s,gender=%s WHERE id=%d AND user_id=%d" % [Mysql.sql_text(params.look),Mysql.sql_text(params.gender),int(found.rows[0].id),uid]
	return {"error":"database_unavailable"} if not await moderation.write(sql) else {"success":true}
static func valid_name(value: Variant) -> bool:
	if not value is String or Text.java_length(value) < 3 or Text.java_length(value) > 15:return false
	for character in value:
		if character not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890_-=!?@:,.":return false
	return true
func rename(uid: int,peer: int,caller: Dictionary,method: String,params: Dictionary,allowed: bool) -> Dictionary:
	if not allowed:return {"error":"name_change_not_allowed"}
	if not valid_name(params.get("name")):return {"error":"invalid_profile_name"}
	var name := str(params.name);var current: Dictionary = await database.query("SELECT username FROM users WHERE id=%d" % uid)
	if current.has("error") or current.rows.is_empty():return {"error":"account_unavailable"}
	if method == "profile.name.confirm" and name.nocasecmp_to(str(caller.username)) == 0:
		if not await moderation.write("UPDATE users_settings SET allow_name_change='0' WHERE user_id=%d" % uid):return {"error":"database_unavailable"}
		return {"success":true,"renamed":false}
	if method == "profile.name.confirm":
		var checked: Dictionary = names.get(peer,{})
		if int(checked.get("uid",0)) != uid or str(checked.get("value","")) != name or int(checked.get("expires",0)) <= moderation.now():return {"error":"name_check_required"}
	var used: Dictionary = await database.query("SELECT id FROM users WHERE username=%s LIMIT 1 FOR UPDATE" % Mysql.sql_text(name))
	if used.has("error"):return {"error":"database_unavailable"}
	if not used.rows.is_empty():return {"error":"username_exists"}
	var filtered_name := await filtered(uid,name)
	if filtered_name.has("error"):return filtered_name
	if str(filtered_name.text).nocasecmp_to(name) != 0:return {"error":"invalid_profile_name"}
	if method == "profile.name.check":return {"available":true,"name":name}
	return await stage_name(uid,str(current.rows[0].username),name)
func stage_name(uid: int,old_name: String,name: String) -> Dictionary:
	var legacy: Dictionary = await database.query("SELECT id FROM rooms WHERE owner_id=%d AND users>0 LIMIT 1" % uid)
	if legacy.has("error"):return {"error":"database_unavailable"}
	if not legacy.rows.is_empty():return {"error":"room_owned_by_legacy_service"}
	for sql in ["UPDATE users SET username=%s WHERE id=%d" % [Mysql.sql_text(name),uid],"UPDATE users_settings SET allow_name_change='0' WHERE user_id=%d" % uid,"UPDATE rooms SET owner_name=%s WHERE owner_id=%d" % [Mysql.sql_text(name),uid],"INSERT INTO namechange_log(user_id,old_name,new_name,timestamp) VALUES(%d,%s,%s,%d)" % [uid,Mysql.sql_text(old_name),Mysql.sql_text(name),moderation.now()]]:
		if not await moderation.write(sql):return {"error":"database_unavailable"}
	return {"success":true,"renamed":true,"name":name}
func publish_name(uid: int,peer: int,name: String) -> void:
	names.erase(peer)
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if not member.is_empty():
		var actor: Dictionary = rooms.runtime.rooms[int(member.room)].actors[uid]
		actor.name = name
		rooms.runtime.emit_room(int(member.room),"rooms.profile",{"userId":uid,"name":name,"motto":str(actor.motto)})
	for room in rooms.runtime.rooms.values():
		if int(room.payload.get("ownerId",0)) == uid:room.payload.ownerName = name
	social.notify_users(social.followers.get(uid,{}).keys())
