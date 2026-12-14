extends RefCounted
## A target offer exposes only its active original row. The ordinary catalog
## transaction charges and delivers the underlying product and its history.
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://clothing_validation.gd")
const Receipts = preload("res://native_receipts.gd")
var economy
var commands
var social
var database
var active_override := 0

func _init(service,command_service):
	economy = service;database = economy.database;social = economy.social;commands = command_service
	commands.p10.system_commands.feature_handlers.PromoteTargetOfferCommand = promote

func active() -> Dictionary:
	if active_override>0:return {"id":active_override}
	var value: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.targetoffer.id' LIMIT 1")
	if value.has("error"):return {"error":"database_unavailable"}
	return {"id":int(value.rows[0].value) if not value.rows.is_empty() else 0}

func read(id: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT id,offer_code,title,description,image,icon,end_timestamp,credits,points,points_type,purchase_limit,catalog_item,vars FROM catalog_target_offers WHERE id=%d%s" % [id," FOR UPDATE" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	return {} if found.rows.is_empty() else found.rows[0]

func history(uid: int,id: int,lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT state,amount FROM users_target_offer_purchases WHERE user_id=%d AND offer_id=%d%s" % [uid,id," FOR UPDATE" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>1:return {"error":"target_offer_history_ambiguous"}
	return {"exists":not found.rows.is_empty(),"amount":int(found.rows[0].amount) if not found.rows.is_empty() else 0,"state":int(found.rows[0].state) if not found.rows.is_empty() else 0}

func state(uid: int,peer: int) -> Dictionary:
	if social.peer(uid)!=peer:return {"error":"native_economy_session_required"}
	var setting := await active()
	if setting.has("error"):return setting
	var row := await read(int(setting.id)) if int(setting.id)>0 else {}
	if row.has("error"):return row
	if row.is_empty() or int(row.end_timestamp)<=int(Time.get_unix_time_from_system()):return {"backend":"godot","active":false}
	var count := await history(uid,int(row.id))
	if count.has("error"):return count
	return {"backend":"godot","active":true,"offer":{"id":int(row.id),"code":str(row.offer_code),"title":str(row.title),"description":str(row.description),"image":str(row.image),"icon":str(row.icon),"deadline":int(row.end_timestamp),"credits":int(row.credits),"points":int(row.points),"pointsType":int(row.points_type),"remaining":maxi(0,int(row.purchase_limit)-int(count.amount)),"state":int(count.state),"vars":str(row.vars).split(";",false)}}

func promote(frame: Dictionary,args: PackedStringArray,_key: String) -> Dictionary:
	var who := int(frame.peer)
	if args.size()<2:
		commands.notice(who,await commands.p10.text("commands.error.cmd_promote_offer.usage","Indica la oferta que quieres anunciar."))
		return {"success":false}
	var listing: String = await commands.p10.text("commands.cmd_promote_offer.info","info")
	if str(args[1]).nocasecmp_to(listing)==0:
		var rows: Dictionary = await database.query("SELECT id,title,description FROM catalog_target_offers ORDER BY id LIMIT 500")
		if rows.has("error"):return {"error":"database_unavailable"}
		var message: String = await commands.p10.text("commands.cmd_promote_offer.list","Ofertas (%amount%)\n%list%",{"amount":rows.rows.size()})
		var lines: Array[String] = []
		for row in rows.rows:
			lines.append(await commands.p10.text("commands.cmd_promote_offer.list.entry","%id%: %title% · %description%",{"id":row.id,"title":row.title,"description":str(row.description).left(25)}))
		commands.notice(who,message.replace("<br>","\n").replace("%list%","\n".join(lines)))
		return {"offers":rows.rows.size()}
	var id: Variant = Numeric.integer(args[1])
	var row := await read(int(id)) if id!=null and int(id)>0 else {}
	if row.has("error"):return row
	if row.is_empty() or int(row.end_timestamp)<=int(Time.get_unix_time_from_system()):
		commands.notice(who,await commands.p10.text("commands.error.cmd_promote_offer.not_found","La oferta no está disponible."))
		return {"success":false}
	if not commands.p10.current(frame):return {"error":"room_session_required"}
	active_override = int(row.id)
	var peers: Array = []
	for uid in social.sessions:
		var peer := int(social.peer(int(uid)))
		if peer>0:peers.append(peer)
	commands.event.emit(peers,"target_offer.promoted",{"offerId":active_override,"title":str(row.title)})
	commands.notice(who,await commands.p10.text("commands.succes.cmd_promote_offer","Oferta anunciada.",{"id":row.id,"title":row.title}))
	return {"offerId":active_override}

func locked(uid: int,id: int,quantity: int,now: int,peer: int) -> Dictionary:
	if social.peer(uid)!=peer:return {"error":"native_economy_session_required"}
	var setting := await active()
	if setting.has("error"):return setting
	if int(setting.id)!=id:return {"error":"target_offer_unavailable"}
	var row := await read(id,true)
	if row.has("error"):return row
	if row.is_empty() or int(row.end_timestamp)<=now:return {"error":"target_offer_unavailable"}
	var storage: Dictionary = await economy.furnis.rewards.catalog_special.storage("users_target_offer_purchases")
	if storage.has("error"):return storage
	var count := await history(uid,id,true)
	if count.has("error"):return count
	var units := mini(quantity,int(row.purchase_limit)-int(count.amount))
	if units<=0:return {"error":"target_offer_limit_reached"}
	var item: Dictionary = await database.query("SELECT id,page_id FROM catalog_items WHERE id=%d FOR UPDATE" % int(row.catalog_item))
	if item.has("error"):return item
	if item.rows.is_empty() or mini(int(row.credits),int(row.points))<0:return {"error":"target_offer_definition_missing"}
	return {"id":id,"quantity":units,"pageId":int(item.rows[0].page_id),"itemId":int(item.rows[0].id),"credits":int(row.credits),"points":int(row.points),"pointsType":int(row.points_type),"hasHistory":bool(count.exists)}

func record(uid: int,row: Dictionary,quantity: int,now: int,peer: int) -> Dictionary:
	if social.peer(uid)!=peer:return {"error":"native_economy_session_required"}
	var query := "UPDATE users_target_offer_purchases SET amount=amount+%d,last_purchase=%d WHERE user_id=%d AND offer_id=%d" % [quantity,now,uid,int(row.id)] if row.hasHistory else "INSERT INTO users_target_offer_purchases(user_id,offer_id,state,amount,last_purchase) VALUES(%d,%d,0,%d,%d)" % [uid,int(row.id),quantity,now]
	var saved: Dictionary = await database.query(query)
	return {"error":"database_unavailable"} if saved.has("error") or int(saved.get("affected",0))!=1 else {}

func buy(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if social.peer(uid)!=peer:return {"error":"native_economy_session_required"}
	if not preload("res://native_rooms.gd").valid_id(params.get("offerId")) or not preload("res://native_rooms.gd").valid_id(params.get("quantity")) or not Receipts.valid(params.get("request")):return {"error":"invalid_target_offer_purchase"}
	var result: Dictionary = await economy.furnis.buy(uid,{"offerId":int(params.offerId),"quantity":int(params.quantity),"request":str(params.request)},{"lock":locked.bind(peer),"record":record.bind(peer)})
	if result.has("error"):return result
	if not result.get("replayed",false) and economy.progression!=null:await economy.progression.publish(uid,result.get("awards",[]))
	var wallet: Dictionary = await economy.wallet(uid)
	if social.peer(uid)==peer:
		if not wallet.has("error"):economy.event.emit([peer],"economy.wallet",wallet)
		economy.event.emit([peer],"inventory.changed",{"userId":uid})
	return {"backend":"godot","purchase":result,"wallet":wallet}
