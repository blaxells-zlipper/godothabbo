extends RefCounted
## Room football is authoritative furniture motion. The room clock queues kicks;
## only the normal SQL owner commits positions, scores and achievement callbacks.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://football_rules.gd")
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
var authority
var uniforms
var enabled := false
var configured := false
var jobs := {}
var scores := {}
var serial := 0
var random_int: Callable = func():return randi_range(0,9)
func _init(rooms):authority = rooms;uniforms = preload("res://football_uniforms.gd").new(rooms)
static func supported(kind: String) -> bool:return Rules.ball(kind) or Rules.goal(kind) or Rules.counter(kind) or kind == "football_gate"
static func puck(kind: String) -> bool:return kind=="battlebanzai_puck"
func configure() -> Dictionary:
	if not enabled:return {"error":"native_football_not_enabled"}
	if configured:return {}
	if authority.gym.progression == null or not authority.gym.progression.enabled:return {"error":"football_progression_required"}
	var found: Dictionary = await authority.database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.users.clothingvalidation.onfballgate'")
	if found.has("error"):return {"error":"database_unavailable"}
	uniforms.validation_enabled = not found.rows.is_empty() and str(found.rows[0].value) in ["1","true"]
	if uniforms.validation_enabled:uniforms.validator = preload("res://clothing_validation.gd").new()
	uniforms.enabled = true;configured = true;return {}
func key(room: Dictionary,id: int) -> String:return str(room.id)+":"+str(id)
func decorate(room: int,item: Dictionary) -> Dictionary:
	if Rules.ball(str(item.interaction_type)):
		var job: Dictionary = jobs.get(str(room)+":"+str(item.id),{})
		item.extra_data = str(job.item.extra_data) if not job.is_empty() and int(job.item.x) == int(item.x) and int(job.item.y) == int(item.y) and int(job.item.rot) == int(item.rot) else "0"
	if Rules.counter(str(item.interaction_type)):
		var id := str(room)+":"+str(item.id)
		if not scores.has(id):scores[id] = 0
		item.extra_data = str(scores[id])
	return item
func items(room: Dictionary) -> Array:
	return room.payload.get("furniture",[])
func top(room: Dictionary,at: Vector2i,ignored: int) -> Dictionary:
	return Furniture.top(items(room),at,ignored)
func can_move(room: Dictionary,item: Dictionary,origin: Vector2i,target: Vector2i,available: Array) -> bool:
	if puck(str(item.interaction_type)):
		var tile: Dictionary = room.geometry.tiles.get(target,{})
		if int(tile.get("state",Geometry.State.INVALID))!=Geometry.State.OPEN:return false
		var below := top(room,target,int(item.id))
		return below.is_empty() or str(below.allow_stack)=="1" and str(below.allow_sit)!="1" and str(below.allow_lay)!="1"
	return Rules.valid_move(room,item,origin,target,available)

func crossing(room: Dictionary,actor: Dictionary,item: Dictionary,entering: bool) -> void:
	if puck(str(item.interaction_type)):
		if entering and int(actor.get("unit_type",1))==1:
			start(room,actor,item,"walk_on" if actor.goal==Vector2i(int(item.x),int(item.y)) else "drag")
		return
	if not enabled:return
	if str(item.interaction_type) == "football_gate":
		if entering:uniforms.enter(room,actor,item)
		return
	if not Rules.ball(str(item.interaction_type)):return
	if not entering and jobs.has(key(room,int(item.id))):return
	var at := Vector2i(int(item.x),int(item.y))
	var mode := "walk_on" if actor.goal == at else "drag"
	if not entering:mode = "walk_off"
	start(room,actor,item,mode)
func start(room: Dictionary,actor: Dictionary,item: Dictionary,mode: String) -> Dictionary:
	var velocity := int({"walk_on":6,"drag":1,"tackle":6}.get(mode,0)) if puck(str(item.interaction_type)) else Rules.velocity(mode,actor.route.size(),int(actor.get("tiles_walked",0)),str(item.extra_data),str(item.interaction_type) == "customfootball")
	if velocity <= 0:return {"backend":"godot","itemId":int(item.id),"unchanged":true}
	var following: Vector2i = actor.route[0] if not actor.route.is_empty() else actor.goal
	var direction := Rules.direction(mode,int(actor.direction),actor.at,following)
	serial += 1
	jobs[key(room,int(item.id))] = {"room":room,"item":item.duplicate(true),"actor":actor,"uid":int(actor.id),"serial":serial,"total":velocity,"step":0,"direction":direction,"drag":mode == "drag","due":Time.get_ticks_msec()}
	return {"backend":"godot","itemId":int(item.id),"pending":true}
