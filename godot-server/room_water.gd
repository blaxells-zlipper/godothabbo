extends RefCounted
## Original InteractionWater twelve-bit shore mask and water-item coverage.
## Derived states use current original footprints and are persisted with moves.
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const OFFSETS := [Vector2i(-1,-1),Vector2i(0,-1),Vector2i(1,-1),Vector2i(2,-1),Vector2i(-1,0),Vector2i(2,0),Vector2i(-1,1),Vector2i(2,1),Vector2i(-1,2),Vector2i(0,2),Vector2i(1,2),Vector2i(2,2)]
const CORNERS := [0,3,8,11]
static func is_water(item: Dictionary) -> bool:return str(item.get("interaction_type","")) == "water"
static func contains(item: Dictionary,at: Vector2i) -> bool:return Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)).has(at)
static func deep(item: Dictionary) -> bool:return str(item.item_name).to_lower() == "bw_water_2"
static func mask(item: Dictionary,waters: Array,geometry,lookup: Dictionary = {}) -> String:
	var origin := Vector2i(int(item.x),int(item.y));var result := 0
	for index in OFFSETS.size():
		var at: Vector2i = origin+OFFSETS[index];var corner := index in CORNERS;var connected := false
		var candidates: Array = waters if lookup.is_empty() else lookup.get(at,[])
		for other in candidates:
			if float(other.z) < float(item.z) or not contains(other,at):continue
			if (not corner or deep(item)) and deep(other) != deep(item):continue
			connected = true;break
		if not connected and not corner:
			var tile: Dictionary = geometry.tiles.get(at,{})
			connected = tile.is_empty() or int(tile.state) == Geometry.State.INVALID
		if connected:result |= 1 << (11-index)
	return str(result)
static func covered(item: Dictionary,waters: Array,lookup: Dictionary = {}) -> bool:
	for at in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):
		if not lookup.is_empty():
			if not lookup.has(at):return false
		elif not waters.any(func(water):return contains(water,at)):return false
	return true
static func prepare(items: Array,geometry) -> Array:
	var waters: Array = items.filter(func(item):return is_water(item));var changed: Array = []
	var lookup := {}
	for water in waters:
		for at in Furniture.cells(water,Vector2i(int(water.x),int(water.y)),int(water.rot)):
			if not lookup.has(at):lookup[at] = []
			lookup[at].append(water)
	for item in items:
		var kind := str(item.interaction_type)
		if kind not in ["water","water_item"]:continue
		var value := mask(item,waters,geometry,lookup) if kind == "water" else "1" if covered(item,waters,lookup) else "0"
		if str(item.extra_data) != value:item.extra_data = value;changed.append(item)
	return changed
