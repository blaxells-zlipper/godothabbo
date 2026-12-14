extends RefCounted
## Original nearby public switches and deferred walk-to callbacks. Only the
## exclusive server request worker may commit the final ordinary room use.
const Geometry = preload("res://room_geometry.gd")
var authority
var pending := {}
var ready: Array = []
func _init(rooms):authority = rooms
static func adjacent(actor: Dictionary,item: Dictionary) -> bool:return maxi(absi(actor.at.x-int(item.x)),absi(actor.at.y-int(item.y))) <= 1
func current(entry: Dictionary) -> bool:
	return authority.runtime.membership.get(int(entry.uid),{}) == entry.member and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func same_item(entry: Dictionary) -> bool:
	var item: Dictionary = authority.cached_item(entry.room,int(entry.item.id))
	return not item.is_empty() and str(item.interaction_type) == "switch" and int(item.x) == int(entry.item.x) and int(item.y) == int(entry.item.y) and int(item.rot) == int(entry.item.rot)
func approach(uid: int,peer: int,item: Dictionary) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if room.is_empty() or not room.actors.has(uid):return {"error":"room_session_required"}
	var actor: Dictionary = room.actors[uid];var at := Vector2i(int(item.x),int(item.y));var closest: Variant = null;var distance := INF
	for direction in Geometry.DIRECTIONS:
		var candidate: Vector2i = at+direction;var tile: Dictionary = room.geometry.tiles.get(candidate,{})
		if tile.is_empty() or int(tile.state) != Geometry.State.OPEN:continue
		var next := Vector2(candidate).distance_to(Vector2(actor.at))
		if next < distance:distance = next;closest = candidate
	if closest == null:return {"error":"switch_unreachable"}
	var walked: Dictionary = authority.runtime.walk(uid,peer,{"x":closest.x,"y":closest.y})
	if not walked.get("accepted",false):return {"error":"switch_unreachable"}
	pending[uid] = {"uid":uid,"peer":peer,"member":member.duplicate(),"room":room,"actor":actor,"item":item.duplicate(true),"goal":closest}
	return {"backend":"godot","itemId":int(item.id),"pending":true}
func tick() -> void:
	for uid in pending.keys():
		var entry: Dictionary = pending[uid]
		if not current(entry) or not same_item(entry) or entry.actor.goal != entry.goal:pending.erase(uid);continue
		if entry.room.get("mutating",false) or entry.actor.moving or not entry.actor.route.is_empty():continue
		pending.erase(uid)
		if adjacent(entry.actor,entry.item):ready.append(entry)
func needs_work() -> bool:return not ready.is_empty()
func step() -> Dictionary:
	if ready.is_empty():return {}
	var entry: Dictionary = ready.pop_front()
	if not current(entry) or not same_item(entry) or not adjacent(entry.actor,entry.item) or entry.actor.goal != entry.goal:return {"retired":true}
	var result: Dictionary = await authority.use_item(int(entry.uid),int(entry.peer),{"itemId":int(entry.item.id)})
	if result.has("error") and current(entry):
		entry.room.revision += 1
		authority.runtime.event.emit([int(entry.peer)],"rooms.interaction_failed",{"roomId":int(entry.room.id),"revision":int(entry.room.revision),"itemId":int(entry.item.id),"error":str(result.error)})
	return result
func retire(room: Dictionary) -> void:
	for uid in pending.keys():
		if is_same(pending[uid].room,room):pending.erase(uid)
	ready = ready.filter(func(entry):return not is_same(entry.room,room))
