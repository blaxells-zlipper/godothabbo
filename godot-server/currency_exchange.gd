extends RefCounted
## RedeemItemEvent factory. Caller authenticates the active room/peer, locks its
## runtime mutation, owns transaction/immutable receipt, and publishes on commit.
const Mysql = preload("res://mysql.gd")
var database
var rewards
var scope := "main"
var can_own: Callable
func _init(connection,grants):database = connection;rewards = grants
static func java_int(token: String) -> Dictionary:
	var pattern := RegEx.new();pattern.compile("^[+-]?[0-9]+$")
	if pattern.search(token)==null or token.length()>11:return {"error":"invalid_currency_furniture"}
	var number := int(token)
	return {"error":"invalid_currency_furniture"} if number < -2147483648 or number > 2147483647 else {"number":number}
static func value(name: String) -> Dictionary:
	var parts := name.split("_",true);var currency := -1;var index := 1
	if (name.begins_with("CF_") or name.begins_with("CFC_")) and not name.contains("_diamond_"):pass
	elif name.begins_with("PF_"):currency = 0
	elif name.begins_with("DF_"):
		if parts.size()<3:return {"error":"invalid_currency_furniture"}
		var parsed := java_int(parts[1])
		if parsed.has("error"):return parsed
		currency = int(parsed.number);index = 2
	elif name.begins_with("CF_diamond_"):currency = 5;index = 2
	else:return {"error":"currency_furniture_required"}
	if parts.size()<=index:return {"error":"invalid_currency_furniture"}
	var amount := java_int(parts[index])
	if amount.has("error") or int(amount.number)<1:return {"error":"invalid_currency_furniture"}
	return {"amount":int(amount.number),"currencyId":currency}
func stage(uid: int,room_id: int,item_id: int,_now: int) -> Dictionary:
	var user: Dictionary = await database.query("SELECT id,online,disabled FROM users WHERE id=%d FOR UPDATE" % uid)
	if user.has("error"):return {"error":"database_unavailable"}
	if user.rows.size()!=1 or str(user.rows[0].disabled)!="0":return {"error":"account_unavailable"}
	if str(user.rows[0].online)!="0":return {"error":"account_owned_by_legacy_service"}
	var room: Dictionary = await database.query("SELECT r.id,r.users,n.server_scope FROM rooms r LEFT JOIN world_native_rooms n ON n.room_id=r.id WHERE r.id=%d FOR UPDATE OF r" % room_id)
	if room.has("error"):return {"error":"database_unavailable"}
	if room.rows.size()!=1:return {"error":"room_authority_not_migrated"}
	var authorized := bool(await can_own.call(room_id)) if can_own.is_valid() else room.rows[0].server_scope!=null and str(room.rows[0].server_scope)==scope
	if not authorized:return {"error":"room_authority_not_migrated"}
	if int(room.rows[0].users)>0:return {"error":"room_owned_by_legacy_service"}
	var found: Dictionary = await database.query("SELECT i.id,i.user_id,i.room_id,i.item_id,b.item_name,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS reserved FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % item_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1:return {"error":"currency_furniture_missing"}
	var item: Dictionary = found.rows[0]
	if int(item.user_id)!=uid:return {"error":"currency_furniture_owner_required"}
	if int(item.room_id)!=room_id or room_id<=0:return {"error":"currency_furniture_room_required"}
	if int(item.reserved)!=0:return {"error":"furniture_reserved_for_trade"}
	var parsed := value(str(item.item_name))
	if parsed.has("error"):return parsed
	var credited: Dictionary = await rewards.credits(uid,int(parsed.amount)) if int(parsed.currencyId)==-1 else await rewards.points(uid,int(parsed.currencyId),int(parsed.amount))
	if credited.has("error"):return credited
	var removed: Dictionary = await database.query("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=%d" % [item_id,uid,room_id])
	if removed.has("error"):return {"error":"database_unavailable"}
	if int(removed.get("affected",0))!=1:return {"error":"currency_furniture_changed"}
	return {"roomId":room_id,"itemId":item_id,"removedItemId":item_id,"baseId":int(item.item_id),"amount":int(parsed.amount),"currencyId":int(parsed.currencyId),"credits":int(parsed.amount) if int(parsed.currencyId)==-1 else 0,"points":int(parsed.amount) if int(parsed.currencyId)!=-1 else 0,"pointsType":int(parsed.currencyId),"awards":[]}
