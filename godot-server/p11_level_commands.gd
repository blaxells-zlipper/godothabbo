extends RefCounted
## The command entry point uses the same authorized style state as the profile.
const Actors = preload("res://p10_actor_commands.gd")
const Experience = preload("res://wired_level_effect.gd")
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://clothing_validation.gd")
const RELOADS := {
	"UpdateRewardsCommand":{"text":"rewards","queries":["SELECT id,`level`,credits,diamonds,duckets,points_amount,points_type,item_ids,badge,ls_name_color_id,ls_prefix_id FROM ls_rewards ORDER BY id","SELECT id,`level`,credits,diamonds,duckets,points_amount,points_type,item_ids,badge,ls_name_color_id,ls_prefix_id FROM ls_rewards_pass ORDER BY id"]},
	"UpdateNameColorsCommand":{"text":"name_colors","queries":["SELECT id,name,type,color1,color2 FROM ls_name_colors ORDER BY id"]},
	"UpdatePrefixesCommand":{"text":"prefixes","queries":["SELECT id,name,prefix FROM ls_prefixes ORDER BY id"]},
}
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var profile_levels
var level_activity
func _init(parent):registry_ref = weakref(parent)

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var owner = registry.commands
	if profile_levels==null:return {"error":"level_system_authority_required"}
	var command := str(definition["class"])
	if RELOADS.has(command):return await reload_definitions(f,definition,args,request)
	if command in ["GiveExperienceCommand","MassExperienceCommand"]:return await award_experience(f,definition,args,request)
	var prefix := command.contains("Prefix")
	var style := "prefixId" if prefix else "colorId"
	var field := "prefix" if prefix else "name_color"
	var text_key := "ls.cmd_ls_"+field
	if command.begins_with("Give"):return await give(f,definition,args,request,prefix)
	if command in ["NameColorsCommand","PrefixesCommand"]:
		var tracked: Dictionary = await profile_levels.execute(int(f.uid),int(f.peer),"profile.level.state",{})
		if tracked.has("error"):return tracked
		if not tracked.get("active",false):return {"error":"level_system_not_enabled"}
		var label: String = await owner.p10.text(text_key+("es" if prefix else "s")+".success","Prefijos que tienes" if prefix else "Colores de nombre que tienes")
		var fallback := "prefix" if prefix else "namecolor"
		var configured: String = await owner.p10.text(text_key+".keys",fallback)
		var lines: PackedStringArray = [label]
		var choices: Array = tracked.get("choices",{}).get(style,[])
		for row in choices:lines.append(":%s %d = %s" % [configured.get_slice(";",0),int(row.id),str(row.name)])
		if not owner.p10.current(f):return {"error":"native_command_session_required"}
		owner.notice(int(f.peer),"\n".join(lines))
		return {"success":true,"choices":choices}
	var toggle := command=="ToggleLevelCommand"
	var params := {"toggleShowLevel":true}
	if not toggle:
		if args.size()!=2:return await owner.p10.unchanged(f)
		var id: Variant = Numeric.integer(args[1])
		if id==null or int(id)<0:return await owner.p10.unchanged(f,text_key+".error","El estilo no existe o no lo tienes.")
		params = {style:int(id)}
	var saved: Dictionary = await profile_levels.execute(int(f.uid),int(f.peer),"profile.level.save",params,owner.p10.current.bind(f),owner.p10.nonce(request))
	if saved.get("error","") in ["invalid_level_style","level_style_not_owned"]:return await owner.p10.unchanged(f,text_key+".error","El estilo no existe o no lo tienes.")
	if saved.has("error"):return saved
	var notice_key := "ls.cmd_ls_toggle_level.success."+("on" if saved.showLevel else "off") if toggle else text_key+".success"
	var message: String = await owner.p10.text(notice_key,"Actualizaste la forma en que aparece tu nombre.")
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),message,34)
	return {"success":true,"replayed":saved.get("replayed",false),"showLevel":bool(saved.showLevel),"prefixId":int(saved.prefixId),"colorId":int(saved.colorId)}

