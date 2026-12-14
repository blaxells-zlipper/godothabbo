extends RefCounted
## Native two-stage trades. Offers reserve inventory; ownership and original
## audit logs change together only after both participants confirm that revision.
const Mysql = preload("res://mysql.gd")
const Catalog = preload("res://room_catalog.gd")
signal event(recipients: Array, topic: String, payload: Dictionary)
var database
var rooms
var social
var scope: String
var recovered := false
var active: Dictionary = {}
var suspended := false
var last_start: Dictionary = {}
var session_peers: Dictionary = {}
var next_cleanup_msec := 0
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())
const ITEM_COLUMNS := "i.id,i.user_id,i.room_id,i.item_id,i.extra_data,i.limited_data,i.wall_pos,i.guild_id,b.sprite_id,b.item_name,b.type,b.allow_trade"

func _init(connection, authority, messenger) -> void:
	database = connection; rooms = authority; social = messenger; scope = rooms.scope

func authenticated(uid: int, peer: int) -> void:
	session_peers[uid] = peer; last_start[uid] = int(unix_seconds.call())

func peer_closed(uid: int, peer: int) -> void:
	if int(session_peers.get(uid,0)) == peer:
		session_peers.erase(uid); last_start.erase(uid)

func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":error}

func write(sql: String) -> bool:
	return not (await database.query(sql)).has("error")

func recover() -> bool:
	if recovered: return true
	if (await database.begin()).has("error"): return false
	# A service restart closes its old peer-bound trades; ownership was never
	# moved into escrow, so releasing reservations restores usable inventory.
	if not await write("DELETE r FROM world_native_trade_items r JOIN world_native_trades t ON t.trade_key=r.trade_key WHERE t.server_scope=%s AND t.status='active'" % Mysql.sql_text(scope)):
		await database.rollback(); return false
	if not await write("UPDATE world_native_trades SET status='cancelled' WHERE server_scope=%s AND status='active'" % Mysql.sql_text(scope)):
		await database.rollback(); return false
	var committed: Dictionary = await database.commit()
	recovered = not committed.has("error"); return recovered

func live(state: Dictionary) -> bool:
	for member in state.members:
		var uid := int(member.id); var peer := int(member.peer)
		if social.peer(uid) != peer or not rooms.runtime.membership.has(uid): return false
		var membership: Dictionary = rooms.runtime.membership[uid]
		if int(membership.peer) != peer or int(membership.room) != int(state.roomId) or int(membership.get("generation",0)) != int(member.get("roomGeneration",0)): return false
	return true

func remember(state: Dictionary) -> void:
	if str(state.status) == "active": active[str(state.key)] = state.duplicate(true)
	else: active.erase(str(state.key))

func view(state: Dictionary) -> Dictionary:
	var result := state.duplicate(true); result.backend = "godot"
	for member in result.members:
		member.erase("peer")
		member.erase("roomGeneration")
		for item in member.items: item.erase("fingerprint")
	return result

func notify(state: Dictionary) -> void:
	var peers: Array = []
	for member in state.members:
		var id := int(member.id); var peer := int(member.peer)
		if social.peer(id) == peer: peers.append(peer)
	if not peers.is_empty(): event.emit(peers,"trade.state",view(state))

func pending_cleanup() -> bool:
	if Time.get_ticks_msec() < next_cleanup_msec: return false
	for state in active.values():
		if not live(state): return true
	return false

func cleanup() -> void:
	next_cleanup_msec = Time.get_ticks_msec()+1000
	for key in active.keys():
		if live(active[key]): continue
		var state: Dictionary = await load_trade(key)
		if state.has("error"): continue
		if str(state.status) != "active": remember(state); notify(state); continue
		await cancel(state,"participant_left")

