extends RefCounted
## Pure original movement planning. SQL/runtime authority publishes this plan
## only after it has committed; actors and input furniture are never mutated.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const Codec = preload("res://wired_movement_codec.gd")
static func short_value(value: int) -> int:return wrapi(value,-32768,32768)
static func int_value(value: int) -> int:
	var bits := value&0xffffffff
	return bits-4294967296 if bits>2147483647 else bits
static func pick(count: int,random: Callable) -> int:return posmod(int(random.call(count)),count) if random.is_valid() and count>0 else randi_range(0,maxi(0,count-1))
static func at(item: Dictionary) -> Vector2i:return Vector2i(int(item.x),int(item.y))
static func tile_front(origin: Vector2i,direction: int,offset := 0) -> Vector2i:
	var value := direction%8
	var delta: Vector2i = Geometry.DIRECTIONS[value] if value>=0 else Vector2i.ZERO
	var distance := maxi(0,offset+1)
	return Vector2i(short_value(origin.x+delta.x*distance),short_value(origin.y+delta.y*distance))
static func all_units(room: Dictionary) -> Array:return room.get("actors",{}).values()+room.get("inhabitants",{}).values()
static func units_at(room: Dictionary,point: Vector2i,users_only := false) -> Array:
	return all_units(room).filter(func(unit):return unit.at==point and (not users_only or int(unit.get("unit_type",1))==1))
static func build(room: Dictionary,items: Array) -> Dictionary:
	var geometry = room.geometry.clone_layout()
	for tile in geometry.tiles.values():tile.units = 0
	var rebuilt := Furniture.rebuild(geometry,items)
	if rebuilt.has("error"):return rebuilt
	for unit in all_units(room):
		if geometry.tiles.has(unit.at):geometry.tiles[unit.at].units += 1
	rebuilt.geometry = geometry;return rebuilt
static func fits_map(geometry,item: Dictionary,target: Vector2i,rotation: int) -> bool:
	var cells := Furniture.cells(item,target,rotation)
	return not cells.is_empty() and cells.all(func(cell):return geometry.tiles.has(cell) and int(geometry.tiles[cell].state)!=Geometry.State.INVALID)
static func stack_at(geometry,items: Array,point: Vector2i,exclude := 0) -> float:
	var top := Furniture.top(items,point,exclude)
	if top.is_empty():return float(geometry.tiles.get(point,{}).get("z",0.0))
	return float(top.z)+(0.0 if str(top.allow_sit)=="1" else Furniture.current_height(top)) if str(top.allow_stack)=="1" else -1.0
static func fits(room: Dictionary,items: Array,item: Dictionary,target: Vector2i,rotation: int,check_units: bool,under: bool) -> bool:
	var built := build(room,items)
	if built.has("error") or not fits_map(built.geometry,item,target,rotation):return false
	var same := target==at(item)
	for cell in Furniture.cells(item,target,rotation):
		var top := Furniture.top(items,cell,int(item.id));var tile: Dictionary = built.geometry.tiles[cell]
		if not top.is_empty() and str(top.allow_stack)!="1" and not bool(tile.allow_stack):return false
		if check_units and not same and int(tile.units)>0 and not (under and (Furniture.walkable(item) or str(item.allow_sit)=="1" or str(item.allow_lay)=="1")):return false
	return true
static func standard(room: Dictionary,items: Array,item: Dictionary,target: Vector2i,rotation: int,under: bool) -> Dictionary:
	if not fits(room,items,item,target,rotation,true,under):return {}
	var built := build(room,items)
	if built.has("error"):return {}
	var candidate: Dictionary = item.duplicate(true)
	# Base allow_walk can be false for a dynamically open gate. The original
	# under-placement rule calls isWalkable(), not just the base SQL flag.
	if Furniture.walkable(item):candidate.allow_walk = "1"
	var planned := Furniture.placement(built.geometry,items,candidate,target,rotation,under,true,40.0)
	if planned.has("error"):return {}
	var changed: Dictionary = item.duplicate(true)
	for field in ["x","y","z","rot"]:changed[field] = planned[field]
	return changed
