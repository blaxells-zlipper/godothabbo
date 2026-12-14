extends RefCounted
## Trusted purchaseItem special factories. Caller owns account/offer locks,
## transaction, debit, durable receipt and publication. No public grant RPC.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
var database;var awards
var reward_owner: WeakRef
var rewards:
	get:return reward_owner.get_ref()
var filter_text: Callable
var storage_ready := {}
var companions
var surfaces
var clothing
func _init(connection,grants):
	database = connection;reward_owner = weakref(grants);companions = preload("res://catalog_companion_delivery.gd").new(connection)
	# Surface staging requires no reward back-reference; avoid a strong cycle
	# through NativeRewards -> factory -> surface -> NativeRewards.
	surfaces = preload("res://catalog_surface_delivery.gd").new(connection,null)
	clothing = preload("res://catalog_clothing_delivery.gd").new(connection)
static func kind(base: Dictionary) -> String:
	var clothes: String = preload("res://catalog_clothing_delivery.gd").kind(base)
	if not clothes.is_empty():return clothes
	var surface: String = preload("res://catalog_surface_delivery.gd").kind(base)
	if not surface.is_empty():return surface
	var companion: String = preload("res://catalog_companion_delivery.gd").kind(base)
	if not companion.is_empty():return companion
	if str(base.get("type","")) == "e":return "effect"
	if str(base.get("type","")) == "b":return "badge"
	var interaction := str(base.get("interaction_type",""))
	if interaction=="monsterplant_seed":return "seed"
	return interaction if interaction in ["trophy","badge_display","teleport","hopper","musicdisc"] else ""
static func count(base: Dictionary) -> int:return 2 if kind(base) == "teleport" else 1
func storage(table: String) -> Dictionary:
	if storage_ready.get(table,false):return {}
	var found: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.tables WHERE table_schema=DATABASE() AND table_name=%s" % Mysql.sql_text(table))
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1 or str(found.rows[0].engine).to_lower() != "innodb":return {"error":"catalog_special_transaction_storage_required","table":table}
	storage_ready[table] = true;return {}
func raw_item(uid: int,base_id: int,extra: String,serial: Dictionary = {}) -> Dictionary:
	if not preload("res://furniture_resource_policy.gd").allowed_id(base_id):return {"error":"furniture_graphic_unavailable"}
	var numbering := "0:0" if serial.is_empty() else "%d:%d" % [int(serial.total),int(serial.number)]
	var created: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data,limited_data) VALUES(%d,%d,0,%s,%s)" % [uid,base_id,Mysql.sql_text(extra),Mysql.sql_text(numbering)])
	return {"error":"database_unavailable"} if created.has("error") else {"id":int(created.insert_id),"baseId":base_id}
func effect(uid: int,id: int) -> Dictionary:
	if id<=0:return {"items":[],"effects":[]}
	var ready := await storage("users_effects")
	if ready.has("error"):return ready
	var found: Dictionary = await database.query("SELECT effect,total,duration,activation_timestamp FROM users_effects WHERE user_id=%d AND effect=%d FOR UPDATE" % [uid,id])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>1:return {"error":"effect_inventory_ambiguous"}
	if found.rows.is_empty():
		if not await rewards.write("INSERT INTO users_effects(user_id,effect,total,duration,activation_timestamp) VALUES(%d,%d,1,86400,-1)" % [uid,id]):return {"error":"database_unavailable"}
	elif int(found.rows[0].total)<=99:
		if not await rewards.write("UPDATE users_effects SET total=total+1 WHERE user_id=%d AND effect=%d" % [uid,id]):return {"error":"database_unavailable"}
	return {"items":[],"effects":[id]}
func trophy_metadata(uid: int,username: String,kind_name: String,extra: String,now: int) -> Dictionary:
	if kind_name == "badge_display":
		var badge: Dictionary = await database.query("SELECT id FROM users_badges WHERE user_id=%d AND LOWER(badge_code)=%s LIMIT 1 FOR UPDATE" % [uid,Mysql.sql_text(extra.to_lower())])
		if badge.has("error"):return {"error":"database_unavailable"}
		if badge.rows.is_empty():extra = "UMAD"
	var found: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN('hotel.trophies.length.max','hotel.wordfilter.enabled')")
	if found.has("error"):return {"error":"database_unavailable"}
	var maximum := 300;var filtering := true
	for row in found.rows:
		if str(row.key) == "hotel.trophies.length.max":maximum = int(row.value)
		else:filtering = str(row.value) in ["1","true"]
	if maximum<0:return {"error":"invalid_trophy_configuration"}
	extra = Text.java_cut(extra,maximum).replace("\t","")
	if filtering:
		if not filter_text.is_valid():return {"error":"catalog_filter_authority_required"}
		var filtered: Dictionary = await filter_text.call(uid,extra)
		if filtered.has("error"):return filtered
		extra = str(filtered.text)
	var date: Dictionary = Time.get_datetime_dict_from_unix_time(now+int(Time.get_time_zone_from_system().bias)*60)
	return {"extraData":"%s\t%d-%d-%d\t%s" % [username,int(date.day),int(date.month),int(date.year),extra]}
