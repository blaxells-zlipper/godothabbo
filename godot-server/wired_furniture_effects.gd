extends RefCounted
## Trusted physical Wired jobs. The selected furniture comes from the saved
## original box; no public RPC can supply arbitrary rows or bypass room rights.
const Mysql = preload("res://mysql.gd")
const Geometry = preload("res://room_geometry.gd")
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["wf_act_toggle_state","wf_act_toggle_to_rnd","wf_act_toggle_state_random"]
const FORBIDDEN := ["pressureplate","vendingmachine","tent","nest","pet_toy","pet_food","pet_drink","monsterplant_seed","teleport","hopper","roller","onewaygate","crackable","gift","clothing","mannequin","trophy","water","pushable","puzzlebox","trap","badge_display","gym_equipment"]
var host
func _init(runtime):host = runtime
func abort(error := "database_unavailable") -> Dictionary:
	await host.database.rollback();return {"executed":false,"error":error}
func execute(job: Dictionary,frame: Dictionary) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room
	if room.get("mutating",false):return {"executed":false,"error":"furniture_busy"}
	room.mutating = true
	var result := await toggle(job,frame,room)
	room.mutating = false
	if str(result.get("error","")) in ["database_commit_uncertain","wired_furniture_changed"]:host.rooms.invalidate(int(job.roomId))
	for id in result.get("timers",[]):
		if not host.valid(frame):break
		var timer: Dictionary = host.rooms.cached_item(room,int(id))
		if not timer.is_empty():
			var started: Dictionary = await host.game_timers.start(room,timer,Time.get_ticks_msec(),false)
			if started.has("error"):return {"executed":false,"error":str(started.error)}
	return result
