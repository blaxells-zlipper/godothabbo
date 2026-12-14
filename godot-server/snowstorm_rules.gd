extends RefCounted
## Port of the supplied SnowStorm.php simulation. Persistence and authenticated
## identity belong to the native service; maps and actions never come from peers.
const STEP := .05
const DURATION := 120.0
const MATCHMAKING := 15.0
const PREPARATION := 15.0
const REMATCH := 15.0
const MACHINE_CAPACITY := 5
const MACHINE_REFILL := 1.5
const DIRECTIONS := [Vector2i(1,0),Vector2i(-1,0),Vector2i(0,1),Vector2i(0,-1),Vector2i(1,1),Vector2i(-1,-1),Vector2i(1,-1),Vector2i(-1,1)]
var maps := {}
var draw: Callable = func(low,high):return randi_range(low,high)
var room_id: Callable = func():return Crypto.new().generate_random_bytes(6).hex_encode()

static func key(x: int,y: int) -> String:return "%d,%d" % [x,y]
static func distance(a: Array,b: Array) -> float:
	var dx := float(a[0])-float(b[0]);var dy := float(a[1])-float(b[1]);return sqrt(dx*dx+dy*dy)
static func numeric(value: Variant) -> bool:return (value is int or value is float) and is_finite(float(value))
static func integer(value: Variant) -> bool:return numeric(value) and float(value) == floor(float(value)) and absf(float(value)) <= 2147483647
static func equivalent(a: Variant,b: Variant) -> bool:
	# MySQL JSON and the native decoder may represent whole JSON numbers as
	# floats. Their numeric identity must not fabricate changed game frames.
	if numeric(a) and numeric(b):return float(a) == float(b)
	if a is Array and b is Array:
		if a.size() != b.size():return false
		for index in a.size():
			if not equivalent(a[index],b[index]):return false
		return true
	if a is Dictionary and b is Dictionary:
		if a.size() != b.size():return false
		for field in a:
			if not b.has(field) or not equivalent(a[field],b[field]):return false
		return true
	return a == b
static func valid_arena(id: String) -> bool:return id in ["havana1","havana2","havana3","havana4","havana5","havana6","havana7"]

func arena(id: String) -> Dictionary:
	if not valid_arena(id):id = "havana1"
	if maps.has(id):return maps[id]
	var map: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/snowstorm/"+id+".json"))
	map.blocked = {}
	for object in map.objects:
		if float(object.height) > 0:map.blocked[key(int(object.x),int(object.y))] = object.height
	var valid: Array = []
	for cluster in map.spawnClusters:
		var found := false
		for radius in range(int(cluster[2])+9):
			for y in range(int(cluster[1])-radius,int(cluster[1])+radius+1):
				for x in range(int(cluster[0])-radius,int(cluster[0])+radius+1):
					if walkable(map,x,y):valid.append([x,y]);found = true;break
				if found:break
			if found:break
	if valid.is_empty():return {"error":"snowstorm_map_spawn_missing"}
	var queue: Array = [valid[0]];var connected := {key(int(valid[0][0]),int(valid[0][1])):true};var index := 0
	while index < queue.size():
		var at: Array = queue[index];index += 1
		for d in DIRECTIONS.slice(0,4):
			var x := int(at[0])+int(d.x);var y := int(at[1])+int(d.y);var k := key(x,y)
			if not connected.has(k) and walkable(map,x,y):connected[k] = true;queue.append([x,y])
	valid = valid.filter(func(at):return connected.has(key(int(at[0]),int(at[1]))))
	if valid.size() == 1:
		var farthest: Array = valid[0];var far := -1.0
		for at in queue:
			var length := distance(at,valid[0])
			if length > far:far = length;farthest = at
		valid.append(farthest)
	if valid.size() < 2:return {"error":"snowstorm_map_spawn_missing"}
	var pair: Array = valid.slice(0,2);var far := -1.0
	for a in valid:
		for b in valid:
			var length := distance(a,b)
			if length > far:far = length;pair = [a,b]
	map.spawns = pair;maps[id] = map
	return map

