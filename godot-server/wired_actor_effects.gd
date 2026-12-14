extends RefCounted
## Original Teleport and the installed RotateUser, MakeFastWalk, WalkToFurni
## plugins. Pending tasks bind to the actual room and actor membership.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const Runtime = preload("res://room_runtime.gd")
const KINDS := ["wf_act_rotate_user","wf_act_make_fast_walk","wf_act_teleport_to","wf_act_walk_to_furni"]
const REVERSE_NEIGHBORS := [Vector2i(-1,-1),Vector2i(-1,0),Vector2i(-1,1),Vector2i(0,1),Vector2i(1,1),Vector2i(1,0),Vector2i(1,-1),Vector2i(0,-1)]
var host
var pending: Array = []
func _init(runtime):host = runtime
func unload(room_id: int):pending = pending.filter(func(task):return int(task.frame.roomId) != room_id)
func transient(frame: Dictionary) -> Dictionary:
	# A completed effect's runnable no longer depends on the triggering box or
	# clock, but must never target a replacement room/session with the same ID.
	return {"roomId":int(frame.roomId),"generation":int(frame.generation),"actorIndex":int(frame.actorIndex),"context":{}}
func schedule(frame: Dictionary,kind: String,due: int,target := Vector2i.ZERO):
	pending.append({"frame":transient(frame),"kind":kind,"due":due,"target":target})
func selection(job: Dictionary,room: Dictionary) -> Array:
	var items: Array = [];var ids: Array = []
	for id in job.configuration.get("itemIds",[]):
		var item: Dictionary = host.rooms.cached_item(room,int(id))
		if not item.is_empty():items.append(item);ids.append(int(id))
	var node: Dictionary = host.stacks.rooms[int(room.id)].nodes.get(int(job.itemId),{})
	if not node.is_empty():node.configuration.itemIds = ids
	return items
static func destination(room: Dictionary,target: Vector2i) -> Variant:
	var tile: Dictionary = room.geometry.tiles.get(target,{})
	if tile.is_empty():return null
	if int(tile.state) not in [Geometry.State.INVALID,Geometry.State.BLOCKED]:return target
	for offset in REVERSE_NEIGHBORS:
		var next: Vector2i = target+offset;var candidate: Dictionary = room.geometry.tiles.get(next,{})
		if not candidate.is_empty() and int(candidate.state) not in [Geometry.State.INVALID,Geometry.State.BLOCKED]:return next
	return null
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{})
	if identity.is_empty():return {"executed":false}
	var actor: Dictionary = identity.actor;var kind := str(job.interaction)
	if kind == "wf_act_rotate_user":
		var text := str(job.configuration.get("message",""))
		if int(identity.type) == 1 and Furniture.java_integer(text):
			var rotation := int(text)%8
			actor.direction = 0 if rotation < 0 else rotation;actor.head_direction = actor.direction
			host.rooms.runtime.emit_room(int(room.id),"rooms.moved",{"units":[Runtime.movement(actor,actor.at,bool(actor.moving))],"stepSeconds":Runtime.STEP_SECONDS})
		# The installed subclass returns false even after changing rotation.
		return {"executed":false}
	if kind == "wf_act_make_fast_walk":
		var text := str(job.configuration.get("message",""))
		if int(identity.type) != 1 or not Furniture.java_integer(text) or int(text) < 0 or int(text) > 3600:return {"executed":false}
		if pending.size() >= 4096:return {"executed":false,"error":"wired_event_capacity"}
		actor.wired_fast_walk = true;schedule(frame,"fast_walk_off",now+int(text)*1000)
		return {"executed":true}
	var selected := selection(job,room)
	if selected.is_empty():return {"executed":false}
	var item: Dictionary = selected[host.stacks.random.randi_range(0,selected.size()-1)]
	if actor.get("wired_teleporting",false):return {"executed":true}
	var target: Variant = destination(room,Vector2i(int(item.x),int(item.y)))
	# Original helper silently ignores an absent tile; the selected effect
	# still reports execution. No state or furniture is manufactured.
	if target == null:return {"executed":true}
	if room.actors.has(int(actor.id)):host.rooms.runtime.set_idle(room,actor,false)
	if kind == "wf_act_walk_to_furni":
		if target != actor.at:
			host.rooms.runtime.refresh_occupancy(room)
			var route: Variant = room.geometry.path(actor.at,target)
			actor.goal = target;actor.route = [] if route == null else route
			if not actor.route.is_empty():actor.ground_sit = false
		return {"executed":true}
	if pending.size()+3 > 4096:return {"executed":false,"error":"wired_event_capacity"}
	var delay := int(host.states[int(room.id)].get("teleportDelay",500))
	actor.wired_visual_effect = 4
	actor.erase("effect_due")
	host.rooms.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":4})
	schedule(frame,"restore_effect",now+delay+1000)
	if target != actor.at:
		schedule(frame,"teleport_lock",now+maxi(0,delay-500))
		schedule(frame,"teleport",now+delay,target)
	return {"executed":true}
func poll(now: int):
	for task in pending.duplicate():
		if now < int(task.due):continue
		var frame: Dictionary = task.frame
		if not host.valid(frame):pending.erase(task);continue
		var room: Dictionary = host.states[int(frame.roomId)].room
		if room.get("mutating",false):continue
		pending.erase(task)
		var actor: Dictionary = host.states[int(frame.roomId)].units[int(frame.actorIndex)].actor
		match str(task.kind):
			"fast_walk_off":actor.wired_fast_walk = false
			"teleport_lock":actor.wired_teleporting = true
			"restore_effect":
				actor.erase("wired_visual_effect")
				host.rooms.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":int(actor.get("native_class_effect",actor.get("view",{}).get("effect",0)))})
			"teleport","team_teleport":
				actor.wired_teleporting = false
				var tile: Dictionary = room.geometry.tiles.get(task.target,{})
				if tile.is_empty() or str(task.kind) != "team_teleport" and int(tile.state) in [Geometry.State.INVALID,Geometry.State.BLOCKED]:continue
				var previous: Vector2i = actor.at;var old: Dictionary = room.surfaces.get(previous,{})
				if not old.is_empty():host.rooms.runtime.furniture_crossing.emit(room,actor,int(old.id),false)
				actor.at = task.target;actor.z = float(task.get("height",tile.stack));actor.route.clear();actor.goal = task.target;actor.moving = false;actor.posture = "stand";actor.posture_height = 0.0;actor.ground_sit = false
				host.rooms.runtime.refresh_occupancy(room)
				# Native geometry keeps chair/bed base Z and posture height separate.
				host.rooms.runtime.step_actor(room,actor)
				var top: Dictionary = room.surfaces.get(task.target,{})
				if not top.is_empty():host.rooms.runtime.furniture_crossing.emit(room,actor,int(top.id),true)
				host.rooms.runtime.refresh_pressure(room,now/1000.0,true)
				host.rooms.runtime.emit_room(int(room.id),"rooms.moved",{"units":[Runtime.movement(actor,previous,false)],"stepSeconds":Runtime.STEP_SECONDS})
