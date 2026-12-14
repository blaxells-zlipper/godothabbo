extends RefCounted
## Freeze keeps its own lives, snowballs and power-ups on the room clock.
const Pieces = preload("res://room_game_pieces.gd")
const Geometry = preload("res://room_geometry.gd")
const Settings := {
	"hotel.freeze.points.effect":3,"hotel.freeze.points.block":1,"hotel.freeze.points.freeze":10,
	"hotel.freeze.powerup.chance":33,"hotel.freeze.powerup.max.lives":3,"hotel.freeze.powerup.max.snowballs":5,
	"hotel.freeze.powerup.protection.stack":1,"hotel.freeze.powerup.protection.time":10,
	"hotel.freeze.onfreeze.time.frozen":5,"hotel.freeze.onfreeze.loose.snowballs":5,"hotel.freeze.onfreeze.loose.explosionboost":3,
}
var host_ref: WeakRef
var host:
	get:return host_ref.get_ref()
func _init(games):host_ref = weakref(games)

func setting(key: String) -> int:
	var name := "hotel.freeze."+key
	return int(host.settings.get(name,Settings[name]))

static func player(actor: Dictionary) -> Dictionary:
	if str(actor.get("native_game_player",{}).get("game",""))!=Pieces.Freeze:return {}
	return actor.native_game_player

static func reset(member: Dictionary) -> void:
	member.merge({"lives":3,"snowballs":1,"radius":0,"protected":0,"frozen":0,"diagonal":false,"massive":false},true)

func actor_effect(room: Dictionary,actor: Dictionary) -> void:
	var member := player(actor)
	if member.is_empty():return
	var value := 39+Pieces.Colours.find(str(member.teamColor))+1
	if int(member.get("frozen",0))>0:value = 12
	elif int(member.get("protected",0))>0:value += 9
	host.effect(room,actor,value)

func status(room: Dictionary,actor: Dictionary,member: Dictionary) -> void:
	host.authority.runtime.emit_room(int(room.id),"rooms.freeze_player",{
		"userId":int(actor.id),"lives":int(member.lives),"snowballs":int(member.snowballs),
		"frozen":int(member.frozen),"protected":int(member.protected),"teamColour":str(member.teamColor),
	})

func start(room: Dictionary) -> void:
	for kind in ["freeze_block","freeze_tile","freeze_exit"]:
		for item in host.pieces(room,kind):host.publish(room,item,1 if kind=="freeze_exit" else 0)
	for actor in room.actors.values():
		var member := player(actor)
		actor.erase("p17_frozen")
		if member.is_empty():
			if not host.at_kind(room,actor.at,["freeze_tile"]).is_empty():teleport_out(room,actor)
			continue
		reset(member);actor_effect(room,actor);status(room,actor,member)
	room.freeze_cycle = int(host.mono.call())+1000

func stop(room: Dictionary) -> void:
	for kind in ["freeze_tile","freeze_exit"]:
		for item in host.pieces(room,kind):host.publish(room,item,0)
	for actor in room.actors.values():
		var member := player(actor)
		if member.is_empty():continue
		member.frozen = 0;member.protected = 0;actor.erase("p17_frozen");actor_effect(room,actor)

func teleport_out(room: Dictionary,actor: Dictionary) -> void:
	var exits: Array = host.pieces(room,"freeze_exit")
	if exits.is_empty():return
	var target: Dictionary = exits[int(host.random.call(exits.size()))]
	host.teleport(room,actor,target)

func throw_ball(room: Dictionary,actor: Dictionary,item: Dictionary) -> Dictionary:
	var member := player(actor)
	if not host.running(room,Pieces.Freeze) or member.is_empty() or int(member.get("snowballs",0))<=0 or int(member.get("frozen",0))>0:return {"error":"freeze_throw_unavailable"}
	if Pieces.kind(item)=="freeze_block":item = host.at_kind(room,Pieces.at(item),["freeze_tile"])
	elif actor.at!=Pieces.at(item):return {"error":"freeze_throw_target_invalid"}
	if item.is_empty() or not str(item.extra_data) in ["","0"]:return {"error":"freeze_throw_target_invalid"}
	var delta: Vector2i = Pieces.at(item)-actor.at
	if maxi(absi(delta.x),absi(delta.y))>1:return {"error":"freeze_throw_target_invalid"}
	var radius := 5 if member.massive else int(member.radius)
	member.massive = false;member.snowballs = int(member.snowballs)-1
	host.publish(room,item,(radius+1)*1000);status(room,actor,member)
	host.schedule(room,actor,"freeze_burst",2000,{"item":int(item.id),"radius":radius,"game":room.native_games[Pieces.Freeze],"round":int(room.native_games[Pieces.Freeze].startTime)})
	return {"backend":"godot","accepted":true,"itemId":int(item.id),"state":str(item.extra_data)}

