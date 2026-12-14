extends RefCounted
## Supplied BattleBall.php rules. Banzai/Freeze/football are separate games.
const STEP := .5
const TICK := .05
const DURATION := 120.0
const QUEUE := 15.0
const PREPARE := 8.0
const CAPACITY := 8
const DIRS := [Vector2i(0,-1),Vector2i(1,-1),Vector2i(1,0),Vector2i(1,1),Vector2i(0,1),Vector2i(-1,1),Vector2i(-1,0),Vector2i(-1,-1)]
const Numbers = preload("res://snowstorm_rules.gd")
var maps := {}
var draw: Callable = func(low,high):return randi_range(low,high)
var room_id: Callable = func():return Crypto.new().generate_random_bytes(8).hex_encode()

static func key(x: int,y: int) -> String:return "%d,%d" % [x,y]
static func identity(value: Variant) -> String:return str(int(value)) if Numbers.numeric(value) else str(value)
func map(id: int) -> Dictionary:
	if id < 1 or id > 5:return {"error":"battleball_invalid_map"}
	if not maps.has(id):maps[id] = JSON.parse_string(FileAccess.get_file_as_string("res://data/battleball/"+str(id)+".json"))
	return maps[id]
static func walkable(arena: Dictionary,x: int,y: int) -> bool:
	return x >= 0 and y >= 0 and x < int(arena.width) and y < int(arena.height) and (str(arena.heightmap[y][x]) in "0123456789" or str(arena.mask[y][x]) == "1")
static func height(arena: Dictionary,x: int,y: int) -> int:
	if y < 0 or x < 0 or y >= arena.heightmap.size() or x >= str(arena.heightmap[y]).length():return 0
	return int(str(arena.heightmap[y][x]))
static func path(arena: Dictionary,sx: int,sy: int,tx: int,ty: int,occupied := {}) -> Array:
	if not walkable(arena,tx,ty) or occupied.has(key(tx,ty)):return []
	var start := Vector2i(sx,sy);var target := Vector2i(tx,ty);var queue := [start];var came := {start:null};var index := 0
	while index < queue.size() and not came.has(target):
		var at: Vector2i = queue[index];index += 1;var directions := DIRS.duplicate()
		# PHP8 stable usort keeps the original DIRS ordering for equal costs.
		for i in range(1,directions.size()):
			var d: Vector2i = directions[i];var cursor := i
			while cursor > 0 and (target-at-d).length_squared() < (target-at-directions[cursor-1]).length_squared():directions[cursor] = directions[cursor-1];cursor -= 1
			directions[cursor] = d
		for d in directions:
			var next: Vector2i = at+d
			if came.has(next) or not walkable(arena,next.x,next.y) or occupied.has(key(next.x,next.y)):continue
			if d.x != 0 and d.y != 0 and (not walkable(arena,at.x+d.x,at.y) or not walkable(arena,at.x,at.y+d.y)):continue
			if height(arena,next.x,next.y)-height(arena,at.x,at.y) > 1:continue
			came[next] = at;queue.append(next)
	if not came.has(target):return []
	var result: Array = [];var cursor := target
	while cursor != start:result.append([cursor.x,cursor.y]);cursor = came[cursor]
	result.reverse();return result

func shuffled(input: Array) -> Array:
	var result := input.duplicate()
	for index in range(result.size()-1,0,-1):
		var other := int(draw.call(0,index));var value: Variant = result[index];result[index] = result[other];result[other] = value
	return result
static func player(user: Dictionary,team: int,bot: bool,now: float) -> Dictionary:
	return {"id":user.id,"name":str(user.name).substr(0,32),"figure":str(user.figure),"team":team,"bot":bot,"seen":now,"x":0,"y":0,"direction":2,"path":[],"goal":null,"trail":[],"effect":"normal","until":0,"by":null,"power":0,"score":0,"seq":0,"vote":0,"think":0}
static func occupied(room: Dictionary,exclude: String) -> Dictionary:
	var out := {}
	for id in room.players:
		if str(id) == exclude:continue
		var p: Dictionary = room.players[id];out[key(int(p.x),int(p.y))] = true
		if p.has("motion"):out[key(int(p.motion.to[0]),int(p.motion.to[1]))] = true
	return out
