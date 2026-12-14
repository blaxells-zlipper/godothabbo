extends RefCounted
## Shared immutable inventory/economy receipt storage. The caller already owns
## the user's lock and transaction; SELECT on an absent key must not gap-lock.
const Mysql = preload("res://mysql.gd")
var database
func _init(connection):database = connection
static func valid(key: Variant) -> bool:
	if not key is String:return false
	var pattern := RegEx.new();pattern.compile("^[a-zA-Z0-9-]{16,80}$");return pattern.search(key) != null
static func signature(kind: String,identity: Dictionary) -> String:return (kind+":"+JSON.stringify(identity)).sha256_text()
func lookup(uid: int,key: String,kind: String,identity: Dictionary) -> Dictionary:
	var found: Dictionary = await database.query("SELECT signature,result FROM world_native_purchases WHERE user_id=%d AND request_key=%s" % [uid,Mysql.sql_text(key)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"missing":true}
	if str(found.rows[0].signature) != signature(kind,identity):return {"error":"operation_request_conflict"}
	var receipt: Variant = JSON.parse_string(str(found.rows[0].result))
	if not receipt is Dictionary or str(receipt.get("kind","")) != kind:return {"error":"operation_receipt_invalid"}
	receipt.replayed = true;return {"receipt":receipt}
func save(uid: int,key: String,kind: String,identity: Dictionary,result: Dictionary) -> Dictionary:
	result.kind = kind;result.request = key
	var saved: Dictionary = await database.query("INSERT INTO world_native_purchases(user_id,request_key,signature,result) VALUES(%d,%s,%s,%s)" % [uid,Mysql.sql_text(key),Mysql.sql_text(signature(kind,identity)),Mysql.sql_text(JSON.stringify(result))])
	return {"error":"database_unavailable"} if saved.has("error") else {"saved":true}
