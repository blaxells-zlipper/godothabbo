extends RefCounted
## BuyPassEvent and RewardManager.boughtPass share the same original levels,
## currencies and reward tables with the Wired XP authority.
const Receipts = preload("res://native_receipts.gd")
const Rules = preload("res://room_catalog.gd")
const Rewards = preload("res://native_rewards.gd")
const LevelRewards = preload("res://wired_level_effect.gd")
const KIND := "level-pass"

static func buy(profile,uid: int,peer: int,params: Dictionary,config: Dictionary) -> Dictionary:
	if not Receipts.valid(params.get("request")) or not Rules.integer(params.get("price")) or not Rules.integer(params.get("currency")):return {"error":"invalid_level_pass_purchase"}
	var database = profile.database
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await profile.moderation.account(uid,true,false)
	if account.has("error"):return await profile.moderation.abort(str(account.error))
	var receipts := Receipts.new(database)
	var purchase := {"price":int(params.price),"currency":int(params.currency)}
	var request := str(params.request)
	var replay := await receipts.lookup(uid,request,KIND,purchase)
	if replay.has("error"):return await profile.moderation.abort(str(replay.error))
	if replay.has("receipt"):
		await database.rollback();return replay.receipt
	var price := int(config.passPrice);var currency := int(config.passCurrency)
	if price<=0 or currency< -1 or config.step<=0 or config.maximum<=0:return await profile.moderation.abort("level_pass_configuration_invalid")
	if int(purchase.price)!=price or int(purchase.currency)!=currency:return await profile.moderation.abort("level_pass_price_changed")
	var selected: Dictionary = await database.query("SELECT credits,ls_experience,ls_pass FROM users WHERE id=%d FOR UPDATE" % uid)
	if selected.has("error") or selected.rows.size()!=1:return await profile.moderation.abort("database_unavailable")
	var user: Dictionary = selected.rows[0]
	if str(user.ls_pass)=="1":return await profile.moderation.abort("level_pass_already_owned")
	var balance := int(user.credits)
	if currency>=0:
		selected = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,currency])
		if selected.has("error") or selected.rows.size()>1:return await profile.moderation.abort("database_unavailable")
		balance = 0 if selected.rows.is_empty() else int(selected.rows[0].amount)
	if balance<price:return await profile.moderation.abort("level_pass_balance_insufficient")
	var rewards := Rewards.new(database)
	var charged := await rewards.credits(uid,-price) if currency== -1 else await rewards.points(uid,currency,-price)
	if charged.has("error"):return await profile.moderation.abort(str(charged.error))
	var level := floori(float(user.ls_experience)/float(config.step))
	var prizes: Dictionary = await database.query("SELECT id,`level`,credits,diamonds,duckets,points_amount,points_type,item_ids,badge,ls_name_color_id,ls_prefix_id FROM ls_rewards_pass WHERE `level` BETWEEN 1 AND %d ORDER BY `level`,id" % level)
	if prizes.has("error"):return await profile.moderation.abort("database_unavailable")
	var per_level := {}
	for prize in prizes.rows:per_level[int(prize.level)] = prize
	var items: Array = [];var badges: Array = []
	for prize in per_level.values():
		var staged := await LevelRewards.stage_reward(uid,prize,rewards,items,badges)
		if staged.has("error"):return await profile.moderation.abort(str(staged.error))
	if not await rewards.write("UPDATE users SET ls_pass='1' WHERE id=%d" % uid):return await profile.moderation.abort()
	var result := {"backend":"godot","success":true,"hasPass":true,"price":price,"currency":currency,"rewardLevels":per_level.size(),"items":items,"badges":badges}
	var recorded := await receipts.save(uid,request,KIND,purchase,result)
	if recorded.has("error"):return await profile.moderation.abort(str(recorded.error))
	if profile.social.peer(uid)!=peer:return await profile.moderation.abort("native_profile_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if profile.social.peer(uid)==peer:
		if not items.is_empty():profile.progression.event.emit([peer],"inventory.changed",{"userId":uid})
		for badge in badges:profile.progression.event.emit([peer],"profile.badges.changed",{"userId":uid,"badge":badge})
	return result
