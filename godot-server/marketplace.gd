extends RefCounted
## Original offer states, item escrow (-1), 48h listing and deferred seller
## payout. No item copy: ownership, balances, state and operation receipt commit
## together; buyer/seller users are locked in canonical order.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
const Text = preload("res://room_text.gd")
const Receipts = preload("res://native_receipts.gd")
const FIELDS := "m.id,m.item_id,m.user_id,m.price,m.timestamp,m.sold_timestamp,m.state,n.currency_id AS currency,n.base_id,n.limited_data,b.sprite_id,b.item_name,b.public_name,b.type"
var progression;var moderation;var database;var social;var rewards;var receipts;var legacy
var enabled := false
var scope := "main"
func _init(authority,grants,active := false):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rewards = grants;receipts = Receipts.new(database);enabled = active;scope = str(moderation.rooms.scope);legacy = preload("res://market_legacy.gd").new(database,scope)
static func buyer_price(price: int) -> int:return price+int(ceil(float(price)/100.0))
func configuration() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('hotel.marketplace.enabled','hotel.marketplace.currency','bubblealerts.notif_marketplace.enabled')")
	if found.has("error"):return {"error":"database_unavailable"}
	var config := {}
	for row in found.rows:config[str(row.key)] = str(row.value)
	var currency := int(config.get("hotel.marketplace.currency","0"))
	if currency < 0 or currency > 2147483647:return {"error":"invalid_marketplace_currency"}
	return {"backend":"godot","enabled":str(config.get("hotel.marketplace.enabled","0")) == "1","notifySales":str(config.get("bubblealerts.notif_marketplace.enabled","0")) == "1","currency":currency,"commissionPercent":1,"minimumPrice":0,"maximumPrice":1000000,"listingSeconds":172800,"historyDays":30}