static func walkable(map: Dictionary,x: int,y: int) -> bool:
	return x >= 0 and y >= 0 and x < int(map.width) and y < int(map.height) and str(map.tiles[y][x]) not in ["x","w"] and not map.blocked.has(key(x,y))

static func path(map: Dictionary,sx: int,sy: int,tx: int,ty: int) -> Array:
	if not walkable(map,tx,ty):return []
	var start := Vector2i(sx,sy);var target := Vector2i(tx,ty);var queue := [start];var came := {start:null};var index := 0
	while index < queue.size():
		var at: Vector2i = queue[index];index += 1
		if at == target:break
		for delta in DIRECTIONS:
			var next: Vector2i = at+delta
			if delta.x != 0 and delta.y != 0 and (not walkable(map,at.x+delta.x,at.y) or not walkable(map,at.x,at.y+delta.y)):continue
			if not came.has(next) and walkable(map,next.x,next.y):came[next] = at;queue.append(next)
	if not came.has(target):return []
	var route: Array = [];var cursor := target
	while cursor != start:route.append([cursor.x,cursor.y]);cursor = came[cursor]
	route.reverse();return route

func movement_path(map: Dictionary,room: Dictionary,id: String,tx: int,ty: int,now: float) -> Array:
	map = map.duplicate(true)
	var player: Dictionary = room.players[id]
	for other_id in room.players:
		var other: Dictionary = room.players[other_id]
		if str(other_id) != id and float(other.stun) <= now:map.blocked[key(roundi(float(other.x)),roundi(float(other.y)))] = 1
	var targets: Array = [[tx,ty]]
	if not walkable(map,tx,ty):
		if not walkable(arena(str(room.arena)),tx,ty):return []
		targets = []
		for d in DIRECTIONS:
			if walkable(map,tx+d.x,ty+d.y):targets.append([tx+d.x,ty+d.y])
		# Stable insertion ordering reproduces PHP8's stable usort for ties.
		for index in range(1,targets.size()):
			var at: Array = targets[index];var cursor := index
			while cursor > 0 and distance(at,[player.x,player.y]) < distance(targets[cursor-1],[player.x,player.y]):targets[cursor] = targets[cursor-1];cursor -= 1
			targets[cursor] = at
	for at in targets:
		var route := path(map,roundi(float(player.x)),roundi(float(player.y)),int(at[0]),int(at[1]))
		if not route.is_empty():return route
	return []

func player(user: Dictionary,team: int,map_id: String,now: float,bot: bool,offset := 0) -> Dictionary:
	var map := arena(map_id);var spawn: Array = map.spawns[team];var candidates: Array = []
	for radius in 5:
		for dy in range(-radius,radius+1):
			for dx in range(-radius,radius+1):
				if maxi(absi(dx),absi(dy)) == radius and walkable(map,int(spawn[0])+dx,int(spawn[1])+dy):candidates.append([int(spawn[0])+dx,int(spawn[1])+dy])
	var at: Array = candidates[posmod(offset,candidates.size())]
	return {"id":user.id,"name":str(user.name).substr(0,32),"figure":str(user.figure).substr(0,300),"team":team,"x":float(at[0]),"y":float(at[1]),"direction":6 if team else 2,"hp":5,"ammo":5,"score":0,"hits":0,"knockdowns":0,"path":[],"stun":0,"immune":now+3,"making":0,"lastThrow":0,"lastHit":0,"walking":false,"seen":now,"seq":0,"bot":bot,"think":now}

func new_room(map_id: String,practice: bool,now: float) -> Dictionary:
	return {"id":str(room_id.call()),"arena":map_id,"practice":practice,"status":"waiting","matchEnds":now+MATCHMAKING,"prepareEnds":0,"starts":0,"ends":0,"tick":now,"players":{},"balls":[],"score":[0,0],"recorded":false,"serial":0,"machines":{},"objectHits":{}}

func add_bots(room: Dictionary,now: float) -> void:
	var figures := ["hr-100-42.hd-180-1","hr-165-45.hd-180-2","hr-115-31.hd-180-3"]
	for i in range(1,4):room.players["bot"+str(i)] = player({"id":"bot"+str(i),"name":"Bot de práctica "+str(i),"figure":figures[i-1]},0 if i == 3 else 1,str(room.arena),now,true,i)

