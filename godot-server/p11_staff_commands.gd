extends RefCounted
const Actors = preload("res://p10_actor_commands.gd")
const Numeric = preload("res://clothing_validation.gd")
const Mysql = preload("res://mysql.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
func _init(parent):registry_ref = weakref(parent)

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var key: String = registry.commands.p10.nonce(request)
	match str(definition["class"]):
		"CataloguePageCommand":return await catalogue(f,definition,args,key)
		"PrivateLogsCommand":return await logs(f,definition,args)
		"RealKickCommand":return await kick(f,definition,args,key)
		"GameCommand":return await announce_room(f,definition,args,key)
	return {"error":"plugin_command_unavailable"}

func setting(name: String) -> Variant:
	var rows: Dictionary = await registry.database.query("SELECT value FROM emulator_settings WHERE `key`=%s LIMIT 2" % Mysql.sql_text(name))
	if rows.has("error") or rows.rows.size()!=1:return null
	return Numeric.integer(str(rows.rows[0].value))

func catalogue(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var parent: Variant = await setting("cata.parent_id")
	if parent==null:return await owner.p10.abort("catalog_page_configuration_invalid")
	if int(parent)>0:
		var exists: Dictionary = await registry.database.query("SELECT id FROM catalog_pages WHERE id=%d FOR UPDATE" % int(parent))
		if exists.has("error"):return await owner.p10.abort()
		if exists.rows.size()!=1:return await owner.p10.abort("catalog_page_parent_missing")
	# The installed schema has a manually assigned primary key. Lock the end
	# of that index and persist a real page ID within the command transaction.
	var tail: Dictionary = await registry.database.query("SELECT id FROM catalog_pages ORDER BY id DESC LIMIT 1 FOR UPDATE")
	if tail.has("error"):return await owner.p10.abort()
	var id := 1 if tail.rows.is_empty() else int(tail.rows[0].id)+1
	if id<=0 or id>2147483647:return await owner.p10.abort("catalog_page_identity_exhausted")
	var inserted: Dictionary = await registry.database.query("INSERT INTO catalog_pages(id,parent_id,caption,page_headline,page_text1,page_text2,page_text_details,page_text_teaser) VALUES(%d,%d,'New Page','',' ',' ',' ',' ')" % [id,int(parent)])
	if inserted.has("error"):return await owner.p10.abort()
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,0,{"pageId":id})
	if result.has("error"):return result
	var text: String = await owner.p10.text("cata.cmd_catapage.success","Se creó la página del catálogo.")
	if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),text,34)
	return result

