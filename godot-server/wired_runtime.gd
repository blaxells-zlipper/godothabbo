extends RefCounted
## Private event/clock adapter. Only trusted runtime callbacks enqueue frames;
## the server's serialized SQL worker evaluates them and executes leased jobs.
const Mysql = preload("res://mysql.gd")
const Settings = preload("res://wired_settings.gd")
const Stacks = preload("res://wired_stacks.gd")
const Clocks = preload("res://wired_clocks.gd")
const Triggers = preload("res://wired_triggers.gd")
const Effects = preload("res://wired_effects.gd")
const ActorEffects = preload("res://wired_actor_effects.gd")
const FurnitureEffects = preload("res://wired_furniture_effects.gd")
const ChainEffects = preload("res://wired_chain_effects.gd")
const SnapshotEffects = preload("res://wired_snapshot_effects.gd")
const TeamEffects = preload("res://wired_team_effects.gd")
const RoomCircuits = preload("res://wired_room_circuits.gd")
const AccountEffects = preload("res://wired_account_effects.gd")
const RoomEffects = preload("res://wired_room_effects.gd")
const CompanionEffects = preload("res://wired_companion_effects.gd")
const CompanionCodec = preload("res://wired_companion_codec.gd")
const LevelEffect = preload("res://wired_level_effect.gd")
const MovementEffects = preload("res://wired_movement_effects.gd")
const RoomTimer = preload("res://room_wired_timer.gd")
const GameCodec = preload("res://wired_game_codec.gd")
const GameEffects = preload("res://wired_game_effects.gd")
const RewardEffects = preload("res://wired_reward_effects.gd")
var authority;var rooms;var database;var codec
var stacks := Stacks.new();var clocks := Clocks.new()
var states: Dictionary = {};var pending: Array = [];var resets: Array = [];var job_context: Dictionary = {}
var retry_at := 0
var private_whisper: Callable
var online_count: Callable
var effects
var actor_effects
var furniture_effects
var chain_effects
var snapshot_effects
var team_effects
var room_circuits
var account_effects
var room_effects
var companion_effects
var level_effect
var movement_effects
var game_timers
var game_effects
var reward_effects

func _init(owner):
	authority = owner;rooms = owner.rooms;database = owner.database;codec = owner.codec
	stacks.register_effect("wf_act_reset_timers",false)
	effects = Effects.new(self)
	for kind in Effects.KINDS:stacks.register_effect(kind,true)
	actor_effects = ActorEffects.new(self)
	for kind in ActorEffects.KINDS:stacks.register_effect(kind,true)
	furniture_effects = FurnitureEffects.new(self)
	for kind in FurnitureEffects.KINDS:stacks.register_effect(kind,false)
	chain_effects = ChainEffects.new(self)
	for kind in ChainEffects.KINDS:stacks.register_effect(kind,false,250)
	snapshot_effects = SnapshotEffects.new(self)
	for kind in SnapshotEffects.KINDS:stacks.register_effect(kind,false)
	team_effects = TeamEffects.new(self)
	room_circuits = RoomCircuits.new(self)
	account_effects = AccountEffects.new(self)
	for kind in AccountEffects.KINDS:stacks.register_effect(kind,true)
	room_effects = RoomEffects.new(self)
	for kind in RoomEffects.KINDS:stacks.register_effect(kind,kind not in RoomEffects.ROOM_ONLY)
	companion_effects = CompanionEffects.new(self)
	for kind in CompanionEffects.KINDS:stacks.register_effect(kind,CompanionCodec.requires_user(kind))
	level_effect = LevelEffect.new(self);stacks.register_effect("wf_act_give_experience",true)
	movement_effects = MovementEffects.new(self)
	for kind in MovementEffects.KINDS:stacks.register_effect(kind,MovementEffects.requires_user(kind),MovementEffects.cooldown(kind))
	game_timers = RoomTimer.new(self)
	game_effects = GameEffects.new(self)
	game_timers.games = game_effects
	game_effects.stop_timer = game_timers.stop
	reward_effects = RewardEffects.new(self)
	for kind in GameCodec.KINDS:
		var cooldown := 0 if kind=="wf_act_give_reward" else (495 if kind=="wf_act_give_score_pp" else 500)
		stacks.register_effect(kind,GameCodec.requires_user(kind),cooldown)
	for kind in TeamEffects.KINDS:stacks.register_effect(kind,kind == "wf_act_join_team")
	rooms.runtime.cycle.connect(func(id,_odd):cycle(int(id)))
	rooms.runtime.empty_cycle.connect(func(room):cycle(int(room.id)))
	rooms.runtime.event.connect(runtime_event)
	rooms.runtime.departing.connect(departing)
	rooms.activity.wired_event.connect(func(room,uid,trigger):idle_changed(int(room),int(uid),str(trigger) == "idles"))
	rooms.runtime.furniture_crossing.connect(func(room,actor,item_id,entering):
		enqueue(int(room.id),"WALKS_ON_FURNI" if entering else "WALKS_OFF_FURNI",actor,{"triggerItemId":int(item_id)})
		if active(int(room.id)):game_effects.crossing(room,actor,int(item_id),bool(entering)))

