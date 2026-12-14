extends RefCounted
## Core CALL_STACKS bypasses conditions/extras; installed ExecuteStack plugin
## deliberately evaluates conditions and random/unseen extras on footprint tiles.
const CORE := "wf_act_call_stacks"
const CUSTOM := "wf_act_execute_stack_custom"
static func plan(engine,room_id: int,tiles: Array,context: Dictionary,now: int,custom: bool,chaining: bool,cycle_millis := -1) -> Dictionary:
	if not engine.rooms.has(room_id):return {"error":"wired_room_not_loaded"}
	var room: Dictionary = engine.rooms[room_id];var actor: int = engine.actor_id(context)
	# Core executeEffectsAtTiles tests/records the room's last cycle timestamp;
	# the plugin uses actual execution time. Scheduling still starts now.
	var stamp: int = now if custom or cycle_millis<0 else cycle_millis
	var jobs: Array = [];var blinks: Array = [];var errors: Array = [];var seen_tiles := {}
	for tile in tiles:
		if seen_tiles.has(tile):continue
		seen_tiles[tile] = true
		var stack: Array = room.nodes.values().filter(func(node):return int(node.x) == tile.x and int(node.y) == tile.y)
		var extras: Array = stack.filter(func(node):return str(node.definition.kind) == "extra")
		if custom:
			var conditions: Array = stack.filter(func(node):return str(node.definition.kind) == "condition")
			# Original plugin groups OR conditions by their enum, and does not use
			# the unrelated OR-evaluation extra to override AND conditions.
			var verdict: Dictionary = engine.conditions_match(conditions,context,false)
			if verdict.has("error"):errors.append(verdict);continue
			if not verdict.matched:continue
			for extra in extras:engine.blink(room,extra,actor,now,blinks)
		var candidates: Array = stack.filter(func(node):return str(node.definition.kind) == "effect" and (str(node.interaction) not in [CORE,CUSTOM] or custom and chaining or not custom and str(node.interaction) == CUSTOM))
		var missing: Array = candidates.filter(func(node):return not engine.effects.has(str(node.interaction)))
		if not missing.is_empty():errors.append({"error":"wired_effect_authority_pending"});continue
		var random_one: bool = custom and extras.any(func(node):return str(node.interaction) == "wf_xtra_random")
		var unseen: Array = extras.filter(func(node):return custom and str(node.interaction) == "wf_xtra_unseen")
		if random_one or not unseen.is_empty():candidates = engine.shuffled(candidates)
		if not unseen.is_empty():
			var extra: Dictionary = unseen[0];extra.state = "0" if str(extra.state) == "1" else "1"
			var choices: Array = candidates.filter(func(node):return not extra.seen.has(int(node.id)))
			if choices.is_empty():extra.seen.clear();choices = candidates
			candidates = [] if choices.is_empty() else [choices[0]]
			if not candidates.is_empty():extra.seen.append(int(candidates[0].id))
		for node in candidates:
			var capability: Dictionary = engine.effects[str(node.interaction)]
			var ready: bool = stamp-int(node.cooldown)>=int(capability.cooldown)
			if not custom and not ready and actor != -1 and bool(capability.requiresUser) and bool(room.custom):ready = engine.user_ready(node,actor,stamp,int(capability.cooldown))
			# Original core sets child cooldown even when triggerEffect refuses it.
			if not custom:node.cooldown = stamp
			if not ready:continue
			if not capability.requiresUser or actor != -1:
				engine.next_job += 1
				var job := {"jobId":engine.next_job,"roomId":room_id,"generation":int(room.generation),"itemId":int(node.id),"version":int(node.version),"interaction":str(node.interaction),"actorId":actor,"eventMillis":stamp,"dueMillis":now+maxi(0,int(node.configuration.get("delay",0)))*500}
				room.jobs[engine.next_job] = job;jobs.append(job.duplicate(true))
			# Original plugin stops random selection after canExecute succeeds,
			# including a requires-user effect invoked without a room unit.
			if random_one:break
	return {"jobs":jobs,"blinks":blinks,"errors":errors}