func load_trade(key: String, lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT state,status FROM world_native_trades WHERE trade_key=%s AND server_scope=%s%s" % [Mysql.sql_text(key),Mysql.sql_text(scope)," FOR UPDATE" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty(): return {"error":"trade_not_found"}
	var state = JSON.parse_string(str(result.rows[0].state))
	if not state is Dictionary or not state.get("members") is Array or state.members.size() != 2: return {"error":"invalid_trade_state"}
	state.status = str(result.rows[0].status)
	if state.status == "cancelled" and not state.has("reason"): state.reason = "server_restarted"
	return state

static func member(state: Dictionary, uid: int) -> Dictionary:
	for entry in state.members:
		if int(entry.id) == uid: return entry
	return {}

func users(ids: Array, lock := false) -> Dictionary:
	var ordered := ids.duplicate(); ordered.sort()
	var list := ",".join(ordered.map(func(id):return str(int(id))))
	var result: Dictionary = await database.query("SELECT u.id,u.username,u.ip_current,u.online,u.disabled,s.can_trade,s.perk_trade,p.acc_trade_anywhere FROM users u LEFT JOIN users_settings s ON s.user_id=u.id LEFT JOIN permissions p ON p.id=u.rank WHERE u.id IN (%s) ORDER BY u.id%s" % [list," FOR UPDATE OF u,s" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.size() != ids.size(): return {"error":"account_unavailable"}
	for user in result.rows:
		if str(user.disabled) != "0": return {"error":"account_unavailable"}
		if str(user.online) != "0": return {"error":"account_owned_by_legacy_service"}
	return result

func rules() -> Dictionary:
	var result: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('hotel.trading.enabled','hotel.trading.requires.perk','hotel.talenttrack.enabled','hotel.log.trades','redeem.currency.trade')")
	if result.has("error"): return {"error":"database_unavailable"}
	var values := {"hotel.trading.enabled":"1","hotel.trading.requires.perk":"1","hotel.talenttrack.enabled":"1","hotel.log.trades":"1","redeem.currency.trade":"1"}
	for entry in result.rows: values[str(entry.key)] = str(entry.value)
	return values

static func eligible(accounts: Array, settings: Dictionary) -> bool:
	for user in accounts:
		# Missing settings have the original SQL defaults of enabled trade/perk.
		if user.can_trade != null and str(user.can_trade) != "1": return false
		if settings["hotel.trading.requires.perk"] == "1" and settings["hotel.talenttrack.enabled"] == "1" and user.perk_trade != null and str(user.perk_trade) != "1": return false
	return true

func save(state: Dictionary) -> Dictionary:
	state.sequence = int(state.sequence)+1
	if not await write("UPDATE world_native_trades SET status=%s,state=%s WHERE trade_key=%s AND server_scope=%s" % [Mysql.sql_text(state.status),Mysql.sql_text(JSON.stringify(state)),Mysql.sql_text(state.key),Mysql.sql_text(scope)]): return await abort()
	var committed: Dictionary = await database.commit()
	if committed.has("error"): return {"error":"database_commit_uncertain","tradeKey":state.key}
	remember(state); notify(state); return view(state)

func cancel(state: Dictionary, reason: String) -> Dictionary:
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	state = await load_trade(str(state.key),true)
	if state.has("error"): return await abort(str(state.error))
	if str(state.status) != "active": await database.rollback(); remember(state); notify(state); return view(state)
	if not await write("DELETE FROM world_native_trade_items WHERE trade_key=%s" % Mysql.sql_text(state.key)): return await abort()
	state.status = "cancelled"; state.reason = reason
	return await save(state)

func start(uid: int, peer: int, target: int) -> Dictionary:
	var now := int(unix_seconds.call())
	if now-int(last_start.get(uid,0)) <= 10: return {"error":"trade_start_rate_limited"}
	last_start[uid] = now
	if uid == target: return {"error":"cannot_trade_self"}
	if not rooms.runtime.membership.has(target) or int(rooms.runtime.membership[target].room) != int(rooms.runtime.membership[uid].room): return {"error":"trade_target_not_in_room"}
	var target_peer := int(rooms.runtime.membership[target].peer)
	if social.peer(target) != target_peer: return {"error":"trade_target_not_in_room"}
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var accounts := await users([uid,target],true)
	if accounts.has("error"): return await abort(str(accounts.error))
	var config := await rules()
	if config.has("error"): return await abort()
	var owner: Dictionary = accounts.rows[0] if int(accounts.rows[0].id) == uid else accounts.rows[1]
	var room_id := int(rooms.runtime.membership[uid].room)
	var result: Dictionary = await database.query("SELECT owner_id,trade_mode,users,guild_id FROM rooms WHERE id=%d" % room_id)
	if result.has("error") or result.rows.is_empty(): return await abort("room_not_found")
	var room: Dictionary = result.rows[0]
	if int(room.users) > 0: return await abort("room_owned_by_legacy_service")
	if int(room.guild_id) > 0 and (rooms.groups == null or not rooms.groups.enabled): return await abort("room_group_authority_pending")
	if str(owner.acc_trade_anywhere) != "1" and (config["hotel.trading.enabled"] != "1" or int(room.trade_mode) == 0 or (int(room.trade_mode) == 1 and int(room.owner_id) != uid)): return await abort("trade_not_allowed_here")
	if not eligible(accounts.rows,config): return await abort("trade_account_disabled")
	result = await database.query("SELECT 1 FROM users_ignored WHERE user_id=%d AND target_id=%d LIMIT 1" % [target,uid])
	if result.has("error"): return await abort()
	if not result.rows.is_empty(): return await abort("trade_target_unavailable")
	result = await database.query("SELECT trade_key FROM world_native_trades WHERE status='active' AND (user_one_id IN (%d,%d) OR user_two_id IN (%d,%d)) LIMIT 1" % [uid,target,uid,target])
	if result.has("error"): return await abort()
	if not result.rows.is_empty(): return await abort("trade_already_open")
	var state := {"key":Crypto.new().generate_random_bytes(16).hex_encode(),"roomId":room_id,"revision":0,"sequence":0,"status":"active","phase":"offer","members":[]}
	for id in [uid,target]:
		var user: Dictionary = accounts.rows[0] if int(accounts.rows[0].id) == id else accounts.rows[1]
		state.members.append({"id":id,"name":str(user.username),"peer":peer if id == uid else target_peer,"roomGeneration":int(rooms.runtime.membership[id].get("generation",0)),"items":[],"accepted":false,"confirmed":false})
	if not live(state): return await abort("trade_participant_left")
	if not await write("INSERT INTO world_native_trades(trade_key,server_scope,user_one_id,user_two_id,status,state,created_at) VALUES(%s,%s,%d,%d,'active',%s,%d)" % [Mysql.sql_text(state.key),Mysql.sql_text(scope),uid,target,Mysql.sql_text(JSON.stringify(state)),now]): return await abort()
	return await save(state)

static func fingerprint(item: Dictionary) -> String:
	return JSON.stringify([int(item.id),int(item.user_id),int(item.item_id),str(item.extra_data),str(item.limited_data),str(item.wall_pos),int(item.guild_id),int(item.sprite_id),str(item.item_name),str(item.type)]).sha256_text()

static func item_view(item: Dictionary) -> Dictionary:
	return {"id":int(item.id),"sprite_id":int(item.sprite_id),"type":str(item.type),"name":str(item.item_name),"item_id":int(item.item_id),"limited_data":str(item.limited_data),"fingerprint":fingerprint(item)}

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not rooms.enabled(): return {"error":"native_rooms_not_enabled"}
	if social.peer(uid) != peer: return {"error":"native_trade_session_required"}
	if suspended and method not in ["trade.current","trade.state","trade.cancel"]:return {"error":"native_trade_suspended"}
	if not await recover(): return {"error":"database_unavailable"}
	if method == "trade.current":
		var result: Dictionary = await database.query("SELECT trade_key FROM world_native_trades WHERE server_scope=%s AND (user_one_id=%d OR user_two_id=%d) ORDER BY (status='active') DESC,created_at DESC,trade_key DESC LIMIT 1" % [Mysql.sql_text(scope),uid,uid])
		if result.has("error"): return {"error":"database_unavailable"}
		if result.rows.is_empty(): return {"backend":"godot","empty":true}
		var state := await load_trade(str(result.rows[0].trade_key))
		if not state.has("error"): remember(state)
		if not state.has("error") and state.status == "active" and not live(state): return await cancel(state,"participant_left")
		if not state.has("error"): notify(state)
		return state if state.has("error") else view(state)
	if not rooms.runtime.membership.has(uid) or int(rooms.runtime.membership[uid].peer) != peer: return {"error":"room_session_required"}
	if method == "trade.start":
		if not rooms.valid_id(params.get("userId")): return {"error":"invalid_trade_target"}
		return await start(uid,peer,int(params.userId))
	if method not in ["trade.offer","trade.remove","trade.accept","trade.unaccept","trade.confirm","trade.cancel","trade.state"]: return {"error":"unknown_trade_method"}
	if not params.get("key") is String or str(params.key).length() != 32: return {"error":"invalid_trade_key"}
	for character in str(params.key):
		if character not in "0123456789abcdef": return {"error":"invalid_trade_key"}
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var state := await load_trade(str(params.key),true)
	if state.has("error"): return await abort(str(state.error))
	var participant := member(state,uid)
	if participant.is_empty(): return await abort("trade_participant_required")
	if state.status != "active": await database.rollback(); remember(state); notify(state); return view(state)
	if not live(state):
		await database.rollback(); return await cancel(state,"participant_left")
	if int(participant.peer) != peer: return await abort("native_trade_session_required")
	if method == "trade.state": await database.rollback(); remember(state); notify(state); return view(state)
	if method == "trade.cancel": await database.rollback(); return await cancel(state,"cancelled_by_participant")
	if not Catalog.integer(params.get("revision")) or int(params.revision) != int(state.revision): return await abort("trade_offer_changed")
	var accounts := await users(state.members.map(func(entry):return int(entry.id)),true)
	if accounts.has("error"): return await abort(str(accounts.error))
	if method in ["trade.offer","trade.remove"]:
		if not rooms.valid_id(params.get("itemId")): return await abort("invalid_trade_item")
		var id := int(params.itemId)
		var existing: Array = participant.items.filter(func(item):return int(item.id) == id)
		if method == "trade.offer":
			if not existing.is_empty(): await database.rollback(); return view(state)
			if participant.items.size() >= 1000: return await abort("trade_offer_streaming_pending")
			var found: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.user_id=%d AND i.room_id=0 FOR UPDATE OF i" % [ITEM_COLUMNS,id,uid])
			if found.has("error"): return await abort()
			if found.rows.is_empty() or str(found.rows[0].allow_trade) != "1" or (int(found.rows[0].guild_id) != 0 and (rooms.groups == null or not rooms.groups.enabled)) or str(found.rows[0].type) not in ["s","i"]: return await abort("trade_item_not_available")
			var reservation: Dictionary = await database.query("SELECT 1 FROM world_native_trade_items WHERE item_id=%d FOR UPDATE" % id)
			if reservation.has("error"): return await abort()
			if not reservation.rows.is_empty(): return await abort("furniture_reserved_for_trade")
			if not await write("INSERT INTO world_native_trade_items(item_id,trade_key,user_id) VALUES(%d,%s,%d)" % [id,Mysql.sql_text(state.key),uid]): return await abort()
			participant.items.append(item_view(found.rows[0]))
		else:
			if participant.accepted: return await abort("trade_offer_locked")
			if existing.is_empty(): await database.rollback(); return view(state)
			if not await write("DELETE FROM world_native_trade_items WHERE item_id=%d AND trade_key=%s" % [id,Mysql.sql_text(state.key)]): return await abort()
			participant.items = participant.items.filter(func(item):return int(item.id) != id)
		state.revision = int(state.revision)+1; state.phase = "offer"
		for entry in state.members: entry.accepted = false; entry.confirmed = false
	elif method in ["trade.accept","trade.unaccept"]:
		participant.accepted = method == "trade.accept"
		if not participant.accepted:
			state.phase = "offer"
			for entry in state.members: entry.confirmed = false
		elif state.members.all(func(entry):return bool(entry.accepted)): state.phase = "confirm"
	elif method == "trade.confirm":
		if state.phase != "confirm" or not state.members.all(func(entry):return bool(entry.accepted)): return await abort("trade_both_accept_required")
		participant.confirmed = true
		if state.members.all(func(entry):return bool(entry.confirmed)):
			var settled := await settle(state,accounts.rows)
			if settled.has("error"): return await abort(str(settled.error))
	if not live(state): return await abort("trade_participant_left")
	return await save(state)

static func credits_by_name(name: String, enabled: bool) -> int:
	if not enabled or (not name.begins_with("CF_") and not name.begins_with("CFC_")): return 0
	var token := name.get_slice("_",1); var pattern := RegEx.new(); pattern.compile("^[+-]?[0-9]+$")
	if pattern.search(token) == null: return 0
	if token.begins_with("-"): return 0
	token = token.trim_prefix("+").lstrip("0")
	if token.length() > 10: return 0
	var value := token.to_int()
	return value if value > 0 and value <= 2147483647 else 0

func settle(state: Dictionary, accounts: Array) -> Dictionary:
	var config := await rules()
	if config.has("error"): return config
	if not eligible(accounts,config): return {"error":"trade_account_disabled"}
	var audit_id := 0
	if config["hotel.log.trades"] == "1":
		var one: Dictionary = accounts[0] if int(accounts[0].id) == int(state.members[0].id) else accounts[1]
		var two: Dictionary = accounts[0] if int(accounts[0].id) == int(state.members[1].id) else accounts[1]
		var log: Dictionary = await database.query("INSERT INTO room_trade_log(user_one_id,user_two_id,user_one_ip,user_two_ip,timestamp,user_one_item_count,user_two_item_count) VALUES(%d,%d,%s,%s,%d,%d,%d)" % [int(one.id),int(two.id),Mysql.sql_text(str(one.ip_current)),Mysql.sql_text(str(two.ip_current)),int(unix_seconds.call()),state.members[0].items.size(),state.members[1].items.size()])
		if log.has("error"): return {"error":"database_unavailable"}
		audit_id = int(log.insert_id)
	var transferred: Array = []; var redeemed: Array = []
	for index in range(2):
		var sender: Dictionary = state.members[index]; var recipient: Dictionary = state.members[1-index]
		for snapshot in sender.items:
			var id := int(snapshot.id)
			var found: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id JOIN world_native_trade_items r ON r.item_id=i.id AND r.trade_key=%s AND r.user_id=%d WHERE i.id=%d AND i.user_id=%d AND i.room_id=0 FOR UPDATE OF i,r" % [ITEM_COLUMNS,Mysql.sql_text(state.key),int(sender.id),id,int(sender.id)])
			if found.has("error"): return {"error":"database_unavailable"}
			if found.rows.is_empty() or str(found.rows[0].allow_trade) != "1" or fingerprint(found.rows[0]) != str(snapshot.fingerprint): return {"error":"trade_item_changed"}
			var worth := credits_by_name(str(found.rows[0].item_name),config["redeem.currency.trade"] == "1")
			if audit_id > 0 and not await write("INSERT INTO room_trade_log_items(id,item_id,user_id) VALUES(%d,%d,%d)" % [audit_id,id,int(sender.id)]): return {"error":"database_unavailable"}
			if worth > 0:
				if not await write("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=0" % [id,int(sender.id)]): return {"error":"database_unavailable"}
				var credited: Dictionary = await database.query("UPDATE users SET credits=credits+%d WHERE id=%d AND credits<=%d" % [worth,int(recipient.id),2147483647-worth])
				if credited.has("error") or int(credited.affected) != 1: return {"error":"trade_credit_limit"}
				redeemed.append({"itemId":id,"userId":int(recipient.id),"credits":worth})
			else:
				if not await write("UPDATE items SET user_id=%d WHERE id=%d AND user_id=%d AND room_id=0" % [int(recipient.id),id,int(sender.id)]): return {"error":"database_unavailable"}
				transferred.append({"itemId":id,"from":int(sender.id),"to":int(recipient.id)})
	if not await write("DELETE FROM world_native_trade_items WHERE trade_key=%s" % Mysql.sql_text(state.key)): return {"error":"database_unavailable"}
	state.status = "completed"; state.result = {"logId":audit_id,"transferred":transferred,"redeemed":redeemed}
	return {}
