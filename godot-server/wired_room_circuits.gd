extends RefCounted
## Coordination for the installed, already-built circuits. The original
## completed build record is the only source of generated item identities.
const EFFECTS := ["wf_act_match_to_sshot","wf_act_show_message","wf_act_show_message_room","wf_act_teleport_to","wf_act_join_team","wf_act_teleport_red","wf_act_teleport_blue","wf_act_teleport_green","wf_act_teleport_yellow","wf_act_reset_timers"]
const CONDITIONS := ["wf_cnd_match_snapshot","wf_cnd_furnis_hv_avtrs","wf_cnd_not_hv_avtrs","wf_cnd_trggrer_on_frn","wf_cnd_actor_in_team","wf_cnd_not_in_team"]
const REQUIRED_ROUND := ["race_phase","race_start_0","race_lobby_0","race_reset_objects_0"]
const Evaluator = preload("res://wired_conditions.gd")
const Mutation = preload("res://p05_room_mutation.gd")
var host
var storage_available: Variant = null

func _init(runtime):host = runtime

static func identities(rows: Array) -> Dictionary:
	var built := {};var refs := {}
	for row in rows:
		var ids: Variant = JSON.parse_string(str(row.created_ids))
		var plan: Variant = JSON.parse_string(str(row.plan))
		if not ids is Array:continue
		for id in ids:
			if (id is int or id is float) and int(id)>0 and float(id)==float(int(id)):built[int(id)] = true
		if not plan is Dictionary or not plan.get("items") is Array or plan.items.size()!=ids.size():continue
		var mapped := {}
		for index in ids.size():
			var item: Variant = plan.items[index];var id: Variant = ids[index]
			if item is Dictionary and item.get("ref") is String and (id is float or id is int) and int(id)>0:mapped[str(item.ref)] = int(id)
		if REQUIRED_ROUND.all(func(key):return mapped.has(key)):refs = mapped
	return {"built":built,"round":refs,"emptySince":-1,"reservations":{}}

func prepare(room_id: int) -> Dictionary:
	if storage_available == null:
		var found: Dictionary = await host.database.query("SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='world_room_build_jobs'")
		if found.has("error"):return {"error":"database_unavailable"}
		storage_available = not found.rows.is_empty()
	if not storage_available:return identities([])
	var rows: Dictionary = await host.database.query("SELECT plan,created_ids FROM world_room_build_jobs WHERE room_id=%d AND status='done' AND created_ids IS NOT NULL ORDER BY id" % room_id)
	return {"error":"database_unavailable"} if rows.has("error") else identities(rows.rows)

static func tile(node: Dictionary) -> Vector2i:return Vector2i(int(node.x),int(node.y))

static func supported(nodes: Array,targets: Array) -> Array:
	var output: Array = []
	for target in targets:
		var conditions: Array = [];var effects: Array = []
		for node in nodes:
			if tile(node)!=target:continue
			match str(node.definition.kind):
				"extra":return []
				"condition":
					if node.interaction not in CONDITIONS:return []
					conditions.append(node)
				"effect":
					if node.interaction not in EFFECTS or int(node.configuration.get("delay",0))!=0:return []
					effects.append(node)
		if conditions.is_empty() or not effects.any(func(effect):return effect.interaction=="wf_act_match_to_sshot"):return []
		effects.sort_custom(func(a,b):return priority(a)<priority(b))
		output.append({"conditions":conditions,"effects":effects})
	return output

static func priority(effect: Dictionary) -> int:
	return 0 if effect.interaction=="wf_act_match_to_sshot" else (1 if effect.interaction=="wf_act_join_team" else 2)

static func occupied(room: Dictionary,at: Vector2i) -> bool:
	return room.actors.values().any(func(actor):return actor.at==at)

func reserve(world: Dictionary,room: Dictionary,actor: Dictionary,items: Array,now: int) -> bool:
	var reservations: Dictionary = world.reservations
	for id in reservations.keys():
		var old: Dictionary = reservations[id]
		if int(old.until)<now or not is_same(room.actors.get(int(old.actor.id)),old.actor):reservations.erase(id)
	if actor.is_empty() or items.is_empty() or reservations.values().any(func(row):return is_same(row.actor,actor)):return false
	for item in items:
		if reservations.has(int(item.id)) or occupied(room,tile(item)):return false
	for item in items:reservations[int(item.id)] = {"actor":actor,"until":now+4000}
	return true

func job_for(room_id: int,actor_index: int,node: Dictionary) -> Dictionary:
	return {"roomId":room_id,"itemId":int(node.id),"actorId":actor_index,"interaction":str(node.interaction),"configuration":node.configuration.duplicate(true)}