static func view(row: Dictionary,now: int,private := false) -> Dictionary:
	var serial := {"total":0,"number":0};var tokens := str(row.limited_data).split(":")
	if tokens.size() == 2 and tokens[0].is_valid_int() and tokens[1].is_valid_int():serial = {"total":maxi(0,int(tokens[0])),"number":maxi(0,int(tokens[1]))}
	var result := {"id":int(row.id),"itemId":int(row.item_id),"baseId":int(row.base_id),"spriteId":int(row.sprite_id),"name":str(row.public_name),"library":str(row.item_name),"type":str(row.type),"price":int(row.price),"buyerPrice":buyer_price(int(row.price)),"currency":int(row.currency),"state":int(row.state),"limited":serial,"seconds":maxi(0,int(row.timestamp)+172800-now)}
	if private:result.listedAt = int(row.timestamp);result.soldAt = int(row.sold_timestamp)
	return result
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_marketplace_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_marketplace_session_required"}
	var user: Dictionary = await moderation.account(uid)
	if user.has("error"):return user
	var config := await configuration()
	if config.has("error"):return config
	legacy.scope = scope
	if method == "marketplace.config":return config
	if method == "marketplace.inventory":
		if not Rules.integer(params.get("after",0)) or int(params.get("after",0)) < 0:return {"error":"invalid_marketplace_cursor"}
		var inventory: Dictionary = await database.query("SELECT i.id,i.item_id,i.limited_data,b.item_name,b.public_name,b.type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.user_id=%d AND i.room_id=0 AND i.id>%d AND COALESCE(i.guild_id,0)=0 AND b.allow_marketplace_sell='1' AND b.type IN ('s','i') AND NOT EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) ORDER BY i.id LIMIT 101" % [uid,int(params.get("after",0))])
		if inventory.has("error"):return {"error":"database_unavailable"}
		var more: bool = inventory.rows.size() > 100
		if more:inventory.rows.resize(100)
		return {"backend":"godot","enabled":bool(config.enabled),"currency":int(config.currency),"items":inventory.rows,"more":more,"next":int(inventory.rows[-1].id) if not inventory.rows.is_empty() else int(params.get("after",0))}
	if method in ["marketplace.offers","marketplace.info","marketplace.own"]:
		var adopted: Dictionary = await legacy.adopt(int(config.currency),uid if method=="marketplace.own" else 0)
		if adopted.has("error"):return adopted
		if method=="marketplace.offers":return await offers(params,config)
		if method=="marketplace.info":return await info(params,config)
		var owned: Dictionary = await own(uid,peer,config)
		if not owned.has("error"):owned.legacyAdoption = adopted
		return owned
	if method not in ["marketplace.sell","marketplace.buy","marketplace.cancel","marketplace.collect"]:return {"error":"unknown_marketplace_method"}
	if not Receipts.valid(params.get("request")):return {"error":"invalid_marketplace_request"}
	var identity := {};var seller := uid
	if method == "marketplace.sell":
		if not Rules.integer(params.get("itemId")) or int(params.itemId) <= 0 or not Rules.integer(params.get("price")) or int(params.price) < 0 or buyer_price(int(params.price)) > 2147483647:return {"error":"invalid_marketplace_price_or_item"}
		identity = {"itemId":int(params.itemId),"price":int(params.price)}
	elif method in ["marketplace.buy","marketplace.cancel"]:
		if not Rules.integer(params.get("offerId")) or int(params.offerId) <= 0:return {"error":"invalid_marketplace_offer"}
		identity = {"offerId":int(params.offerId)}
	# A confirmed immutable replay needs no surviving offer or seller account.
	var previous: Dictionary = await receipts.lookup(uid,str(params.request),method,identity)
	if previous.has("error"):return previous
	if previous.has("receipt"):return previous.receipt
	if method in ["marketplace.sell","marketplace.buy"] and not config.enabled:return {"error":"marketplace_disabled"}
	if method in ["marketplace.buy","marketplace.cancel","marketplace.collect"]:
		var adopted: Dictionary = await legacy.adopt(int(config.currency),uid if method!="marketplace.buy" else 0,int(identity.get("offerId",0)))
		if adopted.has("error"):return adopted
	if method == "marketplace.buy":
		var preview: Dictionary = await database.query("SELECT m.user_id FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id WHERE m.id=%d AND n.server_scope=%s" % [int(identity.offerId),Mysql.sql_text(scope)])
		if preview.has("error"):return {"error":"database_unavailable"}
		if preview.rows.is_empty() or int(preview.rows[0].user_id) <= 0:return {"error":"marketplace_offer_unavailable"}
		seller = int(preview.rows[0].user_id)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid]
	if seller != uid:ids.append(seller)
	ids.sort()
	for id in ids:
		if int(id) == uid:
			user = await moderation.account(uid,true)
			if user.has("error"):return await moderation.abort(str(user.error))
		else:
			var holder: Dictionary = await database.query("SELECT id,online FROM users WHERE id=%d FOR UPDATE" % int(id))
			if holder.has("error"):return await moderation.abort()
			if holder.rows.is_empty():return await moderation.abort("marketplace_seller_unavailable")
			if str(holder.rows[0].online) != "0":return await moderation.abort("account_owned_by_legacy_service")
	previous = await receipts.lookup(uid,str(params.request),method,identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	var result: Dictionary
	match method:
		"marketplace.sell":result = await sell(uid,identity,config)
		"marketplace.buy":result = await buy(uid,seller,identity,config)
		"marketplace.cancel":result = await cancel(uid,identity)
		_:result = await collect(uid,config)
	if result.has("error"):return await moderation.abort(str(result.error))
	var notice: Dictionary = result.get("_sale",{});result.erase("_sale")
	if not notice.is_empty() and config.notifySales:
		var text: Dictionary = await database.query("SELECT value FROM emulator_texts WHERE `key`='generic.furniture.sold' LIMIT 1")
		if text.has("error"):return await moderation.abort()
		var template := str(text.rows[0].value) if not text.rows.is_empty() else "%username% compró tu objeto %itemname% por %price%."
		notice.message = template.replace("%itemname%",str(notice.name)).replace("%price%",str(int(result.price))).replace("%username%",str(user.username))
	result.backend = "godot";result.success = true
	if (await receipts.save(uid,str(params.request),method,identity,result)).has("error"):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_marketplace_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if social.peer(uid) == peer:social.event.emit([peer],"marketplace.changed",result)
	if method == "marketplace.buy" and seller != uid and social.peer(seller) > 0:
		notice.offerId = int(identity.offerId);social.event.emit([social.peer(seller)],"marketplace.sold",notice)
	return result
func sell(uid: int,identity: Dictionary,config: Dictionary) -> Dictionary:
	var found: Dictionary = await database.query("SELECT i.id,i.user_id,i.room_id,i.item_id,i.limited_data,i.guild_id,b.type,b.allow_marketplace_sell AS allow_marketplace,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS reserved FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(identity.itemId))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or int(found.rows[0].user_id) != uid or int(found.rows[0].room_id) != 0:return {"error":"marketplace_item_not_owned"}
	var item: Dictionary = found.rows[0]
	if str(item.allow_marketplace) != "1" or str(item.type) not in ["s","i"]:return {"error":"marketplace_item_forbidden"}
	if item.guild_id != null and int(item.guild_id) != 0:return {"error":"marketplace_group_item_pending"}
	if int(item.reserved) != 0:return {"error":"marketplace_item_reserved"}
	var inserted: Dictionary = await database.query("INSERT INTO marketplace_items(item_id,user_id,price,timestamp,state) VALUES(%d,%d,%d,%d,1)" % [int(item.id),uid,int(identity.price),moderation.now()])
	if inserted.has("error"):return {"error":"database_unavailable"}
	if not await rewards.write("INSERT INTO world_native_marketplace(offer_id,server_scope,seller_id,currency_id,created_at,base_id,limited_data) VALUES(%d,%s,%d,%d,%d,%d,%s)" % [int(inserted.insert_id),Mysql.sql_text(scope),uid,int(config.currency),moderation.now(),int(item.item_id),Mysql.sql_text(str(item.limited_data))]):return {"error":"database_unavailable"}
	var moved: Dictionary = await database.query("UPDATE items SET user_id=-1 WHERE id=%d AND user_id=%d AND room_id=0" % [int(item.id),uid])
	if moved.has("error") or int(moved.get("affected",0)) != 1:return {"error":"database_unavailable"}
	return {"offerId":int(inserted.insert_id),"itemId":int(item.id),"price":int(identity.price),"buyerPrice":buyer_price(int(identity.price)),"currency":int(config.currency),"listed":true}
func buy(uid: int,seller: int,identity: Dictionary,config: Dictionary) -> Dictionary:
	var found: Dictionary = await database.query("SELECT m.id,m.item_id,m.user_id,m.price,m.timestamp,m.state,n.currency_id AS currency,n.base_id,b.public_name,b.item_name FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items_base b ON b.id=n.base_id WHERE m.id=%d AND n.seller_id=m.user_id AND n.server_scope=%s FOR UPDATE OF m,n" % [int(identity.offerId),Mysql.sql_text(scope)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"marketplace_offer_unavailable"}
	var offer: Dictionary = found.rows[0]
	if int(offer.user_id) != seller or int(offer.state) != 1:return {"error":"marketplace_offer_unavailable"}
	if int(offer.timestamp)+172800 <= moderation.now():return {"error":"marketplace_offer_expired"}
	var price := buyer_price(int(offer.price))
	if int(offer.price) < 0 or price > 2147483647:return {"error":"invalid_marketplace_price"}
	var item: Dictionary = await database.query("SELECT id,user_id,room_id,item_id,extra_data,limited_data FROM items WHERE id=%d FOR UPDATE" % int(offer.item_id))
	if item.has("error"):return {"error":"database_unavailable"}
	if item.rows.is_empty() or int(item.rows[0].user_id) != -1 or int(item.rows[0].room_id) != 0 or int(item.rows[0].item_id) != int(offer.base_id):return {"error":"marketplace_escrow_inconsistent"}
	var currency := int(offer.currency)
	var balance: Dictionary = await database.query("SELECT credits AS amount FROM users WHERE id=%d FOR UPDATE" % uid if currency == 0 else "SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,currency])
	if balance.has("error"):return {"error":"database_unavailable"}
	if (0 if balance.rows.is_empty() else int(balance.rows[0].amount)) < price:return {"error":"marketplace_insufficient_balance"}
	var charged: Dictionary = await rewards.credits(uid,-price) if currency == 0 else await rewards.points(uid,currency,-price)
	if charged.has("error"):return charged
	if not await rewards.write("UPDATE items SET user_id=%d WHERE id=%d AND user_id=-1" % [uid,int(offer.item_id)]) or not await rewards.write("UPDATE marketplace_items SET state=2,sold_timestamp=%d WHERE id=%d AND state=1" % [moderation.now(),int(offer.id)]):return {"error":"database_unavailable"}
	return {"offerId":int(offer.id),"itemId":int(offer.item_id),"baseId":int(item.rows[0].item_id),"price":int(offer.price),"charged":price,"currency":currency,"bought":true,"_sale":{"name":str(offer.public_name),"library":str(offer.item_name)}}
func cancel(uid: int,identity: Dictionary) -> Dictionary:
	var found: Dictionary = await database.query("SELECT m.item_id,m.user_id,m.state FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id WHERE m.id=%d AND n.server_scope=%s FOR UPDATE OF m,n" % [int(identity.offerId),Mysql.sql_text(scope)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty() or int(found.rows[0].user_id) != uid or int(found.rows[0].state) not in [1,3]:return {"error":"marketplace_offer_not_returnable"}
	var item_id := int(found.rows[0].item_id)
	var item: Dictionary = await database.query("SELECT user_id,room_id FROM items WHERE id=%d FOR UPDATE" % item_id)
	if item.has("error"):return {"error":"database_unavailable"}
	if item.rows.is_empty() or int(item.rows[0].user_id) != -1 or int(item.rows[0].room_id) != 0:return {"error":"marketplace_escrow_inconsistent"}
	if not await rewards.write("UPDATE items SET user_id=%d WHERE id=%d AND user_id=-1" % [uid,item_id]) or not await rewards.write("DELETE FROM marketplace_items WHERE id=%d AND user_id=%d AND state<>2" % [int(identity.offerId),uid]):return {"error":"database_unavailable"}
	if not await rewards.write("DELETE FROM world_native_marketplace WHERE offer_id=%d AND server_scope=%s" % [int(identity.offerId),Mysql.sql_text(scope)]):return {"error":"database_unavailable"}
	return {"offerId":int(identity.offerId),"itemId":item_id,"returned":true}
func collect(uid: int,config: Dictionary) -> Dictionary:
	var found: Dictionary = await database.query("SELECT m.id,m.price,n.currency_id AS currency FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id WHERE m.user_id=%d AND n.seller_id=m.user_id AND m.state=2 AND n.server_scope=%s ORDER BY m.id FOR UPDATE OF m,n" % [uid,Mysql.sql_text(scope)])
	if found.has("error"):return {"error":"database_unavailable"}
	var totals := {};var ids: Array = []
	for row in found.rows:
		if int(row.price) < 0:return {"error":"invalid_marketplace_price"}
		totals[int(row.currency)] = int(totals.get(int(row.currency),0))+int(row.price);ids.append(int(row.id))
	for amount in totals.values():
		if int(amount) > 2147483647:return {"error":"reward_balance_overflow"}
	if not ids.is_empty():
		for currency in totals:
			var paid: Dictionary = await rewards.credits(uid,int(totals[currency])) if int(currency) == 0 else await rewards.points(uid,int(currency),int(totals[currency]))
			if paid.has("error"):return paid
		var keys: Array[String] = []
		for id in ids:keys.append(str(int(id)))
		if not await rewards.write("UPDATE marketplace_items SET user_id=-1 WHERE user_id=%d AND state=2 AND id IN (%s)" % [uid,",".join(keys)]):return {"error":"database_unavailable"}
	var payments: Array = []
	for currency in totals:payments.append({"currency":int(currency),"amount":int(totals[currency])})
	return {"collected":int(payments[0].amount) if payments.size() == 1 else 0,"currency":int(payments[0].currency) if payments.size() == 1 else int(config.currency),"offers":ids,"payments":payments}
func own(uid: int,peer: int,config: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true)
	if user.has("error"):return await moderation.abort(str(user.error))
	if not await rewards.write("UPDATE marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id SET m.state=3 WHERE m.user_id=%d AND m.state=1 AND m.timestamp<=%d AND n.server_scope=%s" % [uid,moderation.now()-172800,Mysql.sql_text(scope)]):return await moderation.abort()
	var found: Dictionary = await database.query("SELECT %s FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items_base b ON b.id=n.base_id WHERE m.user_id=%d AND n.server_scope=%s ORDER BY m.id" % [FIELDS,uid,Mysql.sql_text(scope)])
	var unmanaged: Dictionary = await database.query("SELECT COUNT(*) AS n FROM marketplace_items m LEFT JOIN world_native_marketplace n ON n.offer_id=m.id WHERE m.user_id=%d AND (n.offer_id IS NULL OR n.server_scope<>%s)" % [uid,Mysql.sql_text(scope)])
	if found.has("error") or unmanaged.has("error"):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_marketplace_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var rows: Array = [];var totals := {}
	for row in found.rows:
		rows.append(view(row,moderation.now(),true))
		if int(row.state) == 2:totals[int(row.currency)] = int(totals.get(int(row.currency),0))+int(row.price)
	var payments: Array = []
	for currency in totals:payments.append({"currency":int(currency),"amount":int(totals[currency])})
	return {"backend":"godot","enabled":bool(config.enabled),"currency":int(config.currency),"offers":rows,"pending":int(payments[0].amount) if payments.size() == 1 else 0,"payments":payments,"unmanagedOffers":int(unmanaged.rows[0].n)}
func offers(params: Dictionary,config: Dictionary) -> Dictionary:
	for field in ["minimum","maximum","sort"]:
		if not Rules.integer(params.get(field,-1)):return {"error":"invalid_marketplace_filter"}
	if not params.get("search","") is String or Text.java_length(str(params.get("search",""))) > 100:return {"error":"invalid_marketplace_filter"}
	if not config.enabled:return {"backend":"godot","enabled":false,"offers":[]}
	var now: int = moderation.now();var minimum := maxi(0,int(params.get("minimum",0)));var maximum := int(params.get("maximum",0));var search := str(params.get("search",""));var filters := ""
	if minimum > 0:filters += " AND m.price+CEIL(m.price/100)>=%d" % minimum
	if maximum > minimum and maximum > 0:filters += " AND m.price+CEIL(m.price/100)<=%d" % maximum
	if not search.is_empty():filters += " AND (CONVERT(b.public_name USING utf8mb4) LIKE %s OR EXISTS(SELECT 1 FROM catalog_items ci WHERE ci.item_ids=CAST(b.id AS CHAR) AND CONVERT(ci.catalog_name USING utf8mb4) LIKE %s))" % [Mysql.sql_text("%"+search+"%"),Mysql.sql_text("%"+search+"%")]
	var found: Dictionary = await database.query("SELECT %s FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items i ON i.id=m.item_id AND i.item_id=n.base_id JOIN items_base b ON b.id=n.base_id WHERE m.state=1 AND m.timestamp>%d AND i.user_id=-1 AND i.room_id=0 AND n.server_scope=%s%s ORDER BY m.price,m.id LIMIT 5001" % [FIELDS,now-172800,Mysql.sql_text(scope),filters])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() > 5000:return {"error":"marketplace_search_streaming_required"}
	var grouped := {}
	for row in found.rows:
		var key := "%d:%s:%d" % [int(row.base_id),str(row.limited_data),int(row.currency)]
		if not grouped.has(key):grouped[key] = view(row,now);grouped[key].count = 0;grouped[key].sum = 0
		grouped[key].count += 1;grouped[key].sum += int(row.price)
	var sold: Dictionary = await database.query("SELECT n.base_id,n.currency_id,COUNT(*) AS n FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id WHERE m.state=2 AND DATE(FROM_UNIXTIME(m.sold_timestamp))=DATE(FROM_UNIXTIME(%d)) AND n.server_scope=%s GROUP BY n.base_id,n.currency_id" % [now,Mysql.sql_text(scope)])
	if sold.has("error"):return {"error":"database_unavailable"}
	var totals := {}
	for row in sold.rows:totals["%d:%d" % [int(row.base_id),int(row.currency_id)]] = int(row.n)
	var rows: Array = grouped.values()
	for row in rows:row.average = buyer_price(int(float(row.sum)/int(row.count)));row.soldToday = int(totals.get("%d:%d" % [int(row.baseId),int(row.currency)],0));row.erase("sum")
	var sort := int(params.get("sort",1));var key := "count" if sort in [5,6] else ("soldToday" if sort in [3,4] else "buyerPrice");var ascending := sort in [2,4,6]
	rows.sort_custom(func(a,b):return int(a.id) < int(b.id) if int(a[key]) == int(b[key]) else (int(a[key]) < int(b[key]) if ascending else int(a[key]) > int(b[key])))
	if rows.size() > 250:rows.resize(250)
	return {"backend":"godot","enabled":true,"currency":int(config.currency),"offers":rows}
func info(params: Dictionary,config: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("spriteId")) or int(params.spriteId) <= 0:return {"error":"invalid_marketplace_item"}
	if not Rules.integer(params.get("currency",config.currency)) or int(params.get("currency",config.currency)) < 0:return {"error":"invalid_marketplace_currency"}
	var sprite := int(params.spriteId);var now: int = moderation.now();var currency := int(params.get("currency",config.currency));var partition := " AND n.server_scope=%s AND n.currency_id=%d" % [Mysql.sql_text(scope),currency]
	var average: Dictionary = await database.query("SELECT COALESCE(AVG(m.price),0) AS price FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items_base b ON b.id=n.base_id WHERE m.state=2 AND b.sprite_id=%d AND DATE(FROM_UNIXTIME(m.timestamp))>=FROM_UNIXTIME(%d)-INTERVAL 7 DAY%s" % [sprite,now,partition])
	var count: Dictionary = await database.query("SELECT COUNT(*) AS n FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items_base b ON b.id=n.base_id WHERE m.state=1 AND m.timestamp>=%d AND b.sprite_id=%d%s" % [now-172800,sprite,partition])
	var daily: Dictionary = await database.query("SELECT AVG(m.price) AS price,COUNT(*) AS sold,DATEDIFF(FROM_UNIXTIME(%d),DATE(FROM_UNIXTIME(MIN(m.timestamp)))) AS days FROM marketplace_items m JOIN world_native_marketplace n ON n.offer_id=m.id JOIN items_base b ON b.id=n.base_id WHERE m.state=2 AND b.sprite_id=%d AND n.limited_data='0:0' AND DATE(FROM_UNIXTIME(m.timestamp))>=FROM_UNIXTIME(%d)-INTERVAL 30 DAY%s GROUP BY DATE(FROM_UNIXTIME(m.timestamp)) ORDER BY DATE(FROM_UNIXTIME(m.timestamp))" % [now,sprite,now,partition])
	if average.has("error") or count.has("error") or daily.has("error"):return {"error":"database_unavailable"}
	for row in daily.rows:row.price = buyer_price(int(float(row.price)));row.days = -int(row.days);row.sold = int(row.sold)
	return {"backend":"godot","spriteId":sprite,"currency":currency,"average":buyer_price(int(float(average.rows[0].price))),"onSale":int(count.rows[0].n),"historyDays":30,"daily":daily.rows}
