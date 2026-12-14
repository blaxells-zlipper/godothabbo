extends RefCounted
## Own achievement/talent state and original finite activity callbacks. No API
## accepts an arbitrary achievement name, amount, reward or owner from clients.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Text = preload("res://room_text.gd")
const SEEN := {"forum.can.read.seen":"SelfModForumCanReadSeen","forum.can.post.seen":"SelfModForumCanPostSeen","forum.can.start.thread.seen":"SelfModForumCanPostThrdSeen","forum.can.moderate.seen":"SelfModForumCanModerateSeen","room.settings.doormode.seen":"SelfModDoorModeSeen","room.settings.walkthrough.seen":"SelfModWalkthroughSeen","room.settings.chat.scrollspeed.seen":"SelfModChatScrollSpeedSeen","room.settings.chat.hearrange.seen":"SelfModChatHearRangeSeen","room.settings.chat.floodfilter.seen":"SelfModChatFloodFilterSeen"}
signal event(recipients: Array,topic: String,payload: Dictionary)
var database;var rooms;var social;var moderation;var awards;var talents
var safety_quiz
var enabled := false
func _init(authority,active := false):
	moderation = authority;database = authority.database;rooms = authority.rooms;social = authority.social;enabled = active
	awards = preload("res://pet_awards.gd").new(database);talents = preload("res://talent_tracks.gd").new(database)
	safety_quiz = preload("res://safety_quiz.gd").new(self)
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_progression_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_progression_session_required"}
	var account: Dictionary = await moderation.account(uid)
	if account.has("error"):return account
	if method == "achievements.state":return await state(uid)
	if method == "achievements.configuration":return await configuration()
	if method == "talents.state":return await track(uid,params)
	var names: Array[String] = []
	if method in ["profile.safety_quiz","profile.safety_quiz.start"]:return safety_quiz.start(uid,peer)
	if method == "profile.safety_quiz.submit":return await safety_quiz.submit(uid,peer,params)
	if method == "profile.activity":
		for field in ["type","value","action"]:
			if not params.get(field,"") is String or Text.java_length(str(params.get(field,""))) > 100:return {"error":"invalid_user_activity"}
		if str(params.get("type",""))=="Quiz":return {"error":"safety_quiz_answers_required"}
		if SEEN.has(str(params.get("action",""))):names.append(SEEN[str(params.action)])
	else:return {"error":"unknown_progression_method"}
	return await activities(uid,peer,names)
func activities(uid: int,peer: int,names: Array) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await moderation.account(uid,true)
	if account.has("error"):return await moderation.abort(str(account.error))
	var changed: Array = []
	for name in names:
		var result: Dictionary = await awards.progress(uid,name)
		if result.has("error"):return await moderation.abort(str(result.error))
		changed.append(result)
	if social.peer(uid) != peer:return await moderation.abort("native_progression_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	await publish(uid,changed);return {"backend":"godot","success":true,"awards":changed}
func publish(uid: int,changed: Array):
	var peer: int = social.peer(uid)
	if peer > 0:event.emit([peer],"achievements.changed",{"awards":changed})
	var badges_changed: bool = changed.any(func(row):return row.get("unlocked",false) or row.has("talents"))
	if badges_changed:
		var member: Dictionary = rooms.runtime.membership.get(uid,{})
		if not member.is_empty():
			var badges := await worn(uid)
			if not badges.has("error"):rooms.runtime.emit_room(int(member.room),"profile.badges",{"userId":uid,"badges":badges.badges})
func worn(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,badge_code,slot_id FROM users_badges WHERE user_id=%d AND slot_id BETWEEN 1 AND 5 ORDER BY slot_id,id" % uid)
	return {"error":"database_unavailable"} if found.has("error") else {"backend":"godot","badges":found.rows}
func configuration() -> Dictionary:
	var found: Dictionary = await database.query("SELECT name,level,progress_needed FROM achievements ORDER BY name,level")
	if found.has("error"):return {"error":"database_unavailable"}
	var names := {}
	for row in found.rows:
		var name := str(row.name)
		if name.begins_with("ACH_"):name = name.replace("ACH_","")
		if not names.has(name):names[name] = {"name":name,"levels":[]}
		names[name].levels.append({"level":int(row.level),"progress":int(row.progress_needed)})
	return {"backend":"godot","achievements":names.values()}
func state(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,name,category,level,progress_needed,points,reward_type,reward_amount FROM achievements ORDER BY name,level,id")
	var saved: Dictionary = await database.query("SELECT achievement_name,progress FROM users_achievements WHERE user_id=%d" % uid)
	var settings: Dictionary = await database.query("SELECT achievement_score FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2" % uid)
	if found.has("error") or saved.has("error") or settings.has("error"):return {"error":"database_unavailable"}
	if settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
	var progress := {};var groups := {}
	for row in saved.rows:progress[str(row.achievement_name)] = int(row.progress)
	for row in found.rows:
		var name := str(row.name)
		if not groups.has(name):groups[name] = {"id":int(row.id),"name":name,"category":str(row.category),"definitions":[],"progress":int(progress.get(name,0))}
		groups[name].definitions.append(row)
	for group in groups.values():
		group.level = int(awards.achieved(group.definitions,int(group.progress)).get("level",0));group.maxLevel = group.definitions.size()
		group.next = {}
		for row in group.definitions:
			if int(row.level) == int(group.level)+1:group.next = row;break
	return {"backend":"godot","achievements":groups.values(),"score":int(settings.rows[0].achievement_score)}
func track(uid: int,params: Dictionary) -> Dictionary:
	var kind := str(params.get("type","citizenship")).to_lower()
	if kind not in ["citizenship","helper"]:return {"error":"invalid_talent_type"}
	var config: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.talenttrack.enabled'")
	if config.has("error"):return {"error":"database_unavailable"}
	if config.rows.is_empty() or str(config.rows[0].value) != "1":return {"backend":"godot","enabled":false,"tracks":[]}
	var loaded: Dictionary = await talents.definitions()
	if loaded.has("error"):return loaded
	var saved: Dictionary = await database.query("SELECT achievement_name,progress FROM users_achievements WHERE user_id=%d" % uid)
	var settings: Dictionary = await database.query("SELECT talent_track_citizenship_level,talent_track_helpers_level,perk_trade FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2" % uid)
	if saved.has("error") or settings.has("error"):return {"error":"database_unavailable"}
	if settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
	var progress := {}
	for row in saved.rows:progress[str(row.achievement_name)] = int(row.progress)
	var rows: Array = loaded.rows.filter(func(row):return str(row.type) == kind)
	for row in rows:
		var entries: Array = []
		for id in row.requirements:entries.append({"id":int(id),"name":str(loaded.names[id]),"required":int(row.requirements[id]),"progress":int(progress.get(str(loaded.names[id]),-1))})
		row.requirements = entries
	return {"backend":"godot","enabled":true,"type":kind,"level":int(settings.rows[0]["talent_track_citizenship_level" if kind == "citizenship" else "talent_track_helpers_level"]),"trade":str(settings.rows[0].perk_trade) == "1","tracks":rows}