func prepare_round(room: Dictionary,now: float) -> void:
	room.status = "preparing";room.prepareEnds = now+PREPARATION
	var winner := int(draw.call(1,7));room.arena = "havana"+str(winner)
	room.roulette = {"started":now,"stops":float(room.prepareEnds)-2,"winner":winner,"turns":int(draw.call(4,6))}

func position_round(room: Dictionary,now: float) -> void:
	room.machines = {}
	for object in arena(str(room.arena)).objects:
		if str(object.asset) == "machine":room.machines[key(int(object.x),int(object.y))] = {"x":int(object.x),"y":int(object.y),"stock":MACHINE_CAPACITY,"next":null}
	var counts := [0,0]
	for id in room.players:
		var old: Dictionary = room.players[id];var team := int(old.team)
		var current := player(old,team,str(room.arena),now,bool(old.bot),int(counts[team]));counts[team] += 1
		current.seen = old.seen;current.seq = old.seq;current.careerScore = int(old.get("careerScore",0));current.immune = float(room.starts)+3;room.players[id] = current

static func direction(x: float,y: float) -> int:return posmod(roundi(atan2(y,x)/(PI/4))+10,8)

func launch(room: Dictionary,id: String,x: int,y: int,lob: int,now: float) -> void:
	var p: Dictionary = room.players[id];var length := distance([x,y],[p.x,p.y])
	if int(p.ammo) <= 0 or now-float(p.lastThrow) < .25 or length < .4 or length > (31 if lob == 2 else 19 if lob else 14):return
	p.ammo -= 1;p.lastThrow = now;p.path = [];p.walking = false;p.direction = direction(x-float(p.x),y-float(p.y))
	var duration := length/(8.0 if lob == 2 else 10.0 if lob else 13.0);room.serial += 1
	room.balls.append({"id":int(room.serial),"owner":id,"seq":int(p.seq),"team":int(p.team),"sx":float(p.x),"sy":float(p.y),"tx":x,"ty":y,"x":float(p.x),"y":float(p.y),"start":now,"end":now+duration,"lob":lob,"z":0})

func begin_pickup(room: Dictionary,p: Dictionary,now: float,automatic := false) -> bool:
	if int(p.ammo) >= 5 or float(p.making) > now or float(p.stun) > now:return false
	for machine in room.machines.values():
		if distance([p.x,p.y],[machine.x,float(machine.y)+1]) >= (.4 if automatic else 1.6):continue
		if int(machine.stock) <= 0:return false
		machine.stock -= 1
		if machine.get("next") == null:machine.next = now+MACHINE_REFILL
		p.making = now+.25;p.makingSource = "machine";return true
	if automatic:return false
	p.making = now+1;p.makingSource = "ground";return true

static func stop_visible(p: Dictionary,input: Dictionary,now: float) -> void:
	var x: Variant = input.get("px");var y: Variant = input.get("py")
	if not numeric(x) or not numeric(y):return
	var valid := distance([x,y],[p.x,p.y]) < .025;var trail: Array = p.get("trail",[])
	for index in range(1,trail.size()):
		if valid:break
		var a: Array = trail[index-1];var b: Array = trail[index]
		if float(a[0]) < now-2:continue
		var dx := float(b[1])-float(a[1]);var dy := float(b[2])-float(a[2]);var length := dx*dx+dy*dy
		var fraction := clampf(((float(x)-float(a[1]))*dx+(float(y)-float(a[2]))*dy)/length,0,1) if length > 0 else 0.0
		valid = distance([x,y],[float(a[1])+dx*fraction,float(a[2])+dy*fraction]) < .025
	if valid:p.x = float(x);p.y = float(y);p.trail = [[now,float(x),float(y)]];p.walking = false

