extends RefCounted
## Signals and all floor vote counters share one authenticated transaction.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://vote_rules.gd")
var authority
var database
var states: Dictionary = {}
var pending: Dictionary = {}
var retry_at := 0
var prune_at := 0
var before_sign: Callable
func _init(rooms):
	authority = rooms; database = rooms.database
	rooms.runtime.cycle.connect(flush)
	rooms.runtime.installed.connect(loaded)
func state_for(item: Dictionary, reload := false) -> Dictionary:
	var id := int(item.id)
	if reload or not states.has(id):
		var parsed := Rules.parse(str(item.extra_data))
		if parsed.has("error"): return parsed
		states[id] = parsed
	return states[id]
func loaded(room: Dictionary) -> void:
	for item in room.payload.get("furniture",[]):
		if str(item.get("interaction_type","")) == "vote_counter": state_for(item,true)
func flush(id: int, _odd: bool) -> void:
	var room: Dictionary = authority.runtime.rooms[id]
	for actor in room.actors.values():
		if not actor.has("pending_sign"): continue
		var value := int(actor.pending_sign); actor.erase("pending_sign")
		authority.runtime.emit_room(id,"rooms.sign",{"userId":int(actor.id),"sign":value})
func current(entry: Dictionary) -> bool:
	var member: Dictionary = authority.runtime.membership.get(int(entry.uid),{})
	return int(member.get("room",0)) == int(entry.room.id) and int(member.get("peer",-1)) == int(entry.peer) and is_same(authority.runtime.rooms.get(int(entry.room.id)),entry.room) and is_same(entry.room.actors.get(int(entry.uid)),entry.actor)
func publish(entry: Dictionary) -> void:
	for change in entry.changes:
		states[int(change.id)] = change.state
		for room in authority.runtime.rooms.values():
			var item: Dictionary = authority.cached_item(room,int(change.id))
			if item.is_empty(): continue
			item.extra_data = Rules.encode(change.state); item.object_data = Rules.object_data(change.state)
			authority.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(change.id),"state":item.extra_data,"object_data":item.object_data})
	if entry.get("kind") == "sign" and current(entry) and int(entry.actor.get("sign_sequence",0)) == int(entry.sequence):
		entry.actor.pending_sign = int(entry.visual)
		authority.runtime.set_idle(entry.room,entry.actor,false)
func context(uid: int, peer: int) -> Dictionary:
	var runtime = authority.runtime; var member: Dictionary = runtime.membership.get(uid,{})
	if int(member.get("peer",-1)) != peer: return {"error":"room_session_required"}
	var room: Dictionary = runtime.rooms[int(member.room)]
	if room.get("mutating",false): return {"error":"furniture_busy"}
	return {"uid":uid,"peer":peer,"room":room,"actor":room.actors[uid],"changes":[]}
func rollback(error := "database_unavailable") -> Dictionary: await database.rollback(); return {"error":error}
func commit(entry: Dictionary) -> Dictionary:
	if not current(entry): return await rollback("room_session_required")
	var key := Crypto.new().generate_random_bytes(16).hex_encode()
	var saved: Dictionary = await database.query("INSERT INTO world_native_vote_ops(operation_key,server_scope,room_id,user_id,action,created_at) VALUES(%s,%s,%d,%d,%s,%d)" % [Mysql.sql_text(key),Mysql.sql_text(authority.scope),int(entry.room.id),int(entry.uid),Mysql.sql_text(entry.kind),int(Time.get_unix_time_from_system()*1000)])
	if saved.has("error"): return await rollback()
	if (await database.commit()).has("error"):
		pending[key] = entry; retry_at = 0
		return {"error":"database_commit_uncertain"}
	publish(entry)
	return {"backend":"godot","changed":true}
func execute(uid: int, peer: int, params: Dictionary) -> Dictionary:
	if not authority.actions.integer(params.get("value")): return {"error":"invalid_avatar_sign"}
	var value := int(params.value); var visual := value
	var entry := context(uid,peer)
	if entry.has("error"): return entry
	if value <= 10 and not pending.is_empty(): return {"error":"vote_recovery_pending"}
	if before_sign.is_valid():
		var event: Dictionary = before_sign.call(uid,value)
		if event.get("cancelled",false): return {"backend":"godot","unchanged":true}
		if not authority.actions.integer(event.get("sign",value)): return {"error":"invalid_avatar_sign"}
		visual = int(event.get("sign",value))
	entry.kind = "sign"; entry.visual = visual
	entry.actor["sign_sequence"] = int(entry.actor.get("sign_sequence",0))+1; entry.sequence = int(entry.actor.sign_sequence)
	if value > 10:
		publish(entry); return {"backend":"godot","sign":visual}
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var room: Dictionary = entry.room
	var owner: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if owner.has("error"): return await rollback()
	if owner.rows.is_empty() or int(owner.rows[0].users) > 0: return await rollback("furniture_authority_not_migrated")
	var result: Dictionary = await database.query("SELECT i.id,i.item_id,i.extra_data FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND b.interaction_type='vote_counter' AND b.type='s' ORDER BY i.id FOR UPDATE OF i" % int(room.id))
	if result.has("error"): return await rollback()
	for item in result.rows:
		var state := state_for(item)
		if state.has("error"): return await rollback(str(state.error))
		if state.frozen or state.voters.has(uid): continue
		var next := Rules.vote(state,uid,value)
		var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(Rules.encode(next)),int(item.id),int(room.id)])
		if saved.has("error"): return await rollback()
		entry.changes.append({"id":int(item.id),"state":next})
	if entry.changes.is_empty():
		await database.rollback()
		if not current(entry): return {"error":"room_session_required"}
		publish(entry); return {"backend":"godot","sign":visual,"unchanged":true}
	return await commit(entry)
func toggle(uid: int, peer: int, room_id: int, item: Dictionary) -> Dictionary:
	if not pending.is_empty(): return await rollback("vote_recovery_pending")
	var entry := context(uid,peer)
	if entry.has("error"): return await rollback(str(entry.error))
	if int(entry.room.id) != room_id: return await rollback("room_session_required")
	var state := state_for(item)
	if state.has("error"): return await rollback(str(state.error))
	var next := Rules.toggle(state)
	var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(Rules.encode(next)),int(item.id),room_id])
	if saved.has("error"): return await rollback()
	entry.kind = "toggle"; entry.changes.append({"id":int(item.id),"state":next})
	return await commit(entry)
func needs_work(now: int) -> bool: return authority.enabled() and now >= retry_at and (not pending.is_empty() or now >= prune_at)
func recover(now: int) -> Dictionary:
	for key in pending.keys():
		var found: Dictionary = await database.query("SELECT 1 FROM world_native_vote_ops WHERE operation_key=%s AND server_scope=%s" % [Mysql.sql_text(str(key)),Mysql.sql_text(authority.scope)])
		if found.has("error"): retry_at = now+500; return {"error":"database_unavailable"}
		var entry: Dictionary = pending[key]; pending.erase(key)
		if not found.rows.is_empty(): publish(entry)
		return {"recovered":true}
	var pruned: Dictionary = await database.query("DELETE FROM world_native_vote_ops WHERE server_scope=%s AND created_at<%d LIMIT 128" % [Mysql.sql_text(authority.scope),int(Time.get_unix_time_from_system()*1000)-86400000])
	if pruned.has("error"): retry_at = now+1000; return {"error":"database_unavailable"}
	prune_at = now+10000
	return {"ready":true}
