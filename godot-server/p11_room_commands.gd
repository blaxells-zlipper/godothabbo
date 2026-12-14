extends RefCounted
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const ActorCommands = preload("res://p10_actor_commands.gd")
const Numeric = preload("res://clothing_validation.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
func _init(parent):registry_ref = weakref(parent)

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var command := str(definition["class"])
	if command in ["CarpetCommand","PyramidCommand"]:return await toggle(f,definition,request)
	if command in ["HugCommand","SlimeCommand"]:return await perform_social(f,definition,args,request)
	return await warp(f,definition,args,request)

func toggle(f: Dictionary,definition: Dictionary,key: String) -> Dictionary:
	var owner = registry.commands
	var prefix := str(definition.native_plugin).to_lower()
	var settings: Dictionary = await owner.database.query("SELECT value FROM emulator_settings WHERE `key`=%s LIMIT 2" % Mysql.sql_text(prefix+".swf"))
	if settings.has("error"):return {"error":"database_unavailable"}
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	if settings.rows.size()!=1 or str(settings.rows[0].value).is_empty():return {"error":"plugin_furniture_configuration_invalid"}
	var item_name := str(settings.rows[0].value)
	var mutation = owner.rooms.special_items.mutation
	var result: Dictionary = await mutation.apply(int(f.roomId),int(f.uid),int(f.peer),owner.p10.nonce(key),"plugin."+prefix+".toggle",{},
		func(_room,items):return toggle_plan(items,item_name),
		func():return await authorize(f,definition))
	if result.has("error"):return result
	var suffix := ".success" if int(result.matched)>0 else ".none"
	var message: String = await owner.p10.text(prefix+suffix,"Actualizaste los muebles de la sala." if int(result.matched)>0 else "Este tipo de mueble no está colocado en esta sala.")
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),message)
	return result

func authorize(f: Dictionary,definition: Dictionary) -> Dictionary:
	var owner = registry.commands
	var allowed: Dictionary = await owner.permission(int(f.uid),int(f.roomId),definition)
	if not allowed.get("allowed",false):return {"error":str(allowed.get("error","command_permission_denied"))}
	if not await owner.moderation.audit(int(f.uid),int(f.uid),int(f.roomId),"plugin."+str(definition["class"]),""):return {"error":"database_unavailable"}
	return {}

static func toggle_plan(items: Array,item_name: String) -> Dictionary:
	var changes: Array = []
	var matched := 0
	for item in items:
		if str(item.type)!="s" or str(item.item_name)!=item_name:continue
		matched += 1
		if int(item.interaction_modes_count)<=0:continue
		var state: Variant = Numeric.integer(str(item.extra_data))
		var changed: Dictionary = item.duplicate(true)
		changed.extra_data = str((int(state if state!=null else 0)+1)%2)
		changes.append(changed)
	return {"changes":changes,"result":{"backend":"godot","success":true,"matched":matched,"count":changes.size()}}

func warp(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size()!=2:return await owner.p10.unchanged(f)
	var door := str(definition["class"])=="WarpDoorCommand"
	var actors = owner.p10.actors
	var target := ActorCommands.actor_named(f.room,args[1])
	if target.is_empty():return await owner.p10.unchanged(f,"warp.cmd_warpdoor.error" if door else "tptome.error.not_found","No se encontró a %user% en esta sala.",{"user":args[1],"username":args[1]})
	if not door and int(target.id)==int(f.uid):return await owner.p10.unchanged(f,"tptome.error.tp_self","Elige a otro jugador.")
	if target.get("mount_managed",false) or f.room.get("mutating",false):return await owner.p10.unchanged(f)
	var at := warp_destination(f,door)
	if not ActorCommands.walkable(f.room,at):return await owner.p10.unchanged(f)
	var target_frame: Dictionary = actors.target_frame(target)
	key = owner.p10.nonce(key)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[int(target.id)])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	if not actors.target_current(target_frame,f.room) or target.get("mount_managed",false):return await owner.p10.abort("room_session_required")
	at = warp_destination(f,door)
	if not ActorCommands.walkable(f.room,at):return await owner.p10.abort("invalid_tile")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,int(target.id),{"userId":int(target.id),"ephemeral":true})
	if result.has("error"):return result
	if not owner.p10.current(f) or not actors.target_current(target_frame,f.room) or target.get("mount_managed",false) or not ActorCommands.walkable(f.room,at):
		return {"error":"room_session_required","committed":true}
	owner.rooms.walk_effects.give(f.room,target,0)
	var moved: Dictionary = actors.teleport(f.room,target,at)
	if moved.has("error"):return moved
	var gender := "her" if str(f.actor.get("gender","M"))=="F" else "him"
	var label: String = await owner.p10.text("gender."+gender,"ella" if gender=="her" else "él")
	var text: String = await owner.p10.text("warp.cmd_warpdoor.success" if door else "commands.success.cmd_tptome.tptome","Moviste a %user%.",{"user":str(target.name),"username":str(target.name),"gender_name":label})
	if owner.p10.current(f) and owner.p10.chat!=null:
		var chat = owner.p10.chat
		chat.sequence += 1
		chat.deliver(f.room.actors.keys(),int(f.roomId),{"roomId":int(f.roomId),"messageId":chat.sequence,"userId":int(f.uid),"name":str(f.actor.name),"message":text,"kind":"talk","emotion":0,"bubble":0})
	return result

