extends RefCounted
## Session-only group whispers and original room invitations. Mention
## preferences use the existing users_settings field and a command receipt.
const Mysql = preload("res://mysql.gd")
const Receipt = preload("res://native_receipts.gd")
const Text = preload("res://room_text.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
var receipts
var whispers := {}
var cooldowns := {}

func _init(parent):
	registry_ref = weakref(parent);receipts = Receipt.new(parent.database)

func peer_closed(uid: int,peer: int) -> void:
	if int(whispers.get(uid,{}).get("peer",0))==peer:whispers.erase(uid)
	if int(cooldowns.get(uid,{}).get("peer",0))==peer:cooldowns.erase(uid)
	if registry!=null:registry.economy.peer_closed(uid,peer)

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray,request := "") -> Dictionary:
	match str(definition["class"]):
		"InviteCommand":return await invite(f,args)
		"DisableMentionsCommand":return await toggle_mentions(f,definition,request)
		"EnableModAlertCommand","DisableModAlertCommand":return await change_mod_alert(f,definition,args,request)
		"MentionsCommand":
			registry.commands.event.emit([int(f.peer)],"commands.mentions_open",{})
			return {"success":true}
		"GroupWhisperCommand":return await group_whisper(f,args)
		"AddWhisperCommand","DelWhisperCommand":return await change_whispers(f,args,definition["class"]=="AddWhisperCommand")
	return {"error":"plugin_command_unavailable"}

func change_mod_alert(f: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	var owner = registry.commands
	var key: String = owner.p10.nonce(request)
	var stage: Dictionary = await registry.transactions.begin(f,definition,args,key,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var uid := int(f.uid)
	var enabled: bool = definition["class"]=="EnableModAlertCommand"
	var settings: Dictionary = await registry.database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if settings.has("error"):return await owner.p10.abort()
	if settings.rows.size()!=1:return await owner.p10.abort("account_settings_unavailable")
	if (await registry.database.query("UPDATE users_settings SET mod_bubble='%d' WHERE id=%d AND user_id=%d" % [int(enabled),int(settings.rows[0].id),uid])).has("error"):return await owner.p10.abort()
	var result: Dictionary = await registry.transactions.commit(f,definition,stage,key,uid,{"modAlerts":enabled})
	if result.has("error"):return result
	var message_key := "modtag.cmd_%s_mod_alert.message" % ("enable" if enabled else "disable")
	var message: String = await owner.p10.text(message_key,"Avisos de moderación activados." if enabled else "Avisos de moderación desactivados.")
	if owner.p10.current(f):owner.bank.whisper(uid,int(f.peer),int(f.roomId),message)
	return result

func invite(f: Dictionary,args: PackedStringArray) -> Dictionary:
	if args.size()<2:return {"success":true,"unchanged":true}
	var owner = registry.commands
	var message := " ".join(args.slice(1))+" "
	if Text.java_length(message)>255:return {"error":"invalid_room_invitation"}
	var peers: Array = []
	for uid in owner.social.sessions:
		if int(uid)!=int(f.uid) and owner.social.peer(int(uid))>0:peers.append(str(int(uid)))
	if peers.is_empty():return {"success":true,"invitations":0}
	var result: Dictionary = await owner.database.query("SELECT DISTINCT user_two_id FROM messenger_friendships WHERE user_one_id=%d AND user_two_id IN (%s) ORDER BY user_two_id" % [int(f.uid),",".join(peers)])
	if result.has("error"):return {"error":"database_unavailable"}
	var sent := 0
	for offset in range(0,result.rows.size(),100):
		if not owner.p10.current(f):return {"error":"native_command_session_required"}
		var users: Array = result.rows.slice(offset,offset+100).map(func(row):return int(row.user_two_id))
		var batch: Dictionary = await owner.social.execute(int(f.uid),int(f.peer),"friends.invite",{"users":users,"message":message})
		if batch.has("error"):return batch
		sent += int(batch.delivered)
	return {"success":true,"invitations":sent}

func targets(f: Dictionary) -> Array:
	var uid := int(f.uid);var entry: Dictionary = whispers.get(uid,{})
	if int(entry.get("peer",0))!=int(f.peer):
		entry = {"peer":int(f.peer),"users":[]};whispers[uid] = entry
	return entry.users

func change_whispers(f: Dictionary,args: PackedStringArray,adding: bool) -> Dictionary:
	var owner = registry.commands
	var prefix := "group.cmd_addwhisper" if adding else "group.cmd_delwhisper"
	var suffix := ".parameters"
	var fallback := "Indica el nombre de un jugador."
	var requested := args[1] if args.size()==2 else ""
	var uid := 0
	if args.size()==2:
		var account: Dictionary = await owner.find_user(requested)
		if account.get("error")=="database_unavailable":return account
		uid = int(account.get("id",0))
		suffix = ".success" if uid>0 else ".not_found"
		fallback = ("%user% se añadió al grupo de susurros." if adding else "%user% salió del grupo de susurros.") if uid>0 else "No se encontró a %user%."
	var line: String = await owner.p10.text(prefix+suffix,fallback,{"user":requested})
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	var list := targets(f)
	if uid>0:
		if adding and not list.has(uid):
			if list.size()>=1000:return {"error":"group_whisper_capacity"}
			list.append(uid)
		elif not adding:list.erase(uid)
	owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line)
	return {"success":true,"count":list.size()}

func group_whisper(f: Dictionary,args: PackedStringArray) -> Dictionary:
	if args.size()<2:return {"success":true,"unchanged":true}
	var owner = registry.commands
	var recipients := targets(f).duplicate()
	if recipients.is_empty():
		var line: String = await owner.p10.text("group.cmd_groupwhisper.empty","Añade primero a alguien al grupo de susurros.")
		if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line,34)
		return {"success":true,"unchanged":true}
	if owner.p10.chat==null:return {"error":"core_chat_authority_required"}
	var result: Dictionary = await owner.p10.chat.execute(int(f.uid),int(f.peer),{"kind":"whisper","message":" ".join(args.slice(1))+" "},true,false,recipients)
	return result if result.has("error") else {"success":true,"whispered":bool(result.get("delivered",false))}

