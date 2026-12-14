extends RefCounted
## Staged native messenger. Java-owned live accounts cannot be mutated here.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Catalog = preload("res://room_catalog.gd")
const Categories = preload("res://social_categories.gd")
const Inbox = preload("res://social_inbox.gd")
const Receipts = preload("res://native_receipts.gd")
signal event(recipients: Array, topic: String, payload: Dictionary)
var database
var rooms
var moderation
var shadow_bans
var extensions
var category_service
var inbox
var sessions: Dictionary = {}
var watching: Dictionary = {}
var followers: Dictionary = {}
var dirty: Dictionary = {}
var last_chat: Dictionary = {}
var clock_millis: Callable = func():return Time.get_ticks_msec()

func _init(connection, authority) -> void:
	database = connection; rooms = authority
	category_service = Categories.new(self);inbox = Inbox.new(self)

func peer(uid: int) -> int:
	var id := int(sessions.get(uid,0))
	if id > 0 and (not rooms.peer_alive.is_valid() or rooms.peer_alive.call(id,uid)): return id
	if rooms.runtime.membership.has(uid):
		id = int(rooms.runtime.membership[uid].peer)
		if not rooms.peer_alive.is_valid() or rooms.peer_alive.call(id,uid): return id
	return 0

func activate(uid: int, id: int) -> void:
	sessions[uid] = id; dirty[uid] = true

func changed_presence(uid: int) -> void: dirty[uid] = true

func peer_closed(uid: int, id: int) -> void:
	if int(sessions.get(uid,0)) != id: return
	sessions.erase(uid); dirty[uid] = true
	for target in watching.get(uid,[]):
		if followers.has(target): followers[target].erase(uid)
	watching.erase(uid)

func flush_presence() -> void:
	for uid in dirty.keys():
		var recipients: Array = []
		for watcher in followers.get(uid,{}):
			var target := peer(int(watcher))
			if target > 0: recipients.append(target)
		if not recipients.is_empty(): event.emit(recipients,"friends.presence",{"userId":int(uid),"online":peer(int(uid)) > 0,"inRoom":rooms.runtime.membership.has(uid)})
	dirty.clear()
	var now := int(clock_millis.call())
	for uid in last_chat.keys():
		if now-int(last_chat[uid]) > 60000: last_chat.erase(uid)

func notify_users(ids: Array, topic := "friends.changed", data: Dictionary = {}) -> void:
	var recipients: Array = []
	for uid in ids:
		var id := peer(int(uid))
		if id > 0 and not recipients.has(id): recipients.append(id)
	if not recipients.is_empty(): event.emit(recipients,topic,data)

static func account_error(rows: Array, uid: int) -> String:
	for row in rows:
		if int(row.id) == uid:
			if str(row.disabled) != "0": return "account_unavailable"
			if str(row.online) == "1": return "account_owned_by_legacy_service"
			return ""
	return "account_unavailable"

func accounts(ids: Array, lock := false) -> Dictionary:
	var values: Array[String] = []
	for id in ids:
		if not values.has(str(int(id))): values.append(str(int(id)))
	var sql := "SELECT u.id,u.username,u.look,u.gender,u.motto,u.rank,u.disabled,u.online,s.user_id AS settings_id,s.max_friends,s.block_friendrequests,s.block_following,s.mute_end_timestamp,p.acc_infinite_friends,p.acc_can_stalk FROM users u LEFT JOIN users_settings s ON s.user_id=u.id LEFT JOIN permissions p ON p.id=u.rank WHERE u.id IN (%s) ORDER BY u.id%s" % [",".join(values)," FOR UPDATE OF u,s" if lock else ""]
	var result: Dictionary = await database.query(sql)
	if result.has("error"): return {"error":"database_unavailable"}
	# HabboStats.load creates missing settings with the original SQL defaults.
	# Lock existing user rows first in mutations, before creating child rows.
	var initialized := false
	for row in result.rows:
		if row.settings_id == null and str(row.online) == "0" and str(row.disabled) == "0":
			var prepared: Dictionary = await database.query("INSERT INTO users_settings(user_id) VALUES(%d) ON DUPLICATE KEY UPDATE user_id=users_settings.user_id" % int(row.id))
			if prepared.has("error"): return {"error":"database_unavailable"}
			initialized = true
	if initialized: result = await database.query(sql)
	if result.has("error"): return {"error":"database_unavailable"}
	return result

