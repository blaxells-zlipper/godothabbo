extends RefCounted
## CommandBuilder rows are fixed speech/effect data. Aliases and permissions
## are validated before publishing any new command index.
const Text = preload("res://room_text.gd")
const Numeric = preload("res://clothing_validation.gd")
var registry_ref: WeakRef
var registry:
	get:return registry_ref.get_ref()
func _init(parent):registry_ref = weakref(parent)

func prepare(registered: Array) -> Dictionary:
	var database = registry.database
	var schema: Dictionary = await database.query("SHOW COLUMNS FROM permissions")
	if schema.has("error"):return {"error":"plugin_permissions_unavailable"}
	var columns := {}
	for column in schema.rows:columns[str(column.Field)] = true
	var present: Dictionary = await database.query("SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='custom_commands'")
	if present.has("error"):return {"error":"plugin_command_templates_unavailable"}
	if present.rows.is_empty():return {"definitions":[],"columns":columns,"skipped":0}
	var rows: Dictionary = await database.query("SELECT id,name,permission,`keys`,user1,user2,effect1,effect2,duration1,duration2 FROM custom_commands ORDER BY id LIMIT 501")
	if rows.has("error"):return {"error":"plugin_command_templates_unavailable"}
	if rows.rows.size()>500:return {"error":"plugin_command_template_capacity"}
	var occupied := {}
	for definition in registry.commands.current_core_definitions+registered:
		for key in definition.aliases:occupied[str(key).to_lower()] = true
	var permission_key := RegEx.new();permission_key.compile("^cmd_[a-z0-9_]{1,60}$")
	var result: Array = [];var skipped := 0
	for row in rows.rows:
		var permission := str(row.permission)
		var safe_id: Variant = Numeric.integer(str(row.id))
		if safe_id==null or int(safe_id)<=0 or permission_key.search(permission)==null or not columns.has(permission):
			skipped += 1
			continue
		var aliases: Array = registry.aliases_for(str(row.keys)).filter(func(key):return not occupied.has(str(key).to_lower()))
		if aliases.is_empty() or not template_valid(row):
			skipped += 1
			continue
		for key in aliases:occupied[str(key).to_lower()] = true
		result.append({"class":"CustomCommand","qualified_class":"com.furnibuilder.commandbuilder.CustomCommand#"+str(int(safe_id)),"permission":permission,"aliases":aliases,"native_plugin":"CommandBuilder","template":{"say":[str(row.user1),str(row.user2)],"effects":[int(row.effect1),int(row.effect2)],"duration":[int(row.duration1),int(row.duration2)]}})
	return {"definitions":result,"columns":columns,"skipped":skipped}

static func template_valid(row: Dictionary) -> bool:
	for field in ["user1","user2"]:
		if Text.java_length(str(row[field]))>255 or str(row[field]).to_utf8_buffer().has(0):return false
	for field in ["effect1","effect2","duration1","duration2"]:
		if Numeric.integer(str(row[field]))==null:return false
	return int(row.effect1)>=0 and int(row.effect2)>=0 and int(row.duration1)>=-1 and int(row.duration2)>=-1

func execute(f: Dictionary,definition: Dictionary,args: PackedStringArray) -> Dictionary:
	var owner = registry.commands
	if definition["class"]=="UpdateCommandsCommand":
		var result: Dictionary = await registry.refresh(owner.p10.current.bind(f))
		if result.has("error"):return result
		var notice: String = await owner.p10.text("custom.commands.cmd_update_commands.success","Comandos personalizados actualizados.")
		if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),notice)
		result.success = true
		return result
	if args.size()!=2:return {"success":true,"unchanged":true}
	var template: Dictionary = definition.template
	var target: Dictionary = owner.p10.actors.actor_named(f.room,args[1])
	if target.is_empty() or int(target.id)==int(f.uid):
		var key := "custom.commands.not_found" if target.is_empty() else "custom.commands.yourself"
		var line: String = await owner.p10.text(key,"No se encontró a %username%." if target.is_empty() else "Elige a otro jugador.",{"username":args[1]})
		if owner.p10.current(f):owner.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),line,34)
		return {"success":true,"unchanged":true}
	if owner.p10.chat==null:return {"error":"core_chat_authority_required"}
	var other: Dictionary = owner.p10.frame(int(target.id),int(target.peer),int(f.roomId))
	if other.has("error"):return other
	var speakers: Array = [f,other]
	for i in range(2):
		if not owner.p10.current(f) or not owner.p10.current(other):return {"error":"native_command_session_required"}
		var message := str(template.say[i]).replace("%user1%",str(f.actor.name)).replace("%user2%",str(target.name))
		if message.is_empty():continue
		var channel: Dictionary = speakers[i]
		var outcome: Dictionary = await owner.p10.chat.execute(int(channel.uid),int(channel.peer),{"kind":"talk","message":message},true)
		if outcome.has("error") and str(outcome.error) in ["database_unavailable","database_commit_uncertain","room_session_required","room_connection_closed"]:return outcome
	if not owner.p10.current(f) or not owner.p10.current(other):return {"error":"native_command_session_required"}
	if f.room.get("allow_effects",true):
		for i in range(2):
			var effect := int(template.effects[i])
			if effect==0:continue
			var actor: Dictionary = speakers[i].actor
			owner.rooms.walk_effects.give(f.room,actor,effect)
			if int(template.duration[i])>=0:actor.effect_due = owner.moderation.now()+int(template.duration[i])
	return {"success":true,"template":str(definition.qualified_class)}
