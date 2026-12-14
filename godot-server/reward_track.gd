extends RefCounted
## Uses the same counters and unlocks as the classic web hotel.
const Mysql = preload("res://mysql.gd")
const ACTIVITIES := {
	"rooms.create":"create_room",
	"rooms.place":"place_item",
	"friends.request":"request_friend",
	"friends.message":"send_messenger_message",
	"friends.invite":"send_messenger_invite",
	"friends.follow":"follow_friend",
	"profile.motto":"change_motto",
	"profile.wardrobe.apply":"change_figure",
	"economy.equipment.appearance":"change_figure",
	"camera.publish":"publish_picture",
}
var definitions: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/reward-track.json"))
var database
var rewards
var goals := {}
var storage_ready: Variant = null

func _init(connection, reward_service) -> void:
	database = connection
	rewards = reward_service
	for task in definitions.tasks:
		for level in task.levels:goals[task.action] = maxi(int(goals.get(task.action,0)),int(level.target))

func available() -> bool:
	if storage_ready != null:return storage_ready
	var tables: Dictionary = await database.query("SELECT COUNT(*) AS total FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND ENGINE='InnoDB' AND TABLE_NAME IN ('hitty_volt_progress','hitty_volt_track_rights','hitty_volt_premium_baseline')")
	if tables.has("error"):return false
	storage_ready = int(tables.rows[0].total) == 3
	return storage_ready

func advance(uid: int, action: String) -> void:
	if action.is_empty() or not goals.has(action) or not await available():return
	var result: Dictionary = await database.query("INSERT INTO hitty_volt_progress(user_id,action,value) VALUES(%d,%s,1) ON DUPLICATE KEY UPDATE value=LEAST(value+1,%d)" % [uid,Mysql.sql_text(action),int(goals[action])])
	if result.has("error"):push_warning("Classic reward-track progress could not be recorded.")

func state(uid: int) -> Dictionary:
	if not await available():return {"error":"reward_track_storage_unavailable"}
	var counters: Dictionary = await database.query("SELECT action,value FROM hitty_volt_progress WHERE user_id=%d" % uid)
	var rights: Dictionary = await database.query("SELECT benefit FROM hitty_volt_track_rights WHERE user_id=%d" % uid)
	var badges: Dictionary = await database.query("SELECT badge_code FROM users_badges WHERE user_id=%d" % uid)
	if counters.has("error") or rights.has("error") or badges.has("error"):return {"error":"database_unavailable"}
	var counts := action_counts(counters.rows)
	var benefits: Array = rights.rows.map(func(row):return str(row.benefit))
	var owned: Array = badges.rows.map(func(row):return str(row.badge_code))
	var premium := benefits.has("premium")
	var baseline := {}
	if premium:
		var stored: Dictionary = await database.query("SELECT action,value FROM hitty_volt_premium_baseline WHERE user_id=%d" % uid)
		if stored.has("error"):return {"error":"database_unavailable"}
		baseline = action_counts(stored.rows)
	var points := int(definitions.instant_points) if premium else 0
	var tasks := []
	for definition in definitions.tasks:
		var action := str(definition.action)
		var count := int(counts.get(action,0))
		for level in definition.levels:
			var target := int(level.target)
			var value := int(level.points)
			var previously_earned := int(baseline.get(action,0)) >= target and not bool(level.premium)
			if premium and not previously_earned:value = roundi(value*float(definitions.boost))
			if count >= target and (premium or not bool(level.premium)):points += value
			tasks.append({"name":definition.name,"progress":mini(count,target),"target":target,"points":value})
	var prizes := []
	for definition in definitions.prizes:
		var prize: Dictionary = definition.duplicate()
		prize.claimed = benefits.has("prize:"+str(prize.id)) or owned.has(str(prize.badge))
		prizes.append(prize)
	return {"points":points,"premium":premium,"tasks":tasks,"prizes":prizes,"credits":definitions.credits,"diamonds":definitions.diamonds}

static func action_counts(rows: Array) -> Dictionary:
	var counts := {}
	for row in rows:counts[str(row.action)] = int(row.value)
	return counts

func change(uid: int, method: String, params: Dictionary) -> Dictionary:
	if not await available():return {"error":"reward_track_storage_unavailable"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var locked: Dictionary = await database.query("SELECT credits FROM users WHERE id=%d FOR UPDATE" % uid)
	if locked.has("error") or locked.rows.is_empty():return await abort("account_unavailable")
	var current := await state(uid)
	if current.has("error"):return await abort(str(current.error))
	var result := {}
	if method == "reward_track.buy_premium":
		result = await buy_premium(uid,int(locked.rows[0].credits),current)
	else:
		result = await claim(uid,str(params.get("prizeId","")),current)
	if result.has("error"):return await abort(str(result.error))
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return result

func buy_premium(uid: int, credits: int, current: Dictionary) -> Dictionary:
	if current.premium:return {"premium":true,"unchanged":true}
	var credit_cost := int(definitions.credits)
	var diamond_cost := int(definitions.diamonds)
	if credits < credit_cost:return {"error":"insufficient_funds"}
	if diamond_cost > 0:
		var have: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=5 FOR UPDATE" % uid)
		if have.has("error"):return {"error":"database_unavailable"}
		if have.rows.is_empty() or int(have.rows[0].amount) < diamond_cost:return {"error":"insufficient_funds"}
		if (await rewards.points(uid,5,-diamond_cost)).has("error"):return {"error":"database_unavailable"}
	if credit_cost > 0 and (await rewards.credits(uid,-credit_cost)).has("error"):return {"error":"database_unavailable"}
	if not await rewards.write("INSERT INTO hitty_volt_premium_baseline(user_id,action,value) SELECT user_id,action,value FROM hitty_volt_progress WHERE user_id=%d" % uid):return {"error":"database_unavailable"}
	if not await rewards.write("INSERT INTO hitty_volt_track_rights(user_id,benefit) VALUES(%d,'premium')" % uid):return {"error":"database_unavailable"}
	return {"premium":true,"walletChanged":credit_cost > 0 or diamond_cost > 0}

func claim(uid: int, id: String, current: Dictionary) -> Dictionary:
	for prize in current.prizes:
		if str(prize.id) != id:continue
		if prize.claimed:return {"claimed":true,"granted":false}
		if int(current.points) < int(prize.points) or prize.premium and not current.premium:return {"error":"reward_track_incomplete"}
		var granted: Dictionary = await rewards.badge(uid,str(prize.badge))
		if granted.has("error"):return granted
		if not await rewards.write("INSERT INTO hitty_volt_track_rights(user_id,benefit) VALUES(%d,%s)" % [uid,Mysql.sql_text("prize:"+id)]):return {"error":"database_unavailable"}
		return {"claimed":true,"granted":bool(granted.get("granted",false)),"badge":str(prize.badge)}
	return {"error":"unknown_reward_track_prize"}

func abort(error: String) -> Dictionary:
	await database.rollback()
	return {"error":error}
