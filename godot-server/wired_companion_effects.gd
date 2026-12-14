extends RefCounted
## Installed bot effects and their actor-bound 500ms follow/handover tasks.
const Codec = preload("res://wired_companion_codec.gd")
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const HandItems = preload("res://room_handitems.gd")
const Runtime = preload("res://room_runtime.gd")
const KINDS = Codec.KINDS
var host
var following: Dictionary = {}
var handovers: Array = []
var transform: Callable
var pet_transform
func _init(runtime):host = runtime;pet_transform = preload("res://avatar_pet_transform.gd").new(host.database,host.rooms)
func unload(room_id: int):
	for key in following.keys():
		if int(following[key].frame.roomId)==room_id:following.erase(key)
	handovers = handovers.filter(func(task):return int(task.frame.roomId)!=room_id)
func bots(room: Dictionary,name: String) -> Array:
	return room.inhabitants.values().filter(func(actor):return int(actor.get("unit_type",0)) in [3,4] and str(actor.get("name","")).nocasecmp_to(name)==0)
func task_frame(room: Dictionary,bot: Dictionary) -> Dictionary:
	return host.actor_effects.transient(host.capture(int(room.id),"CALL_STACKS",bot))
func same_bot(room: Dictionary,bot: Dictionary) -> bool:return is_same(room.inhabitants.get(int(bot.id)),bot)
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room;var data: Dictionary = job.configuration;var kind := str(job.interaction)
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{})
	var actor: Dictionary = identity.get("actor",{});var habbo := not actor.is_empty() and int(identity.get("type",0))==1
	if kind=="wf_act_make_pet":
		if not habbo:return {"executed":false}
		if transform.is_valid():return await transform.call(room,actor,str(data.get("message","")),frame)
		return await make_pet(room,actor,str(data.get("message","")),frame)
	var selected := bots(room,str(data.get("botName","")))
	if kind in ["wf_act_bot_talk","wf_act_bot_talk_to_avatar"]:
		if kind=="wf_act_bot_talk_to_avatar" and (not habbo or selected.size()!=1):return {"executed":false}
		if selected.size()==1:return await talk(room,selected[0],actor if habbo else {},data,kind,frame)
		return {"executed":true}
	if kind=="wf_act_bot_clothes":
		if selected.size()!=1:return {"executed":true}
		return await clothes(room,selected[0],str(data.get("look","")),frame)
	if selected.size()!=1:return {"executed":kind=="wf_act_bot_move"}
	var bot: Dictionary = selected[0]
	if kind=="wf_act_bot_follow_avatar":
		if not habbo:return {"executed":false}
		var key := str(room.id)+":"+str(bot.id)
		bot.bot_state = bot.get("bot_state",{})
		if int(data.get("mode",0))==0:bot.bot_state.following = 0;following.erase(key)
		else:
			bot.bot_state.following = int(actor.id)
			following[key] = {"frame":host.actor_effects.transient(frame),"botFrame":task_frame(room,bot),"bot":bot,"room":room,"actor":actor,"reached":false,"due":now}
		return {"executed":true}
	if kind=="wf_act_bot_give_handitem":
		if not habbo:return {"executed":false}
		if handovers.size()>=4096:return {"executed":false,"error":"wired_callback_capacity"}
		var goal: Variant = HandItems.adjacent(room,bot,actor.at)
		if goal!=null:host.rooms.companions.simulation.set_goal(room,bot,goal)
		host.rooms.handitems.set_item(room,bot,int(data.get("handItem",0)),now/1000.0)
		handovers.append({"frame":host.actor_effects.transient(frame),"botFrame":task_frame(room,bot),"bot":bot,"actor":actor,"room":room,"goal":goal,"item":int(data.get("handItem",0)),"due":now})
		return {"executed":true}
	var ids: Array = data.get("itemIds",[]);var valid: Array = []
	for id in ids:
		var item: Dictionary = host.rooms.cached_item(room,int(id))
		if not item.is_empty():valid.append(item)
	if kind=="wf_act_bot_move":
		var candidates: Array = valid.filter(func(item):return not preload("res://room_furniture.gd").cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)).has(bot.at))
		var node: Dictionary = host.stacks.rooms[int(room.id)].nodes.get(int(job.itemId),{})
		if not node.is_empty():node.configuration.itemIds = valid.map(func(item):return int(item.id))
		if not candidates.is_empty():
			var item: Dictionary = candidates[host.stacks.random.randi_range(0,candidates.size()-1)]
			host.rooms.companions.simulation.set_goal(room,bot,Vector2i(int(item.x),int(item.y)))
		return {"executed":true}
	if kind=="wf_act_bot_teleport":
		if ids.is_empty():return {"executed":false}
		# The original chooses from the stored set before skipping removed items.
		# A now-invalid selection can therefore result in a successful no-op.
		var index: int = host.stacks.random.randi_range(0,ids.size()-1)
		if index>=valid.size():return {"executed":true}
		var bot_frame: Dictionary = host.capture(int(room.id),"CALL_STACKS",bot);var directed := job.duplicate(true)
		directed.actorId = int(bot_frame.actorIndex);directed.interaction = "wf_act_teleport_to";directed.configuration = {"itemIds":[int(valid[index].id)]}
		return host.actor_effects.execute(directed,bot_frame,now)
	return {"executed":false}
