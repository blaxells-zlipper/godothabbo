extends RefCounted
## Trusted runtime events queue original visit logs. Enter/exit receipts make
## a lost acknowledgement retryable without duplicating same-second entries.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
var progression;var moderation;var database;var rooms;var receipts
var nonce := Crypto.new().generate_random_bytes(16).hex_encode()
var pending: Array = [];var active := {};var retry_at := 0
func _init(authority):
	progression = authority;moderation = authority.moderation;database = authority.database;rooms = authority.rooms;receipts = Receipts.new(database)
	rooms.runtime.event.connect(runtime_event);rooms.runtime.departing.connect(departing)
func runtime_event(_recipients: Array,topic: String,data: Dictionary):
	if not progression.enabled or topic != "rooms.joined" or not data.get("unit") is Dictionary:return
	var uid := int(data.unit.id);var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("room",0)) != int(data.roomId):return
	var visit := {"uid":uid,"room":int(data.roomId),"entered":moderation.now(),"key":"visit-"+nonce+"-%d-%d" % [uid,int(member.generation)]}
	active[uid] = visit;var operation := visit.duplicate(true);operation.action = "enter";pending.append(operation)
func departing(_room: Dictionary,actor: Dictionary):
	var uid := int(actor.id)
	if not progression.enabled or not active.has(uid):return
	var operation: Dictionary = active[uid].duplicate(true);active.erase(uid);operation.action = "exit";operation.exited = maxi(moderation.now(),int(operation.entered));pending.append(operation)
func needs_work() -> bool:return progression.enabled and not pending.is_empty() and Time.get_ticks_msec() >= retry_at
func step() -> Dictionary:
	if pending.is_empty():return {}
	var operation: Dictionary = pending[0]
	var result: Dictionary = await record(operation)
	if result.has("error"):retry_at = Time.get_ticks_msec()+1000;return result
	pending.pop_front();retry_at = 0
	if not result.get("replayed",false) and not result.get("awards",[]).is_empty():await progression.publish(int(operation.uid),result.awards)
	return result
func record(operation: Dictionary) -> Dictionary:
	var uid := int(operation.uid);var identity := {"roomId":int(operation.room),"enteredAt":int(operation.entered)}
	var kind := "room_visit."+str(operation.action);var key := str(operation.key)+("-exit" if operation.action == "exit" else "")
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true,false)
	if user.has("error"):return await moderation.abort(str(user.error))
	var previous: Dictionary = await receipts.lookup(uid,key,kind,identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var result := {"backend":"godot","roomId":int(operation.room),"enteredAt":int(operation.entered),"awards":[]}
	if operation.action == "enter":
		var owner: Dictionary = await database.query("SELECT owner_id FROM rooms WHERE id=%d FOR UPDATE" % int(operation.room))
		var configuration: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.room.enter.logs' LIMIT 1")
		if owner.has("error") or configuration.has("error"):return await moderation.abort()
		if owner.rows.is_empty():return await moderation.abort("room_not_found")
		var logging: bool = not configuration.rows.is_empty() and str(configuration.rows[0].value) == "1"
		result.logWritten = logging
		if logging and not await moderation.write("INSERT INTO room_enter_log(room_id,user_id,timestamp) VALUES(%d,%d,%d)" % [int(operation.room),uid,int(operation.entered)]):return await moderation.abort()
		# Source logEnter adds the room to visitedRoom before RoomEntry checks it.
		# Preserve that order: enabled logging suppresses this original callback.
		var visited: Dictionary = await database.query("SELECT 1 FROM room_enter_log WHERE user_id=%d AND room_id=%d LIMIT 1" % [uid,int(operation.room)])
		if visited.has("error"):return await moderation.abort()
		if int(owner.rows[0].owner_id) != uid and visited.rows.is_empty():
			var award: Dictionary = await progression.awards.progress(uid,"RoomEntry")
			if award.has("error"):return await moderation.abort(str(award.error))
			result.awards.append(award)
	else:
		var entered: Dictionary = await receipts.lookup(uid,str(operation.key),"room_visit.enter",identity)
		if entered.has("error"):return await moderation.abort(str(entered.error))
		if not entered.has("receipt"):return await moderation.abort("room_visit_entry_pending")
		result.exitedAt = int(operation.exited);result.logWritten = bool(entered.receipt.get("logWritten",false))
		if result.logWritten:
			# Original logs have no primary key. An exact same-second entry can be
			# indistinguishable; close one open matching row and receipt this exit.
			var saved: Dictionary = await database.query("UPDATE room_enter_log SET exit_timestamp=%d WHERE user_id=%d AND room_id=%d AND timestamp=%d AND exit_timestamp=0 LIMIT 1" % [int(operation.exited),uid,int(operation.room),int(operation.entered)])
			if saved.has("error") or int(saved.get("affected",0)) != 1:return await moderation.abort("room_visit_log_changed")
	if (await receipts.save(uid,key,kind,identity,result)).has("error"):return await moderation.abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return result