static func affected(tiles: Dictionary,centre: Vector2i,radius: int,diagonal: bool) -> Array:
	var result := {centre:true}
	for direction in Geometry.DIRECTIONS:
		if direction.x!=0 and direction.y!=0 and not diagonal:continue
		for distance in range(1,radius+1):
			var at: Vector2i = centre+direction*distance
			if tiles.has(at) and int(tiles[at].state)!=Geometry.State.INVALID:result[at] = true
	return result.keys()

func burst(room: Dictionary,actor: Dictionary,job: Dictionary) -> void:
	var tile: Dictionary = host.cached(room,int(job.item))
	if tile.is_empty() or not is_same(room.native_games.get(Pieces.Freeze),job.game) or int(job.game.startTime)!=int(job.round) or str(room.native_game_states.get(Pieces.Freeze,"IDLE"))=="IDLE":return
	if actor.is_empty() or player(actor).is_empty():
		host.publish(room,tile,0);return
	var member := player(actor)
	member.snowballs = mini(int(member.snowballs)+1,setting("powerup.max.snowballs"))
	var origin := Pieces.at(tile);var used_diagonal := bool(member.diagonal);member.diagonal = false
	var used := []
	for at in affected(room.geometry.tiles,origin,int(job.radius),used_diagonal):
		var distance := maxi(absi(at.x-origin.x),absi(at.y-origin.y))*100
		var field: Dictionary = host.at_kind(room,at,["freeze_tile"])
		if not field.is_empty():
			host.publish(room,field,"11%03d" % distance);used.append(int(field.id))
			for other in room.actors.values().duplicate():
				if other.at!=at:continue
				var victim := player(other)
				if victim.is_empty() or int(victim.frozen)>0 or int(victim.protected)>0:continue
				var points := setting("points.freeze")
				score(room,actor,points if str(victim.teamColor)!=str(member.teamColor) else -points)
				freeze(room,other,victim)
				if int(other.id)!=int(actor.id):host.award(room,int(other.id),"EsA")
		var block: Dictionary = host.at_kind(room,at,["freeze_block"])
		if not block.is_empty() and str(block.extra_data) in ["","0"]:
			var power := 1+int(host.random.call(6)) if int(host.random.call(100))<setting("powerup.chance") else 0
			host.publish(room,block,"%d%3d" % [power+1,distance]);score(room,actor,setting("points.block"))
	if not player(actor).is_empty():status(room,actor,member)
	host.schedule(room,{},"freeze_reset",1000,{"ids":used,"round":int(job.round)})

func score(room: Dictionary,actor: Dictionary,amount: int) -> void:
	host.score(room,actor,amount)
	if amount>0:host.award(room,int(actor.id),"FreezePlayer",amount)

func freeze(room: Dictionary,actor: Dictionary,member: Dictionary) -> void:
	member.lives = int(member.lives)-1
	if int(member.lives)<=0:
		status(room,actor,member);teleport_out(room,actor);host.leave(room,actor);return
	member.frozen = setting("onfreeze.time.frozen")
	member.snowballs = maxi(1,int(member.snowballs)-setting("onfreeze.loose.snowballs"))
	member.radius = maxi(0,int(member.radius)-setting("onfreeze.loose.explosionboost"))
	actor.p17_frozen = true;actor.route.clear();actor.moving = false
	actor_effect(room,actor);status(room,actor,member)

func step_on_block(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	var member := player(actor)
	var raw := str(item.extra_data)
	if member.is_empty() or not raw.is_valid_int() or not host.running(room,Pieces.Freeze):return
	var power := floori(float(int(raw))/1000.0)
	if power<2 or power>7 or power==6 and int(member.lives)>=3:return
	host.publish(room,item,(power+10)*1000)
	score(room,actor,setting("points.effect"))
	match power:
		2:member.radius = mini(5,int(member.radius)+1)
		3:member.snowballs = mini(int(member.snowballs)+1,setting("powerup.max.snowballs"))
		4:member.diagonal = true
		5:member.diagonal = true;member.massive = true
		6:member.lives = mini(int(member.lives)+1,setting("powerup.max.lives"))
		7:
			if int(member.protected)==0 or setting("powerup.protection.stack")!=0:member.protected = int(member.protected)+setting("powerup.protection.time")
	host.award(room,int(actor.id),"FreezePowerUp");actor_effect(room,actor);status(room,actor,member)

func cycle(room: Dictionary,now: int) -> void:
	if not host.running(room,Pieces.Freeze) or now<int(room.get("freeze_cycle",0)):return
	room.freeze_cycle = now+1000
	for actor in room.actors.values():
		var member := player(actor)
		if member.is_empty() or int(member.frozen)+int(member.protected)<=0:continue
		member.frozen = maxi(0,int(member.frozen)-1);member.protected = maxi(0,int(member.protected)-1)
		if int(member.frozen)==0:actor.erase("p17_frozen")
		actor_effect(room,actor);status(room,actor,member)