func make_pet(room: Dictionary,actor: Dictionary,message: String,frame: Dictionary) -> Dictionary:
	if message.is_empty():return {"executed":false}
	var fields := Codec.split_java(message," ");var race := 0;var color := "FFFFFF"
	if fields.size()>=2:
		if not preload("res://room_furniture.gd").java_integer(fields[1]):return {"executed":false}
		race = int(fields[1])
	if fields.size()>=3:color = fields[2]
	var resolved: Dictionary = await pet_transform.resolve(fields[0],race,color)
	if resolved.has("error"):return {"executed":false,"error":resolved.error}
	if resolved.get("missing",false):return {"executed":false}
	if not host.valid(frame):return {"executed":false,"retired":true}
	pet_transform.apply(room,actor,resolved.appearance)
	return {"executed":true}
func substitute(room: Dictionary,bot: Dictionary,actor: Dictionary,message: String,configured_name: String) -> Dictionary:
	if actor.is_empty():return {"text":message}
	var texts: Dictionary = await host.database.query("SELECT `key`,value FROM emulator_texts WHERE `key` LIKE 'wired.variable.%'")
	var settings: Dictionary = await host.database.query("SELECT value FROM emulator_settings WHERE `key`='seasonal.primary.type'")
	var user: Dictionary = await host.database.query("SELECT credits FROM users WHERE id=%d AND online='0' AND disabled='0'" % int(actor.id))
	var points: Dictionary = await host.database.query("SELECT type,amount FROM users_currency WHERE user_id=%d" % int(actor.id))
	if texts.has("error") or settings.has("error") or user.has("error") or points.has("error"):return {"error":"database_unavailable"}
	if user.rows.is_empty():return {"error":"wired_actor_retired"}
	var labels := {};var amounts := {};var seasonal := 0 if settings.rows.is_empty() else int(settings.rows[0].value)
	for row in texts.rows:labels[str(row.key).trim_prefix("wired.variable.")] = str(row.value)
	for row in points.rows:amounts[int(row.type)] = int(row.amount)
	var values := {"username":str(actor.name),"credits":str(user.rows[0].credits),"pixels":str(amounts.get(0,0)),"points":str(amounts.get(seasonal,0)),"owner":str(room.payload.get("ownerName","")),"item_count":str(room.payload.get("furniture",[]).size()),"name":configured_name,"roomname":str(room.payload.get("name","")),"user_count":str(room.actors.size())}
	for key in ["username","credits","pixels","points","owner","item_count","name","roomname","user_count"]:message = message.replace(str(labels.get(key,"%"+key+"%")),str(values[key]))
	return {"text":message}
func intercept_speech(room: Dictionary,bot: Dictionary,message: String) -> bool:
	var frame: Dictionary = host.capture(int(room.id),"SAY_SOMETHING",bot,{"text":message})
	return not frame.is_empty() and bool(host.dispatch_frame(frame,frame.context).get("matched",false))
func talk(room: Dictionary,bot: Dictionary,actor: Dictionary,data: Dictionary,kind: String,frame: Dictionary) -> Dictionary:
	var substituted := await substitute(room,bot,actor,str(data.get("message","")),str(data.get("botName","")))
	if substituted.has("error"):return {"executed":false,"error":substituted.error}
	if not host.valid(frame) or not same_bot(room,bot):return {"executed":false,"retired":true}
	var message := str(substituted.text)
	if intercept_speech(room,bot,message):return {"executed":true,"speechIntercepted":true}
	var recipients: Array = [];var mode := "talk"
	if kind=="wf_act_bot_talk_to_avatar" and int(data.get("mode",0))==1:recipients = [int(actor.peer)];mode = "whisper"
	else:
		for person in room.actors.values():
			if not person.get("ignore_bots",false):recipients.append(int(person.peer))
		if kind=="wf_act_bot_talk_to_avatar":message = str(actor.name)+": "+message
		elif int(data.get("mode",0))==1:mode = "shout"
	room.revision += 1
	host.rooms.runtime.event.emit(recipients,"rooms.bot_speech",{"roomId":int(room.id),"revision":int(room.revision),"userId":int(bot.id),"message":message,"kind":mode,"bubble":int(bot.get("view",{}).get("bubble",2))})
	if mode!="whisper" and message in ["o/","_o/"]:host.rooms.runtime.emit_room(int(room.id),"rooms.action",{"userId":int(bot.id),"action":1})
	return {"executed":true}
