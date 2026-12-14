extends RefCounted
## Original gift authority. SQL owns contents and receipts; the room contains
## only the original public card. A delayed job never survives actor replacement.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Data = preload("res://gift_data.gd")
const Factory = preload("res://gift_factory.gd")
const Inventory = preload("res://room_inventory.gd")
const Furniture = preload("res://room_furniture.gd")
const Text = preload("res://room_text.gd")
const Delivery = preload("res://catalog_delivery.gd")
var economy;var database;var rooms;var social;var receipts;var factory;var limited
var enabled := false
var filter_text: Callable
var publish_awards: Callable
var awards
var clock_ms: Callable = func():return Time.get_ticks_msec()
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())
var run_id := str(Time.get_unix_time_from_system()).sha256_text().left(32)+str(randi()).left(8)
var jobs := {};var ghosts := {};var last_purchase := {};var busy := false;var recovery_checked := false;var storage_ready := false
func _init(owner):
	economy = owner;database = owner.database;rooms = owner.rooms;social = owner.social
	receipts = Receipts.new(database);factory = Factory.new(database,social);limited = preload("res://limited_catalog.gd").new(database)
func authenticated(uid: int,peer: int) -> bool:return uid > 0 and peer > 0 and social.peer(uid) == peer
func failure(code: String) -> Dictionary:return {"error":code,"success":false}
func abort(result: Dictionary) -> Dictionary:
	await database.rollback();return result
func storage() -> bool:
	if storage_ready:return true
	var found: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','users_currency','users_badges','rooms','items','items_teleports','items_hoppers','catalog_items','catalog_items_limited','world_native_purchases','world_native_gift_claims')")
	storage_ready = not found.has("error") and found.rows.size()==11 and found.rows.all(func(row):return str(row.engine).to_lower()=="innodb")
	return storage_ready
func config() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.gifts.length.max','hotel.gifts.special.price','hotel.gifts.box_types','hotel.gifts.ribbon_types','hotel.catalog.purchase.cooldown')")
	if found.has("error"):return failure("database_unavailable")
	var values := {}
	for row in found.rows:values[str(row.key)] = str(row.value)
	var maps: Dictionary = await database.query("SELECT g.sprite_id,g.item_id,g.type FROM gift_wrappers g JOIN items_base b ON b.id=g.item_id AND b.sprite_id=g.sprite_id WHERE b.interaction_type='gift' ORDER BY g.id")
	if maps.has("error"):return failure("database_unavailable")
	var result := {"enabled":enabled,"price":maxi(0,int(values.get("hotel.gifts.special.price","2"))),"maxMessageLength":140,"backendMaxMessageLength":maxi(0,int(values.get("hotel.gifts.length.max","300"))),"shapes":[],"ribbons":[],"wrappers":[],"giftFurnis":[],"_maps":{},"_cooldown":maxi(0,int(values.get("hotel.catalog.purchase.cooldown","1")))}
	for value in str(values.get("hotel.gifts.box_types","0,1,2,3,4,5,6,8")).split(",",false):
		if value.is_valid_int():result.shapes.append(int(value))
	for value in str(values.get("hotel.gifts.ribbon_types","0,1,2,3,4,5,6,7,8,9,10")).split(",",false):
		if value.is_valid_int():result.ribbons.append(int(value))
	for row in maps.rows:
		var sprite := int(row.sprite_id);var special := str(row.type) == "wrapper"
		if str(row.type) not in ["gift","wrapper"]:continue
		result._maps[sprite] = {"base":int(row.item_id),"special":special}
		result["wrappers" if special else "giftFurnis"].append(sprite)
	return result
func identity(params: Dictionary) -> Dictionary:
	var result := {}
	for key in ["pageId","offerId","extraData","receiver","message","spriteId","shape","ribbon","showSender"]:result[key] = params.get(key)
	return result
func valid_params(params: Dictionary) -> bool:
	for key in ["pageId","offerId","spriteId","shape","ribbon"]:
		if not preload("res://room_catalog.gd").integer(params.get(key)):return false
	for key in ["extraData","receiver","message"]:
		if not params.get(key) is String:return false
	return params.get("showSender") is bool and int(params.pageId)>0 and int(params.offerId)>0 and Text.java_length(str(params.receiver))<=100 and Text.java_length(str(params.extraData))<=10000 and Text.java_length(str(params.message))<=10000