static func new_rotation(item: Dictionary,mode: int,random: Callable = Callable()) -> int:
	var current := int(item.rot);var maximum := int(item.get("native_rotations",4))
	if maximum==2:return 4 if current==0 else 0
	if maximum==1:return current
	if maximum>4:
		if mode==1:return 0 if current==maximum-1 else current+1
		if mode==2:return current-1 if current>0 else maximum-1
	else:
		if mode==1:return posmod(current+2,8)
		if mode==2:return posmod(current-2,8)
	if mode==3:
		var available: Array = []
		for value in maxi(0,maximum):
			var rotation := value if maximum>4 else value*2
			if rotation!=current:available.append(rotation)
		if not available.is_empty():return int(available[pick(available.size(),random)])
	return current
static func move_rotate_delta(mode: int,random: Callable) -> Vector2i:
	var value := 0
	if mode==1:value = pick(4,random)*2
	elif mode==2:value = 2 if pick(2,random)==1 else 6
	elif mode==3:value = 0 if pick(2,random)==1 else 4
	elif mode==4:value = 4
	elif mode==5:value = 2
	elif mode==7:value = 6
	var normal: Vector2i = Geometry.DIRECTIONS[value]
	return Vector2i(normal.x,-normal.y)
static func turn(direction: int,mode: int,random: Callable) -> int:
	match mode:
		1:return posmod(direction+1,8)
		2:return posmod(direction+2,8)
		3:return posmod(direction+7,8)
		4:return posmod(direction+6,8)
		5:return posmod(direction+4,8)
		6:return pick(8,random)
	return direction
static func toward(origin: Vector2i,target: Vector2i) -> int:
	if target.x==origin.x:return 4 if origin.y<target.y else 0
	if target.y==origin.y:return 2 if origin.x<target.x else 6
	var delta := target-origin
	return (2 if delta.x>0 else 6) if delta.x>delta.y else (4 if delta.y>0 else 0)
static func available(room: Dictionary,items: Array,item: Dictionary) -> Array:
	var built := build(room,items);var result: Array = []
	if built.has("error"):return result
	for direction in [0,2,4,6]:
		var target := tile_front(at(item),direction);var tile: Dictionary = built.geometry.tiles.get(target,{})
		if tile.is_empty() or int(tile.state) in [Geometry.State.BLOCKED,Geometry.State.INVALID] or not bool(tile.allow_stack) or not fits_map(built.geometry,item,target,int(item.rot)):continue
		var top := Furniture.top(items,target)
		if not top.is_empty() and str(top.allow_stack)!="1":continue
		result.append(direction)
	return result
static func xyz_values(message: String) -> Dictionary:
	var result := {"x":0,"y":0,"z":0.0}
	for token in message.replace(" ","").split(",",false):
		if token.begins_with("x:") or token.begins_with("y:"):
			var raw := token.substr(2)
			if Furniture.java_integer(raw):result[token.substr(0,1)] = int(raw)
		elif token.begins_with("z:"):
			var raw := token.substr(2)
			if raw.is_valid_float() and is_finite(float(raw)):result.z = float(raw)
	return result
static func assign(items: Array,changed: Dictionary):
	for position in items.size():
		if int(items[position].id)==int(changed.id):items[position] = changed;return
static func add_change(output: Dictionary,former: Dictionary,item: Dictionary,slide: bool):
	var id := int(item.id)
	if not output.has(id):output[id] = {"former":former.duplicate(true),"item":item,"slide":slide}
	else:output[id].item = item;output[id].slide = bool(output[id].slide) and slide
static func collision(output: Array,unit: Dictionary,item: Dictionary,delay := 0):output.append({"actorId":int(unit.id),"itemId":int(item.id),"delay":delay})

