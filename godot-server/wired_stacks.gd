extends RefCounted
## Private stack planner. Inputs must come from the native room authority.
## Effects require explicit implementation registration; metadata alone never
## authorizes an action. The authority executes jobs and confirms their result.
const Conditions = preload("res://wired_conditions.gd")
const Triggers = preload("res://wired_triggers.gd")
const EXTRAS := ["wf_xtra_or_eval","wf_xtra_random","wf_xtra_unseen"]
var definitions: Dictionary = {}
var effects: Dictionary = {}
var rooms: Dictionary = {}
var next_generation := 0
var next_job := 0
var next_node_version := 0
var random := RandomNumberGenerator.new()

func _init() -> void:
	var reference: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/wired-definitions.json"))
	for definition in reference.definitions:definitions[str(definition.interaction)] = definition
	random.randomize()

func register_effect(kind: String, requires_user: bool, cooldown_ms := 50) -> Dictionary:
	if not definitions.has(kind) or str(definitions[kind].kind) != "effect":return {"error":"wired_effect_unknown"}
	if cooldown_ms < 0:return {"error":"wired_effect_cooldown_invalid"}
	effects[kind] = {"requiresUser":requires_user,"cooldown":cooldown_ms}
	return {}

func install(room_id: int, nodes: Array, custom_enabled := false, hidden := false) -> Dictionary:
	var prepared := {}
	for raw in nodes:
		var ready := prepare_node(raw)
		if ready.has("error"):return ready
		if prepared.has(int(raw.id)):return {"error":"wired_node_invalid","itemId":int(raw.id)}
		prepared[int(raw.id)] = ready.node
	next_generation += 1
	rooms[room_id] = {"generation":next_generation,"nodes":prepared,"custom":custom_enabled,"hidden":hidden,"jobs":{}}
	return {"generation":next_generation}

func prepare_node(raw: Dictionary) -> Dictionary:
	var kind := str(raw.interaction);var id := int(raw.id)
	if id <= 0 or not definitions.has(kind):return {"error":"wired_node_invalid","itemId":id}
	var definition: Dictionary = definitions[kind]
	if str(definition.kind) == "trigger" and not Triggers.TYPES.has(kind):return {"error":"wired_trigger_authority_pending","itemId":id}
	if str(definition.kind) == "condition" and kind not in Conditions.BUILTINS+Conditions.PLUGINS:return {"error":"wired_condition_authority_pending","itemId":id}
	if str(definition.kind) == "extra" and kind not in EXTRAS:return {"error":"wired_extra_authority_pending","itemId":id}
	var node: Dictionary = raw.duplicate(true)
	next_node_version += 1
	node.definition = definition;node.configuration = raw.get("configuration",{}).duplicate(true)
	node.cooldown = -1000000;node.userCache = {};node.seen = [];node.state = "0";node.version = next_node_version
	return {"node":node}

func add(room_id: int, raw: Dictionary) -> Dictionary:
	if not rooms.has(room_id):return {"error":"wired_room_not_loaded"}
	var ready := prepare_node(raw)
	if ready.has("error"):return ready
	rooms[room_id].nodes[int(raw.id)] = ready.node
	return {}

func unload(room_id: int) -> void:rooms.erase(room_id)

func remove(room_id: int, item_id: int) -> void:
	if rooms.has(room_id):rooms[room_id].nodes.erase(item_id)

func move(room_id: int, item_id: int, x: int, y: int) -> void:
	if not rooms.has(room_id) or not rooms[room_id].nodes.has(item_id):return
	var node: Dictionary = rooms[room_id].nodes[item_id]
	node.x = x;node.y = y;node.seen.clear()
	# Pending effect tasks in the original refer to the physical object. Moving
	# does not cancel them; pickup/reload does retire the object identity.

func configure(room_id: int, item_id: int, configuration: Dictionary) -> void:
	if rooms.has(room_id) and rooms[room_id].nodes.has(item_id):rooms[room_id].nodes[item_id].configuration = configuration.duplicate(true)

