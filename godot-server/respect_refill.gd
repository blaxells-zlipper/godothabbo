extends RefCounted
## CleanerThread startup/strict-interval refill. Receipts reconcile an unknown
## commit without replenishing points somebody has already spent afterward.
const Mysql = preload("res://mysql.gd")
const Numeric = preload("res://pet_rules.gd")
signal replenished(uid: int, balances: Dictionary)
var database
var scope: String
var enabled := false
var account_ids: Array[int] = []
var online_ids: Callable = func():return []
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())
var last_refill: int
var startup_done := false
var next_poll := 0
var retry_at := 0
var ready := false
var interval := 0
var respect_points := 0
var pet_points := 0
var pending: Dictionary = {}
func _init(connection, server_scope := "main"):
	database = connection;scope = server_scope;last_refill = Numeric.java_int(int(clock_seconds.call()))
static func due(now: int, last: int, period: int) -> bool:return Numeric.java_int(now-last) > period
func configure() -> Dictionary:
	if ready:return {}
	var selected: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users_settings','world_native_respect_refills')")
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.size() != 2 or selected.rows.any(func(row):return str(row.engine).to_lower() != "innodb"):return {"error":"respect_refill_transaction_storage_required"}
	selected = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.daily.respect','hotel.daily.respect.pets','hotel.refill.daily')")
	if selected.has("error"):return {"error":"database_unavailable"}
	var values := {}
	for row in selected.rows:
		var text := str(row.value)
		if not preload("res://room_furniture.gd").java_integer(text):return {"error":"respect_refill_configuration_invalid"}
		values[str(row.key)] = int(text)
	for key in ["hotel.daily.respect","hotel.daily.respect.pets","hotel.refill.daily"]:
		if not values.has(key):return {"error":"respect_refill_configuration_missing"}
	respect_points = values["hotel.daily.respect"];pet_points = values["hotel.daily.respect.pets"];interval = values["hotel.refill.daily"]
	account_ids.sort();ready = true;return {}
func needs_work(now: int) -> bool:return enabled and now >= retry_at and (not startup_done or not pending.is_empty() or now >= next_poll)
func step(now: int) -> Dictionary:
	if not needs_work(now):return {}
	retry_at = now+1000
	var configured: Dictionary = await configure()
	if configured.has("error"):return configured
	if pending.is_empty():
		var wall := Numeric.java_int(int(clock_seconds.call()))
		if startup_done and not due(wall,last_refill,interval):
			next_poll = now+10000;retry_at = 0;return {"backend":"godot","unchanged":true}
		pending = {"key":Crypto.new().generate_random_bytes(16).hex_encode(),"stamp":wall if startup_done else last_refill,"respect":respect_points,"pets":pet_points,"accounts":account_ids.duplicate()}
	var found: Dictionary = await database.query("SELECT completed_at FROM world_native_respect_refills WHERE operation_key=%s AND server_scope=%s" % [Mysql.sql_text(pending.key),Mysql.sql_text(scope)])
	if found.has("error"):return {"error":"database_unavailable"}
	if not found.rows.is_empty():return await finish(now,int(found.rows[0].completed_at),true)
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var result := await reset_points()
	if result.has("error"):
		await database.rollback();return result
	var committed: Dictionary = await database.commit()
	if committed.has("error"):return {"error":"database_commit_uncertain"}
	return await finish(now,int(pending.stamp),false)
func reset_points() -> Dictionary:
	# Whole-hotel activation excludes an emulator-owned live session. A QA
	# account list changes only that isolated fixture, never everybody's points.
	if pending.accounts.is_empty():
		var legacy: Dictionary = await database.query("SELECT id FROM users WHERE online='1' LIMIT 1")
		if legacy.has("error"):return {"error":"database_unavailable"}
		if not legacy.rows.is_empty():return {"error":"respect_refill_authority_pending"}
	var predicate := "1" if pending.accounts.is_empty() else "user_id IN (%s)" % ",".join(pending.accounts.map(func(uid):return str(int(uid))))
	var changed: Dictionary = await database.query("UPDATE users_settings SET daily_respect_points=%d,daily_pet_respect_points=%d WHERE %s" % [int(pending.respect),int(pending.pets),predicate])
	if changed.has("error"):return {"error":"database_unavailable"}
	changed = await database.query("INSERT INTO world_native_respect_refills(operation_key,server_scope,completed_at,respect_points,pet_points,account_scope) VALUES(%s,%s,%d,%d,%d,%s)" % [Mysql.sql_text(pending.key),Mysql.sql_text(scope),int(pending.stamp),int(pending.respect),int(pending.pets),Mysql.sql_text(JSON.stringify(pending.accounts))])
	return {"error":"database_unavailable"} if changed.has("error") else {}
func finish(now: int, stamp: int, recovered: bool) -> Dictionary:
	var online: Array = online_ids.call();var accounts: Array = pending.accounts
	online = online.filter(func(uid):return (uid is int or uid is float) and int(uid) > 0 and (accounts.is_empty() or int(uid) in accounts))
	var balances: Array = []
	if not online.is_empty():
		var selected: Dictionary = await database.query("SELECT user_id,daily_respect_points,daily_pet_respect_points FROM users_settings WHERE user_id IN (%s)" % ",".join(online.map(func(uid):return str(int(uid)))))
		if selected.has("error"):return {"error":"database_unavailable"}
		balances = selected.rows
	last_refill = stamp;startup_done = true;pending.clear();next_poll = now+10000;retry_at = 0
	for row in balances:replenished.emit(int(row.user_id),{"userId":int(row.user_id),"remaining":int(row.daily_respect_points),"petRemaining":int(row.daily_pet_respect_points)})
	return {"backend":"godot","refilled":true,"recovered":recovered,"notified":balances.size()}
