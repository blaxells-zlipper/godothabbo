extends RefCounted
## Shared trusted reward staging, never a public grant endpoint. The caller
## locks users, owns the transaction and publishes only its confirmed receipt.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
var database
var subscription_created: Callable
var catalog_special
var random_index: Callable = func(maximum: int):return randi_range(0,maximum-1)
func _init(connection):database = connection;catalog_special = preload("res://catalog_special_delivery.gd").new(connection,self)
func write(sql: String) -> bool:return not (await database.query(sql)).has("error")
func badge(uid: int,code: String) -> Dictionary:
	if code.is_empty():return {"unchanged":true}
	if Text.java_length(code) > 32 or code.to_utf8_buffer().has(0):return {"error":"invalid_reward_badge"}
	var found: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(code.to_lower())])
	if found.has("error"):return {"error":"database_unavailable"}
	if not found.rows.is_empty():return {"unchanged":true,"badge":code}
	var inserted: Dictionary = await database.query("INSERT INTO users_badges(user_id,badge_code,slot_id) VALUES(%d,%s,0)" % [uid,Mysql.sql_text(code)])
	return {"error":"database_unavailable"} if inserted.has("error") else {"badge":code,"id":int(inserted.insert_id),"granted":true}
func credits(uid: int,delta: int) -> Dictionary:
	var current: Dictionary = await database.query("SELECT credits FROM users WHERE id=%d FOR UPDATE" % uid)
	if current.has("error") or current.rows.is_empty():return {"error":"account_unavailable"}
	var amount := int(current.rows[0].credits)+delta
	if amount < -2147483648 or amount > 2147483647:return {"error":"reward_balance_overflow"}
	return {"credits":amount} if await write("UPDATE users SET credits=%d WHERE id=%d" % [amount,uid]) else {"error":"database_unavailable"}
func points(uid: int,type: int,delta: int) -> Dictionary:
	var current: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,type])
	if current.has("error"):return {"error":"database_unavailable"}
	var amount := (0 if current.rows.is_empty() else int(current.rows[0].amount))+delta
	if amount < -2147483648 or amount > 2147483647:return {"error":"reward_balance_overflow"}
	return {"amount":amount,"type":type} if await write("INSERT INTO users_currency(user_id,type,amount) VALUES(%d,%d,%d) ON DUPLICATE KEY UPDATE amount=VALUES(amount)" % [uid,type,amount]) else {"error":"database_unavailable"}
func item(uid: int,base_id: int) -> Dictionary:
	if not preload("res://furniture_resource_policy.gd").allowed_id(base_id):return {"error":"furniture_graphic_unavailable"}
	var base: Dictionary = await database.query("SELECT id,type,interaction_type FROM items_base WHERE id=%d" % base_id)
	if base.has("error"):return {"error":"database_unavailable"}
	if base.rows.is_empty():return {"unchanged":true,"missingDefinition":base_id}
	# Direct createGift/createItem constructs physical furniture; it does not
	# run CatalogManager's pet/bot/group purchase adapters. Guild constructors
	# start with guildId0, while the seed constructor initializes normal rarity.
	if str(base.rows[0].type) not in ["s","i"] or str(base.rows[0].interaction_type) in ["pet","bot","pet_package"]:return {"error":"reward_special_delivery_pending"}
	var extra := ""
	if str(base.rows[0].interaction_type)=="monsterplant_seed":extra = preload("res://pet_seed_rules.gd").seed_text("",random_index)
	var created: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data) VALUES(%d,%d,0,%s)" % [uid,base_id,Mysql.sql_text(extra)])
	return {"error":"database_unavailable"} if created.has("error") else {"id":int(created.insert_id),"baseId":base_id}
func subscription(uid: int,kind: String,seconds: int,now: int) -> Dictionary:
	if kind.is_empty() or Text.java_length(kind) > 32 or kind.to_utf8_buffer().has(0) or seconds <= 0 or seconds > 2147483647:return {"error":"invalid_reward_subscription"}
	var found: Dictionary = await database.query("SELECT id,duration,timestamp_start FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)=%s AND active=1 AND timestamp_start+duration>%d ORDER BY id LIMIT 2 FOR UPDATE" % [uid,Mysql.sql_text(kind.to_upper()),now])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 1:return {"error":"ambiguous_active_subscription"}
	if not found.rows.is_empty():
		var duration := int(found.rows[0].duration)+seconds
		if duration > 2147483647:return {"error":"subscription_duration_overflow"}
		if not await write("UPDATE users_subscriptions SET duration=%d WHERE id=%d AND user_id=%d" % [duration,int(found.rows[0].id),uid]):return {"error":"database_unavailable"}
		return {"type":kind,"id":int(found.rows[0].id),"extended":true,"duration":duration}
	if kind == "HABBO_CLUB" and not subscription_created.is_valid():return {"error":"club_creation_authority_pending"}
	var created: Dictionary = await database.query("INSERT INTO users_subscriptions(user_id,subscription_type,timestamp_start,duration,active) VALUES(%d,%s,%d,%d,1)" % [uid,Mysql.sql_text(kind),now,seconds])
	if created.has("error"):return {"error":"database_unavailable"}
	var callback := {}
	if kind == "HABBO_CLUB":
		callback = await subscription_created.call(uid,now)
		if callback.has("error"):return callback
	return {"type":kind,"id":int(created.insert_id),"created":true,"duration":seconds,"club":callback}
func stage(uid: int,rule: Dictionary,now: int,pixel_multiplier := 1.0) -> Dictionary:
	var result := {"credits":0,"pixels":0,"points":0,"items":[],"badges":[]}
	if int(rule.get("credits",0)) > 0:
		var credit := await credits(uid,int(rule.credits))
		if credit.has("error"):return credit
		result.credits = int(rule.credits)
	var pixels := int(clampf(float(rule.get("pixels",0))*pixel_multiplier,0,2147483647))
	for pair in [[0,pixels],[int(rule.get("points_type",0)),maxi(0,int(rule.get("points",0)))]]:
		if int(pair[1]) <= 0:continue
		var amount := await points(uid,int(pair[0]),int(pair[1]))
		if amount.has("error"):return amount
	result.pixels = pixels;result.points = maxi(0,int(rule.get("points",0)));result.pointsType = int(rule.get("points_type",0))
	if not str(rule.get("badge","")).is_empty():
		var granted := await badge(uid,str(rule.badge))
		if granted.has("error"):return granted
		if granted.get("granted",false):result.badges.append(str(rule.badge))
	if not str(rule.get("subscription_type","")).is_empty():
		var granted := await subscription(uid,str(rule.subscription_type),int(rule.get("subscription_days",0))*86400,now)
		if granted.has("error"):return granted
		result.subscription = granted
	if int(rule.get("item_id",0)) > 0:
		var granted := await item(uid,int(rule.item_id))
		if granted.has("error"):return granted
		if granted.has("id"):result.items.append(int(granted.id))
	return result
