extends RefCounted
## Physical game_timer intervals persist in the original item field. A live
## countdown does not survive room retirement, matching original construction.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const STEPS := [30,60,120,180,300,600]
var host
var games
var timers: Dictionary = {}
var removals: Array = []
func _init(runtime):host = runtime

static func definition(item: Dictionary) -> Array:
	var raw := str(item.get("customparams",""))
	if raw.is_empty():return STEPS.duplicate()
	var intervals: Array = []
	for value in raw.split(",",false):
		if Furniture.java_integer(value) and int(value)>=0:intervals.append(int(value))
	return intervals if not intervals.is_empty() else STEPS.duplicate()

static func durable(existing: String) -> int:
	var parts := existing.split("\t")
	return int(parts[1]) if parts.size()>1 and Furniture.java_integer(parts[1]) else 0

static func next_interval(steps: Array,remaining: int,base: int) -> int:
	if remaining!=base:return base
	for interval in steps:
		if int(interval)>remaining:return int(interval)
	return int(steps[0]) if not steps.is_empty() else 0

static func view(timer: Dictionary) -> Dictionary:
	return {"remaining":int(timer.remaining),"base":int(timer.base),"running":bool(timer.running),"paused":bool(timer.paused)}

func key(id: int,item_id: int) -> String:return "%d:%d" % [id,item_id]

func current(room: Dictionary,item: Dictionary) -> Dictionary:
	return timers.get_or_add(key(int(room.id),int(item.id)),{"room":room,"id":int(item.id),"base":int(item.get("timer_base",0)),"remaining":int(item.get("timer_base",0)),"paused":false,"running":false,"due":0})

func publish(room: Dictionary,item: Dictionary,timer: Dictionary) -> void:
	item.extra_data = str(int(timer.remaining));item.timer_base = int(timer.base)
	host.rooms.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":str(item.extra_data)})
	host.rooms.runtime.emit_room(int(room.id),"rooms.timer",{"itemId":int(item.id),"timer":view(timer)})

func inspect(room: Dictionary,item: Dictionary) -> Dictionary:
	return {"backend":"godot","itemId":int(item.id),"timer":true,"state":view(current(room,item))}

func click(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var member: Dictionary = host.rooms.runtime.membership.get(uid,{}).duplicate(true)
	var id := int(member.get("room",0))
	if games==null or not host.active(id) or int(member.get("peer",0))!=peer or not host.rooms.valid_id(params.get("itemId")):return {"error":"room_session_required"}
	var room: Dictionary = host.states[id].room;var item: Dictionary = host.rooms.cached_item(room,int(params.itemId))
	if item.get("interaction_type")!="game_timer":return {"error":"game_timer_required"}
	var action := str(params.get("action","toggle"))
	if action not in ["toggle","interval"]:return {"error":"game_timer_action_invalid"}
	if (await host.database.begin()).has("error"):return {"error":"database_unavailable"}
	var access: Dictionary = await host.authority.access(uid,id)
	if access.has("error") or host.rooms.runtime.membership.get(uid,{})!=member:
		await host.database.rollback();return access if access.has("error") else {"error":"room_session_required"}
	var found: Dictionary = await host.database.query("SELECT i.extra_data,b.customparams FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND i.id=%d AND b.interaction_type='game_timer' FOR UPDATE OF i" % [id,int(item.id)])
	if found.has("error") or found.rows.size()!=1:
		await host.database.rollback();return {"error":"game_timer_required"}
	var timer := current(room,item);var chosen := 0
	if action=="interval" and (not timer.running or timer.paused):
		chosen = next_interval(definition(found.rows[0]),int(timer.remaining),int(timer.base))
		var stored := "%d\t%d" % [int(timer.remaining),chosen]
		if (await host.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(stored),int(item.id),id])).has("error"):
			await host.database.rollback();return {"error":"database_unavailable"}
	if host.rooms.runtime.membership.get(uid,{})!=member:
		await host.database.rollback();return {"error":"room_session_required"}
	if (await host.database.commit()).has("error"):host.rooms.invalidate(id);return {"error":"database_commit_uncertain"}
	if not host.active(id) or not is_same(host.states[id].room,room):return {"error":"room_session_required"}
	var now := Time.get_ticks_msec()
	if action=="interval" and (not timer.running or timer.paused):
		if timer.paused:
			var ended := await stop(room,item,int(Time.get_unix_time_from_system()),true)
			if ended.has("error"):return ended
		timer.base = chosen;timer.remaining = chosen
	elif action=="toggle":
		if timer.running:
			timer.paused = not timer.paused;timer.due = now+1000
			if room.get("native_game_states",{}).has("WiredGame"):room.native_game_states.WiredGame = "PAUSED" if timer.paused else "RUNNING"
			if host.rooms.get("room_games")!=null:host.rooms.room_games.pause_rounds(room,timer.paused)
		else:
			var started := await start(room,item,now)
			if started.has("error"):return started
	if host.active(id):publish(room,item,timer)
	return inspect(room,item)