func award_experience(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var owner = registry.commands
	if level_activity==null or owner.p10.rewards==null:return {"error":"level_system_authority_required"}
	var mass: bool = definition["class"]=="MassExperienceCommand"
	var text_key := "ls.cmd_ls_"+("mass" if mass else "give")+"_experience"
	var amount: Variant = Numeric.integer(args[-1]) if args.size()==(2 if mass else 3) else null
	if amount==null or int(amount)<=0 or int(amount)>1000000:return await owner.p10.unchanged(f,text_key+".error","Indica una cantidad entre 1 y 1 000 000.")
	var targets := {}
	var target: Dictionary = {}
	if mass:
		for uid in owner.social.sessions:
			var peer: int = owner.social.peer(int(uid))
			if peer>0:targets[int(uid)] = peer
	else:
		target = Actors.actor_named(f.room,args[1])
		if target.is_empty():return await owner.p10.unchanged(f,text_key+".not_found","No se encontró a %user% en esta sala.",{"user":args[1]})
		targets[int(target.id)] = int(target.peer)
	var target_frame: Dictionary = owner.p10.actors.target_frame(target) if not mass else {}
	var key: String = owner.p10.nonce(request)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,targets.keys())
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	if not mass and not owner.p10.actors.target_current(target_frame,f.room):return await owner.p10.abort("room_session_required")
	var config: Dictionary = await registry.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('level.activated','level.experience','level.max','level.multiplier','level.as_currency.type')")
	if config.has("error"):return await owner.p10.abort()
	var settings := {}
	for row in config.rows:settings[str(row.key)] = str(row.value)
	var actual := {}
	var awards := {}
	for uid in targets:
		if owner.social.peer(int(uid))!=int(targets[uid]):continue
		var result := await Experience.stage_xp(registry.database,int(uid),int(amount),settings,owner.p10.rewards)
		if result.has("error"):return await owner.p10.abort(str(result.error))
		actual[uid] = targets[uid]
		if result.get("changed",false):awards[uid] = result
	if not mass and (actual.is_empty() or not owner.p10.actors.target_current(target_frame,f.room)):return await owner.p10.abort("room_session_required")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,0 if mass else int(target.id),{"targets":actual.size(),"awarded":awards.size(),"amount":int(amount)})
	if result.has("error"):return result
	var message: String = await owner.p10.text(text_key+".received","El equipo te entregó %experience% XP.",{"experience":int(amount)})
	for uid in actual:
		if owner.social.peer(int(uid))!=int(actual[uid]):continue
		if awards.has(uid):
			level_activity.publish(int(uid),awards[uid])
			await owner.p10.publish_wallet(int(uid))
		if owner.social.peer(int(uid))!=int(actual[uid]):continue
		var member: Dictionary = owner.rooms.runtime.membership.get(int(uid),{})
		if int(member.get("peer",0))==int(actual[uid]):owner.bank.whisper(int(uid),int(actual[uid]),int(member.room),message,34)
		else:owner.notice(int(actual[uid]),message)
	var notice: String = await owner.p10.text(text_key+".success","Enviaste %experience% XP a los jugadores conectados." if mass else "Enviaste %experience% XP a %user%.",{"experience":int(amount),"user":str(target.get("name",""))})
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),notice,34)
	return result

func reload_definitions(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var owner = registry.commands
	var kind: Dictionary = RELOADS[definition["class"]]
	var key: String = owner.p10.nonce(request)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var count := 0
	# All consumers read the original tables on demand. Validate the read and
	# invalidate live client views once the audited operation has committed.
	for query in kind.queries:
		var rows: Dictionary = await registry.database.query(query)
		if rows.has("error"):return await owner.p10.abort()
		count += rows.rows.size()
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,0,{"definitions":count,"collection":str(kind.text)})
	if result.has("error"):return result
	var peers: Array = []
	for uid in owner.social.sessions:
		var peer: int = owner.social.peer(int(uid))
		if peer>0:peers.append(peer)
	owner.event.emit(peers,"profile.level.definitions",{"collection":str(kind.text)})
	var message: String = await owner.p10.text("ls.cmd_update_ls_"+str(kind.text)+".success","Se actualizaron las definiciones de LevelSystem.")
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),message,34)
	return result

func give(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String,prefix: bool) -> Dictionary:
	var owner = registry.commands
	var text_key := "ls.cmd_ls_give_"+("prefix" if prefix else "name_color")
	var id: Variant = Numeric.integer(args[2]) if args.size()==3 else null
	if id==null or int(id)<=0 or int(id)>100000000:return await owner.p10.unchanged(f,text_key+".error","Indica un jugador y un estilo válido.")
	var target := Actors.actor_named(f.room,args[1])
	if target.is_empty():return await owner.p10.unchanged(f,text_key+".not_found","No se encontró a %user% en esta sala.",{"user":args[1]})
	var target_frame: Dictionary = owner.p10.actors.target_frame(target)
	key = owner.p10.nonce(key)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[int(target.id)])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	if not owner.p10.actors.target_current(target_frame,f.room):return await owner.p10.abort("room_session_required")
	var storage: String = "ls_prefixes" if prefix else "ls_name_colors"
	var column: String = "prefix_id" if prefix else "name_color_id"
	var existing: Dictionary = await registry.database.query("SELECT id FROM `%s` WHERE id=%d LIMIT 1" % [storage,int(id)])
	if existing.has("error"):return await owner.p10.abort()
	if existing.rows.size()!=1:
		await registry.database.rollback()
		return await owner.p10.unchanged(f,text_key+".error","El estilo indicado no existe.")
	storage += "_owned"
	var uid := int(target.id)
	var timestamp: int = owner.moderation.now()
	var owned: Dictionary = await registry.database.query("SELECT 1 FROM `%s` WHERE user_id=%d AND `%s`=%d LIMIT 1 FOR UPDATE" % [storage,uid,column,int(id)])
	if owned.has("error"):return await owner.p10.abort()
	var granted: bool = owned.rows.is_empty()
	if granted and (await registry.database.query("INSERT INTO `%s`(user_id,`%s`,`timestamp`) VALUES(%d,%d,%d)" % [storage,column,uid,int(id),timestamp])).has("error"):return await owner.p10.abort()
	if not owner.p10.actors.target_current(target_frame,f.room):return await owner.p10.abort("room_session_required")
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,uid,{"userId":uid,"styleId":int(id),"granted":granted})
	if result.has("error"):return result
	var values := {"user":str(target.name),"id":int(id)}
	var message: String = await owner.p10.text(text_key+".success","Entregaste el estilo %id% a %user%.",values)
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),message,34)
	if result.granted:
		var notice: String = await owner.p10.text(text_key+".received","Recibiste un nuevo estilo de nombre.")
		if owner.p10.actors.target_current(target_frame,f.room):owner.bank.whisper(uid,int(target.peer),int(f.roomId),notice,34)
	return result
