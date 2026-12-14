extends RefCounted
## Original talent calculation/rewards, within the caller's locked-user SQL
## transaction. Malformed parallel requirements are empty in the installed JAR.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
var database
func _init(connection):database = connection
static func java_split(value: String) -> PackedStringArray:
	var parts := value.split(",",true)
	while parts.size() > 1 and parts[-1].is_empty():parts.remove_at(parts.size()-1)
	return parts
static func requirements(row: Dictionary) -> Dictionary:
	var ids := java_split(str(row.achievement_ids));var levels := java_split(str(row.achievement_levels));var result := {}
	if ids.size() != levels.size():return result
	for index in range(ids.size()):
		if ids[index].is_empty() or levels[index].is_empty():continue
		if not ids[index].is_valid_int() or not levels[index].is_valid_int():return {"error":"invalid_talent_configuration"}
		result[int(ids[index])] = int(levels[index])
	return result
static func calculated(rows: Array,progress: Dictionary) -> int:
	var result := -1
	for row in rows:
		var complete := true
		for id in row.requirements:
			if int(progress.get(int(id),-1)) < int(row.requirements[id]):complete = false;break
		if not complete:break
		result = maxi(result,int(row.level))
	return result
func definitions() -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,type,level,achievement_ids,achievement_levels,reward_furni,reward_perks,reward_badges FROM achievements_talents ORDER BY level,id")
	if found.has("error"):return {"error":"database_unavailable"}
	var rows: Array = found.rows;var all_ids: Array[String] = []
	for row in rows:
		row.requirements = requirements(row)
		if row.requirements.has("error"):return row.requirements
		for id in row.requirements:
			if not all_ids.has(str(id)):all_ids.append(str(id))
	var names := {}
	if not all_ids.is_empty():
		# Achievement.id is the first row loaded for its name, not each level ID.
		var known: Dictionary = await database.query("SELECT id,name,level FROM achievements ORDER BY name,level,id")
		if known.has("error"):return {"error":"database_unavailable"}
		var seen := {}
		for row in known.rows:
			if seen.has(str(row.name)):continue
			seen[str(row.name)] = true
			if all_ids.has(str(int(row.id))):names[int(row.id)] = str(row.name)
	for row in rows:
		for id in row.requirements.keys():
			if not names.has(int(id)):row.requirements.erase(id)
	return {"rows":rows,"names":names}
func stage(uid: int,achievement_id: int) -> Dictionary:
	var loaded := await definitions()
	if loaded.has("error"):return loaded
	var kinds: Array[String] = []
	for row in loaded.rows:
		if row.requirements.has(achievement_id) and not kinds.has(str(row.type)):kinds.append(str(row.type))
	if kinds.is_empty():return {"unchanged":true}
	var setting: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.talenttrack.enabled'")
	if setting.has("error"):return {"error":"database_unavailable"}
	if setting.rows.is_empty() or str(setting.rows[0].value) != "1":return {"unchanged":true}
	var settings: Dictionary = await database.query("SELECT id,talent_track_citizenship_level,talent_track_helpers_level,perk_trade FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if settings.has("error") or settings.rows.size() != 1:return {"error":"account_settings_unavailable"}
	var found: Dictionary = await database.query("SELECT achievement_name,progress FROM users_achievements WHERE user_id=%d" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	var progress_by_name := {};var progress := {}
	for row in found.rows:progress_by_name[str(row.achievement_name)] = int(row.progress)
	for id in loaded.names:progress[int(id)] = int(progress_by_name.get(str(loaded.names[id]),-1))
	var changes: Array = []
	for kind in kinds:
		if kind not in ["citizenship","helper"]:return {"error":"invalid_talent_configuration"}
		var rows: Array = loaded.rows.filter(func(row):return str(row.type) == kind)
		var level := calculated(rows,progress)
		if level < 0:continue
		var column := "talent_track_citizenship_level" if kind == "citizenship" else "talent_track_helpers_level"
		var previous := int(settings.rows[0][column]);var granted: Array = []
		if level > previous:
			# The installed manager repeats the old level's reward when advancing.
			for row in rows:
				if int(row.level) < previous or int(row.level) > level:continue
				var reward := await reward(uid,row)
				if reward.has("error"):return reward
				granted.append(reward)
		if (await database.query("UPDATE users_settings SET `%s`=%d WHERE user_id=%d" % [column,level,uid])).has("error"):return {"error":"database_unavailable"}
		changes.append({"type":kind,"level":level,"previous":previous,"rewards":granted})
	return {"tracks":changes}
func reward(uid: int,row: Dictionary) -> Dictionary:
	var items: Array = [];var badges: Array = [];var known: Array = []
	for token in java_split(str(row.reward_furni)):
		if token.is_empty():continue
		if not token.is_valid_int():return {"error":"invalid_talent_reward"}
		var id := int(token)
		if known.has(id):continue
		known.append(id)
		var base: Dictionary = await database.query("SELECT id FROM items_base WHERE id=%d" % id)
		if base.has("error"):return {"error":"database_unavailable"}
		# Missing original definitions are logged/skipped by TalentTrackLevel.
		if base.rows.is_empty():continue
		var inserted: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data) VALUES(%d,%d,0,'')" % [uid,id])
		if inserted.has("error"):return {"error":"database_unavailable"}
		items.append(int(inserted.insert_id))
	for code in java_split(str(row.reward_badges)):
		if code.is_empty():continue
		if Text.java_length(code) > 32 or code.to_utf8_buffer().has(0):return {"error":"invalid_talent_reward"}
		var existing: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(code.to_lower())])
		if existing.has("error"):return {"error":"database_unavailable"}
		if not existing.rows.is_empty():continue
		var inserted: Dictionary = await database.query("INSERT INTO users_badges(user_id,slot_id,badge_code) VALUES(%d,0,%s)" % [uid,Mysql.sql_text(code)])
		if inserted.has("error"):return {"error":"database_unavailable"}
		badges.append(code)
	var trade := false
	for perk in java_split(str(row.reward_perks)):
		if perk.nocasecmp_to("TRADE") == 0:trade = true
	if trade and (await database.query("UPDATE users_settings SET perk_trade='1' WHERE user_id=%d" % uid)).has("error"):return {"error":"database_unavailable"}
	return {"level":int(row.level),"items":items,"badges":badges,"trade":trade}
