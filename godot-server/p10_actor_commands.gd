extends RefCounted
## Core actor commands stage their audit before changing live actor state.
const Geometry=preload("res://room_geometry.gd")
const Numeric=preload("res://clothing_validation.gd")
const ChatRules=preload("res://room_chat_rules.gd")
const Transform=preload("res://avatar_pet_transform.gd")
const KINDS=["ControlCommand","TeleportCommand","PullCommand","PushCommand","SuperPullCommand","LayCommand","InvisibleCommand","HabnamCommand","TransformCommand","SayCommand","ShoutCommand","SayAllCommand","ShoutAllCommand","BotsCommand","PetInfoCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
var transform
func _init(parent):
	owner_ref=weakref(parent);transform=Transform.new(parent.database,parent.rooms)
	parent.rooms.runtime.departing.connect(retire)
static func actor_named(room: Dictionary,name: String) -> Dictionary:
	for actor in room.actors.values():
		if str(actor.name).nocasecmp_to(name)==0:return actor
	return {}
static func walkable(room: Dictionary,at: Vector2i) -> bool:
	var tile: Dictionary=room.geometry.tiles.get(at,{})
	return not tile.is_empty() and int(tile.state) in [Geometry.State.OPEN,Geometry.State.SIT,Geometry.State.LAY]
func retire(room: Dictionary,actor: Dictionary):
	actor.erase("core_control")
	for candidate in room.actors.values():
		if int(candidate.get("core_control",{}).get("uid",0))==int(actor.id):candidate.erase("core_control")
func clear_control(actor: Dictionary):actor.erase("core_control")
func target_frame(actor: Dictionary) -> Dictionary:
	return {"actor":actor,"member":owner.rooms.runtime.membership.get(int(actor.id),{}).duplicate(true)}
func target_current(frame: Dictionary,room: Dictionary) -> bool:
	return not frame.member.is_empty() and owner.rooms.runtime.membership.get(int(frame.actor.id),{})==frame.member and is_same(room.actors.get(int(frame.actor.id)),frame.actor)
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if kind in ["BotsCommand","PetInfoCommand"]:return await information(f,kind,args)
	var room: Dictionary=f.room
	if room.get("mutating",false):return {"error":"furniture_busy"}
	var plan: Dictionary=await prepare(f,kind,args)
	if plan.has("error") or plan.has("unchanged") or plan.has("handled"):return plan
	room.mutating=true
	var result: Dictionary=await transact(f,kind,args,key,plan)
	room.mutating=false;return result
func prepare(f: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	var actor: Dictionary=f.actor;var room: Dictionary=f.room
	if kind in ["PullCommand","PushCommand","SuperPullCommand"]:
		if args.size()!=2:return await owner.unchanged(f)
		var target:=actor_named(room,args[1])
		if target.is_empty() or int(target.id)==int(f.uid):return await owner.unchanged(f,"commands.error.cmd_pull.not_found","No se encontró ese jugador.",{"user":args[1]})
		var delta: Vector2i=target.at-actor.at
		if kind=="PullCommand" and (absi(delta.x)>2 or absi(delta.y)>2):return await owner.unchanged(f,"commands.error.cmd_pull.cant_reach","Ese jugador está demasiado lejos.",{"user":args[1]})
		var front: Vector2i=actor.at+Geometry.DIRECTIONS[posmod(int(actor.direction),8)]
		if not walkable(room,front):return await owner.unchanged(f)
		if kind=="PushCommand" and target.at!=front:return await owner.unchanged(f,"commands.error.cmd_push.cant_reach","Ese jugador está demasiado lejos.",{"user":args[1]})
		var goal: Vector2i=front+Geometry.DIRECTIONS[posmod(int(actor.direction),8)] if kind=="PushCommand" else front
		if not walkable(room,goal) or goal==room.geometry.door:return await owner.unchanged(f)
		return {"op":"move","target":target_frame(target),"goal":goal}
	if kind=="ControlCommand":
		if args.size()!=2:return {"op":"control","target":{}}
		var target:=actor_named(room,args[1])
		if target.is_empty() or int(target.id)==int(f.uid):return await owner.unchanged(f,"commands.error.cmd_control.not_found","No se encontró ese jugador.",{"user":args[1]})
		return {"op":"control","target":target_frame(target)}
	if kind=="TeleportCommand":
		if actor.get("mount_managed",false):return await owner.unchanged(f)
		return {"op":"teleport","enabled":not bool(actor.get("core_teleport",false))}
	if kind=="LayCommand":
		if str(room.surfaces.get(actor.at,{}).get("interaction","")) in ["water","water_item"]:return await owner.unchanged(f)
		var direction:=int(actor.direction)-posmod(int(actor.direction),2)
		for step in range(3):
			if not walkable(room,actor.at+Geometry.DIRECTIONS[direction]*step):return {"handled":false,"success":false,"unchanged":true}
		return {"op":"lay","direction":direction}
	if kind=="InvisibleCommand":return {"op":"invisible","visible":bool(actor.get("core_invisible",false))}
	if kind=="HabnamCommand":
		if not room.get("allow_effects",true):return await owner.unchanged(f)
		var club: Dictionary=await owner.database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [int(f.uid),owner.moderation.now()])
		if club.has("error"):return {"error":"database_unavailable"}
		if club.rows.is_empty():return {"handled":false,"success":false,"unchanged":true}
		return {"op":"effect","effect":140}
	if kind=="TransformCommand":
		if args.size()==1:
			var listed: Dictionary=await transform.definitions()
			if listed.has("error"):return listed
			var lines: PackedStringArray=[]
			for row in listed.definitions:lines.append("%d: %s" % [int(row.pet_type),str(row.pet_name)])
			owner.commands.notice(int(f.peer),"\n".join(lines));return {"handled":true,"success":true,"definitions":listed.definitions}
		var race: Variant=Numeric.integer(args[2]) if args.size()>=3 else 0
		if race==null:return await owner.unchanged(f)
		var found: Dictionary=await transform.resolve(args[1],int(race),args[3] if args.size()>=4 else "FFFFFF")
		if found.has("error"):return found
		if found.get("missing",false):return await owner.unchanged(f)
		return {"op":"transform","appearance":found.appearance}
	if kind in ["SayCommand","ShoutCommand","SayAllCommand","ShoutAllCommand"]:
		var mass:=kind.contains("All")
		if args.size()<2:return await owner.unchanged(f,"commands.error.cmd_say.forgot_username","Indica un jugador y un mensaje.")
		var targets: Array=[]
		if mass:
			for target in room.actors.values():targets.append(target_frame(target))
		else:
			var user: Dictionary=await owner.commands.find_user(args[1])
			if user.has("error"):return await owner.unchanged(f)
			var membership: Dictionary=owner.rooms.runtime.membership.get(int(user.id),{})
			var target_room: Dictionary=owner.rooms.runtime.rooms.get(int(membership.get("room",0)),{})
			if target_room.is_empty() or not target_room.actors.has(int(user.id)):return await owner.unchanged(f)
			targets.append(target_frame(target_room.actors[int(user.id)]))
		var message: String=" ".join(args.slice(1 if mass else 2))
		if args.size()>(1 if mass else 2):message+=" "
		if owner.chat==null:return {"error":"core_chat_authority_required"}
		return {"op":"speech","targets":targets,"mass":mass,"message":message,"kind":"shout" if kind.begins_with("Shout") else "talk"}
	return {"error":"unknown_core_actor_command"}
func transact(f: Dictionary,kind: String,args: PackedStringArray,key: String,plan: Dictionary) -> Dictionary:
	var ids: Array=[];var frames: Array=[]
	if plan.has("target") and not plan.target.is_empty():frames.append(plan.target)
	frames.append_array(plan.get("targets",[]))
	for frame in frames:
		if not ids.has(int(frame.actor.id)):ids.append(int(frame.actor.id))
	var begun: Dictionary=await owner.begin(f,kind,args,key,ids)
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	for frame in frames:
		var room: Dictionary=owner.rooms.runtime.rooms.get(int(frame.member.get("room",0)),{})
		if room.is_empty() or not target_current(frame,room):return await owner.abort("room_session_required")
	var result: Dictionary=await owner.commit(f,kind,args,key,{"operation":str(plan.op),"ephemeral":true})
	if result.has("error"):return result
	var actor: Dictionary=f.actor;var room: Dictionary=f.room
	match str(plan.op):
		"control":
			clear_control(actor)
			if not plan.target.is_empty():actor.core_control={"uid":int(plan.target.actor.id),"peer":int(plan.target.member.peer),"generation":int(plan.target.member.generation)}
		"teleport":actor.core_teleport=bool(plan.enabled)
		"lay":
			actor.direction=int(plan.direction);actor.route.clear();actor.goal=actor.at;actor.moving=false;actor.ground_sit=true;actor.posture="lay";actor.posture_height=0.5
			owner.rooms.runtime.emit_room(int(room.id),"rooms.moved",{"units":[owner.rooms.runtime.movement(actor,actor.at,false)],"stepSeconds":owner.rooms.runtime.STEP_SECONDS})
		"move":
			var target: Dictionary=plan.target.actor
			owner.rooms.runtime.walk(int(target.id),int(target.peer),{"x":plan.goal.x,"y":plan.goal.y})
		"invisible":
			actor.core_invisible=not bool(plan.visible)
			if plan.visible:
				teleport(room,actor,room.geometry.door)
				if owner.rooms.wired!=null and owner.rooms.wired.enabled:owner.rooms.wired.runtime_host.enqueue(int(room.id),"ENTER_ROOM",actor)
			owner.rooms.runtime.emit_room(int(room.id),"rooms.actor_visibility",{"userId":int(actor.id),"visible":bool(plan.visible),"unit":owner.rooms.runtime.actor_view(actor)})
		"effect":
			owner.rooms.walk_effects.give(room,actor,int(plan.effect));actor.effect_due=owner.rooms.effects.now()+30
		"transform":transform.apply(room,actor,plan.appearance)
		"speech":
			# Forced Habbo.talk owns its own room/SQL scope. The outer command
			# audit has committed; release this reservation before entering it.
			if plan.mass:room.mutating=false
			var delivered:=0;var failed: Array=[]
			for frame in plan.targets:
				var live_room: Dictionary=owner.rooms.runtime.rooms.get(int(frame.member.room),{})
				if live_room.is_empty() or not target_current(frame,live_room):failed.append({"userId":int(frame.actor.id),"error":"room_session_required"});continue
				var target: Dictionary=frame.actor;var target_room: Dictionary=owner.rooms.runtime.rooms[int(frame.member.room)]
				if plan.mass:
					# Habbo.talk is not another command-parser invocation.
					owner.rooms.runtime.set_idle(target_room,target,false)
					var sent: Dictionary=await owner.chat.execute(int(target.id),int(target.peer),{"message":str(plan.message),"kind":str(plan.kind)},true)
					if sent.has("error"):failed.append({"userId":int(target.id),"error":str(sent.error)})
					elif sent.get("delivered",false):delivered+=1
				else:
					var chat=owner.chat
					if chat==null:return {"error":"core_chat_authority_required","committed":true}
					chat.sequence+=1
					owner.rooms.runtime.emit_room(int(target_room.id),"chat.message",{"roomId":int(target_room.id),"messageId":int(chat.sequence),"userId":int(target.id),"name":str(target.name),"message":str(plan.message),"kind":str(plan.kind),"emotion":ChatRules.emotion(str(plan.message)),"bubble":0})
					delivered+=1
			result.delivered=delivered;result.failures=failed
			if not failed.is_empty():result.success=false
	return result
func teleport(room: Dictionary,actor: Dictionary,at: Vector2i) -> Dictionary:
	var tile: Dictionary=room.geometry.tiles.get(at,{})
	if tile.is_empty() or int(tile.state)==Geometry.State.INVALID:return {"error":"invalid_tile"}
	var prior: Vector2i=actor.at;var old: Dictionary=room.surfaces.get(prior,{})
	if not old.is_empty():owner.rooms.runtime.furniture_crossing.emit(room,actor,int(old.id),false)
	actor.at=at;actor.z=float(tile.stack);actor.goal=at;actor.route.clear();actor.moving=false;actor.posture="stand";actor.posture_height=0.0;actor.ground_sit=false
	owner.rooms.runtime.refresh_occupancy(room);owner.rooms.runtime.step_actor(room,actor)
	var surface: Dictionary=room.surfaces.get(at,{})
	if not surface.is_empty():owner.rooms.runtime.furniture_crossing.emit(room,actor,int(surface.id),true)
	owner.rooms.runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true)
	owner.rooms.runtime.emit_room(int(room.id),"rooms.moved",{"units":[owner.rooms.runtime.movement(actor,prior,false)],"stepSeconds":owner.rooms.runtime.STEP_SECONDS})
	return {"accepted":true,"handled":true}