func toggle(job: Dictionary,frame: Dictionary,room: Dictionary) -> Dictionary:
	var ids: Array[String] = []
	for id in job.configuration.get("itemIds",[]):
		if not ids.has(str(int(id))):ids.append(str(int(id)))
	if ids.is_empty():return {"executed":true}
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var metadata: Dictionary = await host.database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if metadata.has("error"):return await abort()
	if metadata.rows.is_empty() or int(metadata.rows[0].users) > 0:return await abort("room_owned_by_legacy_service")
	var rows: Dictionary = await host.database.query("SELECT i.id,i.item_id,i.user_id,i.x,i.y,i.z,i.rot,i.extra_data,b.interaction_type,b.interaction_modes_count FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND i.id IN (%s) ORDER BY i.id FOR UPDATE OF i" % [int(room.id),",".join(ids)])
	if rows.has("error"):return await abort()
	var items: Array = room.payload.furniture.duplicate(true);var index := {}
	for item in items:index[int(item.id)] = item
	var changed: Array = [];var cells := {};var selection: Array = []
	var effect := str(job.interaction)
	var actor: Dictionary = host.states[int(room.id)].units.get(int(job.actorId),{}).get("actor",{})
	var frames: Array = []
	var timers: Array = []
	for row in rows.rows:
		var item: Dictionary = index.get(int(row.id),{})
		if item.is_empty():return await abort("wired_furniture_changed")
		for field in ["item_id","user_id","x","y","rot"]:
			if int(item.get(field,0)) != int(row[field]):return await abort("wired_furniture_changed")
		if not is_equal_approx(float(item.z),float(row.z)) or str(item.interaction_type) != str(row.interaction_type):return await abort("wired_furniture_changed")
		var kind := str(row.interaction_type)
		if kind=="game_timer":
			if effect=="wf_act_toggle_state":timers.append(int(item.id));selection.append(int(row.id))
			continue
		if kind=="wf_blob" and not host.game_effects.blob_toggle_allowed(room,item,effect=="wf_act_toggle_state"):continue
		if kind not in ["wf_blob","wf_highscore"] and kind.begins_with("wf_") or kind in FORBIDDEN:continue
		if effect=="wf_act_toggle_state_random" and kind not in ["default","multiheight"]:continue
		selection.append(int(row.id))
		var modes := int(row.interaction_modes_count)
		if effect!="wf_act_toggle_to_rnd" and modes<=1 and kind not in ["wf_blob","wf_highscore"]:continue
		if effect=="wf_act_toggle_state" and kind=="switch":continue
		if effect=="wf_act_toggle_state" and kind not in ["default","multiheight","gate","switch_remote_control","wf_blob","wf_highscore"]:return await abort("wired_toggle_interaction_pending")
		item.extra_data = str(row.extra_data)
		var value: String = host.rooms.next_state(str(row.extra_data),modes) if effect=="wf_act_toggle_state" else str(host.stacks.random.randi_range(0,maxi(0,modes-(1 if effect=="wf_act_toggle_state_random" else 0))))
		if kind in ["wf_blob","wf_highscore"] and effect=="wf_act_toggle_state":value = str(absi(int(row.extra_data)-1))

		if kind == "gate" and effect=="wf_act_toggle_state":
			if preload("res://room_gate.gd").occupied(room,item):continue
			var gate_state := str(row.extra_data);gate_state = "0" if gate_state.is_empty() else gate_state
			if not Furniture.java_integer(gate_state):return await abort("invalid_furniture_state")
			value = str((int(gate_state)+1)%2)
		if kind == "multiheight" and effect=="wf_act_toggle_state":
			var top := Furniture.top(items,Vector2i(int(item.x),int(item.y)))
			if not top.is_empty() and int(top.id) != int(item.id):continue
			var next := Furniture.next_height_state(item)
			if next.has("error"):return await abort(str(next.error))
			value = str(next.state)
		var captured: Dictionary = host.capture(int(room.id),"STATE_CHANGED",actor,{"triggerItemId":int(item.id)})
		if kind == "switch_remote_control" and effect=="wf_act_toggle_state":
			frames.append(captured);changed.append({"id":int(item.id),"state":value})
			captured = captured.duplicate(true)
			if not captured.is_empty():
				for selected in captured.context.items:
					if int(selected.id) == int(item.id):selected.extra_data = value
			value = host.rooms.next_state(value,int(row.interaction_modes_count))
		frames.append(captured)
		item.extra_data = value;changed.append({"id":int(item.id),"state":value})
		for at in Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot)):cells[at] = true
	var geometry := Geometry.new()
	if not geometry.parse(str(room.payload.heightmap),room.geometry.door,room.geometry.door_direction):return await abort("room_model_missing")
	for key in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]:geometry.set(key,room.geometry.get(key))
	var rebuilt := Furniture.rebuild(geometry,items)
	if rebuilt.has("error"):return await abort(str(rebuilt.error))
	for change in changed:
		var saved: Dictionary = await host.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(change.state)),int(change.id),int(room.id)])
		if saved.has("error"):return await abort()
	if not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):return {"executed":false,"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"executed":false,"error":"wired_furniture_changed"}
	room.payload.furniture = items;room.geometry = geometry;room.surfaces = rebuilt.surfaces
	host.rooms.runtime.index_pressure(room);host.rooms.runtime.refresh_occupancy(room)
	var node: Dictionary = host.stacks.rooms[int(room.id)].nodes.get(int(job.itemId),{})
	if not node.is_empty():node.configuration.itemIds = selection
	for change in changed:host.rooms.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(change.id),"state":str(change.state)})
	if changed.any(func(change):return str(index[int(change.id)].interaction_type)=="wf_highscore"):host.game_effects.publish_boards(room,int(Time.get_unix_time_from_system()))
	for captured in frames:host.submit(captured)
	var units: Array = []
	for unit in room.actors.values()+room.inhabitants.values():
		if not cells.has(unit.at) or unit.moving and unit.goal != unit.at:continue
		var surface: Dictionary = room.surfaces.get(unit.at,{})
		unit.z = float(surface.z) if not surface.is_empty() and (surface.sit or surface.lay) else float(room.geometry.tiles[unit.at].stack)
		units.append(host.rooms.runtime.movement(unit,unit.at,bool(unit.moving)))
	if not units.is_empty():host.rooms.runtime.emit_room(int(room.id),"rooms.moved",{"units":units,"stepSeconds":host.rooms.runtime.STEP_SECONDS})
	return {"executed":true,"changed":changed.size(),"timers":timers}
