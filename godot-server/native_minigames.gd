extends RefCounted
## One locked, scoped snapshot per game. The production request worker serializes
## SQL use; row locks also protect independent connections and restart recovery.
const Mysql = preload("res://mysql.gd")
const SnowStorm = preload("res://snowstorm_rules.gd")
const BattleBall = preload("res://battleball_rules.gd")
const Lido = preload("res://lido_rules.gd")
const ExactJson = preload("res://exact_json.gd")
var moderation;var database;var social;var scope: String
var enabled := false
var storage_ready := false
var snowstorm := SnowStorm.new()
var battleball := BattleBall.new()
var lido := Lido.new()
var rates := {}
var clock: Callable = func():return Time.get_unix_time_from_system()
func _init(authority,active := false):
	moderation = authority;database = authority.database;social = authority.social;scope = str(authority.rooms.scope);enabled = active
func current(uid: int,peer: int) -> bool:return int(social.peer(uid)) == peer
func ensure_storage() -> Dictionary:
	if storage_ready:return {}
	# MySQL's binary JSON sorts object keys. Keep validated JSON text so queue,
	# player and simulation iteration order survives every SQL checkpoint.
	var result: Dictionary = await database.query("CREATE TABLE IF NOT EXISTS world_native_minigames (server_scope VARCHAR(64) NOT NULL,game VARCHAR(32) NOT NULL,revision BIGINT UNSIGNED NOT NULL DEFAULT 0,state LONGTEXT CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL CHECK(JSON_VALID(state)),PRIMARY KEY(server_scope,game)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4")
	if result.has("error"):return {"error":"database_unavailable"}
	var columns: Dictionary = await database.query("SHOW COLUMNS FROM world_native_minigames WHERE Field='state'")
	if columns.has("error"):return {"error":"database_unavailable"}
	if columns.rows.size() != 1 or str(columns.rows[0].Type).to_lower() != "longtext":return {"error":"minigame_storage_order_migration_required"}
	storage_ready = true;return {}
func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}
func normalize(state: Dictionary,game_id := "snowstorm") -> Dictionary:
	if game_id == "lido":return Lido.normalize(state)
	# PHP stores empty associative containers as []; importing an authoritative
	# snapshot may therefore need this representation-only normalization.
	for field in ["rooms","leaders"]:
		if not state.has(field):return {"error":"minigame_state_invalid"}
		if state[field] is Array and state[field].is_empty():state[field] = {}
		if not state[field] is Dictionary:return {"error":"minigame_state_invalid"}
	for room in state.rooms.values():
		if not room is Dictionary:return {"error":"minigame_state_invalid"}
		for field in (["players","machines","objectHits"] if game_id == "snowstorm" else ["players","tiles","powers","pins"]):
			if not room.has(field):return {"error":"minigame_state_invalid"}
			if room[field] is Array and room[field].is_empty():room[field] = {}
			if not room[field] is Dictionary:return {"error":"minigame_state_invalid"}
	return state
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_minigames_not_enabled"}
	if not current(uid,peer):return {"error":"native_minigame_session_required"}
	if method == "games.list":
		var storage := await ensure_storage()
		return storage if storage.has("error") else {"games":["snowstorm","battleball","lido"]}
	if method not in ["games.snowstorm","games.battleball","games.lido"]:return {"error":"minigame_authority_pending"}
	var game_id := method.get_slice(".",1)
	if JSON.stringify(params).to_utf8_buffer().size() > 4096:return {"error":"minigame_request_too_large"}
	if params.has("action") and (not params.action is String or str(params.action).length() > 16):return {"error":"snowstorm_invalid_action"}
	if game_id == "snowstorm":
		for field in ["arena","map"]:
			if params.has(field) and (not params[field] is String or str(params[field]).length() > 16):return {"error":"snowstorm_invalid_map"}
		if params.has("lob") and (not SnowStorm.integer(params.lob) or int(params.lob) < 0 or int(params.lob) > 2):return {"error":"snowstorm_invalid_throw"}
	var rate_key := str(uid)+":"+game_id;var now := float(clock.call());var rate: Dictionary = rates.get(rate_key,{"peer":peer,"time":now,"count":0})
	if int(rate.peer) != peer or now-float(rate.time) > 1:rate = {"peer":peer,"time":now,"count":0}
	rate.count += 1;rates[rate_key] = rate
	if int(rate.count) > (18 if game_id == "snowstorm" else 30):return {"error":"minigame_rate_limited"}
	for actor in rates.keys():
		if now-float(rates[actor].time) > 2:rates.erase(actor)
	if not scope.is_valid_identifier() or scope.length() > 64:return {"error":"minigame_scope_invalid"}
	var ready := await ensure_storage()
	if ready.has("error"):return ready
	# Initialization is idempotent and occurs before BEGIN; it never replaces a
	# persisted match or another scope. DDL cannot implicitly commit game writes.
	var initial := Lido.empty_state(now) if game_id == "lido" else {"rooms":{},"leaders":{}}
	var created: Dictionary = await database.query("INSERT IGNORE INTO world_native_minigames(server_scope,game,state) VALUES(%s,%s,%s)" % [Mysql.sql_text(scope),Mysql.sql_text(game_id),Mysql.sql_text(JSON.stringify(initial,"",false,true))])
	if created.has("error") or (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var user: Dictionary = await moderation.account(uid,true,false)
	if user.has("error"):return await abort(str(user.error))
	var appearance: Dictionary = await database.query("SELECT look FROM users WHERE id=%d" % uid)
	if appearance.has("error"):return await abort()
	if appearance.rows.size() != 1:return await abort("account_unavailable")
	var locked: Dictionary = await database.query("SELECT revision,state FROM world_native_minigames WHERE server_scope=%s AND game=%s FOR UPDATE" % [Mysql.sql_text(scope),Mysql.sql_text(game_id)])
	if locked.has("error"):return await abort()
	if locked.rows.size() != 1:return await abort("minigame_storage_missing")
	var raw: Variant = ExactJson.parse_string(str(locked.rows[0].state))
	if not raw is Dictionary:return await abort("minigame_state_invalid")
	var state := normalize(raw,game_id)
	if state.has("error"):return await abort(str(state.error))
	var identity := {"id":uid,"name":str(user.username),"figure":str(appearance.rows[0].look)}
	var result: Dictionary
	match game_id:
		"snowstorm":result = snowstorm.request(state,identity,params,float(clock.call()))
		"battleball":result = battleball.request(state,identity,params,float(clock.call()))
		"lido":result = lido.request(state,identity,params,float(clock.call()))
	if result.has("error"):return await abort(str(result.error))
	# Godot's default encoder also sorts keys; disable that and retain full
	# float precision for the original simulation clock across checkpoints.
	var encoded := JSON.stringify(state,"",false,true)
	if encoded.to_utf8_buffer().size() > 4000000:return await abort("minigame_state_streaming_pending")
	if not current(uid,peer):return await abort("native_minigame_session_required")
	var write: Dictionary = await database.query("UPDATE world_native_minigames SET revision=revision+1,state=%s WHERE server_scope=%s AND game=%s AND revision=%d" % [Mysql.sql_text(encoded),Mysql.sql_text(scope),Mysql.sql_text(game_id),int(locked.rows[0].revision)])
	if write.has("error"):return await abort()
	if int(write.get("affected",0)) != 1:return await abort("minigame_revision_changed")
	if not current(uid,peer):return await abort("native_minigame_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if not current(uid,peer):return {"error":"native_minigame_session_changed_after_commit"}
	result.backend = "godot";return result
