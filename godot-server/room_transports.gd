extends RefCounted
## Actor-private access and original linked/random room transport lifecycle.
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
var authority
var database
var enabled := true
var jobs: Dictionary = {}
var clock: Callable = func():return Time.get_ticks_msec()
var next_scan := 0
const TYPES := ["teleport","teleporttile","club_teleporttile","hopper","club_hopper","costume_hopper","onewaygate","guild_gate"]
func _init(rooms,active := true):authority = rooms;database = rooms.database;enabled = active
static func accepts(kind: String) -> bool:return kind in TYPES
static func front(item: Dictionary) -> Vector2i:return Vector2i(int(item.x),int(item.y))+Geometry.DIRECTIONS[posmod(int(item.rot),8)]
static func behind(item: Dictionary) -> Vector2i:return Vector2i(int(item.x),int(item.y))+Geometry.DIRECTIONS[posmod(int(item.rot)+4,8)]
static func tile_kind(kind: String) -> bool:return kind in ["teleporttile","club_teleporttile"]
static func hopper_kind(kind: String) -> bool:return kind in ["hopper","club_hopper","costume_hopper"]
static func has_costume(actor: Dictionary) -> bool:return preload("res://room_walk_effects.gd").effect(actor)>0
static func preserve_state(item: Dictionary,cached: Dictionary) -> Dictionary:
	if accepts(str(item.get("interaction_type",""))) and cached.get("_native_transport",false) and int(item.get("item_id",0)) == int(cached.get("item_id",0)) and int(item.get("x",0)) == int(cached.get("x",0)) and int(item.get("y",0)) == int(cached.get("y",0)) and int(item.get("rot",0)) == int(cached.get("rot",0)):
		item.extra_data = str(cached.get("extra_data","0"))
	return item
func decorate(item: Dictionary,constructed := true) -> Dictionary:
	if enabled and accepts(str(item.get("interaction_type",""))):
		item["_native_transport"] = true
		if constructed:item.extra_data = "0"
	return item

static func allowed(actor: Dictionary,item: Dictionary) -> bool:
	var kind := str(item.get("interaction_type",item.get("interaction","")))
	if kind == "guild_gate":return bool(actor.get("transport_gate_override",false)) or int(item.get("guild_id",0)) in actor.get("transport_guilds",[])
	if kind == "onewaygate":return int(actor.get("transport_passage",0)) == int(item.id)
	if kind in ["club_hopper","club_teleporttile"] and (not actor.get("transport_club",false) or float(actor.get("transport_club_until",INF)) <= Time.get_unix_time_from_system()):return false
	if kind == "costume_hopper" and not has_costume(actor):return false
	if kind in ["teleport","hopper","club_hopper","costume_hopper"]:return str(item.get("allow_walk","0")) == "1" or int(actor.get("transport_passage",0)) == int(item.id)
	return true

