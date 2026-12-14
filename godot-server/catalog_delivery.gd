extends RefCounted
## Trusted free catalog fulfillment, staged in its caller's transaction. Catalog
## bundle quantities come from original SQL, never an owner's request fields.
const Mysql = preload("res://mysql.gd")
var database;var rewards;var limited;var special
func _init(connection,grants):database = connection;rewards = grants;limited = preload("res://limited_catalog.gd").new(connection);special = grants.catalog_special
static func ordinary(base: Dictionary) -> bool:
	if not preload("res://furniture_resource_policy.gd").allowed_id(int(base.get("base_id",base.get("id",0)))):return false
	var name := str(base.item_name)
	return str(base.type) in ["s","i"] and not name.begins_with("bot_") and not name.begins_with("rentable_bot_") and str(base.interaction_type) not in ["trophy","badge_display","gift","hopper","teleport","musicdisc","guild_furni","guild_forum"]
static func bundle(item_ids: String,amount: int) -> Dictionary:
	var values := {};var overrides := {};var multiple := item_ids.contains(";")
	for token in item_ids.split(";",false):
		var parts := token.split(":",true)
		if parts.size() > 2 or not parts[0].is_valid_int() or int(parts[0]) <= 0 or int(parts[0]) > 2147483647:return {"error":"invalid_catalog_bundle"}
		var id := int(parts[0]);values[id] = amount
		if multiple:
			if parts.size() == 1:overrides[id] = 1
			elif not parts[1].is_valid_int() or int(parts[1]) <= 0 or int(parts[1]) > 2147483647:return {"error":"invalid_catalog_bundle"}
			else:overrides[id] = int(parts[1])
	# Original loadBundle only builds per-item overrides for a semicolon list.
	# A single "id:count" still uses catalog_items.amount via getItemAmount.
	for id in overrides:values[id] = int(overrides[id])
	var count := 0
	for value in values.values():
		if int(value) <= 0:return {"error":"invalid_catalog_bundle"}
		count += int(value)
	return {"items":values,"count":count}
func stage(uid: int,offer_id: int,now: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,page_id,catalog_name,item_ids,amount,limited_stack,song_id,extradata FROM catalog_items WHERE id=%d FOR UPDATE" % offer_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"catalog_reward_offer_missing"}
	var offer: Dictionary = found.rows[0];var plan := bundle(str(offer.item_ids),int(offer.amount))
	if plan.has("error"):return plan
	if int(plan.count) == 0:return {"error":"catalog_special_delivery_pending"}
	var keys: Array = plan.items.keys();keys.sort();var serial := {};var delivered: Array = [];var effects: Array = [];var badges: Array = [];var awards: Array = [];var bots: Array = [];var pets: Array = [];var serials: Array = []
	if int(offer.limited_stack) > 0:
		if int(plan.count) != 1:return {"error":"invalid_limited_catalog_bundle"}
		var stock: Dictionary = await database.query("SELECT JSON_OBJECT('total',COUNT(*),'remaining',COALESCE(SUM(user_id=0),0)) AS stock_data FROM catalog_items_limited WHERE catalog_item_id=%d" % offer_id)
		if stock.has("error"):return {"error":"database_unavailable"}
		offer.stock_data = stock.rows[0].stock_data;serial = await limited.reserve(uid,offer,now)
		if serial.has("error"):return serial
	for base_id in keys:
		var definition: Dictionary = await database.query("SELECT id AS base_id,item_name,type,interaction_type FROM items_base WHERE id=%d" % int(base_id))
		if definition.has("error"):return {"error":"database_unavailable"}
		if definition.rows.is_empty():return {"error":"catalog_reward_definition_missing"}
		var kind_name: String = preload("res://catalog_special_delivery.gd").kind(definition.rows[0])
		if kind_name.is_empty() and not ordinary(definition.rows[0]):return {"error":"catalog_special_delivery_pending"}
		for _n in range(int(plan.items[base_id])):
			if not kind_name.is_empty():
				var context := {"limited":serial}
				if not serial.is_empty() and kind_name == "teleport":
					context.serial_allocator = func():return await limited.reserve(uid,offer,now,false)
					context.serial_deliver = func(id,current_serial):return await limited.deliver(uid,offer_id,int(id),current_serial,now)
				var staged: Dictionary = await special.stage(uid,int(base_id),offer,now,context)
				if staged.has("error"):return staged
				if staged.get("duplicateBadge",false) and keys.size()==1:return {"error":"catalog_badge_already_owned"}
				for item in staged.get("items",[]):
					if not serial.is_empty() and kind_name != "teleport":
						var claimed: Dictionary = await limited.deliver(uid,offer_id,int(item.id),serial,now)
						if claimed.has("error"):return claimed
					delivered.append(item)
				effects.append_array(staged.get("effects",[]));badges.append_array(staged.get("badges",[]));awards.append_array(staged.get("awards",[]));bots.append_array(staged.get("bots",[]));pets.append_array(staged.get("pets",[]));serials.append_array(staged.get("limitedItems",[]))
				continue
			var item: Dictionary = await rewards.item(uid,int(base_id))
			if item.has("error"):return item
			if not item.has("id"):return {"error":"catalog_reward_definition_missing"}
			if not serial.is_empty():
				if not await rewards.write("UPDATE items SET limited_data=%s WHERE id=%d AND user_id=%d" % [Mysql.sql_text("%d:%d" % [int(serial.total),int(serial.number)]),int(item.id),uid]):return {"error":"database_unavailable"}
				var claimed: Dictionary = await limited.deliver(uid,offer_id,int(item.id),serial,now)
				if claimed.has("error"):return claimed
			delivered.append(item)
	if not serials.is_empty():serial = {"number":int(serials[0].number),"total":int(serials[0].total),"remaining":int(serials[-1].remaining)}
	return {"offerId":offer_id,"items":delivered,"limited":serial,"limitedItems":serials,"effects":effects,"badges":badges,"awards":awards,"bots":bots,"pets":pets}
