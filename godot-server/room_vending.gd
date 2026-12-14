extends RefCounted
## Native vending approach, original 1500ms delivery and 500ms reset.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
var authority
var pending := {}
var deliveries: Array = []
var resets: Array = []
var hand_item_seconds := 10.0
var next_expiry := 0.0
var settings_ready := false
func _init(rooms): authority = rooms

func configure() -> Dictionary:
	if settings_ready: return {"ready":true}
	var result: Dictionary = await authority.database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.rooms.handitem.time'")
	if result.has("error"): return {"error":"database_unavailable"}
	var text := "10" if result.rows.is_empty() else str(result.rows[0].value)
	if not Furniture.java_integer(text): return {"error":"vending_configuration_invalid"}
	hand_item_seconds = float(int(text)); settings_ready = true
	return {"ready":true}

static func choices(text: String) -> Array[int]:
	var values: Array[int] = []
	# Java split removes trailing empties; Item removes literal spaces only.
	var parts := text.replace(";",",").split(",",true)
	while not parts.is_empty() and parts[-1].is_empty(): parts.remove_at(parts.size()-1)
	for part in parts:
		var value := part.replace(" ","")
		if not Furniture.java_integer(value): return []
		values.append(int(value))
	return values

static func dispenser(kind: String) -> bool:return kind in ["vendingmachine","effect_vendingmachine","effect_vendingmachine_no_sides"]

static func activators(room: Dictionary, item: Dictionary) -> Array[Vector2i]:
	var at := Vector2i(int(item.x),int(item.y))
	if str(item.get("interaction_type","")) == "effect_vendingmachine_no_sides":
		var surrounding: Array[Vector2i] = []
		for x in range(-1,2):
			for y in range(-1,2):
				if room.geometry.tiles.has(at+Vector2i(x,y)):surrounding.append(at+Vector2i(x,y))
		return surrounding
	var front: Vector2i = at+Geometry.DIRECTIONS[posmod(int(item.rot),8)]
	var result: Array[Vector2i] = []
	if room.geometry.tiles.has(front): result.append(front)
	if room.geometry.tiles.has(at): result.append(at)
	return result

func valid(entry: Dictionary) -> bool:
	var member: Dictionary = authority.runtime.membership.get(entry.uid,{})
	return int(member.get("room",0)) == int(entry.room.id) and int(member.get("peer",-1)) == int(entry.peer) and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(entry.uid),entry.actor)

func current_item(room: Dictionary, id: int) -> Dictionary:
	return authority.cached_item(room,id)

func use(uid: int, peer: int, item: Dictionary, now: float) -> Dictionary:
	var runtime = authority.runtime
	if not runtime.membership.has(uid) or int(runtime.membership[uid].peer) != peer: return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms[int(runtime.membership[uid].room)]
	var actor: Dictionary = room.actors[uid]
	if room.get("mutating",false): return {"error":"furniture_busy"}
	if choices(str(item.get("vending_ids",""))).is_empty(): return {"error":"vending_items_unavailable"}
	var tiles := activators(room,item)
	if tiles.is_empty(): return {"error":"invalid_furniture_tile"}
	var entry := {"uid":uid,"peer":peer,"room":room,"actor":actor,"item":item.duplicate(true)}
	if not actor.at in tiles:
		var nearest := Vector2i(-1,-1); var distance := INF
		for at in tiles:
			if int(room.geometry.tiles[at].state) not in [Geometry.State.OPEN,Geometry.State.SIT]: continue
			var next := Vector2(at).distance_to(Vector2(actor.at))
			if next < distance: nearest = at; distance = next
		if nearest == Vector2i(-1,-1): return {"error":"vending_unreachable"}
		var parameters := {"x":nearest.x,"y":nearest.y}
		var walked: Dictionary = runtime.walk(uid,peer,parameters)
		if not walked.get("accepted",false): return {"error":"vending_unreachable"}
		entry.goal = nearest; pending[uid] = entry
		return {"backend":"godot","itemId":int(item.id),"pending":true}
	pending.erase(uid)
	return start(entry,now)

func start(entry: Dictionary, now: float) -> Dictionary:
	if not valid(entry): return {"error":"room_session_required"}
	var cached := current_item(entry.room,int(entry.item.id))
	if cached.is_empty() or int(cached.x) != int(entry.item.x) or int(cached.y) != int(entry.item.y) or int(cached.rot) != int(entry.item.rot): return {"error":"furniture_changed"}
	cached.extra_data = "1"
	authority.runtime.emit_room(int(entry.room.id),"rooms.furniture",{"itemId":int(cached.id),"state":"1"})
	var actor: Dictionary = entry.actor
	if not actor.moving and actor.posture == "stand":
		var direction := Geometry.facing(actor.at,Vector2i(int(cached.x),int(cached.y)))
		# The original rotation checks the unsigned difference, including 7/0.
		if absi(int(actor.direction)-direction) > 1:
			actor.direction = direction
			authority.runtime.emit_room(int(entry.room.id),"rooms.moved",{"units":[authority.runtime.movement(actor,actor.at,false)],"stepSeconds":authority.runtime.STEP_SECONDS})
	entry.due = now+1.5; deliveries.append(entry)
	return {"backend":"godot","itemId":int(cached.id),"state":"1","pending":true}