func users(ids: Array,actor: int,cleanup := false) -> Dictionary:
	var ordered: Array = []
	for id in ids:
		if int(id)>0 and not ordered.has(id):ordered.append(id)
	ordered.sort();var result := {}
	for id in ordered:
		var selected: Dictionary = await database.query("SELECT u.id,u.username,u.look,u.rank,u.credits,u.online,u.disabled,p.acc_infinite_credits,p.acc_infinite_points,p.acc_infinite_pixels,p.acc_anyroomowner FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d FOR UPDATE OF u" % int(id))
		if selected.has("error"):return failure("database_unavailable")
		if selected.rows.is_empty():return failure("account_unavailable")
		var row: Dictionary = selected.rows[0]
		if not cleanup and str(row.online) != "0":return failure("account_owned_by_legacy_service")
		if not cleanup and int(id)==actor and str(row.disabled)!="0":return failure("account_unavailable")
		result[int(id)] = row
	return {"users":result}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return failure("native_gifts_not_enabled")
	if not authenticated(uid,peer):return failure("room_connection_closed")
	if busy:return failure("gift_operation_busy")
	busy = true
	var result: Dictionary
	match method:
		"economy.gifts.configuration":
			result = await config();result.erase("_maps");result.erase("_cooldown")
		"economy.gifts.quote","economy.gifts.send":result = await send(uid,peer,params,method.ends_with("quote"))
		"economy.gifts.open":result = await open(uid,peer,params)
		"economy.gifts.status":result = await status(uid,params)
		_:result = failure("unknown_gift_method")
	busy = false;return result
