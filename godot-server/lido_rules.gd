extends RefCounted
## Port of the supplied Lido.php. The caller owns the transaction and identity.
const Numbers = preload("res://snowstorm_rules.gd")
const TICK := 0.1
const WALK := 0.3
var maps := {}

func map(area: String) -> Dictionary:
	if area not in ["pool","diving"]:return {}
	if not maps.has(area):maps[area] = JSON.parse_string(FileAccess.get_file_as_string("res://data/lido/"+area+".json"))
	return maps[area]
func height(area: String,x: int,y: int) -> int:
	var room := map(area)
	if room.is_empty() or y < 0 or y >= room.heights.size() or x < 0 or x >= str(room.heights[y]).length():return -1
	var cell: String = str(room.heights[y])[x]
	return int(cell) if cell in "0123456789" else -1
func walkable(area: String,x: int,y: int) -> bool:
	if height(area,x,y) < 0:return false
	for item in map(area).furniture:
		if int(item.x) == x and int(item.y) == y and item.sprite not in ["poolEnter","poolExit","poolBooth","poolLift","queue_tile2"]:return false
	return true
func path(area: String,x: int,y: int,tx: int,ty: int,swimsuit: bool) -> Array:
	if not walkable(area,tx,ty) or not swimsuit and height(area,tx,ty) < 7:return []
	var queue: Array = [[x,y]];var start := "%d,%d" % [x,y];var end := "%d,%d" % [tx,ty];var came := {start:null};var index := 0
	while index < queue.size() and index < 2400:
		var at: Array = queue[index];index += 1
		if "%d,%d" % [at[0],at[1]] == end:break
		for delta in [[0,-1],[1,0],[0,1],[-1,0],[1,-1],[1,1],[-1,1],[-1,-1]]:
			var nx := int(at[0])+int(delta[0]);var ny := int(at[1])+int(delta[1]);var key := "%d,%d" % [nx,ny]
			if came.has(key) or not walkable(area,nx,ny):continue
			var a := height(area,int(at[0]),int(at[1]));var b := height(area,nx,ny)
			if not swimsuit and b < 7:continue
			if absi(a-b) > 1:
				var ladder := false
				for item in map(area).furniture:
					if item.sprite in ["poolEnter","poolExit"] and (int(item.x) == int(at[0]) and int(item.y) == int(at[1]) or int(item.x) == nx and int(item.y) == ny):ladder = true
				if not ladder:continue
			if int(delta[0]) != 0 and int(delta[1]) != 0 and (not walkable(area,int(at[0])+int(delta[0]),int(at[1])) or not walkable(area,int(at[0]),int(at[1])+int(delta[1]))):continue
			came[key] = "%d,%d" % [at[0],at[1]];queue.append([nx,ny])
	if not came.has(end):return []
	var result: Array = [];var key := end
	while key != start:
		var parts := key.split(",");result.push_front([int(parts[0]),int(parts[1])]);key = str(came[key])
	return result
static func empty_state(now: float) -> Dictionary:return {"players":{},"queue":[],"dive":null,"lastDive":null,"chat":[],"tick":now,"serial":0}
static func normalize(state: Dictionary) -> Dictionary:
	for field in ["players","queue","dive","lastDive","chat","tick","serial"]:
		if not state.has(field):return {"error":"minigame_state_invalid"}
	if state.players is Array and state.players.is_empty():state.players = {}
	if not state.players is Dictionary or not state.queue is Array or not state.chat is Array:return {"error":"minigame_state_invalid"}
	for field in ["dive","lastDive"]:
		if state[field] != null and not state[field] is Dictionary:return {"error":"minigame_state_invalid"}
	if state.dive is Dictionary and state.dive.get("poses") is Array and state.dive.poses.is_empty():state.dive.poses = {}
	if state.lastDive is Dictionary and state.lastDive.get("votes") is Array and state.lastDive.votes.is_empty():state.lastDive.votes = {}
	return state
