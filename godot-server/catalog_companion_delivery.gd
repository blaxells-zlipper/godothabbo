extends RefCounted
## Original purchaseItem companion constructors. Inventory identity is staged
## here; room AI and later breeding remain in their existing domains.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Integer = preload("res://clothing_validation.gd")
var database;var seed = preload("res://pet_seed_rules.gd").new()
var choose: Callable = func(bound):return randi_range(0,int(bound)-1)
var uniform: Callable = func():return randf()
func _init(connection):database = connection
static func kind(base: Dictionary) -> String:
	var name := str(base.get("item_name",""))
	if name.begins_with("bot_") or name.begins_with("rentable_bot_"):return "bot"
	return "pet" if name.to_lower().begins_with("a0 pet") else ""
static func pet_name(value: String,minimum: int,maximum: int) -> bool:
	if Text.java_length(value)<minimum or Text.java_length(value)>maximum or value.is_empty():return false
	# Apache StringUtils.isAlphanumeric checks UTF-16 chars: supplementary
	# letters are surrogate pairs, so they are not accepted as BMP letters.
	for character in value:
		if character.unicode_at(0)>65535:return false
	var expression := RegEx.new();expression.compile("^[\\p{L}\\p{Nd}]+$")
	return expression.search(value) != null
func capacity(uid: int,kind_name: String) -> Dictionary:
	var column := "acc_unlimited_bots" if kind_name == "bot" else "acc_unlimited_pets"
	var account: Dictionary = await database.query("SELECT p.%s AS unlimited FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d" % [column,uid])
	if account.has("error") or account.rows.is_empty():return {"error":"database_unavailable"}
	var found: Dictionary = await database.query("SELECT `value` FROM emulator_settings WHERE `key`=%s" % Mysql.sql_text("hotel.bots.max.inventory" if kind_name == "bot" else "hotel.pets.max.inventory"))
	if found.has("error"):return {"error":"database_unavailable"}
	var maximum := 25 if found.rows.is_empty() else int(found.rows[0].value)
	var count: Dictionary = await database.query("SELECT COUNT(*) AS n FROM %s WHERE user_id=%d AND room_id=0" % ["bots" if kind_name == "bot" else "users_pets",uid])
	if count.has("error"):return {"error":"database_unavailable"}
	return {"error":"bot_inventory_full" if kind_name == "bot" else "pet_inventory_full"} if int(count.rows[0].n)>=maximum and str(account.rows[0].unlimited) != "1" else {}
func bot(uid: int,offer: Dictionary) -> Dictionary:
	var type := str(offer.get("catalog_name","")).replace("rentable_bot_","").replace("bot_","").replace("visitor_logger","visitor_log")
	if type not in ["generic","bartender","visitor_log"]:return {"error":"catalog_bot_type_unknown"}
	var data := {}
	for token in str(offer.get("extradata","")).split(";",false):
		if not token.contains(":"):continue
		var fields: PackedStringArray = Integer.java_split(token,":")
		if fields.size()<2:return {"error":"catalog_bot_definition_invalid"}
		data[fields[0]] = fields[1]
	for key in ["name","motto","figure","gender"]:
		if not data.has(key):return {"error":"catalog_bot_definition_invalid"}
	if str(data.gender).to_upper() not in ["M","F"]:return {"error":"catalog_bot_definition_invalid"}
	var created: Dictionary = await database.query("INSERT INTO bots(user_id,room_id,name,motto,figure,gender,type) VALUES(%d,0,%s,%s,%s,%s,%s)" % [uid,Mysql.sql_text(str(data.name)),Mysql.sql_text(str(data.motto)),Mysql.sql_text(str(data.figure)),Mysql.sql_text(str(data.gender).to_upper()),Mysql.sql_text(type)])
	return {"error":"database_unavailable"} if created.has("error") else {"items":[],"bots":[int(created.insert_id)]}
func pet(uid: int,base: Dictionary,now: int,context: Dictionary) -> Dictionary:
	var type: Variant = Integer.integer(str(base.item_name).to_lower().replace("a0 pet",""))
	if type == null:return {"error":"catalog_pet_definition_invalid"}
	var definition: Dictionary = await database.query("SELECT pet_type FROM pet_actions WHERE pet_type=%d LIMIT 1" % int(type))
	if definition.has("error"):return {"error":"database_unavailable"}
	if definition.rows.is_empty():return {"error":"catalog_pet_definition_missing"}
	var fields: PackedStringArray = Integer.java_split(str(context.get("extraData","")),"\n")
	if fields.size()<3:return {"error":"invalid_catalog_pet_data"}
	var race: Variant = Integer.integer(fields[1])
	if race == null:return {"error":"invalid_catalog_pet_data"}
	if str(context.get("layout","")) in ["pets","pets2","pets3"]:
		var limits: Dictionary = await database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN('hotel.pets.name.length.min','hotel.pets.name.length.max')")
		if limits.has("error"):return {"error":"database_unavailable"}
		var minimum := 0;var maximum := 0
		for entry in limits.rows:
			if str(entry.key).ends_with(".min"):minimum = int(entry.value)
			else:maximum = int(entry.value)
		if fields.size()!=3 or not pet_name(fields[0],minimum,maximum):return {"error":"invalid_catalog_pet_name"}
	var row := {"user_id":uid,"room_id":0,"name":fields[0],"type":int(type),"race":int(race),"color":fields[2],"created":now,"experience":0,"energy":0,"respect":0}
	if int(type) == 15:row.merge({"hair_style":-1,"hair_color":0,"saddle":"0","ride":"0"},true)
	elif int(type) == 16:
		row = seed.newborn(uid,now,0,false,uniform,choose);row.room_id = 0
	var columns: Array[String] = [];var values: Array[String] = []
	for key in row:columns.append("`"+str(key)+"`");values.append(Mysql.sql_text(str(row[key])) if row[key] is String else str(int(row[key])))
	var created: Dictionary = await database.query("INSERT INTO users_pets(%s) VALUES(%s)" % [",".join(columns),",".join(values)])
	return {"error":"database_unavailable"} if created.has("error") else {"items":[],"pets":[int(created.insert_id)]}
