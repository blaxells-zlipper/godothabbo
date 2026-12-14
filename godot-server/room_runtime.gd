extends RefCounted
## In-memory authoritative player clock. SQL and client rendering never advance it.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const ActivityRules = preload("res://room_activity_rules.gd")
signal event(recipients: Array, topic: String, payload: Dictionary)
signal cycle(room: int, odd: bool)
signal installed(room: Dictionary)
signal joining(room: Dictionary,actor: Dictionary)
signal empty_cycle(room: Dictionary)
signal departing(room: Dictionary, actor: Dictionary)
signal pet_cycle(room: Dictionary, actor: Dictionary, now: float)
signal bot_cycle(room: Dictionary, actor: Dictionary, now: float)
signal pet_entering(room: Dictionary, actor: Dictionary, previous: Vector2i, destination: Vector2i)
signal pet_leaving(room: Dictionary, actor: Dictionary, item: Dictionary)
signal idle_changed(room: int, uid: int, value: bool)
signal furniture_crossing(room: Dictionary, actor: Dictionary, item_id: int, entering: bool)
signal stepped(room: Dictionary, actor: Dictionary, previous: Vector2i)
var rooms: Dictionary = {}
var membership: Dictionary = {}
var player_step_deadlines: Dictionary = {}
var next_membership := 0
var interactions
var surface_entry: Callable
var path_overrides: Callable
var level_activity: Callable
const STEP_SECONDS := .5

func install(id: int, geometry, payload: Dictionary, surfaces: Dictionary = {}) -> void:
	rooms[id] = {"id":id,"geometry":geometry,"payload":payload,"surfaces":surfaces,"actors":{},"inhabitants":{},"occupied":{},"revision":0,"next_tick":0.0,"cycle_odd":false,"pressure_due":{},"pressure_observed":{},"pressure_items":[]}
	index_pressure(rooms[id])
	installed.emit(rooms[id])

func index_pressure(room: Dictionary) -> void:
	room.pet_item_instances = {}
	room.pet_items_by_kind = {}
	for kind in ["nest","pet_food","pet_drink","pet_toy"]: room.pet_items_by_kind[kind] = []
	for item in room.payload.get("furniture",[]):
		var kind := str(item.get("interaction_type",""))
		if room.pet_items_by_kind.has(kind): room.pet_items_by_kind[kind].append(item); room.pet_item_instances[int(item.id)] = item
	room.tent_items = room.payload.get("furniture",[]).filter(func(item):return str(item.get("interaction_type","")) == "tent")
	room.pressure_items = room.payload.get("furniture",[]).filter(func(item):return Furniture.pressure(item))
	var known := {}
	for item in room.pressure_items: known[int(item.id)] = true
	for id in room.pressure_due.keys():
		if not known.has(id): room.pressure_due.erase(id)
	for id in room.pressure_observed.keys():
		if not known.has(id): room.pressure_observed.erase(id)

func emit_room(id: int, topic: String, data: Dictionary) -> void:
	var room: Dictionary = rooms[id]; room.revision += 1
	if topic == "rooms.item" and data.get("item") is Dictionary and not public_furniture(room,data.item):
		data = {"itemId":int(data.itemId),"ownerId":int(data.get("ownerId",0)),"removed":true,"hidden":true}
	data["roomId"] = id; data["revision"] = room.revision
	if topic=="rooms.actor_appearance" and data.get("unit",{}).get("invisible",false):
		var source: Dictionary = room.actors.get(int(data.get("userId",0)),{})
		if not source.is_empty():event.emit([int(source.peer)],topic,data)
		return
	if topic=="rooms.moved" and data.get("units",[]).any(func(unit):return unit.get("invisible",false)):
		for actor in room.actors.values():
			var projected := data.duplicate()
			projected.units = data.units.filter(func(unit):return not unit.get("invisible",false) or int(unit.id)==int(actor.id))
			if not projected.units.is_empty():event.emit([int(actor.peer)],topic,projected)
		return
	var recipients: Array = []
	for actor in room.actors.values(): recipients.append(int(actor.peer))
	event.emit(recipients,topic,data)