func plan_motion(room: Dictionary,id: String,now: float) -> void:
	var p: Dictionary = room.players[id]
	if p.has("motion") or p.path.is_empty() or p.effect in ["stun","broken","flying"]:return
	var taken := occupied(room,id);var next: Array = p.path[0]
	if taken.has(key(int(next[0]),int(next[1]))):
		p.path = path(map(int(room.mapId)),int(p.x),int(p.y),int(p.goal[0]),int(p.goal[1]),taken) if p.goal != null else []
		if p.path.is_empty():return
		next = p.path[0]
	p.motion = {"from":[p.x,p.y],"to":next,"started":now,"ends":float(room.starts)+ceil((now+STEP-float(room.starts)-.000001)/TICK)*TICK}
func start(room: Dictionary,now: float) -> void:
	var arena := map(int(room.mapId));room.tiles = {};room.powers = {};room.pins = {};room.effects = [];room.score = [0,0];room.recorded = false
	for y in int(arena.height):
		for x in int(arena.width):
			if str(arena.mask[y][x]) == "1":room.tiles[key(x,y)] = {"x":x,"y":y,"color":-1,"stage":0,"refs":[]}
	var counts := [0,0]
	for id in room.players:
		var p: Dictionary = room.players[id];var team := int(p.team);var spawns: Array = arena.spawns.filter(func(s):return int(s[3]) == team);var at: Array = spawns[int(counts[team])%spawns.size()];counts[team] += 1
		p.x = int(at[0]);p.y = int(at[1]);p.direction = int(at[2]);p.path = [];p.erase("motion");p.erase("flight");p.trail = [[now,p.x,p.y]];p.effect = "normal";p.score = 0;p.power = 0;land(room,str(id),int(p.x),int(p.y))
	room.status = "countdown";room.starts = now+3;room.ends = float(room.starts)+DURATION;room.tick = room.starts;room.nextPower = float(room.starts)+2
	scores(room);room.frames = [];capture(room,float(room.starts))

static func paint(tile: Dictionary,team: int,uid: String,stage: int) -> void:
	var old := int(tile.color)
	if old != team:tile.refs = []
	var points := int([0,2,6,10,14][stage])+(2 if old >= 0 and old != team else 0)
	tile.color = team;tile.stage = stage
	if points > 0:tile.refs.append([team,uid,points])
func land(room: Dictionary,id: String,x: int,y: int) -> void:
	var k := key(x,y)
	if not room.tiles.has(k):return
	var p: Dictionary = room.players[id];var tile: Dictionary = room.tiles[k]
	if p.effect == "drill":tile.color = -1;tile.stage = 0;tile.refs = [];return
	if int(tile.stage) == 4:return
	var source: Dictionary = room.players.get(str(p.by),p) if p.effect == "harlequin" else p
	var team := int(source.team);var uid := identity(source.id)
	var stage := 4 if p.effect == "spring" else mini(4,int(tile.stage)+1) if int(tile.color) == team else 1 if int(room.mapId) == 5 else 2
	if p.effect == "spring":tile.refs = []
	paint(tile,team,uid,stage)
	if stage == 4:fill(room,team,uid,x,y)
func fill(room: Dictionary,team: int,uid: String,x: int,y: int) -> void:
	var visited := {}
	for delta in DIRS:
		var begin := key(x+delta.x,y+delta.y)
		if visited.has(begin) or not room.tiles.has(begin):continue
		var region := {};var queue := [begin];var bounded := true;var index := 0
		while index < queue.size():
			var k: String = queue[index];index += 1
			if region.has(k):continue
			var tile: Dictionary = room.tiles[k]
			if int(tile.color) == team and int(tile.stage) == 4:continue
			region[k] = true;visited[k] = true
			for d in DIRS:
				var neighbor := key(int(tile.x)+d.x,int(tile.y)+d.y)
				if not room.tiles.has(neighbor):bounded = false;continue
				var other: Dictionary = room.tiles[neighbor]
				if (int(other.color) != team or int(other.stage) != 4) and not region.has(neighbor):queue.append(neighbor)
		if bounded:
			for k in region:paint(room.tiles[k],team,uid,4)
static func scores(room: Dictionary) -> void:
	room.score = [0,0]
	for p in room.players.values():p.score = 0
	for tile in room.tiles.values():
		for reference in tile.refs:
			room.score[int(reference[0])] += int(reference[2])
			if room.players.has(str(reference[1])):room.players[str(reference[1])].score += int(reference[2])
