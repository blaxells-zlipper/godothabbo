extends RefCounted
## Ordinary placed pets use the room clock, never the continental roaming policy.
## Checkpoints batch all dirty pets in a room; requests and checkpoints share SQL.
const Rules = preload("res://pet_cycle_rules.gd")
const Numeric = preload("res://pet_rules.gd")
const Geometry = preload("res://room_geometry.gd")
const Items = preload("res://pet_items.gd")
const Toys = preload("res://pet_toys.gd")
var toys
const Feeding = preload("res://pet_feeding.gd")
var feeding
var items
var companions
var authority
var database
var definitions: Dictionary = {}
var vocals: Dictionary = {}
var dirty: Dictionary = {}
var due: Dictionary = {}
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())
var random := RandomNumberGenerator.new()
var choose: Callable
func _init(service):
	companions = service; authority = service.authority; database = service.database; random.randomize()
	choose = func(bound):return random.randi_range(0,bound-1)
	items = Items.new(database); toys = Toys.new(service,self); feeding = Feeding.new(service,self)
	authority.runtime.pet_cycle.connect(cycle)
	authority.runtime.pet_entering.connect(entered)
func configure() -> Dictionary:
	var toy_storage: Dictionary = await toys.configure()
	if toy_storage.has("error"): return toy_storage
	var feeding_storage: Dictionary = await feeding.configure()
	if feeding_storage.has("error"): return feeding_storage
	var compatible_items: Dictionary = await items.configure()
	if compatible_items.has("error"): return compatible_items
	if not definitions.is_empty(): return {}
	var storage: Dictionary = await companions.transfers.storage()
	if storage.has("error"): return storage
	var result: Dictionary = await database.query("SELECT * FROM pet_actions ORDER BY pet_type")
	if result.has("error"): return {"error":"database_unavailable"}
	for row in result.rows:
		var data := {}
		data.can_swim = str(row.get("can_swim","0")) == "1"
		for field in ["happy_actions","tired_actions","random_actions"]:
			var parts := str(row[field]).split(";",true)
			# Java split keeps the sole empty element for the empty input.
			while parts.size() > 1 and parts[-1].is_empty(): parts.remove_at(parts.size()-1)
			data[field] = Array(parts)
		definitions[int(row.pet_type)] = data
	result = await database.query("SELECT pet_id,type,message FROM pet_vocals")
	if result.has("error"): definitions.clear(); return {"error":"database_unavailable"}
	vocals.clear()
	for row in result.rows:
		var species := int(row.pet_id)
		if not vocals.has(species): vocals[species] = {}
		if not vocals[species].has(str(row.type)): vocals[species][str(row.type)] = []
		vocals[species][str(row.type)].append(str(row.message))
	return {}
func active(room: Dictionary, actor: Dictionary) -> bool:
	return companions.care.available(room,actor) and actor.has("pet_state")
func mark(room: Dictionary, now: float) -> void:
	dirty[int(room.id)] = true
	if not due.has(int(room.id)): due[int(room.id)] = now+5.0
func destination(room: Dictionary) -> Variant:
	for attempt in range(10):
		var at := Vector2i(int(choose.call(room.geometry.width)),int(choose.call(room.geometry.height)))
		var tile: Dictionary = room.geometry.tiles.get(at,{})
		if not tile.is_empty() and int(tile.state) not in [Geometry.State.BLOCKED,Geometry.State.INVALID]: return at
	return null
func set_goal(room: Dictionary, actor: Dictionary, at: Variant) -> void:
	if at == null: return
	if not room.geometry.tiles.has(at): return
	var route: Variant = room.geometry.path(actor.at,at)
	# findPath replaces its deque only when it finds a route. An unsuccessful
	# replacement retains an earlier deque; setGoalLocation then uses its size.
	if route != null: actor.route = route
	actor.goal = actor.at if actor.route.is_empty() else at
