extends RefCounted
## Original room invitations and friend-finding use real native presence.
## An invitation is ephemeral; accepting it still uses normal room admission.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Text = preload("res://room_text.gd")
var profiles;var progression;var moderation;var database;var rooms;var social
func _init(authority):profiles = authority;progression = authority.progression;moderation = authority.moderation;database = authority.database;rooms = authority.rooms;social = authority.social
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not progression.enabled:return {"error":"native_social_extensions_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_social_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if method == "friends.find":return await find_room(uid)
	if method != "friends.invite":return {"error":"unknown_social_extension"}
	if not params.get("users") is Array or params.users.size() > 100 or not params.get("message") is String or Text.java_length(params.message) > 255 or params.message.to_utf8_buffer().has(0):return {"error":"invalid_room_invitation"}
	var ids: Array = [uid];var requested: Array = []
	for id in params.users:
		if not Rules.integer(id) or int(id) < 0:return {"error":"invalid_room_invitation"}
		if int(id) > 0 and not requested.has(int(id)):requested.append(int(id))
		if int(id) > 0 and not ids.has(int(id)):ids.append(int(id))
	ids.sort()
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var targets: Array = []
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if int(id) == uid and account.has("error"):return await moderation.abort(str(account.error))
		if account.has("error") or social.peer(int(id)) <= 0:continue
		var settings: Dictionary = await database.query("SELECT block_roominvites,mute_end_timestamp FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % int(id))
		if settings.has("error"):return await moderation.abort()
		if settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
		if int(id) == uid and int(settings.rows[0].mute_end_timestamp) > moderation.now():return await moderation.abort("account_muted")
		if requested.has(int(id)) and str(settings.rows[0].block_roominvites) != "1":targets.append({"uid":int(id),"peer":social.peer(int(id))})
	var filtered: Dictionary = await profiles.filtered(uid,params.message)
	if filtered.has("error"):return await moderation.abort(str(filtered.error))
	if social.peer(uid) != peer:return await moderation.abort("native_social_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var count := 0;var room := int(rooms.runtime.membership.get(uid,{}).get("room",0))
	for target in targets:
		if social.peer(int(target.uid)) != int(target.peer):continue
		social.event.emit([int(target.peer)],"friends.invitation",{"userId":uid,"name":str(user.username),"message":str(filtered.text),"roomId":room});count += 1
	return {"backend":"godot","success":true,"delivered":count}
func find_room(uid: int) -> Dictionary:
	var user: Dictionary = await database.query("SELECT u.rank,p.acc_enteranyroom FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
	if user.has("error") or user.rows.is_empty():return {"error":"account_unavailable"}
	var candidates: Array = rooms.runtime.rooms.values().filter(func(room):return not room.actors.is_empty());candidates.shuffle()
	for room in candidates:
		if not await rooms.owns(int(room.id)):continue
		var source: Dictionary = await database.query("SELECT r.id,c.min_rank FROM rooms r LEFT JOIN navigator_flatcats c ON c.id=r.category WHERE r.id=%d" % int(room.id))
		if source.has("error"):return {"error":"database_unavailable"}
		if source.rows.is_empty():continue
		if source.rows[0].min_rank != null and int(source.rows[0].min_rank) > int(user.rows[0].rank):continue
		return {"backend":"godot","found":true,"roomId":int(room.id)}
	return {"backend":"godot","found":false}
