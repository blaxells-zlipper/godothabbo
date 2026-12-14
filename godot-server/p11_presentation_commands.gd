extends RefCounted
## Catalogue furniture lookup, installed command help, and AFK room behavior.
const Activity = preload("res://room_activity_rules.gd")
const Numeric = preload("res://clothing_validation.gd")
const Inventory = preload("res://room_inventory.gd")
const Mysql = preload("res://mysql.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()

func _init(owner):
	registry_ref = weakref(owner)
	var rooms = owner.commands.rooms
	rooms.runtime.cycle.connect(cycle)
	rooms.runtime.idle_changed.connect(idle_changed)

func execute(f: Dictionary,definition: Dictionary,_args: PackedStringArray) -> Dictionary:
	var owner = registry.commands
	match str(definition["class"]):
		"DiscordCommand":
			var hint: String = await owner.p10.text("discord.cmd_discord_link.message","")
			if hint.is_empty():return {"success":true,"unchanged":true}
			if not owner.p10.current(f):return {"error":"native_command_session_required"}
			if owner.p10.chat==null:return {"error":"core_chat_authority_required"}
			var outcome: Dictionary = await owner.p10.chat.execute(int(f.uid),int(f.peer),{"kind":"talk","message":hint,"bubble":26},true,true)
			return outcome if outcome.has("error") else {"success":true,"said":outcome.get("delivered",false)}
		"FindFurniCommand","FurniDataCommand":
			var inspect: bool = definition["class"]=="FurniDataCommand"
			var flag := "plugin_inspect_furni" if inspect else "plugin_find_furni"
			var prefix := "furnidata.cmd_furnidata." if inspect else "findfurni.cmd_findfurni."
			var active := not bool(f.actor.get(flag,false))
			var instruction := "Selecciona un mueble de la sala para ver sus datos." if inspect else "Selecciona un mueble de la sala para buscar su página."
			var line: String = await owner.p10.text(prefix+("on" if active else "off"),instruction if active else "Modo de muebles desactivado.")
			if not owner.p10.current(f):return {"error":"native_command_session_required"}
			f.actor[flag] = active
			if active:f.actor.erase("plugin_find_furni" if inspect else "plugin_inspect_furni")
			owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line)
			return {"success":true,"active":active}
		"CommandsCommand","CmdCommand":return await list_commands(f)
		"AfkCommand":
			if not f.actor.get("idle",false):mark_afk(f.room,f.actor,true)
			return {"success":true}
	return {"error":"plugin_command_unavailable"}

func list_commands(f: Dictionary) -> Dictionary:
	var owner = registry.commands
	var shown: Array[String] = []
	var room := int(f.roomId);var uid := int(f.uid)
	var selected: Dictionary = await owner.database.query("SELECT p.id,p.acc_placefurni,p.acc_anyroomowner,r.guild_id,r.owner_id,EXISTS(SELECT 1 FROM room_rights x WHERE x.room_id=r.id AND x.user_id=u.id) AS rights FROM users u JOIN permissions p ON p.id=u.rank JOIN rooms r ON r.id=%d WHERE u.id=%d" % [room,uid])
	if selected.has("error"):return {"error":"database_unavailable"}
	if selected.rows.size()!=1:return {"error":"command_permission_denied"}
	var role: Dictionary = selected.rows[0]
	var rights := int(role.owner_id)==uid or int(role.rights)!=0 or str(role.acc_placefurni)=="1" or str(role.acc_anyroomowner)=="1"
	if not rights and int(role.guild_id)>0 and owner.rooms.groups!=null and owner.rooms.groups.enabled:
		var shared: Dictionary = await owner.rooms.groups.rights(int(role.guild_id),uid)
		if shared.has("error"):return shared
		rights = shared.get("allowed",false)
	# The MySQL protocol client bounds result width. Query only the relevant
	# installed permission fields, in batches that stay below that limit.
	var fields: Array[String] = []
	for definition in owner.definitions:
		var field := str(definition.permission)
		if owner.permission_columns.has(field) and not fields.has(field):fields.append(field)
	for offset in range(0,fields.size(),80):
		var batch: Array = fields.slice(offset,mini(offset+80,fields.size()))
		var projected: String = ",".join(batch.map(func(field):return "`"+str(field).replace("`","``")+"`"))
		var loaded: Dictionary = await owner.database.query("SELECT %s FROM permissions WHERE id=%d LIMIT 1" % [projected,int(role.id)])
		if loaded.has("error"):return {"error":"database_unavailable"}
		if loaded.rows.size()!=1:return {"error":"command_permission_denied"}
		role.merge(loaded.rows[0])
	var commands: Array[Dictionary] = []
	var keys: Array[String] = []
	for definition in owner.definitions:
		if definition.aliases.is_empty() or (not definition.has("native_plugin") and not owner.implemented(str(definition["class"]))):continue
		var permission := str(role.get(str(definition.permission),"0"))
		if definition.permission!=null and permission!="1" and (permission!="2" or not rights):continue
		var alias: String = str(definition.aliases[0])
		if not is_same(owner.aliases.get(alias.to_lower()),definition):continue
		var key := "commands.description."+str(definition.permission) if definition.permission!=null else ""
		commands.append({"key":key,"fallback":":"+alias})
		if not key.is_empty() and not keys.has(key):keys.append(key)
	var descriptions := {}
	if not keys.is_empty():
		var values: Dictionary = await owner.database.query("SELECT `key`,value FROM emulator_texts WHERE `key` IN (%s)" % ",".join(keys.map(func(key):return Mysql.sql_text(key))))
		if values.has("error"):return {"error":"database_unavailable"}
		for row in values.rows:descriptions[str(row.key)] = str(row.value)
	for command in commands:
		var label: String = descriptions.get(command.key,command.fallback)
		if not shown.has(label):shown.append(label)
	shown.sort()
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	owner.notice(int(f.peer),"\n".join(shown))
	return {"success":true,"commands":shown}

