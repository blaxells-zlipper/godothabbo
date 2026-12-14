extends RefCounted
## Executors for the installed Whisper family, including inherited plugin
## implementations. Only the private runtime can supply leased physical jobs.
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["wf_act_show_message","wf_act_alert","wf_act_give_handitem","wf_act_give_effect","wf_act_freeze_habbo","wf_act_unfreeze_habbo"]
var host
func _init(runtime):host = runtime

func execute(job: Dictionary, frame: Dictionary) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var id := int(job.roomId);var state: Dictionary = host.states[id]
	var identity: Dictionary = state.units.get(int(job.actorId),{})
	if identity.is_empty():return {"executed":false}
	var actor: Dictionary = identity.actor;var room: Dictionary = state.room
	var habbo := int(identity.type) == 1
	var text := str(job.configuration.get("message",""));var kind := str(job.interaction)
	if kind in ["wf_act_show_message","wf_act_freeze_habbo","wf_act_unfreeze_habbo"] and not host.private_whisper.is_valid():return {"executed":false,"error":"wired_private_chat_authority_required"}
	if kind == "wf_act_give_effect":
		if not Furniture.java_integer(text) or int(text) < 0:return {"executed":false}
		# Room.giveEffect reports execution even when the room disallows effects.
		if room.get("allow_effects",true):
			actor.erase("effect_due")
			actor.erase("wired_visual_effect")
			actor.view = actor.get("view",{});actor.view.effect = int(actor.get("native_class_effect",int(text)))
			host.rooms.runtime.emit_room(id,"rooms.effect",{"userId":int(actor.id),"effect":int(actor.view.effect)})
		return {"executed":true}
	if kind == "wf_act_give_handitem":
		if habbo and Furniture.java_integer(text):host.rooms.handitems.set_item(room,actor,int(text),Time.get_ticks_msec()/1000.0)
		# The installed subclass returns false even after giving the hand item.
		return {"executed":false}
	if kind == "wf_act_freeze_habbo":
		if not habbo:return {"executed":false}
		if actor.get("can_walk",true):actor.can_walk = false;whisper(actor,id,text,1)
		return {"executed":true}
	if kind == "wf_act_unfreeze_habbo":
		if habbo and not actor.get("can_walk",true):actor.can_walk = true;whisper(actor,id,text,1)
		return {"executed":true}
	if not habbo:return {"executed":false}
	if kind == "wf_act_show_message" and text.is_empty():return {"executed":false}
	if not host.online_count.is_valid():return {"executed":false,"error":"wired_presence_authority_required"}
	if kind == "wf_act_alert":
		text = text.replace("%online%",str(int(host.online_count.call()))).replace("%username%",str(actor.name)).replace("%roomsloaded%",str(host.rooms.runtime.rooms.size()))
		host.rooms.runtime.emit_to(id,int(actor.peer),"commands.notice",{"message":text})
		return {"executed":true}
	if kind == "wf_act_show_message":
		text = text.replace("%user%",str(actor.name)).replace("%online_count%",str(int(host.online_count.call()))).replace("%room_count%",str(host.rooms.runtime.rooms.size()))
		whisper(actor,id,text,34)
		host.enqueue(id,"SAY_SOMETHING",actor,{"text":text})
		if actor.get("idle",false):host.rooms.runtime.set_idle(room,actor,false)
		return {"executed":true}
	return {"executed":false,"error":"wired_effect_authority_pending"}

func whisper(actor: Dictionary,room_id: int,text: String,bubble: int) -> void:
	if host.private_whisper.is_valid():host.private_whisper.call(int(actor.id),int(actor.peer),room_id,text,bubble)
