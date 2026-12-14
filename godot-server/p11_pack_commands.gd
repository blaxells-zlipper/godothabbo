extends RefCounted
## Original pack numbers are reloaded as a unit and granted in the recipient's transaction.
const Actors = preload("res://p10_actor_commands.gd")
const Rules = preload("res://room_furniture.gd")
const Policy = preload("res://furniture_resource_policy.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var definitions: Dictionary = {}
var loaded := false
var currency := 104

func _init(parent):registry_ref = weakref(parent)

func reload(guard: Callable) -> Dictionary:
	var rows: Dictionary = await registry.database.query("SELECT id,pack_number,gamerpoints,duckets,credits,diamonds,furni_ids,badge FROM packs ORDER BY pack_number,id")
	var option: Dictionary = await registry.database.query("SELECT value FROM emulator_settings WHERE `key`='packs.gamer_points.type' LIMIT 2")
	if rows.has("error") or option.has("error"):return {"error":"database_unavailable"}
	var staged := {}
	for row in rows.rows:staged[int(row.pack_number)] = row
	var amount_type := 104 if option.rows.is_empty() else int(option.rows[0].value)
	if amount_type<0 or option.rows.size()>1 or not option.rows.is_empty() and not Rules.java_integer(str(option.rows[0].value)):
		return {"error":"pack_currency_configuration_invalid"}
	if not guard.call():return {"error":"native_command_session_required"}
	definitions = staged;currency = amount_type;loaded = true
	return {"success":true,"packs":definitions.size()}

func execute(frame: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if str(definition["class"])=="UpdatePacksCommand":
		var refreshed := await reload(owner.p10.current.bind(frame))
		if not refreshed.has("error"):
			var line: String = await owner.p10.text("packs.cmd_update_packs.success","Se recargaron los paquetes de premios.")
			if owner.p10.current(frame):owner.bank.whisper(int(frame.uid),int(frame.peer),int(frame.roomId),line,34)
		return refreshed
	if args.size()!=3 or not Rules.java_integer(args[2]):return await owner.p10.unchanged(frame,"packs.cmd_give_pack.error","Indica el jugador y el número del paquete.")
	var actor := Actors.actor_named(frame.room,args[1])
	if actor.is_empty():return await owner.p10.unchanged(frame,"packs.cmd_give_pack.notfound","No se encontró a %name% en la sala.",{"name":args[1]})
	if not loaded:
		var initial := await reload(owner.p10.current.bind(frame))
		if initial.has("error"):return initial
	var uid := int(actor.id)
	var target: Dictionary = owner.p10.actors.target_frame(actor)
	var request: String = owner.p10.nonce(key)
	var stage: Dictionary = await registry.transactions.begin(frame,definition,args,request,[uid])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var pack: Dictionary = definitions.get(int(args[2]),{})
	if pack.is_empty():return await owner.p10.abort("plugin_pack_not_found")
	var rewards = owner.p10.rewards
	if rewards==null:return await owner.p10.abort("core_reward_authority_required")
	var result := {"pack":int(pack.pack_number),"targetId":uid,"items":[],"unavailableItems":[],"badges":[]}
	if int(pack.credits)>0 and (await rewards.credits(uid,int(pack.credits))).has("error"):return await owner.p10.abort()
	for value in [[5,pack.diamonds],[0,pack.duckets],[currency,pack.gamerpoints]]:
		if int(value[1])>0 and (await rewards.points(uid,int(value[0]),int(value[1]))).has("error"):return await owner.p10.abort()
	for id in str(pack.furni_ids).split(";",false):
		if not Rules.java_integer(id) or int(id)<=0:continue
		if not Policy.allowed_id(int(id)):
			result.unavailableItems.append(int(id));continue
		var item: Dictionary = await rewards.item(uid,int(id))
		if item.has("error"):return await owner.p10.abort(str(item.error))
		if item.has("id"):result.items.append(int(item.id))
		else:result.unavailableItems.append(int(id))
	var badge: Dictionary = await rewards.badge(uid,str(pack.badge))
	if badge.has("error"):return await owner.p10.abort(str(badge.error))
	if badge.get("granted",false):result.badges.append(str(badge.badge))
	if not owner.p10.actors.target_current(target,frame.room):return await owner.p10.abort("command_target_not_online")
	result = await registry.transactions.commit(frame,definition,stage,request,uid,result)
	if result.has("error"):return result
	await owner.p10.publish_wallet(uid)
	var target_peer: int = owner.social.peer(uid)
	if target_peer>0:
		owner.event.emit([target_peer],"inventory.refresh",{"userId":uid})
		for code in result.badges:owner.event.emit([target_peer],"profile.badges.changed",{"userId":uid,"badge":code})
		owner.notice(target_peer,await owner.p10.text("packs.cmd_give_pack.message","Recibiste un paquete de premios."))
	if owner.p10.current(frame):
		var line: String = await owner.p10.text("packs.cmd_give_pack.success","Paquete %number% entregado a %username%.",{"number":int(pack.pack_number),"username":str(actor.name)})
		owner.bank.whisper(int(frame.uid),int(frame.peer),int(frame.roomId),line,34)
	return result