static func find(rows: Array, uid: int) -> Dictionary:
	for row in rows:
		if int(row.id) == uid: return row
	return {}

func execute(uid: int, id: int, method: String, params: Dictionary) -> Dictionary:
	if not rooms.enabled(): return {"error":"native_rooms_not_enabled"}
	if peer(uid) != id: return {"error":"native_social_session_required"}
	if method in ["friends.invite","friends.find"]:
		return await extensions.execute(uid,id,method,params) if extensions != null else {"error":"native_social_extensions_not_enabled"}
	if method == "friends.state": return await state(uid)
	if method == "friends.search": return await search(uid,params)
	if method == "friends.follow": return await follow(uid,params)
	if method in Categories.METHODS:return await category_service.execute(uid,id,method,params)
	if method == "friends.inbox":return await inbox.list(uid,id)
	if method == "friends.inbox.ack":return await inbox.acknowledge(uid,id,params)
	if method not in ["friends.request","friends.accept","friends.decline","friends.remove","friends.relation","friends.message","friends.privacy"]: return {"error":"unknown_social_method"}
	var target := 0
	if method == "friends.request":
		if not params.get("name") is String or Text.java_length(params.name) > 25 or params.name.is_empty(): return {"error":"invalid_friend_name"}
		var lookup: Dictionary = await database.query("SELECT id FROM users WHERE username=%s LIMIT 1" % Mysql.sql_text(params.name))
		if lookup.has("error"): return {"error":"database_unavailable"}
		if lookup.rows.is_empty(): return {"error":"friend_not_found"}
		target = int(lookup.rows[0].id)
	elif method != "friends.privacy" and not (method == "friends.decline" and params.get("all",false) == true):
		if not rooms.valid_id(params.get("userId")): return {"error":"invalid_friend"}
		target = int(params.userId)
	if target == uid: return {"error":"cannot_friend_self"}
	if method == "friends.relation" and (not Catalog.integer(params.get("relation")) or int(params.relation) < 0 or int(params.relation) > 3): return {"error":"invalid_friend_relation"}
	if method == "friends.message" and not params.get("message") is String: return {"error":"invalid_private_message"}
	if method == "friends.message" and params.has("request") and not Receipts.valid(params.request):return {"error":"invalid_operation_request"}
	if method == "friends.privacy" and (not params.get("blockRequests") is bool or not params.get("blockFollowing") is bool): return {"error":"invalid_social_privacy"}
	var started: Dictionary = await database.begin()
	if started.has("error"): return {"error":"database_unavailable"}
	var result := await mutate(uid,target,method,params)
	if result.has("error"): await database.rollback(); return result
	if peer(uid)!=id:await database.rollback();return {"error":"native_social_session_required"}
	var committed: Dictionary = await database.commit()
	if committed.has("error"):
		notify_users([uid,target],"friends.resync")
		return {"error":"database_commit_uncertain"}
	if result.get("changed",false):
		if method == "friends.remove":
			if followers.has(uid): followers[uid].erase(target)
			if followers.has(target): followers[target].erase(uid)
		elif method == "friends.accept":
			if not followers.has(uid): followers[uid] = {}
			if not followers.has(target): followers[target] = {}
			followers[uid][target] = true; followers[target][uid] = true
		notify_users([uid,target])
	if result.get("queued",false) and not result.get("replayed",false):
		var recipient := peer(target)
		if recipient>0 and recipient==int(result.get("recipient",0)):
			event.emit([recipient],"friends.message",{"messageId":int(result.messageId),"userId":uid,"name":str(result.sender),"message":str(result.message),"timestamp":int(result.timestamp)})
			result.delivered = true
		else:
			result.offline = recipient<=0
			if recipient>0:notify_users([target],"friends.inbox.changed")
	elif result.get("delivered",false) and not result.get("_shadow_echo",false):
		# Presence may change while SQL is in flight. Never emit to an unrelated
		# replacement peer or claim that a closed socket received a message.
		var recipient := peer(target)
		if recipient == int(result.recipient): event.emit([recipient],"friends.message",{"userId":uid,"name":str(result.sender),"message":str(result.message),"timestamp":int(result.timestamp)})
		else: result.delivered = false; result["offline"] = true
	result.erase("recipient"); result.erase("sender");result.erase("_shadow_echo")
	result["backend"] = "godot"
	return result