static func public_furniture(room: Dictionary, item: Dictionary) -> bool:
	return not room.get("hide_wired",false) or not preload("res://wired_physics.gd").definitions.has(str(item.get("interaction_type","")))

func set_wired_hidden(room: Dictionary, hidden: bool) -> void:
	room.hide_wired = hidden
	var items: Array = room.payload.get("furniture",[]).filter(func(item):return preload("res://wired_physics.gd").definitions.has(str(item.get("interaction_type",""))))
	emit_room(int(room.id),"rooms.wired_visibility",{"hidden":hidden,"itemIds":items.map(func(item):return int(item.id)),"items":[] if hidden else items})

static func actor_view(actor: Dictionary) -> Dictionary:
	var view: Dictionary = actor.get("view",{}).duplicate(true)
	view.merge({"id":actor.id,"index":actor.id,"name":actor.name,"figure":actor.figure,"gender":actor.gender,"motto":actor.motto,"type":int(actor.get("unit_type",1)),"x":actor.at.x,"y":actor.at.y,"z":actor.z,"direction":actor.direction,"posture":actor.posture,"handItem":int(actor.get("hand_item",0))},true)
	view.headDirection = int(actor.get("head_direction",actor.direction))
	view.dance = int(actor.get("dance",0)); view.idle = bool(actor.get("idle",false))
	if actor.has("pending_sign"): view.sign = int(actor.pending_sign)
	view.postureHeight = float(actor.get("posture_height",0.0)) if actor.posture in ["sit","lay"] else 0.0
	view.groundSit = bool(actor.get("ground_sit",false))
	if actor.get("core_invisible",false):view.invisible = true
	if actor.has("wired_visual_effect"):view.effect = int(actor.wired_visual_effect)
	if actor.has("pet_appearance"):view.merge(preload("res://avatar_pet_transform.gd").presentation(actor),true)
	return view

func set_idle(room: Dictionary, actor: Dictionary, value: bool) -> void:
	actor.idle = value
	actor.idle_timer = ActivityRules.IDLE_CYCLES+1 if value else 0
	emit_room(int(room.id),"rooms.idle",{"userId":int(actor.id),"idle":value})
	idle_changed.emit(int(room.id),int(actor.id),value)

func emit_to(id: int, peer: int, topic: String, data: Dictionary) -> void:
	var room: Dictionary = rooms[id]; room.revision += 1
	data.roomId = id; data.revision = room.revision
	event.emit([peer],topic,data)

func refresh_occupancy(room: Dictionary, now := -1.0) -> void:
	# Only actor-occupied cells change. Large static heightmaps never need a
	# full tile scan at every movement tick or click.
	for at in room.occupied: room.geometry.tiles[at].units = 0
	room.occupied.clear()
	for actor in room.actors.values()+room.inhabitants.values():
		if room.geometry.tiles.has(actor.at): room.geometry.tiles[actor.at].units += 1; room.occupied[actor.at] = true
	refresh_pressure(room,Time.get_ticks_msec()/1000.0 if now < 0 else now)

static func pressure_occupied(room: Dictionary, item: Dictionary) -> bool:
	var cells := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	for actor in room.actors.values()+room.inhabitants.values():
		# InteractionPressurePlate queries habbos and bots, not pets.
		# Native network types: user=1, pet=2, bot=3, rentable/NPC bot=4.
		# These are not the internal Java RoomUnitType enum ordinals.
		if int(actor.get("unit_type",1)) in [1,3,4] and cells.has(actor.at): return true
	return false

func refresh_pressure(room: Dictionary, now: float, immediate := false) -> void:
	for item in room.pressure_items:
		var id := int(item.id); var occupied := pressure_occupied(room,item)
		if immediate or occupied != bool(room.pressure_observed.get(id,false)):
			room.pressure_observed[id] = occupied
			var due := now if immediate else now+.1
			room.pressure_due[id] = minf(float(room.pressure_due.get(id,due)),due)
	if immediate: tick_pressure(room,now)

