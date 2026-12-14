extends RefCounted
## Subscription creation hooks are staged inside the reward owner's transaction.
## Reconciliation and original unclaimed payday receipts lock the same user.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://pet_rules.gd")
var progression;var moderation;var database;var social;var rewards
var enabled := false
var gifts;var payday
var next_automatic_check := 0
var global_payday_enabled := true
var clothing = preload("res://clothing_validation.gd").new()
func _init(authority,grants,active := false):
	progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rewards = grants;enabled = active
	gifts = preload("res://club_gifts.gd").new(self)
	payday = preload("res://club_payday.gd").new(self)
func automatic_due() -> bool:return enabled and moderation.now()>=next_automatic_check
func automatic() -> Dictionary:
	next_automatic_check = moderation.now()+10
	# Original scheduler reconciles expiry for online accounts only.
	var online_ids: Array[String] = []
	for id in social.sessions.keys():
		var peer: int = social.peer(int(id))
		if peer>0:online_ids.append(str(int(id)))
	if not online_ids.is_empty():
		var expired: Dictionary = await database.query("SELECT DISTINCT user_id FROM users_subscriptions WHERE user_id IN(%s) AND active=1 AND timestamp_start+duration<%d" % [",".join(online_ids),moderation.now()])
		if expired.has("error"):return {"error":"database_unavailable"}
		for row in expired.rows:
			var peer: int = social.peer(int(row.user_id))
			if peer>0:await execute(int(row.user_id),peer,"club.state",{})
	return await payday.execute() if global_payday_enabled else {"unchanged":true}