func toggle_mentions(f: Dictionary,definition: Dictionary,request: String) -> Dictionary:
	var owner = registry.commands
	var key: String = owner.p10.nonce(request)
	if not Receipt.valid(key):return {"error":"invalid_operation_request"}
	var uid := int(f.uid);var rid := int(f.roomId)
	var database = owner.database
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var account: Dictionary = await owner.moderation.account(uid,true)
	if account.has("error"):return await owner.p10.abort(str(account.error))
	var allowed: Dictionary = await owner.permission(uid,rid,definition)
	if not allowed.get("allowed",false):return await owner.p10.abort(str(allowed.get("error","command_permission_denied")))
	var identity := {"command":str(definition.qualified_class)}
	var previous: Dictionary = await receipts.lookup(uid,key,"plugin-mentions",identity)
	if previous.has("error"):return await owner.p10.abort(str(previous.error))
	if previous.has("receipt"):
		await database.rollback()
		return previous.receipt
	var existing: Dictionary = await database.query("SELECT id,mentions_enabled FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if existing.has("error"):return await owner.p10.abort()
	if existing.rows.size()!=1:return await owner.p10.abort("account_settings_unavailable")
	var row: Dictionary = existing.rows[0]
	var enabled := str(row.mentions_enabled)!="1"
	if (await database.query("UPDATE users_settings SET mentions_enabled='%d' WHERE id=%d AND user_id=%d" % [int(enabled),int(row.id),uid])).has("error"):return await owner.p10.abort()
	var result := {"success":true,"mentions":enabled}
	if (await receipts.save(uid,key,"plugin-mentions",identity,result)).has("error") or not await owner.moderation.audit(uid,0,rid,"plugin.DisableMentionsCommand","mentions="+str(int(enabled))):return await owner.p10.abort()
	if not owner.p10.current(f):return await owner.p10.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain","request":key}
	var line: String = await owner.p10.text("usersettings.cmd_disablementions.%s.success" % ("on" if enabled else "off"),"Menciones activadas." if enabled else "Menciones desactivadas.")
	if owner.p10.current(f):owner.bank.whisper(uid,int(f.peer),rid,line)
	return result

static func mentioned_names(message: String) -> Array:
	var names: Array = []
	for token in message.split(" ",false):
		if not token.begins_with("@"):continue
		var name := token.get_slice("@",1)
		if name.is_empty() or Text.java_length(name)>25:continue
		if not names.any(func(old):return str(old).nocasecmp_to(name)==0):names.append(name)
	return names

func notify_mentions(uid: int,peer: int,rid: int,message: String) -> void:
	var names := mentioned_names(message)
	var mod_tag := message.contains("@mod")
	if names.is_empty() and not mod_tag:return
	var owner = registry.commands
	var frame: Dictionary = owner.p10.frame(uid,peer,rid)
	if frame.has("error"):return
	if mod_tag:await notify_mods(frame)
	if names.is_empty() or not owner.p10.current(frame):return
	var database = owner.database
	var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='tagging.cooldown.seconds' LIMIT 1")
	if settings.has("error"):return
	var seconds := 30 if settings.rows.is_empty() else maxi(0,int(settings.rows[0].value))
	var previous: Dictionary = cooldowns.get(uid,{})
	var now: int = owner.moderation.now()
	if int(previous.get("peer",0))==peer and now-int(previous.at)<=seconds:
		var line: String = await owner.p10.text("usersettings.cmd_disablementions.time","Espera %seconds% segundos para volver a mencionar.",{"seconds":maxi(0,seconds-(now-int(previous.at)))})
		if owner.p10.current(frame):owner.bank.whisper(uid,peer,rid,line,34)
		return
	var quoted: Array[String] = []
	for name in names:quoted.append(Mysql.sql_text(str(name)))
	var people: Dictionary = await database.query("SELECT u.id,u.username,s.mentions_enabled FROM users u JOIN users_settings s ON s.user_id=u.id WHERE u.disabled='0' AND u.online='0' AND u.username IN (%s) ORDER BY u.id LIMIT 201" % ",".join(quoted))
	if people.has("error") or not owner.p10.current(frame):return
	var tagged := false
	var seen := {}
	for row in people.rows:
		var id := int(row.id);var target: int = owner.social.peer(id)
		if seen.has(id) or id==uid or target<=0:continue
		seen[id] = true;tagged = true
		if str(row.mentions_enabled)!="1":continue
		if not owner.rooms.runtime.membership.has(id):continue
		owner.event.emit([target],"commands.mention",{"userId":uid,"name":str(frame.actor.name),"message":message,"roomId":rid,"timestamp":now})
	if tagged:cooldowns[uid] = {"peer":peer,"at":now}

func notify_mods(frame: Dictionary) -> void:
	var owner = registry.commands
	var ids: PackedStringArray = []
	var snapshot := {}
	for uid in owner.social.sessions:
		var peer: int = owner.social.peer(int(uid))
		if peer<=0:continue
		ids.append(str(int(uid)));snapshot[int(uid)] = peer
	if ids.is_empty():return
	var staff: Dictionary = await registry.database.query("SELECT DISTINCT u.id FROM users u JOIN permissions p ON p.id=u.rank JOIN users_settings s ON s.user_id=u.id WHERE u.id IN (%s) AND u.disabled='0' AND u.online='0' AND p.acc_mod_alert='1' AND s.mod_bubble='1' ORDER BY u.id" % ",".join(ids))
	if staff.has("error"):return
	var message: String = await owner.p10.text("modtag.message","%username% pide ayuda del equipo.",{"username":str(frame.actor.name)})
	var confirmation: String = await owner.p10.text("modtag.success","Avisaste al equipo de moderación.")
	if not owner.p10.current(frame):return
	var recipients: Array = []
	for row in staff.rows:
		var uid := int(row.id)
		if owner.social.peer(uid)==int(snapshot[uid]):recipients.append(int(snapshot[uid]))
	if not recipients.is_empty():owner.event.emit(recipients,"commands.mod_tag",{"targetRoomId":int(frame.roomId),"message":message})
	owner.bank.whisper(int(frame.uid),int(frame.peer),int(frame.roomId),confirmation)
