extends RefCounted
## Staged wallet and equipment purchases. Never enqueue a Java wallet job.
const Mysql = preload("res://mysql.gd")
const Catalog = preload("res://room_catalog.gd")
signal event(recipients: Array, topic: String, payload: Dictionary)
var database
var rooms
var social
var equipment
var sequence := 0
var furnis
var gifts
var item_use
var clothing
var progression

func _init(connection, authority, messenger, equipment_service) -> void:
	database = connection; rooms = authority; social = messenger; equipment = equipment_service
	furnis = preload("res://furni_catalog.gd").new(database,self)
	furnis.decorate = rooms.decorate
	gifts = preload("res://gifts.gd").new(self);rooms.gifts = gifts
	item_use = preload("res://item_use.gd").new(self)
	clothing = preload("res://catalog_clothing_delivery.gd").new(database,rooms,social)
	rooms.item_use = item_use;rooms.clothing = clothing
	furnis.room_delivery.scope = rooms.scope

func account(uid: int, lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT id,credits,gender,online,disabled FROM users WHERE id=%d%s" % [uid," FOR UPDATE" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.is_empty() or str(result.rows[0].disabled) != "0": return {"error":"account_unavailable"}
	if str(result.rows[0].online) != "0": return {"error":"account_owned_by_legacy_service"}
	return result.rows[0]

func wallet(uid: int) -> Dictionary:
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"): await database.rollback(); return user
	var amounts: Dictionary = await database.query("SELECT type,amount FROM users_currency WHERE user_id=%d ORDER BY type" % uid)
	if amounts.has("error"): await database.rollback(); return {"error":"database_unavailable"}
	var committed: Dictionary = await database.commit()
	if committed.has("error"): return {"error":"database_unavailable"}
	var currencies := {}
	for row in amounts.rows: currencies[str(int(row.type))] = int(row.amount)
	sequence += 1
	return {"backend":"godot","userId":uid,"credits":int(user.credits),"currencies":currencies,"sequence":sequence}

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not rooms.enabled(): return {"error":"native_rooms_not_enabled"}
	if social.peer(uid) != peer: return {"error":"native_economy_session_required"}
	var user := await account(uid)
	if user.has("error"): return user
	if method.begins_with("economy.gifts."):return await gifts.execute(uid,peer,method,params)
	if method.begins_with("economy.items."):return await item_use.execute(uid,peer,method,params)
	if method.begins_with("economy.clothing."):return await clothing.execute(uid,peer,method,params)
	if method == "economy.wallet": return await wallet(uid)
	if method == "economy.catalog.pages": return await furnis.pages(uid)
	if method == "economy.catalog.offers": return await furnis.offers(uid,params)
	if method == "economy.catalog.quote": return await furnis.quote(uid,params)
	if method == "economy.catalog.buy":
		var receipt: Dictionary = await furnis.buy(uid,params)
		if receipt.has("error"): return receipt
		if progression != null:
			var awards: Array = receipt.get("awards",[]).duplicate()
			awards.append_array(receipt.get("subscription",{}).get("club",{}).get("awards",[]))
			if not awards.is_empty():await progression.publish(uid,awards)
		var balance := await wallet(uid)
		if balance.has("error"): return {"error":"purchase_committed_refresh_required","purchase":receipt}
		if social.peer(uid) == peer: event.emit([peer],"economy.wallet",balance)
		return {"backend":"godot","purchase":receipt,"wallet":balance}
	if method == "economy.equipment.buy":
		var receipt := await buy(uid,params)
		await sync_actor(uid,peer)
		if receipt.has("error"): return receipt
		var balance := await wallet(uid)
		if balance.has("error"): return {"error":"purchase_committed_refresh_required","purchase":receipt}
		if social.peer(uid) == peer: event.emit([peer],"economy.wallet",balance)
		return {"backend":"godot","purchase":receipt,"wallet":balance}
	if method not in ["economy.equipment.catalog","economy.equipment.state","economy.equipment.definitions","economy.equipment.appearance-options","economy.equipment.appearance","economy.equipment.equip","economy.equipment.unequip"]: return {"error":"unknown_economy_method"}
	var result: Dictionary = await equipment.execute(uid,method.trim_prefix("economy."),params,true)
	if not result.has("error") and method == "economy.equipment.catalog":
		var prices: Dictionary = await database.query("SELECT product_key,price FROM world_equipment_products")
		if prices.has("error"): return {"error":"database_unavailable"}
		var index := {}
		for row in prices.rows: index[str(row.product_key)] = int(row.price)
		for product in result.products:
			if not index.has(str(product.key)): return {"error":"catalog_product_unavailable"}
			product.price = index[str(product.key)]
	if method in ["economy.equipment.state","economy.equipment.equip","economy.equipment.unequip","economy.equipment.appearance"]: await sync_actor(uid,peer)
	return result

func sync_actor(uid: int, peer: int) -> void:
	if not rooms.runtime.membership.has(uid) or social.peer(uid) != peer: return
	# Seeding/upgrading starter equipment is itself a committed mutation, even
	# when a subsequent attempted purchase/equip is rejected. Read committed
	# users.look so no successful initialization waits for a Java look worker.
	var current: Dictionary = await database.query("SELECT look FROM users WHERE id=%d AND online='0' AND disabled='0'" % uid)
	if current.has("error") or current.rows.is_empty() or not rooms.runtime.membership.has(uid) or social.peer(uid) != peer: return
	var membership: Dictionary = rooms.runtime.membership[uid]
	var room: Dictionary = rooms.runtime.rooms[int(membership.room)]
	var figure := str(current.rows[0].look)
	if str(room.actors[uid].figure) == figure: return
	room.actors[uid].figure = figure
	rooms.runtime.emit_room(int(membership.room),"rooms.figure",{"userId":uid,"figure":figure})

func cancel(error: String) -> Dictionary:
	await database.rollback(); return {"error":error}

func buy(uid: int, params: Dictionary) -> Dictionary:
	for key in ["key","request","hex"]:
		if params.has(key) and not params[key] is String: return {"error":"invalid_purchase_parameters"}
	if params.has("color") and (not Catalog.integer(params.color) or int(params.color) <= 0 or int(params.color) > 2147483647): return {"error":"invalid_purchase_parameters"}
	var request := str(params.get("request","")); var pattern := RegEx.new(); pattern.compile("^[a-zA-Z0-9-]{16,80}$")
	if pattern.search(request) == null: return {"error":"invalid_purchase_request"}
	var hex := str(params.get("hex","")).trim_prefix("#").to_upper()
	if params.has("hex"):
		pattern.compile("^[0-9A-F]{6}$")
		if pattern.search(hex) == null: return {"error":"Color no válido."}
	var key := str(params.get("key",""))
	# Hash the requested operation, not the mutable catalog price or balance.
	var signature := JSON.stringify([key,params.get("color"),hex]).sha256_text()
	var seeded: Dictionary = await equipment.ensure_equipment(uid,true)
	if seeded.has("error"): return seeded
	var begun: Dictionary = await database.begin()
	if begun.has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"): return await cancel(str(user.error))
	var previous: Dictionary = await database.query("SELECT signature,result FROM world_native_purchases WHERE user_id=%d AND request_key=%s FOR UPDATE" % [uid,Mysql.sql_text(request)])
	if previous.has("error"): return await cancel("database_unavailable")
	if not previous.rows.is_empty():
		if str(previous.rows[0].signature) != signature: return await cancel("purchase_request_conflict")
		var stored = JSON.parse_string(str(previous.rows[0].result))
		await database.rollback()
		if not stored is Dictionary: return {"error":"invalid_purchase_receipt"}
		stored.replayed = true; return stored
	var product: Dictionary = equipment.products.get(key,{})
	if product.is_empty(): return await cancel("Prenda no disponible.")
	# The installed Java worker uses this live SQL table, not the exported UI price.
	var found: Dictionary = await database.query("SELECT product_key,price,name,slot,category,gender FROM world_equipment_products WHERE product_key=%s" % Mysql.sql_text(key))
	if found.has("error"): return await cancel("database_unavailable")
	if found.rows.is_empty(): return await cancel("Prenda no disponible.")
	var definition: Dictionary = found.rows[0]; var price := int(definition.price)
	if price < 0 or price > 2147483647: return await cancel("invalid_catalog_price")
	var count: Dictionary = await database.query("SELECT COUNT(*) AS n FROM world_equipment_owned WHERE user_id=%d" % uid)
	if count.has("error"): return await cancel("database_unavailable")
	var rejection := ""
	if str(definition.gender) not in ["U",str(user.gender)] or str(product.gender) not in ["U",str(user.gender)]: rejection = "Prenda incompatible con tu personaje."
	elif int(user.credits) < price: rejection = "No tienes suficientes créditos."
	if int(count.rows[0].n) >= 1000: rejection = "Tu inventario está lleno (1000 objetos)."
	var receipt := {"request":request,"product":key,"price":price,"credits":int(user.credits)}
	if not rejection.is_empty(): receipt.error = rejection
	else:
		var color = params.get("color")
		if params.has("hex") and product.colorable:
			var created: Dictionary = await database.query("INSERT INTO world_equipment_colors(palette_id,hex) VALUES(%d,%s) ON DUPLICATE KEY UPDATE id=world_equipment_colors.id" % [int(product.paletteId),Mysql.sql_text(hex)])
			if created.has("error"): return await cancel("database_unavailable")
			var selected: Dictionary = await database.query("SELECT id FROM world_equipment_colors WHERE palette_id=%d AND hex=%s" % [int(product.paletteId),Mysql.sql_text(hex)])
			if selected.has("error") or selected.rows.is_empty(): return await cancel("database_unavailable")
			color = int(selected.rows[0].id)
		var piece: Dictionary = await equipment.token(product,color)
		if piece.has("error"): return await cancel(str(piece.error))
		var added: Dictionary = await database.query("INSERT INTO world_equipment_owned(user_id,product_key,name,slot,category,figure) VALUES(%d,%s,%s,%s,%s,%s)" % [uid,Mysql.sql_text(key),Mysql.sql_text(definition.name),Mysql.sql_text(definition.slot),Mysql.sql_text(definition.category),Mysql.sql_text(piece.figure)])
		if added.has("error"): return await cancel("database_unavailable")
		if price > 0:
			var debit: Dictionary = await database.query("UPDATE users SET credits=credits-%d WHERE id=%d AND credits>=%d" % [price,uid,price])
			if debit.has("error") or int(debit.affected) != 1: return await cancel("database_unavailable")
		receipt.itemId = int(added.insert_id); receipt.figure = str(piece.figure); receipt.credits = int(user.credits)-price
	var recorded: Dictionary = await database.query("INSERT INTO world_native_purchases(user_id,request_key,signature,result) VALUES(%d,%s,%s,%s)" % [uid,Mysql.sql_text(request),Mysql.sql_text(signature),Mysql.sql_text(JSON.stringify(receipt))])
	if recorded.has("error"): return await cancel("database_unavailable")
	var committed: Dictionary = await database.commit()
	if committed.has("error"): return {"error":"database_commit_uncertain","request":request}
	return receipt
