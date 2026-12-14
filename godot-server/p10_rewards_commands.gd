extends RefCounted
## Core Gift intentionally uses createItem + anonymous legacy wrapping, not
## CatalogBuyItemAsGiftEvent's special purchase factory or catalogue prices.
const Mysql=preload("res://mysql.gd")
const Numeric=preload("res://clothing_validation.gd")
const Text=preload("res://room_text.gd")
const KINDS=["GiftCommand","MassGiftCommand","SubscriptionCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
func _init(parent):owner_ref=weakref(parent)
static func duration(text: String) -> int:
	var expression:=RegEx.new();expression.compile("(([0-9]*) (second|minute|hour|day|week|month|year))")
	var units: Dictionary={"second":1,"minute":60,"hour":3600,"day":86400,"week":604800,"month":2628000,"year":31536000};var seconds:=0
	for matched in expression.search_all(text):
		var count: Variant=Numeric.integer(matched.get_string(2))
		if count==null:continue
		seconds+=int(count)*int(units[matched.get_string(3)])
		# Reproduce Java signed-int addition/multiplication without promoting
		# an overflowing positive span into a different native entitlement.
		seconds=posmod(seconds+2147483648,4294967296)-2147483648
	return seconds
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if owner.rewards==null:return {"error":"core_reward_authority_required"}
	if kind=="SubscriptionCommand":return await subscription(f,kind,args,key)
	var mass:=kind=="MassGiftCommand";var index:=1 if mass else 2
	if args.size()<=index:return {"handled":false,"success":false,"unchanged":true}
	var base_id: Variant=Numeric.integer(args[index])
	if base_id==null or int(base_id)<=0:return await owner.unchanged(f,"commands.error.cmd_gift.not_a_number","Identificador de mueble no válido.")
	var ids: Array=[]
	if mass:
		for uid in owner.social.sessions.keys():
			if int(uid)>0 and owner.social.peer(int(uid))>0:ids.append(int(uid))
	else:
		var user: Dictionary=await owner.commands.find_user(args[1])
		if user.has("error"):return await owner.unchanged(f,"commands.error.cmd_gift.user_not_found","No se encontró ese usuario.",{"username":args[1]})
		ids.append(int(user.id))
	ids.sort()
	var begun: Dictionary=await owner.begin(f,kind,args,key,ids)
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var wrappers: Dictionary=await owner.database.query("SELECT g.item_id FROM gift_wrappers g JOIN items_base b ON b.id=g.item_id WHERE g.type='gift' ORDER BY g.id")
	if wrappers.has("error"):return await owner.abort()
	var available: Array=[]
	for row in wrappers.rows:
		if preload("res://furniture_resource_policy.gd").allowed_id(int(row.item_id)):available.append(int(row.item_id))
	if available.is_empty():return await owner.abort("core_gift_wrapper_unavailable")
	var message: String=" ".join(args.slice(index+1))+(" " if args.size()>index+1 else "");var gifts: Array=[]
	for uid in ids:
		var content: Dictionary=await owner.rewards.item(0,int(base_id))
		if content.has("error"):return await owner.abort(str(content.error))
		if not content.has("id"):return await owner.abort("core_gift_base_missing")
		var wrapped: Dictionary=await owner.rewards.item(int(uid),int(available[randi_range(0,available.size()-1)]))
		if wrapped.has("error"):return await owner.abort(str(wrapped.error))
		if not wrapped.has("id"):return await owner.abort("core_gift_wrapper_unavailable")
		var metadata: String=Text.java_cut("1\t%d\t0\t0\t0\t%s\t0\t0" % [int(content.id),message],1000)
		if (await owner.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND user_id=%d AND room_id=0" % [Mysql.sql_text(metadata),int(wrapped.id),int(uid)])).has("error"):return await owner.abort()
		gifts.append({"userId":int(uid),"itemId":int(wrapped.id),"contentId":int(content.id),"baseId":int(base_id)})
	var result: Dictionary=await owner.commit(f,kind,args,key,{"gifts":gifts,"count":gifts.size()})
	if result.has("error"):return result
	for gift in gifts:
		var peer: int=owner.social.peer(int(gift.userId))
		if peer>0:
			owner.commands.event.emit([peer],"inventory.refresh",{"userId":int(gift.userId)})
			owner.commands.event.emit([peer],"commands.gift",{"anonymous":true,"itemId":int(gift.itemId),"message":await owner.text("generic.gift.received.anonymous","Has recibido un regalo anónimo.")})
	return result
func subscription(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if args.size()<4:return await owner.unchanged(f)
	if args[2].to_upper()!="HABBO_CLUB":return await owner.unchanged(f,"commands.error.cmd_subscription.type_not_found","%subscription% no es una suscripción registrada.",{"subscription":args[2].to_upper()})
	var user: Dictionary=await owner.commands.find_user(args[1])
	if user.has("error"):return await owner.unchanged(f)
	var uid:=int(user.id);var action:=args[3].to_lower();var seconds:=duration(" ".join(args.slice(4))+" ")
	var adding:=action in ["add","+","a"];var removing:=action in ["remove","-","r"]
	if not adding and not removing:return await owner.unchanged(f)
	if (adding or args.size()>4) and seconds<1:return await owner.unchanged(f,"commands.error.cmd_subscription.invalid_params_time","Duración no válida: usa minutos, días o meses en inglés.")
	var begun: Dictionary=await owner.begin(f,kind,args,key,[uid])
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var now: int=owner.moderation.now();var changed: Dictionary
	if adding:
		changed=await owner.rewards.subscription(uid,"HABBO_CLUB",seconds,now)
		if changed.has("error"):return await owner.abort(str(changed.error))
	else:
		var subs: Dictionary=await owner.database.query("SELECT id,timestamp_start,duration FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>=%d ORDER BY id LIMIT 2 FOR UPDATE" % [uid,now])
		if subs.has("error"):return await owner.abort()
		if subs.rows.is_empty():await owner.database.rollback();return await owner.unchanged(f)
		if subs.rows.size()!=1:return await owner.abort("ambiguous_active_subscription")
		var row: Dictionary=subs.rows[0]
		if args.size()==4:seconds=int(row.timestamp_start)+int(row.duration)-now
		var next: int=int(row.duration)-seconds
		if next<-2147483648:return await owner.abort("subscription_duration_overflow")
		if (await owner.database.query("UPDATE users_subscriptions SET duration=%d WHERE id=%d AND user_id=%d" % [next,int(row.id),uid])).has("error"):return await owner.abort()
		changed={"type":"HABBO_CLUB","id":int(row.id),"duration":next,"removed":seconds}
	var result: Dictionary=await owner.commit(f,kind,args,key,{"userId":uid,"subscription":changed})
	if result.has("error"):return result
	if owner.progression!=null:await owner.progression.publish(uid,changed.get("club",{}).get("awards",[]))
	var peer: int=owner.social.peer(uid)
	if peer>0 and owner.club!=null:await owner.club.execute(uid,peer,"club.state",{})
	return result
