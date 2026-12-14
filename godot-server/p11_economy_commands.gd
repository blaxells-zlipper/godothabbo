extends RefCounted
## The original currency plugins choose their currency through installed settings.
const Numeric = preload("res://clothing_validation.gd")
const Mysql = preload("res://mysql.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var last_point := {}
func _init(parent):registry_ref = weakref(parent)

func peer_closed(uid: int,peer: int) -> void:
	if int(last_point.get(uid,{}).get("peer",0))==peer:last_point.erase(uid)

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	var kind := str(definition["class"])
	var uid := int(f.uid)
	key = owner.p10.nonce(key)
	if kind=="ConvertCommand":return await convert_duckets(f,definition,args,key)
	var patient := kind=="PointsCommand"
	var transfer := kind=="GiveInventoryCommand"
	if args.size()!=(2 if transfer or patient else 3):
		return await owner.p10.unchanged(f,"commands.error.cmd_points.invalid_amount","Indica un jugador y la cantidad.")
	var amount: Variant = 1 if patient or transfer else Numeric.integer(args[2])
	if amount==null or int(amount)==0:return await owner.p10.unchanged(f,"commands.error.cmd_points.invalid_amount","La cantidad no es válida.")
	var found: Dictionary = await owner.find_user(args[1])
	if found.get("error")=="database_unavailable":return found
	var target := int(found.get("id",0))
	if target<=0 or transfer and (target==uid or owner.social.peer(target)<=0):
		return await owner.p10.unchanged(f,"commands.error.cmd_points.user_offline","No se encontró a %user%.",{"user":args[1]})
	var transaction = registry.transactions
	var stage: Dictionary = await transaction.begin(f,definition,args,key,[target])
	if stage.has("error"):return stage
	if stage.has("receipt"):
		if transfer:refresh_inventory([uid,target])
		else:await owner.p10.publish_wallet(target)
		return stage.receipt
	if transfer:return await give_inventory(f,definition,stage,key,target,str(found.username))
	if owner.p10.rewards==null:return await owner.p10.abort("core_rewards_authority_required")
	var setting := {"Currency1Command":"currency.cmd_points_type1.type","Currency2Command":"currency.cmd_points_type2.type","PointsCommand":"points.cmd_points1.type"}
	var type: Variant = await integer_setting(setting[kind])
	if type==null:return await owner.p10.abort("plugin_currency_configuration_invalid")
	var now: int = owner.moderation.now()
	if patient:
		var delay: Variant = await integer_setting("points.cmd_points1.cooldown")
		if delay==null or int(delay)<0:return await owner.p10.abort("plugin_currency_configuration_invalid")
		var prior: Dictionary = last_point.get(uid,{})
		var remaining := int(prior.get("time",0))+int(delay)-now
		if int(prior.get("peer",0))==int(f.peer) and remaining>0:
			await owner.database.rollback()
			return await owner.p10.unchanged(f,"points.cmd_points1.error.cooldown","Espera %seconds% segundos.",{"seconds":remaining})
	var changed: Dictionary = await owner.p10.rewards.points(target,int(type),int(amount))
	if changed.has("error"):return await owner.p10.abort(str(changed.error))
	var result: Dictionary = await transaction.commit(f,definition,stage,key,target,{"userId":target,"type":int(type),"delta":int(amount),"amount":int(changed.amount)})
	if result.has("error"):return result
	if patient and owner.p10.current(f):last_point[uid] = {"peer":int(f.peer),"time":now}
	await owner.p10.publish_wallet(target)
	var title: String = await owner.p10.text("seasonal.name."+str(type),str(type))
	var data := {"user":str(found.username),"amount":int(amount),"type":title}
	var sent: String = await owner.p10.text("commands.succes.cmd_points.send","Enviaste %amount% %type% a %user%.",data)
	if owner.p10.current(f):owner.bank.whisper(uid,int(f.peer),int(f.roomId),sent,34)
	var target_peer: int = owner.social.peer(target)
	if target_peer>0:
		var received: String = await owner.p10.text("commands.generic.cmd_points.received","Recibiste %amount% %type%.",data)
		if owner.social.peer(target)==target_peer:owner.notice(target_peer,received)
	return result

func integer_setting(key: String) -> Variant:
	var selected: Dictionary = await registry.database.query("SELECT value FROM emulator_settings WHERE `key`=%s LIMIT 2" % Mysql.sql_text(key))
	if selected.has("error") or selected.rows.size()!=1:return null
	return Numeric.integer(str(selected.rows[0].value))

func convert_duckets(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size()!=2:return await owner.p10.unchanged(f,"convert.cmd_convert.no_amount","Indica cuántos ducketts deseas convertir.")
	var number: Variant = Numeric.integer(args[1])
	var transaction = registry.transactions
	var stage: Dictionary = await transaction.begin(f,definition,args,key,[])
	if stage.has("error"):return stage
	var uid := int(f.uid)
	if stage.has("receipt"):
		await owner.p10.publish_wallet(uid)
		return stage.receipt
	var multiplier: Variant = await integer_setting("convert.multiplier")
	if multiplier==null or int(multiplier)<=0:return await owner.p10.abort("plugin_currency_configuration_invalid")
	if number==null or int(number)<=0 or int(number)%int(multiplier)!=0:
		await owner.database.rollback()
		return await owner.p10.unchanged(f,"convert.cmd_convert.invalid","Indica un múltiplo de %amount%.",{"amount":multiplier})
	if owner.p10.rewards==null:return await owner.p10.abort("core_rewards_authority_required")
	var balance: Dictionary = await owner.database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=0 FOR UPDATE" % uid)
	if balance.has("error"):return await owner.p10.abort()
	if balance.rows.is_empty() or int(balance.rows[0].amount)<int(number):
		await owner.database.rollback()
		return await owner.p10.unchanged(f,"convert.cmd_convert.not_enough_duckets","Tu saldo de ducketts es insuficiente.")
	var diamonds := int(int(number)/4)
	for tuple in [[0,-int(number)],[5,diamonds]]:
		var changed: Dictionary = await owner.p10.rewards.points(uid,int(tuple[0]),int(tuple[1]))
		if changed.has("error"):return await owner.p10.abort(str(changed.error))
	var result: Dictionary = await transaction.commit(f,definition,stage,key,uid,{"duckets":int(number),"diamonds":diamonds})
	if result.has("error"):return result
	await owner.p10.publish_wallet(uid)
	var text: String = await owner.p10.text("convert.cmd_convert.success","Convertiste %duckets% ducketts en %diamonds% diamantes.",result)
	if owner.p10.current(f):owner.bank.whisper(uid,int(f.peer),int(f.roomId),text,34)
	return result

func give_inventory(f: Dictionary,definition: Dictionary,stage: Dictionary,key: String,target: int,name: String) -> Dictionary:
	var owner = registry.commands
	var uid := int(f.uid)
	var target_peer: int = owner.social.peer(target)
	if target_peer<=0:return await owner.p10.abort("native_command_session_required")
	var blocked: Dictionary = await owner.database.query("SELECT 1 FROM items i JOIN world_native_trade_items t ON t.item_id=i.id WHERE i.user_id=%d AND i.room_id=0 LIMIT 1" % uid)
	if blocked.has("error"):return await owner.p10.abort()
	if not blocked.rows.is_empty():return await owner.p10.abort("item_reserved_by_trade")
	var moved: Dictionary = await owner.database.query("UPDATE items SET user_id=%d WHERE user_id=%d AND room_id=0" % [target,uid])
	if moved.has("error"):return await owner.p10.abort()
	if owner.social.peer(target)!=target_peer:return await owner.p10.abort("native_command_session_required")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,target,{"userId":target,"items":int(moved.get("affected",0))})
	if result.has("error"):return result
	refresh_inventory([uid,target])
	var line: String = await owner.p10.text("inventory.cmd_give_inventory.success","Entregaste tus muebles a %user%.",{"user":name})
	if owner.p10.current(f):owner.bank.whisper(uid,int(f.peer),int(f.roomId),line)
	return result

func refresh_inventory(ids: Array) -> void:
	var owner = registry.commands
	for id in ids:
		var peer: int = owner.social.peer(int(id))
		if peer>0:owner.event.emit([peer],"inventory.refresh",{"userId":int(id)})
