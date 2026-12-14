extends RefCounted
## Original mailbox rows are acknowledged by their receiving account only.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const KIND := "friends.message"
const BATCH := 80
var social_ref: WeakRef
var social:
	get:return social_ref.get_ref()
var database
var receipts
var mobile_schema := -1
func _init(owner):
	social_ref = weakref(owner);database = owner.database;receipts = Receipts.new(database)
func list(uid: int,peer: int) -> Dictionary:
	var accounts: Dictionary = await social.accounts([uid])
	if accounts.has("error"):return accounts
	var error: String = social.account_error(accounts.rows,uid)
	if not error.is_empty():return {"error":error}
	var bridge := await mobile_bridge()
	var body := "COALESCE(CAST(c.message AS BINARY),CAST(m.message AS BINARY))" if bridge else "m.message"
	var joined := " LEFT JOIN mobile_chat_messages c ON c.source_offline_id=m.id AND c.sender_id=m.user_from_id AND c.receiver_id=m.user_id AND c.origin='mobile'" if bridge else ""
	var rows: Dictionary = await database.query("SELECT m.id AS messageId,m.user_from_id AS userId,COALESCE(u.username,'') AS name,%s AS message,m.sended_on AS timestamp FROM messenger_offline m LEFT JOIN users u ON u.id=m.user_from_id%s WHERE m.user_id=%d ORDER BY m.sended_on,m.id LIMIT %d" % [body,joined,uid,BATCH+1])
	if rows.has("error"):return {"error":"database_unavailable"}
	if social.peer(uid)!=peer:return {"error":"native_social_session_required"}
	var more: bool = rows.rows.size()>BATCH
	return {"backend":"godot","messages":rows.rows.slice(0,BATCH),"more":more}
func acknowledge(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var ids: Variant = params.get("messageIds")
	if not ids is Array or ids.is_empty() or ids.size()>BATCH or not ids.all(func(id):return social.rooms.valid_id(id)):return {"error":"invalid_friend_inbox_receipt"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var accounts: Dictionary = await social.accounts([uid],true)
	var error: String = str(accounts.error) if accounts.has("error") else social.account_error(accounts.rows,uid)
	if not error.is_empty():
		await database.rollback();return {"error":error}
	var keys := ",".join(ids.map(func(id):return str(int(id))))
	if await mobile_bridge():
		var marked: Dictionary = await database.query("UPDATE mobile_chat_messages c JOIN messenger_offline m ON m.id=c.source_offline_id AND m.user_id=c.receiver_id AND m.user_from_id=c.sender_id SET c.game_delivered_at=UNIX_TIMESTAMP() WHERE m.user_id=%d AND m.id IN (%s) AND c.origin='mobile' AND c.game_delivered_at IS NULL" % [uid,keys])
		if marked.has("error"):await database.rollback();return {"error":"database_unavailable"}
	var deleted: Dictionary = await database.query("DELETE FROM messenger_offline WHERE user_id=%d AND id IN (%s)" % [uid,keys])
	if deleted.has("error") or social.peer(uid)!=peer:
		await database.rollback();return {"error":"database_unavailable" if deleted.has("error") else "native_social_session_required"}
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	return {"backend":"godot","acknowledged":int(deleted.affected)}
func mobile_bridge() -> bool:
	if mobile_schema<0:
		var found: Dictionary = await database.query("SELECT COUNT(*) AS n FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='mobile_chat_messages' AND COLUMN_NAME IN ('source_offline_id','sender_id','receiver_id','message','origin','game_delivered_at')")
		if not found.has("error"):mobile_schema = 1 if int(found.rows[0].n)==6 else 0
	return mobile_schema==1
func lookup(uid: int,target: int,key: String,body: String) -> Dictionary:
	return await receipts.lookup(uid,key,KIND,{"userId":target,"digest":body.sha256_text()})
func stage(uid: int,target: int,key: String,body: String,stored: String,stamp: int,online: bool) -> Dictionary:
	var inserted: Dictionary = await database.query("INSERT INTO messenger_offline(user_id,user_from_id,message,sended_on) VALUES(%d,%d,%s,%d)" % [target,uid,Mysql.sql_text(stored),stamp])
	if inserted.has("error") or int(inserted.get("insert_id",0))<=0:return {"error":"database_unavailable"}
	var receipt := {"queued":true,"offline":not online,"delivered":false,"messageId":int(inserted.insert_id),"timestamp":stamp}
	# Receipts retain only ids and status. A disabled chat log must not gain a
	# permanent copy of the recipient's private message from idempotency.
	var recorded: Dictionary = await receipts.save(uid,key,KIND,{"userId":target,"digest":body.sha256_text()},receipt)
	if recorded.has("error"):return recorded
	receipt.message = stored
	return receipt
