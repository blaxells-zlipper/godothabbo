extends RefCounted
## Original PuzzleBox/Pyramid/BadgeDisplay/Trophy and client crafting widgets.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
const Inventory = preload("res://room_inventory.gd")
const Mutation = preload("res://p05_room_mutation.gd")
var authority
var database
var mutation
var enabled := true
var maximum_delay := 5
var next_change: Dictionary = {}
var next_cycle: Dictionary = {}
var random := RandomNumberGenerator.new()
func _init(rooms,active := true):authority = rooms;database = rooms.database;mutation = Mutation.new(rooms);enabled = active;random.randomize()
static func accepts(kind: String) -> bool:return kind in ["puzzle_box","pyramid","badge_display","trophy","rentals","crafting"]
static func hidden_pyramid(item: Dictionary) -> bool:return str(item.get("item_name","")) == "wf_pyramid"
static func automatic_due(now: int,deadline: int) -> bool:return floori(now/1000.0) > floori(deadline/1000.0)

static func details(item: Dictionary) -> Dictionary:
	var raw := str(item.get("extra_data",""));var fields := raw.split("\t",true)
	var result := {"backend":"godot","itemId":int(item.id),"interaction":str(item.interaction_type),"raw":raw}
	if str(item.interaction_type) == "badge_display":
		while fields.size() > 1 and fields[-1].is_empty():fields.resize(fields.size()-1)
		var values: Array = ["0",fields[2],fields[1],fields[0]] if fields.size() == 3 else ["0",raw,"Unknown User","Unknown Date"]
		result.object_data = {"type":2,"values":values};result.badge = values[1]
		result.author = str(fields[0]) if fields.size() == 3 else "Unknown User";result.date = str(fields[1]) if fields.size() == 3 else "Unknown Date"
	elif str(item.interaction_type) == "trophy":
		result.author = str(fields[0]) if fields.size() > 0 else "";result.date = str(fields[1]) if fields.size() > 1 else ""
		result.message = "\t".join(fields.slice(2)) if fields.size() > 2 else raw
	return result

func decorate(item: Dictionary) -> Dictionary:
	if not enabled or not accepts(str(item.get("interaction_type",""))):return item
	item["_native_special"] = true
	if str(item.interaction_type) == "badge_display":item.object_data = details(item).object_data
	return item