static func actor_id(context: Dictionary) -> int:
	var actor: Dictionary = context.get("actor",{})
	return int(actor.get("roomUnitId",actor.get("id",-1)))

static func user_ready(node: Dictionary, actor: int, now_ms: int, cooldown := 50) -> bool:
	return actor == -1 or not node.userCache.has(actor) or now_ms-int(node.userCache[actor]) >= maxi(100,cooldown)

static func blink(room: Dictionary, node: Dictionary, actor: int, now_ms: int, output: Array) -> void:
	if not bool(room.hidden):
		node.state = "0" if str(node.state) == "1" else "1"
		output.append({"itemId":int(node.id),"state":str(node.state)})
	if actor != -1:node.userCache[actor] = now_ms

func conditions_match(nodes: Array, context: Dictionary, any_condition: bool) -> Dictionary:
	if nodes.is_empty():return {"matched":true}
	var groups := {};var all_and := true;var any_match := false
	for node in nodes:
		var verdict := Conditions.evaluate(str(node.interaction),node.configuration,context)
		if verdict.has("error"):return verdict
		var matched := bool(verdict.matched)
		any_match = any_match or matched
		if str(node.definition.operator) == "OR":
			var key := str(node.definition.get("type",""))
			groups[key] = bool(groups.get(key,false)) or matched
		else:all_and = all_and and matched
	return {"matched":any_match if any_condition else all_and and groups.values().all(func(value):return bool(value))}

func shuffled(values: Array) -> Array:
	var output := values.duplicate()
	for index in range(output.size()-1,0,-1):
		var other := random.randi_range(0,index);var swap: Variant = output[index]
		output[index] = output[other];output[other] = swap
	return output

