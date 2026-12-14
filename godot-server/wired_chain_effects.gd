extends RefCounted
const Planner = preload("res://wired_chain_planner.gd")
const Furniture = preload("res://room_furniture.gd")
const KINDS := [Planner.CORE,Planner.CUSTOM]
var host
func _init(runtime):host = runtime
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var id := int(job.roomId);var state: Dictionary = host.states[id]
	var custom := str(job.interaction) == Planner.CUSTOM;var previous := str(frame.get("chainedFrom",""));var chaining := bool(state.get("chaining",false))
	if (not custom and previous == Planner.CORE) or (custom and previous in KINDS and not chaining):return {"executed":false}
	var node: Dictionary = host.stacks.rooms[id].nodes.get(int(job.itemId),{})
	if node.is_empty():return {"executed":false,"retired":true}
	if custom and now-int(node.cooldown)<250:return {"executed":false}
	var selected: Array = job.configuration.get("itemIds",[]);var tiles: Array = []
	for item in state.room.payload.furniture:
		if not selected.has(int(item.id)):continue
		if custom:tiles.append_array(Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)))
		else:tiles.append(Vector2i(int(item.x),int(item.y)))
	var identity: Dictionary = state.units.get(int(job.actorId),{})
	var actor: Dictionary = identity.get("actor",{})
	var child: Dictionary = host.capture(id,"CALL_STACKS",actor)
	if child.is_empty():return {"executed":false,"retired":true}
	child.chainedFrom = str(job.interaction);child.millis = now
	if custom:
		var coordinated: Dictionary = await host.room_circuits.coordinate(job,frame,child,now)
		if coordinated.get("handled",false):return coordinated
	var context: Dictionary = await host.context_data(child)
	if context.has("error") or not host.valid(frame) or not host.valid(child):return {"executed":false,"retired":true}
	if custom:
		node.cooldown = now
		var blinks: Array = [];host.stacks.blink(host.stacks.rooms[id],node,int(job.actorId),now,blinks);host.publish(id,blinks)
	var planned: Dictionary = Planner.plan(host.stacks,id,tiles,context,now,custom,chaining,int(state.room.get("cycle_millis",now)))
	host.publish(id,planned.get("blinks",[]))
	for pending in planned.get("jobs",[]):host.job_context[int(pending.jobId)] = child
	return {"executed":true,"children":planned.get("jobs",[]).size(),"errors":planned.get("errors",[])}
