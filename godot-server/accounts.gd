extends RefCounted
## Account authority uses the original users/security/code tables. Every
## credential mutation rechecks the verified hash and cookie under row lock.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://account_rules.gd")
const Totp = preload("res://totp.gd")
var auth
var database
var enabled := false
var smtp: Dictionary
var pending: Dictionary = {}
var mail_factory: Callable
var storage_ready := false
var inflight: Dictionary = {}
func peer_closed(peer: int) -> void:pending.erase(peer);inflight.erase(peer)
func has_grace(peer: int) -> bool:return int(inflight.get(peer,0)) > now()
func _init(authentication, allow := false, mail_settings: Dictionary = {}):
	auth = authentication;database = auth.database;enabled = allow;smtp = mail_settings
	mail_factory = func():return preload("res://native_mail.gd").new(auth.tree,smtp)
func abort(error := "database_unavailable") -> Dictionary:return await auth.abort(error)
func write(sql: String) -> bool:return await auth.write(sql)
func now() -> int:return int(auth.unix_seconds.call())
func hash_password(value: String) -> String:
	if auth.verifier == null or not auth.verifier.has_method("hash_bcrypt"):return ""
	var bytes := value.to_utf8_buffer();var salt := Crypto.new().generate_random_bytes(16);var result := [""]
	var task := WorkerThreadPool.add_task(func():result[0] = auth.verifier.hash_bcrypt(bytes,salt,10))
	while not WorkerThreadPool.is_task_completed(task):await auth.tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task);bytes.fill(0);salt.fill(0);return str(result[0])
func execute(peer: int, method: String, params: Dictionary, address: String) -> Dictionary:
	inflight[peer] = now()+40
	var result := await perform(peer,method,params,address)
	inflight.erase(peer);return result
func perform(peer: int, method: String, params: Dictionary, address: String) -> Dictionary:
	# Extract sensitive values before any return; they never enter response caches.
	var fields := params.duplicate();params.clear()
	if not enabled or not auth.enabled:return {"error":"native_account_management_not_enabled"}
	if not storage_ready:
		var storage: Dictionary = await database.query("SELECT TABLE_NAME,ENGINE FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','users_settings','habboworld_users','users_currency','users_subscriptions','habboworld_cityclub','habboworld_code','bans')")
		storage_ready = not storage.has("error") and storage.rows.size() == 8 and storage.rows.all(func(row):return str(row.ENGINE).to_lower() == "innodb")
		if not storage_ready:return {"error":"account_storage_pending"}
	if auth.limited("account:"+method,address):return {"error":"account_rate_limited"}
	if method in ["auth.register","auth.recover.request","auth.recover.complete"]:
		if auth.sessions.has(peer) and auth.sessions[peer].stage == "active":return {"error":"already_authenticated"}
		match method:
			"auth.register":return await register(peer,fields,address)
			"auth.recover.request":return await recover_request(fields)
			"auth.recover.complete":return await recover_complete(fields)
	var valid: Dictionary = await auth.validate(peer)
	if valid.has("error"):return valid
	if method == "account.status":
		var result: Dictionary = await database.query("SELECT u.username,u.mail,u.mail_verified,h.`2fa_enabled` AS twoFactor FROM users u JOIN habboworld_users h ON h.user_id=u.id WHERE u.id=%d" % int(auth.sessions[peer].uid))
		return {"error":"database_unavailable"} if result.has("error") or result.rows.size() != 1 else {"backend":"godot","account":result.rows[0]}
	if method == "account.two-factor.begin":
		var alphabet := "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";var secret := ""
		for byte in Crypto.new().generate_random_bytes(16):secret += alphabet.substr(byte&31,1)
		pending[peer] = {"secret":secret,"expires":now()+180,"stamp":auth.sessions[peer].stamp}
		return {"secret":secret,"expiresIn":180}
	if method not in ["account.password","account.email","account.two-factor.enable","account.two-factor.disable","account.deactivate","account.logout"]:return {"error":"unknown_account_method"}
	return await change(peer,method,fields)
