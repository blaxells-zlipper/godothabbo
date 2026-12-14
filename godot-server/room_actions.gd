extends RefCounted
## Avatar actions, posture and ephemeral typing; identity comes from membership.
var authority
func _init(rooms): authority = rooms

static func integer(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value)) and float(value) >= -2147483648.0 and float(value) <= 2147483647.0

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	var runtime = authority.runtime
	var member: Dictionary = runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms[int(member.room)]; var actor: Dictionary = room.actors[uid]
	if room.get("mutating",false): return {"error":"furniture_busy"}
	if method == "rooms.typing":
		if not params.get("typing") is bool: return {"error":"invalid_typing_state"}
		if not integer(params.get("roomId")) or int(params.roomId) != int(room.id): return {"error":"room_session_required"}
		# Original start/stop handlers only forward an ephemeral notification.
		# Typing neither wakes the actor nor becomes part of later snapshots.
		runtime.emit_room(int(room.id),"rooms.typing",{"userId":uid,"typing":bool(params.typing)})
		return {"backend":"godot","typing":bool(params.typing)}
	if method == "rooms.posture": return posture(room,actor,params)
	if not integer(params.get("value")): return {"error":"invalid_avatar_action"}
	var value := int(params.value)
	if method == "rooms.dance":
		# The installed handler permits 5 before indexing a five-entry enum.
		# Return an explicit error instead of reproducing that array exception.
		if value < 0 or value > 4: return {"error":"invalid_avatar_dance"}
		if not actor.get("in_room",true): return {"backend":"godot","unchanged":true}
		actor.dance = value; runtime.set_idle(room,actor,false)
		runtime.emit_room(int(room.id),"rooms.dance",{"userId":uid,"dance":value})
		return {"backend":"godot","dance":value}
	if method != "rooms.action": return {"error":"unknown_method"}
	if value == 5:
		actor.dance = 0
		runtime.emit_room(int(room.id),"rooms.dance",{"userId":uid,"dance":0})
		runtime.set_idle(room,actor,true)
	else: runtime.set_idle(room,actor,false)
	var action := value if value >= 0 and value <= 7 else 0
	runtime.emit_room(int(room.id),"rooms.action",{"userId":uid,"action":action})
	return {"backend":"godot","action":action}

func posture(room: Dictionary, actor: Dictionary, params: Dictionary) -> Dictionary:
	var pose: Variant = params.get("posture")
	if not pose is String or pose not in ["sit","stand"]: return {"error":"invalid_avatar_posture"}
	if actor.get("mount_managed",false): return {"error":"mounted_posture_unavailable"}
	var runtime = authority.runtime
	var surface: Dictionary = room.surfaces.get(actor.at,{})
	if pose == "sit":
		# RoomUserSitEvent stops the path even if makeSit is a no-op.
		actor.route.clear(); actor.goal = actor.at; actor.moving = false
		runtime.set_idle(room,actor,false)
		if actor.posture == "lay": return {"error":"combined_posture_pending"}
		if actor.posture != "sit" and not str(surface.get("interaction","")) in ["water","water_item","wateritem"]:
			actor.dance = 0; runtime.emit_room(int(room.id),"rooms.dance",{"userId":int(actor.id),"dance":0})
			actor.ground_sit = true; actor.posture = "sit"; actor.posture_height = .5
			actor.direction = int(actor.direction)-posmod(int(actor.direction),2)
	else:
		# makeStand leaves a dual sit/lay item alone and does not cancel a path.
		# Its cmdSit flag survives removing SIT; only a real new path clears it.
		if surface.get("sit",false) and surface.get("lay",false): return {"backend":"godot","unchanged":true}
		if actor.posture == "sit": actor.posture = "stand"; actor.posture_height = 0.0
		actor.direction = int(actor.direction)-posmod(int(actor.direction),2)
	runtime.emit_room(int(room.id),"rooms.moved",{"units":[runtime.movement(actor,actor.at,bool(actor.moving))],"stepSeconds":runtime.STEP_SECONDS})
	return {"backend":"godot","posture":str(actor.posture)}