func entered(room: Dictionary, actor: Dictionary, previous: Vector2i, destination: Vector2i) -> void:
	if not active(room,actor): return
	var surface: Dictionary = room.surfaces.get(destination,{})
	if surface.is_empty() or str(surface.interaction) not in ["nest","pet_toy","pet_food","pet_drink"] or int(room.surfaces.get(previous,{}).get("id",0)) == int(surface.id): return
	for item in room.payload.get("furniture",[]):
		if int(item.id) != int(surface.id): continue
		if str(surface.interaction) == "pet_toy": toys.enter(room,actor,item); return
		if str(surface.interaction) in ["pet_food","pet_drink"]: feeding.enter(room,actor,item); return
		var at := Vector2i(int(item.x),int(item.y))
		var result := Items.nest(actor.pet_state,items.compatible(int(actor.view.species),item),actor.get("mount_managed",false),float(room.geometry.tiles[at].stack))
		if not result.accepted: return
		actor.pet_state = result.state
		set_goal(room,actor,at)
		actor.posture = "lay"; actor.posture_height = float(room.geometry.tiles[at].stack); actor.pet_visual_dirty = true
		return
func say(room: Dictionary, actor: Dictionary, message: String) -> void:
	if message.is_empty(): return
	var recipients: Array = []
	for person in room.actors.values():
		if not person.get("ignore_pets",false): recipients.append(int(person.peer))
	room.revision += 1
	authority.runtime.event.emit(recipients,"rooms.pet_speech",{"roomId":int(room.id),"revision":int(room.revision),"userId":int(actor.id),"message":message})
func cycle(room: Dictionary, actor: Dictionary, now: float) -> void:
	if not active(room,actor): return
	if actor.get("pet_feed_pending",false): feeding.capture_cycle(actor,now); return
	var state: Dictionary = actor.pet_state
	# Room.cycleRoomUnit clears uncommanded floor SIT/LAY before Pet.cycle.
	# In the installed build a DOWN task can therefore recover energy standing.
	if actor.at == actor.goal and not actor.moving:
		var surface: Dictionary = room.surfaces.get(actor.at,{})
		if (actor.posture == "sit" and not actor.get("pet_cmd_sit",false) and not surface.get("sit",false)) or (actor.posture == "lay" and not actor.get("pet_cmd_lay",false) and not surface.get("lay",false)):
			actor.posture = "stand"; actor.pet_visual_dirty = true
	# Room.cycleRoomUnit has already changed the movement/placement posture.
	if actor.posture == "lay": state.statuses.LAY = str(actor.get("posture_height",actor.z))
	else: state.statuses.erase("LAY")
	if actor.posture == "sit": state.statuses.SIT = "0"
	else: state.statuses.erase("SIT")
	var context := context(room,actor)
	var stamp := Numeric.java_int(int(clock_seconds.call())); var walking: bool = actor.at != actor.goal and bool(state.can_walk)
	var plant: bool = actor.get("plant_managed",false) and companions.plants.available(room)
	var previous := {"action":str(actor.view.get("petAction","")),"stage":int(actor.view.get("plantStage",0)),"dead":bool(actor.view.get("plantDead",false))} if plant else {}
	var had_died := int(state.get("mp_is_dead",0))
	var result: Dictionary = companions.plants.cycle(room,actor,walking,stamp,context,choose) if plant else Rules.cycle(state,walking,stamp,context,choose)
	apply_cycle(room,actor,result,context,now)
	if plant:
		companions.plants.visual(room,actor,previous,stamp)
		if had_died != int(actor.pet_state.mp_is_dead): mark(room,now); due[int(room.id)] = now
func context(room: Dictionary, actor: Dictionary) -> Dictionary:
	var context: Dictionary = definitions.get(int(actor.view.species),{}).duplicate(true)
	context.height = float(room.geometry.tiles[actor.at].stack)
	context.has_nest = not items.candidates(room,int(actor.view.species),"nest").is_empty()
	context.vocals = vocals.get(int(actor.view.species),{}).duplicate(true)
	for kind in vocals.get(-1,{}):
		var combined: Array = context.vocals.get(kind,[]).duplicate(); combined.append_array(vocals[-1][kind]); context.vocals[kind] = combined
	return context
