extends RefCounted
## The installed LevelSystem reward is separate from RPG character XP.
## Experience and all crossed level rewards commit together on users.id.
const Furniture = preload("res://room_furniture.gd")
const Mysql = preload("res://mysql.gd")
const Resources = preload("res://furniture_resource_policy.gd")
var host
func _init(runtime):host = runtime

static func next_xp(current: int,requested: int,multiplier: float,step: int,maximum: int) -> int:
	return mini(step*maximum,current+maxi(0,floori(float(requested)*multiplier+0.5))) if current<step*maximum else current

func execute(job: Dictionary,frame: Dictionary) -> Dictionary:
	if not host.valid(frame):return {"executed":false}
	var raw := str(job.configuration.get("message",""))
	if not Furniture.java_integer(raw):return {"executed":false}
	var amount := int(raw)
	if amount<=0 or amount>100000000:return {"executed":true}
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{})
	if int(identity.get("type",0))!=1:return {"executed":false}
	var actor: Dictionary = identity.actor;var uid := int(actor.id)
	var grants = host.account_effects.rewards;var economy = host.account_effects.economy
	if grants==null or economy==null:return {"executed":false,"error":"wired_reward_authority_required"}
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var account: Dictionary = await host.authority.moderation.account(uid,true,false)
	if account.has("error"):return await host.account_effects.abort(str(account.error))
	var config: Dictionary = await host.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('level.activated','level.experience','level.max','level.multiplier','level.as_currency.type')")
	if config.has("error"):return await host.account_effects.abort("database_unavailable")
	var settings := {}
	for row in config.rows:settings[str(row.key)] = str(row.value)
	var staged := await stage_xp(host.database,uid,amount,settings,grants)
	if staged.has("error"):return await host.account_effects.abort(str(staged.error))
	if not staged.get("changed",false):
		await host.database.rollback();return {"executed":true}
	if not host.valid(frame):return await host.account_effects.abort("database_unavailable")
	if (await host.database.commit()).has("error"):return {"executed":false,"error":"database_commit_uncertain"}
	if host.valid(frame):
		var peer := int(actor.peer)
		var room_id := int(job.roomId)
		host.rooms.runtime.emit_to(room_id,peer,"wired.bubble_alert",{"message":"Nivel %d" % int(staged.level) if staged.levelUp else "+%d experiencia" % int(staged.gained),"experience":int(staged.experience),"level":int(staged.level)})
		economy.event.emit([peer],"profile.level.changed",staged)
		if not staged.items.is_empty():economy.event.emit([peer],"inventory.changed",{"userId":uid})
		for badge in staged.badges:economy.event.emit([peer],"profile.badges.changed",{"userId":uid,"badge":badge})
		var wallet: Dictionary = await economy.wallet(uid)
		if not wallet.has("error") and host.valid(frame):economy.event.emit([peer],"economy.wallet",wallet)
	return {"executed":true}

## Caller holds the original user row lock and owns the transaction.
static func stage_xp(database,uid: int,amount: int,settings: Dictionary,grants) -> Dictionary:
	if str(settings.get("level.activated","0")) not in ["1","true"]:return {"changed":false}
	var step := int(settings.get("level.experience",0));var maximum := int(settings.get("level.max",0));var multiplier := float(settings.get("level.multiplier",0))
	if step<=0 or maximum<=0 or maximum*step>2147483647 or not is_finite(multiplier) or multiplier<0:return {"error":"wired_levels_configuration_invalid"}
	var original: Dictionary = await database.query("SELECT ls_experience,ls_pass FROM users WHERE id=%d FOR UPDATE" % uid)
	if original.has("error") or original.rows.size()!=1:return {"error":"wired_levels_storage_required"}
	var previous := int(original.rows[0].ls_experience)
	var updated := next_xp(previous,amount,multiplier,step,maximum)
	if updated<=previous:return {"changed":false}
	var before_level := previous/step;var after_level := updated/step
	var owned_items: Array = [];var badges: Array = []
	if before_level<after_level:
		var tables := ["ls_rewards","ls_rewards_pass"] if str(original.rows[0].ls_pass)=="1" else ["ls_rewards"]
		for table in tables:
			var prizes: Dictionary = await database.query("SELECT id,`level`,credits,diamonds,duckets,points_amount,points_type,item_ids,badge,ls_name_color_id,ls_prefix_id FROM `%s` WHERE `level`>%d AND `level`<=%d ORDER BY `level`,id" % [table,before_level,after_level])
			if prizes.has("error"):return {"error":"database_unavailable"}
			var selected := {}
			for prize in prizes.rows:selected[int(prize.level)] = prize
			for prize in selected.values():
				var result := await stage_reward(uid,prize,grants,owned_items,badges)
				if result.has("error"):return result
		var currency := int(settings.get("level.as_currency.type",0))
		var synced := await stage_level_currency(database,uid,currency,after_level,grants)
		if synced.has("error"):return synced
	if not await grants.write("UPDATE users SET ls_experience=%d WHERE id=%d" % [updated,uid]):return {"error":"database_unavailable"}
	return {"changed":true,"gained":updated-previous,"level":after_level,"levelUp":after_level>before_level,"experience":updated,"items":owned_items,"badges":badges}

static func stage_level_currency(database,uid: int,currency: int,level: int,grants) -> Dictionary:
	var balance: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,currency])
	if balance.has("error"):return {"error":"database_unavailable"}
	var current := 0 if balance.rows.is_empty() else int(balance.rows[0].amount)
	if current==level:return {"changed":false}
	var written: Dictionary = await grants.points(uid,currency,level-current)
	return written if written.has("error") else {"changed":true}

static func stage_reward(uid: int,prize: Dictionary,grants,items: Array,badges: Array) -> Dictionary:
	if int(prize.credits)>0 and (await grants.credits(uid,int(prize.credits))).has("error"):return {"error":"database_unavailable"}
	for reward in [[5,int(prize.diamonds)],[0,int(prize.duckets)],[int(prize.points_type),int(prize.points_amount)]]:
		if reward[1]>0 and (await grants.points(uid,reward[0],reward[1])).has("error"):return {"error":"database_unavailable"}
	for token in str(prize.item_ids).split(";",false):
		if not Furniture.java_integer(token) or int(token)<=0 or not Resources.allowed_id(int(token)):continue
		var delivered: Dictionary = await grants.item(uid,int(token))
		if delivered.has("error"):return delivered
		if delivered.has("id"):items.append(int(delivered.id))
	if str(prize.badge) not in ["0",""]:
		var badge: Dictionary = await grants.badge(uid,str(prize.badge))
		if badge.has("error"):return badge
		if badge.has("badge"):badges.append(str(badge.badge))
	for reward in [["ls_prefixes_owned","prefix_id",int(prize.ls_prefix_id)],["ls_name_colors_owned","name_color_id",int(prize.ls_name_color_id)]]:
		if reward[2]<=0:continue
		var owned: Dictionary = await grants.database.query("SELECT id FROM `%s` WHERE user_id=%d AND `%s`=%d LIMIT 1 FOR UPDATE" % [reward[0],uid,reward[1],reward[2]])
		if owned.has("error"):return {"error":"database_unavailable"}
		if owned.rows.is_empty() and not await grants.write("INSERT INTO `%s`(user_id,`%s`,`timestamp`) VALUES(%d,%d,%d)" % [reward[0],reward[1],uid,reward[2],int(Time.get_unix_time_from_system())]):return {"error":"database_unavailable"}
	return {}
