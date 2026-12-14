extends RefCounted
## RoomBundleLayout.buyRoom staged under the paid caller's account lock/TX.
## The caller owns debit, immutable receipt, COMMIT and all public events.
const Mysql = preload("res://mysql.gd")
const ROOM_FIELDS := "name,description,model,password,state,users_max,category,paper_floor,paper_wall,paper_landscape,thickness_wall,thickness_floor,moodlight_data,override_model,wall_height"
var database
var rewards
var scope: String
var storage_ready := {}
func _init(connection,grants,server_scope := "main"):database = connection;rewards = grants;scope = server_scope
func storage(table: String) -> Dictionary:
	if storage_ready.get(table,false):return {}
	var found: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME=%s" % Mysql.sql_text(table))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1 or str(found.rows[0].engine).to_lower()!="innodb":return {"error":"catalog_room_transaction_storage_required","table":table}
	storage_ready[table] = true;return {}
func inspect(uid: int,page_id: int,lock := false,now := 0) -> Dictionary:
	if uid<=0 or page_id<=0:return {"error":"invalid_catalog_room"}
	if now<=0:now = int(Time.get_unix_time_from_system())
	var user: Dictionary = await database.query("SELECT id,username,`rank`,disabled,online FROM users WHERE id=%d%s" % [uid," FOR UPDATE" if lock else ""])
	if user.has("error"):return {"error":"database_unavailable"}
	if user.rows.size()!=1 or str(user.rows[0].disabled)!="0":return {"error":"account_unavailable"}
	if str(user.rows[0].online)!="0":return {"error":"account_owned_by_legacy_service"}
	var actor: Dictionary = user.rows[0]
	var pages: Dictionary = await database.query("SELECT id,room_id,page_layout,min_rank,enabled,visible,club_only,vip_only FROM catalog_pages WHERE id=%d%s" % [page_id," FOR UPDATE" if lock else ""])
	if pages.has("error"):return {"error":"database_unavailable"}
	if pages.rows.size()!=1:return {"error":"catalog_page_unavailable"}
	var page: Dictionary = pages.rows[0]
	if str(page.page_layout)!="room_bundle" or str(page.enabled)!="1" or str(page.visible)!="1" or int(page.min_rank)>int(actor.rank):return {"error":"catalog_page_unavailable"}
	var offers: Dictionary = await database.query("SELECT * FROM catalog_items WHERE page_id=%d ORDER BY id LIMIT 1%s" % [page_id," FOR UPDATE" if lock else ""])
	if offers.has("error"):return {"error":"database_unavailable"}
	if offers.rows.size()!=1:return {"error":"catalog_offer_unavailable"}
	var offer: Dictionary = offers.rows[0]
	if int(offer.cost_credits)<0 or int(offer.cost_points)<0 or int(offer.points_type)<0:return {"error":"invalid_catalog_price"}
	var config: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN('hotel.users.max.rooms','hotel.users.max.rooms.hc','bundle.bots.enabled')")
	var club: Dictionary = await database.query("SELECT 1 FROM users_subscriptions WHERE user_id=%d AND UPPER(subscription_type)='HABBO_CLUB' AND active=1 AND timestamp_start+duration>%d LIMIT 1" % [uid,now])
	var count: Dictionary = await database.query("SELECT COUNT(*) AS total FROM rooms WHERE owner_id=%d" % uid)
	if config.has("error") or club.has("error") or count.has("error"):return {"error":"database_unavailable"}
	var normal_limit := 25;var club_limit := 35;var bots_enabled := false
	for entry in config.rows:
		if str(entry.key)=="hotel.users.max.rooms":normal_limit = int(entry.value)
		elif str(entry.key)=="hotel.users.max.rooms.hc":club_limit = int(entry.value)
		else:bots_enabled = str(entry.value).to_lower() in ["1","true"]
	var limit := normal_limit if club.rows.is_empty() else club_limit
	if count.rows.is_empty() or int(count.rows[0].total)>=limit:return {"error":"room_limit_reached","count":int(count.rows[0].total) if not count.rows.is_empty() else 0,"limit":limit}
	var template: Dictionary = await database.query("SELECT id,name,override_model,users,owner_id FROM rooms WHERE id=%d%s" % [int(page.room_id)," FOR UPDATE" if lock else ""])
	if template.has("error"):return {"error":"database_unavailable"}
	if template.rows.size()!=1:return {"error":"catalog_room_template_missing"}
	if int(template.rows[0].users)>0:return {"error":"room_owned_by_legacy_service"}
	return {"pageId":page_id,"offer":offer,"template":template.rows[0],"user":actor,"botsEnabled":bots_enabled,"credits":int(offer.cost_credits),"points":int(offer.cost_points),"pointsType":int(offer.points_type),"quantity":1,"deliveryCount":0,"groupId":0,"layout":"room_bundle"}