func find_item(uid: int,peer: int,rid: int,item: Dictionary,state: Variant = 1) -> Dictionary:
	var owner = registry.commands
	var f: Dictionary = owner.p10.frame(uid,peer,rid)
	if f.has("error"):return f
	if f.actor.get("plugin_inspect_furni",false):return await describe_item(f,item,state)
	if not f.actor.get("plugin_find_furni",false):return {}
	if item.is_empty():return {"backend":"godot","found":false}
	var account: Dictionary = await owner.moderation.account(uid)
	if account.has("error"):return account
	var found: Dictionary = await owner.database.query("SELECT c.id AS offerId,p.id AS pageId,p.caption FROM catalog_items c JOIN catalog_pages p ON p.id=c.page_id WHERE CAST(c.item_ids AS CHAR)='%d' AND p.enabled='1' AND p.visible='1' AND p.min_rank<=%d ORDER BY c.id LIMIT 1" % [int(item.item_id),int(account.rank)])
	if found.has("error"):return {"error":"database_unavailable"}
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	if found.rows.is_empty():return {"backend":"godot","found":false}
	var offer: Dictionary = found.rows[0]
	var message: String = await owner.p10.text("findfurni.cmd_findfurni.clicked","El mueble está disponible en el catálogo.")
	if not owner.p10.current(f):return {"error":"native_command_session_required"}
	owner.event.emit([peer],"commands.find_furni",{"pageId":int(offer.pageId),"offerId":int(offer.offerId),"message":message,"name":str(offer.caption)})
	return {"backend":"godot","found":true,"pageId":int(offer.pageId)}

func describe_item(f: Dictionary,item: Dictionary,state: Variant) -> Dictionary:
	if item.is_empty():return {"backend":"godot","found":false}
	var owner = registry.commands
	var rows: Dictionary = await owner.database.query("SELECT %s,b.allow_gift,b.allow_recycle,b.allow_marketplace_sell,b.allow_inventory_stack,b.vending_ids FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d" % [Inventory.COLUMNS,int(item.id),int(f.roomId)])
	if rows.has("error"):return {"error":"database_unavailable"}
	if rows.rows.size()!=1:return {"backend":"godot","found":false}
	if not owner.p10.current(f) or not f.actor.get("plugin_inspect_furni",false):return {"error":"native_command_session_required"}
	var value: Dictionary = rows.rows[0]
	var lines: PackedStringArray = ["Información del mueble "+str(value.public_name),"Definición del mueble"]
	for field in ["item_id","sprite_id","width","length","stack_height","allow_stack","allow_walk","allow_sit","allow_lay","allow_recycle","allow_trade","allow_marketplace_sell","allow_gift","allow_inventory_stack","interaction_type","interaction_modes_count","vending_ids","effect_id_male","effect_id_female","multiheight"]:
		lines.append("%s: %s" % [field,str(value[field])])
	lines.append("Mueble colocado")
	for field in ["id","user_id","x","y","z"]:lines.append("%s: %s" % [field,str(value[field])])
	var inspected_state: Variant = Numeric.integer(str(state))
	lines.append("Estado: %d" % (1 if inspected_state==null else int(inspected_state)))
	owner.notice(int(f.peer),"\n".join(lines))
	return {"backend":"godot","found":true,"itemId":int(item.id),"inspected":true}

func mark_afk(room: Dictionary,actor: Dictionary,set_idle: bool) -> void:
	var owner = registry.commands
	actor.plugin_afk = true
	if set_idle:owner.rooms.runtime.set_idle(room,actor,true)
	if room.get("allow_effects",true):owner.rooms.walk_effects.give(room,actor,565)

func idle_changed(id: int,uid: int,value: bool) -> void:
	if value:return
	var owner = registry.commands
	if owner==null:return
	var room: Dictionary = owner.rooms.runtime.rooms.get(id,{})
	var actor: Dictionary = room.get("actors",{}).get(uid,{})
	if not actor.erase("plugin_afk"):return
	if int(owner.rooms.walk_effects.effect(actor))==565:owner.rooms.walk_effects.give(room,actor,0)

func cycle(id: int,odd: bool) -> void:
	if not odd:return
	var owner = registry.commands
	if owner==null or not owner.moderation.enabled:return
	var room: Dictionary = owner.rooms.runtime.rooms.get(id,{})
	if room.is_empty():return
	for actor in room.actors.values():
		if actor.get("idle",false) and not actor.get("plugin_afk",false) and owner.rooms.activity.automatic and int(actor.get("idle_timer",0)) in [Activity.IDLE_CYCLES+1,Activity.IDLE_CYCLES+2]:
			mark_afk(room,actor,false)
