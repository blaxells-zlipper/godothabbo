extends RefCounted
## Original automatic HC payday. The configured due-date row is the durable
## cycle identity; wallets, logs, spend windows and next date commit together.
const Mysql = preload("res://mysql.gd")
const Integer = preload("res://clothing_validation.gd")
var owner_ref: WeakRef
var club:
	get:return owner_ref.get_ref()
var database
func _init(owner):owner_ref = weakref(owner);database = owner.database
static func streak_reward(days: int,value: String) -> int:
	var reward := 0
	for token in value.split(";",false):
		var fields := token.split("=",true)
		if fields.size()!=2:continue
		var threshold: Variant = Integer.integer(fields[0]);var amount: Variant = Integer.integer(fields[1])
		if threshold != null and amount != null and days>=int(threshold):reward = maxi(reward,int(amount))
	return reward
static func month_days(year: int,month: int) -> int:
	if month == 2:return 29 if year%4 == 0 and (year%100 != 0 or year%400 == 0) else 28
	return 30 if month in [4,6,9,11] else 31
static func advance_local(value: String,interval: String) -> String:
	var local_stamp := int(Time.get_unix_time_from_datetime_string(value.replace(" ","T")));var date: Dictionary = Time.get_datetime_dict_from_unix_time(local_stamp)
	var pattern := RegEx.new();pattern.compile("([0-9]*) (second|minute|hour|day|week|month|year)")
	for match in pattern.search_all(interval):
		var amount: Variant = Integer.integer(match.get_string(1))
		if amount == null:continue
		var unit := match.get_string(2)
		if unit in ["month","year"]:
			var months := int(date.year)*12+int(date.month)-1+int(amount)*(12 if unit == "year" else 1)
			date.year = int(months/12);date.month = months%12+1
			if int(date.year)<1 or int(date.year)>9999:return ""
			date.day = mini(int(date.day),month_days(int(date.year),int(date.month)))
			local_stamp = int(Time.get_unix_time_from_datetime_dict(date))
		else:
			local_stamp += int(amount)*int({"second":1,"minute":60,"hour":3600,"day":86400,"week":604800}[unit]);date = Time.get_datetime_dict_from_unix_time(local_stamp)
	return "%04d-%02d-%02d %02d:%02d:%02d" % [int(date.year),int(date.month),int(date.day),int(date.hour),int(date.minute),int(date.second)]
func spend(uid: int,start: int,end: int,config: Dictionary) -> Dictionary:
	# This statement is trusted emulator configuration, never a client query.
	# Preserve its original filters and alias while prohibiting multiple or
	# mutating statements through this read-only calculation adapter.
	var statement := str(config.get("subscriptions.hc.payday.query","")).strip_edges().trim_suffix(";").strip_edges()
	if not statement.to_upper().begins_with("SELECT ") or statement.contains(";"):return {"error":"invalid_club_payday_query"}
	for pair in [["@user_id",uid],["@timestamp_start",start],["@timestamp_end",end]]:statement = statement.replace(str(pair[0]),str(int(pair[1])))
	var result: Dictionary = await database.query(statement)
	if result.has("error"):return {"error":"database_unavailable"}
	var amount := 0
	for row in result.rows:
		if row.get("amount_spent") != null:amount = int(row.amount_spent)
	return {"amount":amount}
func calculate(uid: int,subscriptions: Array,last: int,now: int,due: int,config: Dictionary) -> Dictionary:
	var active := {};var first := 0
	for subscription in subscriptions:
		if str(subscription.subscription_type).nocasecmp_to("HABBO_CLUB") != 0:continue
		if first == 0 or int(subscription.timestamp_start)<first:first = int(subscription.timestamp_start)
		if int(subscription.active) != 0:active = subscription
	var result := {"streakDays":0,"spent":0,"streakReward":0,"spendReward":0,"timeUntilPayday":0,"firstSubscription":first,"percentage":float(int(config.get("subscriptions.hc.payday.percentage","10")))/100.0}
	if active.is_empty() or str(config.get("subscriptions.hc.payday.enabled","0")) not in ["1","true"]:return result
	result.streakDays = maxi(0,int(floor(float(now-int(active.timestamp_start))/86400.0)));result.streakReward = streak_reward(int(result.streakDays),str(config.get("subscriptions.hc.payday.streak","7=5;30=10;60=15;90=20;180=25;365=30")))
	var spent := await spend(uid,last,due,config)
	if spent.has("error"):return spent
	result.spent = int(spent.amount);result.spendReward = int(floor(float(result.spent)*float(result.percentage)));result.timeUntilPayday = int(float(due-now)/60.0)
	return result
