extends RefCounted
## Server-owned, room-generation-scoped Wired clocks. No client clock or event
## payload is accepted. Call save/reset only after the configuration commits.
## Scheduling uses monotonic milliseconds, avoiding wall-clock corrections.
const REPEAT := ["wf_trg_periodically","wf_trg_period_long"]
const ONCE := ["wf_trg_at_given_time","wf_trg_at_time_long"]
var rooms: Dictionary = {}
var next_generation := 0
var next_instance := 0

static func java_int(value: int) -> int:
	var bits := value & 0xffffffff
	return bits-4294967296 if bits > 2147483647 else bits

static func decode(kind: String, raw: String) -> Dictionary:
	if kind not in REPEAT+ONCE:return {"error":"wired_clock_not_supported"}
	var field := "repeatTime" if kind in REPEAT else "executeTime"
	var value := 0
	if raw.begins_with("{"):
		var parsed: Variant = JSON.parse_string(raw)
		if not parsed is Dictionary:return {"error":"wired_clock_data_invalid"}
		var number: Variant = parsed.get(field,0)
		if not (number is int or number is float) or not is_finite(float(number)) or float(number) != floor(float(number)) or float(number) < -2147483648.0 or float(number) > 2147483647.0:return {"error":"wired_clock_data_invalid"}
		value = int(number)
	elif not raw.is_empty():
		if not raw.is_valid_int():return {"error":"wired_clock_data_invalid"}
		value = int(raw)
		if value < -2147483648 or value > 2147483647:return {"error":"wired_clock_data_invalid"}
	var long_repeat := kind == "wf_trg_period_long"
	if value < (5000 if long_repeat else 500):value = 100000 if long_repeat else 10000
	return {field:value}

static func saved(kind: String, parameter: int) -> Dictionary:
	if kind not in REPEAT+ONCE:return {"error":"wired_clock_not_supported"}
	if parameter < -2147483648 or parameter > 2147483647:return {"error":"wired_clock_parameter_invalid"}
	var value := java_int(parameter*(5000 if kind == "wf_trg_period_long" else 500))
	if kind == "wf_trg_periodically":value = maxi(500,value)
	return {"repeatTime" if kind in REPEAT else "executeTime":value}

func install(room_id: int, nodes: Array, now_ms: int) -> int:
	next_generation += 1
	rooms[room_id] = {"generation":next_generation,"nodes":{},"tileLastTick":{}}
	for node in nodes:add(room_id,node,now_ms)
	return next_generation

func add(room_id: int, node: Dictionary, now_ms: int, schedule_once := true) -> void:
	var kind := str(node.interaction)
	if kind not in REPEAT+ONCE or not rooms.has(room_id):return
	next_instance += 1
	var state := {"id":int(node.id),"interaction":kind,"x":int(node.x),"y":int(node.y),"data":node.configuration.duplicate(true),"counter":0,"taskId":1 if schedule_once else 0,"instance":next_instance}
	if kind in ONCE and schedule_once:state.due = now_ms+maxi(0,int(state.data.get("executeTime",10000)))
	rooms[room_id].nodes[int(node.id)] = state

func remove(room_id: int, item_id: int) -> void:
	if rooms.has(room_id):rooms[room_id].nodes.erase(item_id)

func unload(room_id: int) -> void:rooms.erase(room_id)

func move(room_id: int, item_id: int, x: int, y: int) -> void:
	if not rooms.has(room_id) or not rooms[room_id].nodes.has(item_id):return
	rooms[room_id].nodes[item_id].x = x;rooms[room_id].nodes[item_id].y = y

func configure(room_id: int, item_id: int, data: Dictionary, now_ms: int) -> void:
	if not rooms.has(room_id) or not rooms[room_id].nodes.has(item_id):return
	var node: Dictionary = rooms[room_id].nodes[item_id]
	node.data = data.duplicate(true)
	if str(node.interaction) in REPEAT:node.counter = 0
	# The original long one-shot saves its new duration without restarting the
	# currently queued task. Explicit Reset Timers still replaces that task.
	elif str(node.interaction) == "wf_trg_at_given_time":reset(room_id,item_id,now_ms)

func frame(room_id: int, node: Dictionary) -> Dictionary:
	return {"roomId":room_id,"generation":int(rooms[room_id].generation),"itemId":int(node.id),"taskId":int(node.taskId),"instance":int(node.instance),"interaction":str(node.interaction),"triggerItemId":int(node.id) if str(node.interaction) in REPEAT else 0}

func reset(room_id: int, item_id: int, now_ms: int) -> Array:
	if not rooms.has(room_id) or not rooms[room_id].nodes.has(item_id):return []
	var node: Dictionary = rooms[room_id].nodes[item_id]
	if str(node.interaction) in REPEAT:
		node.counter = 0
		return [frame(room_id,node)]
	node.taskId += 1;node.due = now_ms+maxi(0,int(node.data.get("executeTime",10000)))
	return []

func cycle(room_id: int, now_ms: int) -> Array:
	if not rooms.has(room_id):return []
	var result: Array = [];var room: Dictionary = rooms[room_id]
	for node in room.nodes.values():
		var kind := str(node.interaction)
		if kind not in REPEAT:continue
		node.counter = java_int(int(node.counter)+500)
		var tile := Vector2i(int(node.x),int(node.y))
		if not room.tileLastTick.has(tile):room.tileLastTick[tile] = now_ms
		var threshold := 4950 if kind == "wf_trg_period_long" else 450
		if int(node.counter) >= int(node.data.get("repeatTime",100000 if kind == "wf_trg_period_long" else 10000)) and int(room.tileLastTick[tile]) < now_ms-threshold:
			node.counter = 0;room.tileLastTick[tile] = now_ms;result.append(frame(room_id,node))
	return result

func poll(now_ms: int) -> Array:
	var result: Array = []
	for room_id in rooms:
		for node in rooms[room_id].nodes.values():
			if node.has("due") and now_ms >= int(node.due):
				node.erase("due");result.append(frame(int(room_id),node))
	return result

func current(event: Dictionary) -> bool:
	var room: Dictionary = rooms.get(int(event.roomId),{})
	if room.is_empty() or int(room.generation) != int(event.generation):return false
	var node: Dictionary = room.nodes.get(int(event.itemId),{})
	return not node.is_empty() and int(node.taskId) == int(event.taskId) and int(node.instance) == int(event.get("instance",-1))