static func effect(p: Dictionary,kind: String,until: float,by: Variant = null) -> void:
	p.effect = kind;p.until = until;p.by = by
	if kind in ["stun","broken","flying"]:p.path = [];p.erase("motion")
static func displace(room: Dictionary,id: String,x: int,y: int,now: float) -> bool:
	if not room.tiles.has(key(x,y)) or occupied(room,id).has(key(x,y)):return false
	var p: Dictionary = room.players[id];p.x = x;p.y = y;p.path = [];p.erase("motion");p.trail.append([now,x,y]);return true
func power(room: Dictionary,id: String,type: int,now: float) -> void:
	if type == 9:type = int(draw.call(1,8))
	var p: Dictionary = room.players[id].duplicate(true);room.players[id].power = 0
	var source: Dictionary = room.players.get(str(p.by),p) if p.effect == "harlequin" else p
	var team := int(source.team);var uid := identity(source.id)
	room.effects.append({"x":p.x,"y":p.y,"type":type,"until":now+1,"direction":p.direction})
	if type in [2,8]:effect(room.players[id],"spring" if type == 2 else "drill",now+10);return
	if type == 6:
		for v in room.players.values():
			if int(v.team) != int(p.team) and v.effect == "normal":effect(v,"harlequin",now+10,id)
		return
	if type == 5:
		var d: Vector2i = DIRS[int(p.direction)];var cx := int(p.x)+d.x*6;var cy := int(p.y)+d.y*6
		var candidates := shuffled(room.tiles.values().filter(func(v):return Numbers.distance([v.x,v.y],[cx,cy]) <= 3 and (int(v.x) != int(p.x) or int(v.y) != int(p.y))))
		for v in candidates.slice(0,int(draw.call(8,15))):room.serial += 1;room.pins[str(int(room.serial))] = {"id":int(room.serial),"x":v.x,"y":v.y,"until":now+14}
		return
	var selected: Array = []
	if type in [1,7]:
		for k in room.tiles:
			var tile: Dictionary = room.tiles[k]
			if Numbers.distance([tile.x,tile.y],[p.x,p.y]) <= (5 if type == 1 else 3):selected.append(k)
	if type in [3,4]:
		var d: Vector2i = DIRS[int(p.direction)];var x := int(p.x);var y := int(p.y)
		while room.tiles.has(key(x+d.x,y+d.y)):
			x += d.x;y += d.y;selected.append(key(x,y))
			if type == 4:
				for other in room.players:
					if str(other) == id or int(room.players[other].x) != x or int(room.players[other].y) != y:continue
					for side in [2,-2]:
						var sideways: Vector2i = DIRS[posmod(int(p.direction)+side,8)]
						if displace(room,str(other),x+sideways.x,y+sideways.y,now):break
					effect(room.players[other],"stun",now+5)
		if type == 4 and not selected.is_empty():
			var taken := occupied(room,id);var landing := ""
			for k in selected:
				if not taken.has(k):landing = str(k)
			if not landing.is_empty():
				var v: Dictionary = room.players[id];var at := landing.split(",");x = int(at[0]);y = int(at[1]);v.flight = {"from":[v.x,v.y],"to":[x,y],"started":now,"ends":now+.8};v.x = x;v.y = y;v.trail.append([now,x,y,"cannon"]);effect(v,"flying",now+.8);v.cannonStun = now+.8
	for k in selected:
		var tile: Dictionary = room.tiles[k]
		if type == 7:tile.color = -1;tile.stage = 0;tile.refs = [];continue
		if int(tile.stage) == 4:continue
		var stage := 4 if type == 4 else maxi(2,mini(4,int(tile.stage)+1)) if int(tile.color) == team else 2
		paint(tile,team,uid,stage)
		if stage == 4:fill(room,team,uid,int(tile.x),int(tile.y))
	if type == 7:
		for other in room.players:
			var v: Dictionary = room.players[other].duplicate(true)
			if Numbers.distance([v.x,v.y],[p.x,p.y]) > 7:continue
			if str(other) != id:displace(room,str(other),int(v.x)+signi(int(v.x)-int(p.x)),int(v.y)+signi(int(v.y)-int(p.y)),now)
			effect(room.players[other],"stun",now+5)
	scores(room)