func apply_cycle(room: Dictionary, actor: Dictionary, result: Dictionary, context: Dictionary, now: float) -> void:
	var state: Dictionary = actor.pet_state
	var before := [actor.posture,str(state.statuses.get("GESTURE",""))]
	var persistent_before := [int(state.energy),int(state.happiness),int(state.hunger),int(state.thirst)]
	actor.pet_state = result.state; actor.pet_level = int(result.state.level); actor.can_walk = bool(result.state.can_walk)
	for effect in result.events:
		match str(effect.kind):
			"walk": set_goal(room,actor,destination(room))
			"stop": set_goal(room,actor,actor.at)
			"speech": say(room,actor,str(effect.message))
			"sleep":
				var available: Array = context.vocals.get("SLEEPING",[])
				if not available.is_empty(): say(room,actor,str(available[int(choose.call(available.size()))]))
			"nest","food","drink":
				var kind := "nest" if effect.kind == "nest" else "pet_food" if effect.kind == "food" else "pet_drink"
				var target: Dictionary = items.target(room,int(actor.view.species),kind)
				if not target.is_empty():
					actor.pet_state.can_walk = true; actor.can_walk = true
					set_goal(room,actor,Vector2i(int(target.x),int(target.y)))
	actor.posture = "lay" if result.state.statuses.has("LAY") else "sit" if result.state.statuses.has("SIT") else "stand"
	actor.posture_height = float(result.state.statuses.get("LAY",0.0)) if actor.posture == "lay" else float(actor.get("posture_height",0.0)) if actor.posture == "sit" else 0.0
	actor.view.petAction = "eat" if result.state.statuses.has("EAT") else "pla" if result.state.statuses.has("PLAY") else ""
	actor.view.petGesture = str(result.state.statuses.get("GESTURE",""))
	if before != [actor.posture,str(actor.view.petGesture)]: actor.pet_visual_dirty = true
	if actor.moving or persistent_before != [int(result.state.energy),int(result.state.happiness),int(result.state.hunger),int(result.state.thirst)]: mark(room,now)
func overlay(row: Dictionary, actor: Dictionary) -> Dictionary:
	var result := row.duplicate()
	if actor.get("pokemon_managed",false) and actor.has("pokemon_stats"):
		for field in ["experience","happiness","respect","energy","hunger","thirst"]:result[field] = int(actor.pokemon_stats[field])
	if actor.has("pet_state"):
		for key in ["energy","happiness","hunger","thirst"]: result[key] = int(actor.pet_state[key])
		if actor.get("plant_managed",false): result = companions.plants.overlay(result,actor)
	return result
func cared(room: Dictionary, actor: Dictionary, stats: Dictionary, now: int) -> void:
	if not actor.has("pet_state"): return
	actor.pet_state.happiness = int(stats.happiness); actor.pet_state.level = int(stats.get("pet_level",stats.level))
	if stats.get("level_up",false):
		actor.pet_state.statuses.GESTURE = "exp"; actor.pet_state.gesture_timeout = now; actor.view.petGesture = "exp"; actor.pet_visual_dirty = true
		var available: Array = vocals.get(int(actor.view.species),{}).get("LEVEL_UP",[]).duplicate()
		available.append_array(vocals.get(-1,{}).get("LEVEL_UP",[]))
		if not available.is_empty(): say(room,actor,str(available[int(choose.call(available.size()))]))
func next(now: float) -> Dictionary:
	for id in dirty.keys():
		var room: Dictionary = authority.runtime.rooms.get(int(id),{})
		if room.is_empty(): dirty.erase(id); due.erase(id); continue
		if not room.get("mutating",false) and now >= float(due.get(id,0)): return room
	return {}
