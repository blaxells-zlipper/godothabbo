extends RefCounted
## Original generic inventory creation for room papers/posters. All writes are
## staged in the caller's transaction; no public RPC, debit or publication here.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Policy = preload("res://furniture_resource_policy.gd")
var database
var rewards
var rooms
var awards
var storage_ready := {}
func _init(connection,grants):database = connection;rewards = grants
static func kind(base: Dictionary) -> String:
	var name := str(base.get("item_name",""))
	return name if name in ["floor","wallpaper","landscape","poster"] and str(base.get("type","")) in ["s","i"] else ""
static func paint_field(name: String) -> String:return {"floor":"paper_floor","wallpaper":"paper_wall","landscape":"paper_landscape"}.get(name,"")
static func paint_award(name: String) -> String:return {"floor":"RoomDecoFloor","wallpaper":"RoomDecoWallpaper","landscape":"RoomDecoLandscape"}.get(name,"")
func storage(table: String) -> Dictionary:
	if storage_ready.get(table,false):return {}
	var found: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME=%s" % Mysql.sql_text(table))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1 or str(found.rows[0].engine).to_lower()!="innodb":return {"error":"catalog_surface_transaction_storage_required","table":table}
	storage_ready[table] = true;return {}
func stage(uid: int,base_id: int,_offer: Dictionary,_now: int,context: Dictionary = {}) -> Dictionary:
	if uid<=0 or base_id<=0:return {"error":"invalid_catalog_surface"}
	var found: Dictionary = await database.query("SELECT id,item_name,type,sprite_id,interaction_type FROM items_base WHERE id=%d" % base_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1:return {"error":"catalog_reward_definition_missing"}
	var base: Dictionary = found.rows[0];var kind_name := kind(base)
	if kind_name.is_empty():return {"error":"catalog_surface_definition_required"}
	if not Policy.allowed_id(base_id) or not Policy.available(base):return {"error":"furniture_graphic_unavailable"}
	if not context.get("extraData","") is String:return {"error":"invalid_catalog_surface_data"}
	var extra := str(context.get("extraData",""))
	if Text.java_length(extra)>65535 or extra.to_utf8_buffer().has(0):return {"error":"invalid_catalog_surface_data"}
	var serial: Dictionary = context.get("limited",{})
	var numbering := "0:0" if serial.is_empty() else "%d:%d" % [int(serial.total),int(serial.number)]
	var inserted: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data,limited_data) VALUES(%d,%d,0,%s,%s)" % [uid,base_id,Mysql.sql_text(extra),Mysql.sql_text(numbering)])
	if inserted.has("error"):return {"error":"database_unavailable"}
	var id := int(inserted.insert_id)
	return {"items":[{"id":id,"baseId":base_id}],"surfaces":[{"itemId":id,"kind":kind_name,"value":extra}],"effects":[],"badges":[],"awards":[]}

func apply_stage(uid: int,room_id: int,item_id: int,_now: int) -> Dictionary:
	if uid<=0 or room_id<=0 or item_id<=0:return {"error":"invalid_room_paint"}
	if rooms == null or not await rooms.owns(room_id):return {"error":"room_authority_not_migrated"}
	if awards == null:return {"error":"catalog_progression_authority_required"}
	for table in ["rooms","items"]:
		var ready: Dictionary = await storage(str(table))
		if ready.has("error"):return ready
	var user: Dictionary = await database.query("SELECT u.id,u.online,u.disabled,p.acc_anyroomowner,p.acc_placefurni FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d FOR UPDATE OF u" % uid)
	if user.has("error"):return {"error":"database_unavailable"}
	if user.rows.size()!=1 or str(user.rows[0].disabled)!="0":return {"error":"account_unavailable"}
	if str(user.rows[0].online)!="0":return {"error":"account_owned_by_legacy_service"}
	var room: Dictionary = await database.query("SELECT id,owner_id,guild_id,users FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	if room.has("error"):return {"error":"database_unavailable"}
	if room.rows.size()!=1:return {"error":"room_not_found"}
	var current: Dictionary = room.rows[0]
	if int(current.users)>0:return {"error":"room_owned_by_legacy_service"}
	var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1 FOR UPDATE" % [room_id,uid])
	if rights.has("error"):return {"error":"database_unavailable"}
	var shared := false
	if int(current.guild_id)>0 and rooms.groups!=null and rooms.groups.enabled:
		var membership: Dictionary = await rooms.groups.rights(int(current.guild_id),uid)
		if membership.has("error"):return membership
		shared = bool(membership.allowed)
	var permission: Dictionary = user.rows[0]
	if int(current.owner_id)!=uid and rights.rows.is_empty() and not shared and str(permission.acc_anyroomowner)!="1" and str(permission.acc_placefurni)!="1":return {"error":"room_rights_required"}
	var found: Dictionary = await database.query("SELECT i.id,i.user_id,i.room_id,i.item_id,i.extra_data,b.item_name,b.type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d FOR UPDATE OF i" % item_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1 or int(found.rows[0].user_id)!=uid or int(found.rows[0].room_id)!=0:return {"error":"inventory_item_required"}
	var item: Dictionary = found.rows[0];var kind_name := kind(item);var field := paint_field(kind_name)
	if field.is_empty():return {"error":"room_paint_required"}
	var reserved: Dictionary = await database.query("SELECT 1 FROM world_native_trade_items WHERE item_id=%d FOR UPDATE" % item_id)
	if reserved.has("error"):return {"error":"database_unavailable"}
	if not reserved.rows.is_empty():return {"error":"furniture_reserved_for_trade"}
	var updated: Dictionary = await database.query("UPDATE rooms SET %s=%s WHERE id=%d" % [field,Mysql.sql_text(str(item.extra_data)),room_id])
	if updated.has("error"):return {"error":"database_unavailable"}
	var consumed: Dictionary = await database.query("DELETE FROM items WHERE id=%d AND user_id=%d AND room_id=0" % [item_id,uid])
	if consumed.has("error") or int(consumed.get("affected",0))!=1:return {"error":"inventory_item_changed"}
	var progressed: Dictionary = await awards.progress(uid,paint_award(kind_name))
	if progressed.has("error"):return progressed
	return {"roomId":room_id,"surface":kind_name,"paint":str(item.extra_data),"removedItemId":item_id,"awards":[progressed]}