func stage(uid: int,page_id: int,now: int) -> Dictionary:
	var plan: Dictionary = await inspect(uid,page_id,true,now)
	if plan.has("error"):return plan
	var tables: Array = ["rooms","items","world_native_rooms"]
	if str(plan.template.override_model)=="1":tables.append("room_models_custom")
	if plan.botsEnabled:tables.append("bots")
	for table in tables:
		var ready: Dictionary = await storage(str(table))
		if ready.has("error"):return ready
	var source := int(plan.template.id)
	# Lock the exact source instances before cloning. No template identity,
	# owner, item definition, coordinates or metadata are ever rewritten.
	var locked: Dictionary = await database.query("SELECT id FROM items WHERE room_id=%d ORDER BY id FOR UPDATE" % source)
	if locked.has("error"):return {"error":"database_unavailable"}
	var extra := str(plan.offer.get("extradata",""));var badge := ""
	if not extra.is_empty():
		if not extra.is_valid_int() or int(extra)<=0:return {"error":"catalog_room_badge_definition_invalid"}
		var definition: Dictionary = await database.query("SELECT id,item_name,type FROM items_base WHERE id=%d" % int(extra))
		if definition.has("error"):return {"error":"database_unavailable"}
		if definition.rows.size()!=1:return {"error":"catalog_reward_definition_missing"}
		if str(definition.rows[0].type)=="b":badge = str(definition.rows[0].item_name)
	if not badge.is_empty():
		if rewards==null:return {"error":"catalog_reward_authority_required"}
		var ready: Dictionary = await storage("users_badges")
		if ready.has("error"):return ready
	var inserted: Dictionary = await database.query("INSERT INTO rooms(owner_id,owner_name,%s) SELECT %d,%s,%s FROM rooms WHERE id=%d" % [ROOM_FIELDS,uid,Mysql.sql_text(str(plan.user.username)),ROOM_FIELDS,source])
	if inserted.has("error") or int(inserted.get("insert_id",0))<=0:return {"error":"database_unavailable"}
	var id := int(inserted.insert_id)
	var copied: Dictionary = await database.query("INSERT INTO items(user_id,room_id,item_id,wall_pos,x,y,z,rot,extra_data,wired_data,limited_data,guild_id) SELECT %d,%d,item_id,wall_pos,x,y,z,rot,extra_data,wired_data,'0:0',0 FROM items WHERE room_id=%d" % [uid,id,source])
	if copied.has("error"):return {"error":"database_unavailable"}
	if str(plan.template.override_model)=="1":
		var custom: Dictionary = await database.query("INSERT INTO room_models_custom(id,name,door_x,door_y,door_dir,heightmap) SELECT %d,%s,door_x,door_y,door_dir,heightmap FROM room_models_custom WHERE id=%d LIMIT 1" % [id,Mysql.sql_text("custom_%d" % id),source])
		if custom.has("error") or int(custom.get("affected",0))!=1:return {"error":"catalog_room_custom_model_missing"}
	if plan.botsEnabled:
		var bots: Dictionary = await database.query("SELECT id FROM bots WHERE room_id=%d ORDER BY id FOR UPDATE" % source)
		if bots.has("error"):return {"error":"database_unavailable"}
		var cloned: Dictionary = await database.query("INSERT INTO bots(user_id,room_id,name,motto,figure,gender,x,y,z,chat_lines,chat_auto,chat_random,chat_delay,dance,type) SELECT %d,%d,name,motto,figure,gender,x,y,z,chat_lines,chat_auto,chat_random,chat_delay,dance,type FROM bots WHERE room_id=%d" % [uid,id,source])
		if cloned.has("error"):return {"error":"database_unavailable"}
	var registered: Dictionary = await database.query("INSERT INTO world_native_rooms(room_id,created_by,server_scope) VALUES(%d,%d,%s)" % [id,uid,Mysql.sql_text(scope)])
	if registered.has("error"):return {"error":"database_unavailable"}
	var badges: Array = []
	if not badge.is_empty():
		var granted: Dictionary = await rewards.badge(uid,badge)
		if granted.has("error"):return granted
		if granted.get("granted",false):badges.append(badge)
	return {"rooms":[{"roomId":id,"name":str(plan.template.name),"ownerId":uid,"ownerName":str(plan.user.username),"pageId":page_id}],"items":[],"badges":badges,"effects":[],"awards":[]}
