extends RefCounted
## A saved preset changes the player's current appearance. Equipment ownership
## and equipped stat bonuses are independent of the cosmetic preset.
const Mysql = preload("res://mysql.gd")
const Clothing = preload("res://clothing_validation.gd")
const Equipment = preload("res://equipment.gd")
const Text = preload("res://room_text.gd")
const Rules = preload("res://room_catalog.gd")
var profile_ref: WeakRef
var profile:
	get:return profile_ref.get_ref()
var validator = Clothing.new()
func _init(owner):profile_ref = weakref(owner)
static func valid_slot(value: Variant) -> bool:return Rules.integer(value) and int(value)>=0 and int(value)<=100
static func valid_look(value: String) -> bool:
	if value.is_empty() or Text.java_length(value)>256 or value.to_utf8_buffer().has(0):return false
	var pattern := RegEx.new()
	pattern.compile("^[a-z][a-z0-9_]{0,15}-[0-9]{1,10}(-[0-9]{1,10})*(\\.[a-z][a-z0-9_]{0,15}-[0-9]{1,10}(-[0-9]{1,10})*)*$")
	return pattern.search(value)!=null
func apply(uid: int,params: Dictionary) -> Dictionary:
	if not valid_slot(params.get("slot")):return {"error":"invalid_wardrobe_slot"}
	var database = profile.database
	var selected: Dictionary = await database.query("SELECT look,gender FROM users_wardrobe WHERE user_id=%d AND slot_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % [uid,int(params.slot)])
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.is_empty():return {"error":"wardrobe_slot_empty"}
	if selected.rows.size()>1:return {"error":"ambiguous_wardrobe_slot"}
	var look := str(selected.rows[0].look)
	var gender := str(selected.rows[0].gender).to_upper()
	if not valid_look(look) or gender not in ["M","F"]:return {"error":"invalid_wardrobe_look"}
	var settings: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.users.clothingvalidation.onchangelooks'")
	if settings.has("error"):return {"error":"database_unavailable"}
	if not settings.rows.is_empty() and str(settings.rows[0].value).to_lower() in ["1","true"]:
		var entitlements := await validator.account(uid,database,profile.moderation.now())
		if entitlements.has("error"):return entitlements
		look = validator.validate(look,gender,int(entitlements.clubUntil)>profile.moderation.now(),entitlements.owned)
		if not valid_look(look):return {"error":"invalid_wardrobe_look"}
	if not await profile.moderation.write("UPDATE users SET look=%s,gender=%s WHERE id=%d" % [Mysql.sql_text(look),Mysql.sql_text(gender),uid]):return {"error":"database_unavailable"}
	var current: Dictionary = await database.query("SELECT base_figure FROM world_equipment_state WHERE user_id=%d FOR UPDATE" % uid)
	if current.has("error"):return {"error":"database_unavailable"}
	if not current.rows.is_empty():
		var appearance := ".".join([Equipment.traits(look,true),Equipment.traits(str(current.rows[0].base_figure),false)].filter(func(value):return not value.is_empty()))
		var saved: Dictionary = await database.query("UPDATE world_equipment_state SET figure=%s,base_figure=%s,revision=revision+1 WHERE user_id=%d" % [Mysql.sql_text(look),Mysql.sql_text(appearance),uid])
		if saved.has("error"):return {"error":"database_unavailable"}
	var award: Dictionary = await profile.progression.awards.progress(uid,"AvatarLooks")
	if award.has("error"):return award
	return {"success":true,"applied":true,"slot":int(params.slot),"figure":look,"gender":gender,"awards":[award]}