func stage(uid: int,base_id: int,offer: Dictionary,now: int,context: Dictionary = {}) -> Dictionary:
	var definition: Dictionary = await database.query("SELECT id,item_name,type,interaction_type,effect_id_male,effect_id_female FROM items_base WHERE id=%d" % base_id)
	if definition.has("error"):return {"error":"database_unavailable"}
	if definition.rows.is_empty():return {"error":"catalog_reward_definition_missing"}
	var base: Dictionary = definition.rows[0];var kind_name := kind(base)
	if kind_name.is_empty():return {"handled":false}
	if not preload("res://furniture_resource_policy.gd").allowed_id(base_id):return {"error":"furniture_graphic_unavailable"}
	if kind_name in ["floor","wallpaper","landscape","poster"]:return await surfaces.stage(uid,base_id,offer,now,context)
	if kind_name=="clothing":return await clothing.stage(uid,base_id,offer,now,context)
	if kind_name=="seed":
		var seed_extra := preload("res://pet_seed_rules.gd").seed_text(str(context.get("extraData","")),rewards.random_index)
		var seed_item := await raw_item(uid,base_id,seed_extra,context.get("limited",{}))
		return seed_item if seed_item.has("error") else {"items":[seed_item],"effects":[],"badges":[],"awards":[]}
	var actor: Dictionary = await database.query("SELECT username,gender FROM users WHERE id=%d" % uid)
	if actor.has("error") or actor.rows.is_empty():return {"error":"account_unavailable"}
	if kind_name == "bot":return await companions.bot(uid,offer)
	if kind_name == "pet":
		var pet: Dictionary = await companions.pet(uid,base,now,context)
		if pet.has("error"):return pet
		if awards == null:return {"error":"catalog_progression_authority_required"}
		var award: Dictionary = await awards.progress(uid,"PetLover")
		if award.has("error"):return award
		pet.awards = [award];return pet
	if kind_name == "effect":return await effect(uid,int(base.effect_id_female) if str(actor.rows[0].gender) == "F" else int(base.effect_id_male))
	if kind_name == "badge":
		var granted: Dictionary = await rewards.badge(uid,str(base.item_name))
		if granted.has("error"):return granted
		return {"items":[],"badges":[str(base.item_name)] if granted.get("granted",false) else [],"duplicateBadge":not granted.get("granted",false)}
	var extra := str(context.get("extraData",""));var serial: Dictionary = context.get("limited",{});var items: Array = [];var earned: Array = []
	if kind_name in ["trophy","badge_display"]:
		var metadata := await trophy_metadata(uid,str(actor.rows[0].username),kind_name,extra,now)
		if metadata.has("error"):return metadata
		extra = str(metadata.extraData)
	if kind_name == "teleport":
		var ready := await storage("items_teleports")
		if ready.has("error"):return ready
		# Serial selection belongs to the paid caller per physical item. Never
		# silently duplicate a single LTD number across a teleport pair.
		var allocator: Callable = context.get("serial_allocator",Callable());var settle: Callable = context.get("serial_deliver",Callable());var serials: Array = []
		if not serial.is_empty() and (not allocator.is_valid() or not settle.is_valid()):return {"error":"catalog_limited_pair_serials_required"}
		for _copy in range(2):
			var current_serial: Dictionary = await allocator.call() if allocator.is_valid() else {}
			if current_serial.has("error"):return current_serial
			var item := await raw_item(uid,base_id,extra,current_serial)
			if item.has("error"):return item
			items.append(item)
			if not current_serial.is_empty():
				var settled: Dictionary = await settle.call(int(item.id),current_serial)
				if settled.has("error"):return settled
				serials.append({"itemId":int(item.id),"number":int(current_serial.number),"total":int(current_serial.total),"remaining":int(current_serial.remaining)})
		if not await rewards.write("INSERT INTO items_teleports VALUES(%d,%d)" % [int(items[0].id),int(items[1].id)]):return {"error":"database_unavailable"}
		return {"items":items,"limitedItems":serials}
	if kind_name == "hopper":
		var ready := await storage("items_hoppers")
		if ready.has("error"):return ready
	if kind_name == "musicdisc":
		var track: Dictionary = await database.query("SELECT id,name,`length` FROM soundtracks WHERE BINARY code=BINARY %s ORDER BY id LIMIT 2" % Mysql.sql_text(str(offer.get("extradata",""))))
		if track.has("error"):return {"error":"database_unavailable"}
		if track.rows.size()!=1:return {"error":"catalog_soundtrack_missing"}
		if awards == null:return {"error":"catalog_progression_authority_required"}
		var date: Dictionary = Time.get_datetime_dict_from_unix_time(now+int(Time.get_time_zone_from_system().bias)*60);var song: Dictionary = track.rows[0]
		extra = "%s\n%d\n%d\n%d\n%d\n%s\n%d" % [str(actor.rows[0].username),int(date.year),int(date.month),int(date.day),int(song.length),str(song.name),int(song.id)]
	var item := await raw_item(uid,base_id,extra,serial)
	if item.has("error"):return item
	items.append(item)
	if kind_name == "hopper" and not await rewards.write("INSERT INTO items_hoppers VALUES(%d,%d)" % [int(item.id),base_id]):return {"error":"database_unavailable"}
	if kind_name == "musicdisc":
		var award: Dictionary = await awards.progress(uid,"MusicCollector")
		if award.has("error"):return award
		earned.append(award)
	return {"items":items,"awards":earned}