func clothes(room: Dictionary,bot: Dictionary,look: String,frame: Dictionary) -> Dictionary:
	if room.get("mutating",false):return {"executed":false,"error":"room_operation_busy"}
	room.mutating = true;var result := await save_look(room,bot,look,frame);room.mutating = false;return result
func save_look(room: Dictionary,bot: Dictionary,look: String,frame: Dictionary) -> Dictionary:
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var owner := int(bot.get("view",{}).get("owner_id",0));var entity := int(bot.get("view",{}).get("entityId",0))
	var user: Dictionary = await host.database.query("SELECT id,online FROM users WHERE id=%d FOR UPDATE" % owner)
	var meta: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	var row: Dictionary = await host.database.query("SELECT user_id,room_id FROM bots WHERE id=%d FOR UPDATE" % entity)
	if user.has("error") or meta.has("error") or row.has("error"):await host.database.rollback();return {"executed":false,"error":"database_unavailable"}
	if user.rows.size()!=1 or str(user.rows[0].online)!="0" or meta.rows.size()!=1 or int(meta.rows[0].users)>0 or row.rows.size()!=1 or int(row.rows[0].user_id)!=owner or int(row.rows[0].room_id)!=int(room.id) or not host.valid(frame) or not same_bot(room,bot):
		await host.database.rollback();return {"executed":false,"retired":true}
	var saved: Dictionary = await host.database.query("UPDATE bots SET figure=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(look),entity,int(room.id)])
	if saved.has("error"):await host.database.rollback();return {"executed":false,"error":"database_unavailable"}
	if not host.valid(frame) or not same_bot(room,bot):await host.database.rollback();return {"executed":false,"retired":true}
	if (await host.database.commit()).has("error"):host.rooms.invalidate(int(room.id));return {"executed":false,"error":"database_commit_uncertain"}
	if host.valid(frame) and same_bot(room,bot):bot.figure = look;host.rooms.runtime.emit_room(int(room.id),"rooms.figure",{"userId":int(bot.id),"figure":look})
	return {"executed":true}
func poll(now: int):
	for key in following.keys():
		var task: Dictionary = following[key]
		if not host.valid(task.frame) or not host.valid(task.botFrame):
			if host.valid(task.botFrame):task.bot.bot_state.following = 0
			following.erase(key);continue
		if now<int(task.due) or task.room.get("mutating",false):continue
		task.due = now+500;var actor: Dictionary = task.actor;var bot: Dictionary = task.bot
		var distance := Vector2(actor.at).distance_to(Vector2(bot.at))
		if distance<2.0:
			if not task.reached:host.enqueue(int(task.room.id),"BOT_REACHED_AVTR",bot);task.reached = true
		else:task.reached = false
		var direction := posmod(int(actor.direction)+4,8);var target: Vector2i = actor.at+Geometry.DIRECTIONS[direction]
		if target.x<0 or target.y<0:target = actor.at+Geometry.DIRECTIONS[posmod(int(actor.direction),8)]
		if not task.room.geometry.tiles.has(target):following.erase(key);continue
		host.rooms.companions.simulation.set_goal(task.room,bot,target);bot.can_walk = true
	for task in handovers.duplicate():
		if not host.valid(task.frame) or not host.valid(task.botFrame):
			if host.valid(task.botFrame):host.rooms.handitems.set_item(task.room,task.bot,0,now/1000.0)
			handovers.erase(task);continue
		if now<int(task.due) or task.room.get("mutating",false):continue
		task.due = now+500
		if task.goal!=null and task.bot.goal==task.goal and not task.bot.route.is_empty():continue
		handovers.erase(task)
		host.rooms.handitems.set_item(task.room,task.actor,int(task.item),now/1000.0);host.rooms.handitems.set_item(task.room,task.bot,0,now/1000.0)
		if Vector2(task.actor.at).distance_to(Vector2(task.bot.at))<2.0:host.enqueue(int(task.room.id),"BOT_REACHED_AVTR",task.bot)