static func plan(kind: String,configuration: Dictionary,room: Dictionary,source_items: Array,actor: Dictionary = {},prior_memory: Dictionary = {},random: Callable = Callable(),extra: Dictionary = {},under := false) -> Dictionary:
	var items: Array = source_items.duplicate(true);var index := {};var changes := {};var collisions: Array = [];var memory := prior_memory.duplicate(true);var config := configuration.duplicate(true)
	for item in items:index[int(item.id)] = item
	for key in ["lastDirections","indexOffsets"]:
		if not memory.has(key):memory[key] = {}
	if not memory.has("cooldowns"):memory.cooldowns = []
	var selected: Array = []
	if kind=="wf_act_move_to_dir":
		config.items = configuration.get("items",[]).filter(func(entry):return index.has(int(entry.item_id)))
		selected = config.items.map(func(entry):return int(entry.item_id))
	else:
		config.itemIds = configuration.get("itemIds",[]).filter(func(id):return index.has(int(id)))
		selected = config.itemIds.duplicate()
	var executed := kind!="wf_act_move_to_dir" and (kind!="wf_act_move_furni_to" or not selected.is_empty())
	if kind=="wf_act_tp_furni_to_habbo" and (actor.is_empty() or int(actor.get("unit_type",1))!=1):return {"executed":false,"changes":[],"items":items,"collisions":[],"memory":memory,"configuration":config}
	if kind=="wf_act_move_to_dir":
		# Original decides every item's next direction before moving any item.
		for entry in config.items:
			var item: Dictionary = index[int(entry.item_id)];var direction := Codec.DIRECTIONS.find(str(entry.direction));var target := tile_front(at(item),direction)
			for _attempt in range(1,8):
				if fits(room,items,item,target,int(item.rot),false,under):break
				direction = turn(direction,int(config.get("blocked_action",0)),random);target = tile_front(at(item),direction)
			entry.direction = Codec.DIRECTIONS[direction]
	for id_value in selected:
		var id := int(id_value);var item: Dictionary = index[id]
		if str(item.get("type","s"))!="s":continue
		var former: Dictionary = item.duplicate(true);var changed := {};var slide := true
		match kind:
			"wf_act_move_rotate":
				if id in memory.cooldowns:continue
				var rotation := new_rotation(item,int(config.get("rotation",0)),random) if int(config.get("rotation",0))>0 else int(item.rot)
				var target := at(item)+(move_rotate_delta(int(config.get("direction",0)),random) if int(config.get("direction",0))>0 else Vector2i.ZERO)
				if target==at(item) and rotation==int(item.rot):continue
				changed = standard(room,items,item,target,rotation,under);slide = rotation==int(item.rot)
				if not changed.is_empty():memory.cooldowns.append(id)
			"wf_act_chase":
				var target_unit := {};var adjacent := false
				for distance in [1,2,3]:
					for direction in [0,2,4,6]:
						var units := units_at(room,tile_front(at(item),direction,distance-1))
						if not units.is_empty():target_unit = units[0];adjacent = distance==1;break
					if not target_unit.is_empty():break
				if adjacent:collision(collisions,target_unit,item);continue
				var choices := available(room,items,item);var direction := toward(at(item),target_unit.at) if not target_unit.is_empty() else -1
				if direction not in choices:direction = -1
				if direction<0:
					if choices.is_empty():continue
					var last := int(memory.lastDirections.get(id,-1));var opposite := posmod(last+4,8)
					if choices.size()==1:direction = int(choices[0])
					elif choices.size()==2 and last>=0:direction = int(choices[1] if int(choices[0])==opposite else choices[0])
					else:
						if last>=0:choices.erase(opposite)
						direction = int(choices[pick(choices.size(),random)])
				memory.lastDirections[id] = direction
				changed = standard(room,items,item,tile_front(at(item),direction),int(item.rot),under)
			"wf_act_flee":
				var target_unit := {};var shortest := INF
				for unit in all_units(room):
					var distance := Vector2(unit.at-at(item)).length()
					if distance<shortest:shortest = distance;target_unit = unit
				if target_unit.is_empty():continue
				if shortest<=1.0:collision(collisions,target_unit,item,500);continue
				changed = standard(room,items,item,tile_front(at(item),posmod(toward(at(item),target_unit.at)+4,8)),int(item.rot),under)
			"wf_act_dont_chase","wf_act_dont_chase_top":
				if kind=="wf_act_dont_chase":
					for direction in [0,2,4,6]:
						var units := units_at(room,tile_front(at(item),direction),true)
						if not units.is_empty():collision(collisions,units[0],item);break
				var units := units_at(room,at(item),true)
				if not units.is_empty():collision(collisions,units[0],item)
				continue
			"wf_act_move_to_dir":
				var entries: Array = config.items.filter(func(entry):return int(entry.item_id)==id)
				var entry: Dictionary = entries[0];var target := tile_front(at(item),Codec.DIRECTIONS.find(str(entry.direction)))
				if int(item.rot)!=int(entry.rotation) and fits(room,items,item,target,int(entry.rotation),false,under):
					var restored := standard(room,items,item,target,int(entry.rotation),under)
					if not restored.is_empty():add_change(changes,former,restored,false);assign(items,restored);index[id] = restored;item = restored
				var occupied := false
				for cell in Furniture.cells(item,target,int(item.rot)):
					var units := units_at(room,cell)
					if not units.is_empty():occupied = true
					if cell==target:
						for unit in units:collision(collisions,unit,item)
				if occupied:continue
				changed = standard(room,items,item,target,int(item.rot),under)
			"wf_act_move_furni_xyz":
				var delta := xyz_values(str(config.get("message","")));var target := Vector2i(short_value(int_value(int(item.x)+int(delta.x))),short_value(int_value(int(item.y)+int(delta.y))))
				if not fits_map(room.geometry,item,target,int(item.rot)):continue
				changed = item.duplicate(true);changed.x = target.x;changed.y = target.y;changed.z = clampf(float(item.z)+float(delta.z),0.0,40.0);slide = false
			"wf_act_tp_furni_to_habbo":
				if Codec.forbidden(item) or not fits_map(room.geometry,item,actor.at,int(item.rot)):continue
				changed = item.duplicate(true);changed.x = actor.at.x;changed.y = actor.at.y;changed.z = stack_at(room.geometry,items,actor.at,id)
			"wf_act_raise_furni","wf_act_lower_furni":
				var height := float(item.z)+int(config.get("offset",0))+(0.5 if kind=="wf_act_raise_furni" else -0.5)
				if (kind=="wf_act_raise_furni" and height>40.0) or (kind=="wf_act_lower_furni" and height<0.0):break
				changed = item.duplicate(true);changed.z = height
			"wf_act_move_furni_to":continue
			_:return {"error":"wired_movement_kind_unknown"}
		if not changed.is_empty():
			if str(changed.interaction_type) in ["teleport","teleporttile","hopper","club_hopper","club_teleporttile","costume_hopper","onewaygate","guild_gate","roller"]:changed.extra_data = "0"
			add_change(changes,former,changed,slide);assign(items,changed);index[id] = changed
	if kind=="wf_act_move_furni_to" and not selected.is_empty():
		var sources: Array = extra.get("triggerItemIds",[int(extra.get("triggerItemId",0))])
		for raw in sources:
			if not index.has(int(raw)):continue
			var item: Dictionary = index[int(raw)]
			if str(item.get("type","s"))!="s":continue
			var target_item: Dictionary = index[int(selected[pick(selected.size(),random)])];var target_id := int(target_item.id)
			var offset := int_value(int(memory.indexOffsets[target_id])+int(config.get("spacing",1))) if memory.indexOffsets.has(target_id) else 0
			var target := tile_front(at(target_item),int(config.get("direction",0)),offset);var built := build(room,items)
			if built.has("error"):return built
			if not built.geometry.tiles.has(target) or not bool(built.geometry.tiles[target].allow_stack):offset = 0;target = tile_front(at(target_item),int(config.get("direction",0)),0)
			if not built.geometry.tiles.has(target):continue
			var changed: Dictionary = item.duplicate(true);changed.x = target.x;changed.y = target.y;changed.z = float(built.geometry.tiles[target].stack)
			add_change(changes,item,changed,true);assign(items,changed);index[int(item.id)] = changed;memory.indexOffsets[target_id] = offset
	return {"executed":executed,"items":items,"changes":changes.values(),"collisions":collisions,"memory":memory,"configuration":config}
