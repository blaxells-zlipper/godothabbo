extends RefCounted
## Original UserNuxEvent controls and configured nux_gifts. Session progress is
## separate from the durable completion flag shared with the original users.
const Rules = preload("res://room_catalog.gd")
const Mysql = preload("res://mysql.gd")
const ANCHORS := ["BOTTOM_BAR_RECEPTION","BOTTOM_BAR_NAVIGATOR","CHAT_INPUT","CHAT_HISTORY_BUTTON","MEMENU_CLOTHES","BOTTOM_BAR_CATALOGUE","CREDITS_BUTTON","DUCKETS_BUTTON","DIAMONDS_BUTTON","FRIENDS_BAR_ALL_FRIENDS","BOTTOM_BAR_NAVIGATOR"]
var profile_ref: WeakRef
var profile:
	get:return profile_ref.get_ref()
var rewards
var sessions: Dictionary = {}
func _init(owner):
	profile_ref = weakref(owner);rewards = preload("res://native_rewards.gd").new(owner.database)
func peer_closed(peer: int):sessions.erase(peer)
func status(uid: int,lock := false) -> Dictionary:
	var rows: Dictionary = await profile.database.query("SELECT id,nux FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2%s" % [uid," FOR UPDATE" if lock else ""])
	if rows.has("error") or rows.rows.size()!=1:return {"error":"account_settings_unavailable"}
	return {"settingsId":int(rows.rows[0].id),"complete":str(rows.rows[0].nux)=="1"}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var current := await status(uid)
	if current.has("error"):return current
	if profile.social.peer(uid)!=peer:return {"error":"native_profile_session_required"}
	if method=="profile.nux.state":return {"backend":"godot","complete":bool(current.complete),"available":true}
	if method=="profile.nux.start":
		if not sessions.has(peer):sessions[peer] = {"uid":uid,"step":1}
		return await view(peer,current.complete)
	var session: Dictionary = sessions.get(peer,{})
	if int(session.get("uid",0))!=uid:return {"error":"nux_session_required"}
	if method=="profile.nux.advance":
		if not Rules.integer(params.get("step")) or int(params.step)<1 or int(params.step)>ANCHORS.size():return {"error":"invalid_nux_step"}
		if int(params.step)<int(session.step):return await view(peer,current.complete)
		if int(params.step)!=int(session.step):return {"error":"invalid_nux_step"}
		if int(session.step)<ANCHORS.size():
			session.step = int(session.step)+1
			return await view(peer,current.complete)
		var available := await gifts()
		if available.has("error"):return available
		if not current.complete and not available.gifts.is_empty():
			session.step = ANCHORS.size()+1
			return {"backend":"godot","step":int(session.step),"gifts":available.gifts}
		return await finish(uid,peer,0)
	if int(session.step)!=ANCHORS.size()+1:return {"error":"nux_session_required"}
	if method=="profile.nux.claim" and not Rules.integer(params.get("giftId")):return {"error":"invalid_nux_reward"}
	return await finish(uid,peer,int(params.get("giftId",0)) if method=="profile.nux.claim" else 0)
func view(peer: int,complete: bool) -> Dictionary:
	var step := int(sessions[peer].step)
	if step==ANCHORS.size()+1:
		var available := await gifts()
		if available.has("error"):return available
		return {"backend":"godot","step":step,"gifts":available.gifts}
	var selected: Dictionary = await profile.database.query("SELECT value FROM emulator_texts WHERE `key`=%s LIMIT 1" % Mysql.sql_text("nux.step."+str(step)))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"error":"nux_step_content_unavailable"}
	return {"backend":"godot","step":step,"replay":complete,"anchor":str(ANCHORS[step-1]),"text":str(selected.rows[0].value)}
func gifts() -> Dictionary:
	var setting: Dictionary = await profile.database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.nux.gifts.enabled'")
	if setting.has("error"):return {"error":"database_unavailable"}
	if setting.rows.is_empty() or str(setting.rows[0].value).to_lower() not in ["1","true"]:return {"gifts":[]}
	# Original NewUserGift.give has no room branch behavior. Item rewards
	# resolve their current base by exact installed item_name.
	var found: Dictionary = await profile.database.query("SELECT g.id,g.image,b.id AS baseId,b.id AS base_id,b.item_name,b.item_name AS name,b.public_name AS title,b.type,b.sprite_id FROM nux_gifts g JOIN items_base b ON BINARY b.item_name=BINARY g.value WHERE g.type='item' ORDER BY g.id,b.id LIMIT 101")
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>100:return {"error":"nux_reward_list_too_large"}
	var result: Array = [];var seen := {}
	for row in found.rows:
		if seen.has(int(row.id)) or not preload("res://furniture_resource_policy.gd").available(row):continue
		seen[int(row.id)] = true
		result.append(row)
	return {"gifts":result}
func finish(uid: int,peer: int,gift_id: int) -> Dictionary:
	var database = profile.database
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await profile.moderation.account(uid,true,false)
	if account.has("error"):return await profile.moderation.abort(str(account.error))
	var current := await status(uid,true)
	if current.has("error"):return await profile.moderation.abort(str(current.error))
	var gift := {}
	if gift_id!=0 and not current.complete:
		var available := await gifts()
		if available.has("error"):return await profile.moderation.abort(str(available.error))
		var found: Array = available.gifts.filter(func(row):return int(row.id)==gift_id)
		if found.is_empty():return await profile.moderation.abort("invalid_nux_reward")
		gift = await rewards.item(uid,int(found[0].baseId))
		if gift.has("error"):return await profile.moderation.abort(str(gift.error))
	if not current.complete and not await profile.moderation.write("UPDATE users_settings SET nux='1' WHERE id=%d AND user_id=%d" % [int(current.settingsId),uid]):return await profile.moderation.abort()
	if profile.social.peer(uid)!=peer:return await profile.moderation.abort("native_profile_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	sessions.erase(peer)
	if gift.has("id"):profile.progression.event.emit([peer],"inventory.changed",{"userId":uid})
	return {"backend":"godot","complete":true,"gift":gift}
