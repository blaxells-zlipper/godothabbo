extends RefCounted
## Campaign/day comes from original SQL, never client reward fields. Selection,
## complete grant and original claim record share the locked user's transaction.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Text = preload("res://room_text.gd")
var moderation;var progression;var database;var social;var rewards
var rng := RandomNumberGenerator.new()
func _init(authority,grants):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rewards = grants;rng.randomize()
static func days_between(start: int,now: int) -> int:return int(float(now-start)/86400.0)
static func eligible(campaign: Dictionary,day: int,now: int,force: bool,permission: bool) -> bool:
	if day < 0 or day >= int(campaign.total_days):return false
	var days := days_between(int(campaign.start_timestamp),now);var diff := days-day
	return days >= 0 and days <= int(campaign.total_days) and ((diff >= 0 and (diff <= 2 or str(campaign.lock_expired) != "1")) or force and permission)
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not progression.enabled:return {"error":"native_calendar_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_calendar_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if method == "calendar.state":
		var found: Dictionary = await database.query("SELECT id,name,image,start_timestamp,total_days,lock_expired FROM calendar_campaigns WHERE enabled='1' ORDER BY start_timestamp,id")
		var claims: Dictionary = await database.query("SELECT campaign_id,day,reward_id,timestamp FROM calendar_rewards_claimed WHERE user_id=%d ORDER BY campaign_id,day" % uid)
		if found.has("error") or claims.has("error"):return {"error":"database_unavailable"}
		var permission: Dictionary = await database.query("SELECT p.acc_calendar_force FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
		if permission.has("error"):return {"error":"database_unavailable"}
		var can_force: bool = not permission.rows.is_empty() and str(permission.rows[0].acc_calendar_force) == "1"
		for campaign in found.rows:
			campaign.currentDay = days_between(int(campaign.start_timestamp),moderation.now());campaign.availableDays = []
			for day in range(int(campaign.total_days)):
				if eligible(campaign,day,moderation.now(),false,false):campaign.availableDays.append(day)
		return {"backend":"godot","campaigns":found.rows,"claims":claims.rows,"canForce":can_force}
	if method != "calendar.claim":return {"error":"unknown_calendar_method"}
	if not params.get("campaign") is String or Text.java_length(params.campaign) > 255 or not Rules.integer(params.get("day")) or not params.get("force",false) is bool:return {"error":"invalid_calendar_claim"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	user = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	var found: Dictionary = await database.query("SELECT id,name,start_timestamp,total_days,lock_expired FROM calendar_campaigns WHERE BINARY name=BINARY %s AND enabled='1' ORDER BY id LIMIT 2 FOR UPDATE" % Mysql.sql_text(params.campaign))
	if found.has("error"):return await moderation.abort()
	if found.rows.size() != 1:return await moderation.abort("calendar_campaign_unavailable")
	var campaign: Dictionary = found.rows[0];var day := int(params.day)
	var permission: Dictionary = await database.query("SELECT p.acc_calendar_force FROM users u JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
	if permission.has("error"):return await moderation.abort()
	var allowed: bool = not permission.rows.is_empty() and str(permission.rows[0].acc_calendar_force) == "1"
	if not eligible(campaign,day,moderation.now(),bool(params.get("force",false)),allowed):return await moderation.abort("calendar_day_unavailable")
	var claimed: Dictionary = await database.query("SELECT reward_id FROM calendar_rewards_claimed WHERE user_id=%d AND campaign_id=%d AND day=%d FOR UPDATE" % [uid,int(campaign.id),day])
	if claimed.has("error"):return await moderation.abort()
	if not claimed.rows.is_empty():await database.rollback();return {"backend":"godot","alreadyClaimed":true,"rewardId":int(claimed.rows[0].reward_id)}
	var choices: Dictionary = await database.query("SELECT * FROM calendar_rewards WHERE campaign_id=%d ORDER BY id" % int(campaign.id))
	if choices.has("error"):return await moderation.abort()
	if choices.rows.is_empty():return await moderation.abort("calendar_rewards_unavailable")
	var rule: Dictionary = choices.rows[rng.randi_range(0,choices.rows.size()-1)];var multiplier := 1.0
	var club: Dictionary = await database.query("SELECT id FROM users_subscriptions WHERE user_id=%d AND subscription_type='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,moderation.now()])
	if club.has("error"):return await moderation.abort()
	if not club.rows.is_empty():
		var config: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.calendar.pixels.hc_modifier'")
		if config.has("error"):return await moderation.abort()
		multiplier = 2.0 if config.rows.is_empty() else float(config.rows[0].value)
		if not is_finite(multiplier) or multiplier < 0:return await moderation.abort("invalid_calendar_configuration")
	var granted: Dictionary = await rewards.stage(uid,rule,moderation.now(),multiplier)
	if granted.has("error"):return await moderation.abort(str(granted.error))
	if not await moderation.write("INSERT INTO calendar_rewards_claimed(user_id,campaign_id,day,reward_id,timestamp) VALUES(%d,%d,%d,%d,%d)" % [uid,int(campaign.id),day,int(rule.id),moderation.now()]):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_calendar_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var result := {"backend":"godot","claimed":true,"campaignId":int(campaign.id),"day":day,"rewardId":int(rule.id),"name":str(rule.product_name),"reward":granted}
	if social.peer(uid) == peer:social.event.emit([peer],"calendar.claimed",result)
	if granted.get("subscription",{}).get("club",{}).has("awards"):await progression.publish(uid,granted.subscription.club.awards)
	return result