static func capture(room: Dictionary,at: float) -> void:
	var people: Array = room.players.values().duplicate(true)
	for p in people:
		for field in ["path","goal","think","seen","trail"]:p.erase(field)
	var frame := {"at":at,"players":people,"tiles":room.tiles.values().map(func(v):return [v.x,v.y,v.color,v.stage]),"powers":room.powers.values().duplicate(true),"pins":room.pins.values().duplicate(true),"effects":room.effects.duplicate(true),"score":room.score.duplicate()}
	if not room.get("frames",[]).is_empty():
		var previous: Dictionary = room.frames[-1].duplicate();previous.erase("at");var compared := frame.duplicate();compared.erase("at")
		if Numbers.equivalent(previous,compared):return
	if not room.has("frames"):room.frames = []
	room.frames.append(frame);room.frames = room.frames.slice(-12)
func bot(room: Dictionary,id: String,now: float) -> void:
	var p: Dictionary = room.players[id].duplicate(true)
	if int(p.power) > 0:power(room,id,int(p.power),now)
	room.players[id].power = 0;var targets: Array = []
	for v in room.powers.values():targets.append({"x":v.x,"y":v.y,"priority":-12})
	for v in room.tiles.values():
		if int(v.stage) < 4:targets.append({"x":v.x,"y":v.y,"priority":-3 if int(v.color) == int(p.team) else 0})
	var taken := occupied(room,id);targets = shuffled(targets)
	# Preserve shuffled order on equal priority/distance.
	for index in range(1,targets.size()):
		var v: Dictionary = targets[index];var value := Numbers.distance([v.x,v.y],[p.x,p.y])+float(v.priority);var cursor := index
		while cursor > 0 and value < Numbers.distance([targets[cursor-1].x,targets[cursor-1].y],[p.x,p.y])+float(targets[cursor-1].priority):targets[cursor] = targets[cursor-1];cursor -= 1
		targets[cursor] = v
	for v in targets.slice(0,18):
		if int(v.x) == int(p.x) and int(v.y) == int(p.y):continue
		var route := path(map(int(room.mapId)),int(p.x),int(p.y),int(v.x),int(v.y),taken)
		if not route.is_empty():room.players[id].path = route;room.players[id].goal = [v.x,v.y];return
	room.players[id].path = []

func advance(room: Dictionary,now: float) -> void:
	var teams := {}
	for p in room.players.values():teams[int(p.team)] = true
	if room.status == "waiting" and now >= float(room.deadline) and teams.size() > 1:
		room.status = "preparing";room.deadline = now+PREPARE;room.mapId = int(draw.call(1,5));room.roulette = {"started":now,"stops":float(room.deadline)-2,"winner":int(room.mapId),"turns":int(draw.call(4,6))}
	if room.status == "preparing" and now >= float(room.deadline):
		if teams.size() < 2:room.status = "waiting";room.deadline = now+QUEUE;room.erase("roulette")
		else:start(room,now)
	if room.status == "countdown" and now >= float(room.starts):room.status = "playing"
	if room.status != "playing":return
	var until := minf(now,float(room.ends));var arena := map(int(room.mapId));var tick_no := roundi((float(room.tick)-float(room.starts))/TICK)
	while float(room.starts)+(tick_no+1)*TICK <= until+.000001:
		tick_no += 1;room.tick = float(room.starts)+tick_no*TICK;var t := float(room.tick)
		room.effects = room.effects.filter(func(e):return float(e.until) > t)
		for k in room.pins.keys():
			if float(room.pins[k].until) <= t:room.pins.erase(k)
		for k in room.powers.keys():
			if float(room.powers[k].until) <= t:room.powers.erase(k)
		for id in room.players:
			var p: Dictionary = room.players[id]
			if p.has("cannonStun") and float(p.cannonStun) <= t:p.erase("cannonStun");effect(p,"stun",t+5)
			if p.effect != "normal" and float(p.until) <= t:p.effect = "normal";p.by = null
			if p.effect in ["stun","broken","flying"]:p.path = [];p.erase("motion");continue
			if p.has("motion") and float(p.motion.ends) <= t+.000001:
				var at: Array = p.motion.to;p.erase("motion");var x := int(at[0]);var y := int(at[1])
				if occupied(room,str(id)).has(key(x,y)):p.path = path(arena,int(p.x),int(p.y),int(p.goal[0]),int(p.goal[1]),occupied(room,str(id))) if p.goal != null else []
				else:
					p.path.pop_front();var delta := Vector2i(x-int(p.x),y-int(p.y));p.direction = maxi(0,DIRS.find(delta));p.x = x;p.y = y;p.trail.append([t,x,y]);p.trail = p.trail.slice(-24)
					for k in room.powers.keys():
						var object: Dictionary = room.powers[k]
						if int(p.power) == 0 and int(object.x) == x and int(object.y) == y:p.power = int(draw.call(1,8)) if int(object.type) == 9 else int(object.type);room.powers.erase(k);break
					var hit := false
					for k in room.pins.keys():
						var pin: Dictionary = room.pins[k]
						if int(pin.x) == x and int(pin.y) == y:room.pins.erase(k);p.effect = "broken";p.until = t+5;p.path = [];hit = true;break
					if not hit:land(room,str(id),x,y)
			if not p.has("motion") and p.bot and float(p.think) <= t:p.think = t+(2.0 if not p.path.is_empty() else .5);bot(room,str(id),t)
			plan_motion(room,str(id),t)
		if t >= float(room.nextPower):
			room.nextPower = t+int(draw.call(6,10))
			if room.powers.size() < 2:
				var taken := occupied(room,"")
				for object in room.powers.values()+room.pins.values():taken[key(int(object.x),int(object.y))] = true
				var free: Array = room.tiles.values().filter(func(tile):return not taken.has(key(int(tile.x),int(tile.y))))
				if not free.is_empty():
					var tile: Dictionary = free[int(draw.call(0,free.size()-1))];room.serial += 1;room.powers[str(int(room.serial))] = {"id":int(room.serial),"x":tile.x,"y":tile.y,"type":int(draw.call(1,9)),"until":t+15}
		scores(room);capture(room,t)
	scores(room)
	if now >= float(room.ends):
		room.status = "ended"
		for p in room.players.values():p.path = []
		room.resultPlayers = room.players.duplicate(true)

