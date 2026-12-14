extends RefCounted
## RoomLayout/RoomTile semantics from the installed emulator. All room units
## share this path search; diagonals require at least one open lateral.
enum State { OPEN, BLOCKED, INVALID, SIT, LAY }
const DIRECTIONS := [Vector2i(0,-1),Vector2i(1,-1),Vector2i(1,0),Vector2i(1,1),Vector2i(0,1),Vector2i(-1,1),Vector2i(-1,0),Vector2i(-1,-1)]
const CARDINAL := [Vector2i(-1,0),Vector2i(1,0),Vector2i(0,-1),Vector2i(0,1)]
const DIAGONAL := [Vector2i(1,1),Vector2i(-1,-1),Vector2i(-1,1),Vector2i(1,-1)]
var tiles: Dictionary = {}
var width := 0
var height := 0
var door := Vector2i.ZERO
var door_z := 0.0
var door_direction := 2
var diagonal := true
var allow_falling := true
var max_step := 1.1
var walkthrough := false
var max_path_ms := 0

func clone_layout():
	var result = get_script().new()
	for key in ["width","height","door","door_z","door_direction","diagonal","allow_falling","max_step","walkthrough","max_path_ms"]:result.set(key,get(key))
	result.tiles = tiles.duplicate(true)
	return result

static func short16(number: int) -> int:
	return posmod(number+32768,65536)-32768

func parse(model: String, entrance := Vector2i.ZERO, rotation := 2) -> bool:
	tiles.clear(); width = 0; height = 0
	var rows: Array = Array(model.replace("\n","").split("\r",true))
	# Java String.split discards trailing empty rows.
	while not rows.is_empty() and str(rows[-1]).is_empty(): rows.pop_back()
	if rows.is_empty(): return false
	width = str(rows[0]).length(); height = rows.size()
	if width <= 0 or height <= 0 or width*height > 65536: return false
	for y in range(height):
		var row: String = rows[y]
		if row.length() != width: continue
		for x in range(width):
			var character := row.substr(x,1).strip_edges().to_lower()
			var level := 0
			if not character.is_empty() and character != "x": level = character.to_int() if character.is_valid_int() else 10+"ABCDEFGHIJKLMNOPQRSTUVWXYZ".find(character.to_upper())
			var state := State.INVALID if character == "x" else State.OPEN
			tiles[Vector2i(x,y)] = {"x":x,"y":y,"z":level,"stack":float(level),"state":state,"allow_stack":state != State.INVALID,"units":0,"diagonal":false,"g":0,"h":0}
	door = entrance; door_direction = posmod(rotation,8); door_z = 0
	if not tiles.has(door): return false
	tiles[door].allow_stack = false
	var front: Vector2i = door+DIRECTIONS[door_direction]
	if tiles.has(front) and int(tiles[front].state) != State.INVALID and (door_z != float(tiles[front].z) or int(tiles[door].state) != int(tiles[front].state)):
		door_z = float(tiles[front].z); tiles[door].state = State.OPEN
	return true

func set_stack(at: Vector2i, value: float) -> void:
	if not tiles.has(at): return
	var tile: Dictionary = tiles[at]
	if int(tile.state) == State.INVALID: tile.stack = 32767.0; tile.allow_stack = false; return
	if value >= 0 and value != 32767: tile.stack = value; tile.allow_stack = true
	else: tile.stack = float(tile.z); tile.allow_stack = false

func relative_height(at: Vector2i) -> int:
	if not tiles.has(at) or int(tiles[at].state) == State.INVALID: return 32767
	return short16(int(float(tiles[at].stack)*256)) if bool(tiles[at].allow_stack) else 16384

func tile_copy(at: Vector2i) -> Dictionary:
	return tiles[at].duplicate() if tiles.has(at) else {}

func find_tile(open: Dictionary, at: Vector2i) -> Dictionary:
	return open[at] if open.has(at) else tile_copy(at)

static func position(tile: Dictionary) -> Vector2i:
	return Vector2i(int(tile.x),int(tile.y))