func send(uid: int,peer: int,params: Dictionary,quote: bool) -> Dictionary:
	if not valid_params(params):return failure("invalid_gift_parameters")
	var key := str(params.get("request",""));var original := identity(params)
	if not quote:
		if not Receipts.valid(key):return failure("invalid_operation_request")
		var previous: Dictionary = await receipts.lookup(uid,key,"gift-send",original)
		if previous.has("error"):return previous
		if previous.has("receipt"):return previous.receipt
	if not quote and not await storage():return {"error":"database_unavailable","reason":"gift_transaction_storage_required","success":false}
	var settings := await config()
	if settings.has("error"):return settings
	if not settings._maps.has(int(params.spriteId)) or not settings.shapes.has(int(params.shape)) or not settings.ribbons.has(int(params.ribbon)):return failure("invalid_gift_wrapper")
	var recipient: Dictionary = await database.query("SELECT id FROM users WHERE username=%s LIMIT 1" % Mysql.sql_text(str(params.receiver)))
	if recipient.has("error"):return failure("database_unavailable")
	if recipient.rows.is_empty():return failure("gift_recipient_not_found")
	var target := int(recipient.rows[0].id)
	if (await database.begin()).has("error"):return failure("database_unavailable")
	var locked := await users([uid,target],uid)
	if locked.has("error"):return await abort(locked)
	var sender: Dictionary = locked.users[uid]
	if not quote:
		var previous: Dictionary = await receipts.lookup(uid,key,"gift-send",original)
		if previous.has("error"):return await abort(previous)
		if previous.has("receipt"):await database.rollback();return previous.receipt
		if int(unix_seconds.call())-int(last_purchase.get(uid,-2147483648)) < int(settings._cooldown):return await abort(failure("catalog_purchase_cooldown"))
		last_purchase[uid] = int(unix_seconds.call())
	var page: Dictionary = await economy.furnis.page(sender,int(params.pageId))
	if page.has("error"):return await abort(page)
	var offered: Dictionary = await database.query("SELECT * FROM catalog_items WHERE id=%d AND page_id=%d FOR UPDATE" % [int(params.offerId),int(params.pageId)])
	if offered.has("error"):return await abort(failure("database_unavailable"))
	if offered.rows.is_empty():return await abort(failure("catalog_offer_unavailable"))
	var offer: Dictionary = offered.rows[0];var plan := Delivery.bundle(str(offer.item_ids),int(offer.amount))
	if plan.has("error") or int(plan.get("count",0))!=1 or plan.get("items",{}).size()!=1 or int(offer.amount)!=1:return await abort(failure("gift_single_product_required"))
	var base_id := int(plan.items.keys()[0]);var definition: Dictionary = await database.query("SELECT * FROM items_base WHERE id=%d" % base_id)
	if definition.has("error"):return await abort(failure("database_unavailable"))
	if definition.rows.is_empty():return await abort(failure("catalog_reward_definition_missing"))
	var base: Dictionary = definition.rows[0]
	if str(base.allow_gift)!="1":return await abort(failure("catalog_product_not_giftable"))
	var rejected := Factory.rejection(base,offer)
	if not rejected.is_empty():return await abort(failure(rejected))
	if str(offer.club_only)=="1":
		var club: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,int(unix_seconds.call())])
		if club.has("error"):return await abort(failure("database_unavailable"))
		if club.rows.is_empty():return await abort(failure("catalog_club_required"))
	var credits := int(offer.cost_credits);var points := int(offer.cost_points);var points_type := int(offer.points_type)
	if credits<0 or points<0 or points_type<0:return await abort(failure("invalid_catalog_price"))
	var currency: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,points_type])
	if currency.has("error"):return await abort(failure("database_unavailable"))
	var balance := 0 if currency.rows.is_empty() else int(currency.rows[0].amount)
	if int(sender.credits)<credits or balance<points:return await abort(failure("insufficient_funds"))
	if quote:
		await database.rollback();return {"success":true,"credits":credits,"points":points,"pointsType":points_type,"wrapperPrice":int(settings.price),"recipientId":target}
	var message := str(params.message)
	if not filter_text.is_valid():return await abort(failure("gift_filter_unavailable"))
	var filtered: Dictionary = await filter_text.call(uid,message)
	if filtered.has("error"):return await abort(filtered)
	message = Text.java_cut(str(filtered.get("text",message)),int(settings.backendMaxMessageLength))
	var serial := {}
	if int(offer.limited_stack)>0:
		serial = await limited.reserve(uid,offer,int(unix_seconds.call()))
		if serial.has("error"):return await abort(serial)
	var staged: Dictionary = await factory.stage(target,base,offer,sender,str(params.extraData),serial)
	if staged.has("error"):return await abort(staged)
	var box: Dictionary = settings._maps[int(params.spriteId)]
	var raw := Data.encode(staged.ids,int(params.shape),int(params.ribbon),bool(params.showSender),message,sender)
	if Data.parse(raw).has("error"):return await abort(failure("invalid_gift_data"))
	var wrapped: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data,limited_data) VALUES(%d,%d,0,%s,'0:0')" % [target,int(box.base),Mysql.sql_text(raw)])
	if wrapped.has("error"):return await abort(failure("database_unavailable"))
	var box_id := int(wrapped.insert_id)
	if not serial.is_empty():
		var sold: Dictionary = await limited.deliver(uid,int(offer.id),int(staged.ids[0]) if not staged.ids.is_empty() else box_id,serial,int(unix_seconds.call()))
		if sold.has("error"):return await abort(sold)
	if credits>0 and str(sender.acc_infinite_credits)!="1":
		if (await database.query("UPDATE users SET credits=credits-%d WHERE id=%d" % [credits,uid])).has("error"):return await abort(failure("database_unavailable"))
	if points>0 and str(sender.acc_infinite_pixels if points_type==0 else sender.acc_infinite_points)!="1":
		if (await database.query("UPDATE users_currency SET amount=amount-%d WHERE user_id=%d AND type=%d" % [points,uid,points_type])).has("error"):return await abort(failure("database_unavailable"))
	var progressed: Array = []
	if awards!=null and uid!=target:
		for pair in [[uid,"GiftGiver"],[target,"GiftReceiver"]]:
			var progress: Dictionary = await awards.progress(int(pair[0]),str(pair[1]))
			if progress.has("error"):return await abort(progress)
			progressed.append({"uid":int(pair[0]),"progress":progress})
	var result := {"success":true,"itemId":box_id,"boxId":box_id,"recipientId":target}
	var saved: Dictionary = await receipts.save(uid,key,"gift-send",original,result)
	if saved.has("error"):return await abort(saved)
	var public_box: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d" % [Inventory.COLUMNS,box_id])
	if public_box.has("error") or public_box.rows.is_empty():return await abort(failure("database_unavailable"))
	if not authenticated(uid,peer):return await abort(failure("room_connection_closed"))
	if (await database.commit()).has("error"):return failure("database_commit_uncertain")
	private_event(target,"inventory.returned",{"userId":target,"items":[Inventory.view(rooms.decorate(public_box.rows[0],true),true)]})
	private_event(target,"gifts.received",{"itemId":box_id,"anonymous":not bool(params.showSender),"sender":str(sender.username) if bool(params.showSender) else ""})
	if staged.has("badge"):private_event(target,"profile.badges.changed",{"userId":target,"badge":str(staged.badge)})
	for warning in staged.get("warnings",[]):private_event(int(warning.uid),"gifts.warning",{"error":"gift_badge_display_fallback","badge":str(warning.badge)})
	for progress in progressed:
		if publish_awards.is_valid():await publish_awards.call(int(progress.uid),[progress.progress])
		else:private_event(int(progress.uid),"achievements.changed",{"awards":[progress.progress]})
	var wallet: Dictionary = await economy.wallet(uid)
	if not wallet.has("error"):private_event(uid,"economy.wallet",wallet)
	else:result.walletRefreshRequired = true
	return result