func configure() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`='pyramids.max.delay' LIMIT 1")
	if found.has("error"):return {"error":"database_unavailable"}
	if not found.rows.is_empty():maximum_delay = maxi(1,int(found.rows[0].value))
	return {}

static func puzzle_plan(room: Dictionary,actor: Dictionary,item: Dictionary,items: Array) -> Dictionary:
	var at := Vector2i(int(item.x),int(item.y));var location: Vector2i = actor.at;var delta := at-location
	if absi(delta.x)+absi(delta.y) != 1:
		var nearest: Variant = null;var distance := INF
		for offset in [Vector2i(0,1),Vector2i(0,-1),Vector2i(1,0),Vector2i(-1,0)]:
			var candidate: Vector2i = at+offset
			if not room.geometry.tiles.has(candidate) or not Geometry.can_walk(room.geometry.tiles[candidate],{}):continue
			var path = room.geometry.path(location,candidate)
			if path == null:continue
			var measure := Vector2(candidate-location).length_squared()
			if measure < distance:distance = measure;nearest = candidate
		return {"changes":[],"approach":nearest,"goal":nearest,"result":{"backend":"godot","itemId":int(item.id),"approaching":nearest != null}} if nearest != null else {"unchanged":true,"changes":[]}
	var target := at+delta;var tile: Dictionary = room.geometry.tiles.get(target,{})
	if tile.is_empty() or int(tile.state) == Geometry.State.INVALID or room.actors.values().any(func(value):return value.at == target):return {"trigger_state":true,"unchanged":true,"changes":[],"result":{"backend":"godot","unchanged":true}}
	var top := Furniture.top(items,target)
	if not top.is_empty() and str(top.allow_stack) != "1":return {"trigger_state":true,"unchanged":true,"changes":[],"result":{"backend":"godot","unchanged":true}}
	var changed := item.duplicate(true);changed.x = target.x;changed.y = target.y;changed.z = float(tile.stack)
	return {"trigger_state":true,"changes":[changed],"goal":at,"result":{"backend":"godot","itemId":int(item.id),"pushed":true,"x":target.x,"y":target.y,"z":changed.z}}

func use(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_special_items_not_enabled"}
	if not authority.valid_id(params.get("itemId")):return {"error":"invalid_furniture"}
	var member: Dictionary = authority.runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer:return {"error":"room_session_required"}
	var room_id := int(member.room);var room: Dictionary = authority.runtime.rooms.get(room_id,{})
	if room.is_empty():return {"error":"room_session_required"}
	var id := int(params.itemId);var cached: Dictionary = authority.cached_item(room,id)
	if cached.is_empty() or not accepts(str(cached.interaction_type)):return {"error":"special_furniture_required"}
	var kind := str(cached.interaction_type)
	if kind == "puzzle_box":
		return await mutation.apply(room_id,uid,peer,str(params.get("request","")),"room.puzzle.push",{"itemId":id},func(live,items):
			var values: Array = items.filter(func(value):return int(value.id) == id)
			return {"error":"furniture_not_found"} if values.is_empty() else puzzle_plan(live,live.actors[uid],values[0],items))
	if kind == "pyramid" and hidden_pyramid(cached):
		return await mutation.apply(room_id,uid,peer,str(params.get("request","")),"room.pyramid.toggle",{"itemId":id},func(live,items):return pyramid_plan(live,items,id))
	# Metadata widgets never consume, rewrite or normalize original extra_data.
	var rows: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d" % [Inventory.COLUMNS,id,room_id])
	if rows.has("error"):return {"error":"database_unavailable"}
	if rows.rows.is_empty():return {"error":"furniture_not_found"}
	if authority.runtime.membership.get(uid,{}) != member:return {"error":"room_session_required"}
	var item: Dictionary = rows.rows[0]
	if kind in ["badge_display","trophy"]:
		var data := details(item);data.specialDetails = true;return data
	if kind == "crafting":return {"backend":"godot","itemId":id,"crafting":true,"altarId":id,"baseId":int(item.item_id)}
	if kind == "rentals":return {"backend":"godot","itemId":id,"rentals":true,"rentalName":str(item.item_name),"unchanged":true}
	return {"backend":"godot","itemId":id,"unchanged":true}

static func pyramid_plan(room: Dictionary,items: Array,id: int) -> Dictionary:
	var values: Array = items.filter(func(value):return int(value.id) == id)
	if values.is_empty():return {"error":"furniture_not_found"}
	var item: Dictionary = values[0];var occupied := Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	if room.actors.values().any(func(actor):return occupied.has(actor.at)):return {"changes":[],"result":{"backend":"godot","unchanged":true}}
	var changed := item.duplicate(true);changed.extra_data = "0" if str(item.extra_data) == "1" else "1"
	return {"trigger_state":true,"changes":[changed],"result":{"backend":"godot","itemId":id,"state":changed.extra_data}}

func needs_work(now: int) -> bool:
	if not enabled:return false
	for room in authority.runtime.rooms.values():
		if int(room.payload.get("rollerSpeed",4)) == -1 or room.get("mutating",false) or now < int(next_cycle.get(int(room.id),0)):continue
		for item in room.payload.get("furniture",[]):
			if str(item.interaction_type) == "pyramid" and not hidden_pyramid(item):return true
	return false

func tick(now: int) -> Dictionary:
	if not enabled:return {}
	for room in authority.runtime.rooms.values():
		var room_id := int(room.id);var speed := int(room.payload.get("rollerSpeed",4))
		if room.get("mutating",false) or speed == -1 or now < int(next_cycle.get(room_id,0)):continue
		if not room.payload.get("furniture",[]).any(func(value):return str(value.interaction_type) == "pyramid" and not hidden_pyramid(value)):continue
		# Original Room.cycle scans every pyramid on the same roller cadence,
		# including rooms without a roller instance. The first scan is immediate.
		next_cycle[room_id] = now+maxi(1,speed+1)*500
		var last_result: Dictionary = {}
		for item in room.payload.get("furniture",[]):
			var id := int(item.id)
			if str(item.interaction_type) != "pyramid" or hidden_pyramid(item) or not automatic_due(now,int(next_change.get(id,-1000))):continue
			var result: Dictionary = await mutation.apply(int(room.id),0,0,"","room.pyramid.cycle",{},func(live,items):return pyramid_plan(live,items,id))
			if result.has("error"):return result
			if result.has("state"):next_change[id] = floori(now/1000.0)*1000+(1+random.randi_range(0,maximum_delay-1))*1000
			last_result = result
		return last_result
	return {}
