extends RefCounted
## Server-only lifecycle callbacks. No client can supply a progress name,
## amount, previous login timestamp or offline queue owner.
const Mysql = preload("res://mysql.gd")
var progression;var moderation;var database;var social
signal reconnect_required(uid: int,peer: int)
var sessions := {}
var next_update := 0
var pending: Array = []
func _init(authority):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;next_update = moderation.now()+300
func peer_closed(uid: int,peer: int):
	if int(sessions.get(uid,{}).get("peer",0)) == peer:sessions.erase(uid)
func login(uid: int,peer: int) -> Dictionary:
	if not progression.enabled:return {"disabled":true}
	if social.peer(uid) != peer:return {"error":"native_progression_session_required"}
	if int(sessions.get(uid,{}).get("peer",0)) == peer:return {"unchanged":true}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await moderation.account(uid,true)
	if account.has("error"):return await moderation.abort(str(account.error))
	var user: Dictionary = await database.query("SELECT last_online,account_created FROM users WHERE id=%d FOR UPDATE" % uid)
	var settings: Dictionary = await database.query("SELECT id,login_streak FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	var saved: Dictionary = await database.query("SELECT achievement_name,progress FROM users_achievements WHERE user_id=%d FOR UPDATE" % uid)
	if user.has("error") or settings.has("error") or saved.has("error"):return await moderation.abort()
	if user.rows.is_empty() or settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
	var now: int = moderation.now();var last := int(user.rows[0].last_online);var progress := {};var changed: Array = [];var steps: Array = []
	for row in saved.rows:progress[str(row.achievement_name)] = int(row.progress)
	var streak := int(settings.rows[0].login_streak)
	if not progress.has("Login"):steps.append(["Login",1])
	else:
		var days := int(float(now-last)/86400.0)
		if days == 1:
			if int(progress.Login) == streak:steps.append(["Login",1])
			streak += 1
		# Original UsernameEvent constructed Date(lastOnline) without *1000 in
		# its final branch. Keep that branch's actual numeric comparison.
		elif days < 1 and int(last/1000)-now > 86400:streak = 0
	if not progress.has("RegistrationDuration"):steps.append(["RegistrationDuration",0])
	else:
		var age := int(float(now-int(user.rows[0].account_created))/86400.0)
		if age > int(progress.RegistrationDuration):steps.append(["RegistrationDuration",age-int(progress.RegistrationDuration)])
	if not progress.has("TraderPass"):steps.append(["TraderPass",1])
	for step in steps:
		var award: Dictionary = await progression.awards.progress(uid,str(step[0]),int(step[1]))
		if award.has("error"):return await moderation.abort(str(award.error))
		changed.append(award)
	var queue: Dictionary = await database.query("SELECT achievement_id,amount FROM users_achievements_queue WHERE user_id=%d FOR UPDATE" % uid)
	var definitions: Dictionary = await database.query("SELECT id,name FROM achievements ORDER BY id")
	if queue.has("error") or definitions.has("error"):return await moderation.abort()
	var canonical := {};var names := {}
	for row in definitions.rows:
		if not names.has(str(row.name)):canonical[int(row.id)] = str(row.name);names[str(row.name)] = true
	for row in queue.rows:
		if not canonical.has(int(row.achievement_id)):continue
		var award: Dictionary = await progression.awards.progress(uid,str(canonical[int(row.achievement_id)]),int(row.amount))
		if award.has("error"):return await moderation.abort(str(award.error))
		changed.append(award)
	if not await moderation.write("DELETE FROM users_achievements_queue WHERE user_id=%d" % uid) or not await moderation.write("UPDATE users_settings SET login_streak=%d WHERE id=%d AND user_id=%d" % [streak,int(settings.rows[0].id),uid]) or not await moderation.write("UPDATE users SET last_online=%d WHERE id=%d" % [now,uid]):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_progression_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	sessions[uid] = {"peer":peer,"started":now,"updated":now,"previousOnline":last}
	await progression.publish(uid,changed)
	return {"backend":"godot","awards":changed,"offlineEntries":queue.rows.size(),"loginStreak":streak}
func needs_work() -> bool:
	return progression.enabled and (not pending.is_empty() or not sessions.is_empty() and moderation.now() >= next_update)
func step() -> Dictionary:
	if pending.is_empty():
		next_update = moderation.now()+300;pending = sessions.keys()
	if pending.is_empty():return {}
	var uid := int(pending.pop_front());var session: Dictionary = sessions.get(uid,{})
	if session.is_empty() or social.peer(uid) != int(session.peer):return {}
	var peer := int(session.peer);var now: int = moderation.now();var seconds := maxi(0,now-int(session.updated));var minutes := int(float(seconds)/60.0)
	if (await database.begin()).has("error"):pending.push_front(uid);return {"error":"database_unavailable"}
	var account: Dictionary = await moderation.account(uid,true)
	if account.has("error"):return await moderation.abort(str(account.error))
	var result: Dictionary = await progression.awards.progress(uid,"AllTimeHotelPresence",minutes)
	if result.has("error"):return await moderation.abort(str(result.error))
	if not await moderation.write("UPDATE users_settings SET online_time=online_time+%d WHERE user_id=%d" % [seconds,uid]):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_progression_session_required")
	if (await database.commit()).has("error"):
		# A five-minute pulse has no original durable receipt. Do not retry it
		# after an uncertain commit and multiply elapsed progress or online time.
		sessions.erase(uid);reconnect_required.emit(uid,peer);return {"error":"database_commit_uncertain"}
	session.updated = now;await progression.publish(uid,[result]);return {"backend":"godot","minutes":minutes,"seconds":seconds}
