extends RefCounted
## Native password/2FA admission. Never accepts an identity chosen by the client.
## Session stamps invalidate older native/CMS logins; secrets stay server-side.
const Mysql = preload("res://mysql.gd")
const Totp = preload("res://totp.gd")
var database
var tree: SceneTree
var enabled := false
var native_ban_revocations := false
var sessions: Dictionary = {}
var attempts: Dictionary = {}
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())
var peer_alive: Callable = func(_peer):return true
var verifier

func _init(connection, scene_tree: SceneTree, allow := false) -> void:
	database = connection; tree = scene_tree; enabled = allow
	if ClassDB.class_exists("HittyPasswordVerifier"): verifier = ClassDB.instantiate("HittyPasswordVerifier")

func peer_closed(peer: int) -> void: sessions.erase(peer)

func awaiting_two_factor(peer: int) -> bool:
	return sessions.has(peer) and sessions[peer].stage == "two_factor" and int(sessions[peer].expires) > int(unix_seconds.call())

func has_admission_grace(peer: int) -> bool:
	return sessions.has(peer) and int(sessions[peer].expires) > int(unix_seconds.call())

static func php_trim(value: String) -> String:
	var result := value
	while not result.is_empty() and result.unicode_at(0) in [0,9,10,11,13,32]: result = result.substr(1)
	while not result.is_empty() and result.unicode_at(result.length()-1) in [0,9,10,11,13,32]: result = result.substr(0,result.length()-1)
	return result

func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback(); return {"error":error}

func write(sql: String) -> bool: return not (await database.query(sql)).has("error")

func ensure_game_settings(uid: int) -> bool:
	# The caller holds the users row lock. The original settings schema can
	# lack a unique user_id index, so only insert when the row is missing.
	var settings: Dictionary = await database.query("SELECT 1 FROM users_settings WHERE user_id=%d LIMIT 1" % uid)
	if settings.has("error"):return false
	return not settings.rows.is_empty() or await write("INSERT INTO users_settings(user_id) VALUES(%d)" % uid)

func account(uid: int, lock := false) -> Dictionary:
	var found: Dictionary = await database.query("SELECT u.id,u.username,u.password,u.online,u.machine_id,u.disabled,u.look,u.gender FROM users u WHERE u.id=%d%s" % [uid," FOR UPDATE OF u" if lock else ""])
	if found.has("error"): return {"error":"database_unavailable"}
	return found.rows[0] if not found.rows.is_empty() else {"error":"account_unavailable"}

func web_settings(uid: int, lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT id,user_cookie,`2fa_enabled` AS enabled,code_2fa FROM habboworld_users WHERE user_id=%d ORDER BY id LIMIT 2%s" % [uid," FOR UPDATE" if lock else ""])
	if result.has("error"): return {"error":"database_unavailable"}
	if result.rows.size() > 1: return {"error":"ambiguous_account_security_settings"}
	return result.rows[0] if not result.rows.is_empty() else {"missing":true}

func banned(user: Dictionary, address: String) -> Dictionary:
	# ActionLogin blocks any account-ban row, even an expired one. The later
	# CMS admission also checks active IP/machine bans. Preserve both gates.
	var machine := str(user.machine_id)
	var conditions := "user_id=%d OR (ban_expire>=%d AND (ip=%s%s))" % [int(user.id),int(unix_seconds.call()),Mysql.sql_text(address)," OR machine_id="+Mysql.sql_text(machine) if not machine.is_empty() else ""]
	if native_ban_revocations:conditions = "("+conditions+") AND NOT EXISTS(SELECT 1 FROM world_native_ban_revocations r WHERE r.ban_id=bans.id)"
	var result: Dictionary = await database.query("SELECT id FROM bans WHERE "+conditions+" LIMIT 1")
	if result.has("error"): return {"error":"database_unavailable"}
	return {"error":"account_banned"} if not result.rows.is_empty() else {}

func limited(name: String, address: String) -> bool:
	var now := int(unix_seconds.call()); var key := (address+"\n"+name.to_lower()).sha256_text()
	for entry in attempts.keys():
		if int(attempts[entry].until) <= now: attempts.erase(entry)
	if not attempts.has(key): attempts[key] = {"until":now+60,"count":0}
	attempts[key].count = int(attempts[key].count)+1
	return int(attempts[key].count) > 8

func verify_password(bytes: PackedByteArray, encoded: String) -> int:
	if verifier == null: bytes.fill(0); return -1
	var result := [-1]
	var task := WorkerThreadPool.add_task(func():result[0] = int(verifier.verify_bcrypt(bytes,encoded)))
	while not WorkerThreadPool.is_task_completed(task): await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task); bytes.fill(0)
	return int(result[0])