func prepare_actor(room: Dictionary,actor: Dictionary) -> Dictionary:
	if not enabled:return {}
	var uid := int(actor.id)
	if int(actor.get("unit_type",1)) != 1:return {}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate(true)
	var access: Dictionary = await database.query("SELECT p.acc_guildgate FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % uid)
	var guilds: Dictionary = await database.query("SELECT guild_id FROM guilds_members WHERE user_id=%d AND level_id<3" % uid)
	var club: Dictionary = await database.query("SELECT timestamp_start+duration AS ends FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d ORDER BY timestamp_start+duration DESC LIMIT 1" % [uid,int(Time.get_unix_time_from_system())])
	if access.has("error") or guilds.has("error") or club.has("error"):return {"error":"database_unavailable"}
	if authority.runtime.membership.get(uid,{}) != member or not room.actors.has(uid) or not is_same(room.actors[uid],actor):return {"error":"room_session_required"}
	actor.transport_gate_override = not access.rows.is_empty() and str(access.rows[0].get("acc_guildgate","0")) == "1"
	actor.transport_guilds = guilds.rows.map(func(value):return int(value.guild_id));actor.transport_club = not club.rows.is_empty()
	actor.transport_club_until = float(club.rows[0].ends) if not club.rows.is_empty() else 0.0;actor.transport_access_ready = true
	return {}

func invalidate_access(uid := 0):
	for room in authority.runtime.rooms.values():
		for actor in room.actors.values():
			if uid == 0 or int(actor.id) == uid:
				actor.transport_access_ready = false;actor.transport_guilds = [];actor.transport_gate_override = false;actor.transport_club = false

func overrides(room: Dictionary,actor: Dictionary) -> Dictionary:
	var result := {}
	if not enabled:return result
	for item in room.payload.get("furniture",[]):
		if accepts(str(item.interaction_type)) and allowed(actor,item):
			for cell in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
				if int(room.surfaces.get(cell,{}).get("id",0)) == int(item.id):result[cell] = true
	return result

func surface_entry(room: Dictionary,actor: Dictionary,surface: Dictionary) -> bool:
	if not enabled or surface.is_empty():return true
	var item: Dictionary = authority.cached_item(room,int(surface.get("id",0)))
	return item.is_empty() or not accepts(str(item.interaction_type)) or allowed(actor,item)

func state(room: Dictionary,item: Dictionary,value: String):
	if str(item.get("extra_data","0")) == value:return
	item.extra_data = value;authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":value})

func cancel(uid: int):
	var job: Dictionary = jobs.get(uid,{})
	if job.is_empty():return
	jobs.erase(uid)
	var room: Dictionary = authority.runtime.rooms.get(int(job.room),{})
	if room.is_empty():return
	var actor: Dictionary = room.actors.get(uid,{})
	if not actor.is_empty() and int(actor.get("transport_passage",0)) == int(job.item):
		actor.transport_passage = 0;actor.can_walk = true;actor.route.clear()
		if str(job.kind) != "onewaygate" and actor.at == job.origin and room.geometry.tiles.has(job.front):actor.goal = job.front;actor.route = [job.front]
	var item: Dictionary = authority.cached_item(room,int(job.item))
	if not item.is_empty():state(room,item,"0")

func use(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_room_transports_not_enabled"}
	if not authority.valid_id(params.get("itemId")):return {"error":"invalid_furniture"}
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = authority.runtime.rooms.get(int(member.room),{})
	if room.is_empty() or not room.actors.has(uid):return {"error":"room_session_required"}
	var item: Dictionary = authority.cached_item(room,int(params.itemId));var actor: Dictionary = room.actors[uid]
	if item.is_empty() or not accepts(str(item.interaction_type)):return {"error":"transport_item_required"}
	if room.get("mutating",false):return {"error":"furniture_busy"}
	if jobs.has(uid):return {"backend":"godot","pending":true,"itemId":int(jobs[uid].item)}
	if jobs.values().any(func(job):return int(job.room) == int(room.id) and int(job.item) == int(item.id)):return {"error":"transport_busy"}
	var prepared := await prepare_actor(room,actor)
	if prepared.has("error"):return prepared
	if authority.runtime.membership.get(uid,{}) != member:return {"error":"room_session_required"}
	var kind := str(item.interaction_type);var at := Vector2i(int(item.x),int(item.y))
	if kind == "guild_gate":return {"backend":"godot","groupFurniture":true,"itemId":int(item.id),"guildId":int(item.get("guild_id",0))}
	if kind in ["club_hopper","club_teleporttile"] and not actor.get("transport_club",false):return {"error":"habbo_club_required"}
	if kind == "costume_hopper" and not has_costume(actor):return {"error":"hopper_no_costume"}
	if actor.get("mounted",false) or actor.get("riding",false) or actor.get("view",{}).get("mounted",false) or int(actor.get("ordinary_mount",0)) != 0:return {"error":"transport_cannot_ride"}
	var target := front(item)
	if not room.geometry.tiles.has(target) or int(room.geometry.tiles[target].state) == Geometry.State.INVALID:return {"error":"transport_exit_invalid"}
	if room.actors.values().any(func(value):return int(value.id) != uid and value.at == at):return {"backend":"godot","unchanged":true}
	if kind == "onewaygate" and actor.at != target:return {"backend":"godot","unchanged":true}
	var job := {"uid":uid,"peer":peer,"room":int(room.id),"member":member.duplicate(true),"item":int(item.id),"base":int(item.item_id),"kind":kind,"front":target,"origin":at,"phase":"approach","deadline":int(clock.call())+15000,"due":int(clock.call())}
	if kind == "onewaygate":
		var exit := behind(item)
		if not room.geometry.tiles.has(exit) or not Geometry.can_walk(room.geometry.tiles[exit],{}):return {"error":"transport_exit_invalid"}
		actor.transport_passage = int(item.id);actor.route = [at,exit];actor.goal = exit;job.phase = "oneway";job.exit = exit;state(room,item,"1")
	elif tile_kind(kind) and actor.at == at:
		actor.transport_passage = int(item.id);actor.can_walk = false;actor.route.clear();job.phase = "depart";job.due = int(clock.call())+1000
	elif actor.at == target or actor.at == at:
		actor.transport_passage = int(item.id);actor.route = [at] if actor.at != at else [];actor.goal = at;job.phase = "enter";state(room,item,"1")
	else:
		var route = room.geometry.path(actor.at,target,overrides(room,actor))
		if route == null:return {"error":"transport_unreachable"}
		actor.route = route;actor.goal = target
	jobs[uid] = job
	return {"backend":"godot","itemId":int(item.id),"pending":true}

func crossing(room: Dictionary,actor: Dictionary,item_id: int,entering: bool):
	if not enabled:return
	var item: Dictionary = authority.cached_item(room,item_id)
	if item.is_empty():return
	if str(item.interaction_type)=="onewaygate" and not entering:
		var job: Dictionary = jobs.get(int(actor.id),{})
		# Runtime already popped the exit step; release during onWalkOff so a
		# following click cannot observe a completed crossing as still pending.
		if str(job.get("phase",""))=="oneway" and int(job.get("room",0))==int(room.id) and int(job.get("item",0))==item_id:cancel(int(actor.id))
	elif str(item.interaction_type) == "guild_gate":
		if entering and allowed(actor,item):state(room,item,"1")
		elif not entering:room.get_or_add("transport_gate_closes",{})[item_id] = int(clock.call())+500
	elif tile_kind(str(item.interaction_type)) and entering and int(actor.get("unit_type",1)) == 1 and not jobs.has(int(actor.id)):
		room.get_or_add("transport_auto",{})[int(actor.id)] = item_id

func destination(item: Dictionary) -> Dictionary:
	var result: Dictionary
	if hopper_kind(str(item.interaction_type)):
		result = await database.query("SELECT i.id,i.room_id,i.x,i.y,i.z,i.rot,b.interaction_type FROM items_hoppers h JOIN items i ON i.id=h.item_id JOIN items_base b ON b.id=i.item_id WHERE h.base_item=%d AND i.id<>%d AND i.room_id>0 ORDER BY RAND() LIMIT 1" % [int(item.item_id),int(item.id)])
	else:
		result = await database.query("SELECT i.id,i.room_id,i.x,i.y,i.z,i.rot,b.interaction_type FROM items_teleports t JOIN items i ON i.id=IF(t.teleport_one_id=%d,t.teleport_two_id,t.teleport_one_id) JOIN items_base b ON b.id=i.item_id WHERE t.teleport_one_id=%d OR t.teleport_two_id=%d LIMIT 1" % [int(item.id),int(item.id),int(item.id)])
	if result.has("error"):return {"error":"database_unavailable"}
	return {"error":"transport_not_linked"} if result.rows.is_empty() else result.rows[0]

func needs_work(now: int) -> bool:
	if not enabled:return false
	if not jobs.is_empty() and now >= next_scan:return true
	for room in authority.runtime.rooms.values():
		if not room.get("transport_auto",{}).is_empty():return true
		for due in room.get("transport_gate_closes",{}).values():
			if now >= int(due):return true
	return false

func tick(now: int) -> Dictionary:
	if not enabled:return {}
	next_scan = now+50
	for room in authority.runtime.rooms.values():
		var close_jobs: Dictionary = room.get("transport_gate_closes",{})
		for id in close_jobs.keys():
			if now < int(close_jobs[id]):continue
			close_jobs.erase(id);var item: Dictionary = authority.cached_item(room,int(id))
			if not item.is_empty() and not room.actors.values().any(func(value):return value.at == Vector2i(int(item.x),int(item.y))):state(room,item,"0")
		var auto: Dictionary = room.get("transport_auto",{})
		for uid in auto.keys():
			var id := int(auto[uid]);auto.erase(uid)
			if room.actors.has(uid):await use(int(uid),int(room.actors[uid].peer),{"itemId":id})
	for uid in jobs.keys():
		var job: Dictionary = jobs[uid];var room: Dictionary = authority.runtime.rooms.get(int(job.room),{})
		if room.is_empty() or authority.runtime.membership.get(uid,{}) != job.member or now > int(job.deadline):cancel(int(uid));continue
		if room.get("mutating",false):continue
		var item: Dictionary = authority.cached_item(room,int(job.item));var actor: Dictionary = room.actors.get(uid,{})
		if item.is_empty() or actor.is_empty() or int(item.item_id) != int(job.base) or Vector2i(int(item.x),int(item.y)) != job.origin:cancel(int(uid));continue
		if job.phase == "oneway":
			if actor.at == job.exit or actor.route.is_empty() or actor.goal != job.exit:cancel(int(uid))
			continue
		if job.phase == "exit":
			if now < int(job.due):continue
			actor.can_walk = true;actor.route = [job.front];actor.goal = job.front;state(room,item,"0");actor.transport_passage = 0;jobs.erase(uid);continue
		if job.phase == "approach":
			if actor.at != job.front:
				if actor.route.is_empty() or actor.goal != job.front:cancel(int(uid))
				continue
			actor.transport_passage = int(item.id);actor.route = [job.origin];actor.goal = job.origin;job.phase = "enter";state(room,item,"1");continue
		if job.phase == "enter":
			if actor.at != job.origin:
				if actor.route.is_empty():cancel(int(uid))
				continue
			actor.can_walk = false;job.phase = "depart";job.due = now+(1250 if hopper_kind(str(job.kind)) else 500);continue
		if now < int(job.due):continue
		var target := await destination(item)
		if target.has("error"):cancel(int(uid));return target
		if authority.runtime.membership.get(uid,{}) != job.member:cancel(int(uid));continue
		if not await authority.owns(int(target.room_id)):cancel(int(uid));return {"error":"room_authority_not_migrated"}
		var arrival := front(target);var source_id := int(room.id)
		var opened: Dictionary = await authority.open(int(uid),int(job.peer),int(target.room_id),"",arrival,true)
		if opened.has("error"):cancel(int(uid));return opened
		state(room,item,"0");jobs.erase(uid)
		var next: Dictionary = authority.runtime.rooms[int(target.room_id)];var to: Dictionary = authority.cached_item(next,int(target.id))
		if to.is_empty() or not accepts(str(to.interaction_type)):return {"error":"transport_target_changed"}
		var arrived: Dictionary = next.actors[uid]
		arrived.at = Vector2i(int(to.x),int(to.y));arrived.z = float(to.z);arrived.route.clear();arrived.can_walk = false;arrived.transport_passage = int(to.id)
		await prepare_actor(next,arrived);authority.runtime.refresh_occupancy(next);state(next,to,"2")
		jobs[uid] = {"uid":uid,"peer":int(job.peer),"room":int(next.id),"member":authority.runtime.membership[uid].duplicate(true),"item":int(to.id),"base":int(to.item_id),"kind":str(to.interaction_type),"front":front(to),"origin":arrived.at,"phase":"exit","deadline":now+15000,"due":now+500}
		opened = authority.runtime.snapshot(int(uid),int(job.peer))
		if authority.runtime.rooms.has(source_id):authority.runtime.emit_to(source_id,int(job.peer),"rooms.transfer",{"destination":opened,"message":"Teletransporte completado."})
		return {"backend":"godot","transferred":true}
	return {}
