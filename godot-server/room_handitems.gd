extends RefCounted
## Original hand-item drop/give callbacks on the authoritative room clock.
const Geometry = preload("res://room_geometry.gd")
var authority
var transfers: Array = []
func _init(rooms): authority = rooms

static func adjacent(room: Dictionary, actor: Dictionary, target: Vector2i) -> Variant:
	var result: Variant = null; var nearest := INF
	# RoomUnit.getClosestAdjacentTile's stable ordering decides equal distances.
	for direction in [4,0,2,6,1,7,3,5]:
		var at: Vector2i = target+Geometry.DIRECTIONS[direction]
		var tile: Dictionary = room.geometry.tiles.get(at,{})
		if tile.is_empty() or int(tile.state) != Geometry.State.OPEN: continue
		if actor.at != at and room.actors.values().any(func(other):return other.at == at): continue
		var distance := Vector2(actor.at).distance_to(Vector2(at))
		if distance < nearest: result = at; nearest = distance
	return result

func valid(entry: Dictionary) -> bool:
	var member: Dictionary = authority.runtime.membership.get(entry.uid,{})
	return int(member.get("peer",-1)) == int(entry.peer) and int(member.get("room",0)) == int(entry.room.id) and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(entry.uid),entry.actor) and is_same(entry.room.actors.get(entry.target.id),entry.target)

func set_item(room: Dictionary, actor: Dictionary, item: int, now: float) -> void:
	actor.hand_item = item; actor.hand_given = now
	authority.runtime.emit_room(int(room.id),"rooms.handitem",{"userId":int(actor.id),"handItem":item})

static func look_at(actor: Dictionary, at: Vector2i) -> void:
	if not actor.get("can_rotate",true) or actor.posture == "lay": return
	var facing := Geometry.facing(actor.at,at)
	if actor.posture != "sit": actor.direction = facing
	if absi(facing-int(actor.direction)) <= 1: actor.head_direction = facing

func execute(uid: int, peer: int, method: String, params: Dictionary, now: float) -> Dictionary:
	var runtime = authority.runtime
	var member: Dictionary = runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms[int(member.room)]; var actor: Dictionary = room.actors[uid]
	if room.get("mutating",false): return {"error":"furniture_busy"}
	if method == "rooms.handitem.drop":
		runtime.set_idle(room,actor,false); set_item(room,actor,0,now)
		return {"backend":"godot","handItem":0}
	if method != "rooms.handitem.give": return {"error":"unknown_method"}
	if not authority.valid_id(params.get("targetId")): return {"error":"invalid_hand_item_target"}
	var target: Dictionary = room.actors.get(int(params.targetId),{})
	if target.is_empty(): return {"error":"hand_item_target_not_in_room"}
	var goal: Variant = adjacent(room,actor,target.at)
	var entry := {"uid":uid,"peer":peer,"room":room,"actor":actor,"target":target,"goal":goal,"due":now+.5}
	if goal == null:
		# The original handler passes the same callback for failure and success.
		# With no adjacent tile, it attempts the same-room transfer immediately.
		return transfer(entry,now)
	var parameters := {"x":goal.x,"y":goal.y}
	var walked: Dictionary = runtime.walk(uid,peer,parameters)
	if walked.has("error"): return walked
	transfers.append(entry)
	if not walked.get("queued",false) and actor.route.is_empty(): transfer(entry,now)
	return {"backend":"godot","pending":true,"targetId":int(target.id)}

func transfer(entry: Dictionary, now: float) -> Dictionary:
	if not valid(entry): return {"error":"room_session_required"}
	var held := int(entry.actor.get("hand_item",0))
	if held <= 0: return {"backend":"godot","unchanged":true}
	set_item(entry.room,entry.actor,0,now)
	look_at(entry.target,entry.actor.at)
	authority.runtime.emit_room(int(entry.room.id),"rooms.moved",{"units":[authority.runtime.movement(entry.target,entry.target.at,bool(entry.target.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
	authority.runtime.emit_to(int(entry.room.id),int(entry.target.peer),"rooms.handitem_received",{"fromId":int(entry.uid),"handItem":held})
	set_item(entry.room,entry.target,held,now)
	return {"backend":"godot","handItem":0,"targetId":int(entry.target.id)}

func tick(now: float) -> void:
	for index in range(transfers.size()-1,-1,-1):
		var entry: Dictionary = transfers[index]
		if not valid(entry): transfers.remove_at(index); continue
		if entry.room.get("mutating",false) or now < float(entry.due): continue
		if entry.actor.goal != entry.goal: transfers.remove_at(index); continue
		entry.due = now+.5
		if Vector2(entry.actor.at).distance_to(Vector2(entry.goal)) <= 1:
			transfers.remove_at(index); transfer(entry,now)
