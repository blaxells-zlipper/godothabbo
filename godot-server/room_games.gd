extends RefCounted
## Room-authoritative deployed furniture games. Live rounds retire with their room.
const Pieces = preload("res://room_game_pieces.gd")
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const Tags = preload("res://room_tag_games.gd")
const Banzai = preload("res://room_banzai.gd")
const Freeze = preload("res://room_freeze.gd")
var authority_ref: WeakRef
var authority:
	get:return authority_ref.get_ref()
var settings := {}
var progression
var pending: Array = []
var jobs: Array = []
var endings: Array = []
var clock: Callable = func():return int(Time.get_unix_time_from_system())
var mono: Callable = func():return Time.get_ticks_msec()
var random: Callable = func(size: int):return randi_range(0,size-1)
var tags := Tags.new(self)
var banzai := Banzai.new(self)
var freeze := Freeze.new(self)

func _init(rooms):
	authority_ref = weakref(rooms)
	rooms.runtime.installed.connect(install)
	rooms.runtime.stepped.connect(stepped)
	rooms.runtime.departing.connect(departed)
	rooms.runtime.cycle.connect(cycle)

func configure() -> Dictionary:
	var rows: Dictionary = await authority.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` LIKE 'hotel.banzai.points.tile.%' OR `key` LIKE 'hotel.freeze.%'")
	if rows.has("error"):return {"error":"room_game_configuration_unavailable"}
	var next := {}
	for row in rows.rows:
		var key := str(row.key);var value := str(row.value)
		if key not in Banzai.POINTS.values() and not Freeze.Settings.has(key):continue
		if not value.is_valid_int():return {"error":"invalid_room_game_configuration","key":key}
		var number := int(value)
		if number<0 or number>10000:return {"error":"invalid_room_game_configuration","key":key}
		next[key] = number
	settings = next;return {"loaded":true}

func cached(room: Dictionary,id: int) -> Dictionary:return authority.cached_item(room,id)
static func decorate(item: Dictionary,constructed := false) -> Dictionary:
	if constructed and Pieces.stateless(Pieces.kind(item)):item.extra_data = "0"
	return item

func install(room: Dictionary) -> void:
	var items: Array = room.payload.get("furniture",[])
	var rebuild := false
	for item in items:
		if not Pieces.stateless(Pieces.kind(item)) or str(item.extra_data)=="0":continue
		if Pieces.kind(item)=="freeze_block":rebuild = true
		item.extra_data = "0"
	index(room)
	if rebuild:
		var planned := Furniture.rebuild(room.geometry,items)
		if not planned.has("error"):room.surfaces = planned.surfaces

func index(room: Dictionary) -> void:
	var stored := {};var by_tile := {}
	for item in room.payload.get("furniture",[]):
		var kind := Pieces.kind(item)
		if not Pieces.supported(kind):continue
		stored.get_or_add(kind,[]).append(item)
		for tile in Furniture.cells(item,Pieces.at(item),int(item.rot)):
			by_tile.get_or_add(tile,[]).append(item)
	room.p17_pieces = stored;room.p17_positions = by_tile

func pieces(room: Dictionary,kind: String) -> Array:
	return room.get("p17_pieces",{}).get(kind,[])

func at_kind(room: Dictionary,tile: Vector2i,kinds: Array) -> Dictionary:
	var found := {}
	for item in room.get("p17_positions",{}).get(tile,[]):
		if Pieces.kind(item) not in kinds:continue
		if found.is_empty() or float(item.z)>=float(found.z):found = item
	return found

func item_changed(room: Dictionary,former: Dictionary,item: Dictionary) -> void:
	var kind := Pieces.kind(item)
	if not Pieces.supported(kind) and not Pieces.supported(Pieces.kind(former)):return
	index(room)
	if Pieces.Fields.has(kind) and int(item.get("room_id",0))==int(room.id) and int(former.get("room_id",0))==0:
		var name := str(Pieces.Fields[kind].placed)
		if not name.is_empty():award(room,int(item.user_id),name)
	if kind=="battlebanzai_tile" and room.has("banzai_tiles"):
		if not former.is_empty():room.banzai_tiles.erase(Pieces.at(former))
		if int(item.get("room_id",0))==int(room.id):
			var updated := cached(room,int(item.id))
			if not updated.is_empty():
				room.banzai_tiles[Pieces.at(item)] = updated
				if int(former.get("room_id",0))==0:publish(room,updated,1)
	if not Pieces.category(kind,Pieces.Gates).is_empty():refresh_gates(room,str(Pieces.category(kind,Pieces.Gates).game))
	if Pieces.Fields.has(kind):
		for actor in room.actors.values():
			if actor.get("tag_surface",{}).get("id",0)==int(item.id):tags.step(room,actor)

func running(room: Dictionary,name: String) -> bool:
	return str(room.get("native_game_states",{}).get(name,"IDLE"))=="RUNNING"

func can_enter(room: Dictionary,actor: Dictionary,surface: Dictionary) -> bool:
	var kind := str(surface.get("interaction",""))
	var gate := Pieces.category(kind,Pieces.Gates)
	if not gate.is_empty() and str(room.get("native_game_states",{}).get(gate.game,"IDLE"))!="IDLE":return false
	return tags.allowed(actor,kind)

func game(room: Dictionary,name: String) -> Dictionary:
	var all: Dictionary = room.get_or_add("native_games",{})
	if not all.has(name):all[name] = Pieces.new_game(name)
	return all[name]

func effect(room: Dictionary,actor: Dictionary,value: int) -> void:
	var view: Dictionary = actor.get_or_add("view",{})
	if not actor.has("p17_old_effect"):actor.p17_old_effect = int(view.get("effect",0))
	actor.p17_effect = value
	if int(view.get("effect",0))==value:return
	view.effect = value
	authority.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":value})

func join(room: Dictionary,actor: Dictionary,name: String,colour: String) -> void:
	if actor.has("native_game_player"):return
	var member := Pieces.game_player(name,colour);game(room,name).teams[colour].players[int(actor.id)] = member
	actor.native_game_player = member
	authority.runtime.event.emit([int(actor.peer)],"games.playing",{"playing":true,"game":name,"roomId":int(room.id)})

func leave(room: Dictionary,actor: Dictionary) -> void:
	var member: Dictionary = actor.get("native_game_player",{})
	var name := str(member.get("game",""))
	if name.is_empty() or name=="WiredGame":return
	var managed: Dictionary = room.get("native_games",{}).get(name,{})
	if not managed.is_empty():managed.teams[str(member.teamColor)].players.erase(int(actor.id))
	actor.erase("native_game_player");actor.erase("p17_frozen")
	var view: Dictionary = actor.get_or_add("view",{})
	if int(view.get("effect",0))==int(actor.get("p17_effect",-1)):effect(room,actor,int(actor.get("p17_old_effect",0)))
	actor.erase("p17_effect");actor.erase("p17_old_effect")
	if name==Pieces.Freeze:authority.runtime.emit_room(int(room.id),"rooms.freeze_player",{"userId":int(actor.id),"removed":true})
	authority.runtime.event.emit([int(actor.peer)],"games.playing",{"playing":false,"game":name,"roomId":int(room.id)})
	if name in [Pieces.Banzai,Pieces.Freeze]:refresh_gates(room,name)

func departed(room: Dictionary,actor: Dictionary) -> void:
	tags.departed(room,actor);leave(room,actor)
	if actor.get("p17_travel",false):
		for job in jobs:
			if is_same(job.room,room) and is_same(job.actor,actor) and str(job.kind)=="banzai_teleport":
				var portal := cached(room,int(job.source))
				if not portal.is_empty():publish(room,portal,0)

func appear(room: Dictionary,actor: Dictionary,item: Dictionary,gate: Dictionary) -> void:
	var current: String = str(actor.get("native_game_player",{}).get("game",""))
	var name: String = str(gate.game)
	if not current.is_empty():
		if current==name:leave(room,actor)
		return
	join(room,actor,name,str(gate.colour))
	if name==Pieces.Banzai:effect(room,actor,32+Banzai.colour_id(str(gate.colour)))
	else:Freeze.reset(actor.native_game_player);freeze.actor_effect(room,actor);freeze.status(room,actor,actor.native_game_player)
	refresh_gates(room,name)

func stepped(room: Dictionary,actor: Dictionary,previous: Vector2i) -> void:
	if room.get("p17_positions",{}).is_empty():return
	tags.step(room,actor)
	var before: Dictionary = room.surfaces.get(previous,{})
	var here: Dictionary = room.surfaces.get(actor.at,{})
	if here.is_empty() or int(here.id)==int(before.get("id",0)):return
	var item := cached(room,int(here.id))
	var kind := Pieces.kind(item)
	var gate := Pieces.category(kind,Pieces.Gates)
	if not gate.is_empty():appear(room,actor,item,gate)
	elif kind=="battlebanzai_tile":banzai.step(room,actor,item)
	elif kind=="battlebanzai_random_teleport":banzai.teleporter(room,actor,item)
	elif kind=="freeze_block":freeze.step_on_block(room,actor,item)

func look(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",0))!=peer:return {"error":"room_session_required"}
	if not authority.valid_id(params.get("userId")):return {"error":"invalid_user"}
	var room: Dictionary = authority.runtime.rooms[int(member.room)]
	if room.get("mutating",false):return {"error":"room_operation_busy"}
	var actor: Dictionary = room.actors[uid];var target: Dictionary = room.actors.get(int(params.userId),{})
	if target.get("core_invisible",false):return {"backend":"godot","tagged":false}
	return {"backend":"godot","tagged":tags.look(room,actor,target)}

func use(room: Dictionary,actor: Dictionary,item: Dictionary) -> Dictionary:
	if room.get("mutating",false):return {"error":"room_operation_busy"}
	if Pieces.kind(item)=="battlebanzai_puck":return authority.football.use_puck(room,actor,item)
	if Pieces.kind(item) not in ["freeze_block","freeze_tile"]:return {"backend":"godot","unchanged":true}
	return freeze.throw_ball(room,actor,item)

func puck_arrived(room: Dictionary,actor: Dictionary,at: Vector2i) -> void:
	if not is_same(room.actors.get(int(actor.id)),actor):return
	var panel := at_kind(room,at,["battlebanzai_tile"])
	if not panel.is_empty():banzai.step(room,actor,panel)

func publish(room: Dictionary,item: Dictionary,value: Variant) -> void:
	if str(item.extra_data)==str(value):return
	item.extra_data = str(value)
	if Pieces.kind(item)=="freeze_block":
		for tile in Furniture.cells(item,Pieces.at(item),int(item.rot)):
			if int(room.surfaces.get(tile,{}).get("id",0))!=int(item.id):continue
			var walk := Pieces.walkable("freeze_block",str(value))
			room.surfaces[tile].walk = walk
			room.geometry.tiles[tile].state = Geometry.State.OPEN if walk else Geometry.State.BLOCKED
	authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":str(value)})

func teleport(room: Dictionary,actor: Dictionary,target: Dictionary) -> void:
	var moved: Dictionary = authority.runtime.teleport(int(actor.id),int(actor.peer),Pieces.at(target))
	if moved.has("error") or moved.is_empty():return
	authority.runtime.emit_room(int(room.id),"rooms.moved",{"units":[moved],"stepSeconds":0.0})

func schedule(room: Dictionary,actor: Dictionary,kind: String,delay: int,data: Dictionary) -> void:
	var job := {"room":room,"actor":actor,"kind":kind,"due":int(mono.call())+delay}
	job.merge(data,true);jobs.append(job)

func blink(room: Dictionary,id: int) -> void:
	var item := cached(room,id)
	if item.is_empty():return
	publish(room,item,1);schedule(room,{},"blink",1000,{"item":id})

func cycle(id: int,_odd: bool) -> void:
	var room: Dictionary = authority.runtime.rooms[id];var now := int(mono.call())
	if room.get("p17_positions",{}).is_empty():return
	for job in jobs.duplicate():
		var job_room: Dictionary = job.room
		if not is_same(authority.runtime.rooms.get(int(job_room.id)),job_room):
			jobs.erase(job);continue
		if not is_same(job_room,room) or now<int(job.due):continue
		jobs.erase(job);apply_job(room,job)
	freeze.cycle(room,now)
	if int(room.get("p17_score_update",0))>now:return
	room.p17_score_update = now+1000
	for name in [Pieces.Banzai,Pieces.Freeze]:
		if not running(room,name):continue
		board(room,name)
		if name==Pieces.Banzai:banzai.scoreboard(room)

func apply_job(room: Dictionary,job: Dictionary) -> void:
	var actor: Dictionary = job.actor
	if not actor.is_empty() and not is_same(room.actors.get(int(actor.id)),actor):actor = {}
	match str(job.kind):
		"banzai_teleport":
			if not actor.is_empty():banzai.teleport(room,actor,job)
		"freeze_burst":freeze.burst(room,actor,job)
		"freeze_reset":
			if int(room.get("native_games",{}).get(Pieces.Freeze,{}).get("startTime",-1))!=int(job.round):return
			for id in job.ids:
				var item := cached(room,int(id))
				if not item.is_empty() and str(item.extra_data).begins_with("11"):publish(room,item,0)
		"blink":
			var item := cached(room,int(job.item))
			if not item.is_empty():publish(room,item,0)

func refresh_gates(room: Dictionary,name: String) -> void:
	var prefix := "battlebanzai_gate_" if name==Pieces.Banzai else "freeze_gate_"
	var current: Dictionary = room.get("native_games",{}).get(name,{})
	var closed := str(room.get("native_game_states",{}).get(name,"IDLE"))!="IDLE"
	for colour in Pieces.Colours:
		var count := mini(5,current.get("teams",{}).get(colour,{}).get("players",{}).size())
		for item in pieces(room,prefix+str(colour).to_lower()):
			publish(room,item,count)
			for tile in Furniture.cells(item,Pieces.at(item),int(item.rot)):
				if int(room.surfaces.get(tile,{}).get("id",0))==int(item.id):
					room.surfaces[tile].walk = not closed
					room.geometry.tiles[tile].state = Geometry.State.BLOCKED if closed else Geometry.State.OPEN

func score(room: Dictionary,actor: Dictionary,amount: int) -> void:
	var member: Dictionary = actor.get("native_game_player",{})
	if member.is_empty():return
	member.score = maxi(0,int(member.score)+amount)
	var total := Pieces.total(game(room,str(member.game)).teams[str(member.teamColor)])
	if authority.wired!=null and authority.wired.enabled:authority.wired.runtime_host.enqueue(int(room.id),"SCORE_ACHIEVED",actor,{"points":total,"amountAdded":amount})
	authority.runtime.emit_room(int(room.id),"games.scores",{"game":str(member.game),"teamColor":str(member.teamColor),"totalScore":total,"userId":int(actor.id),"score":int(member.score)})
	board(room,str(member.game))

func board(room: Dictionary,name: String) -> void:
	var prefix := "battlebanzai_counter_" if name==Pieces.Banzai else "freeze_counter_"
	for colour in Pieces.Colours:
		var points := Pieces.total(game(room,name).teams[colour])
		for item in pieces(room,prefix+str(colour).to_lower()):publish(room,item,points)

func winner(room: Dictionary,name: String) -> String:
	var lead := "";var score_value := -1
	for colour in Pieces.Colours:
		var team: Dictionary = game(room,name).teams[colour]
		var total := Pieces.total(team)
		if team.players.is_empty() or total<=score_value:continue
		score_value = total;lead = str(colour)
	return lead

func start_rounds(room: Dictionary,now: int) -> void:
	for name in [Pieces.Banzai,Pieces.Freeze]:
		var field := "battlebanzai_tile" if name==Pieces.Banzai else "freeze_tile"
		if pieces(room,field).is_empty():continue
		var round := game(room,name)
		round.startTime = now;round.endTime = 0
		room.get_or_add("native_game_states",{})[name] = "RUNNING"
		for team in round.teams.values():
			team.score = 0
			for player in team.players.values():player.score = 0;player.wiredScore = 0
		if name==Pieces.Banzai:banzai.start(room)
		else:freeze.start(room)
		refresh_gates(room,name);board(room,name)

func pause_rounds(room: Dictionary,paused: bool) -> void:
	for name in [Pieces.Banzai,Pieces.Freeze]:
		if str(room.get("native_game_states",{}).get(name,"IDLE"))=="IDLE":continue
		room.native_game_states[name] = "PAUSED" if paused else "RUNNING"

func stop_rounds(room: Dictionary,now: int,games) -> Dictionary:
	for name in [Pieces.Banzai,Pieces.Freeze]:
		if str(room.get("native_game_states",{}).get(name,"IDLE"))=="IDLE":continue
		var result: Dictionary = await games.end_game(room,name,now)
		if result.has("error"):return result
	return {}

func stopped(room: Dictionary,name: String) -> void:
	if name not in [Pieces.Banzai,Pieces.Freeze]:return
	var leading := winner(room,name)
	if name==Pieces.Banzai:banzai.stop(room,leading)
	else:freeze.stop(room)
	var teams: Dictionary = room.native_games[name].teams
	var banzai_multi := teams.values().filter(func(team):return not team.players.is_empty()).size()>1
	for colour in teams:
		for uid in teams[colour].players:
			var member: Dictionary = teams[colour].players[uid]
			var contribution := maxi(0,int(member.score)-int(member.get("wiredScore",0)))
			if contribution==0 or name==Pieces.Banzai and not banzai_multi:continue
			award(room,int(uid),"BattleBallPlayer" if name==Pieces.Banzai else "FreezePlayer")
			if colour==leading:
				award(room,int(uid),"BattleBallWinner" if name==Pieces.Banzai else "FreezeWinner",1 if name==Pieces.Banzai else contribution)
				authority.runtime.emit_room(int(room.id),"rooms.action",{"userId":int(uid),"action":1})
	refresh_gates(room,name)

func round_full(room: Dictionary) -> void:
	if not endings.any(func(value):return is_same(value,room)):endings.append(room)

func award(room: Dictionary,uid: int,name: String,amount := 1) -> void:
	if progression==null or not progression.enabled or amount<=0 or uid<=0 or pending.size()>=4096 or progression.social.peer(uid)<=0:return
	pending.append({"roomId":int(room.id),"uid":uid,"name":name,"amount":amount})

func needs_work() -> bool:return not pending.is_empty() or not endings.is_empty()

func step() -> Dictionary:
	if not endings.is_empty():
		var room: Dictionary = endings.pop_front()
		if not running(room,Pieces.Banzai) or not is_same(authority.runtime.rooms.get(int(room.id)),room) or authority.wired==null or not authority.wired.enabled:return {}
		var host = authority.wired.runtime_host
		for timer in host.game_timers.timers.values():
			if not is_same(timer.room,room) or not timer.running:continue
			var item := cached(room,int(timer.id))
			if item.is_empty():continue
			var result: Dictionary = await host.game_timers.stop(room,item,int(clock.call()),true)
			if result.has("error"):endings.append(room)
			return result
		return {}
	if pending.is_empty():return {}
	var job: Dictionary = pending.pop_front();var db = authority.database
	if (await db.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await progression.moderation.account(int(job.uid),true,false)
	if account.has("error"):await db.rollback();return account
	var earned: Dictionary = await progression.awards.progress(int(job.uid),str(job.name),int(job.amount))
	if earned.has("error"):await db.rollback();return earned
	if (await db.commit()).has("error"):return {"error":"database_commit_uncertain"}
	await progression.publish(int(job.uid),[earned]);return {"awarded":true}