func walk_override(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var member: Dictionary=owner.rooms.runtime.membership.get(uid,{})
	var f: Dictionary=owner.frame(uid,peer,int(member.get("room",0)))
	if f.has("error"):return f
	if f.room.get("mutating",false):return {"error":"furniture_busy","handled":true}
	var actor: Dictionary=f.actor;var selected:=false
	var control: Dictionary=actor.get("core_control",{})
	if not control.is_empty():
		var target_member: Dictionary=owner.rooms.runtime.membership.get(int(control.uid),{})
		if int(target_member.get("peer",0))!=int(control.peer) or int(target_member.get("generation",0))!=int(control.generation) or int(target_member.get("room",0))!=int(f.roomId):actor.erase("core_control")
		else:actor=f.room.actors[int(control.uid)];selected=true
	if not selected and not actor.get("core_teleport",false):return {"handled":false}
	if not preload("res://room_runtime.gd").coordinate(params.get("x")) or not preload("res://room_runtime.gd").coordinate(params.get("y")):return {"error":"invalid_tile","handled":true}
	if not actor.get("can_walk",true):return {"error":"room_movement_frozen","handled":true}
	if actor.get("core_teleport",false):return teleport(f.room,actor,Vector2i(int(params.x),int(params.y)))
	var result: Dictionary=owner.rooms.runtime.walk(int(actor.id),int(actor.peer),params);result.handled=true;return result
func information(f: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	if kind=="BotsCommand":
		var definition: Dictionary=owner.definition(kind);var rights: Dictionary=await owner.commands.permission(int(f.uid),int(f.roomId),definition)
		if not rights.get("rights",false):return {"handled":false,"success":false,"unchanged":true}
		var listed: PackedStringArray=[]
		for actor in f.room.inhabitants.values():
			if int(actor.get("unit_type",0)) in [3,4]:listed.append("%s: %d" % [str(actor.name),int(actor.get("view",{}).get("entityId",absi(int(actor.id))))])
		owner.commands.notice(int(f.peer),"Total: %d\n%s" % [listed.size(),"\n".join(listed)]);return {"handled":true,"success":true,"count":listed.size()}
	if args.size()<2:return await owner.unchanged(f,"commands.error.cmd_pet_info.pet_not_found","Indica el nombre de una mascota.")
	var shown:=0
	for actor in f.room.inhabitants.values():
		if int(actor.get("unit_type",0))!=2 or str(actor.name).nocasecmp_to(args[1])!=0:continue
		var info: Dictionary=await owner.rooms.companions.inspect(int(f.uid),int(f.peer),"rooms.pets.info",{"petId":int(actor.view.entityId)})
		if info.has("error"):return info
		var details: Dictionary=await pet_information(info,actor)
		if details.has("error"):return details
		if not owner.current(f) or not is_same(f.room.inhabitants.get(int(actor.id)),actor):return {"error":"room_session_required"}
		owner.commands.notice(int(f.peer),str(details.text));shown+=1
	return {"handled":true,"success":shown>0,"unchanged":shown==0,"count":shown}
func pet_information(info: Dictionary,actor: Dictionary) -> Dictionary:
	var original: Dictionary=await owner.database.query("SELECT thirst,hunger FROM users_pets WHERE id=%d" % int(info.id))
	if original.has("error"):return {"error":"database_unavailable"}
	if original.rows.size()!=1:return {"error":"pet_not_found"}
	var stats: Dictionary=original.rows[0].duplicate()
	var state: Dictionary=actor.get("pet_state",{})
	for field in ["thirst","hunger"]:
		if state.has(field):stats[field]=int(state[field])
	var task: String=str(state.get("task",""))
	if task.is_empty():task=await owner.text("generic.nothing","Nada")
	var lines: PackedStringArray=[]
	lines.append(await owner.text("commands.generic.cmd_pet_info.title","Mascota")+": "+str(info.name))
	var entries: Array=[
		["generic.pet.id","ID",str(info.id)],
		["generic.pet.name","Nombre",str(info.name)],
		["generic.pet.age","Edad",str(info.age)+" "+await owner.text("generic.pet.days.alive","días")],
		["generic.pet.level","Nivel",str(info.level)],
		["commands.generic.cmd_pet_info.stats","Estadísticas",""],
		["generic.pet.scratches","Respeto",str(info.respect)],
		["generic.pet.energy","Energía","%d/%d" % [int(info.energy),int(info.max_energy)]],
		["generic.pet.happiness","Felicidad",str(info.happiness)],
		["generic.pet.level.thirst","Sed",str(stats.thirst)],
		["generic.pet.level.hunger","Hambre",str(stats.hunger)],
		["generic.pet.current_action","Acción",task],
		["generic.can.walk","Puede caminar",await owner.text("generic.yes","Sí") if actor.get("can_walk",true) else await owner.text("generic.no","No")]]
	for entry in entries:lines.append(await owner.text(str(entry[0]),str(entry[1]))+(": "+str(entry[2]) if not str(entry[2]).is_empty() else ""))
	return {"text":"\n".join(lines),"stats":stats,"task":task}