static func warp_destination(f: Dictionary,door: bool) -> Vector2i:
	return f.room.geometry.door if door else f.actor.at+Geometry.DIRECTIONS[posmod(int(f.actor.direction),8)]

func perform_social(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size() < 2:return await owner.p10.unchanged(f)
	var target := ActorCommands.actor_named(f.room,args[1])
	if target.is_empty() or int(target.id) == int(f.uid):return await owner.p10.unchanged(f)
	var target_frame: Dictionary = owner.p10.actors.target_frame(target)
	var hug := str(definition["class"]) == "HugCommand"
	var effects: Array[int] = []
	if hug:
		var values: Dictionary = await owner.database.query("SELECT value FROM emulator_settings WHERE `key`='fun.cmd_hug.enable' LIMIT 2")
		if values.has("error"):return {"error":"database_unavailable"}
		if values.rows.size() == 1:
			for value in str(values.rows[0].value).split(";",false):
				if value.is_valid_int() and int(value) > 0:effects.append(int(value))
		if effects.is_empty():return {"error":"plugin_effect_configuration_invalid"}
	var labels := {"hugger":str(f.actor.name),"huggedperson":str(target.name),"username":str(target.name)}
	var texts := {}
	if hug:
		texts.actor = await owner.p10.text("fun.hugmessages.hugger","%hugger% abraza a %huggedperson%.",labels)
		texts.target = await owner.p10.text("fun.hugmessages.huggedperson","%huggedperson% recibe el abrazo de %hugger%.",labels)
	else:
		texts.actor = await owner.p10.text("fun.cmd_slime.throws","Lanza slime a %username%.",labels)
		texts.missed = await owner.p10.text("fun.cmd_slime.missed","El slime no alcanzó a %username%.",labels)
		texts.target = await owner.p10.text("fun.cmd_slime.slimed","¡%username% me cubrió de slime!",{"username":str(f.actor.name)})
	if not current_pair(f,target_frame):return {"error":"room_session_required"}
	if hug and Vector2(f.actor.at).distance_to(Vector2(target.at)) > 1.5:
		return await owner.p10.unchanged(f,"fun.hugmessages.tofar","%huggedperson% está demasiado lejos.",labels)
	key = owner.p10.nonce(key)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[int(target.id)])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	if not current_pair(f,target_frame) or (hug and Vector2(f.actor.at).distance_to(Vector2(target.at)) > 1.5):return await owner.p10.abort("room_session_required")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,int(target.id),{"userId":int(target.id),"ephemeral":true})
	if result.has("error") or not current_pair(f,target_frame):return result
	if hug:
		f.actor.direction = Geometry.facing(f.actor.at,target.at)
		target.direction = Geometry.facing(target.at,f.actor.at)
		var runtime = owner.rooms.runtime
		runtime.emit_room(int(f.roomId),"rooms.moved",{"units":[runtime.movement(f.actor,f.actor.at,bool(f.actor.moving)),runtime.movement(target,target.at,bool(target.moving))],"stepSeconds":runtime.STEP_SECONDS})
		give_timed_effect(f.room,f.actor,int(effects.pick_random()))
		give_timed_effect(f.room,target,int(effects.pick_random()))
		speak(f.room,f.actor,texts.actor,"talk",16)
		speak(f.room,target,texts.target,"talk",16)
	else:
		speak(f.room,f.actor,texts.actor,"talk",0)
		land_slime(f,target_frame,texts)
	return result

func current_pair(f: Dictionary,target: Dictionary) -> bool:
	var owner = registry.commands
	return owner.p10.current(f) and owner.p10.actors.target_current(target,f.room)

func land_slime(f: Dictionary,target_frame: Dictionary,texts: Dictionary) -> void:
	var target: Dictionary = target_frame.actor
	var delay := int(Vector2(f.actor.at).distance_to(Vector2(target.at)))*0.1
	await (Engine.get_main_loop() as SceneTree).create_timer(delay).timeout
	if not current_pair(f,target_frame) or f.actor.get("mount_managed",false):return
	if randi_range(0,99) < 20:
		speak(f.room,f.actor,texts.missed,"talk",0)
		return
	give_timed_effect(f.room,target,169)
	speak(f.room,target,texts.target,"shout",0)

func give_timed_effect(room: Dictionary,actor: Dictionary,effect: int) -> void:
	var rooms = registry.commands.rooms
	if not room.get("allow_effects",true):return
	rooms.walk_effects.give(room,actor,effect)
	actor.effect_due = int(rooms.effects.now())+10

func speak(room: Dictionary,actor: Dictionary,line: String,kind: String,bubble: int) -> void:
	var chat = registry.commands.p10.chat
	if chat == null or line.is_empty() or actor.get("core_invisible",false):return
	chat.sequence += 1
	chat.deliver(room.actors.keys(),int(room.id),{"roomId":int(room.id),"messageId":chat.sequence,"userId":int(actor.id),"name":str(actor.name),"message":line,"kind":kind,"emotion":0,"bubble":bubble})