func configuration() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` LIKE 'subscriptions.%' OR `key` LIKE 'hotel.users.max.%' OR `key`='hotel.users.clothingvalidation.onhcexpired'")
	if found.has("error"):return {"error":"database_unavailable"}
	var values := {}
	for row in found.rows:values[str(row.key)] = str(row.value)
	return {"values":values}
static func interval_seconds(value: String) -> int:
	var pattern := RegEx.new();pattern.compile("([0-9]*) (second|minute|hour|day|week|month|year)")
	var units := {"second":1,"minute":60,"hour":3600,"day":86400,"week":604800,"month":2628000,"year":31536000};var seconds := 0
	for found in pattern.search_all(value):
		var token: String = found.get_string(1)
		if token.is_valid_int() and int(token) <= 2147483647:seconds = Rules.java_int(seconds+Rules.java_int(int(token)*int(units[found.get_string(2)])))
	return seconds
static func local_timestamp(value: String,bias: int) -> int:
	var pattern := RegEx.new();pattern.compile("^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$")
	if pattern.search(value) == null:return 2147483647
	return int(Time.get_unix_time_from_datetime_string(value))-bias*60
static func elapsed(subscriptions: Array,now: int) -> int:
	var seconds := 0
	for subscription in subscriptions:
		if str(subscription.subscription_type).nocasecmp_to("HABBO_CLUB") != 0:continue
		# Native timestamps use wide arithmetic so a lifetime legacy grant cannot
		# wrap into an already expired subscription at the signed-2038 boundary.
		seconds += int(subscription.duration)-maxi(int(subscription.timestamp_start)+int(subscription.duration)-now,0)
	return seconds
func settings(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,max_friends,max_rooms,last_hc_payday,hc_gifts_claimed FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	return found.rows[0] if found.rows.size() == 1 else {"error":"account_settings_unavailable"}
func progress(uid: int,subscriptions: Array,config: Dictionary,now: int) -> Dictionary:
	var name := str(config.get("subscriptions.hc.achievement","VipHC"));var wanted := maxi(0,int(ceil(float(elapsed(subscriptions,now))/2678400.0)))
	var found: Dictionary = await database.query("SELECT progress FROM users_achievements WHERE user_id=%d AND achievement_name=%s LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(name)])
	if found.has("error"):return {"error":"database_unavailable"}
	var old := 0 if found.rows.is_empty() else maxi(0,int(found.rows[0].progress))
	if wanted <= old:return {"awards":[]}
	var award: Dictionary = await progression.awards.progress(uid,name,wanted-old)
	return award if award.has("error") else {"awards":[award]}
func created(uid: int,now: int) -> Dictionary:
	if not enabled:return {"error":"native_club_not_enabled"}
	var loaded := await configuration()
	if loaded.has("error"):return loaded
	var config: Dictionary = loaded.values;var current := await settings(uid)
	if current.has("error"):return current
	var last := now if str(config.get("subscriptions.hc.payday.creditsspent_reset_on_expire","0")) == "1" else local_timestamp(str(config.get("subscriptions.hc.payday.next_date","")),int(Time.get_time_zone_from_system().bias))-interval_seconds(str(config.get("subscriptions.hc.payday.interval","")))
	var limits := {"friends":int(config.get("hotel.users.max.friends.hc","1100")),"rooms":int(config.get("hotel.users.max.rooms.hc","75"))}
	if last < 0 or last > 2147483647 or int(limits.friends) < 0 or int(limits.rooms) < 0:return {"error":"invalid_club_configuration"}
	if not await rewards.write("UPDATE users_settings SET max_friends=%d,max_rooms=%d,last_hc_payday=%d WHERE id=%d AND user_id=%d" % [int(limits.friends),int(limits.rooms),last,int(current.id),uid]):return {"error":"database_unavailable"}
	var subscriptions: Dictionary = await database.query("SELECT id,subscription_type,timestamp_start,duration,active FROM users_subscriptions WHERE user_id=%d ORDER BY id FOR UPDATE" % uid)
	if subscriptions.has("error"):return {"error":"database_unavailable"}
	var awards := await progress(uid,subscriptions.rows,config,now)
	if awards.has("error"):return awards
	return {"limits":limits,"lastPayday":last,"remainingGifts":int(ceil(float(elapsed(subscriptions.rows,now))/2678400.0))-int(current.hc_gifts_claimed),"awards":awards.awards}
static func currency_type(currency: String) -> int:
	match currency.to_lower():
		"credits","coins","credit","coin":return -2
		"diamonds","diamond":return 5
		"duckets","ducket","pixels","pixel":return 0
	return int(currency) if currency.is_valid_int() and int(currency) >= 0 and int(currency) <= 2147483647 else -1
func execute(uid: int,peer: int,method: String,_params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_club_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_club_session_required"}
	if method in ["club.gifts","club.claim_gift"]:return await gifts.execute(uid,peer,method,_params)
	if method not in ["club.state","club.claim_payday"]:return {"error":"unknown_club_method"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	var current := await settings(uid)
	if current.has("error"):return await moderation.abort(str(current.error))
	var loaded := await configuration()
	if loaded.has("error"):return await moderation.abort()
	var config: Dictionary = loaded.values;var now: int = moderation.now()
	var subscriptions: Dictionary = await database.query("SELECT id,subscription_type,timestamp_start,duration,active FROM users_subscriptions WHERE user_id=%d ORDER BY id FOR UPDATE" % uid)
	if subscriptions.has("error"):return await moderation.abort()
	var expired: Array = [];var expired_club := false;var changed_look := {}
	if str(config.get("subscriptions.scheduler.enabled","1")) == "1":
		for subscription in subscriptions.rows:
			if int(subscription.active) == 0 or int(subscription.timestamp_start)+int(subscription.duration) >= now:continue
			if str(subscription.subscription_type) == "HABBO_CLUB":
				expired_club = true
				current.max_friends = int(config.get("hotel.users.max.friends","300"));current.max_rooms = int(config.get("hotel.users.max.rooms","50"))
				if not await rewards.write("UPDATE users_settings SET max_friends=%d,max_rooms=%d WHERE id=%d AND user_id=%d" % [int(current.max_friends),int(current.max_rooms),int(current.id),uid]):return await moderation.abort()
			if not await rewards.write("UPDATE users_subscriptions SET active=0 WHERE id=%d AND user_id=%d" % [int(subscription.id),uid]):return await moderation.abort()
			subscription.active = 0;expired.append(int(subscription.id))
	if expired_club and str(config.get("hotel.users.clothingvalidation.onhcexpired","0")) in ["1","true"]:
		var appearance: Dictionary = await database.query("SELECT look,gender FROM users WHERE id=%d FOR UPDATE" % uid)
		if appearance.has("error") or appearance.rows.is_empty():return await moderation.abort()
		var entitlement: Dictionary = await clothing.account(uid,database,now)
		if entitlement.has("error"):return await moderation.abort(str(entitlement.error))
		var figure: String = clothing.validate(str(appearance.rows[0].look),str(appearance.rows[0].gender),int(entitlement.clubUntil)>now,entitlement.owned)
		if figure != str(appearance.rows[0].look):
			if not await rewards.write("UPDATE users SET look=%s WHERE id=%d" % [Mysql.sql_text(figure),uid]):return await moderation.abort()
			changed_look = {"figure":figure,"gender":str(appearance.rows[0].gender)}
	var changed := await progress(uid,subscriptions.rows,config,now)
	if changed.has("error"):return await moderation.abort(str(changed.error))
	var claims: Array = []
	if method == "club.claim_payday":
		var logs: Dictionary = await database.query("SELECT id,total_payout,currency FROM logs_hc_payday WHERE user_id=%d AND claimed=0 ORDER BY id FOR UPDATE" % uid)
		if logs.has("error"):return await moderation.abort()
		for row in logs.rows:
			var type := currency_type(str(row.currency))
			if type == -1:return await moderation.abort("invalid_club_payday_currency")
			var receipt: Dictionary = await rewards.credits(uid,int(row.total_payout)) if type == -2 else await rewards.points(uid,type,int(row.total_payout))
			if receipt.has("error"):return await moderation.abort(str(receipt.error))
			if not await rewards.write("UPDATE logs_hc_payday SET claimed=1 WHERE id=%d AND user_id=%d AND claimed=0" % [int(row.id),uid]):return await moderation.abort()
			claims.append({"id":int(row.id),"amount":int(row.total_payout),"currency":str(row.currency)})
	var pending: Dictionary = await database.query("SELECT id,timestamp,hc_streak,total_coins_spent,reward_coins_spent,reward_streak,total_payout,currency FROM logs_hc_payday WHERE user_id=%d AND claimed=0 ORDER BY id" % uid)
	if pending.has("error"):return await moderation.abort()
	var upcoming: Dictionary = await payday.calculate(uid,subscriptions.rows,int(current.last_hc_payday),now,local_timestamp(str(config.get("subscriptions.hc.payday.next_date","")),int(Time.get_time_zone_from_system().bias)),config)
	if upcoming.has("error"):return await moderation.abort(str(upcoming.error))
	if social.peer(uid) != peer:return await moderation.abort("native_club_session_required")
	if (await database.commit()).has("error"):
		if not changed_look.is_empty():retire_appearance(uid)
		return {"error":"database_commit_uncertain"}
	if not changed_look.is_empty():publish_appearance(uid,peer,changed_look)
	var past := elapsed(subscriptions.rows,now);var active: Array = []
	for row in subscriptions.rows:
		row.remaining = int(row.timestamp_start)+int(row.duration)-now
		if int(row.active) != 0 and int(row.remaining) > 0:active.append(row)
	var result := {"backend":"godot","subscriptions":active,"pastSeconds":past,"remainingGifts":int(ceil(float(past)/2678400.0))-int(current.hc_gifts_claimed),"limits":{"friends":int(current.max_friends),"rooms":int(current.max_rooms)},"expired":expired,"pendingPaydays":pending.rows,"claimed":claims,"awards":changed.awards}
	result.payday = upcoming
	if social.peer(uid) == peer:social.event.emit([peer],"club.changed",result)
	await progression.publish(uid,changed.awards)
	return result
func retire_appearance(uid: int):
	var member: Dictionary = moderation.rooms.runtime.membership.get(uid,{})
	if not member.is_empty():moderation.rooms.invalidate(int(member.room))
func publish_appearance(uid: int,peer: int,change: Dictionary):
	if social.peer(uid) != peer:return
	var runtime = moderation.rooms.runtime;var member: Dictionary = runtime.membership.get(uid,{})
	var room: Dictionary = runtime.rooms.get(int(member.get("room",0)),{})
	if room.is_empty() or int(member.get("peer",0)) != peer or not room.actors.has(uid):return
	room.actors[uid].figure = str(change.figure);room.actors[uid].gender = str(change.gender)
	runtime.emit_room(int(room.id),"rooms.figure",{"userId":uid,"figure":str(change.figure),"gender":str(change.gender)})
