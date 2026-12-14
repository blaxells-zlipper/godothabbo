extends RefCounted
## Installed pet-care and feeding achievements, inside the caller transaction.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://pet_rules.gd")
var database
func _init(connection): database = connection
static func achieved(definitions: Array, progress: int) -> Dictionary:
	var result := {}
	if progress <= 0: return result
	for row in definitions:
		if progress >= int(row.progress_needed) and int(row.level) >= int(result.get("level",0)): result = row
	return result
func progress(uid: int, name: String, increment := 1) -> Dictionary:
	var selected: Dictionary = await database.query("SELECT * FROM achievements WHERE name=%s ORDER BY level" % Mysql.sql_text(name))
	if selected.has("error"): return {"error":"database_unavailable"}
	var definitions: Array = selected.rows
	if definitions.is_empty(): return {"unchanged":true}
	selected = await database.query("SELECT progress FROM users_achievements WHERE user_id=%d AND achievement_name=%s FOR UPDATE" % [uid,Mysql.sql_text(name)])
	if selected.has("error"): return {"error":"database_unavailable"}
	var old := 0 if selected.rows.is_empty() else int(selected.rows[0].progress)
	var missing: bool = selected.rows.is_empty()
	var before := achieved(definitions,old)
	if not before.is_empty() and int(before.level) == definitions.size() and old >= int(before.progress_needed): return {"unchanged":true}
	var next := Rules.java_int(old+increment); var after := achieved(definitions,next)
	# The original table has non-unique indexes, not a unique user/name key.
	# Serialize through the caller's users lock and update the existing entry.
	var saved: Dictionary = await database.query("INSERT INTO users_achievements(user_id,achievement_name,progress) VALUES(%d,%s,%d)" % [uid,Mysql.sql_text(name),next] if missing else "UPDATE users_achievements SET progress=%d WHERE user_id=%d AND achievement_name=%s LIMIT 1" % [next,uid,Mysql.sql_text(name)])
	if saved.has("error"): return {"error":"database_unavailable"}
	var result := {"userId":uid,"name":name,"progress":next,"level":int(after.get("level",0)),"unlocked":false}
	var talents: Dictionary = await preload("res://talent_tracks.gd").new(database).stage(uid,int(definitions[0].id))
	if talents.has("error"):return talents
	if talents.has("tracks"):result.talents = talents.tracks
	if after.is_empty() or (not before.is_empty() and int(before.level) == int(after.level) and int(after.level) < definitions.size()): return result
	var previous := "ACH_"+name+str(before.get("level",0))
	var badge := "ACH_"+name+str(after.level)
	selected = await database.query("SELECT id,slot_id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s ORDER BY id LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(previous.to_lower())])
	if selected.has("error"): return {"error":"database_unavailable"}
	if not selected.rows.is_empty():
		result.badgeId = int(selected.rows[0].id); result.slot = int(selected.rows[0].slot_id)
		saved = await database.query("UPDATE users_badges SET badge_code=%s WHERE id=%d AND user_id=%d" % [Mysql.sql_text(badge),int(result.badgeId),uid])
	else:
		var existing: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s LIMIT 1" % [uid,Mysql.sql_text(badge.to_lower())])
		if existing.has("error"): return {"error":"database_unavailable"}
		# AchievementManager stops here if the target badge already exists.
		if not existing.rows.is_empty(): return result
		saved = await database.query("INSERT INTO users_badges(user_id,slot_id,badge_code) VALUES(%d,0,%s)" % [uid,Mysql.sql_text(badge)])
		result.badgeId = int(saved.get("insert_id",0)); result.slot = 0
	if saved.has("error"): return {"error":"database_unavailable"}
	selected = await database.query("SELECT achievement_score FROM users_settings WHERE user_id=%d FOR UPDATE" % uid)
	if selected.has("error") or selected.rows.is_empty(): return {"error":"database_unavailable"}
	var score := Rules.java_int(int(selected.rows[0].achievement_score)+int(after.points))
	saved = await database.query("UPDATE users_settings SET achievement_score=%d WHERE user_id=%d" % [score,uid])
	if saved.has("error"): return {"error":"database_unavailable"}
	if int(after.reward_amount) > 0:
		selected = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,int(after.reward_type)])
		if selected.has("error"): return {"error":"database_unavailable"}
		var amount := Rules.java_int((0 if selected.rows.is_empty() else int(selected.rows[0].amount))+int(after.reward_amount))
		saved = await database.query("INSERT INTO users_currency(user_id,type,amount) VALUES(%d,%d,%d) ON DUPLICATE KEY UPDATE amount=VALUES(amount)" % [uid,int(after.reward_type),amount])
		if saved.has("error"): return {"error":"database_unavailable"}
	result.merge({"unlocked":true,"badge":badge,"score":score,"points":int(after.points),"rewardType":int(after.reward_type),"rewardAmount":int(after.reward_amount)},true)
	return result
