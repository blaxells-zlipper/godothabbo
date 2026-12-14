extends RefCounted
## Reload the Godot manager that owns each installed command. Managers that
## read SQL on request validate their sources and invalidate their open views.
const SOURCES := {
	"UpdateAchievements":["achievements"],
	"UpdateCalendarCommand":["calendar_campaigns","calendar_rewards"],
	"UpdateCatalogCommand":["catalog_pages","catalog_items","crafting_recipes","crafting_recipes_ingredients","crafting_altars_recipes","catalog_clothing","gift_wrappers","recycler_prizes","catalog_target_offers"],
	"UpdateGuildPartsCommand":["guilds_elements"],
	"UpdateNavigatorCommand":["navigator_flatcats","room_models","room_models_custom"],
	"UpdatePollsCommand":["polls","polls_questions"],
}
const CONFIG_DEFAULTS := {
	"hotel.rooms.auto.idle":"0","hotel.roomuser.idle.not_dancing.ignore.wired_idle":"0",
	"hotel.rooms.handitem.time":"10","hotel.room.rollers.norules":"0","hotel.room.rollers.roll_avatars.max":"1",
	"pyramids.max.delay":"5","hotel.users.clothingvalidation.onfballgate":"0",
	"wired.custom.enabled":"0","wired.effect.teleport.delay":"500","wired.chaining.on":"0",
	"pathfinder.step.maximum.height":"1","pathfinder.step.allow.falling":"0",
	"pathfinder.execution_time.milli":"25","pathfinder.max_execution_time.enabled":"0",
}
const NOTICES := {
	"UpdateAchievements":"commands.succes.cmd_update_achievements.updated",
	"UpdateCalendarCommand":"commands.success.cmd_update_calendar",
	"UpdateCatalogCommand":"commands.succes.cmd_update_catalog",
	"UpdateConfigCommand":"commands.succes.cmd_update_config",
	"UpdateItemsCommand":"commands.succes.cmd_update_items",
	"UpdateNavigatorCommand":"commands.succes.cmd_update_navigator",
	"UpdatePetDataCommand":"commands.succes.cmd_update_pet_data",
	"UpdatePollsCommand":"commands.succes.cmd_update_polls",
	"UpdateTextsCommand":"commands.succes.cmd_update_texts",
}
var server_ref: WeakRef
var server:
	get:return server_ref.get_ref()
func _init(host):
	server_ref = weakref(host)
	var handlers: Dictionary = host.commands.p10.system_commands.reload_handlers
	for kind in SOURCES.keys()+["UpdateConfigCommand","UpdateItemsCommand","UpdatePetDataCommand","UpdateBotsCommand","UpdateTextsCommand"]:
		handlers[kind] = execute.bind(kind)

func sources(tables: Array) -> Dictionary:
	var rows := {}
	for table in tables:
		var value: Dictionary = await server.database.query("SELECT COUNT(*) AS total FROM `%s`" % str(table))
		if value.has("error"):return {"error":"database_unavailable"}
		rows[str(table)] = int(value.rows[0].total)
	return {"sources":rows}

func execute(frame: Dictionary,_args: PackedStringArray,_key: String,kind: String) -> Dictionary:
	var result: Dictionary
	match kind:
		"UpdateTextsCommand":result = await server.commands.refresh_aliases()
		"UpdatePetDataCommand":result = await reload_pets()
		"UpdateBotsCommand":result = await reload_bots()
		"UpdateConfigCommand":result = await reload_config()
		"UpdateItemsCommand":result = await reload_items()
		_:result = await sources(SOURCES[kind])
	if result.has("error"):return result
	if kind=="UpdateGuildPartsCommand":server.groups.decoration_cache.clear()
	var readers: Array = []
	for uid in server.social.sessions:
		var peer := int(server.social.peer(int(uid)))
		if peer>0:readers.append(peer)
	if not readers.is_empty():server.room_event(readers,"commands.definitions_reloaded",{"command":kind})
	if NOTICES.has(kind) and server.commands.p10.current(frame):
		var texts: Dictionary = await server.database.query("SELECT value FROM emulator_texts WHERE `key`=%s LIMIT 1" % preload("res://mysql.gd").sql_text(NOTICES[kind]))
		if not texts.has("error") and not texts.rows.is_empty():server.commands.notice(int(frame.peer),str(texts.rows[0].value))
	result.operation = kind
	return result