func private_event(uid: int,topic: String,payload: Dictionary):
	var peer := int(social.peer(uid))
	if peer>0:economy.event.emit([peer],topic,payload)
func receipt_by_key(uid: int,key: String) -> Dictionary:
	var found: Dictionary = await database.query("SELECT result FROM world_native_purchases WHERE user_id=%d AND request_key=%s" % [uid,Mysql.sql_text(key)])
	if found.has("error"):return failure("database_unavailable")
	if found.rows.is_empty():return failure("gift_receipt_not_found")
	var result: Variant = JSON.parse_string(str(found.rows[0].result))
	if not result is Dictionary or str(result.get("kind","")) not in ["gift-send","gift-open"]:return failure("operation_request_conflict")
	result.replayed = true;return result
func status(uid: int,params: Dictionary) -> Dictionary:
	var key := str(params.get("request",""))
	if not Receipts.valid(key):return failure("invalid_operation_request")
	if params.has("itemId") and not preload("res://native_rooms.gd").valid_id(params.itemId):return failure("invalid_gift_open_request")
	var result := await receipt_by_key(uid,key)
	if result.has("error") and not result.get("cancelled",false):return result
	if params.has("itemId") and int(params.itemId)!=int(result.get("itemId",0)):return failure("operation_request_conflict")
	if result.get("pending",false) and not jobs.has(int(result.itemId)):
		if not await storage():return {"error":"database_unavailable","reason":"gift_transaction_storage_required","success":false}
		var cancelled := await cancel_orphan(uid,key,int(result.itemId))
		if cancelled.has("error") and not cancelled.get("cancelled",false):return cancelled
		return cancelled
	if result.get("pending",false) and jobs.has(int(result.itemId)) and not current(jobs[int(result.itemId)]):
		if not await storage():return {"error":"database_unavailable","reason":"gift_transaction_storage_required","success":false}
		var job: Dictionary = jobs[int(result.itemId)]
		var cancelled := await cancel_orphan(uid,key,int(result.itemId))
		if cancelled.get("cancelled",false):jobs.erase(int(result.itemId));publish_state(job,false)
		return cancelled
	return result
func frame(uid: int,peer: int) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	var room: Dictionary = rooms.runtime.rooms.get(int(member.get("room",0)),{})
	var actor: Dictionary = room.get("actors",{}).get(uid,{})
	if room.is_empty() or actor.is_empty() or int(member.get("peer",0))!=peer:return failure("room_not_joined")
	return {"room":room,"actor":actor,"member":member.duplicate(true),"uid":uid,"peer":peer}
func current(job: Dictionary) -> bool:
	return authenticated(int(job.uid),int(job.peer)) and is_same(rooms.runtime.rooms.get(int(job.room.id)),job.room) and is_same(job.room.actors.get(int(job.uid)),job.actor) and rooms.runtime.membership.get(int(job.uid),{})==job.member