func coordinate(job: Dictionary,frame: Dictionary,child: Dictionary,now: int) -> Dictionary:
	var id := int(job.roomId);var state: Dictionary = host.states[id];var room: Dictionary = state.room
	var world: Dictionary = state.get("worldBuilder",{})
	if not world.get("built",{}).has(int(job.itemId)):return {"handled":false}
	var stack: Dictionary = host.stacks.rooms[id];var caller: Dictionary = stack.nodes.get(int(job.itemId),{})
	if caller.is_empty() or stack.nodes.values().any(func(node):return str(node.definition.kind)=="extra" and tile(node)==tile(caller)):return {"handled":false}
	var targets: Array = []
	for item_id in job.configuration.get("itemIds",[]):
		var item: Dictionary = host.rooms.cached_item(room,int(item_id))
		if not item.is_empty() and not targets.has(tile(item)):targets.append(tile(item))
	var groups := supported(stack.nodes.values(),targets)
	if groups.is_empty():return {"handled":false}
	var blinks: Array = [];var completed := 0
	caller.cooldown = now
	var actor: Dictionary = state.units.get(int(job.actorId),{}).get("actor",{})
	for group in groups:
		if not host.valid(frame) or not host.valid(child):break
		var fresh: Dictionary = host.capture(id,"CALL_STACKS",actor,child.context.get("worldBuilderTrigger",{}))
		var context: Dictionary = await host.context_data(fresh)
		if context.has("error") or not host.valid(child):break
		if not group.conditions.all(func(node):return bool(Evaluator.evaluate(str(node.interaction),node.configuration,context).get("matched",false))):continue
		if group.effects.any(func(node):return now-int(node.cooldown)<int(host.stacks.effects.get(str(node.interaction),{}).get("cooldown",50))):continue
		var paired: bool = group.effects.any(func(node):return node.interaction=="wf_act_join_team") and group.effects.any(func(node):return node.interaction=="wf_act_teleport_to")
		if paired:
			var seats: Array = []
			for effect in group.effects:
				if effect.interaction!="wf_act_teleport_to":continue
				for item_id in effect.configuration.get("itemIds",[]):
					var seat: Dictionary = host.rooms.cached_item(room,int(item_id))
					if not seat.is_empty():seats.append(seat)
			if not reserve(world,room,actor,seats,now):continue
		for effect in group.effects:
			if not host.valid(child):break
			if not host.stacks.effects.has(str(effect.interaction)) or actor.is_empty() and host.stacks.effects[str(effect.interaction)].requiresUser:continue
			if await host.execute_effect(job_for(id,int(job.actorId),effect),child,now):
				effect.cooldown = now;host.stacks.blink(stack,effect,int(job.actorId),now,blinks);completed += 1
		if paired:break
	if host.valid(child):host.stacks.blink(stack,caller,int(job.actorId),now,blinks);host.publish(id,blinks)
	return {"handled":true,"executed":true,"children":completed}

func check_round(id: int,now: int) -> bool:
	var state: Dictionary = host.states[id];var world: Dictionary = state.get("worldBuilder",{});var refs: Dictionary = world.get("round",{})
	if refs.is_empty():return false
	var room: Dictionary = state.room
	var phase: Dictionary = host.rooms.cached_item(room,int(refs.race_phase))
	if phase.get("extra_data")!="2":world.emptySince = -1;return false
	for key in refs:
		if not str(key).begins_with("race_lobby_") and not str(key).begins_with("race_start_"):continue
		var item: Dictionary = host.rooms.cached_item(room,int(refs[key]))
		if item.is_empty() or occupied(room,tile(item)):world.emptySince = -1;return false
	if int(world.emptySince)<0:world.emptySince = now
	return now-int(world.emptySince)>=3000

func reset_round(id: int,now: int) -> Dictionary:
	if not host.active(id) or not check_round(id,now):return {"executed":false}
	var world: Dictionary = host.states[id].worldBuilder;var refs: Dictionary = world.round
	var frame: Dictionary = host.capture(id,"CALL_STACKS",{})
	var nodes: Dictionary = host.stacks.rooms[id].nodes
	var reset: Dictionary = nodes.get(int(refs.race_reset_objects_0),{})
	if reset.is_empty() or str(reset.interaction) not in EFFECTS:return {"executed":false}
	if not await host.execute_effect(job_for(id,-1,reset),frame,now):return {"executed":false}
	var reset_ids: Array = []
	for ref in refs:
		if ref=="race_phase" or str(ref).begins_with("race_seat_"):reset_ids.append(int(refs[ref]))
	var result: Dictionary = await Mutation.new(host.rooms).apply(id,0,0,"","world-builder.round",{},func(_room,items):
		var changes: Array = []
		for item in items:
			if int(item.id) in reset_ids and str(item.extra_data)!="0":item.extra_data = "0";changes.append(item)
		return {"changes":changes})
	if result.has("error"):return result
	world.emptySince = -1
	var countdown: Dictionary = nodes.get(int(refs.get("race_countdown_reset",0)),{})
	if not countdown.is_empty() and str(countdown.interaction) in EFFECTS and host.valid(frame):await host.execute_effect(job_for(id,-1,countdown),frame,now)
	return {"executed":true}