func tick_pressure(room: Dictionary, now: float) -> void:
	if room.get("mutating",false): return
	for id in room.pressure_due.keys():
		if now < float(room.pressure_due[id]): continue
		room.pressure_due.erase(id)
		for item in room.pressure_items:
			if int(item.id) != int(id): continue
			var state := "1" if pressure_occupied(room,item) else "0"
			if str(item.extra_data) != state:
				item.extra_data = state
				# The original plate's state is ephemeral and resets on load/pickup.
				emit_room(int(room.id),"rooms.furniture",{"itemId":int(id),"state":state})
			break

func join(id: int, uid: int, peer: int, account: Dictionary, now: float, arrival: Variant = null, include_furniture := true) -> Dictionary:
	if not rooms.has(id): return {"error":"room_not_loaded"}
	var geometry = rooms[id].geometry
	var spawn: Vector2i = geometry.door if arrival == null else arrival
	if arrival != null and (not geometry.tiles.has(spawn) or int(geometry.tiles[spawn].state) in [Geometry.State.BLOCKED,Geometry.State.INVALID]): return {"error":"world_arrival_not_ready"}
	if membership.has(uid) and int(membership[uid].peer) != peer:
		var former := int(membership[uid].room)
		event.emit([int(membership[uid].peer)],"rooms.replaced",{"roomId":former,"revision":int(rooms[former].revision)+1})
	leave(uid)
	var room: Dictionary = rooms[id]
	room.actors[uid] = {"id":uid,"peer":peer,"name":str(account.username),"figure":str(account.look),"gender":str(account.gender),"motto":str(account.motto),"at":spawn,"z":geometry.door_z if arrival == null else float(geometry.tiles[spawn].stack),"direction":geometry.door_direction,"route":[],"goal":spawn,"posture":"stand","moving":false}
	room.actors[uid].idle_owner_permission = str(account.get("acc_anyroomowner","0")) == "1"
	room.actors[uid].ignore_pets = str(account.get("ignore_pets","0")) == "1"
	room.actors[uid].ignore_bots = str(account.get("ignore_bots","0")) == "1"
	if account.has("footballClothing"):room.actors[uid].footballClothing = account.footballClothing.duplicate(true)
	next_membership += 1
	membership[uid] = {"room":id,"peer":peer,"generation":next_membership}
	joining.emit(room,room.actors[uid])
	if room.actors.size() == 1: room.next_tick = now+STEP_SECONDS
	refresh_occupancy(room,now)
	emit_room(id,"rooms.joined",{"unit":actor_view(room.actors[uid])})
	return snapshot(uid,peer,include_furniture)

func leave(uid: int, peer := -1) -> Dictionary:
	if not membership.has(uid) or (peer != -1 and int(membership[uid].peer) != peer): return {}
	var id := int(membership[uid].room); var room: Dictionary = rooms[id]
	if room.actors.has(uid):departing.emit(room,room.actors[uid])
	player_step_deadlines.erase(uid)
	membership.erase(uid); room.actors.erase(uid); refresh_occupancy(room)
	emit_room(id,"rooms.left",{"userId":uid})
	return {"left":true,"roomId":id}

func peer_closed(peer: int) -> void:
	for uid in membership.keys(): leave(int(uid),peer)

func snapshot(uid: int, peer: int, include_furniture := true) -> Dictionary:
	if not membership.has(uid) or int(membership[uid].peer) != peer: return {"error":"room_session_required"}
	var room: Dictionary = rooms[int(membership[uid].room)]
	var header: Dictionary = room.payload.duplicate()
	if include_furniture and header.has("furniture"):header.furniture = header.furniture.filter(func(item):return public_furniture(room,item))
	if not include_furniture: header.erase("furniture")
	var result: Dictionary = header.duplicate(true)
	result["roomId"] = int(membership[uid].room); result["selfId"] = uid; result["backend"] = "godot"; result["revision"] = room.revision; result["stepSeconds"] = STEP_SECONDS
	result["units"] = []
	for actor in room.actors.values():
		if int(actor.id)==uid or not actor.get("core_invisible",false):result.units.append(actor_view(actor))
	for actor in room.inhabitants.values(): result.units.append(actor_view(actor))
	return result