func register(peer: int, fields: Dictionary, address: String) -> Dictionary:
	var name: String = auth.php_trim(str(fields.get("username","")));var gender: String = auth.php_trim(str(fields.get("gender",""))).to_upper();var password := str(fields.get("password",""))
	if not Rules.username(name):return {"error":"invalid_username"}
	if not Rules.registration_password(fields.get("password")):return {"error":"invalid_registration_password"}
	if password != fields.get("confirmation"):return {"error":"password_confirmation_mismatch"}
	if gender not in ["M","F"]:return {"error":"invalid_gender"}
	var encoded := await hash_password(password)
	if encoded.is_empty():return {"error":"password_hash_unavailable"}
	if not auth.peer_alive.call(peer):return {"error":"session_closed"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var existing: Dictionary = await database.query("SELECT id FROM users WHERE username=%s FOR UPDATE" % Mysql.sql_text(name))
	if existing.has("error"):return await abort()
	if not existing.rows.is_empty():return await abort("username_exists")
	var inserted: Dictionary = await database.query("INSERT INTO users(username,password,gender,look,motto,account_created,last_online,ip_current,ip_register,credits,`rank`,disabled) VALUES(%s,%s,%s,%s,%s,%d,%d,%s,%s,1000000,1,0)" % [Mysql.sql_text(name),Mysql.sql_text(encoded),Mysql.sql_text(gender),Mysql.sql_text(Rules.look(gender)),Mysql.sql_text("¡Hola, soy nuevo en el hotel!"),now(),now(),Mysql.sql_text(address),Mysql.sql_text(address)])
	if inserted.has("error"):return await abort("registration_conflict")
	var uid := int(inserted.insert_id)
	if not await write("INSERT INTO users_settings(user_id) VALUES(%d)" % uid):return await abort()
	for sql in ["INSERT INTO users_currency(user_id,type,amount) VALUES(%d,5,5000),(%d,0,10000),(%d,720,0)" % [uid,uid,uid],"INSERT INTO users_subscriptions(user_id,subscription_type,timestamp_start,duration,active) VALUES(%d,'HABBO_CLUB',%d,2147483647,1)" % [uid,now()],"INSERT INTO habboworld_cityclub(user_id,created_at,expire_at) VALUES(%d,%d,2147483647)" % [uid,now()],"INSERT INTO habboworld_users(user_id,user_cookie,`2fa_enabled`) VALUES(%d,%s,0)" % [uid,Mysql.sql_text(Crypto.new().generate_random_bytes(16).hex_encode())]]:
		if not await write(sql):return await abort()
	if not auth.peer_alive.call(peer):return await abort("session_closed")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return await auth.login(peer,{"username":name,"password":password},address)
func change(peer: int, method: String, fields: Dictionary) -> Dictionary:
	var context: Dictionary = auth.sessions[peer].duplicate();var uid := int(context.uid)
	var user: Dictionary = await auth.account(uid)
	if user.has("error"):return user
	var encoded := str(user.password);var fresh_hash := ""
	if method != "account.logout":
		if not fields.get("password") is String or str(fields.password).to_utf8_buffer().size() > 4096:return {"error":"invalid_password"}
		if await auth.verify_password(str(fields.password).to_utf8_buffer(),encoded) != 1:return {"error":"invalid_password"}
	if method == "account.password":
		if not Rules.password(fields.get("newPassword")):return {"error":"invalid_new_password"}
		if fields.newPassword != fields.get("confirmation"):return {"error":"password_confirmation_mismatch"}
		fresh_hash = await hash_password(str(fields.newPassword))
		if fresh_hash.is_empty():return {"error":"password_hash_unavailable"}
	if method == "account.email" and not Rules.email(auth.php_trim(str(fields.get("email","")))):return {"error":"invalid_email"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	user = await auth.account(uid,true)
	if user.has("error"):return await abort(str(user.error))
	if str(user.password) != encoded:return await abort("credentials_changed")
	if str(user.online) != "0" or str(user.disabled) != "0":return await abort("account_unavailable")
	var ban: Dictionary = await auth.banned(user,str(context.address))
	if ban.has("error"):return await abort(str(ban.error))
	var settings: Dictionary = await auth.web_settings(uid,true)
	if settings.has("error") or settings.get("missing",false):return await abort("account_unavailable")
	if str(settings.user_cookie) != str(context.stamp) or not auth.peer_alive.call(peer) or not auth.sessions.has(peer) or str(auth.sessions[peer].stamp) != str(context.stamp):return await abort("session_replaced")
	if int(settings.enabled) == 1 and not context.two_factor:return await abort("session_replaced")
	if method in ["account.two-factor.disable","account.deactivate"] and int(settings.enabled) == 1 and not Totp.verify(str(settings.code_2fa),str(fields.get("code","")),now()):return await abort("invalid_two_factor_code")
	match method:
		"account.password":
			if not await write("UPDATE users SET password=%s WHERE id=%d" % [Mysql.sql_text(fresh_hash),uid]):return await abort()
		"account.email":
			var email: String = auth.php_trim(str(fields.email));var taken: Dictionary = await database.query("SELECT id FROM users WHERE mail=%s AND id<>%d LIMIT 1 FOR UPDATE" % [Mysql.sql_text(email),uid])
			if taken.has("error"):return await abort()
			if not taken.rows.is_empty():return await abort("email_exists")
			if not await write("UPDATE users SET mail=%s,mail_verified=1 WHERE id=%d" % [Mysql.sql_text(email),uid]):return await abort()
		"account.two-factor.enable":
			if int(settings.enabled) == 1:return await abort("two_factor_already_enabled")
			var challenge: Dictionary = pending.get(peer,{})
			if challenge.is_empty() or int(challenge.expires) <= now() or str(challenge.stamp) != str(context.stamp):return await abort("two_factor_setup_expired")
			if not Totp.verify(str(challenge.secret),str(fields.get("code","")),now()):return await abort("invalid_two_factor_code")
			# The installed backup field is write-only; it is never a login bypass.
			if not await write("UPDATE habboworld_users SET `2fa_enabled`=1,code_2fa=%s,code_2fa_backup=NULL,user_2fa='1' WHERE user_id=%d" % [Mysql.sql_text(str(challenge.secret)),uid]):return await abort()
		"account.two-factor.disable":
			if not await write("UPDATE habboworld_users SET `2fa_enabled`=0,code_2fa=NULL,code_2fa_backup=NULL,user_2fa='0' WHERE user_id=%d" % uid):return await abort()
		"account.deactivate":
			# Fix the installed action's undefined target ID: only this account.
			if not await write("UPDATE users SET disabled=1 WHERE id=%d" % uid):return await abort()
	var stamp := Crypto.new().generate_random_bytes(16).hex_encode()
	if not await write("UPDATE habboworld_users SET user_cookie=%s WHERE user_id=%d" % [Mysql.sql_text(stamp),uid]):return await abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	pending.erase(peer)
	var ended := method in ["account.logout","account.deactivate"]
	if ended:auth.sessions.erase(peer)
	elif auth.sessions.has(peer) and str(auth.sessions[peer].stamp) == str(context.stamp):
		auth.sessions[peer].stamp = stamp
		if method == "account.two-factor.enable":auth.sessions[peer].two_factor = true
		if method == "account.two-factor.disable":auth.sessions[peer].two_factor = false
	return {"backend":"godot","success":true,"sessionEnded":ended}
func recover_request(fields: Dictionary) -> Dictionary:
	var email: String = auth.php_trim(str(fields.get("email","")))
	if not Rules.email(email):return {"error":"invalid_email"}
	if smtp.is_empty():return {"error":"recovery_delivery_unavailable"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var found: Dictionary = await database.query("SELECT id FROM users WHERE mail=%s AND mail_verified=1 ORDER BY id LIMIT 2 FOR UPDATE" % Mysql.sql_text(email))
	if found.has("error"):return await abort()
	if found.rows.size() != 1:return await abort("recovery_account_unavailable")
	var uid := int(found.rows[0].id);var code := "";var alphabet := "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
	while code.length() < 6:
		for byte in Crypto.new().generate_random_bytes(8):
			if byte < 252 and code.length() < 6:code += alphabet.substr(byte%36,1)
	var saved: Dictionary = await database.query("INSERT INTO habboworld_code(user_id,user_mail,type,code,created_at,expire_at) VALUES(%d,%s,'forgot_password',%s,%d,%d)" % [uid,Mysql.sql_text(email),Mysql.sql_text(code),now(),now()+43200])
	if saved.has("error"):return await abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	var mail = mail_factory.call()
	if not await mail.deliver(email,code):
		await write("DELETE FROM habboworld_code WHERE id=%d AND user_id=%d AND type='forgot_password'" % [int(saved.insert_id),uid])
		return {"error":"recovery_delivery_failed"}
	return {"success":true,"backend":"godot"}
func recover_complete(fields: Dictionary) -> Dictionary:
	var email: String = auth.php_trim(str(fields.get("email","")));var code := str(fields.get("code",""))
	if not Rules.email(email):return {"error":"invalid_email"}
	if not Rules.password(fields.get("newPassword"),true):return {"error":"invalid_recovery_password"}
	if fields.newPassword != fields.get("confirmation"):return {"error":"password_confirmation_mismatch"}
	if code.length() != 6:return {"error":"invalid_recovery_code"}
	var encoded := await hash_password(str(fields.newPassword))
	if encoded.is_empty():return {"error":"password_hash_unavailable"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var found: Dictionary = await database.query("SELECT id,online FROM users WHERE mail=%s AND mail_verified=1 ORDER BY id LIMIT 2 FOR UPDATE" % Mysql.sql_text(email))
	if found.has("error"):return await abort()
	if found.rows.size() != 1:return await abort("recovery_account_unavailable")
	var uid := int(found.rows[0].id)
	if str(found.rows[0].online) != "0":return await abort("account_owned_by_legacy_service")
	var receipt: Dictionary = await database.query("SELECT id FROM habboworld_code WHERE user_id=%d AND user_mail=%s AND type='forgot_password' AND code=%s AND expire_at>=%d ORDER BY id LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(email),Mysql.sql_text(code),now()])
	if receipt.has("error"):return await abort()
	if receipt.rows.is_empty():return await abort("invalid_recovery_code")
	var settings: Dictionary = await auth.web_settings(uid,true)
	if settings.has("error") or settings.get("missing",false):return await abort("account_unavailable")
	for sql in ["UPDATE users SET password=%s WHERE id=%d" % [Mysql.sql_text(encoded),uid],"UPDATE habboworld_users SET user_cookie=%s WHERE user_id=%d" % [Mysql.sql_text(Crypto.new().generate_random_bytes(16).hex_encode()),uid],"DELETE FROM habboworld_code WHERE user_mail=%s AND type='forgot_password'" % Mysql.sql_text(email)]:
		if not await write(sql):return await abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"success":true,"backend":"godot"}
