extends RefCounted
## Original Ecotron boxes and prize links. Definitions and random choice belong
## to the server; missing prize configuration never consumes submitted items.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Receipts = preload("res://native_receipts.gd")
var progression;var moderation;var database;var social;var rooms;var rewards;var receipts
var enabled := false
var draw: Callable = func(maximum: int):return randi_range(0,maximum-1)
func _init(authority,grants,active := false):
	progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rooms = authority.rooms;rewards = grants;receipts = Receipts.new(database);enabled = active
func configuration() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key`='recycler.value' OR `key`='hotel.catalog.recycler.enabled' OR `key`='hotel.ecotron.enabled' OR `key` LIKE 'hotel.ecotron.rarity.chance.%'")
	if found.has("error"):return {"error":"database_unavailable"}
	var config := {};var chances := {}
	for row in found.rows:config[str(row.key)] = str(row.value)
	for rarity in range(2,6):
		var value := str(config.get("hotel.ecotron.rarity.chance.%d" % rarity,""))
		if not value.is_valid_int() or int(value) < 1 or int(value) > 2147483647:return {"error":"invalid_recycler_probability"}
		chances[rarity] = int(value)
	var minimum := str(config.get("recycler.value","8"))
	if not minimum.is_valid_int() or int(minimum) <= 0:return {"error":"invalid_recycler_minimum"}
	found = await database.query("SELECT id FROM items_base WHERE item_name='ecotron_box' ORDER BY id LIMIT 2")
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != 1:return {"error":"recycler_box_definition_missing"}
	var prizes: Dictionary = await database.query("SELECT DISTINCT p.rarity,b.id,b.public_name,b.item_name,b.sprite_id,b.type FROM recycler_prizes p JOIN items_base b ON b.id=p.item_id ORDER BY p.rarity,b.id")
	if prizes.has("error"):return {"error":"database_unavailable"}
	return {"enabled":str(config.get("hotel.catalog.recycler.enabled","0")) == "1","visible":str(config.get("hotel.ecotron.enabled","0")) == "1","minimum":int(minimum),"chances":chances,"boxBaseId":int(found.rows[0].id),"prizes":prizes.rows,"configured":not prizes.rows.is_empty()}
static func selection(params: Dictionary) -> Dictionary:
	if not params.get("items") is Array or params.items.size() > 1000 or params.items.is_empty():return {"error":"invalid_recycler_selection"}
	var values: Array = [];var tokens: PackedStringArray = []
	for id in params.items:
		if not Rules.integer(id) or int(id) <= 0 or values.has(int(id)):return {"error":"invalid_recycler_selection"}
		values.append(int(id))
	values.sort()
	for id in values:tokens.append(str(id))
	return {"ids":values,"sql":",".join(tokens)}
func choose(config: Dictionary) -> Dictionary:
	var rarity := 1
	for candidate in [5,4,3,2]:
		if int(draw.call(int(config.chances[candidate]))) == int(config.chances[candidate])-1:rarity = candidate;break
	var candidates: Array = config.prizes.filter(func(prize):return int(prize.rarity) == rarity)
	if candidates.is_empty():return {"error":"recycler_prize_definition_missing","rarity":rarity}
	return candidates[int(draw.call(candidates.size()))]
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_recycler_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_recycler_session_required"}
	if method == "recycler.state":return await state(uid,peer,params)
	if method not in ["recycler.recycle","recycler.open"]:return {"error":"unknown_recycler_method"}
	if not Receipts.valid(params.get("request")):return {"error":"invalid_recycler_request"}
	var identity := {};var selected := {}
	if method == "recycler.recycle":
		selected = selection(params)
		if selected.has("error"):return selected
		identity = {"items":selected.ids}
	else:
		for key in ["roomId","itemId"]:
			if not Rules.integer(params.get(key)) or int(params[key]) <= 0:return {"error":"invalid_recycler_box"}
		identity = {"roomId":int(params.roomId),"itemId":int(params.itemId)}
	var previous: Dictionary = await receipts.lookup(uid,str(params.request),method,identity)
	if previous.has("error"):return previous
	if previous.has("receipt"):return previous.receipt
	var room: Dictionary = {}
	if method == "recycler.open":
		var member: Dictionary = rooms.runtime.membership.get(uid,{})
		if int(member.get("peer",0)) != peer or int(member.get("room",0)) != int(identity.roomId):return {"error":"room_session_required"}
		room = rooms.runtime.rooms.get(int(identity.roomId),{})
		if room.is_empty() or room.get("mutating",false):return {"error":"room_mutation_busy"}
		room.mutating = true
	var result := await transact(uid,peer,method,params,identity,selected,room)
	if not room.is_empty():room.mutating = false
	return result
func transact(uid: int,peer: int,method: String,params: Dictionary,identity: Dictionary,selected: Dictionary,room: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true,false)
	if user.has("error"):return await moderation.abort(str(user.error))
	var previous: Dictionary = await receipts.lookup(uid,str(params.request),method,identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var config := await configuration()
	if config.has("error"):return await moderation.abort(str(config.error))
	var result := await recycle(uid,selected,config) if method == "recycler.recycle" else await open_box(uid,peer,identity,room,config)
	if result.has("error"):return await moderation.abort(str(result.error))
	var projection: Dictionary = result.get("projection",{});result.erase("projection");result.backend = "godot";result.success = true
	if (await receipts.save(uid,str(params.request),method,identity,result)).has("error"):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_recycler_session_required")
	if not room.is_empty() and (int(rooms.runtime.membership.get(uid,{}).get("peer",0)) != peer or int(rooms.runtime.membership.get(uid,{}).get("room",0)) != int(room.id)):return await moderation.abort("room_session_required")
	if (await database.commit()).has("error"):
		if not room.is_empty():rooms.invalidate(int(room.id))
		return {"error":"database_commit_uncertain"}
	if not projection.is_empty():
		room.payload.furniture = projection.items;room.geometry = projection.geometry;room.surfaces = projection.surfaces
		rooms.runtime.index_pressure(room);rooms.runtime.refresh_occupancy(room)
		rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":int(identity.itemId),"ownerId":uid,"removed":true})
		rooms.runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true);rooms.inventory.refresh_actors(room,projection.affected)
	if social.peer(uid) == peer:social.event.emit([peer],"recycler.changed",result)
	return result
func recycle(uid: int,selected: Dictionary,config: Dictionary) -> Dictionary:
	if not config.enabled:return {"error":"recycler_disabled"}
	if selected.ids.size() < int(config.minimum):return {"error":"recycler_selection_too_small"}
	if not config.configured:return {"error":"recycler_prize_definition_missing"}
	var found: Dictionary = await database.query("SELECT i.id,i.user_id,i.room_id,i.guild_id,b.allow_recycle,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS reserved,EXISTS(SELECT 1 FROM items_presents p WHERE p.item_id=i.id) AS present FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id IN(%s) ORDER BY i.id FOR UPDATE OF i" % str(selected.sql))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != selected.ids.size():return {"error":"recycler_item_not_owned"}
	for item in found.rows:
		if int(item.user_id) != uid or int(item.room_id) != 0:return {"error":"recycler_item_not_owned"}
		if str(item.allow_recycle) != "1" or int(item.guild_id) != 0 or int(item.present) != 0:return {"error":"recycler_item_forbidden"}
		if int(item.reserved) != 0:return {"error":"recycler_item_reserved"}
	var prize := choose(config)
	if prize.has("error"):return prize
	# Calendar.getInstance() uses the server's local date, not UTC.
	var date := Time.get_date_dict_from_system();var stamp := "%d-%d-%d" % [int(date.day),int(date.month),int(date.year)]
	var added: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data) VALUES(%d,%d,0,%s)" % [uid,int(config.boxBaseId),Mysql.sql_text(stamp)])
	if added.has("error"):return {"error":"database_unavailable"}
	var box := int(added.insert_id)
	if not await rewards.write("INSERT INTO items_presents(item_id,base_item_reward) VALUES(%d,%d)" % [box,int(prize.id)]):return {"error":"database_unavailable"}
	var removed: Dictionary = await database.query("DELETE FROM items WHERE user_id=%d AND room_id=0 AND id IN(%s)" % [uid,str(selected.sql)])
	if removed.has("error") or int(removed.get("affected",-1)) != selected.ids.size():return {"error":"database_unavailable"}
	var award: Dictionary = await progression.awards.progress(uid,"FurnimaticQuest")
	if award.has("error"):return award
	return {"box":{"id":box,"baseId":int(config.boxBaseId),"date":stamp},"items":[box],"consumed":selected.ids,"awards":[award]}
func open_box(uid: int,peer: int,identity: Dictionary,room: Dictionary,config: Dictionary) -> Dictionary:
	var owner: Dictionary = await rooms.catalog.account(uid)
	var original: Dictionary = await rooms.catalog.room(int(identity.roomId),true)
	if owner.has("error"):return owner
	if original.has("error"):return original
	if int(original.owner_id) != uid and str(owner.acc_anyroomowner) != "1":return {"error":"room_owner_required"}
	var found: Dictionary = await database.query("SELECT i.id,i.item_id,i.room_id,i.extra_data,p.base_item_reward FROM items i JOIN items_presents p ON p.item_id=i.id WHERE i.id=%d FOR UPDATE OF i,p" % int(identity.itemId))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != 1:return {"error":"recycler_box_not_found"}
	var box: Dictionary = found.rows[0]
	if int(box.item_id) != int(config.boxBaseId) or int(box.room_id) != int(identity.roomId) or str(box.extra_data).is_empty():return {"error":"invalid_recycler_box"}
	var reward: Dictionary = await rewards.item(uid,int(box.base_item_reward))
	if reward.has("error"):return reward
	if not reward.has("id"):return {"error":"recycler_reward_definition_missing"}
	var projected: Dictionary = await rooms.inventory.mutate(uid,peer,"rooms.pickup",{"itemId":int(identity.itemId)},int(identity.roomId),room)
	if projected.has("error"):return projected
	if not await rewards.write("DELETE FROM items_presents WHERE item_id=%d" % int(identity.itemId)) or not await rewards.write("DELETE FROM items WHERE id=%d AND room_id=0" % int(identity.itemId)):return {"error":"database_unavailable"}
	return {"boxId":int(identity.itemId),"roomId":int(identity.roomId),"reward":reward,"items":[int(reward.id)],"projection":projected}
func state(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("after",0)) or int(params.get("after",0)) < 0:return {"error":"invalid_recycler_cursor"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	var config := await configuration()
	if config.has("error"):return config
	var found: Dictionary = await database.query("SELECT i.id,i.item_id,b.public_name FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.user_id=%d AND i.room_id=0 AND i.id>%d AND COALESCE(i.guild_id,0)=0 AND b.allow_recycle='1' AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AND NOT EXISTS(SELECT 1 FROM items_presents p WHERE p.item_id=i.id) ORDER BY i.id LIMIT 101" % [uid,int(params.get("after",0))])
	if found.has("error"):return {"error":"database_unavailable"}
	var more: bool = found.rows.size() > 100
	if more:found.rows.resize(100)
	config.backend = "godot";config.items = found.rows;config.more = more;config.next = int(found.rows[-1].id) if not found.rows.is_empty() else int(params.get("after",0));config.boxes = []
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) == peer:
		var boxes: Dictionary = await database.query("SELECT i.id,i.extra_data FROM items i WHERE i.item_id=%d AND i.room_id=%d ORDER BY i.id" % [int(config.boxBaseId),int(member.room)])
		if boxes.has("error"):return {"error":"database_unavailable"}
		config.boxes = boxes.rows;config.roomId = int(member.room)
	return config