func needs_work(now: float) -> bool: return not next(now).is_empty()
func step(now: float) -> Dictionary:
	var room := next(now)
	return {} if room.is_empty() else await persist(room,now)
func persist(room: Dictionary, now: float) -> Dictionary:
	if room.is_empty() or not dirty.has(int(room.id)): return {}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	var actors: Array = room.inhabitants.values().filter(func(actor):return active(room,actor))
	if actors.is_empty(): dirty.erase(int(room.id)); due.erase(int(room.id)); return {}
	actors.sort_custom(func(a,b):return int(a.view.entityId) < int(b.view.entityId))
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; due[int(room.id)] = now+1; return {"error":"database_unavailable"}
	var result := await save(room,actors)
	if result.has("error") or not is_same(authority.runtime.rooms.get(int(room.id)),room):
		await database.rollback(); room.mutating = false; due[int(room.id)] = now+1
		return result if result.has("error") else {"error":"room_session_required"}
	var committed: Dictionary = await database.commit(); room.mutating = false
	if committed.has("error"):
		authority.invalidate(int(room.id)); dirty.erase(int(room.id)); due.erase(int(room.id)); return {"error":"database_commit_uncertain"}
	dirty.erase(int(room.id)); due.erase(int(room.id))
	companions.plants.publish(result.get("awards",[]))
	return {"backend":"godot","saved":actors.size()}
func save(room: Dictionary, actors: Array) -> Dictionary:
	var owners: Array = []
	for actor in actors:
		if not owners.has(int(actor.view.owner_id)): owners.append(int(actor.view.owner_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"): return account
	var selected: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)): return {"error":"room_authority_not_migrated"}
	var ids := ",".join(actors.map(func(actor):return str(int(actor.view.entityId))))
	selected = await database.query("SELECT * FROM users_pets WHERE id IN (%s) ORDER BY id FOR UPDATE" % ids)
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() != actors.size(): return {"error":"pet_changed_during_checkpoint"}
	for index in range(actors.size()):
		var actor: Dictionary = actors[index]; var row: Dictionary = selected.rows[index]
		if int(row.id) != int(actor.view.entityId) or int(row.user_id) != int(actor.view.owner_id) or int(row.room_id) != int(room.id) or not is_same(room.inhabitants.get(int(actor.id)),actor): return {"error":"pet_changed_during_checkpoint"}
	var fields: Array[String] = []
	for field in ["energy","happiness","hunger","thirst","x","y","z","rot"]:
		var cases: Array[String] = []
		for actor in actors:
			var value := str(int(actor.pet_state.get(field,0)))
			if field == "x": value = str(actor.at.x)
			elif field == "y": value = str(actor.at.y)
			elif field == "z": value = "%.17f" % float(actor.z)
			elif field == "rot": value = str(int(actor.direction))
			cases.append("WHEN %d THEN %s" % [int(actor.view.entityId),value])
		fields.append("%s=CASE id %s ELSE %s END" % [field," ".join(cases),field])
	var updated: Dictionary = await database.query("UPDATE users_pets SET %s WHERE id IN (%s) AND room_id=%d" % [",".join(fields),ids,int(room.id)])
	if updated.has("error"): return {"error":"database_unavailable"}
	var events: Array = []
	for index in actors.size():
		if not actors[index].get("plant_managed",false): continue
		var plant_saved: Dictionary = await companions.plants.save(selected.rows[index],actors[index])
		if plant_saved.has("error"): return plant_saved
		events.append_array(plant_saved.awards)
	return {"awards":events}
func depart(uid: int, peer: int) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	if int(member.get("peer",-1)) != peer: return authority.runtime.leave(uid,peer)
	var room: Dictionary = authority.runtime.rooms[int(member.room)]
	var saved := await persist(room,Time.get_ticks_msec()/1000.0)
	if saved.has("error"): return saved
	return authority.runtime.leave(uid,peer)