static func facing(from: Vector2i, to: Vector2i) -> int:
	var delta := to-from
	for i in range(8):
		if DIRECTIONS[i] == Vector2i(signi(delta.x),signi(delta.y)): return i
	return 0

static func can_walk(tile: Dictionary, overrides: Dictionary) -> bool:
	return not tile.is_empty() and (overrides.has(position(tile)) or int(tile.state) not in [State.BLOCKED,State.INVALID])

func adjacent(open: Dictionary, current: Dictionary, target: Dictionary, overrides: Dictionary) -> Array:
	var result: Array = []
	var at := position(current)
	for offset in CARDINAL:
		var next := find_tile(open,at+offset)
		if can_walk(next,overrides) and (int(next.state) != State.SIT or float(target.stack)-float(current.stack) <= 2.0):
			next.diagonal = false; result.append(next)
	if diagonal:
		for offset in DIAGONAL:
			var side_x := find_tile(open,at+Vector2i(offset.x,0))
			var side_y := find_tile(open,at+Vector2i(0,offset.y))
			if side_x.is_empty() or side_y.is_empty() or (int(side_x.state) != State.OPEN and int(side_y.state) != State.OPEN): continue
			var next := find_tile(open,at+offset)
			if can_walk(next,overrides) and (int(next.state) != State.SIT or float(target.stack)-float(current.stack) <= 2.0):
				next.diagonal = true; result.append(next)
	return result

func path(from: Vector2i, to: Vector2i, overrides: Dictionary = {}, retry := false, goal: Variant = null) -> Variant:
	if not tiles.has(from) or not tiles.has(to) or from == to or int(tiles[to].state) == State.INVALID: return []
	var goal_at: Vector2i = to if goal == null else goal
	var open := {}; var order: Array[Vector2i] = [from]; var closed := {}
	var started := Time.get_ticks_usec()
	open[from] = tile_copy(from)
	while not order.is_empty():
		if max_path_ms > 0 and Time.get_ticks_usec()-started > max_path_ms*1000: return null
		var cheapest := 0
		for i in range(1,order.size()):
			var node: Dictionary = open[order[i]]; var best: Dictionary = open[order[cheapest]]
			if int(node.g)+int(node.h) < int(best.g)+int(best.h): cheapest = i
		var current: Dictionary = open[order[cheapest]]; var at := position(current)
		if at == to:
			var route: Array = []; var cursor: Dictionary = current
			while not cursor.is_empty():
				route.push_front(position(cursor))
				if not cursor.has("previous") or position(cursor.previous) == from: return route
				cursor = cursor.previous
			return route
		closed[at] = true; order.remove_at(cheapest)
		if not order.has(at): open.erase(at)
		for next in adjacent(open,current,tiles[to],overrides):
			var destination := position(next)
			if closed.has(destination): continue
			var override := overrides.has(destination)
			var step_height := float(next.stack)-float(current.stack)
			if not override and (int(next.state) == State.BLOCKED or (int(next.state) in [State.SIT,State.LAY] and destination != goal_at) or (not allow_falling and step_height < -max_step) or (int(next.state) == State.OPEN and step_height > max_step) or (int(next.units) > 0 and Vector2(destination-door).length() > 2.0 and (not retry or not walkthrough or destination == goal_at))):
				closed[destination] = true; order.erase(destination)
				if not order.has(destination): open.erase(destination)
				continue
			var cost := short16(int(current.g)+(14 if bool(next.diagonal) else 10))
			if override or not open.has(destination):
				next.previous = current
				var target := find_tile(open,to)
				next.h = short16((absi(int(next.x)-int(target.x))+absi(int(next.y)-int(target.y)))*(14 if bool(target.diagonal) else 10))
				next.g = cost; open[destination] = next; order.append(destination)
			elif int(next.g) > int(current.g)+(14 if bool(next.diagonal) else 10):
				next.previous = current; next.g = cost
	if walkthrough and not retry: return path(from,to,overrides,true,goal_at)
	return null
