extends RefCounted
## Room-local Wired actions. Targets are selected from the saved box and
## the current frame, never from parameters sent by a player.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["wf_act_roller_speed","wf_act_forward_user","wf_act_open_habbo_pages","wf_act_send_bubble","wf_act_give_enable","wf_act_make_dance","wf_act_show_message_room","wf_act_roll_dice","wf_act_close_dice","wf_act_toggle_moodlight"]
const ROOM_ONLY := ["wf_act_roller_speed","wf_act_make_dance","wf_act_roll_dice","wf_act_close_dice"]
var host
func _init(runtime):host = runtime

func execute(job: Dictionary,frame: Dictionary) -> Dictionary:
	if not host.valid(frame):return {"executed":false}
	var id := int(job.roomId);var state: Dictionary = host.states[id];var room: Dictionary = state.room
	var identity: Dictionary = state.units.get(int(job.actorId),{});var actor: Dictionary = identity.get("actor",{})
	var kind := str(job.interaction);var message := str(job.configuration.get("message",""))
	if kind not in ROOM_ONLY and int(identity.get("type",0))!=1:return {"executed":false}
	match kind:
		"wf_act_roller_speed":
			if not Furniture.java_integer(message):return {"executed":false}
			return await roller_speed(room,int(message),frame)
		"wf_act_forward_user":
			if not Furniture.java_integer(message) or int(message)<=0:return {"executed":false}
			var opened: Dictionary = await host.rooms.open(int(actor.id),int(actor.peer),int(message),"",null,true)
			if opened.has("error"):return {"executed":false,"error":opened.error}
			host.rooms.runtime.emit_to(int(opened.roomId),int(actor.peer),"rooms.transfer",{"destination":opened})
		"wf_act_open_habbo_pages":
			host.rooms.runtime.emit_to(id,int(actor.peer),"wired.open_page",{"page":message})
		"wf_act_send_bubble":
			var config: Dictionary = await host.database.query("SELECT value FROM emulator_settings WHERE `key`='custom.wired.bubblealert.image'")
			if config.has("error") or not host.valid(frame):return {"executed":false}
			host.rooms.runtime.emit_to(id,int(actor.peer),"wired.bubble_alert",{"message":message,"image":str(config.rows[0].value) if not config.rows.is_empty() else ""})
		"wf_act_show_message_room":
			if message.is_empty() or not host.private_whisper.is_valid():return {"executed":false}
			var online: int = int(host.online_count.call()) if host.online_count.is_valid() else room.actors.size()
			var text := message.replace("%online_count%",str(online)).replace("%room_count%",str(host.rooms.runtime.rooms.size()))
			for target in room.actors.values():host.private_whisper.call(int(target.id),int(target.peer),id,text,34)
		"wf_act_make_dance":
			if not Furniture.java_integer(message) or int(message) not in [0,1,2,3,4] or not actor.is_empty() and int(identity.type)!=1:return {"executed":false}
			for target in room.actors.values() if actor.is_empty() else [actor]:
				target.dance = int(message)
				host.rooms.runtime.emit_room(id,"rooms.dance",{"userId":int(target.id),"dance":int(message)})
		"wf_act_give_enable":
			if not Furniture.java_integer(message):return {"executed":false}
			var effect := int(message)
			if effect>=0 and effect<=100000 and room.get("allow_effects",true):
				actor.erase("effect_due");actor.erase("wired_visual_effect")
				actor.view = actor.get("view",{});actor.view.effect = int(actor.get("native_class_effect",effect))
				host.rooms.runtime.emit_room(id,"rooms.effect",{"userId":int(actor.id),"effect":int(actor.view.effect)})
		"wf_act_roll_dice","wf_act_close_dice":
			if room.get("mutating",false):return {"executed":false,"error":"furniture_busy"}
			room.mutating = true
			var result: Dictionary = await run_dice(room,job.configuration.get("itemIds",[]),frame,"close" if kind=="wf_act_close_dice" else "roll")
			room.mutating = false
			return result
		"wf_act_toggle_moodlight":return await moodlight(room,frame)
	return {"executed":true}

func roller_speed(room: Dictionary,speed: int,frame: Dictionary) -> Dictionary:
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var id := int(room.id)
	var found: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % id)
	if found.has("error") or found.rows.is_empty() or int(found.rows[0].users)>0 or not host.valid(frame):
		await host.database.rollback();return {"executed":false,"error":"room_session_required"}
	var write: Dictionary = await host.database.query("UPDATE rooms SET roller_speed=%d WHERE id=%d" % [speed,id])
	if write.has("error") or not host.valid(frame):
		await host.database.rollback();return {"executed":false,"error":"database_unavailable"}
	if (await host.database.commit()).has("error"):
		host.rooms.invalidate(id);return {"executed":false,"error":"database_commit_uncertain"}
	if is_same(host.rooms.runtime.rooms.get(id),room):
		room.payload.rollerSpeed = speed;host.rooms.rollers.next_cycle.erase(id)
	return {"executed":true}

func run_dice(room: Dictionary,ids: Array,frame: Dictionary,action: String) -> Dictionary:
	for item_id in ids:
		if not host.valid(frame):return {"executed":false}
		var result: Dictionary = await host.rooms.dice.wired(int(room.id),int(item_id),action,func():return host.valid(frame))
		if result.has("error"):return {"executed":false,"error":result.error}
	return {"executed":true}

static func lamp(value: String) -> PackedStringArray:
	var parts := value.split(",",true)
	if parts.size()!=5 or parts[0] not in ["1","2"] or not Color.html_is_valid(parts[3]) or not parts[4].is_valid_int():return ["2","1","2","#FF00FF","255"]
	return parts

func moodlight(room: Dictionary,frame: Dictionary) -> Dictionary:
	var id := int(room.id)
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var data: Dictionary = await host.database.query("SELECT moodlight_data,users FROM rooms WHERE id=%d FOR UPDATE" % id)
	var items: Dictionary = await host.database.query("SELECT i.id,i.extra_data FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND b.type='i' AND b.interaction_type='dimmer' ORDER BY i.id FOR UPDATE OF i" % id)
	if data.has("error") or items.has("error") or data.rows.is_empty() or int(data.rows[0].users)>0 or not host.valid(frame):
		await host.database.rollback();return {"executed":false,"error":"room_session_required"}
	var selected: PackedStringArray = ["2","1","2","#FF00FF","255"]
	for raw in str(data.rows[0].moodlight_data).split(";",false):
		var option := lamp(raw)
		if option[0]=="2":selected = option;break
	var changed: Array = []
	for item in items.rows:
		var desired := selected.duplicate()
		if lamp(str(item.extra_data))[0]=="2":desired[0] = "1"
		var value := ",".join(desired)
		var saved: Dictionary = await host.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(value),int(item.id),id])
		if saved.has("error"):
			await host.database.rollback();return {"executed":false,"error":"database_unavailable"}
		changed.append({"id":int(item.id),"value":value})
	if not host.valid(frame):
		await host.database.rollback();return {"executed":false}
	if (await host.database.commit()).has("error"):
		host.rooms.invalidate(id);return {"executed":false,"error":"database_commit_uncertain"}
	for item in changed:
		var cached: Dictionary = host.rooms.cached_item(room,int(item.id))
		if not cached.is_empty():cached.extra_data = item.value
		host.rooms.runtime.emit_room(id,"rooms.moodlight",{"state":item.value,"itemId":int(item.id)})
	return {"executed":true}
