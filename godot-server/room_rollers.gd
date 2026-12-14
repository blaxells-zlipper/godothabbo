extends RefCounted
## Original room roller pass: one displacement per item/unit per cycle.
const Furniture = preload("res://room_furniture.gd")
const Geometry = preload("res://room_geometry.gd")
const Mutation = preload("res://p05_room_mutation.gd")
var authority
var database
var mutation
var enabled := true
var no_rules := false
var maximum_avatars := 1
var next_cycle: Dictionary = {}
var before_item: Callable
var before_unit: Callable
func _init(rooms,active := true):authority = rooms;database = rooms.database;mutation = Mutation.new(rooms);enabled = active
func decorate(item: Dictionary,constructed := true) -> Dictionary:
	if enabled and str(item.get("interaction_type","")) == "roller":
		item["_native_roller"] = true
		item["_native_roller_no_rules"] = no_rules
		if constructed:item.extra_data = "0"
	return item
func configure() -> Dictionary:
	var result: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('hotel.room.rollers.norules','hotel.room.rollers.roll_avatars.max')")
	if result.has("error"):return {"error":"database_unavailable"}
	for row in result.rows:
		if row.key == "hotel.room.rollers.norules":no_rules = str(row.value) == "1"
		elif row.key == "hotel.room.rollers.roll_avatars.max":maximum_avatars = maxi(1,int(row.value))
	return {}

static func contains(item: Dictionary,at: Vector2i) -> bool:return str(item.type) == "s" and Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)).has(at)
static func speed_delay(speed: int) -> int:return maxi(1,speed+1)*500

static func plan(room: Dictionary,items: Array,ignore_rules := false,avatar_limit := 1,item_guard: Callable = Callable(),unit_guard: Callable = Callable()) -> Dictionary:
	var working: Array = items.duplicate(true);var actors: Array = (room.actors.values()+room.inhabitants.values()).duplicate(true)
	var changes := {};var units := {};var rolled_items := {};var rolled_units := {};var geometry = room.geometry.clone_layout()
	var rollers: Array = working.filter(func(item):return str(item.interaction_type) == "roller")
	for roller in rollers:
		var built := Furniture.rebuild(geometry,working)
		if built.has("error"):return built
		var source := Vector2i(int(roller.x),int(roller.y));var target: Vector2i = source+Geometry.DIRECTIONS[posmod(int(roller.rot),8)]
		var tile: Dictionary = geometry.tiles.get(target,{})
		if tile.is_empty() or int(tile.state) == Geometry.State.INVALID or (not tile.allow_stack and int(tile.state) not in [Geometry.State.OPEN,Geometry.State.SIT,Geometry.State.LAY]):continue
		if actors.any(func(actor):return actor.at == target):continue
		var on_roller: Array = working.filter(func(item):return int(item.id) != int(roller.id) and contains(item,source) and float(item.z) >= float(roller.z)+Furniture.current_height(roller))
		var source_units: Array = actors.filter(func(actor):return actor.at == source)
		if on_roller.is_empty() and source_units.is_empty():continue
		var landing: Array = working.filter(func(item):return contains(item,target) and not on_roller.any(func(value):return int(value.id) == int(item.id)))
		var top := Furniture.top(landing,target);var next_roller := {};var allow_units := true;var allow_furniture := true;var contains_roller := false
		for item in landing:
			if str(item.allow_walk) != "1" and str(item.allow_sit) != "1" and not (str(item.interaction_type) in ["gate","pyramid"] and str(item.extra_data) == "1"):allow_units = false
			if str(item.interaction_type) == "roller":
				next_roller = item;contains_roller = true
				if float(item.z) == float(roller.z) and (landing.size() <= 1 or int(item.id) == int(top.get("id",0))) or ignore_rules:break
				allow_units = false;allow_furniture = false
			else:allow_furniture = false
		if allow_furniture:allow_furniture = bool(tile.allow_stack)
		if not next_roller.is_empty() and landing.size() > 1 and not ignore_rules:continue
		var offset := 0.0 if not next_roller.is_empty() else -Furniture.current_height(roller)+float(tile.stack)-float(geometry.tiles[source].z)
		var count := 0
		if allow_units:
			for actor in source_units:
				var id := int(actor.id)
				if rolled_units.has(id) or actor.get("moving",false) or count >= avatar_limit:continue
				if actor.get("rider_id",0) != 0 or actor.get("riding_pet",false) or actor.get("ordinary_ridden",false) or int(actor.get("view",{}).get("riderId",0)) != 0:continue
				if contains_roller and not allow_furniture and (top.is_empty() or not Furniture.walkable(top)):continue
				if unit_guard.is_valid() and not unit_guard.call(room,actor,roller,target):continue
				var shifted := {"id":id,"at":target,"z":float(actor.z)+offset,"roller":int(roller.id)}
				actor.at = target;actor.z = shifted.z;units[id] = shifted;rolled_units[id] = true;count += 1
				var mount_id := int(actor.get("ordinary_mount",actor.get("view",{}).get("mountUnit",0)))
				if mount_id != 0:
					for pet in actors:
						if int(pet.id) == mount_id:
							pet.at = target;pet.z = float(pet.z)+offset;units[mount_id] = {"id":mount_id,"at":target,"z":pet.z,"roller":int(roller.id)};rolled_units[mount_id] = true
		if (allow_furniture or not contains_roller or ignore_rules) and (next_roller.is_empty() or int(top.get("id",0)) == int(next_roller.id)):
			on_roller.sort_custom(func(a,b):return float(a.z) > float(b.z))
			for item in on_roller:
				var id := int(item.id)
				if int(item.x) != source.x or int(item.y) != source.y or offset > 0 or rolled_items.has(id):continue
				if item_guard.is_valid() and not item_guard.call(room,item,roller,target):continue
				item.x = target.x;item.y = target.y;item.z = float(item.z)+offset
				changes[id] = item.duplicate(true);rolled_items[id] = true
	return {"changes":changes.values(),"units":units.values(),"result":{"backend":"godot","rolledFurniture":changes.size(),"rolledUnits":units.size()}}

func needs_work(now: int) -> bool:
	if not enabled:return false
	for room in authority.runtime.rooms.values():
		if int(room.payload.get("rollerSpeed",4)) == -1 or room.get("mutating",false):continue
		if now >= int(next_cycle.get(int(room.id),0)) and room.payload.get("furniture",[]).any(func(item):return str(item.interaction_type) == "roller"):return true
	return false

func tick(now: int) -> Dictionary:
	if not enabled:return {}
	for room in authority.runtime.rooms.values():
		var id := int(room.id);var speed := int(room.payload.get("rollerSpeed",4))
		if speed == -1 or room.get("mutating",false) or now < int(next_cycle.get(id,0)):continue
		if not room.payload.get("furniture",[]).any(func(item):return str(item.interaction_type) == "roller"):continue
		next_cycle[id] = now+speed_delay(speed)
		var preview := plan(room,room.payload.furniture,no_rules,maximum_avatars)
		if preview.has("error"):return preview
		if preview.changes.is_empty() and preview.units.is_empty():return {"backend":"godot","unchanged":true}
		return await mutation.apply(id,0,0,"","room.roller.cycle",{},func(live,items):return plan(live,items,no_rules,maximum_avatars,before_item,before_unit))
	return {}