func dequeue(state: Dictionary,id: String):state.queue = state.queue.filter(func(uid):return str(uid) != id)
static func position(p: Dictionary,x: int,y: int) -> bool:return int(p.x) == x and int(p.y) == y
static func own_dive(state: Dictionary,id: String) -> bool:return state.dive is Dictionary and str(state.dive.user) == id
func request(state: Dictionary,user: Dictionary,input: Dictionary,now: float) -> Dictionary:
	var action := str(input.get("action","state"));var id := str(int(user.get("id",0)))
	if int(id) < 1 or action not in ["state","join","leave","move","area","swimsuit","queue","cancel","key","rate","run"]:return {"error":"lido_invalid_action"}
	for uid in state.players.keys():
		if now-float(state.players[uid].seen) > 12:state.players.erase(uid)
	state.queue = state.queue.filter(func(uid):return state.players.has(str(uid)))
	if state.dive is Dictionary and not state.players.has(str(state.dive.user)):state.dive = null
	if action == "state" and input.get("running") is bool and own_dive(state,id):
		var revision := maxi(0,int(input.get("revision",0)))
		if revision >= int(state.dive.get("runRevision",0)):state.dive.runRevision = revision;state.dive.runUntil = now+1.2 if input.running else 0
	advance(state,now)
	if action == "leave":
		state.players.erase(id);dequeue(state,id)
		if own_dive(state,id):state.dive = null
	else:
		if not state.players.has(id):
			if state.players.size() >= 50:return {"error":"lido_full"}
			state.players[id] = {"id":int(id),"name":str(user.name).left(25),"figure":str(user.figure),"area":"diving","x":9,"y":21,"from":[9,21],"stepAt":now,"path":[],"direction":2,"swimsuit":false,"suit":"#de3d35","seen":now,"seq":0}
		var p: Dictionary = state.players[id];p.seen = now;p.figure = str(user.figure)
		if not Numbers.integer(input.get("seq",0)) or int(input.get("seq",0)) < 0:return {"error":"lido_invalid_sequence"}
		var seq := int(input.get("seq",0));var fresh := action in ["state","join"] or seq > int(p.seq)
		if fresh and action not in ["state","join"]:
			p.seq = seq;var in_dive := own_dive(state,id)
			if action == "move" and not in_dive:
				if not Numbers.integer(input.get("x")) or not Numbers.integer(input.get("y")):return {"error":"lido_invalid_tile"}
				var tx := int(input.x);var ty := int(input.y)
				if tx < 0 or ty < 0 or tx > 48 or ty > 48:return {"error":"lido_invalid_tile"}
				var next: Variant = p.path[0] if not p.path.is_empty() else null;var start: Array = next if next != null else [p.x,p.y]
				var rest := path(str(p.area),int(start[0]),int(start[1]),tx,ty,bool(p.swimsuit))
				if not rest.is_empty() or int(start[0]) == tx and int(start[1]) == ty:
					p.path = [next]+rest if next != null else rest
					if next == null:p.from = [p.x,p.y];p.stepAt = now
				dequeue(state,id);p.joinQueue = false
			elif action == "area" and not in_dive:
				var area := str(input.get("area",""))
				if map(area).is_empty():return {"error":"lido_invalid_area"}
				p.area = area;p.x = map(area).spawn[0];p.y = map(area).spawn[1];p.path = [];p.from = [p.x,p.y];dequeue(state,id);p.joinQueue = false
			elif action == "swimsuit" and not in_dive:
				if height(str(p.area),int(p.x),int(p.y)) < 7 and bool(input.get("remove",false)):return {"error":"lido_leave_water_first"}
				var suit := str(input.get("suit","#de3d35"))
				if suit not in ["#de3d35","#48a9df","#e8cd36","#5cab49","#9c5ec4"]:return {"error":"lido_invalid_suit"}
				p.swimsuit = not bool(input.get("remove",false));p.suit = suit;p.erase("suitPrompt")
				if p.swimsuit and p.area == "diving" and position(p,26,4):arrive(state,p,id,now)
			elif action == "queue" and not in_dive:
				if not p.swimsuit or p.area != "diving":return {"error":"lido_swimsuit_required"}
				if state.queue.size() >= 10:return {"error":"lido_queue_full"}
				if id not in state.queue:
					p.path = path("diving",int(p.x),int(p.y),21,9,true);p.from = [p.x,p.y];p.stepAt = now;p.joinQueue = true
					if p.path.is_empty() and not position(p,21,9):return {"error":"lido_queue_unreachable"}
			elif action == "cancel":
				p.path = [];p.joinQueue = false;dequeue(state,id)
				if in_dive:state.dive = null;p.x = 20;p.y = 7;p.from = [20,7]
			elif action == "run" and in_dive:
				if not input.get("pressed") is bool:return {"error":"lido_invalid_control"}
				var revision := maxi(0,int(input.get("revision",0)))
				if revision >= int(state.dive.get("runRevision",0)):state.dive.runRevision = revision;state.dive.runUntil = now+1.2 if input.pressed else 0
			elif action == "key" and in_dive:
				var key := str(input.get("key","")).to_lower()
				if key not in ["a","d","w","e","s","z","x","space"]:return {"error":"lido_invalid_key"}
				var d: Dictionary = state.dive
				if now-float(d.get("keyAt",0)) >= 0.075 or key != str(d.get("controlKey","")):
					d.keyAt = now;d.controlKey = key
					if d.phase == "run":
						if key in ["a","d"]:d.runUntil = now+0.25;d.lastKey = key
						if key == "space":d.phase = "air";d.velocity = 5+maxf(0,(523-float(d.x))/22)*float(d.speed);d.action = "jmp";d.phaseAt = now
					elif d.phase == "air" and key != "space":
						if key == "s" and now-float(d.get("flipAt",0)) > 0.5:d.up = not d.up;d.flipAt = now
						d.action = "j"+("u" if d.up else "d")+key;d.poseAt = now;d.poses[key] = true
			elif action == "rate":
				var d: Variant = state.lastDive;var vote: Variant = input.get("value")
				if not d is Dictionary or not Numbers.integer(input.get("diveId")) or int(input.diveId) != int(d.id) or str(d.user) == id or now > float(d.until) or not Numbers.integer(vote) or int(vote) < 1 or int(vote) > 10 or p.area != "diving":return {"error":"lido_vote_unavailable"}
				d.votes[id] = int(vote)
	start_next(state,now)
	var players: Array = []
	for p in state.players.values():
		var public: Dictionary = p.duplicate(true);public.erase("seen");public.erase("chatAt");players.append(public)
	return {"now":now,"me":int(id),"players":players,"queue":state.queue.map(func(uid):return int(uid)),"dive":state.dive.duplicate(true) if state.dive is Dictionary else null,"lastDive":state.lastDive.duplicate(true) if state.lastDive is Dictionary else null,"tick":state.tick,"chat":state.chat.filter(func(c):return now-float(c.at) < 20)}
