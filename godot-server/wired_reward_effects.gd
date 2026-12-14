extends RefCounted
## Original super-Wired rewards, staged with history and box counter in one TX.
## No public RPC accepts reward ids, amounts, targets or catalog grant payloads.
const Codec = preload("res://wired_game_codec.gd")
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["wf_act_give_reward"]
var host;var rewards
var catalog_reward: Callable
var publish_reward: Callable
var storage_ready := false
func _init(runtime):host = runtime
func ensure_storage() -> bool:
	if storage_ready:return true
	var found: Dictionary = await host.database.query("SELECT TABLE_NAME AS table_name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','rooms','items','wired_rewards_given','users_currency','users_badges','users_settings')")
	if found.has("error"):return false
	var engines := {}
	for row in found.rows:engines[str(row.table_name)] = str(row.engine).to_lower()
	for table in ["users","rooms","items","wired_rewards_given","users_currency","users_badges","users_settings"]:
		if engines.get(table,"")!="innodb":return false
	storage_ready = true;return true
static func select_reward(config: Dictionary,history: Array,now: int,random_number: int) -> Dictionary:
	if int(config.limit)>0 and int(config.limit)-int(config.given)==0:return {"alert":0}
	if history.is_empty():return {"none":true}
	var row: Dictionary = history[0];var count := int(row.get("row_count",0));var timestamp: Variant = row.get("timestamp");var elapsed := now-(0 if timestamp==null else int(timestamp))
	if count>=1 and int(config.reward_time)==0:return {"alert":1}
	if int(config.reward_time)==3 and elapsed<=60:return {"alert":8}
	var received: Array = []
	for entry in history:
		if entry.get("reward_id")!=null and not received.has(int(entry.reward_id)):received.append(int(entry.reward_id))
	if config.unique_rewards and not config.rewards.is_empty() and config.rewards.all(func(reward):return received.has(int(reward.id))):return {"alert":5}
	if int(config.reward_time)==2 and elapsed<3600*int(config.limit_interval):return {"alert":3}
	if int(config.reward_time)==1 and elapsed<86400*int(config.limit_interval):return {"alert":2}
	if config.unique_rewards:
		for reward in config.rewards:
			if not received.has(int(reward.id)):return {"reward":reward}
		return {"none":true}
	var offset := 0
	for reward in config.rewards:
		if random_number>=offset and random_number<=offset+int(reward.probability):return {"reward":reward}
		offset += int(reward.probability)
	return {"none":true}
func alert(actor: Dictionary,code: int):host.rooms.runtime.event.emit([int(actor.peer)],"wired.reward",{"alert":code})
func abort(error: String) -> Dictionary:await host.database.rollback();return {"executed":false,"error":error}
func execute(job: Dictionary,frame: Dictionary,_millis: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{})
	if int(identity.get("type",0))!=1:return {"executed":false}
	if rewards==null:return {"executed":false,"error":"wired_reward_authority_required"}
	var room: Dictionary = host.states[int(job.roomId)].room;var actor: Dictionary = identity.actor
	if room.get("mutating",false):return {"executed":false,"error":"room_operation_busy"}
	room.mutating = true;var result: Dictionary = await transaction(room,actor,job,frame);room.mutating = false;return result