func state(uid: int) -> Dictionary:
	var user := await accounts([uid])
	if user.has("error"): return user
	var error := account_error(user.rows,uid)
	if not error.is_empty(): return {"error":error}
	var result: Dictionary = await database.query("SELECT u.id,u.username AS name,u.look AS figure,u.gender,u.motto,u.online AS legacy_online,f.relation,f.category,f.friends_since FROM messenger_friendships f JOIN users u ON u.id=f.user_two_id WHERE f.user_one_id=%d ORDER BY u.id,f.id LIMIT 5001" % uid)
	var requests: Dictionary = await database.query("SELECT u.id,u.username AS name,u.look AS figure FROM messenger_friendrequests r JOIN users u ON u.id=r.user_from_id WHERE r.user_to_id=%d ORDER BY u.id,r.id LIMIT 5001" % uid)
	var categories: Dictionary = await database.query("SELECT id,name FROM messenger_categories WHERE user_id=%d ORDER BY id" % uid)
	if result.has("error") or requests.has("error") or categories.has("error"): return {"error":"database_unavailable"}
	if result.rows.size() > 5000 or requests.rows.size() > 5000: return {"error":"social_streaming_pending"}
	for target in watching.get(uid,[]):
		if followers.has(target): followers[target].erase(uid)
	watching[uid] = []
	var friends: Array = []; var seen := {}; var incoming: Array = []; var requested := {}
	for value in result.rows:
		var target := int(value.id)
		if seen.has(target): continue
		seen[target] = true; watching[uid].append(target)
		if not followers.has(target): followers[target] = {}
		followers[target][uid] = true
		value["online"] = peer(target) > 0 or str(value.legacy_online) == "1"
		value["native"] = peer(target) > 0; value["inRoom"] = rooms.runtime.membership.has(target)
		friends.append(value)
	for value in requests.rows:
		if requested.has(int(value.id)): continue
		requested[int(value.id)] = true; value["request"] = true; incoming.append(value)
	return {"backend":"godot","friends":friends,"requests":incoming,"categories":categories.rows,"limit":int(user.rows[0].max_friends),"infinite":str(user.rows[0].acc_infinite_friends) == "1","blockRequests":str(user.rows[0].block_friendrequests) == "1","blockFollowing":str(user.rows[0].block_following) == "1"}