func arrive(state: Dictionary,p: Dictionary,id: String,at: float) -> bool:
	var area := str(p.area);var other := "pool" if area == "diving" and int(p.x)-int(p.y) <= -13 and height(area,int(p.x),int(p.y)) >= 7 else ("diving" if area == "pool" and int(p.x) == 25 and int(p.y) in [9,10] else "")
	if not other.is_empty():
		p.area = other;p.x = 24 if other == "pool" else 9;p.y = 9 if other == "pool" else 21;p.direction = 6 if other == "pool" else 2;p.from = [p.x,p.y];p.path = [];p.stepAt = at;p.joinQueue = false;dequeue(state,id);return true
	for f in map(area).furniture:
		if not position(p,int(f.x),int(f.y)):continue
		if f.sprite == "poolBooth" and p.path.is_empty():state.serial += 1;p.suitPrompt = state.serial;return true
		if area != "diving" or f.sprite != "poolLift":continue
		if not p.swimsuit:p.path = [];p.joinQueue = false;state.serial += 1;p.suitPrompt = state.serial;return true
		if id not in state.queue and state.queue.size() < 10:state.queue.append(id);p.path = [];p.joinQueue = false;return true
	return false
func landing(sx: float,sy: float) -> Array:
	var room := map("diving");var g: Dictionary = room.geometry;var best: Array = [23,19];var distance := INF
	for y in room.heights.size():
		for x in str(room.heights[y]).length():
			var z := height("diving",x,y)
			if z < 0 or z >= 7 or not walkable("diving",x,y):continue
			var px: float = float(g.offsetx)+16+(x-y)*16;var py: float = float(g.offsety)-2+(x+y)*8-z*8
			var d := absf((sx-px)/16)+absf((sy-py)/8)
			if d < distance:distance = d;best = [x,y]
	return best