func start(room: Dictionary,item: Dictionary,now: int,include_item := true) -> Dictionary:
	var timer := current(room,item)
	if timer.running and not timer.paused:return {"unchanged":true}
	if games==null:return {"error":"wired_game_authority_required"}
	if timer.paused:
		var ended := await stop(room,item,int(Time.get_unix_time_from_system()),true)
		if ended.has("error"):return ended
	host.team_effects.create_game(room)
	var started: Dictionary = await games.start_game(room,"WiredGame",int(Time.get_unix_time_from_system()))
	if started.has("error"):return started
	if host.rooms.get("room_games")!=null:host.rooms.room_games.start_rounds(room,int(Time.get_unix_time_from_system()))
	timer.running = true;timer.paused = false;timer.remaining = int(timer.base);timer.due = now+1000
	publish(room,item,timer)
	host.enqueue(int(room.id),"GAME_STARTS",{}, {"triggerItemId":int(item.id)} if include_item else {})
	return {"started":true}

func stop(room: Dictionary,item: Dictionary,now: int,emit_end := false) -> Dictionary:
	var timer := current(room,item)
	if not timer.running:return {"unchanged":true}
	if games==null:return {"error":"wired_game_authority_required"}
	if host.rooms.get("room_games")!=null:
		var concluded: Dictionary = await host.rooms.room_games.stop_rounds(room,now,games)
		if concluded.has("error"):return concluded
	var ended: Dictionary = await games.end_game(room,"WiredGame",now)
	if ended.has("error"):return ended
	timer.running = false;timer.paused = false
	publish(room,item,timer)
	if emit_end:host.enqueue(int(room.id),"GAME_ENDS",{})
	return {"stopped":true}

func picked_up(room: Dictionary,item: Dictionary) -> void:
	var id := key(int(room.id),int(item.id))
	if timers.get(id,{}).get("running",false):removals.append(room)
	timers.erase(id)

func unload(room_id: int) -> void:
	for id in timers.keys():
		if str(id).begins_with(str(room_id)+":"):timers.erase(id)
	removals = removals.filter(func(room):return int(room.id)!=room_id)

func needs_work(now: int) -> bool:
	return not removals.is_empty() or timers.values().any(func(timer):return timer.running and not timer.paused and now>=int(timer.due))

func step(now: int) -> Dictionary:
	if not removals.is_empty():
		var room: Dictionary = removals.pop_front()
		if host.active(int(room.id)) and is_same(host.states[int(room.id)].room,room):
			var stamp := int(Time.get_unix_time_from_system())
			if host.rooms.get("room_games")!=null:
				var concluded: Dictionary = await host.rooms.room_games.stop_rounds(room,stamp,games)
				if concluded.has("error"):removals.append(room);return concluded
			return await games.end_game(room,"WiredGame",stamp)
	for id in timers.keys():
		var timer: Dictionary = timers[id]
		if not timer.running or timer.paused or now<int(timer.due):continue
		var room: Dictionary = timer.room
		var item: Dictionary = host.rooms.cached_item(room,int(timer.id))
		if item.is_empty() or not host.active(int(room.id)):timers.erase(id);continue
		timer.due = now+1000;timer.remaining = maxi(0,int(timer.remaining)-1)
		publish(room,item,timer)
		if int(timer.remaining)==0:return await stop(room,item,int(Time.get_unix_time_from_system()),true)
		return {"ticked":true}
	return {}