func prepare(room_id: int, furniture: Array) -> Dictionary:
	var ids: Array[String] = []
	for item in furniture:
		if codec.definitions.has(str(item.get("interaction_type",""))):ids.append(str(int(item.id)))
	var options: Dictionary = await database.query("SELECT hidewired,guild_id FROM rooms WHERE id=%d" % room_id)
	var settings: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('wired.custom.enabled','wired.effect.teleport.delay','wired.chaining.on')")
	if options.has("error") or settings.has("error"):return {"error":"database_unavailable"}
	if options.rows.is_empty():return {"error":"room_not_found"}
	var nodes: Array = []
	if not ids.is_empty():
		var rows: Dictionary = await database.query("SELECT id,wired_data FROM items WHERE room_id=%d AND id IN (%s) ORDER BY id" % [room_id,",".join(ids)])
		if rows.has("error"):return {"error":"database_unavailable"}
		if rows.rows.size() != ids.size():return {"error":"wired_furniture_changed"}
		var index := Settings.room_index(furniture);var bytes := 0
		for row in rows.rows:
			var item: Dictionary = index[int(row.id)];var kind := str(item.interaction_type);var raw := str(row.wired_data)
			if str(codec.definitions[kind].kind) == "effect" and not stacks.effects.has(kind):return {"error":"wired_effect_authority_pending","itemId":int(item.id)}
			bytes += raw.to_utf8_buffer().size()
			if bytes > 1500000:return {"error":"wired_configuration_streaming_pending"}
			var configuration: Dictionary = codec.decode(kind,raw,furniture)
			# Empty legacy fields can throw in the original per-item load loop,
			# leaving constructor defaults. Preserve that specific installed case.
			if configuration.has("error") and raw.is_empty():configuration = codec.fresh(kind)
			if configuration.has("error"):return {"error":str(configuration.error),"itemId":int(row.id)}
			nodes.append({"id":int(item.id),"interaction":kind,"configuration":configuration,"x":int(item.x),"y":int(item.y)})
	var custom := false;var teleport_delay := 500;var chaining := false
	for option in settings.rows:
		if option.key == "wired.custom.enabled":custom = str(option.value) == "1"
		elif option.key == "wired.effect.teleport.delay":teleport_delay = maxi(0,int(option.value))
		elif option.key == "wired.chaining.on":chaining = str(option.value) in ["1","true"]
	var circuits: Dictionary = await room_circuits.prepare(room_id)
	if circuits.has("error"):return circuits
	var boards: Dictionary = await game_effects.highscores.load({"payload":{"furniture":furniture}})
	if boards.has("error"):return boards
	return {"nodes":nodes,"hidden":str(options.rows[0].hidewired) == "1","guildId":int(options.rows[0].guild_id),"custom":custom,"teleportDelay":teleport_delay,"chaining":chaining,"worldBuilder":circuits,"highscores":boards}

