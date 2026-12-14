extends RefCounted
## The actor must come from a current leased Wired frame. The account row
## serializes rewards and inventory changes with ordinary purchases and trades.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Text = preload("res://room_text.gd")
const KINDS := ["wf_act_give_credits","wf_act_give_duckets","wf_act_give_diamonds","wf_act_give_badge","wf_act_remove_badge","wf_act_remove_furni_inventory","wf_act_give_achievement","wf_act_give_respect","wf_act_kick_user","wf_act_mute_triggerer"]
var host
var rewards
var progression
var economy
var kicks: Array = []
func _init(runtime):host = runtime

func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false}
	var id := int(job.roomId);var state: Dictionary = host.states[id]
	var identity: Dictionary = state.units.get(int(job.actorId),{})
	if int(identity.get("type",0))!=1:return {"executed":false}
	var actor: Dictionary = identity.actor;var room: Dictionary = state.room
	var kind := str(job.interaction);var config: Dictionary = job.configuration
	if kind=="wf_act_kick_user":return await kick(frame,room,actor,str(config.message),now)
	if kind=="wf_act_mute_triggerer":return await mute(frame,room,actor,str(config.message))
	if rewards==null or progression==null or economy==null:return {"executed":false,"error":"wired_reward_authority_required"}
	var uid := int(actor.id)
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var account: Dictionary = await host.authority.moderation.account(uid,true,false)
	if account.has("error"):return await abort(str(account.error))
	var result := await stage(uid,kind,config)
	if result.has("error") or not host.valid(frame):return await abort(str(result.get("error","room_session_required")))
	if (await host.database.commit()).has("error"):return {"executed":false,"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"executed":true}
	if result.has("wallet"):
		var wallet: Dictionary = await economy.wallet(uid)
		if not wallet.has("error") and host.valid(frame):economy.event.emit([int(actor.peer)],"economy.wallet",wallet)
	if result.has("badge") and host.valid(frame):economy.event.emit([int(actor.peer)],"profile.badges.changed",{"userId":uid,"badge":result.badge})
	if result.has("removedItemId") and host.valid(frame):economy.event.emit([int(actor.peer)],"inventory.removed",{"userId":uid,"itemIds":[int(result.removedItemId)]})
	if result.has("awards"):await progression.publish(uid,result.awards)
	return {"executed":bool(result.get("executed",true))}

func abort(error: String) -> Dictionary:
	await host.database.rollback();return {"executed":false,"error":error}

func amount(raw: String) -> Dictionary:
	var pieces := raw.split(":",true)
	if pieces.size()>2 or not Furniture.java_integer(pieces[0]) or pieces.size()==2 and not Furniture.java_integer(pieces[1]):return {"error":"wired_currency_invalid"}
	return {"value":int(pieces[0]),"type":int(pieces[1]) if pieces.size()==2 else -1}

func stage(uid: int,kind: String,config: Dictionary) -> Dictionary:
	var raw := str(config.get("message",""))
	if kind in ["wf_act_give_credits","wf_act_give_duckets","wf_act_give_diamonds"]:
		var input := amount(raw)
		if input.has("error"):return input
		if kind!="wf_act_give_diamonds" and raw.contains(":"):return {"error":"wired_currency_invalid"}
		var currency := 0
		if kind=="wf_act_give_diamonds":
			currency = int(input.type)
			if currency==-1:
				var value: Dictionary = await host.database.query("SELECT value FROM emulator_settings WHERE `key`='seasonal.primary.type'")
				if value.has("error"):return value
				if value.rows.is_empty() or not Furniture.java_integer(str(value.rows[0].value)):return {"error":"wired_currency_invalid"}
				currency = int(value.rows[0].value)
		var result: Dictionary = await rewards.credits(uid,int(input.value)) if kind=="wf_act_give_credits" else await rewards.points(uid,currency,int(input.value))
		return result if result.has("error") else {"wallet":true}
	if kind in ["wf_act_give_badge","wf_act_remove_badge"]:
		if raw.is_empty() or Text.java_length(raw)>32:return {"executed":false}
		if kind=="wf_act_give_badge":return await rewards.badge(uid,raw)
		var removed: Dictionary = await host.database.query("DELETE FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s" % [uid,Mysql.sql_text(raw.to_lower())])
		return removed if removed.has("error") else ({"badge":raw} if int(removed.affected)>0 else {"executed":false})
	if kind=="wf_act_remove_furni_inventory":
		var items: Dictionary = await host.database.query("SELECT i.id FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.user_id=%d AND i.room_id=0 AND BINARY b.item_name=%s AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) ORDER BY i.id LIMIT 1 FOR UPDATE OF i" % [uid,Mysql.sql_text(raw)])
		if items.has("error"):return items
		if items.rows.is_empty():return {"executed":false}
		var item := int(items.rows[0].id)
		var removed: Dictionary = await host.database.query("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=0" % [item,uid])
		if removed.has("error"):return removed
		return {"removedItemId":item} if int(removed.affected)==1 else {"executed":false}
	var name := "RespectEarned";var points := int(config.get("amount",0))
	if kind=="wf_act_give_achievement":
		if raw=="ach_achievement:points <- Points are optional" or raw.is_empty():return {}
		var parts := raw.split(":",true);name = parts[0];points = 1
		if parts.size()>1:
			if not Furniture.java_integer(parts[1]):return {"executed":false}
			points = int(parts[1])
	else:
		var updated: Dictionary = await host.database.query("UPDATE users_settings SET respects_received=respects_received+(%d) WHERE user_id=%d LIMIT 1" % [points,uid])
		if updated.has("error"):return updated
	var awarded: Dictionary = await progression.awards.progress(uid,name,points)
	return awarded if awarded.has("error") else {"awards":[awarded]}

func tell(room: Dictionary,actor: Dictionary,message: String,bubble: int):
	if host.private_whisper.is_valid():host.private_whisper.call(int(actor.id),int(actor.peer),int(room.id),message,bubble)

func kick(frame: Dictionary,room: Dictionary,actor: Dictionary,message: String,now: int) -> Dictionary:
	var user: Dictionary = await host.authority.moderation.account(int(actor.id))
	if user.has("error") or not host.valid(frame):return {"executed":false}
	if str(user.get("acc_unkickable","0"))=="1" or int(room.payload.get("ownerId",0))==int(actor.id):
		tell(room,actor,"Tienes permiso para permanecer en esta sala.",1);return {"executed":true}
	if kicks.size()>=4096:return {"executed":false,"error":"wired_event_capacity"}
	actor.wired_visual_effect = 4
	host.rooms.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":4})
	if not message.is_empty():tell(room,actor,message,1)
	kicks.append({"due":now+2000,"frame":host.actor_effects.transient(frame)})
	return {"executed":true}

func mute(frame: Dictionary,room: Dictionary,actor: Dictionary,message: String) -> Dictionary:
	var uid := int(actor.id);var id := int(room.id)
	var permission: Dictionary = await host.database.query("SELECT p.acc_anyroomowner,EXISTS(SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d) AS rights FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % [id,uid,uid])
	if permission.has("error") or permission.rows.is_empty() or not host.valid(frame):return {"executed":false}
	if int(room.payload.get("ownerId",0))==uid or str(permission.rows[0].acc_anyroomowner)=="1" or int(permission.rows[0].rights)>0:return {"executed":false}
	var guild := int(host.states[id].get("guildId",0))
	if guild>0 and host.rooms.groups!=null and host.rooms.groups.enabled:
		var shared: Dictionary = await host.rooms.groups.rights(guild,uid)
		if shared.has("error") or shared.get("allowed",false) or not host.valid(frame):return {"executed":false}
	var mutes: Dictionary = room.get_or_add("wiredRoomMutes",{})
	mutes[uid] = int(Time.get_unix_time_from_system())+3600
	var online := int(host.online_count.call()) if host.online_count.is_valid() else 0
	tell(room,actor,message.replace("%user%",str(actor.name)).replace("%online_count%",str(online)).replace("%room_count%",str(host.rooms.runtime.rooms.size())),34)
	return {"executed":true}

func unload(room_id: int):kicks = kicks.filter(func(entry):return int(entry.frame.roomId)!=room_id)
func needs_work(now: int) -> bool:return kicks.any(func(entry):return now>=int(entry.due))
func step(now: int) -> Dictionary:
	for entry in kicks.duplicate():
		if now<int(entry.due):continue
		kicks.erase(entry)
		var frame: Dictionary = entry.frame
		if not host.valid(frame):continue
		var actor: Dictionary = host.states[int(frame.roomId)].units[int(frame.actorIndex)].actor
		var uid := int(actor.id);var peer := int(actor.peer)
		host.rooms.runtime.emit_to(int(frame.roomId),peer,"rooms.kicked",{"reason":"wired"})
		return await host.rooms.companions.simulation.depart(uid,peer)
	return {}
