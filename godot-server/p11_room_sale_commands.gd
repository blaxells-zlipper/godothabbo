extends RefCounted
## Keep the original sale table and transfer existing room content in one commit.
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://clothing_validation.gd")
const SALE_TEXT := "sellroom.cmd_sellroom."
const BUY_TEXT := "sellroom.cmd_buyroom."
const TABLES := "'rooms_for_sale','rooms','room_rights','items','bots','users_pets','users','users_currency'"
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var owner:
	get:return registry.commands
var database:
	get:return registry.database
var verified_storage := false

func _init(parent):
	registry_ref = weakref(parent)

func storage_ready() -> bool:
	if verified_storage:return true
	var engines: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN (%s)" % TABLES)
	if engines.has("error") or engines.rows.size()!=8:return false
	verified_storage = engines.rows.all(func(row):return str(row.engine).nocasecmp_to("InnoDB")==0)
	return verified_storage

func configured(key: String,fallback: int) -> Variant:
	var selected: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`=%s LIMIT 2" % Mysql.sql_text(key))
	if selected.has("error") or selected.rows.size()>1:return null
	return fallback if selected.rows.is_empty() else Numeric.integer(str(selected.rows[0].value))

func listed(scope_sql: String,after: Variant) -> Dictionary:
	if not preload("res://room_catalog.gd").integer(after) or int(after)<0:return {"error":"invalid_room_sale_cursor"}
	var currency: Variant = await configured("sellroom.currency.type",5)
	if currency==null or int(currency)<0:return {"error":"plugin_currency_configuration_invalid"}
	var selected: Dictionary = await database.query("SELECT r.id,r.name,r.description,r.owner_id,r.owner_name,r.state,s.price FROM rooms_for_sale s JOIN rooms r ON r.id=s.room_id AND r.owner_id=s.user_id WHERE (%s) AND r.id>%d AND r.users=0 AND r.guild_id=0 AND s.price>0 ORDER BY r.id LIMIT 101" % [scope_sql,int(after)])
	if selected.has("error"):return {"error":"database_unavailable"}
	var rows: Array = selected.rows
	var next := 0
	if rows.size()>100:
		rows.resize(100)
		next = int(rows[-1].id)
	var label: String = await owner.p10.text("seasonal.name."+str(currency),{0:"duckets",5:"diamantes"}.get(int(currency),"puntos de tipo %d" % int(currency)))
	return {"backend":"godot","rooms":rows,"currency":int(currency),"currencyName":label,"nextRoomId":next}

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	if f.room.get("mutating",false):return {"error":"furniture_busy"}
	if f.room.payload.get("world",false) or not f.room.payload.get("homeExit",{}).is_empty() or not f.room.payload.get("dungeonExit",{}).is_empty():return {"error":"native_room_sale_managed_room"}
	var buying := str(definition["class"])=="BuyRoomCommand"
	if not await storage_ready():return {"error":"native_room_sale_storage_required"}
	if not owner.p10.current(f) or f.room.get("mutating",false):return {"error":"native_command_session_required"}
	if buying:
		if owner.rooms.lifecycle.before_unload.is_valid() and owner.rooms.lifecycle.before_unload.call(f.room):return {"error":"native_room_unload_prevented"}
		var saved: Dictionary = await owner.rooms.companions.simulation.persist(f.room,Time.get_ticks_msec()/1000.0)
		if saved.has("error"):return saved
		if not owner.p10.current(f) or f.room.get("mutating",false):return {"error":"native_command_session_required"}
	f.room.mutating = true
	var result: Dictionary = await transact(f,definition,args,owner.p10.nonce(request))
	f.room.mutating = false
	if buying and (result.get("purchased",false) or result.get("error")=="database_commit_uncertain"):
		if is_same(owner.rooms.runtime.rooms.get(int(f.roomId)),f.room):
			var targets: Array = []
			for actor in f.room.actors.values():targets.append({"uid":int(actor.id),"peer":int(actor.peer)})
			if int(f.room.payload.ownerId)!=int(f.uid) or result.has("error"):
				owner.rooms.invalidate(int(f.roomId))
				for target in targets:
					if owner.social.peer(int(target.uid))==int(target.peer) and not owner.rooms.runtime.membership.has(int(target.uid)):
						await owner.p10.room_commands.forward(int(target.uid),int(target.peer),int(f.roomId))
		await owner.p10.publish_wallet(int(f.uid))
		if int(result.get("sellerId",0))>0:await owner.p10.publish_wallet(int(result.sellerId))
		if result.get("purchased",false) and owner.social.peer(int(f.uid))==int(f.peer):
			var line: String = await owner.p10.text(BUY_TEXT+"success","Compraste esta sala.")
			if owner.social.peer(int(f.uid))==int(f.peer):owner.notice(int(f.peer),line)
	return result

func transact(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var rid := int(f.roomId)
	var uid := int(f.uid)
	var cached_owner := int(f.room.payload.get("ownerId",0))
	if cached_owner<=0:return {"error":"native_room_sale_managed_room"}
	var scoped := PackedStringArray(args)
	scoped.append("room:"+str(rid))
	var transaction = registry.transactions
	var stage: Dictionary = await transaction.begin(f,definition,scoped,key,[cached_owner])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var selected: Dictionary = await database.query("SELECT owner_id,owner_name,name,description,users,guild_id FROM rooms WHERE id=%d FOR UPDATE" % rid)
	if selected.has("error"):return await owner.p10.abort()
	if selected.rows.is_empty() or int(selected.rows[0].owner_id)!=cached_owner:return await owner.p10.abort("native_command_state_changed")
	var room: Dictionary = selected.rows[0]
	if int(room.users)!=0 or int(room.guild_id)>0:return await owner.p10.abort("native_room_sale_managed_room")
	var listing: Dictionary = await database.query("SELECT user_id,price FROM rooms_for_sale WHERE room_id=%d FOR UPDATE" % rid)
	if listing.has("error"):return await owner.p10.abort()
	var offered: Dictionary = {} if listing.rows.is_empty() else listing.rows[0]
	match str(definition["class"]):
		"SellRoomCommand":
			return await sell(f,definition,stage,key,args,room,offered)
		"StopSellingCommand":
			if cached_owner!=uid:return await reject(f,SALE_TEXT+"owner","Solo el dueño puede retirar la sala de la venta.")
			if offered.is_empty():return await reject(f,"sellroom.cmd_stopselling.error","Esta sala no está a la venta.")
			return await unlist(f,definition,stage,key,uid,false)
		"BuyRoomCommand":
			return await buy(f,definition,stage,key,args,cached_owner,offered)
	return await owner.p10.abort("unknown_native_room_sale_command")

func sell(f: Dictionary,definition: Dictionary,stage: Dictionary,key: String,args: PackedStringArray,room: Dictionary,offered: Dictionary) -> Dictionary:
	var uid := int(f.uid)
	var rid := int(f.roomId)
	var price: Variant = Numeric.integer(args[1]) if args.size()>1 else null
	if price==null or int(price)<=0:return await reject(f,SALE_TEXT+"error","Indica un precio mayor que cero.")
	if int(room.owner_id)!=uid:return await reject(f,SALE_TEXT+"owner","Solo el dueño puede vender la sala.")
	if not offered.is_empty():return await reject(f,SALE_TEXT+"for_sale","Esta sala ya está a la venta.")
	var maximum: Variant = await configured("sellroom.max_rooms_per_user",1)
	if maximum==null or int(maximum)<0:return await owner.p10.abort("plugin_currency_configuration_invalid")
	var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM rooms_for_sale WHERE user_id=%d" % uid)
	if count.has("error"):return await owner.p10.abort()
	if int(count.rows[0].total)>=int(maximum):return await reject(f,SALE_TEXT+"max_rooms","Puedes poner hasta %amount% salas a la venta.",{"amount":maximum})
	var foreign: String = await foreign_content(rid,uid)
	if foreign=="error":return await owner.p10.abort()
	if not foreign.is_empty():return await reject(f,SALE_TEXT+foreign,"Todos los muebles, bots y mascotas de la sala deben ser tuyos.")
	var inserted: Dictionary = await database.query("INSERT INTO rooms_for_sale(room_id,user_id,room_name,price,owner_name,description,`timestamp`) VALUES(%d,%d,%s,%d,%s,%s,%d)" % [rid,uid,Mysql.sql_text(str(room.name)),int(price),Mysql.sql_text(str(room.owner_name)),Mysql.sql_text(str(room.description)),owner.moderation.now()])
	if inserted.has("error"):return await owner.p10.abort()
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,uid,{"roomId":rid,"listed":true,"price":int(price)})
	if not result.has("error"):await whisper(f,SALE_TEXT+"success","Pusiste la sala a la venta por %amount%.",{"amount":price})
	return result

func buy(f: Dictionary,definition: Dictionary,stage: Dictionary,key: String,args: PackedStringArray,seller: int,offered: Dictionary) -> Dictionary:
	var rid := int(f.roomId)
	var uid := int(f.uid)
	if offered.is_empty():return await reject(f,BUY_TEXT+"not_for_sale","Esta sala no está a la venta.")
	if int(offered.user_id)!=seller:return await owner.p10.abort("native_command_state_changed")
	if uid==seller:return await reject(f,BUY_TEXT+"owner","Ya eres el dueño de esta sala.")
	var foreign: String = await foreign_content(rid,seller)
	if foreign=="error":return await owner.p10.abort()
	if not foreign.is_empty():return await unlist(f,definition,stage,key,seller,true,foreign)
	var type: Variant = await configured("sellroom.currency.type",5)
	if type==null or int(type)<0:return await owner.p10.abort("plugin_currency_configuration_invalid")
	var price := int(offered.price)
	if price<=0:return await owner.p10.abort("native_room_sale_invalid_price")
	var balance: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=%d FOR UPDATE" % [uid,int(type)])
	if balance.has("error"):return await owner.p10.abort()
	if balance.rows.is_empty() or int(balance.rows[0].amount)<price:return await reject(f,BUY_TEXT+"error","Tu saldo no alcanza para comprar la sala.")
	var confirm: String = await owner.p10.text(BUY_TEXT+"confirmkey","confirm")
	if args.size()<2 or str(args[1]).nocasecmp_to(confirm)!=0:
		var alias: String = await owner.p10.text("commands.description.cmd_buyroom",":"+args[0])
		return await reject(f,BUY_TEXT+"usage","Para comprar esta sala, escribe %key% %confirmkey%.",{"key":alias,"confirmkey":confirm})
	if owner.p10.rewards==null:return await owner.p10.abort("core_rewards_authority_required")
	var buyers: Dictionary = await database.query("SELECT username FROM users WHERE id=%d" % uid)
	if buyers.has("error") or buyers.rows.is_empty():return await owner.p10.abort()
	for payment in [[uid,-price],[seller,price]]:
		var changed: Dictionary = await owner.p10.rewards.points(int(payment[0]),int(type),int(payment[1]))
		if changed.has("error"):return await owner.p10.abort(str(changed.error))
	for table in ["items","bots","users_pets"]:
		if (await database.query("UPDATE %s SET user_id=%d WHERE room_id=%d AND user_id=%d" % [table,uid,rid,seller])).has("error"):return await owner.p10.abort()
	for sql in ["UPDATE rooms SET owner_id=%d,owner_name=%s WHERE id=%d AND owner_id=%d" % [uid,Mysql.sql_text(str(buyers.rows[0].username)),rid,seller], "DELETE FROM room_rights WHERE room_id=%d" % rid, "DELETE FROM rooms_for_sale WHERE room_id=%d" % rid]:
		if (await database.query(sql)).has("error"):return await owner.p10.abort()
	return await registry.transactions.commit(f,definition,stage,key,seller,{"roomId":rid,"sellerId":seller,"buyerId":uid,"purchased":true,"listed":false,"price":price,"type":int(type)})

func foreign_content(rid: int,uid: int) -> String:
	var items: Dictionary = await database.query("SELECT COALESCE(b.type,'s') AS type FROM items i LEFT JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d AND i.user_id<>%d ORDER BY type DESC LIMIT 1 FOR UPDATE OF i" % [rid,uid])
	if items.has("error"):return "error"
	if not items.rows.is_empty():return "wall_item" if str(items.rows[0].type)=="i" else "floor_item"
	for pair in [["bots","bot"],["users_pets","pet"]]:
		var found: Dictionary = await database.query("SELECT id FROM %s WHERE room_id=%d AND user_id<>%d LIMIT 1 FOR UPDATE" % [str(pair[0]),rid,uid])
		if found.has("error"):return "error"
		if not found.rows.is_empty():return str(pair[1])
	return ""

func unlist(f: Dictionary,definition: Dictionary,stage: Dictionary,key: String,target: int,cancelled: bool,reason := "") -> Dictionary:
	if (await database.query("DELETE FROM rooms_for_sale WHERE room_id=%d" % int(f.roomId))).has("error"):return await owner.p10.abort()
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,target,{"roomId":int(f.roomId),"listed":false,"purchased":false,"saleCancelled":cancelled,"reason":reason})
	if not result.has("error"):
		if cancelled:await whisper(f,BUY_TEXT+reason,"La venta se retiró porque hay objetos o acompañantes de otro dueño en la sala.")
		else:await whisper(f,"sellroom.cmd_stopselling.success","Retiraste la sala de la venta.")
	return result

func reject(f: Dictionary,key: String,fallback: String,values: Dictionary={}) -> Dictionary:
	await database.rollback()
	return await owner.p10.unchanged(f,key,fallback,values)

func whisper(f: Dictionary,key: String,fallback: String,values: Dictionary={}) -> void:
	var line: String = await owner.p10.text(key,fallback,values)
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line,34)