func install(room_id: int, prepared: Dictionary) -> Dictionary:
	unload(room_id)
	var ready := stacks.install(room_id,prepared.nodes,bool(prepared.custom),bool(prepared.hidden))
	if ready.has("error"):return ready
	clocks.install(room_id,prepared.nodes,Time.get_ticks_msec())
	states[room_id] = {"room":rooms.runtime.rooms[room_id],"generation":int(ready.generation),"guildId":int(prepared.guildId),"teleportDelay":int(prepared.get("teleportDelay",500)),"lastTimerReset":int(Time.get_unix_time_from_system()),"units":{},"nextUnit":0,"fault":""}
	states[room_id].room.hide_wired = bool(prepared.hidden)
	states[room_id].chaining = bool(prepared.get("chaining",false))
	states[room_id].worldBuilder = prepared.get("worldBuilder",RoomCircuits.identities([]))
	game_effects.highscores.install(prepared.get("highscores",{}))
	for board in game_effects.highscores.boards(states[room_id].room):
		board.highscore = game_effects.highscores.view(board,int(Time.get_unix_time_from_system()))
	return {}

func unload(room_id: int) -> void:
	if states.has(room_id):
		for board in game_effects.highscores.boards(states[room_id].room):game_effects.highscores.entries.erase(int(board.id))
	game_timers.unload(room_id)
	game_effects.unload(room_id)
	movement_effects.unload(room_id)
	account_effects.unload(room_id)
	companion_effects.unload(room_id)
	team_effects.unload(room_id)
	actor_effects.unload(room_id)
	states.erase(room_id);stacks.unload(room_id);clocks.unload(room_id)
	pending = pending.filter(func(frame):return int(frame.roomId) != room_id)
	resets = resets.filter(func(frame):return int(frame.roomId) != room_id)
	for id in job_context.keys():
		if int(job_context[id].roomId) == room_id:job_context.erase(id)

func configure(room_id: int,item_id: int,data: Dictionary) -> void:
	if not states.has(room_id):return
	movement_effects.configure(room_id,item_id,data)
	stacks.configure(room_id,item_id,data);clocks.configure(room_id,item_id,data,Time.get_ticks_msec())

func configuration(room_id: int,item_id: int) -> Dictionary:
	if not active(room_id):return {}
	var node: Dictionary = stacks.rooms[room_id].nodes.get(item_id,{})
	return node.get("configuration",{}).duplicate(true)

func transfer(room_id: int,method: String,item: Dictionary) -> void:
	if not active(room_id):return
	var id := int(item.id)
	if method=="rooms.pickup" and str(item.get("interaction_type",""))=="wf_highscore":game_effects.highscores.entries.erase(id)
	if method=="rooms.pickup" and item.get("interaction_type")=="game_timer":game_timers.picked_up(states[room_id].room,item)
	if method == "rooms.pickup":stacks.remove(room_id,id);clocks.remove(room_id,id);movement_effects.remove(room_id,id);return
	if not codec.definitions.has(str(item.get("interaction_type",""))):
		stacks.remove(room_id,id);clocks.remove(room_id,id);return
	if method == "rooms.place":
		var node := {"id":id,"interaction":str(item.interaction_type),"x":int(item.x),"y":int(item.y),"configuration":codec.fresh(str(item.interaction_type))}
		var added := stacks.add(room_id,node)
		if added.has("error"):states[room_id].fault = str(added.error);return
		clocks.add(room_id,node,Time.get_ticks_msec(),false)
	else:stacks.move(room_id,id,int(item.x),int(item.y));clocks.move(room_id,id,int(item.x),int(item.y))

