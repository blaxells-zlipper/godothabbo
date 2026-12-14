extends RefCounted
## Installed dice rules, with a durable native queue and serialized SQL writes.
const Mysql = preload("res://mysql.gd")
var authority
var database
var jobs: Dictionary = {}
var scan_at := 0
var retry_at := 0
var before_roll: Callable
var rigs: Dictionary = {}
var now_millis: Callable = func():return Time.get_ticks_msec()
var wall_millis: Callable = func():return int(Time.get_unix_time_from_system()*1000.0)
const DELAY := 1500
const RECEIPT_RETENTION := 86400000

func _init(rooms): authority = rooms; database = rooms.database

func rollback(error := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":error}

func rig(uid: int,peer: int,face: int) -> void:
	rigs[uid] = {"peer":peer,"face":face}

func rigged_face(uid: int,peer: int) -> Variant:
	var pending: Dictionary = rigs.get(uid,{})
	return pending.face if int(pending.get("peer",0))==peer else null

func clear_rig(uid: int,peer: int) -> void:
	if rigged_face(uid,peer)!=null:rigs.erase(uid)

static func adjacent(geometry, actor: Dictionary, item: Dictionary) -> bool:
	var at := Vector2i(int(item.x),int(item.y)); var location: Vector2i = actor.at
	return geometry.tiles.has(at) and geometry.tiles.has(location) and absi(at.x-location.x) <= 1 and absi(at.y-location.y) <= 1

func publish(room_id: int, id: int, value: String, broadcast := true, force := false) -> void:
	if not authority.runtime.rooms.has(room_id): return
	var cached: Dictionary = authority.cached_item(authority.runtime.rooms[room_id],id)
	if cached.is_empty(): return
	var changed := str(cached.get("extra_data","")) != value
	cached.extra_data = value
	if (changed or force) and broadcast: authority.runtime.emit_room(room_id,"rooms.furniture",{"itemId":id,"state":value})

# The caller holds the item's room/account transaction and derives the identity.
func interact(uid: int, peer: int, room_id: int, item: Dictionary, action: String) -> Dictionary:
	if action not in ["roll","close"]: return await rollback("invalid_dice_action")
	var runtime = authority.runtime; var member: Dictionary = runtime.membership.get(uid,{})
	if int(member.get("room",0)) != room_id or int(member.get("peer",-1)) != peer: return await rollback("room_session_required")
	var room: Dictionary = runtime.rooms[room_id]; var actor: Dictionary = room.actors[uid]
	# HabboItem's constructor exposes an empty stored value as state zero.
	if str(item.extra_data).is_empty(): item.extra_data = "0"
	if room.get("mutating",false): return await rollback("furniture_busy")
	if not adjacent(room.geometry,actor,item) or str(item.extra_data) == "-1":
		await database.rollback(); return {"backend":"godot","itemId":int(item.id),"state":str(item.extra_data),"unchanged":true}
	var forced := 0
	if action == "roll" and before_roll.is_valid():
		var event: Dictionary = before_roll.call(uid,item)
		if event.get("cancelled",false):
			await database.rollback(); return {"backend":"godot","itemId":int(item.id),"unchanged":true}
		if not authority.actions.integer(event.get("result",0)): return await rollback("invalid_dice_override")
		forced = int(event.get("result",0))
	var pending: Variant = rigged_face(uid,peer) if action=="roll" else null
	if pending!=null:forced=int(pending)
	var result := await persist_roll(room_id,item,action,forced)
	if pending!=null and (result.get("pending",false) or result.get("error")=="database_commit_uncertain"):clear_rig(uid,peer)
	return result

func wired(room_id: int,item_id: int,action: String,guard: Callable) -> Dictionary:
	if action not in ["roll","close"] or not guard.call():return {"error":"wired_dice_invalid"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var room: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	var found: Dictionary = await database.query("SELECT i.id,i.item_id,i.extra_data,b.interaction_modes_count FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d AND b.interaction_type='dice' FOR UPDATE OF i" % [item_id,room_id])
	if room.has("error") or found.has("error"):return await rollback()
	if room.rows.is_empty() or int(room.rows[0].users)>0 or not guard.call():return await rollback("room_session_required")
	if found.rows.is_empty() or str(found.rows[0].extra_data)=="-1" or action=="close" and str(found.rows[0].extra_data) in ["","0"]:
		await database.rollback();return {"unchanged":true}
	return await persist_roll(room_id,found.rows[0],action,0,guard)

func persist_roll(room_id: int,item: Dictionary,action: String,forced: int,guard := Callable()) -> Dictionary:
	var staged := await stage_roll(room_id,item,action,forced)
	if staged.has("error"):return await rollback(str(staged.error))
	if guard.is_valid() and not guard.call():return await rollback("room_session_required")
	var committed: Dictionary = await database.commit()
	if committed.has("error"):
		scan_at = 0; return {"error":"database_commit_uncertain","itemId":int(item.id)}
	publish_rolls(room_id,[staged])
	return {"backend":"godot","itemId":int(item.id),"state":staged.state,"pending":action == "roll"}

# Caller owns the room, item and SQL transaction; publishing follows commit.
func stage_roll(room_id: int,item: Dictionary,action: String,forced: int,stagger := 0) -> Dictionary:
	var maximum := int(item.interaction_modes_count)
	if action == "roll" and forced <= 0 and (maximum <= 0 or maximum > 32767): return {"error":"invalid_dice_definition"}
	var value := "-1" if action == "roll" else "0"
	var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(value),int(item.id),room_id])
	if saved.has("error"): return {"error":"database_unavailable"}
	var job := {}
	if action == "roll":
		var wall := int(wall_millis.call()); var mono := int(now_millis.call())
		job = {"roll_key":Crypto.new().generate_random_bytes(16).hex_encode(),"item_id":int(item.id),"base_item_id":int(item.item_id),"origin_room_id":room_id,"maximum":maximum,"forced_result":forced,"ready_at":wall+DELAY+stagger,"due":mono+DELAY+stagger}
		saved = await database.query("INSERT INTO world_native_dice_rolls(roll_key,server_scope,item_id,base_item_id,origin_room_id,maximum,forced_result,created_at,ready_at) VALUES(%s,%s,%d,%d,%d,%d,%d,%d,%d)" % [Mysql.sql_text(job.roll_key),Mysql.sql_text(authority.scope),int(job.item_id),int(job.base_item_id),room_id,maximum,forced,wall,wall+DELAY])
		if saved.has("error"): return {"error":"database_unavailable"}
	return {"itemId":int(item.id),"state":value,"job":job}