func advance(state: Dictionary,now: float):
	for id in state.players:
		var p: Dictionary = state.players[id]
		while not p.path.is_empty() and now-float(p.stepAt) >= WALK:
			p.from = [p.x,p.y];var next: Array = p.path.pop_front();p.x = next[0];p.y = next[1];p.stepAt += WALK
			var dx := int(p.x)-int(p.from[0]);var dy := int(p.y)-int(p.from[1]);p.direction = (1 if dy < 0 else (3 if dy > 0 else 2)) if dx > 0 else ((7 if dy < 0 else (5 if dy > 0 else 6)) if dx < 0 else (4 if dy > 0 else 0))
			if arrive(state,p,str(id),float(p.stepAt)):break
		if p.path.is_empty() and p.get("joinQueue",false):p.joinQueue = false;if_queue(state,str(id))
	var steps := mini(1200,int(floor((now-float(state.tick))/TICK+0.00001)))
	for i in maxi(0,steps):
		state.tick += TICK;var at := float(state.tick)
		if not state.dive is Dictionary:continue
		var d: Dictionary = state.dive
		if d.phase == "lift" and at-float(d.phaseAt) >= 1.5:d.phase = "run";d.phaseAt = at
		elif d.phase == "run":
			var held := at <= float(d.get("runUntil",0));d.speed = minf(3.2,float(d.speed)+0.5) if held else maxf(0,float(d.speed)-0.5)
			var v := float(d.speed);d.x -= 2*v;d.y += v;d.action = "run" if v > 0.01 else "std"
			if float(d.x) <= 396:d.phase = "air";d.velocity = 1;d.phaseAt = at;d.action = "jmp"
			if at-float(d.phaseAt) > 15:d.phase = "air";d.x = 393;d.y = 175;d.velocity = 1;d.action = "jmp"
		elif d.phase == "air":
			var v := float(d.speed);d.x -= 2*v;d.y += v-float(d.velocity);d.velocity = maxf(-12,float(d.velocity)-1.5);d.speed = maxf(0,float(d.speed)-0.08)
			if d.view == "tower" and float(d.x) > 393 and float(d.y) >= 99+(545-float(d.x))/2:d.y = 99+(545-float(d.x))/2;d.phase = "run";d.action = "std";d.velocity = 0
			if d.view == "tower" and float(d.y) > 511:d.view = "diving";d.y = -20
			if d.view == "diving" and float(d.y) >= 310+(429-float(d.x))/2:
				d.y = 310+(429-float(d.x))/2;d.phase = "splash";d.phaseAt = at
				if state.players.has(str(d.user)):
					var p: Dictionary = state.players[str(d.user)];var spot := landing(float(d.x),float(d.y)+26);p.x = spot[0];p.y = spot[1];p.from = [p.x,p.y];p.path = [];p.direction = 4;p.stepAt = at
				state.lastDive = {"id":d.id,"user":d.user,"name":state.players[str(d.user)].name,"poses":d.poses.size(),"votes":{},"until":at+12}
		elif d.phase == "splash" and at-float(d.phaseAt) > 1.5:state.dive = null
	if steps >= 1200:state.tick = now
func if_queue(state: Dictionary,id: String):
	if id not in state.queue:state.queue.append(id)
func start_next(state: Dictionary,now: float):
	if state.queue.is_empty():return
	var spots := [[26,4],[26,5],[26,6],[26,7],[25,7],[24,7],[23,7],[22,7],[21,7],[21,8],[21,9]]
	for i in state.queue.size():
		var uid := str(state.queue[i])
		if not state.players.has(uid):continue
		var p: Dictionary = state.players[uid];var spot: Array = spots[mini(10,i+(1 if state.dive != null else 0))]
		if p.path.is_empty() and not position(p,int(spot[0]),int(spot[1])):p.path = path("diving",int(p.x),int(p.y),int(spot[0]),int(spot[1]),true);p.stepAt = now
	if state.dive != null:return
	var id := str(state.queue[0])
	if not state.players.has(id) or not position(state.players[id],26,4):return
	state.queue.pop_front();state.players[id].path = [];state.serial += 1
	state.dive = {"id":state.serial,"user":id,"phase":"lift","phaseAt":now,"view":"tower","x":545.0,"y":99.0,"speed":0.0,"velocity":0.0,"up":true,"action":"std","poses":{},"lastKey":"","poseAt":now,"keyAt":0,"runUntil":0,"runRevision":0}