func active(room_id: int) -> bool:
	return authority.enabled and states.has(room_id) and rooms.runtime.rooms.has(room_id) and is_same(states[room_id].room,rooms.runtime.rooms[room_id]) and str(states[room_id].fault).is_empty()

func unit_index(room_id: int, actor: Dictionary) -> int:
	if actor.is_empty():return -1
	var state: Dictionary = states[room_id]
	for index in state.units:
		if is_same(state.units[index].actor,actor):return int(index)
	var index := int(state.nextUnit);state.nextUnit += 1
	state.units[index] = {"actor":actor,"id":int(actor.id),"type":int(actor.get("unit_type",1)),"member":int(rooms.runtime.membership.get(int(actor.id),{}).get("generation",-1))}
	return index

static func actor_view(actor: Dictionary) -> Dictionary:
	if actor.is_empty():return {}
	var result := {"id":int(actor.id),"unit_type":3 if int(actor.get("unit_type",1)) == 4 else int(actor.get("unit_type",1)),"name":str(actor.name),"at":actor.at,"effect":int(actor.get("view",{}).get("effect",actor.get("effect",actor.get("effect_id",0)))),"hand_item":int(actor.get("hand_item",0)),"dance":int(actor.get("dance",0)),"motto":str(actor.get("motto",""))}
	var membership := TeamEffects.player(actor)
	if not membership.is_empty():result.teamColor = str(membership.teamColor)
	return result

func capture(room_id: int, event_type: String, actor: Dictionary, extra := {}, custom := "", only_item := 0) -> Dictionary:
	if not active(room_id):return {}
	var state: Dictionary = states[room_id];var room: Dictionary = state.room
	var view := actor_view(actor);var actor_index := unit_index(room_id,actor)
	if not view.is_empty():view.roomUnitId = actor_index
	var context := {"actor":view,"room":{"ownerId":int(room.payload.get("ownerId",0))}}
	context.merge(extra,true)
	var interested: Array = stacks.rooms[room_id].nodes.values().filter(func(node):return str(node.definition.kind) == "trigger" and (int(node.id) == only_item if only_item > 0 else str(node.definition.type) == event_type and (event_type != "CUSTOM" or str(node.interaction) == custom)))
	# A trusted chain executor captures current context without inventing a
	# physical trigger. This event type is never accepted from public RPC input.
	if event_type != "CALL_STACKS" and not interested.any(func(node):return bool(Triggers.evaluate(str(node.interaction),node.configuration,context).get("matched",false))):return {}
	context.room.merge({"guildId":int(state.guildId),"lastTimerReset":int(state.lastTimerReset),"userCount":room.actors.size(),"games":room.get("native_game_states",{}).duplicate(true)},true)
	context.items = room.payload.get("furniture",[]).duplicate(true)
	context.units = (room.actors.values()+room.inhabitants.values()).map(actor_view)
	context.now = int(Time.get_unix_time_from_system())
	return {"roomId":room_id,"generation":int(state.generation),"type":event_type,"custom":custom,"onlyItem":only_item,"context":context,"actorIndex":actor_index,"millis":Time.get_ticks_msec()}

func submit(frame: Dictionary) -> void:
	if frame.is_empty() or not valid(frame):return
	if pending.size() >= 4096:
		var id := int(frame.roomId);states[id].fault = "wired_event_capacity";rooms.runtime.emit_room(id,"wired.unavailable",{"reason":"wired_event_capacity"});return
	pending.append(frame)

func enqueue(room_id: int,event_type: String,actor: Dictionary,extra := {},custom := "",only_item := 0) -> void:
	submit(capture(room_id,event_type,actor,extra,custom,only_item))