func publish_rolls(room_id: int,staged: Array) -> void:
	for entry in staged:
		var job: Dictionary = entry.job
		if not job.is_empty():jobs[str(job.roll_key)] = job
		publish(room_id,int(entry.itemId),str(entry.state),true,true)

func needs_work(now: int) -> bool:
	if not authority.enabled() or now < retry_at: return false
	if now >= scan_at: return true
	for job in jobs.values():
		if now >= int(job.due): return true
	return false

func recover(now: int) -> Dictionary:
	var pruned: Dictionary = await database.query("DELETE FROM world_native_dice_rolls WHERE server_scope=%s AND status IN ('complete','discarded') AND completed_at<%d LIMIT 128" % [Mysql.sql_text(authority.scope),maxi(0,int(wall_millis.call())-RECEIPT_RETENTION)])
	if pruned.has("error"): return {"error":"database_unavailable"}
	var result: Dictionary = await database.query("SELECT d.*,i.room_id AS current_room_id,i.extra_data AS current_state,i.item_id AS current_base FROM world_native_dice_rolls d LEFT JOIN items i ON i.id=d.item_id WHERE d.server_scope=%s AND d.status='pending' ORDER BY d.ready_at,d.roll_key LIMIT 128" % Mysql.sql_text(authority.scope))
	if result.has("error"): return {"error":"database_unavailable"}
	for row in result.rows:
		var key := str(row.roll_key)
		if not jobs.has(key):
			row["due"] = now+maxi(0,int(row.ready_at)-int(wall_millis.call())); jobs[key] = row
		if row.current_base != null and int(row.current_base) == int(row.base_item_id) and str(row.current_state) == "-1": publish(int(row.current_room_id),int(row.item_id),"-1",int(row.current_room_id) == int(row.origin_room_id))
	scan_at = now+1000
	return {"recovered":result.rows.size()}