func reload_pets() -> Dictionary:
	var simulation = server.native_rooms.companions.simulation
	var old: Dictionary = simulation.definitions;var vocals: Dictionary = simulation.vocals
	simulation.definitions = {};simulation.vocals = {}
	var ready: Dictionary = await simulation.configure()
	if ready.has("error"):simulation.definitions = old;simulation.vocals = vocals;return ready
	return {"species":simulation.definitions.size()}

func reload_bots() -> Dictionary:
	var butlers = server.native_rooms.companions.bots.butlers
	var old_definitions: Array = butlers.definitions;var old_config: Dictionary = butlers.config.duplicate()
	var old_text := str(butlers.given_text);var was_ready := bool(butlers.ready)
	butlers.ready = false
	var ready: Dictionary = await butlers.configure()
	if not ready.has("error"):ready = await server.native_rooms.companions.bots.visitors.configure(true)
	if ready.has("error"):
		butlers.definitions = old_definitions;butlers.config = old_config;butlers.given_text = old_text;butlers.ready = was_ready
		return ready
	return {"serviceRules":butlers.definitions.size()}

func reload_config() -> Dictionary:
	var database = server.database
	var fields: Array[String] = []
	for field in CONFIG_DEFAULTS:fields.append(preload("res://mysql.gd").sql_text(str(field)))
	var found: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN (%s) OR `key` LIKE 'hotel.furni.gym.%%'" % ",".join(fields))
	if found.has("error"):return {"error":"database_unavailable"}
	var values := CONFIG_DEFAULTS.duplicate();var extras := {};var seen := {}
	for row in found.rows:
		var key := str(row.key)
		if seen.has(key):return {"error":"runtime_configuration_ambiguous"}
		seen[key] = true
		if values.has(key):values[key] = str(row.value)
		else:extras[key] = str(row.value)
	for key in ["hotel.rooms.handitem.time","hotel.room.rollers.roll_avatars.max","pyramids.max.delay","wired.effect.teleport.delay","pathfinder.execution_time.milli"]:
		if not preload("res://room_furniture.gd").java_integer(str(values[key])):return {"error":"runtime_configuration_invalid","key":key}
	var maximum_step := str(values["pathfinder.step.maximum.height"])
	if not maximum_step.is_valid_float() or not is_finite(float(maximum_step)):return {"error":"runtime_configuration_invalid","key":"pathfinder.step.maximum.height"}
	var level: Dictionary = await server.level_activity.reload()
	if level.has("error"):return level
	var rooms = server.native_rooms
	var flag := preload("res://room_activity_rules.gd").boolean
	rooms.activity.automatic = flag.call(values["hotel.rooms.auto.idle"])
	rooms.activity.ignore_wired_idle = flag.call(values["hotel.roomuser.idle.not_dancing.ignore.wired_idle"])
	rooms.activity.settings_ready = true
	rooms.vending.hand_item_seconds = float(int(values["hotel.rooms.handitem.time"]));rooms.vending.settings_ready = true
	rooms.gym.settings = extras;rooms.gym.configured = true
	rooms.rollers.no_rules = str(values["hotel.room.rollers.norules"])=="1"
	rooms.rollers.maximum_avatars = maxi(1,int(values["hotel.room.rollers.roll_avatars.max"]))
	rooms.special_items.maximum_delay = maxi(1,int(values["pyramids.max.delay"]))
	if rooms.football.configured:
		var uniform_check: bool = flag.call(values["hotel.users.clothingvalidation.onfballgate"])
		rooms.football.uniforms.validation_enabled = uniform_check
		if uniform_check and rooms.football.uniforms.validator==null:rooms.football.uniforms.validator = preload("res://clothing_validation.gd").new()
	for room in rooms.runtime.rooms.values():
		room.geometry.max_step = float(maximum_step)
		room.geometry.allow_falling = str(values["pathfinder.step.allow.falling"])=="1"
		room.geometry.max_path_ms = maxi(1,int(values["pathfinder.execution_time.milli"])) if str(values["pathfinder.max_execution_time.enabled"])=="1" else 0
	var wired = server.wired.runtime_host
	for room_id in wired.states:
		wired.states[room_id].teleportDelay = maxi(0,int(values["wired.effect.teleport.delay"]))
		wired.states[room_id].chaining = flag.call(values["wired.chaining.on"])
		if wired.stacks.rooms.has(room_id):wired.stacks.rooms[room_id].custom = str(values["wired.custom.enabled"])=="1"
	if server.respect_refill.enabled:server.respect_refill.ready = false
	return {"settings":values.size()+extras.size()}

