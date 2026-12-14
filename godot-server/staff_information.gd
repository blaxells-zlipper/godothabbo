extends RefCounted
## Called only after command permission and sorted account locks. No passwords,
## session keys or authentication secrets are loaded by the staff report.
const Mysql = preload("res://mysql.gd")
var commands;var database;var moderation;var rooms;var social
func _init(owner):commands = owner;database = owner.database;moderation = owner.moderation;rooms = owner.rooms;social = owner.social
static func date(stamp: int) -> String:return Time.get_datetime_string_from_unix_time(maxi(0,stamp+int(Time.get_time_zone_from_system().bias)*60)).replace("T"," ")
func load_user(uid: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT u.id,u.username,u.motto,u.rank,u.credits,u.account_created,u.last_online,u.ip_register,u.ip_current,p.rank_name,p.acc_hide_mail,p.acc_hide_ip,u.mail,s.achievement_score,s.daily_respect_points,s.daily_pet_respect_points,s.can_trade,s.perk_trade,s.block_following,s.block_friendrequests FROM users u LEFT JOIN permissions p ON p.id=u.rank LEFT JOIN users_settings s ON s.user_id=u.id WHERE u.id=%d ORDER BY s.id LIMIT 2" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size() != 1:return {"error":"account_settings_unavailable"}
	var user: Dictionary = found.rows[0];var online: bool = social.peer(uid) > 0
	var currencies: Dictionary = await database.query("SELECT type,amount FROM users_currency WHERE user_id=%d ORDER BY type" % uid)
	var bans: Dictionary = await database.query("SELECT b.id,b.type,b.timestamp,b.ban_expire,b.ban_reason,b.user_staff_id FROM bans b WHERE b.user_id=%d AND b.ban_expire>=%d AND b.type IN ('account','super') AND NOT EXISTS(SELECT 1 FROM world_native_ban_revocations n WHERE n.ban_id=b.id) ORDER BY b.timestamp,b.id LIMIT 1" % [uid,moderation.now()])
	var total: Dictionary = await database.query("SELECT COUNT(*) AS n FROM bans WHERE user_id=%d" % uid)
	var history: Dictionary = await database.query("SELECT timestamp,new_name FROM namechange_log WHERE user_id=%d ORDER BY timestamp DESC,new_name LIMIT 3" % uid)
	var config: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN ('hotel.trading.requires.perk','hotel.talenttrack.enabled')")
	if currencies.has("error") or bans.has("error") or total.has("error") or history.has("error") or config.has("error"):return {"error":"database_unavailable"}
	var settings := {}
	for row in config.rows:settings[str(row.key)] = str(row.value)
	var lines: Array[String] = ["%s (#%d)" % [str(user.username),uid],"Lema: "+str(user.motto).replace("<","[").replace(">","]"),"Rango: %s (%d)" % [str(user.rank_name),int(user.rank)],"Conectado: "+("Sí" if online else "No")]
	if str(user.acc_hide_mail) != "1":lines.append("Correo: "+str(user.mail))
	if str(user.acc_hide_ip) != "1":
		lines.append("IP de registro: "+str(user.ip_register))
		if online:lines.append("IP actual: "+str(user.ip_current))
	if online:lines.append("Puntos de logros: "+str(int(user.achievement_score) if user.achievement_score != null else 0))
	lines.append("Bloqueos totales: "+str(int(total.rows[0].n)));lines.append("Bloqueo vigente: "+("No" if bans.rows.is_empty() else "Sí"))
	for ban in bans.rows:lines.append("Bloqueo #%d · %s · Equipo #%d\n%s → %s\n%s" % [int(ban.id),str(ban.type),int(ban.user_staff_id),date(int(ban.timestamp)),date(int(ban.ban_expire)),str(ban.ban_reason)])
	lines.append("Créditos: "+str(int(user.credits)))
	for currency in currencies.rows:lines.append("Moneda %d: %d" % [int(currency.type),int(currency.amount)])
	if online:
		var member: Dictionary = rooms.runtime.membership.get(uid,{})
		lines.append("Sala: "+("-" if member.is_empty() else "%s (#%d)" % [str(rooms.runtime.rooms.get(int(member.room),{}).get("payload",{}).get("name","")),int(member.room)]))
		var trade := user.can_trade == null or str(user.can_trade) == "1"
		if settings.get("hotel.trading.requires.perk","0") == "1" and settings.get("hotel.talenttrack.enabled","0") == "1":trade = trade and (user.perk_trade == null or str(user.perk_trade) == "1")
		lines.append("Respetos disponibles: %d · Mascotas: %d" % [0 if user.daily_respect_points == null else int(user.daily_respect_points),0 if user.daily_pet_respect_points == null else int(user.daily_pet_respect_points)])
		lines.append("Puede comerciar: %s · Permite seguir: %s · Permite solicitudes: %s" % ["Sí" if trade else "No","Sí" if str(user.block_following) != "1" else "No","Sí" if str(user.block_friendrequests) != "1" else "No"])
	if not history.rows.is_empty():lines.append("Cambios de nombre recientes:")
	for row in history.rows:lines.append(date(int(row.timestamp))+" · "+str(row.new_name))
	if online:
		# Correct the original OR precedence which included the target itself.
		# An absent address is not proof that every blank-address account is a clone.
		var addresses: Array[String] = []
		if not str(user.ip_register).is_empty():addresses.append("ip_register="+Mysql.sql_text(str(user.ip_register)))
		if not str(user.ip_current).is_empty():addresses.append("ip_current="+Mysql.sql_text(str(user.ip_current)))
		var clones: Dictionary = {"rows":[]}
		if not addresses.is_empty():clones = await database.query("SELECT id,username,account_created,last_online FROM users WHERE id<>%d AND (%s) ORDER BY id DESC LIMIT 10" % [uid," OR ".join(addresses)])
		if clones.has("error"):return {"error":"database_unavailable"}
		clones.rows.sort_custom(func(a,b):return int(a.id) < int(b.id));lines.append("Otras cuentas (%d):" % clones.rows.size())
		for row in clones.rows:lines.append("%s (#%d) · Registro: %s · Último acceso: %s" % [str(row.username),int(row.id),date(int(row.account_created)),date(int(row.last_online))])
	return {"message":"\n".join(lines)}
