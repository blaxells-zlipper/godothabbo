extends RefCounted
## Explicit registry of installed native command adapters. Reload preparation
## reads only declarative data and replaces the live alias index in one step.
const Mysql = preload("res://mysql.gd")
const Text = preload("res://room_text.gd")
const Catalogue = "res://data/p11-plugin-commands.json"
var owner_ref: WeakRef
var commands:
	get:return owner_ref.get_ref()
var database
var groups: Array = []
var definitions: Array = []
var generation := 0
var busy := false
var attempted_bootstrap := false
var dice
var social
var presentation
var builder
var transactions
var economy
var room_commands
var levels
var room_sale
var force_name
var packs
var shadow_bans
var staff
var pickup

func _init(owner):
	owner_ref = weakref(owner);database = owner.database
	groups = JSON.parse_string(FileAccess.get_file_as_string(Catalogue))
	definitions = declared({})
	dice = preload("res://p11_dice_commands.gd").new(self)
	social = preload("res://p11_social_commands.gd").new(self)
	presentation = preload("res://p11_presentation_commands.gd").new(self)
	builder = preload("res://p11_command_templates.gd").new(self)
	transactions = preload("res://p11_plugin_transactions.gd").new(owner)
	economy = preload("res://p11_economy_commands.gd").new(self)
	room_commands = preload("res://p11_room_commands.gd").new(self)
	levels = preload("res://p11_level_commands.gd").new(self)
	room_sale = preload("res://p11_room_sale_commands.gd").new(self)
	force_name = preload("res://p11_force_name.gd").new(self)
	packs = preload("res://p11_pack_commands.gd").new(self)
	shadow_bans = preload("res://p16_shadow_bans.gd").new(self)
	staff = preload("res://p11_staff_commands.gd").new(self)
	pickup = preload("res://p11_pickup_commands.gd").new(self)

static func aliases_for(value: String) -> Array:
	var result: Array = []
	for alias in value.split(";",false):
		if alias.is_empty() or Text.java_length(alias)>80 or not alias[0].to_lower() in "abcdefghijklmnopqrstuvwxyz":continue
		if alias.contains(" ") or alias.contains("\n") or alias.contains("\t") or alias.contains("\r") or alias.to_utf8_buffer().has(0):continue
		if not result.any(func(existing):return str(existing).nocasecmp_to(alias)==0):result.append(alias)
	return result

func declared(texts: Dictionary) -> Array:
	var rows: Array = []
	for plugin in groups:
		for value in plugin.commands:
			var row: Dictionary = value.duplicate(true);row.native_plugin = str(plugin.id)
			var key := str(row.get("text_key",""))
			var override: String = str(texts.get(key,""))
			row.aliases = aliases_for(override if texts.has(key) else ";".join(row.aliases))
			# The installed text overlaps both commands. Keep the account-only
			# variant accessible without granting the IP-wide operation.
			if str(row["class"])=="ShadowBanCommand" and row.aliases.has("ipshadowban"):
				row.aliases.erase("ipshadowban")
				if not row.aliases.has("shadowban"):row.aliases.append("shadowban")
			rows.append(row)
	return rows

func prepare() -> Dictionary:
	var quoted: Array[String] = []
	for plugin in groups:
		for row in plugin.commands:
			if row.get("text_key") is String:quoted.append(Mysql.sql_text(row.text_key))
	var configured: Dictionary = await database.query("SELECT `key`,value FROM emulator_texts WHERE `key` IN (%s) ORDER BY `key`" % ",".join(quoted))
	if configured.has("error"):return {"error":"plugin_alias_storage_unavailable"}
	var texts := {}
	for row in configured.rows:
		if texts.has(str(row.key)):return {"error":"ambiguous_plugin_alias_setting"}
		texts[str(row.key)] = str(row.value)
	var rows := declared(texts)
	var templates: Dictionary = await builder.prepare(rows)
	if templates.has("error"):return templates
	rows.append_array(templates.definitions)
	return {"definitions":rows,"texts":texts,"columns":templates.columns,"skipped":templates.skipped}

