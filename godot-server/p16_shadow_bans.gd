extends RefCounted
## Original account/IP sanctions and chat scopes. No address is accepted from
## a command or returned to the client.
const Mysql = preload("res://mysql.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()

func _init(parent):registry_ref = weakref(parent)

static func expression() -> String:
	return "COALESCE(s.shadowban,'0')='1' OR EXISTS(SELECT 1 FROM shadowbans ban WHERE ban.ip=u.ip_current AND u.ip_current<>'')"

func status(uid: int) -> Dictionary:
	var found: Dictionary = await registry.database.query("SELECT (%s) AS shadowed FROM users u LEFT JOIN users_settings s ON s.user_id=u.id WHERE u.id=%d" % [expression(),uid])
	if found.has("error") or found.rows.size()!=1:return {"error":"database_unavailable"}
	return {"active":int(found.rows[0].shadowed)!=0}

func execute(frame: Dictionary,definition: Dictionary,args: PackedStringArray,nonce: String) -> Dictionary:
	var commands = registry.commands
	var kind := str(definition["class"])
	var text := "shadowban.cmd_unshadowban" if kind=="UnShadowBanCommand" else "shadowban.cmd_shadowban"
	if args.size()!=2:return {"handled":false,"unchanged":true}
	var found: Dictionary = await commands.find_user(args[1])
	if found.has("error"):return found
	var uid := int(found.id)
	var peer: int = commands.social.peer(uid)
	if peer<=0:return await commands.p10.unchanged(frame,text+".notfound","%user% no está conectado.",{"user":args[1]})
	var request: String = commands.p10.nonce(nonce)
	var stage: Dictionary = await registry.transactions.begin(frame,definition,args,request,[uid])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var target: Dictionary = await commands.moderation.account(uid)
	var source: Dictionary = await commands.moderation.account(int(frame.uid))
	if target.has("error") or source.has("error"):return await commands.p10.abort("account_unavailable")
	if int(target.rank)>int(source.rank):return await commands.p10.abort("moderation_rank_protected")
	var enabled := kind!="UnShadowBanCommand"
	var address := str(target.ip_current).strip_edges().to_lower()
	var settings: Dictionary = await registry.database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if settings.has("error") or settings.rows.size()!=1:return await commands.p10.abort("account_settings_unavailable")
	if kind=="IpShadowBanCommand" and not address.is_valid_ip_address():
		return await commands.p10.abort("moderation_address_unavailable")
	if not await commands.moderation.write("UPDATE users_settings SET shadowban='%d' WHERE id=%d" % [int(enabled),int(settings.rows[0].id)]):
		return await commands.p10.abort()
	if kind=="IpShadowBanCommand":
		var checked: Dictionary = await registry.database.query("SELECT user_id FROM shadowbans WHERE ip=%s FOR UPDATE" % Mysql.sql_text(address))
		if checked.has("error"):return await commands.p10.abort()
		if checked.rows.is_empty() and not await commands.moderation.write("INSERT INTO shadowbans(user_id,ip) VALUES(%d,%s)" % [uid,Mysql.sql_text(address)]):
			return await commands.p10.abort()
	elif not enabled:
		var where := "user_id=%d" % uid
		if address.is_valid_ip_address():where += " OR ip="+Mysql.sql_text(address)
		if not await commands.moderation.write("DELETE FROM shadowbans WHERE "+where):return await commands.p10.abort()
	if commands.social.peer(uid)!=peer:return await commands.p10.abort("command_target_not_online")
	var result: Dictionary = await registry.transactions.commit(frame,definition,stage,request,uid,{"targetId":uid,"active":enabled})
	if result.has("error"):return result
	var line: String = await commands.p10.text(text+".success","Se actualizó la moderación de %user%.",{"user":str(target.username)})
	if commands.p10.current(frame):commands.bank.whisper(int(frame.uid),int(frame.peer),int(frame.roomId),line,0)
	return result