func use_puck(room: Dictionary,actor: Dictionary,item: Dictionary) -> Dictionary:
	var point := Vector2i(int(item.x),int(item.y))
	var separation: Vector2i = point-actor.at
	if maxi(absi(separation.x),absi(separation.y))>1:return {"backend":"godot","itemId":int(item.id),"unchanged":true}
	if separation!=Vector2i.ZERO:authority.handitems.look_at(actor,point)
	return start(room,actor,item,"tackle")
func use(uid: int,peer: int,item: Dictionary,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_football_not_enabled"}
	var entry: Dictionary = uniforms.context(uid,peer)
	if entry.is_empty():return {"error":"room_session_required"}
	var cached: Dictionary = authority.cached_item(entry.room,int(item.id))
	if cached.is_empty():return {"error":"furniture_not_found"}
	var kind := str(item.interaction_type)
	if kind == "football_gate":return uniforms.view(uid,entry.room,cached)
	if Rules.counter(kind):return await adjust_counter(entry,int(item.id),params)
	if Rules.ball(kind):
		if maxi(absi(entry.actor.at.x-int(item.x)),absi(entry.actor.at.y-int(item.y))) > 1:return {"backend":"godot","itemId":int(item.id),"unchanged":true}
		return start(entry.room,entry.actor,cached,"tackle")
	return {"backend":"godot","itemId":int(item.id),"unchanged":true}
func abort(room: Dictionary,error := "database_unavailable") -> Dictionary:
	await authority.database.rollback();room.mutating = false
	for job in jobs.values():
		if is_same(job.room,room):job.due = Time.get_ticks_msec()+1000
	return {"error":error}
func adjust_counter(entry: Dictionary,id: int,params: Dictionary) -> Dictionary:
	var action: Variant = params.get("state",0)
	if not preload("res://room_catalog.gd").integer(action):return {"error":"invalid_football_score_action"}
	var room: Dictionary = entry.room
	if room.get("mutating",false):return {"error":"furniture_busy"}
	room.mutating = true
	if (await authority.database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var found: Dictionary = await authority.database.query("SELECT i.id,b.interaction_type,r.users,u.online,u.disabled FROM items i JOIN items_base b ON b.id=i.item_id JOIN rooms r ON r.id=i.room_id JOIN users u ON u.id=%d WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i,r,u" % [int(entry.uid),id,int(room.id)])
	if found.has("error"):return await abort(room)
	if found.rows.is_empty() or not Rules.counter(str(found.rows[0].interaction_type)):return await abort(room,"football_counter_required")
	if int(found.rows[0].users) != 0 or str(found.rows[0].online) != "0" or str(found.rows[0].disabled) != "0":return await abort(room,"account_unavailable")
	var cached: Dictionary = authority.cached_item(room,id)
	if cached.is_empty():return await abort(room,"furniture_changed")
	var next := Rules.score(int(scores.get(key(room,id),str(cached.extra_data))),1 if int(action) == 1 else -1) if int(action) in [1,2] else 0
	if (await authority.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(next)),id,int(room.id)])).has("error"):return await abort(room)
	if not uniforms.current(entry):return await abort(room,"room_session_required")
	var committed: Dictionary = await authority.database.commit();room.mutating = false
	if committed.has("error"):authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not is_same(authority.runtime.rooms.get(int(room.id)),room):return {"error":"room_connection_closed"}
	scores[key(room,id)] = next;cached.extra_data = str(next)
	authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":id,"state":str(next)})
	return {"backend":"godot","itemId":id,"state":str(next)}
func item_changed(room: Dictionary,former: Dictionary,item: Dictionary) -> void:
	jobs.erase(key(room,int(former.get("id",0))))
	if int(item.get("room_id",0)) == 0:scores.erase(key(room,int(former.get("id",0))))
func retire(room: Dictionary) -> void:
	for id in jobs.keys():
		if is_same(jobs[id].room,room):jobs.erase(id)
	for id in scores.keys():
		if str(id).begins_with(str(room.id)+":"):scores.erase(id)
	uniforms.retire(room)
func next_job(now: int) -> Dictionary:
	for id in jobs.keys():
		var job: Dictionary = jobs[id]
		if not is_same(authority.runtime.rooms.get(int(job.room.id)),job.room):jobs.erase(id);continue
		if not job.room.get("mutating",false) and int(job.due) <= now:return job
	return {}
func needs_work(now: int) -> bool:return not next_job(now).is_empty()
func fragment(room: Dictionary,affected: Array):
	var geometry := Geometry.new()
	geometry.door = room.geometry.door
	for at in affected:geometry.tiles[at] = room.geometry.tiles[at].duplicate(true)
	return geometry