func refresh(guard: Callable = Callable()) -> Dictionary:
	if busy:return {"error":"plugin_reload_busy"}
	busy = true
	var staged: Dictionary = await prepare()
	if not staged.has("error"):
		if guard.is_valid() and not guard.call():staged = {"error":"native_command_session_required"}
		else:
			definitions = staged.definitions
			commands.install_plugin_definitions(definitions)
			commands.permission_columns = staged.columns
			generation += 1
			attempted_bootstrap = true
			staged = {"plugins":groups.size(),"registered":definitions.size(),"generation":generation,"skippedTemplates":int(staged.skipped)}
	busy = false
	return staged

func bootstrap() -> void:
	if attempted_bootstrap:return
	attempted_bootstrap = true
	await refresh()

func print_plugins(f: Dictionary,_args: PackedStringArray,_key: String) -> Dictionary:
	var lines: Array[String] = ["Complementos activos en Godot (%d)" % groups.size(),""]
	var result: Array = []
	for row in groups:
		lines.append("%s — %s" % [str(row.name),str(row.author)])
		result.append({"name":str(row.name),"author":str(row.author),"native":true,"commands":row.commands.size()})
	if not commands.p10.current(f):return {"error":"native_command_session_required"}
	commands.notice(int(f.peer),"\n".join(lines))
	return {"handled":true,"success":true,"plugins":result,"generation":generation}

func reload_plugins(f: Dictionary,_args: PackedStringArray,_key: String) -> Dictionary:
	var result := await refresh(commands.p10.current.bind(f))
	if result.has("error"):return result
	var line: String = await commands.p10.text("commands.succes.cmd_update_plugins","Se recargaron %count% complementos nativos.",{"count":int(result.plugins)})
	if commands.p10.current(f):commands.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line,34)
	return result

func execute(definition: Dictionary,uid: int,peer: int,rid: int,args: PackedStringArray,request: String) -> Dictionary:
	var f: Dictionary = commands.p10.frame(uid,peer,rid)
	if f.has("error"):return f
	var kind := str(definition["class"])
	match str(definition.native_plugin):
		"Bank":return await commands.bank.execute(uid,peer,rid,kind,args,request)
		"BuildHeight","SetRotation","SetState":return await commands.building.execute(uid,peer,rid,kind,args)
		"CloseRoom","WallsToggle":return await commands.room_options.execute(uid,peer,rid,kind,args)
		"CustomChats":return await commands.room_actors.execute(uid,peer,rid,kind,args)
		"Dice","Rigging":return await dice.execute(f,definition,args,request)
		"GroupWhisper","Invite","JavascriptMention","ModTag":return await social.execute(f,definition,args,request)
		"CommandBuilder":return await builder.execute(f,definition,args)
		"ConvertDuckets","CurrencyCommands","Points","GiveInventory":return await economy.execute(f,definition,args,request)
		"Carpet","Pyramid","TpToMe","WarpDoor","fun-commands-1":return await room_commands.execute(f,definition,args,request)
		"LevelSystem":return await levels.execute(f,definition,args,request)
		"JavascriptSellRoom":return await room_sale.execute(f,definition,args,request)
		"RedeemItems":return await commands.p10.inventories.execute(f,"RedeemCommand",args,request,definition)
		"ForceName":return await force_name.execute(f,definition,args,request)
		"Packs":return await packs.execute(f,definition,args,request)
		"IpShadowBan":return await shadow_bans.execute(f,definition,args,request)
		"CataloguePage","PrivateLogs","KickCommand","game-command-1":return await staff.execute(f,definition,args,request)
		"Pickup":return await pickup.execute(f,definition,args,request)
		_:return await presentation.execute(f,definition,args)