func advance(room: Dictionary,now: float) -> void:
	if room.status == "ended":return
	if room.status == "waiting":
		if not room.has("matchEnds"):room.matchEnds = now+MATCHMAKING
		if room.players.size() >= 2 and now >= float(room.matchEnds):prepare_round(room,now)
	if room.status == "preparing" and not room.has("roulette"):
		var winner := int(draw.call(1,7));room.arena = "havana"+str(winner);room.roulette = {"started":now,"stops":maxf(now,float(room.prepareEnds)-2),"winner":winner,"turns":4}
	if room.status == "preparing" and now >= float(room.prepareEnds):
		if room.players.size() < 2:room.status = "waiting";room.matchEnds = now+MATCHMAKING
		else:room.status = "countdown";room.starts = now+4;room.ends = float(room.starts)+DURATION;position_round(room,now)
	if room.status == "countdown" and now >= float(room.starts):room.status = "playing";room.tick = room.starts
	if room.status != "playing":room.tick = now;return
	if not room.has("splashes"):room.splashes = []
	var map := arena(str(room.arena));var until := minf(now,float(room.ends))
	if until-float(room.tick) > 20:room.tick = until-20
	while float(room.tick)+STEP <= until+.00001:
		room.tick = float(room.tick)+STEP;var t := float(room.tick)
		room.splashes = room.splashes.filter(func(splash):return float(splash.at)+.5 > t)
		for machine in room.machines.values():
			if int(machine.stock) >= MACHINE_CAPACITY:machine.stock = MACHINE_CAPACITY;machine.next = null;continue
			if machine.get("next") == null:machine.next = t+MACHINE_REFILL
			if float(machine.next) <= t+.000001:machine.stock += 1;machine.next = null if int(machine.stock) >= MACHINE_CAPACITY else float(machine.next)+MACHINE_REFILL
		for id in room.players:
			var p: Dictionary = room.players[id]
			if not p.has("trail"):p.trail = [[t-STEP,p.x,p.y]]
			p.trail = p.trail.filter(func(point):return float(point[0]) >= t-2.5);p.trail.append([t,p.x,p.y]);p.walking = false
			if float(p.stun) > t:continue
			if float(p.making) > 0 and float(p.making) <= t:p.ammo = mini(5,int(p.ammo)+1);p.making = 0;p.erase("makingSource")
			if float(p.making) > t:continue
			if int(p.hp) <= 0:p.hp = 5;p.immune = t+3
			if p.bot and float(p.think) <= t:
				p.think = t+.5;var enemy := {};var nearest := INF
				for other in room.players.values():
					if int(other.team) == int(p.team) or float(other.stun) > t:continue
					var length := distance([other.x,other.y],[p.x,p.y])
					if length < nearest:enemy = other;nearest = length
				if int(p.ammo) == 0:begin_pickup(room,p,t);p.path = []
				elif not enemy.is_empty() and nearest < 10:launch(room,str(id),roundi(float(enemy.x)),roundi(float(enemy.y)),1,t)
				elif not enemy.is_empty():p.path = path(map,roundi(float(p.x)),roundi(float(p.y)),roundi(float(enemy.x)),roundi(float(enemy.y)))
			if not p.path.is_empty():
				p.walking = true;var at: Array = p.path[0];var dx := float(at[0])-float(p.x);var dy := float(at[1])-float(p.y);var length := sqrt(dx*dx+dy*dy);var step := 3.34*STEP
				p.direction = direction(dx,dy)
				var x := float(at[0]) if length <= step else float(p.x)+dx/length*step;var y := float(at[1]) if length <= step else float(p.y)+dy/length*step;var occupied := false
				for other_id in room.players:
					var other: Dictionary = room.players[other_id]
					if str(other_id) != str(id) and float(other.stun) <= t and distance([x,y],[other.x,other.y]) < .62:occupied = true;break
				if not occupied:
					p.x = x;p.y = y;p.trail.append([t,x,y])
					if length <= step:p.path.pop_front()
				else:
					p.walking = false
					if not p.bot and t-float(p.get("reroute",0)) > .25:p.reroute = t;p.path = movement_path(map,room,str(id),int(p.path[-1][0]),int(p.path[-1][1]),t)
			if p.path.is_empty() and float(p.making) == 0 and int(p.ammo) < 5:begin_pickup(room,p,t,true)
		var remaining: Array = []
		for ball in room.balls:
			var fraction := clampf((t-float(ball.start))/(float(ball.end)-float(ball.start)),0,1)
			ball.x = float(ball.sx)+(float(ball.tx)-float(ball.sx))*fraction;ball.y = float(ball.sy)+(float(ball.ty)-float(ball.sy))*fraction
			ball.z = (6.0 if int(ball.lob) == 2 else 4.0 if int(ball.lob) else .6)*sin(PI*fraction)
			var bx := roundi(float(ball.x));var by := roundi(float(ball.y));var blocked := float(map.blocked.get(key(bx,by),0))
			if fraction > .12 and blocked > 0 and float(ball.z) < blocked:
				room.objectHits[key(bx,by)] = {"at":t,"count":mini(3,int(room.objectHits.get(key(bx,by),{}).get("count",0))+1)}
				room.splashes.append({"id":ball.id,"x":ball.x,"y":ball.y,"z":ball.z,"at":t});continue
			var hit := false
			for p in room.players.values():
				if int(p.team) == int(ball.team) or float(p.stun) > t or float(p.immune) > t or float(ball.z) > 1.6:continue
				if distance([p.x,p.y],[ball.x,ball.y]) >= .65:continue
				p.hp -= 1;p.lastHit = t;var points := 1+(5 if int(p.hp) <= 0 else 0);room.score[int(ball.team)] += points
				var incoming := direction(float(ball.sx)-float(p.x),float(ball.sy)-float(p.y));var difference := absi(incoming-int(p.direction));p.fallBack = mini(difference,8-difference) > 2
				room.splashes.append({"id":ball.id,"x":p.x,"y":p.y,"z":1,"at":t})
				if room.players.has(str(ball.owner)):
					var owner: Dictionary = room.players[str(ball.owner)];owner.score += points;owner.hits += 1
					if int(p.hp) <= 0:owner.knockdowns += 1
				if int(p.hp) <= 0:p.stun = t+5;p.path = [];p.making = 0
				else:p.immune = t+.2
				hit = true;break
			if hit:continue
			if fraction >= 1:room.splashes.append({"id":ball.id,"x":ball.x,"y":ball.y,"z":0,"at":t})
			else:remaining.append(ball)
		room.balls = remaining
	if now >= float(room.ends):room.status = "ended";room.balls = []

