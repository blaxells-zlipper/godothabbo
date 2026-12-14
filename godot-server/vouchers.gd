extends RefCounted
## Original exact-case voucher, global amount and per-user limit. User lock ->
## voucher lock -> catalog/stock -> immutable receipt, all within one commit.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Receipts = preload("res://native_receipts.gd")
var progression;var moderation;var database;var social;var rewards;var delivery;var receipts
var enabled := false
func _init(authority,grants,active := false):progression = authority;moderation = authority.moderation;database = authority.database;social = authority.social;rewards = grants;delivery = preload("res://catalog_delivery.gd").new(database,grants);receipts = Receipts.new(database);enabled = active
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_vouchers_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_voucher_session_required"}
	if method != "vouchers.redeem":return {"error":"unknown_voucher_method"}
	if not params.get("code") is String or str(params.code).is_empty() or Text.java_length(params.code) > 10 or str(params.code).contains(" ") or str(params.code).to_utf8_buffer().has(0) or not Receipts.valid(params.get("request")):return {"error":"invalid_voucher_code"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	# This flow needs only account ownership, not role permissions. A partially
	# locking LEFT JOIN on permissions can create a repeatable-read snapshot
	# before the voucher lock and conceal another claimant's committed history.
	var user: Dictionary = await moderation.account(uid,true,false)
	if user.has("error"):return await moderation.abort(str(user.error))
	# Acquire the voucher before the first non-locking receipt/history read.
	# This creates the repeatable-read snapshot after any prior claimant has
	# committed and avoids gap-locking absent history rows of different codes.
	var found: Dictionary = await database.query("SELECT id,credits,points,points_type,catalog_item_id,amount,`limit` FROM vouchers WHERE BINARY code=BINARY %s ORDER BY id LIMIT 2 FOR UPDATE" % Mysql.sql_text(str(params.code)))
	if found.has("error"):return await moderation.abort()
	var identity := {"code":str(params.code)};var previous: Dictionary = await receipts.lookup(uid,str(params.request),"voucher",identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):
		await database.rollback();await publish_catalog_awards(uid,previous.receipt);return previous.receipt
	if found.rows.is_empty():return await moderation.abort("voucher_not_found")
	if found.rows.size() != 1:return await moderation.abort("ambiguous_voucher_code")
	var voucher: Dictionary = found.rows[0]
	var history: Dictionary = await database.query("SELECT COUNT(*) AS total,COALESCE(SUM(user_id=%d),0) AS own FROM voucher_history WHERE voucher_id=%d" % [uid,int(voucher.id)])
	if history.has("error"):return await moderation.abort()
	if int(voucher.amount) > 0 and int(history.rows[0].total) >= int(voucher.amount):return await moderation.abort("voucher_exhausted")
	if int(voucher.limit) > 0 and int(history.rows[0].own) >= int(voucher.limit):return await moderation.abort("voucher_user_limit")
	var granted := {"credits":maxi(0,int(voucher.credits)),"points":maxi(0,int(voucher.points)),"pointsType":int(voucher.points_type),"items":[]}
	if int(voucher.credits) > 0:
		var result: Dictionary = await rewards.credits(uid,int(voucher.credits))
		if result.has("error"):return await moderation.abort(str(result.error))
	if int(voucher.points) > 0:
		var result: Dictionary = await rewards.points(uid,int(voucher.points_type),int(voucher.points))
		if result.has("error"):return await moderation.abort(str(result.error))
	if int(voucher.catalog_item_id) > 0:
		var goods: Dictionary = await delivery.stage(uid,int(voucher.catalog_item_id),moderation.now())
		if goods.has("error"):return await moderation.abort(str(goods.error))
		granted.items = goods.items;granted.catalog = goods
	if not await rewards.write("INSERT INTO voucher_history(voucher_id,user_id,timestamp) VALUES(%d,%d,%d)" % [int(voucher.id),uid,moderation.now()]):return await moderation.abort()
	var result := {"backend":"godot","success":true,"voucherId":int(voucher.id),"reward":granted}
	if (await receipts.save(uid,str(params.request),"voucher",identity,result)).has("error"):return await moderation.abort()
	if social.peer(uid) != peer:return await moderation.abort("native_voucher_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if social.peer(uid) == peer:social.event.emit([peer],"vouchers.redeemed",result)
	await publish_catalog_awards(uid,result)
	return result
func publish_catalog_awards(uid: int,result: Dictionary):
	var changed: Array = result.get("reward",{}).get("catalog",{}).get("awards",[])
	if not changed.is_empty():await progression.publish(uid,changed)