func valid(frame: Dictionary) -> bool:
	var id := int(frame.roomId)
	if not active(id) or int(states[id].generation) != int(frame.generation):return false
	if frame.context.has("clockFrame") and not clocks.current(frame.context.clockFrame):return false
	if int(frame.actorIndex) == -1:return true
	var identity: Dictionary = states[id].units.get(int(frame.actorIndex),{})
	if identity.is_empty():return false
	var room: Dictionary = states[id].room
	if int(identity.type) == 1:
		return is_same(room.actors.get(int(identity.id)),identity.actor) and int(rooms.runtime.membership.get(int(identity.id),{}).get("generation",-1)) == int(identity.member)
	return is_same(room.inhabitants.get(int(identity.id)),identity.actor)

func cycle(room_id: int) -> void:
	if not active(room_id):return
	movement_effects.cycle(room_id)
	for frame in clocks.cycle(room_id,Time.get_ticks_msec()):enqueue(room_id,str(Triggers.TYPES[frame.interaction]),{}, {"triggerItemId":int(frame.triggerItemId),"clockFrame":frame},"",int(frame.itemId))

func poll(now_ms: int) -> void:
	for id in states.keys():
		if not rooms.runtime.rooms.has(int(id)) or not is_same(states[id].room,rooms.runtime.rooms[int(id)]):unload(int(id))
	actor_effects.poll(now_ms)
	companion_effects.poll(now_ms)
	if movement_effects.needs_work(now_ms):movement_effects.poll(now_ms)
	for frame in clocks.poll(now_ms):
		if active(int(frame.roomId)):enqueue(int(frame.roomId),str(Triggers.TYPES[frame.interaction]),{}, {"clockFrame":frame},"",int(frame.itemId))
	for reset in resets.duplicate():
		if now_ms < int(reset.due):continue
		resets.erase(reset)
		var id := int(reset.roomId)
		if not active(id) or int(states[id].generation) != int(reset.generation):continue
		for node in clocks.rooms[id].nodes.values():
			for frame in clocks.reset(id,int(node.id),now_ms):enqueue(id,str(Triggers.TYPES[frame.interaction]),{}, {"triggerItemId":int(frame.triggerItemId),"clockFrame":frame},"",int(frame.itemId))
		states[id].lastTimerReset = int(Time.get_unix_time_from_system())

func publish(room_id: int, blinks: Array) -> void:
	if not active(room_id):return
	for blink in blinks:
		for item in states[room_id].room.payload.get("furniture",[]):
			if int(item.id) != int(blink.itemId):continue
			item.extra_data = str(blink.state);rooms.runtime.emit_room(room_id,"rooms.furniture",{"itemId":int(item.id),"state":str(blink.state)});break

func context_data(frame: Dictionary) -> Dictionary:
	var context: Dictionary = frame.context;var actor: Dictionary = context.actor
	if actor.is_empty() or int(actor.unit_type) != 1:return context
	var uid := int(actor.id)
	var user: Dictionary = await database.query("SELECT `rank`,credits,motto FROM users WHERE id=%d AND disabled='0' AND online='0'" % uid)
	var badges: Dictionary = await database.query("SELECT badge_code,slot_id FROM users_badges WHERE user_id=%d" % uid)
	var groups: Dictionary = await database.query("SELECT guild_id FROM guilds_members WHERE user_id=%d AND level_id<3" % uid)
	var currency: Dictionary = await database.query("SELECT type,amount FROM users_currency WHERE user_id=%d" % uid)
	if user.has("error") or badges.has("error") or groups.has("error") or currency.has("error"):return {"error":"database_unavailable"}
	if not valid(frame):return {"error":"wired_actor_retired"}
	if user.rows.is_empty():return {"error":"wired_actor_retired"}
	actor.rank = int(user.rows[0].rank);actor.credits = int(user.rows[0].credits);actor.motto = str(user.rows[0].motto)
	actor.badges = badges.rows.filter(func(row):return int(row.slot_id) > 0).map(func(row):return str(row.badge_code))
	actor.ownedBadges = badges.rows.map(func(row):return str(row.badge_code));actor.guilds = groups.rows.map(func(row):return int(row.guild_id));actor.currencies = {}
	for row in currency.rows:actor.currencies[str(int(row.type))] = int(row.amount)
	var targets: Array[String] = []
	for node in stacks.rooms[int(frame.roomId)].nodes.values():
		if node.configuration.has("furni") and not targets.has(str(node.configuration.furni)):targets.append(str(node.configuration.furni))
	actor.ownedItemNames = []
	if not targets.is_empty():
		var names: Array[String] = []
		for name in targets:names.append(Mysql.sql_text(name))
		var inventory: Dictionary = await database.query("SELECT DISTINCT b.item_name FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.user_id=%d AND i.room_id=0 AND BINARY b.item_name IN (%s)" % [uid,",".join(names)])
		if inventory.has("error"):return {"error":"database_unavailable"}
		actor.ownedItemNames = inventory.rows.map(func(row):return str(row.item_name))
	return context