func stage_geometry(room: Dictionary,candidate: Dictionary,affected: Array) -> Dictionary:
	var geometry = fragment(room,affected)
	var staged: Array = room.payload.furniture.duplicate()
	for index in staged.size():
		if int(staged[index].id) == int(candidate.id):staged[index] = candidate
	var built := Furniture.rebuild(geometry,staged,affected)
	return built if built.has("error") else {"geometry":geometry,"surfaces":built.surfaces,"items":staged}
func goal_awards(job: Dictionary,owner: int) -> Dictionary:
	var progression = authority.gym.progression
	var room: Dictionary = job.room;var actor: Dictionary = room.actors.get(int(job.uid),{})
	if actor.is_empty() or not is_same(actor,job.actor) or int(actor.get("unit_type",1)) != 1:return {"awards":[]}
	if progression == null or not progression.enabled:return {"error":"football_progression_required"}
	var ids: Array = [int(job.uid)]
	if owner > 0 and owner != int(job.uid):ids.append(owner)
	ids.sort()
	var locked: Dictionary = await authority.database.query("SELECT id FROM users WHERE id IN(%s) ORDER BY id FOR UPDATE" % ",".join(ids.map(func(id):return str(id))))
	if locked.has("error"):return {"error":"database_unavailable"}
	var awards: Array = []
	for uid in ids:
		if not locked.rows.any(func(row):return int(row.id) == uid):continue
		var name := "FootballGoalScored" if uid == int(job.uid) else "FootballGoalScoredInRoom"
		if progression.social.peer(uid) > 0:
			var award: Dictionary = await progression.awards.progress(uid,name)
			if award.has("error"):return award
			awards.append({"uid":uid,"award":award})
		else:
			var definition: Dictionary = await authority.database.query("SELECT id FROM achievements WHERE name=%s ORDER BY level,id LIMIT 1" % Mysql.sql_text(name))
			if definition.has("error"):return {"error":"database_unavailable"}
			if not definition.rows.is_empty() and (await authority.database.query("INSERT INTO users_achievements_queue(user_id,achievement_id,amount) VALUES(%d,%d,1) ON DUPLICATE KEY UPDATE amount=amount+1" % [uid,int(definition.rows[0].id)])).has("error"):return {"error":"database_unavailable"}
	return {"awards":awards}