func reload_items() -> Dictionary:
	var rooms = server.native_rooms;var staged: Array = []
	for id in rooms.runtime.rooms.keys():
		var room: Dictionary = rooms.runtime.rooms[id]
		if room.get("mutating",false):return {"error":"room_operation_busy"}
		var prepared := await prepare_items(room)
		if prepared.has("error"):return prepared
		staged.append(prepared)
	for draft in staged:
		var room: Dictionary = draft.room;var id := int(room.id)
		if not is_same(rooms.runtime.rooms.get(id),room):continue
		room.payload.furniture = draft.items;room.geometry = draft.map;room.surfaces = draft.surfaces
		rooms.runtime.index_pressure(room);rooms.runtime.refresh_occupancy(room)
		for item in draft.changed:rooms.runtime.emit_room(id,"rooms.item",{"itemId":int(item.id),"ownerId":int(item.user_id),"removed":false,"item":item})
		rooms.inventory.refresh_actors(room,room.geometry.tiles.keys())
	return {"rooms":staged.size()}

func prepare_items(room: Dictionary) -> Dictionary:
	var items: Array = room.payload.get("furniture",[]).duplicate(true);var changed: Array = []
	var rooms = server.native_rooms
	var bases: Array[String] = []
	for item in items:
		var id := str(int(item.item_id))
		if not bases.has(id):bases.append(id)
	if not bases.is_empty():
		var result: Dictionary = await server.database.query("SELECT id,sprite_id,item_name,width,length,stack_height,multiheight,allow_stack,allow_sit,allow_lay,allow_walk,interaction_type,type,effect_id_male,effect_id_female,clothing_on_walk,interaction_modes_count,customparams FROM items_base WHERE id IN (%s)" % ",".join(bases))
		if result.has("error"):return {"error":"database_unavailable"}
		var definitions := {}
		for base in result.rows:
			var id := int(base.id);base.erase("id");definitions[id] = base
		for index in items.size():
			var item: Dictionary = items[index];var base: Dictionary = definitions.get(int(item.item_id),{})
			if base.is_empty() or str(base.interaction_type)!=str(item.interaction_type) or str(base.type)!=str(item.type):return {"error":"active_room_item_definition_incompatible","itemId":int(item.id)}
			var next: Dictionary = item.duplicate(true);next.merge(base,true)
			if str(next.interaction_type)=="gate":next.allow_walk = "1" if str(next.extra_data)=="1" else "0"
			if preload("res://room_furniture.gd").pressure(next):next.allow_walk = "1"
			next = rooms.decorate(next,false)
			if next!=item:items[index] = next;changed.append(next)
	var map = preload("res://room_geometry.gd").new()
	var before = room.geometry
	if not map.parse(str(room.payload.heightmap),before.door,before.door_direction):return {"error":"room_model_missing"}
	for field in ["walkthrough","diagonal","max_step","allow_falling","max_path_ms"]:map.set(field,before.get(field))
	var built: Dictionary = preload("res://room_furniture.gd").rebuild(map,items)
	if built.has("error"):return built
	return {"room":room,"map":map,"surfaces":built.surfaces,"items":items,"changed":changed}
