extends RefCounted
## Original 61st empty half-second cycle, with durable visitor returns before
## releasing the cache. General activation waits for the migration rollout.
const Transfers = preload("res://pet_transfers.gd")
var authority
var database
var enabled := false
var before_unload: Callable
var retry: Dictionary = {}
func _init(rooms):
	authority = rooms;database = rooms.database
	rooms.runtime.empty_cycle.connect(empty_tick)
func available(room: Dictionary) -> bool:
	if not enabled or room.is_empty() or room.get("prevent_unloading",false) or not room.payload.get("dungeonExit",{}).is_empty():return false
	for actor in room.inhabitants.values():
		if actor.get("mount_managed",false):return false
		if not actor.get("pet_transfer_managed",false) and not actor.get("bot_managed",false):return false
	return true
func empty_tick(room: Dictionary) -> void:
	if not available(room):return
	room.empty_cycles = mini(61,int(room.get("empty_cycles",0))+1)
func next(now: float) -> Dictionary:
	for id in retry.keys():
		if not authority.runtime.rooms.has(int(id)):retry.erase(id)
	for room in authority.runtime.rooms.values():
		if available(room) and room.actors.is_empty() and not room.get("mutating",false) and int(room.get("empty_cycles",0)) >= 61 and now >= float(retry.get(int(room.id),0)):
			return room
	return {}
func needs_work(now: float) -> bool:return not next(now).is_empty()
func valid(room: Dictionary) -> bool:
	return is_same(authority.runtime.rooms.get(int(room.id)),room) and room.actors.is_empty()
func step(now: float) -> Dictionary:
	var room := next(now)
	if room.is_empty():return {}
	var id := int(room.id);retry[id] = now+1
	if room.inhabitants.values().any(func(actor):return actor.get("pet_feed_pending",false)):return {"error":"pet_interaction_pending"}
	if before_unload.is_valid() and before_unload.call(room):return {"backend":"godot","cancelled":true}
	var ready: Dictionary = await authority.companions.transfers.storage()
	if ready.has("error"):return ready
	if not valid(room):return {"error":"room_session_required"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var result := await save(room)
	if not result.has("error") and not result.has("returned"):result = {"error":"room_unload_operation_failed"}
	if result.has("error") or not valid(room):
		await database.rollback();room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var commit: Dictionary = await database.commit();room.mutating = false
	if commit.has("error"):
		authority.invalidate(id);return {"error":"database_commit_uncertain"}
	if not valid(room):
		if is_same(authority.runtime.rooms.get(id),room):authority.invalidate(id)
		return {"error":"room_session_required"}
	authority.runtime.rooms.erase(id);retry.erase(id)
	retire(room)
	for row in result.returned:
		var pet := Transfers.inventory_view(row,true)
		if int(row.type) == 16:pet.placeable = authority.companions.plants.enabled
		authority.companions.transfers.inventory_changed.emit(int(row.user_id),pet,false)
	authority.companions.plants.publish(result.awards)
	return {"backend":"godot","unloaded":true,"roomId":id,"returned":result.returned.size()}
func save(room: Dictionary, exclude_owner := true) -> Dictionary:
	var pets: Array = room.inhabitants.values().filter(func(actor):return actor.get("pet_transfer_managed",false))
	var owners: Array = [int(room.payload.ownerId)]
	for actor in room.inhabitants.values():
		if not owners.has(int(actor.view.owner_id)):owners.append(int(actor.view.owner_id))
	owners.sort()
	for owner in owners:
		var account: Dictionary = await authority.catalog.account(owner,true)
		if account.has("error"):return account
	var selected: Dictionary = await database.query("SELECT owner_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].owner_id) != int(room.payload.ownerId) or int(selected.rows[0].users) != 0 or not await authority.owns(int(room.id)):return {"error":"room_authority_not_migrated"}
	var awards: Array = []
	if not pets.is_empty():
		pets.sort_custom(func(a,b):return int(a.view.entityId) < int(b.view.entityId))
		var saved: Dictionary = await authority.companions.simulation.save(room,pets)
		if saved.has("error"):return saved
		awards = saved.awards
	var returned: Array = []
	for actor in pets:
		if exclude_owner and int(actor.view.owner_id) == int(room.payload.ownerId):continue
		var identity := int(actor.view.entityId)
		selected = await database.query("UPDATE users_pets SET room_id=0,x=0,y=0,z=0,rot=0 WHERE id=%d AND room_id=%d" % [identity,int(room.id)])
		if selected.has("error"):return {"error":"database_unavailable"}
		selected = await database.query("SELECT p.*,u.username AS owner_name FROM users_pets p JOIN users u ON u.id=p.user_id WHERE p.id=%d" % identity)
		if selected.has("error") or selected.rows.is_empty():return {"error":"database_unavailable"}
		returned.append(selected.rows[0])
	# Bot.run saves configured state, but deliberately does not save roaming
	# coordinates in the installed build. Its persisted spawn pose stays intact.
	return {"returned":returned,"awards":awards}
func retire(room: Dictionary) -> void:
	authority.switches.retire(room)
	authority.football.retire(room)
	if authority.pirate != null:authority.pirate.retire(room)
	authority.gym.retire(room)
	var service = authority.companions;var id := int(room.id)
	if authority.wired != null:authority.wired.runtime_host.unload(id)
	service.simulation.dirty.erase(id);service.simulation.due.erase(id)
	service.care.pending = service.care.pending.filter(func(entry):return not is_same(entry.room,room))
	for entry in service.simulation.feeding.pending.duplicate():
		if is_same(entry.room,room):service.simulation.feeding.release(entry);service.simulation.feeding.pending.erase(entry)
	service.bots.butlers.jobs = service.bots.butlers.jobs.filter(func(entry):return not is_same(entry.room,room))
	authority.handitems.transfers = authority.handitems.transfers.filter(func(entry):return not is_same(entry.room,room))