static func coordinate(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floorf(float(value)) and float(value) >= 0 and float(value) <= 32767

func walk(uid: int, peer: int, params: Dictionary, start_now := false) -> Dictionary:
	if not membership.has(uid) or int(membership[uid].peer) != peer: return {"error":"room_session_required"}
	if not coordinate(params.get("x")) or not coordinate(params.get("y")): return {"error":"invalid_tile"}
	var room: Dictionary = rooms[int(membership[uid].room)]; var actor: Dictionary = room.actors[uid]
	if not actor.get("can_walk",true) or actor.get("p17_frozen",false) or actor.get("p17_travel",false):return {"error":"room_movement_frozen"}
	var target := Vector2i(int(params.x),int(params.y)); refresh_occupancy(room)
	if actor.get("idle",false) or ActivityRules.idle(int(actor.get("idle_timer",0))): set_idle(room,actor,false)
	var permitted: Dictionary = path_overrides.call(room,actor) if path_overrides.is_valid() else {}
	var route = room.geometry.path(actor.at,target,permitted)
	actor.goal = target; actor.route = [] if route == null else route
	if not actor.route.is_empty():actor.tiles_walked = 0;actor.walk_counter_goal = target
	if not actor.route.is_empty(): actor.ground_sit = false
	var steps: int = actor.route.size()
	if start_now and steps > 0 and not actor.moving and not player_step_deadlines.has(uid) and not uses_mount_clock(actor):
		var now := Time.get_ticks_msec()/1000.0
		player_step_deadlines[uid] = now
		step_player_walk(uid,now)
	return {"accepted":route != null,"steps":steps,"roomId":int(room.id)}

static func uses_mount_clock(actor: Dictionary) -> bool:
	return actor.get("mount_managed",false) or actor.get("ordinary_ridden",false) or actor.has("ordinary_mount")

func step_player_walk(uid: int, now: float) -> void:
	var room: Dictionary = rooms.get(int(membership.get(uid,{}).get("room",0)),{})
	var actor: Dictionary = room.get("actors",{}).get(uid,{})
	if actor.is_empty() or uses_mount_clock(actor):
		player_step_deadlines.erase(uid)
		return
	if room.get("mutating",false):return
	refresh_occupancy(room,now)
	var update := step_actor(room,actor)
	if not update.is_empty():emit_room(int(room.id),"rooms.moved",{"units":[update],"stepSeconds":STEP_SECONDS})
	if actor.moving or not actor.route.is_empty():
		# The first step has its own phase. Later steps keep the normal cadence.
		player_step_deadlines[uid] = now+STEP_SECONDS
	else:
		player_step_deadlines.erase(uid)
	refresh_pressure(room,now)

func teleport(uid: int, peer: int, target: Vector2i) -> Dictionary:
	# Internal trusted portal operation. The service stages and authorizes the
	# destination before calling; publishing follows the complete window event.
	if not membership.has(uid) or int(membership[uid].peer) != peer: return {"error":"room_session_required"}
	var room: Dictionary = rooms[int(membership[uid].room)]
	var tile: Dictionary = room.geometry.tiles.get(target,{})
	if tile.is_empty() or int(tile.state) in [Geometry.State.BLOCKED,Geometry.State.INVALID]: return {"error":"world_arrival_not_ready"}
	var actor: Dictionary = room.actors[uid]; var previous: Vector2i = actor.at
	player_step_deadlines.erase(uid)
	actor.at = target; actor.z = float(tile.stack); actor.route.clear(); actor.goal = target; actor.moving = false; actor.posture = "stand"; actor.posture_height = 0.0; actor.ground_sit = false
	refresh_occupancy(room)
	return movement(actor,previous,false)

func tick(now: float) -> void:
	if interactions != null: interactions.tick(now)
	for id in rooms:
		var room: Dictionary = rooms[id]
		tick_pressure(room,now)
		if room.get("mutating",false) or now < float(room.next_tick): continue
		# Do not teleport through missed steps after a paused/stalled frame.
		room.next_tick = now+STEP_SECONDS
		room.cycle_millis = int(now*1000)
		if room.actors.is_empty():
			empty_cycle.emit(room)
			continue
		room.empty_cycles = 0
		room.cycle_odd = not room.cycle_odd; cycle.emit(int(id),bool(room.cycle_odd))
		refresh_occupancy(room,now)
		var updates: Array = []
		for actor in room.actors.values()+room.inhabitants.values():
			if uses_mount_clock(actor) or player_step_deadlines.has(int(actor.id)): continue
			var previous: Vector2i = actor.at
			if actor.get("bot_managed",false): bot_cycle.emit(room,actor,now)
			var update := step_actor(room,actor)
			if actor.get("bot_visual_dirty",false): actor.erase("bot_visual_dirty"); update = movement(actor,previous,bool(actor.moving))
			if actor.get("pet_transfer_managed",false):
				pet_cycle.emit(room,actor,now)
				if actor.get("pet_visual_dirty",false):
					actor.erase("pet_visual_dirty"); update = movement(actor,previous,bool(actor.moving))
			if not update.is_empty(): updates.append(update)
		if not updates.is_empty(): emit_room(int(id),"rooms.moved",{"units":updates,"stepSeconds":STEP_SECONDS})
		refresh_pressure(room,now)
	for uid in player_step_deadlines.keys():
		if now >= float(player_step_deadlines[uid]):step_player_walk(int(uid),now)

func step_actor(room: Dictionary, actor: Dictionary) -> Dictionary:
	if actor.get("walk_counter_goal",actor.goal) != actor.goal:actor.tiles_walked = 0;actor.walk_counter_goal = actor.goal
	if actor.get("mount_pending",false) or actor.get("pet_feed_pending",false) or actor.get("wired_teleporting",false): return {}
	if not actor.get("can_walk",true) or actor.get("p17_frozen",false) or actor.get("p17_travel",false):
		if actor.moving: actor.moving = false; return movement(actor,actor.at,false)
		return {}
	var previous: Vector2i = actor.at
	if actor.route.is_empty() or (actor.get("pet_transfer_managed",false) and actor.at == actor.goal):
		var changed := bool(actor.moving)
		if actor.get("placement_pose",false): actor.placement_pose = false; actor.posture = "stand"; changed = true
		var prior := [actor.at,actor.z,actor.posture,actor.direction,float(actor.get("posture_height",0.0))]
		actor.moving = false
		var resting: Dictionary = room.geometry.tiles[previous]
		var furniture: Dictionary = room.surfaces.get(previous,{})
		var resting_pose := "sit" if int(resting.state) == Geometry.State.SIT else "lay"
		var resting_height := absf(float(furniture.get("height",0.0))) if resting_pose == "lay" else float(furniture.get("height",0.0))
		if not actor.get("ground_sit",false) and not furniture.is_empty() and int(resting.state) in [Geometry.State.SIT,Geometry.State.LAY] and (changed or actor.posture != resting_pose or not is_equal_approx(float(actor.get("posture_height",0.0)),resting_height)):
			actor.posture = "sit" if int(resting.state) == Geometry.State.SIT else "lay"
			actor.z = float(furniture.z)
			actor.posture_height = resting_height
			if int(actor.get("dance",0)) != 0:
				actor.dance = 0; emit_room(int(room.id),"rooms.dance",{"userId":int(actor.id),"dance":0})
			var rotation := int(furniture.get("rotation",actor.direction))
			actor.direction = rotation if actor.posture == "sit" else posmod(rotation,4)
			actor.head_direction = actor.direction
			if actor.posture == "lay":
				var anchor: Vector2i = Vector2i(previous.x,int(furniture.get("y",previous.y))) if rotation in [0,4] else Vector2i(int(furniture.get("x",previous.x)),previous.y)
				if room.geometry.tiles.has(anchor): actor.at = anchor; refresh_occupancy(room)
		if not changed and prior == [actor.at,actor.z,actor.posture,actor.direction,float(actor.get("posture_height",0.0))]: return {}
		return movement(actor,previous,false)
	var next: Vector2i = actor.route[0]; var tile: Dictionary = room.geometry.tiles.get(next,{})
	var current: Dictionary = room.geometry.tiles[previous]
	var delta := float(tile.get("stack",0))-float(current.stack)
	var permitted: Dictionary = path_overrides.call(room,actor) if path_overrides.is_valid() else {}
	if tile.is_empty() or (int(tile.units) > 0 and not room.geometry.walkthrough) or (not room.geometry.allow_falling and delta < -room.geometry.max_step) or (int(tile.state) == Geometry.State.OPEN and delta > room.geometry.max_step) or int(tile.state) == Geometry.State.INVALID or int(tile.state) == Geometry.State.BLOCKED and not permitted.has(next):
		var route = room.geometry.path(previous,actor.goal,permitted)
		actor.route = [] if route == null else route
		if actor.route.is_empty():
			if actor.moving: actor.moving = false; return movement(actor,previous,false)
			return {}
		next = actor.route[0]; tile = room.geometry.tiles[next]
		# Pathfinder allows occupied tiles near the door; cycle still forbids entry.
		if int(tile.units) > 0 and not room.geometry.walkthrough: actor.route.clear(); return {}
	# Original fast walk skips a path node only when at least three remain.
	# Revalidate the landing tile if furniture or occupancy changed since pathing.
	if (actor.get("wired_fast_walk",false) or actor.get("pokemon_managed",false) and actor.get("pokemon_fast_walk",false)) and actor.route.size() > 2:
		var landing: Dictionary = room.geometry.tiles.get(actor.route[1],{})
		var landing_delta := float(landing.get("stack",0))-float(tile.stack)
		if not landing.is_empty() and int(landing.state) != Geometry.State.INVALID and (int(landing.state) != Geometry.State.BLOCKED or permitted.has(actor.route[1])) and (room.geometry.walkthrough or int(landing.units) == 0) and (room.geometry.allow_falling or landing_delta >= -room.geometry.max_step) and (int(landing.state) != Geometry.State.OPEN or landing_delta <= room.geometry.max_step):
			actor.route.pop_front();next = actor.route[0];tile = landing
	var surface: Dictionary = room.surfaces.get(next,{})
	if surface_entry.is_valid() and not surface_entry.call(room,actor,surface):actor.route.clear();return {}
	if next == actor.goal and int(tile.state) == Geometry.State.SIT and (surface.is_empty() or float(surface.z)-float(actor.z) > room.geometry.max_step): actor.route.clear(); return {}
	actor.route.pop_front()
	var old_surface: Dictionary = room.surfaces.get(previous,{})
	if actor.get("pet_transfer_managed",false) and int(old_surface.get("id",0)) != int(surface.get("id",0)):
		var former: Dictionary = room.get("pet_item_instances",{}).get(int(old_surface.get("id",0)),{})
		if not former.is_empty(): pet_leaving.emit(room,actor,former)
	if int(old_surface.get("id",0)) > 0 and int(old_surface.get("id",0)) != int(surface.get("id",0)):furniture_crossing.emit(room,actor,int(old_surface.id),false)
	actor.tiles_walked = int(actor.get("tiles_walked",0))+1
	actor.direction = Geometry.facing(previous,next); actor.head_direction = actor.direction
	actor.posture = "stand"; actor.posture_height = 0.0; actor.ground_sit = false
	# Original RoomUnit calls onWalkOn before changing its current tile.
	if actor.get("pet_transfer_managed",false): pet_entering.emit(room,actor,previous,next)
	if int(surface.get("id",0)) > 0 and int(old_surface.get("id",0)) != int(surface.get("id",0)):furniture_crossing.emit(room,actor,int(surface.id),true)
	current.units -= 1; tile.units += 1; room.occupied[next] = true
	actor.previous_at = previous
	actor.at = next
	actor.z = float(surface.get("z",tile.z))+ (0.0 if int(tile.state) in [Geometry.State.SIT,Geometry.State.LAY] else float(surface.get("height",0)))
	if room.actors.has(int(actor.id)):
		if actor.get("idle",false): set_idle(room,actor,false)
		actor.idle_timer = 0
		if level_activity.is_valid():level_activity.call(int(actor.id),int(actor.peer),"walked")
	actor.moving = true
	if is_same(room.actors.get(int(actor.id)),actor):stepped.emit(room,actor,previous)
	return movement(actor,previous,bool(actor.moving))

static func movement(actor: Dictionary, previous: Vector2i, moving: bool) -> Dictionary:
	var result := actor_view(actor)
	result["from"] = [previous.x,previous.y]; result["moving"] = moving
	return result
