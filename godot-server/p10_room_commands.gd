extends RefCounted
const Mysql=preload("res://mysql.gd")
const Numeric=preload("res://clothing_validation.gd")
const KINDS=["SetSpeedCommand","SetPollCommand","SummonCommand","SummonRankCommand","StalkCommand","UnloadRoomCommand","ReloadRoomCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
func _init(parent):owner_ref=weakref(parent)
func prepare(f: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	var role: Dictionary=await owner.inventories.role(f)
	if role.has("error"):return role
	if kind=="SetSpeedCommand":
		if not role.has_rights:return {"handled":false,"success":false,"unchanged":true}
		var number: Variant=Numeric.integer(args[1]) if args.size()>1 else null
		if number==null:return await owner.unchanged(f,"commands.error.cmd_setspeed.invalid_amount","Velocidad no válida.")
		var setting: Dictionary=await owner.database.query("SELECT `value` FROM emulator_settings WHERE `key`='hotel.rollers.speed.maximum'")
		if setting.has("error"):return {"error":"database_unavailable"}
		var maximum: int=0 if setting.rows.is_empty() else int(setting.rows[0].value)
		if int(number)<-1 or int(number)>maximum:return await owner.unchanged(f,"commands.error.cmd_setspeed.bounds","Velocidad fuera del límite configurado.")
		return {"op":"speed","value":int(number)}
	if kind=="SetPollCommand":
		var number: Variant=Numeric.integer(args[1]) if args.size()>1 else null
		if number==null or int(number)<0:return await owner.unchanged(f,"commands.error.cmd_set_poll.invalid_number","Número de encuesta no válido.")
		var poll: Dictionary=await owner.database.query("SELECT id FROM polls WHERE id=%d" % int(number))
		if poll.has("error"):return {"error":"database_unavailable"}
		if poll.rows.is_empty():return await owner.unchanged(f,"commands.error.cmd_set_poll.not_found","No se encontró esa encuesta.")
		return {"op":"poll","value":int(number)}
	if kind=="UnloadRoomCommand":
		var user: Dictionary=await owner.moderation.account(int(f.uid))
		if user.has("error"):return user
		if int(role.owner_id)!=int(f.uid) and int(user.rank)<=4:return {"handled":false,"success":false,"unchanged":true}
		return {"op":"unload"}
	if kind=="ReloadRoomCommand":return {"op":"reload"}
	if args.size()<2:return await owner.unchanged(f)
	var targets: Array=[]
	if kind=="SummonRankCommand":
		var minimum: Variant=Numeric.integer(args[1])
		if minimum==null:return await owner.unchanged(f,"commands.generic.cmd_summonrank.error","Rango no válido.")
		for uid in owner.social.sessions.keys():
			if int(uid)==int(f.uid) or int(owner.rooms.runtime.membership.get(int(uid),{}).get("room",0))==int(f.roomId):continue
			var user: Dictionary=await owner.moderation.account(int(uid))
			if user.has("error"):return user
			if int(user.rank)>=int(minimum) and owner.social.peer(int(uid))>0:targets.append({"uid":int(uid),"peer":owner.social.peer(int(uid)),"member":owner.rooms.runtime.membership.get(int(uid),{}).duplicate(true)})
	else:
		var user: Dictionary=await owner.commands.find_user(args[1])
		if user.has("error") or owner.social.peer(int(user.get("id",0)))<=0:return await owner.unchanged(f)
		var uid:=int(user.id);var member: Dictionary=owner.rooms.runtime.membership.get(uid,{})
		if uid==int(f.uid) or int(member.get("room",0))==int(f.roomId):return await owner.unchanged(f)
		if kind=="StalkCommand":
			if member.is_empty():return await owner.unchanged(f)
			owner.commands.event.emit([int(f.peer)],"commands.room_info",{"userId":uid,"roomId":int(member.room)})
			return {"handled":true,"success":true,"roomId":int(member.room)}
		targets.append({"uid":uid,"peer":owner.social.peer(uid),"member":member.duplicate(true)})
	return {"op":"summon","targets":targets}
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	var plan: Dictionary=await prepare(f,kind,args)
	if plan.has("error") or plan.has("unchanged") or plan.has("handled"):return plan
	if str(plan.op) in ["reload","unload"]:
		# Preserve the existing plugin/world unload veto and flush native live
		# companion state before invalidating its cached actors. persist owns
		# its own transaction, so it precedes this command's room reservation.
		if owner.rooms.lifecycle.before_unload.is_valid() and owner.rooms.lifecycle.before_unload.call(f.room):return {"error":"native_room_unload_prevented"}
		var saved: Dictionary=await owner.rooms.companions.simulation.persist(f.room,Time.get_ticks_msec()/1000.0)
		if saved.has("error"):return saved
		if not owner.current(f):return {"error":"room_session_required"}
	f.room.mutating=true
	var result: Dictionary=await transact(f,kind,args,key,plan)
	f.room.mutating=false;return result
func transact(f: Dictionary,kind: String,args: PackedStringArray,key: String,plan: Dictionary) -> Dictionary:
	var ids: Array=[]
	for target in plan.get("targets",[]):ids.append(int(target.uid))
	var begun: Dictionary=await owner.begin(f,kind,args,key,ids)
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var fresh: Dictionary=await prepare(f,kind,args)
	if fresh.has("error") or fresh.has("unchanged") or fresh.has("handled"):await owner.database.rollback();return fresh
	if fresh!=plan:return await owner.abort("native_command_state_changed")
	var sql: String=""
	if plan.op=="speed":sql="UPDATE rooms SET roller_speed=%d WHERE id=%d" % [int(plan.value),int(f.roomId)]
	elif plan.op=="poll":sql="UPDATE rooms SET poll_id=%d WHERE id=%d" % [int(plan.value),int(f.roomId)]
	if not sql.is_empty() and (await owner.database.query(sql)).has("error"):return await owner.abort()
	var result: Dictionary=await owner.commit(f,kind,args,key,{"operation":plan.op,"roomId":int(f.roomId),"value":plan.get("value"),"ephemeral":plan.op in ["summon","reload","unload"]})
	if result.has("error"):return result
	match str(plan.op):
		"speed":
			f.room.payload.rollerSpeed=int(plan.value)
			owner.rooms.runtime.emit_room(int(f.roomId),"rooms.settings",{"rollerSpeed":int(plan.value)})
		"poll":
			f.room.payload.pollId=int(plan.value)
			owner.rooms.runtime.emit_room(int(f.roomId),"rooms.settings",{"pollId":int(plan.value)})
		"summon":
			var forwarded: Array=[];var failures: Array=[]
			for target in plan.targets:
				if owner.social.peer(int(target.uid))!=int(target.peer) or owner.rooms.runtime.membership.get(int(target.uid),{})!=target.member:failures.append({"userId":int(target.uid),"error":"room_session_required"});continue
				var moved: Dictionary=await forward(int(target.uid),int(target.peer),int(f.roomId))
				if moved.has("error"):failures.append({"userId":int(target.uid),"error":str(moved.error)})
				else:forwarded.append(int(target.uid))
			result.forwarded=forwarded;result.failures=failures
			if not failures.is_empty():result.success=false
		"unload":owner.rooms.invalidate(int(f.roomId))
		"reload":
			var targets: Array=[]
			for actor in f.room.actors.values():targets.append({"uid":int(actor.id),"peer":int(actor.peer)})
			owner.rooms.invalidate(int(f.roomId));var failures: Array=[]
			for target in targets:
				if owner.social.peer(int(target.uid))!=int(target.peer):continue
				var moved: Dictionary=await forward(int(target.uid),int(target.peer),int(f.roomId))
				if moved.has("error"):failures.append({"userId":int(target.uid),"error":str(moved.error)})
			result.failures=failures
			if not failures.is_empty():result.success=false
	return result
func forward(uid: int,peer: int,rid: int) -> Dictionary:
	var opened: Dictionary=await owner.rooms.open(uid,peer,rid,"",null,true)
	if opened.has("error"):return opened
	if owner.social.peer(uid)!=peer:return {"error":"room_session_required"}
	owner.commands.event.emit([peer],"commands.room_open",{"room":opened})
	return opened