func step(now: int) -> Dictionary:
	var job := next_job(now)
	if job.is_empty():return {}
	var room: Dictionary = job.room;var id := int(job.item.id);var current: Dictionary = authority.cached_item(room,id)
	var banzai_puck := puck(str(current.get("interaction_type","")))
	if current.is_empty() or not banzai_puck and not Rules.ball(str(current.interaction_type)):jobs.erase(key(room,id));return {"retired":true}
	for field in ["x","y","rot"]:
		if int(current[field]) != int(job.item[field]):jobs.erase(key(room,id));return {"retired":true}
	room.mutating = true
	if (await authority.database.begin()).has("error"):room.mutating = false;job.due = now+1000;return {"error":"database_unavailable"}
	var stored: Dictionary = await authority.database.query("SELECT i.id,i.item_id,i.x,i.y,i.z,i.rot,r.users,r.owner_id FROM items i JOIN rooms r ON r.id=i.room_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i,r" % [id,int(room.id)])
	if stored.has("error"):return await abort(room)
	if stored.rows.is_empty() or int(stored.rows[0].users) != 0:
		await authority.database.rollback();room.mutating = false;authority.invalidate(int(room.id));return {"error":"room_furniture_authority_changed"}
	var row: Dictionary = stored.rows[0]
	for field in ["x","y","rot","item_id"]:
		if int(row[field]) != int(current[field]):
			await authority.database.rollback();room.mutating = false;authority.invalidate(int(room.id));return {"error":"furniture_changed"}
	if float(row.z) != float(current.z):
		await authority.database.rollback();room.mutating = false;authority.invalidate(int(room.id));return {"error":"furniture_changed"}
	var origin := Vector2i(int(current.x),int(current.y));var target := origin;var direction := int(job.direction);var next_step := int(job.step);var moving := next_step < int(job.total);var tried := {}
	var available: Array = items(room)
	while moving:
		target = origin+Geometry.DIRECTIONS[direction]
		if can_move(room,current,origin,target,available):break
		if job.drag or tried.has(direction):moving = false;break
		tried[direction] = true
		var next := Rules.bounce(direction,func(value):return can_move(room,current,origin,origin+Geometry.DIRECTIONS[int(value)],available))
		if next == direction:moving = false;break
		direction = next
	var previous_top := top(room,origin,id)
	if moving:
		next_step += 1
		if not banzai_puck and ((int(random_int.call()) >= 3 and room.actors.values().any(func(actor):return actor.at == target)) or (not previous_top.is_empty() and str(previous_top.item_name).begins_with("fball_goal_") and next_step != 1)):moving = false
	var candidate := current.duplicate(true);var built := {};var affected: Array = [];var changes: Array = [];var awards: Array = [];var goal_scored := false
	if moving:
		candidate.x = target.x;candidate.y = target.y;candidate.z = float("%.6f" % float(room.geometry.tiles[target].stack));candidate.extra_data = str(absi(next_step-(int(job.total)+1)))
		if banzai_puck:
			candidate.extra_data = str(current.extra_data)
			var participant: Dictionary = room.actors.get(int(job.uid),{})
			if is_same(participant,job.actor) and str(participant.get("native_game_player",{}).get("game",""))=="BattleBanzaiGame":
				candidate.extra_data = str(preload("res://room_game_pieces.gd").Colours.find(str(participant.native_game_player.teamColor))+1)
		affected = [origin,target];built = stage_geometry(room,candidate,affected)
		if built.has("error"):jobs.erase(key(room,id));return await abort(room,str(built.error))
		var goal := top(room,target,id)
		if not banzai_puck and not goal.is_empty() and Rules.goal(str(goal.interaction_type)) and (previous_top.is_empty() or int(previous_top.id) != int(goal.id)):
			goal_scored = true
			var counters: Dictionary = await authority.database.query("SELECT i.id FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND b.interaction_type=%s ORDER BY i.id FOR UPDATE OF i" % [int(room.id),Mysql.sql_text("football_counter_"+str(goal.interaction_type).trim_prefix("football_goal_"))])
			if counters.has("error"):return await abort(room)
			for counter in counters.rows:
				var cached: Dictionary = authority.cached_item(room,int(counter.id))
				var score := Rules.score(int(scores.get(key(room,int(counter.id)),str(cached.get("extra_data","0")))),1)
				changes.append({"id":int(counter.id),"state":str(score)})
			var outcome := await goal_awards(job,int(row.owner_id))
			if outcome.has("error"):return await abort(room,str(outcome.error))
			awards = outcome.awards
	elif not banzai_puck:candidate.extra_data = "0"
	var sql := "UPDATE items SET x=%d,y=%d,z=%.6f,extra_data=%s WHERE id=%d AND room_id=%d" % [int(candidate.x),int(candidate.y),float(candidate.z),Mysql.sql_text(str(candidate.extra_data)),id,int(room.id)]
	if (await authority.database.query(sql)).has("error"):return await abort(room)
	for change in changes:
		if (await authority.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(change.state)),int(change.id),int(room.id)])).has("error"):return await abort(room)
	var committed: Dictionary = await authority.database.commit();room.mutating = false
	if committed.has("error"):authority.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not is_same(authority.runtime.rooms.get(int(room.id)),room):jobs.erase(key(room,id));return {"retired":true}
	if moving:
		room.payload.furniture = built.items
		for at in affected:room.geometry.tiles[at] = built.geometry.tiles[at];room.surfaces.erase(at)
		room.surfaces.merge(built.surfaces,true)
		authority.runtime.index_pressure(room);authority.runtime.refresh_occupancy(room)
	else:current.extra_data = str(candidate.extra_data)
	for change in changes:
		scores[key(room,int(change.id))] = int(change.state)
		var cached: Dictionary = authority.cached_item(room,int(change.id))
		if not cached.is_empty():cached.extra_data = str(change.state)
		authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(change.id),"state":str(change.state)})
	if goal_scored and is_same(room.actors.get(int(job.uid)),job.actor):authority.runtime.emit_room(int(room.id),"rooms.action",{"userId":int(job.uid),"action":1})
	authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":id,"state":str(candidate.extra_data)})
	if moving:
		if banzai_puck and authority.get("room_games")!=null:authority.room_games.puck_arrived(room,job.actor,target)
		var duration := Rules.delay(next_step,int(job.total),banzai_puck or str(current.interaction_type) == "customfootball")
		authority.runtime.emit_room(int(room.id),"rooms.furniture_roll",{"itemId":id,"item":candidate,"from":[origin.x,origin.y,float(current.z)],"milliseconds":duration})
		job.item = candidate;job.step = next_step;job.direction = direction;job.due = now+duration
		authority.inventory.refresh_actors(room,affected)
	else:jobs.erase(key(room,id))
	for award in awards:await authority.gym.progression.publish(int(award.uid),[award.award])
	return {"backend":"godot","moved":moving,"goal":goal_scored,"itemId":id,"state":str(candidate.extra_data)}
