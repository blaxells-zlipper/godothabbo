extends RefCounted
## Called inside the moderation transaction. Installed ladder semantics include
## the previous level's mute hours and the original ban seconds conversion.
const Mysql = preload("res://mysql.gd")
var owner;var database
func _init(authority):owner = authority;database = owner.database
func preset(uid: int,target: int,user: Dictionary,topic: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT t.id,p.ban_for,p.mute_for,p.message FROM support_cfh_topics t LEFT JOIN support_issue_presets p ON p.id=t.default_sanction WHERE t.id=%d" % topic)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"invalid_report_topic"}
	var rule: Dictionary = found.rows[0]
	if rule.ban_for == null:return {"effect":"NONE","disconnect":false}
	if int(rule.ban_for) < 0 or int(rule.mute_for) < 0:return {"error":"invalid_sanction_configuration"}
	if int(rule.ban_for) > 0:
		if not owner.valid_text(rule.message,200):return {"error":"invalid_sanction_configuration"}
		if not await owner.write("INSERT INTO bans(user_id,ip,machine_id,user_staff_id,timestamp,ban_expire,ban_reason,type,cfh_topic) VALUES(%d,%s,%s,%d,%d,%d,%s,'account',%d)" % [target,Mysql.sql_text(user.ip_current),Mysql.sql_text(user.machine_id),uid,owner.now(),mini(2147483647,owner.now()+int(rule.ban_for)*86400),Mysql.sql_text(rule.message),topic]):return {"error":"database_unavailable"}
		return {"effect":"BAN","disconnect":true,"message":str(rule.message)}
	if int(rule.mute_for) > 0 and owner.social.peer(target) > 0:
		var settings: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % target)
		if settings.has("error") or settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
		if not await owner.write("UPDATE users_settings SET mute_end_timestamp=%d WHERE user_id=%d" % [mini(2147483647,owner.now()+int(rule.mute_for)*86400),target]):return {"error":"database_unavailable"}
		return {"effect":"MUTE","disconnect":false}
	return {"effect":"NONE","disconnect":false}
func stage(uid: int,target: int,user: Dictionary,params: Dictionary) -> Dictionary:
	var mode := str(params.get("mode","alert"))
	if mode not in ["alert","mute","ban","trade"]:return {"error":"invalid_sanction_mode"}
	var topic: Variant = params.get("topicId",-1)
	if not preload("res://room_catalog.gd").integer(topic) or int(topic) < -1:return {"error":"invalid_report_topic"}
	if int(topic) >= 0:
		var found: Dictionary = await database.query("SELECT id FROM support_cfh_topics WHERE id=%d" % int(topic))
		if found.has("error"):return {"error":"database_unavailable"}
		if found.rows.is_empty():return {"error":"invalid_report_topic"}
	if mode != "ban" and owner.social.peer(target) <= 0:return {"error":"moderation_target_offline"}
	var setting: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.sanctions.enabled'")
	if setting.has("error"):return {"error":"database_unavailable"}
	var enabled: bool = setting.rows.is_empty() or str(setting.rows[0].value) == "1"
	var effect := "ALERT";var sanction_id := 0;var mute_until := 0;var ban_duration := 0;var trade_lock := false
	if enabled:
		var last: Dictionary = await database.query("SELECT sanction_level FROM sanctions WHERE habbo_id=%d ORDER BY id DESC LIMIT 1 FOR UPDATE" % target)
		if last.has("error"):return {"error":"database_unavailable"}
		var previous := 0 if last.rows.is_empty() else int(last.rows[0].sanction_level)
		var levels: Dictionary = await database.query("SELECT level,type,hour_length,probation_days FROM sanction_levels WHERE level IN (%d,%d) ORDER BY level" % [previous,previous+1])
		if levels.has("error"):return {"error":"database_unavailable"}
		var rule := {};var old := {}
		for row in levels.rows:
			if int(row.level) == previous:old = row
			else:rule = row
		if rule.is_empty():return {"error":"sanction_level_unavailable"}
		var metadata_mute := 0;var metadata_trade := 0;var is_muted := false
		if mode == "mute" and previous > 0:
			if old.is_empty():return {"error":"sanction_level_unavailable"}
			is_muted = true;metadata_mute = mini(2147483647,owner.now()+int(old.hour_length)*3600)
		if mode == "trade":
			if not preload("res://room_catalog.gd").integer(params.get("duration")) or int(params.duration) < 0:return {"error":"invalid_sanction_duration"}
			metadata_trade = int(params.duration)
		effect = str(rule.type)
		if effect not in ["ALERT","MUTE","BAN"]:return {"error":"invalid_sanction_configuration"}
		var applied: Dictionary = await database.query("INSERT INTO sanctions(habbo_id,sanction_level,probation_timestamp,reason,trade_locked_until,is_muted,mute_duration) VALUES(%d,%d,%d,%s,%d,%d,%d)" % [target,previous+1,mini(2147483647,owner.now()+int(rule.probation_days)*86400),Mysql.sql_text(params.message),metadata_trade,1 if is_muted else 0,metadata_mute])
		if applied.has("error"):return {"error":"database_unavailable"}
		sanction_id = int(applied.insert_id)
		if effect == "MUTE":mute_until = metadata_mute if metadata_mute > owner.now() else mini(2147483647,owner.now()+3600)
		if effect == "BAN":ban_duration = int(rule.hour_length)
	else:
		if mode == "mute":effect = "MUTE";mute_until = mini(2147483647,owner.now()+3600)
		if mode == "trade":effect = "TRADE";trade_lock = true
		if mode == "ban":
			if not preload("res://room_catalog.gd").integer(params.get("banType")):return {"error":"invalid_sanction_ban_type"}
			var kind := int(params.banType)
			if kind not in [3,4,5,6,7,106]:return {"error":"invalid_sanction_ban_type"}
			ban_duration = {3:64800,4:604800,5:2592000,7:2592000,6:owner.now(),106:owner.now()}[kind];effect = "BAN"
	if mute_until > 0 or trade_lock:
		var settings: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % target)
		if settings.has("error") or settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
		var assignment := "can_trade='0',tradelock_amount=tradelock_amount+1" if trade_lock else "mute_end_timestamp=%d" % mute_until
		if not await owner.write("UPDATE users_settings SET %s WHERE user_id=%d" % [assignment,target]):return {"error":"database_unavailable"}
	if effect == "BAN":
		if not await owner.write("INSERT INTO bans(user_id,ip,machine_id,user_staff_id,timestamp,ban_expire,ban_reason,type,cfh_topic) VALUES(%d,%s,%s,%d,%d,%d,%s,'account',%d)" % [target,Mysql.sql_text(user.ip_current),Mysql.sql_text(user.machine_id),uid,owner.now(),mini(2147483647,owner.now()+ban_duration),Mysql.sql_text(params.message),int(topic)]):return {"error":"database_unavailable"}
	return {"effect":effect,"sanctionId":sanction_id,"disconnect":effect == "BAN"}