static func outcome(job: Dictionary) -> int:
	if int(job.forced_result) > 0: return int(job.forced_result)
	# Hidden cryptographic roll key makes this uniform result reproducible after
	# an uncertain commit/restart, without accepting a client-supplied seed.
	var random := RandomNumberGenerator.new()
	random.seed = str(job.roll_key).sha256_buffer().decode_u64(0)
	return random.randi_range(1,int(job.maximum))

func complete(job: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var result: Dictionary = await database.query("SELECT * FROM world_native_dice_rolls WHERE roll_key=%s AND server_scope=%s FOR UPDATE" % [Mysql.sql_text(job.roll_key),Mysql.sql_text(authority.scope)])
	if result.has("error"): return await rollback()
	if result.rows.is_empty(): await database.rollback(); jobs.erase(str(job.roll_key)); return {"unchanged":true}
	var record: Dictionary = result.rows[0]
	result = await database.query("SELECT i.id,i.item_id,i.room_id,i.extra_data,r.users AS legacy_users,u.online AS legacy_owner,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id LEFT JOIN rooms r ON r.id=i.room_id LEFT JOIN users u ON u.id=i.user_id WHERE i.id=%d FOR UPDATE OF i" % int(record.item_id))
	if result.has("error"): return await rollback()
	var item: Dictionary = {} if result.rows.is_empty() else result.rows[0]
	if str(record.status) != "pending":
		await database.rollback(); jobs.erase(str(job.roll_key))
		if str(record.status) == "complete" and not item.is_empty() and int(item.item_id) == int(record.base_item_id) and str(item.extra_data) == str(record.result): publish(int(item.room_id),int(item.id),str(record.result),int(item.room_id) == int(record.origin_room_id))
		return {"unchanged":true}
	var discarded := item.is_empty() or int(item.item_id) != int(record.base_item_id) or str(item.interaction_type) != "dice"
	var value := 0
	if not discarded:
		if (item.get("legacy_users") != null and int(item.legacy_users) > 0) or str(item.get("legacy_owner","0")) == "1": return await rollback("furniture_authority_not_migrated")
		if int(item.room_id) > 0 and not await authority.owns(int(item.room_id)): return await rollback("furniture_authority_not_migrated")
		value = outcome(record)
		result = await database.query("UPDATE items SET extra_data=%s WHERE id=%d" % [Mysql.sql_text(str(value)),int(item.id)])
		if result.has("error"): return await rollback()
	result = await database.query("UPDATE world_native_dice_rolls SET status=%s,result=%s,completed_at=%d WHERE roll_key=%s" % [Mysql.sql_text("discarded" if discarded else "complete"),"NULL" if discarded else str(value),int(wall_millis.call()),Mysql.sql_text(record.roll_key)])
	if result.has("error"): return await rollback()
	if (await database.commit()).has("error"): return {"error":"database_commit_uncertain"}
	jobs.erase(str(job.roll_key))
	if not discarded: publish(int(item.room_id),int(item.id),str(value),int(item.room_id) == int(record.origin_room_id),true)
	return {"completed":not discarded,"discarded":discarded}

func step(now: int) -> Dictionary:
	if now >= scan_at:
		var recovered := await recover(now)
		if recovered.has("error"): retry_at = now+1000; return recovered
	var selected := {}
	for job in jobs.values():
		if now >= int(job.due) and (selected.is_empty() or int(job.due) < int(selected.due)): selected = job
	if selected.is_empty(): return {"pending":jobs.size()}
	var result := await complete(selected)
	if result.has("error"):
		retry_at = now+250
		if result.error == "furniture_authority_not_migrated": selected.due = now+1000
	return result
