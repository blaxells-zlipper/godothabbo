extends RefCounted
## Reception reads original public definitions. Campaign claims derive their
## badge from configuration under the same user lock as the badge insert.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const HOF_QUERY := "SELECT users.look, users.username, users.id, users_settings.hof_points FROM users_settings INNER JOIN users ON users_settings.user_id = users.id WHERE hof_points > 0 ORDER BY hof_points DESC, users.id ASC LIMIT 10"
var progression;var moderation;var database;var social;var rewards
func _init(authority,grants):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rewards = grants
func configuration() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` LIKE 'hotelview.%' OR `key` LIKE 'hotel.view.ltdcountdown.%'")
	if found.has("error"):return {"error":"database_unavailable"}
	var result := {}
	for row in found.rows:result[str(row.key)] = str(row.value)
	return {"values":result}
static func badge_rule(config: Dictionary,key: String) -> Dictionary:
	var prefix := "hotelview.badgereward."+key
	var code := str(config.get(prefix+".badge",""));var legacy := str(config.get(prefix+"badge",""))
	# The original claim handler misses the separator used by its own display
	# handler. Accept one spelling; conflicting definitions require a repair.
	if not code.is_empty() and not legacy.is_empty() and code != legacy:return {"error":"ambiguous_reception_badge"}
	return {"key":key,"badge":legacy if code.is_empty() else code,"enabled":str(config.get(prefix+".enabled","0")) == "1"}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not progression.enabled:return {"error":"native_reception_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_reception_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	if method == "reception.state":return await state(uid)
	if method not in ["reception.badge","reception.badge.claim"]:return {"error":"unknown_reception_method"}
	var key: Variant = params.get("key")
	if not key is String or key.is_empty() or Text.java_length(key) > 100 or key.to_utf8_buffer().has(0):return {"error":"invalid_reception_campaign"}
	if method == "reception.badge":
		var config := await configuration()
		if config.has("error"):return config
		var rule := badge_rule(config.values,key);rule.backend = "godot";return rule
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	user = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	var config := await configuration()
	if config.has("error"):return await moderation.abort()
	var rule := badge_rule(config.values,key)
	if rule.has("error"):return await moderation.abort(str(rule.error))
	if not rule.enabled or str(rule.badge).is_empty():return await moderation.abort("reception_campaign_unavailable")
	var granted: Dictionary = await rewards.badge(uid,str(rule.badge))
	if granted.has("error"):return await moderation.abort(str(granted.error))
	if social.peer(uid) != peer:return await moderation.abort("native_reception_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var result := {"backend":"godot","success":true,"reward":granted}
	if social.peer(uid) == peer:social.event.emit([peer],"reception.badge.claimed",result)
	return result
func state(uid: int) -> Dictionary:
	var config := await configuration()
	if config.has("error"):return config
	var values: Dictionary = config.values
	var news: Dictionary = await database.query("SELECT id,title,`text`,button_text,button_type,button_link,image FROM hotelview_news ORDER BY id DESC LIMIT 10")
	if news.has("error"):return {"error":"database_unavailable"}
	var ranking: Array = [];var ranking_status := "disabled"
	var query := str(values.get("hotelview.halloffame.query",""))
	if not query.is_empty():
		if query != HOF_QUERY:ranking_status = "configuration_requires_mapping"
		else:
			var found: Dictionary = await database.query(HOF_QUERY)
			if found.has("error"):return {"error":"database_unavailable"}
			ranking = found.rows;ranking_status = "active"
	var type := int(values.get("hotelview.promotional.points.type","0"));var required := int(values.get("hotelview.promotional.points","0"))
	var currency: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d" % [uid,type])
	if currency.has("error"):return {"error":"database_unavailable"}
	var amount := 0 if currency.rows.is_empty() else int(currency.rows[0].amount)
	var campaigns: Array = [];var keys: Array = []
	for key in values:
		if str(key).begins_with("hotelview.badgereward.") and str(key).ends_with(".enabled"):keys.append(str(key).trim_prefix("hotelview.badgereward.").trim_suffix(".enabled"))
	keys.sort()
	for key in keys:
		var rule := badge_rule(values,key)
		if rule.has("error"):rule.key = key
		elif not rule.enabled:continue
		campaigns.append(rule)
	var ltd := {"enabled":str(values.get("hotel.view.ltdcountdown.enabled","0")) == "1"}
	if ltd.enabled:
		ltd.seconds = maxi(int(values.get("hotel.view.ltdcountdown.timestamp","0"))-moderation.now(),-1)
		ltd.itemId = -1 if int(ltd.seconds) > 0 else int(values.get("hotel.view.ltdcountdown.itemid","0"))
		ltd.pageId = -1 if int(ltd.seconds) > 0 else int(values.get("hotel.view.ltdcountdown.pageid","0"))
		ltd.name = "" if int(ltd.seconds) > 0 else str(values.get("hotel.view.ltdcountdown.itemname",""))
	return {"backend":"godot","news":news.rows,"ranking":ranking,"rankingStatus":ranking_status,"badgeCampaigns":campaigns,"limited":ltd,"promotion":{"required":required,"remaining":maxi(required-amount,0),"points":amount,"type":type,"itemId":int(values.get("hotelview.promotional.reward.id","0")),"name":str(values.get("hotelview.promotional.reward.name",""))}}