func mutate(uid: int, target: int, method: String, params: Dictionary) -> Dictionary:
	var locked := await accounts([uid,target] if target > 0 else [uid],true)
	if locked.has("error"): return locked
	for account_id in [uid,target] if target > 0 else [uid]:
		var error := account_error(locked.rows,int(account_id))
		if not error.is_empty(): return {"error":error}
	var user := find(locked.rows,uid); var other := find(locked.rows,target)
	if method == "friends.privacy":
		return await saved("UPDATE users_settings SET block_friendrequests=%s,block_following=%s WHERE user_id=%d" % [Mysql.sql_text("1" if params.blockRequests else "0"),Mysql.sql_text("1" if params.blockFollowing else "0"),uid])
	if method == "friends.decline" and params.get("all",false) == true: return await saved("DELETE FROM messenger_friendrequests WHERE user_to_id=%d" % uid)
	var pair := "(user_one_id=%d AND user_two_id=%d) OR (user_one_id=%d AND user_two_id=%d)" % [uid,target,target,uid]
	if method == "friends.remove": return await saved("DELETE FROM messenger_friendships WHERE "+pair)
	if method == "friends.decline": return await saved("DELETE FROM messenger_friendrequests WHERE (user_to_id=%d AND user_from_id=%d) OR (user_to_id=%d AND user_from_id=%d)" % [uid,target,target,uid])
	var friendship: Dictionary = await database.query("SELECT id FROM messenger_friendships WHERE user_one_id=%d AND user_two_id=%d LIMIT 1" % [uid,target])
	if friendship.has("error"): return {"error":"database_unavailable"}
	if method in ["friends.message","friends.relation"]:
		if method == "friends.message":
			if params.has("request"):
				var previous: Dictionary = await inbox.lookup(uid,target,str(params.request),Text.java_cut(params.message,255))
				if previous.has("error"):return previous
				if previous.has("receipt"):return previous.receipt
			if int(user.mute_end_timestamp) > int(Time.get_unix_time_from_system()): return {"error":"account_muted"}
			var now := int(clock_millis.call())
			if last_chat.has(uid) and now-int(last_chat[uid]) < 750: return {"error":"private_message_rate_limited"}
			last_chat[uid] = now
		if friendship.rows.is_empty(): return {"error":"friendship_required"}
		if method == "friends.relation": return await saved("UPDATE messenger_friendships SET relation=%d WHERE user_one_id=%d AND user_two_id=%d" % [int(params.relation),uid,target])
		return await message(uid,target,params.message,user,str(params.get("request","")))
	if not friendship.rows.is_empty():
		if method == "friends.accept": return await saved("DELETE FROM messenger_friendrequests WHERE (user_to_id=%d AND user_from_id=%d) OR (user_to_id=%d AND user_from_id=%d)" % [uid,target,target,uid])
		return {"changed":false,"alreadyFriends":true}
	if method == "friends.request" and str(other.block_friendrequests) == "1": return {"error":"friend_requests_blocked"}
	var counts: Dictionary = await database.query("SELECT user_one_id,COUNT(DISTINCT user_two_id) AS n FROM messenger_friendships WHERE user_one_id IN (%d,%d) GROUP BY user_one_id" % [uid,target])
	if counts.has("error"): return {"error":"database_unavailable"}
	for owner in locked.rows:
		var amount := 0
		for count in counts.rows:
			if int(count.user_one_id) == int(owner.id): amount = int(count.n); break
		if str(owner.acc_infinite_friends) != "1" and amount >= int(owner.max_friends): return {"error":"friend_limit_reached" if int(owner.id) == uid else "recipient_friend_limit_reached"}
	var requests: Dictionary = await database.query("SELECT id FROM messenger_friendrequests WHERE (user_to_id=%d AND user_from_id=%d) OR (user_to_id=%d AND user_from_id=%d) LIMIT 1" % [uid,target,target,uid])
	if requests.has("error"): return {"error":"database_unavailable"}
	if method == "friends.request":
		if not requests.rows.is_empty(): return {"changed":false,"pending":true}
		return await saved("INSERT INTO messenger_friendrequests(user_to_id,user_from_id) VALUES(%d,%d)" % [target,uid])
	if requests.rows.is_empty(): return {"error":"friend_request_required"}
	var removed := await saved("DELETE FROM messenger_friendrequests WHERE (user_to_id=%d AND user_from_id=%d) OR (user_to_id=%d AND user_from_id=%d)" % [uid,target,target,uid])
	if removed.has("error"): return removed
	return await saved("INSERT INTO messenger_friendships(user_one_id,user_two_id,friends_since) VALUES(%d,%d,%d),(%d,%d,%d)" % [uid,target,int(Time.get_unix_time_from_system()),target,uid,int(Time.get_unix_time_from_system())])

func saved(sql: String) -> Dictionary:
	var result: Dictionary = await database.query(sql)
	return {"error":"database_unavailable"} if result.has("error") else {"changed":int(result.get("affected",0)) > 0}