func login(peer: int, params: Dictionary, address: String) -> Dictionary:
	if not params.get("username") is String or not params.get("password") is String: params.erase("password"); return {"error":"invalid_login"}
	var name := php_trim(str(params.username)); var password := str(params.password).to_utf8_buffer(); params.erase("password")
	if name.is_empty() or name.length() > 500 or password.is_empty() or password.size() > 4096: password.fill(0); return {"error":"invalid_login"}
	if sessions.has(peer) and sessions[peer].stage == "active": password.fill(0); return {"error":"already_authenticated"}
	if limited(name,address): password.fill(0); return {"error":"login_rate_limited"}
	var found: Dictionary = await database.query("SELECT id,password FROM users WHERE username=%s OR mail=%s LIMIT 1" % [Mysql.sql_text(name),Mysql.sql_text(name)])
	if found.has("error"): password.fill(0); return {"error":"database_unavailable"}
	if found.rows.is_empty(): password.fill(0); return {"error":"account_not_found"}
	var uid := int(found.rows[0].id); var encoded := str(found.rows[0].password)
	var match_result := await verify_password(password,encoded)
	if match_result < 0: return {"error":"password_format_unsupported"}
	if match_result != 1: return {"error":"invalid_password"}
	if not peer_alive.call(peer): return {"error":"session_closed"}
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var user := await account(uid,true)
	if user.has("error"): return await abort(str(user.error))
	if str(user.password) != encoded: return await abort("credentials_changed")
	if str(user.online) != "0": return await abort("account_owned_by_legacy_service")
	var ban := await banned(user,address)
	if ban.has("error"): return await abort(str(ban.error))
	var settings := await web_settings(uid,true)
	if settings.has("error"): return await abort(str(settings.error))
	if settings.has("missing"):
		if not await write("INSERT INTO habboworld_users(user_id) VALUES(%d)" % uid): return await abort()
		settings = await web_settings(uid,true)
		if settings.has("error") or settings.has("missing"): return await abort()
	var required := int(settings.enabled) == 1
	if required and Totp.decode(str(settings.code_2fa)) == null: return await abort("two_factor_configuration_invalid")
	var stamp := Crypto.new().generate_random_bytes(16).hex_encode()
	if not await write("UPDATE habboworld_users SET user_cookie=%s,user_2fa=IF(`2fa_enabled`=1,'0',user_2fa) WHERE user_id=%d" % [Mysql.sql_text(stamp),uid]): return await abort()
	# The installed login reenables disabled accounts after password/ban checks.
	if not await write("UPDATE users SET disabled=0 WHERE id=%d" % uid): return await abort()
	if not required and not await ensure_game_settings(uid):return await abort()
	if not peer_alive.call(peer): return await abort("session_closed")
	if (await database.commit()).has("error"): return {"error":"database_commit_uncertain"}
	if not peer_alive.call(peer): return {"error":"session_closed"}
	sessions[peer] = {"uid":uid,"stamp":stamp,"address":address,"stage":"two_factor" if required else "active","two_factor":required,"expires":int(unix_seconds.call())+180,"session_until":int(unix_seconds.call())+30*86400,"tries":0}
	if required: return {"requires2fa":true,"backend":"godot"}
	return await status(peer)

func validate(peer: int) -> Dictionary:
	if not sessions.has(peer) or sessions[peer].stage != "active": return {"error":"authentication_required"}
	var context: Dictionary = sessions[peer]
	if int(context.get("session_until",0)) <= int(unix_seconds.call()):return {"error":"session_expired"}
	var user := await account(int(context.uid))
	if user.has("error"): return user
	if str(user.online) != "0": return {"error":"account_owned_by_legacy_service"}
	if str(user.disabled) != "0": return {"error":"account_unavailable"}
	var settings := await web_settings(int(context.uid))
	if settings.has("error"): return settings
	if settings.has("missing") or str(settings.user_cookie) != str(context.stamp) or (int(settings.enabled) == 1 and not context.two_factor): return {"error":"session_replaced"}
	var ban := await banned(user,str(context.address))
	if ban.has("error"): return ban
	if not peer_alive.call(peer) or not sessions.has(peer) or str(sessions[peer].stamp) != str(context.stamp): return {"error":"session_closed"}
	return {}

func two_factor(peer: int, params: Dictionary) -> Dictionary:
	if sessions.has(peer) and sessions[peer].stage == "active": return await status(peer)
	if not awaiting_two_factor(peer): sessions.erase(peer); return {"error":"two_factor_challenge_expired"}
	var context: Dictionary = sessions[peer]
	context.tries = int(context.tries)+1
	if int(context.tries) > 8: sessions.erase(peer); return {"error":"two_factor_attempts_exceeded"}
	if not params.get("code") is String: return {"error":"invalid_two_factor_code"}
	if (await database.begin()).has("error"): return {"error":"database_unavailable"}
	var user := await account(int(context.uid),true)
	if user.has("error"): return await abort(str(user.error))
	if str(user.online) != "0": return await abort("account_owned_by_legacy_service")
	if str(user.disabled) != "0": return await abort("account_unavailable")
	var ban := await banned(user,str(context.address))
	if ban.has("error"): return await abort(str(ban.error))
	var settings := await web_settings(int(context.uid),true)
	if settings.has("error"): return await abort(str(settings.error))
	if settings.has("missing") or str(settings.user_cookie) != str(context.stamp) or int(settings.enabled) != 1: return await abort("two_factor_challenge_changed")
	if not Totp.verify(str(settings.code_2fa),str(params.code),int(unix_seconds.call())): return await abort("invalid_two_factor_code")
	if not await write("UPDATE habboworld_users SET user_2fa='1' WHERE user_id=%d" % int(context.uid)): return await abort()
	if not await ensure_game_settings(int(context.uid)):return await abort()
	if not peer_alive.call(peer): return await abort("session_closed")
	if (await database.commit()).has("error"): return {"error":"database_commit_uncertain"}
	context.stage = "active"
	return await status(peer)

func execute(peer: int, method: String, params: Dictionary, address: String) -> Dictionary:
	if not enabled: params.erase("password"); return {"error":"native_authentication_not_enabled"}
	if method == "auth.login": return await login(peer,params,address)
	if method == "auth.two-factor": return await two_factor(peer,params)
	if method == "auth.status": return await status(peer)
	return {"error":"unknown_authentication_method"}

func status(peer: int) -> Dictionary:
	var valid := await validate(peer)
	if valid.has("error"):return valid
	var uid := int(sessions[peer].uid)
	var user := await account(uid)
	if user.has("error"):return user
	return {"authenticated":true,"userId":uid,"username":str(user.username),"backend":"godot"}