func needs_work(now_ms: int) -> bool:
	if not authority.enabled or now_ms < retry_at:return false
	if not pending.is_empty():return true
	if account_effects.needs_work(now_ms):return true
	if game_timers.needs_work(now_ms):return true
	if game_effects.needs_work(now_ms):return true
	for room_id in states:
		if not active(int(room_id)):continue
		if not states[room_id].room.get("mutating",false) and room_circuits.check_round(int(room_id),now_ms):return true
		for job in stacks.rooms[room_id].jobs.values():
			if not job.get("taken",false) and now_ms >= int(job.dueMillis):return true
	return false

func preview(frame: Dictionary, context: Dictionary) -> Dictionary:
	if not valid(frame):return {"error":"wired_frame_retired"}
	# No await or callback is allowed during this pure planning section. The
	# serialized server owns all stack writes; restore RNG/job allocation too.
	var id := int(frame.roomId);var original: Dictionary = stacks.rooms[id]
	var rng_state := stacks.random.state;var next_job := stacks.next_job
	stacks.rooms[id] = original.duplicate(true)
	var result := stacks.dispatch(id,str(frame.type),context,int(frame.millis),str(frame.custom),int(frame.onlyItem))
	stacks.rooms[id] = original;stacks.random.state = rng_state;stacks.next_job = next_job
	return {"matched":bool(result.get("matched",false)),"errors":result.get("errors",[])}

func dispatch_frame(frame: Dictionary, context: Dictionary) -> Dictionary:
	if not valid(frame):return {"retired":true}
	var id := int(frame.roomId)
	var result := stacks.dispatch(id,str(frame.type),context,int(frame.millis),str(frame.custom),int(frame.onlyItem))
	publish(id,result.get("blinks",[]))
	for whisper in result.get("whispers",[]):
		var identity: Dictionary = states[id].units.get(int(whisper.actorId),{})
		if int(identity.get("type",0)) != 1:continue
		if private_whisper.is_valid():private_whisper.call(int(identity.id),int(identity.actor.peer),id,str(whisper.text),1)
		else:rooms.runtime.emit_to(id,int(identity.actor.peer),"commands.notice",{"message":str(whisper.text)})
	for job in result.get("jobs",[]):job_context[int(job.jobId)] = frame
	return result

