extends RefCounted
## Stages the exact CatalogBuyItemAsGiftEvent content branches in the caller's
## transaction. Item IDs are real original rows, with owner zero until opening.
const Mysql = preload("res://mysql.gd")
const Furniture = preload("res://room_furniture.gd")
var database;var social
var date: Callable = func():return Time.get_date_dict_from_system()
func _init(connection,messenger):database = connection;social = messenger
static func rejection(base: Dictionary,offer: Dictionary) -> String:
	if str(base.item_name).contains("avatar_effect"):return "gift_effect_not_available"
	if str(base.type).to_lower() == "b":return ""
	if str(offer.catalog_name).begins_with("rentable_bot_"):return "gift_bot_not_available"
	if str(base.item_name).to_lower().begins_with("a0 pet"):return "gift_pet_not_available"
	return ""
func insert(base_id: int,extra: String,total: int,number: int,guild := 0) -> Dictionary:
	var row: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data,limited_data,guild_id) VALUES(0,%d,0,%s,%s,%d)" % [base_id,Mysql.sql_text(extra),Mysql.sql_text("%d:%d" % [total,number]),guild])
	return {"error":"database_unavailable"} if row.has("error") else {"id":int(row.insert_id)}
func stage(recipient: int,base: Dictionary,offer: Dictionary,sender: Dictionary,extra: String,serial: Dictionary) -> Dictionary:
	var rejected := rejection(base,offer)
	if not rejected.is_empty():return {"error":rejected}
	var name := str(base.item_name);var kind := str(base.interaction_type)
	if str(base.type).to_lower() == "b":
		var predicate := "LOWER(badge_code)="+Mysql.sql_text(name.to_lower()) if social.peer(recipient)>0 else "badge_code LIKE "+Mysql.sql_text(name)
		var exists: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND %s LIMIT 1 FOR UPDATE" % [recipient,predicate])
		if exists.has("error"):return {"error":"database_unavailable"}
		if not exists.rows.is_empty():return {"error":"gift_badge_already_owned"}
		var badge: Dictionary = await database.query("INSERT INTO users_badges(user_id,badge_code,slot_id) VALUES(%d,%s,0)" % [recipient,Mysql.sql_text(name)])
		return {"error":"database_unavailable"} if badge.has("error") else {"ids":[],"badge":name}
	var warnings: Array = []
	if kind == "badge_display" and social.peer(recipient) > 0:
		var badge: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s LIMIT 1" % [recipient,Mysql.sql_text(extra.to_lower())])
		if badge.has("error"):return {"error":"database_unavailable"}
		if badge.rows.is_empty():warnings.append({"uid":recipient,"badge":extra});extra = "UMAD"
	if kind in ["trophy","badge_display"]:
		var today: Dictionary = date.call();extra = str(sender.username)+"\t%d-%d-%d\t" % [int(today.day),int(today.month),int(today.year)]+extra
	var guild := 0
	if kind in ["guild_furni","guild_gate"]:
		if not Furniture.java_integer(extra):return {"error":"invalid_gift_group"}
		guild = int(extra);extra = ""
	var total := int(serial.get("total",0));var number := int(serial.get("number",0))
	if kind == "hopper":total = number # Original handler passes limitedNumber twice.
	var count := 2 if kind in ["teleport","teleporttile"] else 1;var ids: Array = []
	for _index in count:
		var item := await insert(int(base.id),extra,total,number,guild)
		if item.has("error"):return item
		ids.append(int(item.id))
	if kind in ["teleport","teleporttile"]:
		if (await database.query("INSERT INTO items_teleports(teleport_one_id,teleport_two_id) VALUES(%d,%d)" % [int(ids[0]),int(ids[1])])).has("error"):return {"error":"database_unavailable"}
	elif kind == "hopper":
		if (await database.query("INSERT INTO items_hoppers(item_id,base_item) VALUES(%d,%d)" % [int(ids[0]),int(base.id)])).has("error"):return {"error":"database_unavailable"}
	return {"ids":ids,"warnings":warnings}