func request(state: Dictionary,user: Dictionary,input: Dictionary,now: float) -> Dictionary:
	var action := str(input.get("action","state"));var id := str(int(user.id));var current := ""
	if int(user.id) < 1 or action not in ["state","join","practice","vote","team","move","power","rematch","leave"]:return {"error":"battleball_invalid_request"}
	for k in state.rooms.keys():
		var room: Dictionary = state.rooms[k]
		for other in room.players.keys():
			var p: Dictionary = room.players[other]
			if not p.bot and str(other) != id and now-float(p.seen) > 30:room.players.erase(other)
		advance(room,now)
		if room.status == "ended" and not room.recorded:
			var teams := {}
			for p in room.players.values():
				if not p.bot:teams[int(p.team)] = true
			room.ranked = not room.practice and teams.size() > 1
			if room.ranked:
				for uid in room.players:
					var p: Dictionary = room.players[uid]
					if p.bot:continue
					var old: Dictionary = state.leaders.get(str(uid),{"score":0,"games":0,"wins":0})
					state.leaders[str(uid)] = {"name":p.name,"score":int(old.score)+int(p.score),"games":int(old.games)+1,"wins":int(old.wins)+(1 if int(room.score[int(p.team)]) > int(room.score[1-int(p.team)]) else 0)}
			room.recorded = true
		var humans: Array = room.players.values().filter(func(p):return not p.bot);var latest := -INF
		for p in humans:latest = maxf(latest,float(p.seen))
		if humans.is_empty() or room.status == "ended" and now-float(room.ends) > 180 and now-latest > 30:state.rooms.erase(k)
		elif room.players.has(id):current = str(k);room.players[id].seen = now
	if not current.is_empty() and action == "leave":state.rooms[current].players.erase(id);current = ""
	if action in ["join","practice","rematch"]:
		if not current.is_empty() and state.rooms[current].status == "ended":state.rooms[current].players.erase(id);current = ""
		if current.is_empty():
			var practice: bool = action == "practice" or action == "rematch" and bool(input.get("practice",false));var map_id: Variant = input.get("mapId",1)
			if not Numbers.integer(map_id) or int(map_id) < 1 or int(map_id) > 5:return {"error":"battleball_invalid_map"}
			if not practice:
				for k in state.rooms:
					var room: Dictionary = state.rooms[k]
					if not room.practice and room.status == "waiting" and room.players.size() < CAPACITY:current = str(k);break
			if current.is_empty():
				if state.rooms.size() >= 32:return {"error":"battleball_arenas_full"}
				current = str(room_id.call());state.rooms[current] = {"id":current,"mapId":int(map_id),"practice":practice,"status":"waiting","players":{},"teams":2,"created":now,"deadline":now+QUEUE,"starts":0,"ends":0,"tick":now,"tiles":{},"powers":{},"pins":{},"effects":[],"score":[0,0],"serial":0,"recorded":false}
			var room: Dictionary = state.rooms[current];var counts := [0,0]
			for p in room.players.values():counts[int(p.team)] += 1
			var team := 0 if int(counts[0]) <= int(counts[1]) else 1;room.players[id] = player(user,team,false,now)
			if practice:
				var figures := ["hr-115-42.hd-180-1.ch-210-66.lg-270-82.sh-290-80","hr-100-61.hd-190-1.ch-210-92.lg-270-82.sh-290-80","hr-125-31.hd-180-7.ch-215-62.lg-275-82.sh-290-80"]
				for i in range(1,CAPACITY):room.players["bot"+str(i)] = player({"id":"bot"+str(i),"name":"Bot de práctica "+str(i),"figure":figures[(i-1)%3]},i%2,true,now)
				room.deadline = now+2
	if not current.is_empty():
		var room: Dictionary = state.rooms[current];var p: Dictionary = room.players[id]
		if action == "vote" and room.status in ["waiting","preparing"]:
			if not Numbers.integer(input.get("mapId")) or int(input.mapId) < 1 or int(input.mapId) > 5:return {"error":"battleball_invalid_map"}
		if action == "team" and room.status in ["waiting","preparing"]:
			if not Numbers.integer(input.get("team")) or int(input.team) < 0 or int(input.team) >= int(room.teams):return {"error":"battleball_invalid_team"}
			var team := int(input.team)
			if room.players.values().filter(func(v):return int(v.team) == team).size() >= CAPACITY/2:return {"error":"battleball_team_full"}
			p.team = team
		if action in ["move","power"] and room.status == "playing":
			if not Numbers.integer(input.get("seq")) or int(input.seq) < 1:return {"error":"battleball_invalid_sequence"}
			if int(input.seq) > int(p.seq):
				p.seq = int(input.seq)
				if action == "move" and p.effect not in ["stun","broken","flying"]:
					if not Numbers.integer(input.get("x")) or not Numbers.integer(input.get("y")):return {"error":"battleball_invalid_tile"}
					var origin: Array = p.get("motion",{}).get("to",[p.x,p.y]);var route := path(map(int(room.mapId)),int(origin[0]),int(origin[1]),int(input.x),int(input.y),occupied(room,id))
					if not route.is_empty() or int(origin[0]) == int(input.x) and int(origin[1]) == int(input.y):p.path = ([origin]+route) if p.has("motion") else route;p.goal = [int(input.x),int(input.y)];plan_motion(room,id,now);capture(room,now)
				elif action == "power" and p.effect not in ["stun","broken","flying"] and int(p.power) > 0:var type := int(p.power);p.power = 0;power(room,id,type,now);capture(room,now)
	if state.leaders.size() > 500:
		var ordered: Array = state.leaders.keys();ordered.sort_custom(func(a,b):return int(state.leaders[a].score) > int(state.leaders[b].score))
		for k in ordered.slice(500):state.leaders.erase(k)
	var leaders: Array = state.leaders.values();leaders.sort_custom(func(a,b):return int(a.score) > int(b.score))
	var result := {"me":int(user.id),"now":now,"room":null,"leaders":leaders.slice(0,30)}
	if not current.is_empty():
		var room: Dictionary = state.rooms[current].duplicate(true);room.map = map(int(room.mapId));room.tiles = room.tiles.values().map(func(v):return [v.x,v.y,v.color,v.stage]);var people: Array = room.get("resultPlayers",room.players).values()
		for p in people:
			for field in ["path","goal","think","seen"]:p.erase(field)
		room.players = people;room.erase("resultPlayers");room.powers = room.powers.values();room.pins = room.pins.values()
		if str(input.get("knownRoom","")) == str(room.id) and Numbers.integer(input.get("knownMap")) and int(input.knownMap) == int(room.mapId):
			room.erase("map");var since: Variant = input.get("since");var frames: Array = room.get("frames",[])
			if Numbers.numeric(since) and not frames.is_empty():
				room.framesReset = float(since) < float(frames[0].at) or float(since) > float(frames[-1].at)
				if not room.framesReset:room.frames = frames.filter(func(frame):return float(frame.at) > float(since))
			for p in room.players:p.erase("trail")
		result.room = room
	return result
