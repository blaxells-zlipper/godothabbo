extends RefCounted
## Bank.jar hourly rule with per-account durable settlement. The original
## single-row ResultSet bug is corrected; no missed historical hours accrue.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Furniture = preload("res://room_furniture.gd")
var bank;var database;var receipts
var enabled := false
var clock: Callable = func():return int(Time.get_unix_time_from_system())
var next_hour := 0
var retry_at := 0
var hour := 0
var cursor := 0
var candidate := 0
var away := 86400
var account_ids: Array[int] = []
var require_accounts := false
func _init(authority):
	bank = authority;database = bank.database;receipts = Receipts.new(database)
	next_hour = (int(clock.call())/3600+1)*3600
func needs_work(now: int) -> bool:return enabled and (not require_accounts or not account_ids.is_empty()) and now >= retry_at and (hour > 0 or int(clock.call()) >= next_hour)
func step(now: int) -> Dictionary:
	if not needs_work(now):return {}
	retry_at = now+1000
	if hour == 0:
		var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='bank.time.away.seconds'")
		if settings.has("error"):return {"error":"database_unavailable"}
		var raw := "86400" if settings.rows.is_empty() else str(settings.rows[0].value)
		if not Furniture.java_integer(raw) or int(raw) < 0:return {"error":"invalid_bank_interest_configuration"}
		away = int(raw);hour = int(clock.call())/3600*3600;cursor = 0
	if candidate == 0:
		var restricted := "" if account_ids.is_empty() else " AND user_id IN (%s)" % ",".join(account_ids.map(func(uid):return str(int(uid))))
		var selected: Dictionary = await database.query("SELECT user_id FROM users_settings WHERE user_id>%d AND bank_amount>0%s ORDER BY user_id LIMIT 1" % [cursor,restricted])
		if selected.has("error"):return {"error":"database_unavailable"}
		if selected.rows.is_empty():
			next_hour = maxi(hour+3600,(int(clock.call())/3600+1)*3600);hour = 0;cursor = 0;retry_at = 0;return {"completed":true}
		candidate = int(selected.rows[0].user_id)
	var result: Dictionary = await settle(candidate,hour,away)
	# One corrupt/legacy-owned account must not starve the rest of the hotel.
	# Transient SQL/unknown-COMMIT failures keep the same candidate for recovery.
	if not result.has("error") or str(result.get("error","")) in ["bank_interest_owned_by_legacy_service","invalid_bank_interest_configuration","bank_balance_overflow","account_settings_unavailable"]:
		cursor = candidate;candidate = 0;retry_at = 0
	return result
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func settle(uid: int,stamp: int,activity_limit: int) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var users: Dictionary = await database.query("SELECT u.id,u.online,u.disabled,u.last_login,p.bank_interest_percentage AS percentage FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d FOR UPDATE OF u" % uid)
	if users.has("error"):return await abort()
	if users.rows.is_empty() or str(users.rows[0].disabled) != "0":
		await database.rollback();return {"skipped":true}
	var user: Dictionary = users.rows[0]
	if str(user.online) != "0":return await abort("bank_interest_owned_by_legacy_service")
	# '_' cannot occur in client-supplied operation nonces. Clients therefore
	# cannot reserve or forge this namespace with their own movement receipt.
	var key := "__bank-interest-v1-%d" % stamp;var identity := {"hour":stamp}
	var prior: Dictionary = await receipts.lookup(uid,key,"bank.interest",identity)
	if prior.has("error"):return await abort(str(prior.error))
	if prior.has("receipt"):
		await database.rollback();return prior.receipt
	var balances: Dictionary = await database.query("SELECT id,bank_amount FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % uid)
	if balances.has("error"):return await abort()
	if balances.rows.size() != 1:return await abort("account_settings_unavailable")
	var before := int(balances.rows[0].bank_amount);var raw := str(user.percentage)
	if not Furniture.java_integer(raw):return await abort("invalid_bank_interest_configuration")
	var percentage := int(raw)
	# Java performs integer division before multiplying. For example a bank
	# of 199 and a rank percentage of 2 earns 2, rather than 3 or 3.98.
	var eligible: bool = bank.social.peer(uid) > 0 or int(user.last_login)+activity_limit >= int(clock.call())
	var amount: int = before/100*percentage if eligible and before > 0 else 0
	amount = maxi(0,amount)
	if before < 0 or before+amount > 2147483647:return await abort("bank_balance_overflow")
	if amount > 0:
		var changed: Dictionary = await database.query("UPDATE users_settings SET bank_amount=%d WHERE id=%d AND user_id=%d" % [before+amount,int(balances.rows[0].id),uid])
		if changed.has("error"):return await abort()
	var result := {"backend":"godot","userId":uid,"hour":stamp,"before":before,"percentage":percentage,"interest":amount,"bank":before+amount,"eligible":eligible}
	if (await receipts.save(uid,key,"bank.interest",identity,result)).has("error"):return await abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return result