func logs(f: Dictionary,definition: Dictionary,args: PackedStringArray) -> Dictionary:
	var owner = registry.commands
	if args.size()!=3:return await owner.p10.unchanged(f,"privatelogs.error","Indica los dos jugadores cuyos mensajes buscas.")
	var users: Array = []
	for name in args.slice(1):
		var found: Dictionary = await owner.find_user(name)
		if found.get("error")=="database_unavailable":return found
		if found.has("error"):return await owner.p10.unchanged(f,"privatelogs.user.not_found","No se encontró a %username%.",{"username":name})
		users.append(found)
	var limit: Variant = await setting("privatelogs.messages.amount")
	if limit==null or int(limit)<0 or int(limit)>1000:return {"error":"private_logs_configuration_invalid"}
	if (await registry.database.begin()).has("error"):return {"error":"database_unavailable"}
	var uid := int(f.uid)
	var source := int(users[0].id)
	var target := int(users[1].id)
	var account: Dictionary = await owner.moderation.account(uid,true)
	if account.has("error"):return await owner.p10.abort(str(account.error))
	var allowed: Dictionary = await owner.permission(uid,int(f.roomId),definition)
	if not allowed.get("allowed",false):return await owner.p10.abort(str(allowed.get("error","command_permission_denied")))
	var messages: Dictionary = await registry.database.query("SELECT user_from_id,message,timestamp FROM chatlogs_private WHERE (user_from_id=%d AND user_to_id=%d) OR (user_from_id=%d AND user_to_id=%d) ORDER BY timestamp DESC,id DESC LIMIT %d" % [source,target,target,source,int(limit)])
	if messages.has("error") or not await owner.moderation.audit(uid,source,int(f.roomId),"plugin.PrivateLogsCommand",str(target)):return await owner.p10.abort()
	if not owner.p10.current(f):return await owner.p10.abort("native_command_session_required")
	if (await registry.database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var lines: PackedStringArray = []
	for row in messages.rows:
		var stamp := Time.get_datetime_string_from_unix_time(int(row.timestamp),true)
		var sender := str(users[0 if int(row.user_from_id)==source else 1].username)
		lines.append("%s — %s\n%s" % [stamp,sender,str(row.message)])
	if lines.is_empty():lines.append(await owner.p10.text("privatelogs.no_messages","No hay mensajes privados entre estos jugadores."))
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	owner.notice(int(f.peer),"\n\n".join(lines))
	return {"success":true,"count":messages.rows.size()}

func kick(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size()<3:return await owner.p10.unchanged(f)
	var actor := Actors.actor_named(f.room,args[1])
	if actor.is_empty():return await owner.p10.unchanged(f,"kick.cmd_kicking.notfound","No se encontró a %user%.",{"user":args[1]})
	if not owner.moderation.kick_user.is_valid():return {"error":"room_kick_authority_required"}
	var target := int(actor.id)
	var target_frame: Dictionary = owner.p10.actors.target_frame(actor)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[target])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var row: Dictionary = await registry.database.query("SELECT owner_id FROM rooms WHERE id=%d FOR UPDATE" % int(f.roomId))
	var account: Dictionary = await owner.moderation.account(target,true)
	if row.has("error") or row.rows.size()!=1 or account.has("error"):return await owner.p10.abort()
	if str(account.get("acc_unkickable","0"))=="1" or int(row.rows[0].owner_id)==target:
		await registry.database.rollback()
		return await owner.p10.unchanged(f,"commands.error.cmd_kick.unkickable","%username% tiene permiso para permanecer en la sala.",{"username":str(actor.name)})
	if not owner.p10.actors.target_current(target_frame,f.room):return await owner.p10.abort("room_session_required")
	var progression = owner.p10.progression
	var award: Dictionary = {}
	if progression!=null and progression.enabled:
		award = await progression.awards.progress(int(f.uid),"SelfModKickSeen")
		if award.has("error"):return await owner.p10.abort(str(award.error))
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,target,{"userId":target,"ephemeral":true})
	if result.has("error"):return result
	if not owner.p10.current(f) or not owner.p10.actors.target_current(target_frame,f.room):return {"error":"room_session_required","committed":true}
	var peer := int(actor.peer)
	await owner.moderation.kick_user.call(target)
	if owner.social.peer(target)==peer:owner.notice(peer," ".join(args.slice(2)))
	if not award.is_empty():await progression.publish(int(f.uid),[award])
	return result

func announce_room(f: Dictionary,definition: Dictionary,args: PackedStringArray,key: String) -> Dictionary:
	var owner = registry.commands
	if args.size()<2:return {"success":false,"handled":false}
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var snapshots := {}
	var ids: PackedStringArray = []
	for uid in owner.social.sessions:
		var peer: int = owner.social.peer(int(uid))
		if peer<=0:continue
		snapshots[int(uid)] = peer
		ids.append(str(int(uid)))
	var recipients: Array = []
	if not ids.is_empty():
		var settings: Dictionary = await registry.database.query("SELECT u.id,s.block_alerts FROM users u JOIN users_settings s ON s.user_id=u.id WHERE u.id IN (%s) AND u.disabled='0'" % ",".join(ids))
		if settings.has("error"):return await owner.p10.abort()
		for row in settings.rows:
			if str(row.block_alerts)!="1" and owner.social.peer(int(row.id))==int(snapshots[int(row.id)]):recipients.append(int(snapshots[int(row.id)]))
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,0,{"roomId":int(f.roomId),"recipientCount":recipients.size()})
	if result.has("error") or not owner.p10.current(f):return result
	if not recipients.is_empty():owner.event.emit(recipients,"commands.room_game",{"roomId":int(f.roomId),"roomName":str(f.room.payload.get("name","")),"name":str(f.actor.name),"message":" ".join(args.slice(1))})
	return result