func open(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var key := str(params.get("request",""))
	if not Receipts.valid(key) or not preload("res://native_rooms.gd").valid_id(params.get("itemId")):return failure("invalid_gift_open_request")
	var id := int(params.itemId);var original := {"itemId":id}
	var previous: Dictionary = await receipts.lookup(uid,key,"gift-open",original)
	if previous.has("error"):return previous
	if previous.has("receipt"):return await status(uid,params)
	if not await storage():return {"error":"database_unavailable","reason":"gift_transaction_storage_required","success":false}
	var job := frame(uid,peer)
	if job.has("error"):return job
	if job.room.get("mutating",false):return failure("room_mutation_busy")
	var cached: Dictionary = rooms.cached_item(job.room,id)
	if cached.is_empty() or str(cached.get("interaction_type",""))!="gift":return failure("gift_not_in_room")
	job.id = id;job.key = key;job.due = int(clock_ms.call())+1000;job.room.mutating = true
	var result := await start_open(job)
	job.room.mutating = false;return result
func start_open(job: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"):return failure("database_unavailable")
	var cached: Dictionary = rooms.cached_item(job.room,int(job.id))
	var locked := await users([int(job.uid),int(cached.get("user_id",cached.get("owner_id",0)))],int(job.uid))
	if locked.has("error"):return await abort(locked)
	var user: Dictionary = locked.users[int(job.uid)]
	var metadata: Dictionary = await database.query("SELECT owner_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(job.room.id))
	if metadata.has("error"):return await abort(failure("database_unavailable"))
	if not metadata.rows.is_empty() and int(metadata.rows[0].users)>0:return await abort(failure("room_owned_by_legacy_service"))
	if metadata.rows.is_empty() or int(metadata.rows[0].owner_id)!=int(job.uid) and str(user.acc_anyroomowner)!="1":return await abort(failure("room_owner_required"))
	var previous: Dictionary = await receipts.lookup(int(job.uid),str(job.key),"gift-open",{"itemId":int(job.id)})
	if previous.has("error"):return await abort(previous)
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var selected: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [Inventory.COLUMNS,int(job.id),int(job.room.id)])
	if selected.has("error"):return await abort(failure("database_unavailable"))
	if selected.rows.is_empty():return await abort(failure("gift_not_in_room"))
	var box: Dictionary = selected.rows[0]
	if str(box.interaction_type)!="gift" or int(box.item_id)!=int(cached.item_id) or int(box.user_id)!=int(cached.get("user_id",cached.get("owner_id",0))) or int(box.x)!=int(cached.x) or int(box.y)!=int(cached.y) or int(box.rot)!=int(cached.rot) or absf(float(box.z)-float(cached.z))>0.000001:return await abort(failure("room_furniture_changed"))
	var data := Data.parse(str(box.extra_data))
	if data.has("error"):return await abort(failure("invalid_gift_data"))
	var existing: Dictionary = await database.query("SELECT * FROM world_native_gift_claims WHERE box_id=%d FOR UPDATE" % int(job.id))
	if existing.has("error"):return await abort(failure("database_unavailable"))
	if not existing.rows.is_empty() and str(existing.rows[0].status)=="pending":
		if str(existing.rows[0].server_scope)!=str(rooms.scope):return await abort(failure("gift_claim_other_authority"))
		if jobs.has(int(job.id)):return await abort(failure("gift_already_opening"))
		var cancelled := await cancel_claim(existing.rows[0])
		if cancelled.has("error") and not cancelled.get("cancelled",false):return await abort(cancelled)
	var maps := await config()
	if maps.has("error"):return await abort(maps)
	# Previously issued original boxes remain openable if catalog wrapper rows changed.
	job.special = str(box.item_name).begins_with("present_wrap") or maps._maps.has(int(box.sprite_id)) and bool(maps._maps[int(box.sprite_id)].special)
	job.hash = str(box.extra_data).sha256_text();job.box = box;job.data = data
	var pending := {"success":true,"pending":true,"opened":false,"itemId":int(job.id)}
	var saved: Dictionary = await receipts.save(int(job.uid),str(job.key),"gift-open",{"itemId":int(job.id)},pending)
	if saved.has("error"):return await abort(saved)
	var claim: Dictionary = await database.query("INSERT INTO world_native_gift_claims(box_id,user_id,room_id,request_key,server_scope,run_id,due_ms,status,content_hash,result) VALUES(%d,%d,%d,%s,%s,%s,%d,'pending',%s,%s) ON DUPLICATE KEY UPDATE user_id=VALUES(user_id),room_id=VALUES(room_id),request_key=VALUES(request_key),server_scope=VALUES(server_scope),run_id=VALUES(run_id),due_ms=VALUES(due_ms),status=VALUES(status),content_hash=VALUES(content_hash),result=VALUES(result)" % [int(job.id),int(job.uid),int(job.room.id),Mysql.sql_text(str(job.key)),Mysql.sql_text(str(rooms.scope)),Mysql.sql_text(run_id),int(job.due),Mysql.sql_text(str(job.hash)),Mysql.sql_text(JSON.stringify(pending))])
	if claim.has("error"):return await abort(failure("database_unavailable"))
	if not current(job):return await abort(failure("room_connection_closed"))
	if not job.special:
		var delivered := await stage_delivery(job)
		if delivered.has("error"):return await abort(delivered)
		if not current(job):return await abort(failure("room_connection_closed"))
		if (await database.commit()).has("error"):rooms.invalidate(int(job.room.id));return failure("database_commit_uncertain")
		await publish_open(job,delivered,false);return delivered
	if (await database.commit()).has("error"):rooms.invalidate(int(job.room.id));return failure("database_commit_uncertain")
	if not current(job):
		# The durable claim is still cancellable; never animate a replacement actor.
		return await cancel_orphan(int(job.uid),str(job.key),int(job.id))
	# The visible explosion starts after confirmed persistence, not when SQL
	# began. Old-run due_ms is never resumed: recovery cancels that claim.
	job.due = int(clock_ms.call())+1000
	jobs[int(job.id)] = job
	publish_state(job,true)
	return pending
func update_receipt(uid: int,key: String,id: int,result: Dictionary) -> Dictionary:
	result.kind = "gift-open";result.request = key
	var updated: Dictionary = await database.query("UPDATE world_native_purchases SET result=%s WHERE user_id=%d AND request_key=%s AND signature=%s" % [Mysql.sql_text(JSON.stringify(result)),uid,Mysql.sql_text(key),Mysql.sql_text(Receipts.signature("gift-open",{"itemId":id}))])
	return failure("database_unavailable") if updated.has("error") or int(updated.affected)!=1 else {}
func cancel_claim(claim: Dictionary) -> Dictionary:
	var result := {"success":false,"pending":false,"opened":false,"cancelled":true,"error":"gift_open_cancelled","itemId":int(claim.box_id)}
	var receipt := await update_receipt(int(claim.user_id),str(claim.request_key),int(claim.box_id),result)
	if receipt.has("error"):return receipt
	var updated: Dictionary = await database.query("UPDATE world_native_gift_claims SET status='cancelled',result=%s WHERE box_id=%d AND status='pending'" % [Mysql.sql_text(JSON.stringify(result)),int(claim.box_id)])
	return failure("database_unavailable") if updated.has("error") else result
func cancel_orphan(uid: int,key: String,id: int) -> Dictionary:
	if (await database.begin()).has("error"):return failure("database_unavailable")
	var locked := await users([uid],uid,true)
	if locked.has("error"):return await abort(locked)
	var selected: Dictionary = await database.query("SELECT * FROM world_native_gift_claims WHERE box_id=%d FOR UPDATE" % id)
	if selected.has("error"):return await abort(failure("database_unavailable"))
	if selected.rows.is_empty() or int(selected.rows[0].user_id)!=uid or str(selected.rows[0].request_key)!=key:return await abort(failure("gift_receipt_not_found"))
	if str(selected.rows[0].server_scope)!=str(rooms.scope):return await abort(failure("gift_claim_other_authority"))
	if str(selected.rows[0].status)!="pending":await database.rollback();return await receipt_by_key(uid,key)
	var result := await cancel_claim(selected.rows[0])
	if result.has("error") and not result.get("cancelled",false):return await abort(result)
	if (await database.commit()).has("error"):return failure("database_commit_uncertain")
	return result
func stage_delivery(job: Dictionary) -> Dictionary:
	var products: Array = [];var ids: Array = job.data.items.duplicate();ids.sort()
	for id in ids:
		var selected: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % [Inventory.COLUMNS,int(id)])
		if selected.has("error"):return failure("database_unavailable")
		# Original opening ignores deleted IDs. Already owned/placed contents may
		# never be stolen or granted a second time by a corrupt wrapper.
		if selected.rows.is_empty():continue
		var item: Dictionary = selected.rows[0]
		if int(item.user_id)!=0 or int(item.room_id)!=0:return failure("gift_contents_changed")
		var changed: Dictionary = await database.query("UPDATE items SET user_id=%d WHERE id=%d AND user_id=0 AND room_id=0" % [int(job.uid),int(id)])
		if changed.has("error") or int(changed.affected)!=1:return failure("database_unavailable")
		item.user_id = int(job.uid);products.append(Inventory.view(rooms.decorate(item,true),true))
	var removed: Dictionary = await database.query("DELETE FROM items WHERE id=%d AND room_id=%d AND extra_data=%s" % [int(job.id),int(job.room.id),Mysql.sql_text(str(job.box.extra_data))])
	if removed.has("error") or int(removed.affected)!=1:return failure("gift_contents_changed")
	var result := {"success":true,"pending":false,"opened":true,"itemId":int(job.id),"products":products}
	var receipt := await update_receipt(int(job.uid),str(job.key),int(job.id),result)
	if receipt.has("error"):return receipt
	var claim: Dictionary = await database.query("UPDATE world_native_gift_claims SET status='opened',result=%s WHERE box_id=%d AND user_id=%d AND request_key=%s AND run_id=%s AND status='pending'" % [Mysql.sql_text(JSON.stringify(result)),int(job.id),int(job.uid),Mysql.sql_text(str(job.key)),Mysql.sql_text(run_id)])
	if claim.has("error") or int(claim.affected)!=1:return failure("gift_claim_changed")
	return result
func needs_work(now: int) -> bool:
	if not enabled or busy:return false
	if not recovery_checked:return true
	for job in jobs.values():
		if int(job.due)<=now or not current(job):return true
	for ghost in ghosts.values():
		if int(ghost.due)<=now:return true
	return false
func step(now: int) -> Dictionary:
	if not enabled or busy:return {}
	busy = true;var result := {}
	if not await storage():busy = false;return failure("gift_transaction_storage_required")
	if not recovery_checked:
		result = await recover_previous_run()
		if result.has("error"):busy = false;return result
	for id in jobs.keys():
		var job: Dictionary = jobs[id]
		if not current(job):
			result = await cancel_orphan(int(job.uid),str(job.key),int(id))
			if result.get("cancelled",false):
				jobs.erase(id)
				publish_state(job,false)
			continue
		if int(job.due)>now or job.room.get("mutating",false):continue
		job.room.mutating = true;result = await finish_job(job);job.room.mutating = false
		if result.get("cancelled",false):jobs.erase(id);publish_state(job,false)
		if result.has("error") and not result.get("cancelled",false):break
	for id in ghosts.keys():
		var ghost: Dictionary = ghosts[id]
		if int(ghost.due)<=now:
			if is_same(rooms.runtime.rooms.get(int(ghost.room.id)),ghost.room):remove_projection(ghost)
			ghosts.erase(id)
	busy = false;return result
func recover_previous_run() -> Dictionary:
	var selected: Dictionary = await database.query("SELECT box_id,user_id,request_key FROM world_native_gift_claims WHERE server_scope=%s AND status='pending' AND run_id<>%s ORDER BY box_id LIMIT 64" % [Mysql.sql_text(str(rooms.scope)),Mysql.sql_text(run_id)])
	if selected.has("error"):return failure("database_unavailable")
	for claim in selected.rows:
		var result := await cancel_orphan(int(claim.user_id),str(claim.request_key),int(claim.box_id))
		if result.has("error") and not result.get("cancelled",false):return result
	recovery_checked = selected.rows.size()<64;return {}
func finish_job(job: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"):return failure("database_unavailable")
	var locked := await users([int(job.uid),int(job.box.user_id)],int(job.uid))
	if locked.has("error"):
		await database.rollback()
		if str(locked.error) in ["account_unavailable","account_owned_by_legacy_service"]:return await cancel_orphan(int(job.uid),str(job.key),int(job.id))
		return locked
	var metadata: Dictionary = await database.query("SELECT owner_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(job.room.id))
	if metadata.has("error"):return await abort(failure("database_unavailable"))
	if metadata.rows.is_empty() or int(metadata.rows[0].users)>0 or int(metadata.rows[0].owner_id)!=int(job.uid) and str(locked.users[int(job.uid)].acc_anyroomowner)!="1":
		await database.rollback();return await cancel_orphan(int(job.uid),str(job.key),int(job.id))
	# All paths lock user(s), room, wrapper, claim, then ascending contents.
	var box: Dictionary = await database.query("SELECT user_id,room_id,item_id,x,y,z,rot,extra_data FROM items WHERE id=%d FOR UPDATE" % int(job.id))
	if box.has("error"):return await abort(failure("database_unavailable"))
	var selected: Dictionary = await database.query("SELECT * FROM world_native_gift_claims WHERE box_id=%d FOR UPDATE" % int(job.id))
	if selected.has("error"):return await abort(failure("database_unavailable"))
	if selected.rows.is_empty():return await abort(failure("gift_claim_changed"))
	var claim: Dictionary = selected.rows[0]
	if str(claim.status)!="pending" or str(claim.run_id)!=run_id or int(claim.user_id)!=int(job.uid) or str(claim.request_key)!=str(job.key) or str(claim.content_hash)!=str(job.hash):
		jobs.erase(int(job.id));return await abort(failure("gift_claim_changed"))
	if box.rows.is_empty() or int(box.rows[0].room_id)!=int(job.room.id) or int(box.rows[0].user_id)!=int(job.box.user_id) or int(box.rows[0].item_id)!=int(job.box.item_id) or int(box.rows[0].x)!=int(job.box.x) or int(box.rows[0].y)!=int(job.box.y) or int(box.rows[0].rot)!=int(job.box.rot) or absf(float(box.rows[0].z)-float(job.box.z))>0.000001 or str(box.rows[0].extra_data).sha256_text()!=str(job.hash) or not current(job):
		var cancelled := await cancel_claim(claim)
		if cancelled.has("error") and not cancelled.get("cancelled",false):return await abort(cancelled)
		if (await database.commit()).has("error"):return failure("database_commit_uncertain")
		jobs.erase(int(job.id));return cancelled
	var result := await stage_delivery(job)
	if result.has("error"):
		if str(result.error)=="gift_contents_changed":
			await database.rollback();return await cancel_orphan(int(job.uid),str(job.key),int(job.id))
		return await abort(result)
	if not current(job):return await abort(failure("room_connection_closed"))
	if (await database.commit()).has("error"):
		jobs.erase(int(job.id));rooms.invalidate(int(job.room.id));return failure("database_commit_uncertain")
	jobs.erase(int(job.id));await publish_open(job,result,true);return result
func publish_state(job: Dictionary,exploding: bool):
	if not is_same(rooms.runtime.rooms.get(int(job.room.id)),job.room):return
	var view := Data.view(job.box,exploding);var cached: Dictionary = rooms.cached_item(job.room,int(job.id))
	if cached.is_empty():return
	cached.extra_data = str(view.extra_data);cached.object_data = view.object_data.duplicate(true)
	rooms.runtime.emit_room(int(job.room.id),"rooms.furniture",{"itemId":int(job.id),"state":str(view.extra_data),"object_data":view.object_data})
func publish_open(job: Dictionary,result: Dictionary,special: bool):
	# SQL remains authoritative even if the socket/room changed during COMMIT.
	if current(job):
		private_event(int(job.uid),"inventory.returned",{"userId":int(job.uid),"items":result.products})
		private_event(int(job.uid),"gifts.opened",result)
	if not is_same(rooms.runtime.rooms.get(int(job.room.id)),job.room):return
	if special:ghosts[int(job.id)] = {"id":int(job.id),"room":job.room,"due":int(clock_ms.call())+5000}
	else:remove_projection(job)
func remove_projection(job: Dictionary):
	var room: Dictionary = job.room
	var item: Dictionary = rooms.cached_item(room,int(job.id));var affected: Array = []
	if not item.is_empty():affected = Furniture.cells(item,Vector2i(int(item.x),int(item.y)),int(item.rot))
	var remaining: Array = []
	for value in room.payload.get("furniture",[]):
		if int(value.id)!=int(job.id):remaining.append(value)
	var geometry = room.geometry.clone_layout();var rebuilt := Furniture.rebuild(geometry,remaining)
	if rebuilt.has("error"):rooms.invalidate(int(room.id));return
	room.payload.furniture = remaining;room.geometry = geometry;room.surfaces = rebuilt.surfaces
	rooms.runtime.index_pressure(room);rooms.runtime.refresh_occupancy(room)
	rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":int(job.id),"ownerId":int(item.get("owner_id",0)),"removed":true})
	rooms.runtime.refresh_pressure(room,int(clock_ms.call())/1000.0,true)
	rooms.inventory.refresh_actors(room,affected)
