extends RefCounted
## PetPlaceEvent geometry. A visitor's requested tile is intentionally ignored.
const Geometry = preload("res://room_geometry.gd")
static func walkable(tile: Dictionary) -> bool: return not tile.is_empty() and int(tile.state) == Geometry.State.OPEN
static func choose(geometry, player: Vector2i, direction: int, requested: Vector2i, owner: bool) -> Dictionary:
	var at := requested; var warnings: Array = []
	if requested == Vector2i.ZERO or not owner:
		at = player+Geometry.DIRECTIONS[posmod(direction,8)]
		if not walkable(geometry.tiles.get(at,{})):
			warnings.append(4); at = player if walkable(geometry.tiles.get(player,{})) else geometry.door
	var tile: Dictionary = geometry.tiles.get(at,{})
	if not walkable(tile) or not bool(tile.allow_stack): return {"error":"pet_tile_invalid","code":3,"warnings":warnings}
	# The original sets SIT before lookAtPoint, so a newly allocated pet unit
	# keeps its default north body direction. Only its head may turn one step.
	var facing := Geometry.facing(at,player)
	return {"at":at,"z":float(tile.stack),"direction":0,"head_direction":facing if facing <= 1 else 0,"warnings":warnings}
