extends RefCounted
## Persistent administrative account commands share the original rows, sorted
## account locks and the command's own freshly checked permission.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const KINDS := ["BanCommand","IPBanCommand","MachineBanCommand","SuperbanCommand","UnbanCommand","GiveRankCommand","AllowTradingCommand","DisconnectCommand","BlockAlertCommand"]
var commands;var moderation;var database;var rooms;var social
func _init(owner):commands = owner;moderation = owner.moderation;database = owner.database;rooms = owner.rooms;social = owner.social
func execute(uid: int,peer: int,room: int,issuer: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	var self_change := kind == "BlockAlertCommand"
	if not self_change and args.size() < 2:return {"error":"command_target_required"}
	var target: Dictionary = {"id":uid} if self_change else await commands.find_user(args[1])
	if target.has("error"):return target
	var target_id := int(target.id);var ids: Array = [uid]
	if target_id != uid:ids.append(target_id)
	if kind in ["IPBanCommand","MachineBanCommand","SuperbanCommand"]:
		for id in social.sessions:
			if not ids.has(int(id)):ids.append(int(id))
	ids.sort()
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var locked := {}
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true)
		if account.has("error"):return await moderation.abort(str(account.error))
		locked[int(id)] = account
	var definition: Dictionary = commands.definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await commands.permission(uid,room,definition)
	if allowed.has("error"):return await moderation.abort(str(allowed.error))
	if not allowed.get("allowed",false):return await moderation.abort("command_permission_denied")
	var user: Dictionary = locked[target_id];issuer = locked[uid]
	var disconnects: Array = [];var changed: Array = [target_id];var count := 0
	if kind == "BlockAlertCommand":
		var settings: Dictionary = await database.query("SELECT id,block_alerts FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
		if settings.has("error") or settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
		if not await moderation.write("UPDATE users_settings SET block_alerts=%s WHERE user_id=%d" % [Mysql.sql_text("0" if str(settings.rows[0].block_alerts) == "1" else "1"),uid]):return await moderation.abort()
	elif kind == "GiveRankCommand":
		if args.size() != 3:return await moderation.abort("invalid_command_rank")
		var rank: Dictionary = await database.query("SELECT id,rank_name FROM permissions WHERE %s LIMIT 1" % ("id=%d" % int(args[2]) if args[2].is_valid_int() else "rank_name="+Mysql.sql_text(args[2])))
		if rank.has("error"):return await moderation.abort()
		if rank.rows.is_empty():return await moderation.abort("command_rank_not_found")
		if int(rank.rows[0].id) > int(issuer.rank) or int(user.rank) > int(issuer.rank):return await moderation.abort("moderation_rank_protected")
		if not await moderation.write("UPDATE users SET `rank`=%d WHERE id=%d" % [int(rank.rows[0].id),target_id]):return await moderation.abort()
	elif kind == "AllowTradingCommand":
		if args.size() != 3:return await moderation.abort("invalid_command_trade_option")
		var text: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_texts WHERE `key` IN ('generic.yes','generic.no')")
		if text.has("error"):return await moderation.abort()
		var yes := "";var no := ""
		for row in text.rows:
			if str(row.key) == "generic.yes":yes = str(row.value)
			else:no = str(row.value)
		if args[2].nocasecmp_to(yes) != 0 and args[2].nocasecmp_to(no) != 0:return await moderation.abort("invalid_command_trade_option")
		var enabled := args[2].nocasecmp_to(yes) == 0
		var settings: Dictionary = await database.query("SELECT id FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % target_id)
		if settings.has("error") or settings.rows.size() != 1:return await moderation.abort("account_settings_unavailable")
		if not await moderation.write("UPDATE users_settings SET can_trade=%s,tradelock_amount=tradelock_amount+%d WHERE user_id=%d" % [Mysql.sql_text("1" if enabled else "0"),0 if enabled else 1,target_id]):return await moderation.abort()
	elif kind == "DisconnectCommand":
		if target_id == uid:return await moderation.abort("command_cannot_disconnect_self")
		if int(user.rank) > int(issuer.rank):return await moderation.abort("moderation_rank_protected")
		if social.peer(target_id) <= 0:return await moderation.abort("command_target_offline")
		disconnects.append(target_id)
	elif kind == "UnbanCommand":
		if int(user.rank) > int(issuer.rank):return await moderation.abort("moderation_rank_protected")
		var bans: Dictionary = await database.query("SELECT b.id FROM bans b WHERE b.user_id=%d AND NOT EXISTS(SELECT 1 FROM world_native_ban_revocations r WHERE r.ban_id=b.id) ORDER BY b.id FOR UPDATE" % target_id)
		if bans.has("error"):return await moderation.abort()
		if bans.rows.is_empty():return await moderation.abort("command_target_not_banned")
		for ban in bans.rows:
			if not await moderation.write("INSERT INTO world_native_ban_revocations(ban_id,actor_id,server_scope,created_at) VALUES(%d,%d,%s,%d)" % [int(ban.id),uid,Mysql.sql_text(rooms.scope),moderation.now()]) or not await moderation.write("UPDATE bans SET ban_expire=%d WHERE id=%d" % [moderation.now(),int(ban.id)]):return await moderation.abort()
			count += 1
	else:
		if target_id == uid:return await moderation.abort("command_cannot_ban_self")
		if int(user.rank) >= int(issuer.rank):return await moderation.abort("moderation_rank_protected")
		var duration := 315569260;var reason := " ".join(args.slice(2));var ban_type: String = {"BanCommand":"account","IPBanCommand":"ip","MachineBanCommand":"machine","SuperbanCommand":"super"}[kind]
		if kind == "BanCommand":
			if args.size() < 3 or not args[2].is_valid_int() or int(args[2]) < 600 or int(args[2]) > 2147483647-moderation.now():return await moderation.abort("invalid_command_ban_duration")
			duration = int(args[2]);reason = " ".join(args.slice(3))
		if Text.java_length(reason) > 200:return await moderation.abort("invalid_command_ban_reason")
		if ban_type in ["machine","super"] and str(user.machine_id).is_empty():ban_type = "ip"
		if ban_type in ["ip","super"] and str(user.ip_current).is_empty():ban_type = "account"
		var affected: Array = [target_id]
		if ban_type != "account":
			for id in locked:
				if int(id) == uid or affected.has(int(id)) or int(locked[id].rank) >= int(issuer.rank):continue
				var same_ip: bool = ban_type in ["ip","super"] and str(locked[id].ip_current) == str(user.ip_current)
				var same_machine: bool = ban_type in ["machine","super"] and str(locked[id].machine_id) == str(user.machine_id)
				if same_ip or same_machine:affected.append(int(id))
		for id in affected:
			var person: Dictionary = locked[int(id)]
			if not await moderation.write("INSERT INTO bans(user_id,ip,machine_id,user_staff_id,timestamp,ban_expire,ban_reason,type,cfh_topic) VALUES(%d,%s,%s,%d,%d,%d,%s,%s,-1)" % [int(id),Mysql.sql_text(person.ip_current),Mysql.sql_text(person.machine_id),uid,moderation.now(),mini(2147483647,moderation.now()+duration),Mysql.sql_text(reason),Mysql.sql_text(ban_type)]):return await moderation.abort()
			disconnects.append(int(id));count += 1
		changed = affected
	if not await moderation.audit(uid,target_id,0,"command."+kind,Text.java_cut(" ".join(args),500)):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_command_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	for id in changed:
		var receiver: int = social.peer(int(id))
		if receiver > 0:commands.event.emit([receiver],"account.changed",{"userId":int(id)})
	for id in disconnects:
		var receiver: int = social.peer(int(id))
		if receiver > 0:commands.event.emit([receiver],"moderation.disconnect",{"reason":"account_banned" if kind != "DisconnectCommand" else "moderator_disconnect"})
	return {"success":true,"affected":count,"userId":target_id}
