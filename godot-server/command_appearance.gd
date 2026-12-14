extends RefCounted
## Original Faceless/Mimic command behavior, with fresh original wardrobe and
## role checks. SQL and live appearance publish together after confirmation.
const Mysql = preload("res://mysql.gd")
const Clothing = preload("res://clothing_validation.gd")
const KINDS := ["FacelessCommand","MimicCommand"]
var commands;var rooms;var database;var moderation
var validator = Clothing.new()
func _init(owner):commands = owner;rooms = owner.rooms;database = owner.database;moderation = owner.moderation
static func faceless(figure: String) -> String:
	for part in Clothing.java_split(figure,"."):
		if not part.begins_with("hd"):continue
		var fields := Clothing.java_split(part,"-")
		if fields.size()<3 or fields[1] == "99999":return ""
		return figure.replace(part,"hd-99999-"+str(fields[2]))
	return ""
static func blacklisted(figure: String,forbidden: Dictionary) -> bool:
	for part in Clothing.java_split(figure,"."):
		var fields := Clothing.java_split(part,"-")
		if fields.size()<2:continue
		var id: Variant = Clothing.integer(fields[1])
		if id != null and forbidden.has(int(id)):return true
	return false
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func current(uid: int,peer: int,room: Dictionary,actor: Dictionary,target: Dictionary) -> bool:
	return commands.bank.current(uid,peer,int(room.id)) and is_same(rooms.runtime.rooms.get(int(room.id)),room) and is_same(room.actors.get(uid),actor) and is_same(room.actors.get(int(target.id)),target)
func role(uid: int) -> Dictionary:
	# Some original Permission string keys are absent from the installed schema;
	# hasPermission then returns false. Never interpolate an unvalidated column.
	var columns: Array[String] = []
	for key in ["acc_not_mimiced","acc_mimic_unredeemed"]:
		columns.append("p.`%s` AS `%s`" % [key,key] if commands.permission_columns.has(key) else "'0' AS `%s`" % key)
	var result: Dictionary = await database.query("SELECT %s FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % [",".join(columns),uid])
	if result.has("error"):return {"error":"database_unavailable"}
	return {"error":"account_unavailable"} if result.rows.is_empty() else result.rows[0]
func notice(uid: int,peer: int,room: int,key: String,name := "",gender := "M") -> void:
	var message: String = await commands.bank.text(key,"No se pudo copiar esa apariencia.")
	if message.contains("%gender_name%"):
		message = message.replace("%gender_name%",await commands.bank.text("gender.him" if gender == "M" else "gender.her",""))
	commands.bank.whisper(uid,peer,room,message.replace("%user%",name),1)
func execute(uid: int,peer: int,room_id: int,kind: String,args: PackedStringArray) -> Dictionary:
	var room: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if room.is_empty() or room.get("mutating",false):return {"error":"room_mutation_busy"}
	var actor: Dictionary = room.actors[uid];var target: Dictionary = actor
	if kind == "MimicCommand":
		target = {}
		if args.size() == 2:
			for candidate in room.actors.values():
				if str(candidate.name).nocasecmp_to(args[1]) == 0:target = candidate;break
		if target.is_empty():
			await notice(uid,peer,room_id,"commands.error.cmd_mimic.not_found");return {"success":true,"unchanged":true}
		if int(target.id) == uid:
			await notice(uid,peer,room_id,"commands.error.cmd_mimic.not_self");return {"success":true,"unchanged":true}
	room.mutating = true
	var result: Dictionary = await stage(uid,peer,room,actor,target,kind,args)
	room.mutating = false
	if result.has("error"):return result
	if result.has("notice"):
		await notice(uid,peer,room_id,str(result.notice),str(result.get("name","")),str(target.gender));result.erase("notice");return result
	if not result.has("figure"):return result
	if not current(uid,peer,room,actor,target):return {"error":"room_connection_closed"}
	actor.figure = str(result.figure);actor.gender = str(result.gender)
	rooms.runtime.emit_room(room_id,"rooms.figure",{"userId":uid,"figure":str(result.figure),"gender":str(result.gender)})
	if kind == "MimicCommand":await notice(uid,peer,room_id,"commands.succes.cmd_mimic.copied",args[1],str(target.gender))
	return result
func stage(uid: int,peer: int,room: Dictionary,actor: Dictionary,target: Dictionary,kind: String,args: PackedStringArray) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid]
	if int(target.id) != uid:ids.append(int(target.id));ids.sort()
	for id in ids:
		var account: Dictionary = await moderation.account(int(id),true,false)
		if account.has("error"):return await abort(str(account.error))
	var physical: Dictionary = await database.query("SELECT users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if physical.has("error"):return await abort()
	if physical.rows.is_empty():return await abort("room_not_found")
	if int(physical.rows[0].users)>0:return await abort("room_owned_by_legacy_service")
	var definition: Dictionary = commands.definitions.filter(func(row):return str(row["class"]) == kind)[0]
	var allowed: Dictionary = await commands.permission(uid,int(room.id),definition)
	if allowed.has("error"):return await abort(str(allowed.error))
	if not allowed.get("allowed",false):return await abort("command_permission_denied")
	var figure := str(target.figure);var gender := str(target.gender)
	if kind == "FacelessCommand":
		figure = faceless(figure)
		if figure.is_empty():await database.rollback();return {"success":false,"handled":false}
	else:
		var issuer := await role(uid);var other := await role(int(target.id))
		if issuer.has("error") or other.has("error"):return await abort()
		var denied := ""
		if str(other.get("acc_not_mimiced","0")) == "1" and str(issuer.get("acc_not_mimiced","0")) != "1":denied = "commands.error.cmd_mimic.blocked"
		if denied.is_empty() and str(other.get("acc_mimic_unredeemed","0")) != "1":
			var clothing: Dictionary = await database.query("SELECT c.setid FROM catalog_clothing c WHERE NOT EXISTS(SELECT 1 FROM users_clothing u WHERE u.user_id=%d AND u.clothing_id=c.id)" % uid)
			if clothing.has("error"):return await abort()
			var forbidden := {}
			for row in clothing.rows:
				for token in str(row.setid).split(","):
					var id: Variant = Clothing.integer(token)
					if id != null:forbidden[int(id)] = true
			if blacklisted(figure,forbidden):denied = "commands.error.cmd_mimic.forbidden_clothing"
		if not denied.is_empty():await database.rollback();return {"success":true,"unchanged":true,"notice":denied,"name":args[1]}
		var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.users.clothingvalidation.onmimic'")
		if settings.has("error"):return await abort()
		if not settings.rows.is_empty() and str(settings.rows[0].value) in ["1","true"]:
			var entitlements := await validator.account(uid,database,moderation.now())
			if entitlements.has("error"):return await abort()
			figure = validator.validate(figure,gender,int(entitlements.clubUntil)>moderation.now(),entitlements.owned)
	if (await database.query("UPDATE users SET look=%s,gender=%s WHERE id=%d" % [Mysql.sql_text(figure),Mysql.sql_text(gender),uid])).has("error"):return await abort()
	if not await moderation.audit(uid,int(target.id),0,"command."+kind," ".join(args)):return await abort()
	if not current(uid,peer,room,actor,target):return await abort("room_session_required")
	if (await database.commit()).has("error"):
		rooms.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	return {"success":true,"figure":figure,"gender":gender}