func message(uid: int, target: int, value: String, user: Dictionary, request := "") -> Dictionary:
	if shadow_bans!=null:
		var status: Dictionary = await shadow_bans.status(uid)
		if status.has("error"):return status
		if status.active:return {"delivered":true,"message":Text.java_cut(value,255),"timestamp":int(Time.get_unix_time_from_system()),"_shadow_echo":true}
	var recipient := peer(target)
	if recipient <= 0 and request.is_empty(): return {"delivered":false,"offline":true}
	var settings: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('hotel.wordfilter.messenger','hotel.wordfilter.normalise','save.private.chats','hotel.messenger.offline.messaging.enabled')")
	if settings.has("error"): return {"error":"database_unavailable"}
	var config := {"hotel.wordfilter.messenger":"1","hotel.wordfilter.normalise":"1","save.private.chats":"0","hotel.messenger.offline.messaging.enabled":"0"}
	for entry in settings.rows: config[str(entry.key)] = str(entry.value)
	if recipient<=0 and config["hotel.messenger.offline.messaging.enabled"] not in ["1","true"]:return {"delivered":false,"offline":true}
	var body := Text.java_cut(value,255)
	var value_text := body
	if config["hotel.wordfilter.messenger"] == "1":
		var words: Dictionary = await database.query("SELECT w.key,w.replacement,w.mute FROM wordfilter w ORDER BY w.key")
		if words.has("error"): return {"error":"database_unavailable"}
		var filter := Text.new(); filter.normalise = config["hotel.wordfilter.normalise"] == "1"; filter.words = words.rows
		var comparable := filter.normalized(value_text) if filter.normalise else value_text
		for word in words.rows:
			if int(word.mute) > 0 and comparable.to_lower().contains(str(word.key).to_lower()):
				if moderation == null or not moderation.enabled:return {"error":"moderation_side_effect_pending"}
				var muted: Dictionary = await moderation.stage_filter_mute(uid,int(word.mute))
				if muted.has("error"):return muted
		value_text = filter.filter(value_text)
	var stamp := int(Time.get_unix_time_from_system())
	if config["save.private.chats"] == "1":
		var logged := await saved("INSERT INTO chatlogs_private(user_from_id,user_to_id,message,timestamp) VALUES(%d,%d,%s,%d)" % [uid,target,Mysql.sql_text(value_text),stamp])
		if logged.has("error"): return logged
	if not request.is_empty():
		var queued: Dictionary = await inbox.stage(uid,target,request,body,value_text,stamp,recipient>0)
		if not queued.has("error"):queued.recipient = recipient;queued.sender = str(user.username)
		return queued
	return {"delivered":true,"recipient":recipient,"sender":str(user.username),"message":value_text,"timestamp":stamp}

func follow(uid: int, params: Dictionary) -> Dictionary:
	if not rooms.valid_id(params.get("userId")): return {"error":"invalid_friend"}
	var target := int(params.userId); var result := await accounts([uid,target])
	if result.has("error"): return result
	for account_id in [uid,target]:
		var error := account_error(result.rows,account_id)
		if not error.is_empty(): return {"error":error}
	var linked: Dictionary = await database.query("SELECT 1 FROM messenger_friendships WHERE user_one_id=%d AND user_two_id=%d LIMIT 1" % [uid,target])
	if linked.has("error"): return {"error":"database_unavailable"}
	if linked.rows.is_empty(): return {"error":"friendship_required"}
	if peer(target) <= 0: return {"error":"friend_offline"}
	if str(find(result.rows,target).block_following) == "1" and str(find(result.rows,uid).acc_can_stalk) != "1": return {"error":"friend_following_blocked"}
	if not rooms.runtime.membership.has(target): return {"error":"friend_not_in_room"}
	# Returning an ID never bypasses rooms.open's password, ban or capacity checks.
	return {"backend":"godot","roomId":int(rooms.runtime.membership[target].room),"sameRoom":rooms.runtime.membership.has(uid) and int(rooms.runtime.membership[uid].room) == int(rooms.runtime.membership[target].room)}

func search(uid: int, params: Dictionary) -> Dictionary:
	if not params.get("name") is String: return {"error":"invalid_friend_name"}
	var user := await accounts([uid])
	if user.has("error"): return user
	var error := account_error(user.rows,uid)
	if not error.is_empty(): return {"error":error}
	var term := Text.java_cut(str(params.name).replace(" ","").to_lower(),15)
	if term.is_empty(): return {"backend":"godot","users":[]}
	var setting: Dictionary = await database.query("SELECT e.value FROM emulator_settings e WHERE e.key='hotel.messenger.search.maxresults' LIMIT 1")
	if setting.has("error"): return {"error":"database_unavailable"}
	var maximum := int(setting.rows[0].value) if not setting.rows.is_empty() else 50
	if maximum < 0 or maximum > 5000: return {"error":"social_streaming_pending"}
	var result: Dictionary = await database.query("SELECT u.id,u.username AS name,u.look AS figure,u.gender,u.motto FROM users u WHERE u.username LIKE %s ORDER BY u.username LIMIT %d" % [Mysql.sql_text("%"+term+"%"),maximum])
	if result.has("error"): return {"error":"database_unavailable"}
	return {"backend":"godot","users":result.rows}