func step(now_ms: int) -> Dictionary:
	if not pending.is_empty():
		var frame: Dictionary = pending.pop_front()
		if not valid(frame):return {"retired":true}
		var context := await context_data(frame)
		if context.get("error") == "database_unavailable":
			if valid(frame):pending.push_front(frame)
			retry_at = now_ms+1000;return context
		if context.has("error") or not valid(frame):return {"retired":true}
		return dispatch_frame(frame,context)
	if account_effects.needs_work(now_ms):return await account_effects.step(now_ms)
	if game_timers.needs_work(now_ms):return await game_timers.step(now_ms)
	if game_effects.needs_work(now_ms):return await game_effects.step(now_ms)
	for room_id in states:
		if not active(int(room_id)):continue
		if not states[room_id].room.get("mutating",false) and room_circuits.check_round(int(room_id),now_ms):
			var reset: Dictionary = await room_circuits.reset_round(int(room_id),now_ms)
			if not reset.get("executed",false):states.get(room_id,{}).get("worldBuilder",{}).emptySince = now_ms
			return reset
		var jobs := stacks.take_due(int(room_id),now_ms,not states[room_id].room.actors.is_empty(),1)
		if jobs.is_empty():continue
		var job: Dictionary = jobs[0]
		var frame: Dictionary = job_context.get(int(job.jobId),{})
		job_context.erase(int(job.jobId))
		if frame.is_empty():stacks.complete(job,false);return {"retired":true}
		var executed := await execute_effect(job,frame,now_ms)
		publish(int(room_id),stacks.complete(job,executed))
		return {"executed":executed,"itemId":int(job.itemId)}
	return {}

func execute_effect(job: Dictionary,frame: Dictionary,now_ms: int) -> bool:
	if not valid(frame):return false
	var kind := str(job.interaction)
	if kind == "wf_act_reset_timers":
		var room_id := int(job.roomId)
		resets.append({"roomId":room_id,"generation":int(states[room_id].generation),"due":now_ms+maxi(0,int(job.configuration.get("delay",0)))})
		return true
	if kind in Effects.KINDS:return bool(effects.execute(job,frame).get("executed",false))
	if kind in ActorEffects.KINDS:return bool(actor_effects.execute(job,frame,now_ms).get("executed",false))
	if kind in FurnitureEffects.KINDS:return bool((await furniture_effects.execute(job,frame)).get("executed",false))
	if kind in ChainEffects.KINDS:return bool((await chain_effects.execute(job,frame,now_ms)).get("executed",false))
	if kind in SnapshotEffects.KINDS:return bool((await snapshot_effects.execute(job,frame)).get("executed",false))
	if kind in TeamEffects.KINDS:return bool(team_effects.execute(job,frame,now_ms).get("executed",false))
	if kind in AccountEffects.KINDS:return bool((await account_effects.execute(job,frame,now_ms)).get("executed",false))
	if kind in RoomEffects.KINDS:return bool((await room_effects.execute(job,frame)).get("executed",false))
	if kind in CompanionEffects.KINDS:return bool((await companion_effects.execute(job,frame,now_ms)).get("executed",false))
	if kind=="wf_act_give_experience":return bool((await level_effect.execute(job,frame)).get("executed",false))
	if kind in MovementEffects.KINDS:return bool((await movement_effects.execute(job,frame,now_ms)).get("executed",false))
	if kind in GameEffects.KINDS:return bool((await game_effects.execute(job,frame,now_ms)).get("executed",false))
	if kind in RewardEffects.KINDS:return bool((await reward_effects.execute(job,frame,now_ms)).get("executed",false))
	return false

func runtime_event(_recipients: Array, topic: String, data: Dictionary) -> void:
	var id := int(data.get("roomId",0))
	if not active(id):return
	if topic == "rooms.joined":
		var actor: Dictionary = states[id].room.actors.get(int(data.get("unit",{}).get("id",0)),{})
		enqueue(id,"ENTER_ROOM",actor)
	elif topic == "rooms.dance":
		var actor: Dictionary = states[id].room.actors.get(int(data.get("userId",0)),{})
		enqueue(id,"STARTS_DANCING" if int(data.get("dance",0)) != 0 else "STOPS_DANCING",actor)

func departing(room: Dictionary, actor: Dictionary) -> void:
	team_effects.leave(room,actor)
	if active(int(room.id)):enqueue(int(room.id),"CUSTOM",{}, {"exitingName":str(actor.name)},"wf_trg_user_exits_room")

func idle_changed(room_id: int,uid: int,value: bool) -> void:
	if active(room_id):enqueue(room_id,"IDLES" if value else "UNIDLES",states[room_id].room.actors.get(uid,{}),{"eventHasHabbo":true})