func execute() -> Dictionary:
	if not club.enabled:return {"error":"native_club_not_enabled"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var date: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='subscriptions.hc.payday.next_date' FOR UPDATE")
	if date.has("error"):return await club.moderation.abort()
	if date.rows.size()!=1:await database.rollback();return {"unchanged":true}
	var loaded: Dictionary = await club.configuration()
	if loaded.has("error"):return await club.moderation.abort()
	var config: Dictionary = loaded.values;var now: int = club.moderation.now();var due: int = club.local_timestamp(str(date.rows[0].value),int(Time.get_time_zone_from_system().bias))
	if str(config.get("subscriptions.scheduler.enabled","1")) not in ["1","true"] or str(config.get("subscriptions.hc.payday.enabled","0")) not in ["1","true"] or due>=now:await database.rollback();return {"unchanged":true}
	var storage: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('emulator_settings','logs_hc_payday','users_settings','users','users_currency')")
	if storage.has("error") or storage.rows.size()!=5 or storage.rows.any(func(row):return str(row.engine).to_lower()!="innodb"):return await club.moderation.abort("club_payday_transaction_storage_required")
	var next := advance_local(str(date.rows[0].value),str(config.get("subscriptions.hc.payday.interval","")))
	if next.is_empty() or club.local_timestamp(next,int(Time.get_time_zone_from_system().bias))<=due:return await club.moderation.abort("invalid_club_payday_interval")
	var currency := str(config.get("subscriptions.hc.payday.currency","credits"));var type: int = club.currency_type(currency)
	if type == -1:return await club.moderation.abort("invalid_club_payday_currency")
	var eligible: Dictionary = await database.query("SELECT u.id AS uid FROM users u JOIN (SELECT DISTINCT user_id FROM users_subscriptions WHERE subscription_type='HABBO_CLUB' AND active=1 AND timestamp_start<%d AND timestamp_start+duration>%d) s ON s.user_id=u.id ORDER BY u.id FOR UPDATE OF u" % [now,now])
	if eligible.has("error"):return await club.moderation.abort()
	var results: Array = []
	for row in eligible.rows:
		var uid := int(row.uid);var account: Dictionary = await club.moderation.account(uid,true,false)
		if account.has("error"):return await club.moderation.abort(str(account.error))
		var settings: Dictionary = await club.settings(uid)
		if settings.has("error"):return await club.moderation.abort(str(settings.error))
		var subscriptions: Dictionary = await database.query("SELECT subscription_type,timestamp_start,duration,active FROM users_subscriptions WHERE user_id=%d ORDER BY id FOR UPDATE" % uid)
		if subscriptions.has("error"):return await club.moderation.abort()
		var calculated := await calculate(uid,subscriptions.rows,int(settings.last_hc_payday),now,due,config)
		if calculated.has("error"):return await club.moderation.abort(str(calculated.error))
		var total := int(calculated.streakReward)+int(calculated.spendReward);var recipient: int = club.social.peer(uid);var claimed := false
		if total>2147483647:return await club.moderation.abort("reward_balance_overflow")
		if total>0:
			if recipient>0:
				var reward: Dictionary = await club.rewards.credits(uid,total) if type == -2 else await club.rewards.points(uid,type,total)
				if reward.has("error"):return await club.moderation.abort(str(reward.error))
				claimed = true
			if not await club.rewards.write("INSERT INTO logs_hc_payday(timestamp,user_id,hc_streak,total_coins_spent,reward_coins_spent,reward_streak,total_payout,currency,claimed) VALUES(%d,%d,%d,%d,%d,%d,%d,%s,%d)" % [now,uid,int(calculated.streakDays),int(calculated.spent),int(calculated.spendReward),int(calculated.streakReward),total,Mysql.sql_text(currency),1 if claimed else 0]):return await club.moderation.abort()
			results.append({"userId":uid,"peer":recipient,"amount":total,"currency":currency,"claimed":claimed})
		if not await club.rewards.write("UPDATE users_settings SET last_hc_payday=%d WHERE id=%d AND user_id=%d" % [now,int(settings.id),uid]):return await club.moderation.abort()
	if not await club.rewards.write("UPDATE emulator_settings SET `value`=%s WHERE `key`='subscriptions.hc.payday.next_date'" % Mysql.sql_text(next)):return await club.moderation.abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	for result in results:
		if result.claimed and club.social.peer(int(result.userId)) == int(result.peer):club.social.event.emit([int(result.peer)],"club.changed",{"payday":result.duplicate(true)})
	return {"success":true,"due":due,"nextDate":next,"payouts":results}