func give(entry: Dictionary, now: float) -> void:
	# The dispenser still resets if its customer left before delivery.
	resets.append({"room":entry.room,"itemId":int(entry.item.id),"due":now+.5})
	if not valid(entry): return
	var pool := choices(str(entry.item.vending_ids))
	if pool.is_empty(): return
	var actor: Dictionary = entry.actor
	if str(entry.item.get("interaction_type","")) in ["effect_vendingmachine","effect_vendingmachine_no_sides"]:
		if entry.room.get("allow_effects",true):
			authority.walk_effects.give(entry.room,actor,pool[randi_range(0,pool.size()-1)])
			actor.effect_due = authority.effects.now()+30
		return
	actor.hand_item = pool[randi_range(0,pool.size()-1)]; actor.hand_given = now
	var effect := int(entry.item.get("effect_id_female",0) if str(actor.gender) == "F" else entry.item.get("effect_id_male",0))
	if effect > 0:
		if not actor.has("view"): actor.view = {}
		actor.erase("effect_due");actor.erase("wired_visual_effect")
		actor.view.effect = int(actor.get("native_class_effect",effect))
		authority.runtime.emit_room(int(entry.room.id),"rooms.moved",{"units":[authority.runtime.movement(actor,actor.at,bool(actor.moving))],"stepSeconds":authority.runtime.STEP_SECONDS})
	authority.runtime.emit_room(int(entry.room.id),"rooms.handitem",{"userId":int(entry.uid),"handItem":int(actor.hand_item)})

func effect_giver(uid: int,peer: int,item: Dictionary,now: float) -> Dictionary:
	var runtime = authority.runtime
	var member: Dictionary = runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms.get(int(member.room),{})
	if room.is_empty() or not room.actors.has(uid):return {"error":"room_session_required"}
	var cached := current_item(room,int(item.id))
	if cached.is_empty():return {"error":"furniture_not_found"}
	var actor: Dictionary = room.actors[uid]
	var at := Vector2i(int(cached.x),int(cached.y))
	var state := str(cached.get("extra_data","0"))
	if maxi(absi(actor.at.x-at.x),absi(actor.at.y-at.y)) > 1 or state not in ["","0"]:return {"backend":"godot","itemId":int(item.id),"unchanged":true}
	var pool := choices(str(item.get("vending_ids","")))
	if pool.is_empty():return {"error":"vending_items_unavailable"}
	authority.walk_effects.give(room,actor,pool[randi_range(0,pool.size()-1)])
	if int(item.interaction_modes_count) > 1:
		cached.extra_data = "1"
		runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(item.id),"state":"1"})
		resets.append({"room":room,"itemId":int(item.id),"due":now+.5})
	return {"backend":"godot","itemId":int(item.id),"state":str(cached.extra_data)}

func tick(now: float) -> void:
	authority.switches.tick()
	authority.handitems.tick(now)
	authority.companions.bots.butlers.tick(now)
	for uid in pending.keys():
		var entry: Dictionary = pending[uid]
		if not valid(entry) or entry.actor.goal != entry.goal or current_item(entry.room,int(entry.item.id)).is_empty(): pending.erase(uid); continue
		if entry.room.get("mutating",false) or entry.actor.moving or not entry.actor.route.is_empty(): continue
		pending.erase(uid)
		if entry.actor.at in activators(entry.room,entry.item): start(entry,now)
	for index in range(deliveries.size()-1,-1,-1):
		var entry: Dictionary = deliveries[index]
		if now < float(entry.due): continue
		if entry.room.get("mutating",false): continue
		deliveries.remove_at(index); give(entry,now)
	for index in range(resets.size()-1,-1,-1):
		var entry: Dictionary = resets[index]
		if now < float(entry.due) or entry.room.get("mutating",false): continue
		resets.remove_at(index)
		if not is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room): continue
		var item := current_item(entry.room,int(entry.itemId))
		if not item.is_empty() and str(item.extra_data) == "1":
			item.extra_data = "0"
			authority.runtime.emit_room(int(entry.room.id),"rooms.furniture",{"itemId":int(item.id),"state":"0"})
	if now < next_expiry: return
	next_expiry = now+authority.runtime.STEP_SECONDS
	for room in authority.runtime.rooms.values():
		if room.get("mutating",false): continue
		for actor in room.actors.values()+room.inhabitants.values().filter(func(value):return value.get("bot_managed",false)):
			if int(actor.get("hand_item",0)) > 0 and hand_item_seconds > 0 and now-float(actor.hand_given) > hand_item_seconds:
				actor.hand_item = 0
				authority.runtime.emit_room(int(room.id),"rooms.handitem",{"userId":int(actor.id),"handItem":0})