func transaction(room: Dictionary,actor: Dictionary,job: Dictionary,frame: Dictionary) -> Dictionary:
	if not await ensure_storage():return {"executed":false,"error":"wired_reward_transaction_storage_required"}
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var user: Dictionary = await host.database.query("SELECT id,online,disabled FROM users WHERE id=%d FOR UPDATE" % int(actor.id))
	var meta: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	var box: Dictionary = await host.database.query("SELECT i.wired_data,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [int(job.itemId),int(room.id)])
	if user.has("error") or meta.has("error") or box.has("error"):return await abort("database_unavailable")
	if user.rows.size()!=1 or str(user.rows[0].online)!="0" or str(user.rows[0].disabled)!="0" or meta.rows.size()!=1 or int(meta.rows[0].users)>0 or box.rows.size()!=1 or str(box.rows[0].interaction_type)!="wf_act_give_reward" or not host.valid(frame):return await abort("room_session_required")
	var config := Codec.decode("wf_act_give_reward",str(box.rows[0].wired_data),room.payload.get("furniture",[]))
	if config.has("error"):return await abort(str(config.error))
	if int(config.limit)>0 and int(config.limit)==int(config.given):
		await host.database.rollback()
		if host.valid(frame):alert(actor,0)
		return {"executed":false}
	if config.rewards.is_empty():await host.database.rollback();return {"executed":false}
	# The original COUNT(*) plus * is invalid under ONLY_FULL_GROUP_BY and,
	# with strict mode disabled, selects an arbitrary grant's timestamp/id.
	# Use a valid aggregate for count/latest time, then the complete distinct
	# identity set for uniqueness; old received rewards must not reappear.
	var summary: Dictionary = await host.database.query("SELECT COUNT(*) AS row_count,COALESCE(MAX(timestamp),0) AS timestamp FROM wired_rewards_given WHERE user_id=%d AND wired_item=%d" % [int(actor.id),int(job.itemId)])
	if summary.has("error") or summary.rows.size()!=1:return await abort("database_unavailable")
	var history: Array = [summary.rows[0]]
	if config.unique_rewards:
		var granted: Dictionary = await host.database.query("SELECT DISTINCT reward_id FROM wired_rewards_given WHERE user_id=%d AND wired_item=%d ORDER BY reward_id" % [int(actor.id),int(job.itemId)])
		if granted.has("error"):return await abort("database_unavailable")
		history.append_array(granted.rows)
	var now := int(Time.get_unix_time_from_system());var selection := select_reward(config,history,now,host.stacks.random.randi_range(0,100))
	if not selection.has("reward"):
		await host.database.rollback()
		if selection.has("alert") and host.valid(frame):alert(actor,int(selection.alert))
		return {"executed":false}
	var reward: Dictionary = selection.reward
	if int(config.limit)>0:config.given = preload("res://wired_highscores.gd").int32(int(config.given)+1)
	var recorded: Dictionary = await host.database.query("INSERT INTO wired_rewards_given(wired_item,user_id,reward_id,timestamp) VALUES(%d,%d,%d,%d)" % [int(job.itemId),int(actor.id),int(reward.id),now])
	var saved: Dictionary = await host.database.query("UPDATE items SET wired_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(Codec.encode("wf_act_give_reward",config).stored)),int(job.itemId),int(room.id)])
	if recorded.has("error") or saved.has("error"):return await abort("database_unavailable")
	var staged: Dictionary = await stage(int(actor.id),reward,now)
	if staged.has("error"):return await abort(str(staged.error))
	if not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):host.rooms.invalidate(int(room.id));return {"executed":false,"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"executed":true,"retired":true}
	var node: Dictionary = host.stacks.rooms[int(room.id)].nodes.get(int(job.itemId),{})
	if not node.is_empty():node.configuration.given = int(config.given)
	if publish_reward.is_valid():await publish_reward.call(int(actor.id),staged)
	if host.valid(frame) and staged.has("alert"):alert(actor,int(staged.alert))
	return {"executed":true}
func stage(uid: int,reward: Dictionary,now: int) -> Dictionary:
	if reward.badge:
		var badge: Dictionary = await rewards.badge(uid,str(reward.data))
		if badge.has("error"):return badge
		return {"badges":[str(reward.data)],"alert":7} if badge.get("granted",false) else {"unchanged":true}
	var data := str(reward.data).split("#",true)
	if data.size()!=2 or data[1].is_empty():return {"unchanged":true}
	var type := str(data[0]);var text := str(data[1])
	if type.to_lower() in ["credits","pixels","furni","respect","cata"] or type.begins_with("points"):
		if not Furniture.java_integer(text):return {"error":"wired_reward_value_invalid"}
	var value := int(text)
	if type.nocasecmp_to("credits")==0:
		var result: Dictionary = await rewards.credits(uid,value)
		return result if result.has("error") else {"wallet":true}
	if type.nocasecmp_to("pixels")==0 or type.begins_with("points"):
		var currency := 0
		if type.begins_with("points"):
			var suffix := type.replace("points","");currency = int(suffix) if Furniture.java_integer(suffix) else 5
		var result: Dictionary = await rewards.points(uid,currency,value)
		return result if result.has("error") else {"wallet":true}
	if type.nocasecmp_to("furni")==0:
		var result: Dictionary = await rewards.item(uid,value)
		if result.has("error"):return result
		return {"items":[result],"alert":6} if result.has("id") else {"unchanged":true}
	if type.nocasecmp_to("respect")==0:
		var result: Dictionary = await host.database.query("UPDATE users_settings SET respects_received=respects_received+(%d) WHERE user_id=%d LIMIT 1" % [value,uid])
		return result if result.has("error") else {"respect":value}
	if type.nocasecmp_to("cata")==0:
		if not catalog_reward.is_valid():return {"error":"wired_catalog_reward_authority_required"}
		var result: Dictionary = await catalog_reward.call(uid,value,now)
		if result.get("error","") in ["catalog_reward_offer_missing","catalog_badge_already_owned","catalog_limited_sold_out","catalog_limited_daily_total","catalog_limited_daily_item"]:return {"unchanged":true,"alert":6}
		if result.has("error"):return result
		result.alert = 6;return result
	return {"unchanged":true}
