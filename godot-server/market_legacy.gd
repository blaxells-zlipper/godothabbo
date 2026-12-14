extends RefCounted
## Adopt the original marketplace identity in place. No re-listing, ownership
## transfer, debit or payout occurs while registering pre-native SQL rows.
const Mysql = preload("res://mysql.gd")
var database
var scope: String
var storage_ready := false
func _init(connection,server_scope: String):database = connection;scope = server_scope
func storage() -> bool:
	if storage_ready:return true
	var found: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','items','marketplace_items','world_native_marketplace')")
	storage_ready = not found.has("error") and found.rows.size()==4 and found.rows.all(func(row):return str(row.engine).to_lower()=="innodb")
	return storage_ready
func rollback(result: Dictionary) -> Dictionary:
	await database.rollback();return result
func adopt(currency: int,seller := 0,offer := 0) -> Dictionary:
	if not await storage():return {"error":"database_unavailable","reason":"marketplace_legacy_transaction_storage_required"}
	var cursor := 0;var adopted := 0;var skipped: Array = []
	while true:
		var where := " AND m.user_id=%d" % seller if seller>0 else ""
		if offer>0:where += " AND m.id=%d" % offer
		var rows: Dictionary = await database.query("SELECT m.id,m.user_id FROM marketplace_items m LEFT JOIN world_native_marketplace n ON n.offer_id=m.id WHERE n.offer_id IS NULL AND m.id>%d AND m.user_id<>0 AND m.state IN(1,2,3)%s ORDER BY m.id LIMIT 100" % [cursor,where])
		if rows.has("error"):return {"error":"database_unavailable"}
		for row in rows.rows:
			cursor = int(row.id)
			var result := await adopt_one(int(row.id),int(row.user_id),currency)
			if result.has("error"):return result
			if result.get("adopted",false):adopted += 1
			elif result.has("reason"):skipped.append({"offerId":int(row.id),"reason":str(result.reason)})
		if rows.rows.size()<100:break
	return {"adopted":adopted,"skipped":skipped}
func adopt_one(id: int,seller: int,currency: int) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	if seller>0:
		var account: Dictionary = await database.query("SELECT id,online FROM users WHERE id=%d FOR UPDATE" % seller)
		if account.has("error"):return await rollback({"error":"database_unavailable"})
		if account.rows.is_empty():return await rollback({"reason":"seller_missing"})
		if str(account.rows[0].online)!="0":return await rollback({"reason":"account_owned_by_legacy_service"})
	var original: Dictionary = await database.query("SELECT id,item_id,user_id,price,timestamp,state FROM marketplace_items WHERE id=%d FOR UPDATE" % id)
	if original.has("error"):return await rollback({"error":"database_unavailable"})
	if original.rows.is_empty() or int(original.rows[0].user_id)!=seller:return await rollback({"reason":"offer_changed"})
	var offer: Dictionary = original.rows[0]
	if int(offer.state) not in [1,2,3] or seller<=0 and not (seller==-1 and int(offer.state)==2):return await rollback({"reason":"original_offer_not_eligible"})
	# The locked original offer serializes adoption without locking an absent
	# registry gap shared by unrelated sellers.
	var registered: Dictionary = await database.query("SELECT server_scope FROM world_native_marketplace WHERE offer_id=%d" % id)
	if registered.has("error"):return await rollback({"error":"database_unavailable"})
	if not registered.rows.is_empty():return await rollback({"registered":true,"scope":str(registered.rows[0].server_scope)})
	if int(offer.price)<0 or currency<0:return await rollback({"reason":"invalid_original_price_or_currency"})
	var item: Dictionary = await database.query("SELECT i.id,i.item_id,i.user_id,i.room_id,i.limited_data,b.id AS base_id FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % int(offer.item_id))
	if item.has("error"):return await rollback({"error":"database_unavailable"})
	if item.rows.is_empty():return await rollback({"reason":"original_item_or_definition_missing"})
	var value: Dictionary = item.rows[0]
	if int(offer.state) in [1,3] and (int(value.user_id)!=-1 or int(value.room_id)!=0):return await rollback({"reason":"original_escrow_inconsistent"})
	var saved: Dictionary = await database.query("INSERT INTO world_native_marketplace(offer_id,server_scope,seller_id,currency_id,created_at,base_id,limited_data) VALUES(%d,%s,%d,%d,%d,%d,%s)" % [id,Mysql.sql_text(scope),seller,currency,int(offer.timestamp),int(value.base_id),Mysql.sql_text(str(value.limited_data))])
	if saved.has("error"):return await rollback({"error":"database_unavailable"})
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"adopted":true}
