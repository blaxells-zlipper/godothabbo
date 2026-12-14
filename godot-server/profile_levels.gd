extends RefCounted
## Owned name styles and visible level from the installed LevelSystem plugin.
const Rules = preload("res://room_catalog.gd")
const Receipts = preload("res://native_receipts.gd")
const Pass = preload("res://profile_level_pass.gd")
const RECEIPT_KIND := "level-style-command"
const STYLES := {
	"prefixId":{"column":"ls_prefix_id","query":"SELECT DISTINCT d.id,d.name,d.prefix FROM ls_prefixes_owned o JOIN ls_prefixes d ON d.id=o.prefix_id WHERE o.user_id=%d ORDER BY d.id"},
	"colorId":{"column":"ls_name_color_id","query":"SELECT DISTINCT d.id,d.name,d.type,d.color1,d.color2 FROM ls_name_colors_owned o JOIN ls_name_colors d ON d.id=o.name_color_id WHERE o.user_id=%d ORDER BY d.id"},
}
var profile_ref: WeakRef
var profile:
	get:return profile_ref.get_ref()
func _init(owner):profile_ref = weakref(owner)

func configuration() -> Dictionary:
	var result: Dictionary = await profile.database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('level.activated','level.experience','level.max','level.prefix','level.name_colors_prefixes.enabled','level.buy_pass.currency_type','level.buy_pass.currency_amount')")
	if result.has("error"):return {"error":"database_unavailable"}
	var values := {}
	for row in result.rows:values[str(row.key)] = str(row.value)
	return {"active":str(values.get("level.activated","0")) in ["1","true"],"step":int(values.get("level.experience",0)),"maximum":int(values.get("level.max",0)),"format":str(values.get("level.prefix","[%level%] ")),"styling":str(values.get("level.name_colors_prefixes.enabled","1")) in ["1","true"],"passPrice":int(values.get("level.buy_pass.currency_amount",0)),"passCurrency":int(values.get("level.buy_pass.currency_type",-2))}

func state(uid: int,config: Dictionary,lock := false) -> Dictionary:
	if config.step<=0 or config.maximum<=0:return {"error":"level_system_configuration_invalid"}
	var result: Dictionary = await profile.database.query("SELECT ls_experience,ls_prefix_id,ls_name_color_id,ls_show_level,ls_pass FROM users WHERE id=%d%s" % [uid," FOR UPDATE" if lock else ""])
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.size()!=1:return {"error":"profile_not_found"}
	var user: Dictionary = result.rows[0];var experience := maxi(0,int(user.ls_experience));var level := floori(float(experience)/float(config.step))
	var active := {"backend":"godot","active":true,"experience":experience,"level":level,"step":int(config.step),"maximum":int(config.maximum),"cycleExperience":experience%int(config.step),"levelFormat":str(config.format),"levelPrefix":str(config.format).replace("%level%",str(level)),"showLevel":str(user.ls_show_level)=="1","hasPass":str(user.ls_pass)=="1","styling":bool(config.styling),"prefixId":int(user.ls_prefix_id),"colorId":int(user.ls_name_color_id),"choices":{}}
	if config.passPrice>0 and config.passCurrency>=-1:active.passOffer = {"price":int(config.passPrice),"currency":int(config.passCurrency)}
	if config.styling:
		for style in STYLES:
			result = await profile.database.query(str(STYLES[style].query) % uid)
			if result.has("error"):return {"error":"database_unavailable"}
			active.choices[style] = result.rows
	return active

func execute(uid: int,peer: int,method: String,params: Dictionary,guard := Callable(),request := "") -> Dictionary:
	if profile.social.peer(uid)!=peer:return {"error":"native_profile_session_required"}
	var config := await configuration()
	if config.has("error"):return config
	if not config.active:return {"backend":"godot","active":false} if method=="profile.level.state" else {"error":"level_system_not_enabled"}
	if method=="profile.level.state":return await state(uid,config)
	if method=="profile.level.pass.buy":return await Pass.buy(profile,uid,peer,params,config)
	if method!="profile.level.save":return {"error":"unknown_profile_method"}
	if params.has("showLevel") and not params.showLevel is bool:return {"error":"invalid_level_style"}
	if (await profile.database.begin()).has("error"):return {"error":"database_unavailable"}
	var caller: Dictionary = await profile.moderation.account(uid,true,false)
	if caller.has("error"):return await profile.moderation.abort(str(caller.error))
	var receipts := Receipts.new(profile.database);var identity := {}
	if guard.is_valid():
		if not Receipts.valid(request) or not guard.call():return await profile.moderation.abort("command_context_changed")
		for key in ["prefixId","colorId","showLevel","toggleShowLevel"]:
			if params.has(key):identity[key] = params[key]
		var previous := await receipts.lookup(uid,request,RECEIPT_KIND,identity)
		if previous.has("error"):return await profile.moderation.abort(str(previous.error))
		if previous.has("receipt"):
			await profile.database.rollback();return previous.receipt
	var current := await state(uid,config,true)
	if current.has("error"):return await profile.moderation.abort(str(current.error))
	var changes: PackedStringArray = []
	for style in STYLES:
		if not params.has(style):continue
		if not config.styling or not Rules.integer(params[style]) or int(params[style])<0:return await profile.moderation.abort("invalid_level_style")
		var id := int(params[style])
		if id>0 and not current.choices[style].any(func(row):return int(row.id)==id):return await profile.moderation.abort("level_style_not_owned")
		current[style] = id
		changes.append("`%s`=%d" % [str(STYLES[style].column),id])
	if params.has("showLevel") or (guard.is_valid() and params.get("toggleShowLevel",false)==true):
		current.showLevel = bool(params.get("showLevel",not current.showLevel));changes.append("ls_show_level='%d'" % int(current.showLevel))
	if changes.is_empty():return await profile.moderation.abort("invalid_level_style")
	if not await profile.moderation.write("UPDATE users SET %s WHERE id=%d" % [",".join(changes),uid]):return await profile.moderation.abort()
	if guard.is_valid():
		var receipt := {"backend":"godot","success":true,"prefixId":current.prefixId,"colorId":current.colorId,"showLevel":current.showLevel}
		var saved := await receipts.save(uid,request,RECEIPT_KIND,identity,receipt)
		if saved.has("error"):return await profile.moderation.abort(str(saved.error))
	if profile.social.peer(uid)!=peer:return await profile.moderation.abort("native_profile_session_required")
	if guard.is_valid() and not guard.call():return await profile.moderation.abort("command_context_changed")
	if (await profile.database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	current.success = true
	return current
