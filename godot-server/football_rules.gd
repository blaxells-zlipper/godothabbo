extends RefCounted
## Original room-football motion rules. No SQL or public arbitrary kick speed.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const COLORS := ["blue","green","red","yellow"]
static func ball(kind: String) -> bool:return kind in ["football","customfootball"]
static func goal(kind: String) -> bool:return kind.trim_prefix("football_goal_") in COLORS and kind.begins_with("football_goal_")
static func counter(kind: String) -> bool:return kind.trim_prefix("football_counter_") in COLORS and kind.begins_with("football_counter_")
static func velocity(mode: String,remaining: int,walked: int,state: String,custom := false) -> int:
	if custom:return 1 if mode in ["walk_on","drag"] else 0
	match mode:
		"walk_on":
			if remaining == 0 and walked == 2 and state == "1":return 0
			return 6 if remaining == 0 and walked == 1 else 1
		"walk_off":return 6 if remaining == 0 and walked == 0 else 1
		"drag":return 0 if remaining == 0 and walked == 2 else 1
		"tackle":return 4
	return 0
static func delay(step: int,total: int,custom := false) -> int:
	if custom:return 500 if total == 1 else 100+step*100
	return 125 if total > 4 and step <= 4 else 500
static func direction(mode: String,body: int,at: Vector2i,following: Vector2i) -> int:
	return posmod(Geometry.facing(at,following)+4,8) if mode == "walk_off" else posmod(body,8)
static func bounce(value: int,valid: Callable) -> int:
	var choices := {1:[7,3,5],3:[5,1,7],5:[3,7,1],7:[1,5,3]}
	if choices.has(value):
		for next in choices[value].slice(0,2):
			if valid.call(next):return next
		return int(choices[value][2])
	return {0:4,2:6,4:0,6:2}.get(value,4)
static func goal_entry(rotation: int,moving: int) -> bool:
	match rotation:
		0:return moving > 2 and moving < 6
		2:return moving > 4
		4:return moving > 6 or moving < 2
		6:return moving > 0 and moving < 4
	return true
static func valid_move(room: Dictionary,item: Dictionary,from: Vector2i,to: Vector2i,items: Array) -> bool:
	var tile: Dictionary = room.geometry.tiles.get(to,{})
	if tile.is_empty() or int(tile.state) == Geometry.State.INVALID:return false
	var present: Array = items.filter(func(other):return int(other.id) != int(item.id) and str(other.type) == "s" and Furniture.cells(other,Vector2i(int(other.x),int(other.y)),int(other.rot)).has(to))
	return valid_at(room,item,from,to,present,Furniture.top(present,to))
static func valid_at(room: Dictionary,item: Dictionary,from: Vector2i,to: Vector2i,present: Array,top: Dictionary) -> bool:
	var tile: Dictionary = room.geometry.tiles.get(to,{})
	if tile.is_empty() or int(tile.state) == Geometry.State.INVALID:return false
	if top.is_empty():return true
	for other in present:
		if str(other.allow_stack) != "1":return false
	var base_height := float(top.stack_height);base_height = .000001 if base_height == 0 else base_height
	# Original compares the decimal difference with BigDecimal(1.65), whose
	# binary-double value lies just below the exact decimal boundary.
	if float(top.z)+base_height-float(item.z) >= 1.65:return false
	if goal(str(top.interaction_type)) and not goal_entry(int(top.rot),Geometry.facing(from,to)):return false
	return str(top.allow_stack) == "1"
static func score(value: int,amount: int) -> int:
	var result := (value+amount+2147483648)%4294967296-2147483648
	return 0 if result > 99 else 99 if result < 0 else result