func request(state: Dictionary,user: Dictionary,input: Dictionary,now: float) -> Dictionary:
	var uid := str(int(user.id));var action := str(input.get("action","state"))
	if action not in ["state","join","practice","vote","rematch","move","throw","make","leave"]:return {"error":"snowstorm_invalid_action"}
	for id in state.rooms.keys():
		var room: Dictionary = state.rooms[id]
		for player_id in room.players.keys():
			var p: Dictionary = room.players[player_id]
			if not p.bot and now-float(p.seen) > 18:room.players.erase(player_id)
		advance(room,now)
		if room.status == "ended" and not room.recorded:
			if not room.practice:
				for player_id in room.players:
					var p: Dictionary = room.players[player_id];var previous: Dictionary = state.leaders.get(str(player_id),{"score":0,"games":0})
					state.leaders[str(player_id)] = {"name":p.name,"score":int(previous.score)+int(p.score),"games":int(previous.games)+1}
			room.recorded = true
			if state.leaders.size() > 500:
				var ordered: Array = state.leaders.keys();ordered.sort_custom(func(a,b):return int(state.leaders[a].score) > int(state.leaders[b].score))
				for removed in ordered.slice(500):state.leaders.erase(removed)
		if not room.players.values().any(func(p):return not p.bot) or room.status == "ended" and now-float(room.ends) > 35:state.rooms.erase(id)
	for id in state.rooms.keys():
		var old: Dictionary = state.rooms[id]
		if old.status != "ended" or old.get("rematchProcessed",false) or now < float(old.ends)+REMATCH:continue
		old.rematchProcessed = true
		var ready: Array = old.players.keys().filter(func(player_id):return not old.players[player_id].bot and old.players[player_id].get("rematch",false))
		if ready.is_empty() or state.rooms.size() >= 32:continue
		var next := new_room(str(old.arena),bool(old.practice),now);var counts := [0,0]
		for player_id in ready:
			var p: Dictionary = old.players[player_id];var team := 0 if int(counts[0]) <= int(counts[1]) else 1
			next.players[player_id] = player(p,team,str(next.arena),now,false,int(counts[team]));counts[team] += 1
			next.players[player_id].careerScore = int(state.leaders.get(str(player_id),{}).get("score",0));old.players.erase(player_id)
		if next.practice:add_bots(next,now)
		if next.players.size() >= 2:prepare_round(next,now)
		state.rooms[str(next.id)] = next
	var current := ""
	for id in state.rooms:
		if state.rooms[id].players.has(uid):current = str(id);break
	if not current.is_empty():state.rooms[current].players[uid].seen = now
	if action == "leave" and not current.is_empty():state.rooms[current].players.erase(uid);current = ""
	if action in ["join","practice"]:
		if not current.is_empty() and state.rooms[current].status == "ended":state.rooms[current].players.erase(uid);current = ""
		if current.is_empty():
			var map_id := str(input.get("arena","havana1"));map_id = map_id if valid_arena(map_id) else "havana1";var practice := action == "practice"
			if not practice:
				for id in state.rooms:
					var room: Dictionary = state.rooms[id]
					if not room.practice and room.status == "waiting" and room.players.size() < 10:current = str(id);break
			if current.is_empty():
				if state.rooms.size() >= 32:return {"error":"snowstorm_arenas_full"}
				var created := new_room(map_id,practice,now);current = str(created.id);state.rooms[current] = created
			var room: Dictionary = state.rooms[current];var counts := [0,0]
			for p in room.players.values():counts[int(p.team)] += 1
			var team := 0 if int(counts[0]) <= int(counts[1]) else 1
			room.players[uid] = player(user,team,str(room.arena),now,false,int(counts[team]));room.players[uid].careerScore = int(state.leaders.get(uid,{}).get("score",0))
			if practice:add_bots(room,now)
	if not current.is_empty():
		var room: Dictionary = state.rooms[current];advance(room,now);var p: Dictionary = room.players[uid]
		if action == "vote" and room.status == "preparing" and not valid_arena(str(input.get("arena",""))):return {"error":"snowstorm_invalid_map"}
		if action == "rematch" and room.status == "ended" and now < float(room.ends)+REMATCH:p.rematch = true
		if action in ["move","throw","make"] and room.status == "playing":
			if not integer(input.get("seq")) or int(input.seq) < 1:return {"error":"snowstorm_invalid_sequence"}
			if int(input.seq) > int(p.seq):
				p.seq = int(input.seq)
				if float(p.stun) <= now and float(p.making) <= now:
					var map := arena(str(room.arena))
					if action == "make" and int(p.ammo) < 5:stop_visible(p,input,now);p.path = [];p.walking = false;begin_pickup(room,p,now)
					if action in ["move","throw"]:
						if not integer(input.get("x")) or not integer(input.get("y")) or int(input.x) < 0 or int(input.y) < 0 or int(input.x) >= int(map.width) or int(input.y) >= int(map.height):return {"error":"snowstorm_invalid_destination"}
						if action == "move":p.path = movement_path(map,room,uid,int(input.x),int(input.y),now)
						else:
							if int(p.ammo) > 0 and now-float(p.lastThrow) >= .25:stop_visible(p,input,now)
							launch(room,uid,int(input.x),int(input.y),clampi(int(input.get("lob",0)),0,2),now)
	var leaders: Array = state.leaders.values();leaders.sort_custom(func(a,b):return int(a.score) > int(b.score))
	var result := {"now":now,"me":int(user.id),"leaders":leaders.slice(0,10),"room":null}
	if not current.is_empty():
		var room: Dictionary = state.rooms[current].duplicate(true)
		for player_id in room.players:
			var p: Dictionary = room.players[player_id]
			if str(player_id) == uid:p.route = p.path.slice(0,32)
			for field in ["path","seen","think","reroute"]:p.erase(field)
		room.players = room.players.values();room.erase("recorded");room.erase("serial")
		if str(input.get("map","")) != str(room.arena):room.map = arena(str(room.arena)).duplicate(true);room.map.erase("blocked");room.map.erase("spawns")
		result.room = room
	return result
