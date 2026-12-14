extends RefCounted
## Original catalog_items_limited is the serial authority, never limited_sells.
## The caller holds the buyer and catalog offer row locks for the entire sale.
const Mysql = preload("res://mysql.gd")
var database
var storage_ready := false

func _init(connection): database = connection

static func view(item: Dictionary) -> Dictionary:
	var data: Dictionary = JSON.parse_string(str(item.stock_data))
	var count := int(data.total)
	var total := count if count > 0 else int(item.limited_stack)
	return {"total":total,"remaining":int(data.remaining) if count > 0 else total}

func ensure_storage() -> bool:
	if storage_ready: return true
	var found: Dictionary = await database.query("SELECT ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='catalog_items_limited'")
	storage_ready = not found.has("error") and found.rows.size() == 1 and str(found.rows[0].ENGINE).to_lower() == "innodb"
	return storage_ready

func reserve(uid: int, item: Dictionary, now: int,enforce_daily := true) -> Dictionary:
	if not await ensure_storage(): return {"error":"catalog_limited_storage_pending"}
	var settings: Dictionary = await database.query("SELECT e.key,e.value FROM emulator_settings e WHERE e.key IN ('catalog.ltd.random','catalog.ltd.page.soldout','hotel.catalog.ltd.limit.enabled','hotel.purchase.ltd.limit.daily.total','hotel.purchase.ltd.limit.daily.item')")
	if settings.has("error"): return {"error":"database_unavailable"}
	var config := {}
	for row in settings.rows: config[str(row.key)] = str(row.value)
	# Locking reads see the latest commit even if this transaction's earlier
	# account/receipt checks established a REPEATABLE READ snapshot.
	var pool: Dictionary = await database.query("SELECT COUNT(*) AS total,COALESCE(SUM(user_id=0),0) AS remaining FROM catalog_items_limited WHERE catalog_item_id=%d FOR UPDATE" % int(item.id))
	if pool.has("error"): return {"error":"database_unavailable"}
	var fresh := int(pool.rows[0].total) == 0
	var stock: Dictionary = pool.rows[0]
	if fresh: stock = {"total":int(item.limited_stack),"remaining":int(item.limited_stack)}
	if int(stock.remaining) <= 0: return {"error":"catalog_limited_sold_out"}
	if enforce_daily and str(config.get("hotel.catalog.ltd.limit.enabled","0")) == "1":
		var bought: Dictionary = await database.query("SELECT catalog_item_id FROM catalog_items_limited WHERE user_id=%d AND timestamp>%d FOR UPDATE" % [uid,now-86400])
		if bought.has("error"): return {"error":"database_unavailable"}
		if bought.rows.size() >= int(config.get("hotel.purchase.ltd.limit.daily.total","0")): return {"error":"catalog_limited_daily_total"}
		if bought.rows.filter(func(row):return int(row.catalog_item_id) == int(item.id)).size() >= int(config.get("hotel.purchase.ltd.limit.daily.item","0")): return {"error":"catalog_limited_daily_item"}
	# Like the original loader, a previously unseen offer receives 1..stack.
	# Existing pools are never replenished from stale counters or deleted items.
	if fresh:
		if int(stock.total)<1 or int(stock.total)>2147483647:return {"error":"invalid_limited_catalog_edition"}
		for start in range(1,int(stock.total)+1,512):
			var values: Array[String] = []
			for number in range(start,mini(start+512,int(stock.total)+1)): values.append("(%d,%d)" % [int(item.id),number])
			var generated: Dictionary = await database.query("INSERT INTO catalog_items_limited(catalog_item_id,number) VALUES"+",".join(values))
			if generated.has("error"): return {"error":"database_unavailable"}
	var random_order := str(config.get("catalog.ltd.random","1")) == "1"
	var number: Dictionary = await database.query("SELECT number FROM catalog_items_limited WHERE catalog_item_id=%d AND user_id=0 ORDER BY %s LIMIT 1 FOR UPDATE" % [int(item.id),"RAND()" if random_order else "number"])
	if number.has("error"): return {"error":"database_unavailable"}
	if number.rows.is_empty(): return {"error":"catalog_limited_sold_out"}
	return {"number":int(number.rows[0].number),"total":int(stock.total),"remaining":int(stock.remaining)-1,"soldOutPage":int(config.get("catalog.ltd.page.soldout","0"))}

func deliver(uid: int, offer: int, item_id: int, serial: Dictionary, now: int) -> Dictionary:
	var sold: Dictionary = await database.query("UPDATE catalog_items_limited SET user_id=%d,timestamp=%d,item_id=%d WHERE catalog_item_id=%d AND number=%d AND user_id=0" % [uid,now,item_id,offer,int(serial.number)])
	if sold.has("error") or int(sold.affected) != 1: return {"error":"database_unavailable"}
	var page := ""
	if int(serial.remaining) == 0 and int(serial.soldOutPage) > 0:
		var found: Dictionary = await database.query("SELECT id FROM catalog_pages WHERE id=%d" % int(serial.soldOutPage))
		if found.has("error"): return {"error":"database_unavailable"}
		if not found.rows.is_empty(): page = ",page_id=%d" % int(serial.soldOutPage)
	var updated: Dictionary = await database.query("UPDATE catalog_items SET limited_sells=%d%s WHERE id=%d" % [int(serial.total)-int(serial.remaining),page,offer])
	return {"error":"database_unavailable"} if updated.has("error") else {}
