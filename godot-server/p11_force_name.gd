extends RefCounted
## The staff command shares the profile's original-table rename and publication.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const CHARACTERS := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890_-=!?@:,."
var registry_ref: WeakRef
var profiles

func _init(registry):registry_ref = weakref(registry)

func execute(frame: Dictionary,definition: Dictionary,args: PackedStringArray,request: String) -> Dictionary:
	if profiles==null:return {"error":"profile_authority_required"}
	var registry = registry_ref.get_ref()
	var commands = registry.commands
	if args.size()!=3:return await commands.p10.unchanged(frame,"name.cmd_forcename.parameters","Usa :forcename <usuario> <nombre nuevo>.")
	var stage: Dictionary = await registry.transactions.begin(frame,definition,args,request,[])
	if stage.has("error"):return stage
	if stage.has("receipt"):return stage.receipt
	var found: Dictionary = await commands.find_user(args[1])
	if found.has("error"):return await commands.p10.abort(str(found.error))
	var uid := int(found.id)
	var peer: int = commands.social.peer(uid)
	if peer<=0:return await commands.p10.abort("command_target_not_online")
	var target: Dictionary = await commands.moderation.account(uid,true)
	if target.has("error"):return await commands.p10.abort(str(target.error))
	var configured: Dictionary = await commands.database.query("SELECT value FROM emulator_settings WHERE `key`='name.cmd_forcename.char_check' LIMIT 1")
	if configured.has("error"):return await commands.p10.abort()
	var strict: bool = configured.rows.is_empty() or str(configured.rows[0].value).to_lower() in ["1","true"]
	var name := str(args[2])
	if not acceptable(name,strict):return await commands.p10.abort("invalid_profile_name")
	var used: Dictionary = await commands.database.query("SELECT id FROM users WHERE username=%s LIMIT 1 FOR UPDATE" % Mysql.sql_text(name))
	if used.has("error"):return await commands.p10.abort()
	if not used.rows.is_empty():return await commands.p10.abort("username_exists")
	var result: Dictionary = await profiles.stage_name(uid,str(target.username),name)
	if result.has("error"):return await commands.p10.abort(str(result.error))
	if commands.social.peer(uid)!=peer:return await commands.p10.abort("command_target_not_online")
	result = await registry.transactions.commit(frame,definition,stage,request,uid,result)
	if result.has("error"):return result
	profiles.publish_name(uid,peer,name)
	commands.bank.whisper(int(frame.uid),int(frame.peer),int(frame.roomId),await commands.p10.text("name.cmd_forcename.success","Nombre actualizado."),0)
	return result

static func acceptable(name: String,strict: bool) -> bool:
	if name.is_empty() or Text.java_length(name)>(15 if strict else 25):return false
	for character in name:
		if (strict and character not in CHARACTERS) or character.unicode_at(0)<33 or character.unicode_at(0)>65535:return false
	return true