func dispatch(room_id: int, event_type: String, context: Dictionary, now_ms: int, custom_interaction := "", only_item := 0) -> Dictionary:
	if not rooms.has(room_id):return {"error":"wired_room_not_loaded"}
	if event_type == "CUSTOM" and custom_interaction.is_empty() and only_item == 0:return {"matched":false,"jobs":[],"blinks":[],"whispers":[]}
	var room: Dictionary = rooms[room_id];var actor := actor_id(context)
	var tiles := {};var selected := {};var blinks: Array = [];var whispers: Array = [];var errors: Array = [];var matched := false
	for trigger in room.nodes.values():
		if str(trigger.definition.kind) != "trigger":continue
		if only_item > 0 and int(trigger.id) != only_item:continue
		if only_item == 0 and (str(trigger.definition.type) != event_type or event_type == "CUSTOM" and str(trigger.interaction) != custom_interaction):continue
		var tile := Vector2i(int(trigger.x),int(trigger.y))
		if tiles.has(tile):continue
		var globally_ready := now_ms-int(trigger.cooldown) >= 50
		if bool(room.custom):
			if not (globally_ready or actor > -1) or not user_ready(trigger,actor,now_ms):continue
		elif not globally_ready:continue
		var verdict := Triggers.evaluate(str(trigger.interaction),trigger.configuration,context)
		if verdict.has("error"):errors.append(verdict);continue
		if not bool(verdict.matched):continue
		if not str(verdict.get("whisper","")).is_empty():whispers.append({"actorId":actor,"text":str(verdict.whisper)})
		blink(room,trigger,actor,now_ms,blinks)
		var stack: Array = room.nodes.values().filter(func(node):return int(node.x) == tile.x and int(node.y) == tile.y)
		var extras: Array = stack.filter(func(node):return str(node.definition.kind) == "extra")
		var condition_nodes: Array = stack.filter(func(node):return str(node.definition.kind) == "condition")
		var checked := conditions_match(condition_nodes,context,extras.any(func(node):return str(node.interaction) == "wf_xtra_or_eval"))
		if checked.has("error"):errors.append(checked);continue
		if not bool(checked.matched):continue
		var effect_nodes: Array = stack.filter(func(node):return str(node.definition.kind) == "effect")
		var missing: Array = effect_nodes.filter(func(node):return not effects.has(str(node.interaction)))
		if not missing.is_empty():errors.append({"error":"wired_effect_authority_pending","itemIds":missing.map(func(node):return int(node.id))});continue
		trigger.cooldown = now_ms
		for extra in extras:blink(room,extra,actor,now_ms,blinks)
		var random_one: bool = extras.any(func(node):return str(node.interaction) == "wf_xtra_random")
		var unseen: Array = extras.filter(func(node):return str(node.interaction) == "wf_xtra_unseen")
		if random_one or not unseen.is_empty():effect_nodes = shuffled(effect_nodes)
		if not unseen.is_empty():
			var extra: Dictionary = unseen[0]
			# Source toggles unseen once more even for hidden Wired.
			extra.state = "0" if str(extra.state) == "1" else "1"
			var choices: Array = effect_nodes.filter(func(node):return not extra.seen.has(int(node.id)))
			if choices.is_empty():extra.seen.clear();choices = effect_nodes
			if not choices.is_empty():selected[int(choices[0].id)] = choices[0];extra.seen.append(int(choices[0].id))
		else:
			for effect in effect_nodes:
				var fresh := not selected.has(int(effect.id));selected[int(effect.id)] = effect
				if random_one and fresh:break
		tiles[tile] = true;matched = true
	var jobs: Array = []
	for node in selected.values():
		var capability: Dictionary = effects[str(node.interaction)]
		var ready := now_ms-int(node.cooldown) >= int(capability.cooldown)
		if not ready and not (actor != -1 and bool(capability.requiresUser) and bool(room.custom) and user_ready(node,actor,now_ms,int(capability.cooldown))):continue
		if bool(capability.requiresUser) and actor == -1:continue
		next_job += 1
		var job := {"jobId":next_job,"roomId":room_id,"generation":int(room.generation),"itemId":int(node.id),"version":int(node.version),"interaction":str(node.interaction),"actorId":actor,"eventMillis":now_ms,"dueMillis":now_ms+maxi(0,int(node.configuration.get("delay",0)))*500}
		room.jobs[next_job] = job;jobs.append(job.duplicate(true))
	return {"matched":matched,"jobs":jobs,"blinks":blinks,"whispers":whispers,"errors":errors}

func take_due(room_id: int, now_ms: int, has_users: bool, maximum := 0) -> Array:
	if not rooms.has(room_id):return []
	var room: Dictionary = rooms[room_id];var result: Array = []
	for id in room.jobs.keys():
		var job: Dictionary = room.jobs[id]
		if job.has("taken") or now_ms < int(job.dueMillis):continue
		var node: Dictionary = room.nodes.get(int(job.itemId),{})
		if not has_users or node.is_empty() or int(node.version) != int(job.version):room.jobs.erase(id);continue
		job.taken = true
		var delivery := job.duplicate(true);delivery.configuration = node.configuration.duplicate(true)
		result.append(delivery)
		if maximum > 0 and result.size() >= maximum:break
	return result

func complete(job: Dictionary, executed: bool) -> Array:
	var room: Dictionary = rooms.get(int(job.roomId),{})
	if room.is_empty() or int(room.generation) != int(job.generation):return []
	var pending: Dictionary = room.jobs.get(int(job.jobId),{})
	if pending.is_empty() or not pending.get("taken",false):return []
	room.jobs.erase(int(job.jobId))
	var node: Dictionary = room.nodes.get(int(pending.itemId),{})
	if not executed or node.is_empty() or int(node.version) != int(pending.version):return []
	# Original cooldown records dispatch time, not delayed completion time.
	node.cooldown = int(pending.eventMillis)
	var blinks: Array = [];blink(room,node,int(pending.actorId),int(pending.eventMillis),blinks)
	return blinks
